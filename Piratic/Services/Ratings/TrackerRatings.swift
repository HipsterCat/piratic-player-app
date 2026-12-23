//
//  TrackerRatings.swift
//  Piratic
//
//  The viewer's rating and the time they say they watched, for the connected services
//  (Sasha, 2026-12-23). What each one takes: docs/providers/viewer-ratings.md.
//

import Foundation
import PiraticMetadata

/// When the viewer says they watched what they rate.
enum WatchedMoment: Equatable, Sendable {
  case now
  case date(Date)
  /// Watched, the day forgotten.
  case unknown
}

/// An episode in TMDB's numbering, as the services count them.
struct EpisodeNumber: Codable, Hashable, Sendable {
  var season: Int
  var episode: Int
}

extension TrackerPreferences {
  static let traktRatingsKey = "traktRatingsEnabled"
  static let wetrakrRatingsKey = "wetrakrRatingsEnabled"
  static let simklRatingsKey = "simklRatingsEnabled"
  static let shikimoriRatingsKey = "shikimoriRatingsEnabled"
  static let anilistRatingsKey = "anilistRatingsEnabled"
}

extension TrackerOutbox.Service {
  var integration: Integration {
    switch self {
    case .simkl: .simkl
    case .shikimori: .shikimori
    case .anilist: .anilist
    case .trakt: .trakt
    case .wetrakr: .wetrakr
    case .myshows: .myShows
    }
  }

  /// Whether the service has a rating for this at all. Simkl rates films and whole series.
  /// Shikimori and AniList keep an entry per anime season, so a series there is its season
  /// when it has only one, and there are no episode ratings.
  func rates(_ subject: TrackerSync.Subject) -> Bool {
    switch self {
    case .trakt, .wetrakr: true
    case .simkl: subject.season == nil
    case .shikimori, .anilist: subject.episode == nil && (!subject.isSeries || subject.animeSeason != nil)
    case .myshows: false
    }
  }
}

extension TrackerSync {
  /// What is rated or marked, in TMDB's numbering. `season` and `episode` nil: the title.
  struct Subject: Equatable, Sendable {
    var itemID: Int
    var isSeries: Bool
    var season: Int?
    var episode: Int?
    /// The series has one season: its rating is the season's on the anime services.
    var isSingleSeason = false

    var animeSeason: Int? { season ?? (isSingleSeason ? 1 : nil) }
  }

  /// Queues a rating (nil: taken back) for every service that takes it and is switched on.
  static func rate(_ subject: Subject, score: Int?, at date: Date = Date()) {
    let services = TrackerOutbox.Service.allCases.filter {
      $0.rates(subject) && $0.integration.isTracking(.ratings)
    }
    TrackerOutbox.shared.enqueue(services.map { service in
      var job = TrackerOutbox.Job(service: service, kinopubID: subject.itemID,
                                  season: service.integration.isAnimeList ? subject.animeSeason : subject.season,
                                  episode: subject.episode, watchedAt: date)
      job.score = score ?? 0
      job.isSeries = subject.isSeries
      return job
    })
  }

  /// Queues the watched mark with its date. `episodes` are the ones it covers (empty: a film).
  static func markWatched(_ subject: Subject, episodes: [EpisodeNumber], at moment: WatchedMoment) {
    guard !subject.isSeries || !episodes.isEmpty else { return }
    let now = Date()
    let jobs = TrackerOutbox.Service.allCases.flatMap { service -> [TrackerOutbox.Job] in
      guard service.integration.isTracking(.watched) else { return [] }
      var job = TrackerOutbox.Job(service: service, kinopubID: subject.itemID, season: subject.season,
                                  episode: subject.episode, watchedAt: now)
      job.isSeries = subject.isSeries
      switch moment {
      case .now: job.playedAt = now
      case .date(let date): job.playedAt = date
      case .unknown: break
      }
      switch service {
      case .trakt, .wetrakr, .simkl:
        job.plays = episodes
        return [job]
      case .shikimori, .anilist:
        // A list there counts episodes: raised to the last one marked, season by season.
        guard subject.isSeries else { job.plays = []; return [job] }
        return Dictionary(grouping: episodes, by: \.season).sorted { $0.key < $1.key }.compactMap { season, marked in
          guard let last = marked.map(\.episode).max() else { return nil }
          var one = job
          one.id = UUID()
          one.season = season
          one.episode = last
          one.plays = [EpisodeNumber(season: season, episode: last)]
          return one
        }
      case .myshows:
        // Its call is a player's «stop»: one film or episode, and only now.
        guard moment == .now, !subject.isSeries || subject.episode != nil else { return [] }
        job.plays = episodes
        return [job]
      }
    }
    TrackerOutbox.shared.enqueue(jobs)
  }

  // MARK: Sending

  static func sendRating(_ job: TrackerOutbox.Job, score: Int, ids: [String: String]) async -> TrackerOutbox.Outcome {
    // The switch may have been turned off while the job waited.
    guard job.service.integration.isTracking(.ratings) else { return .drop }
    let isSeries = job.isSeries ?? (job.season != nil)
    let path = score > 0 ? "sync/ratings" : "sync/ratings/remove"
    func body(_ known: [String: Any], dated: Bool) -> [String: Any]? {
      ratingBody(known, isSeries: isSeries, season: job.season, episode: job.episode, score: score,
                 ratedAt: dated ? job.watchedAt : nil)
    }
    switch job.service {
    case .trakt:
      guard TraktAccount.shared.isSignedIn, let body = body(commonIDs(ids, isSeries: isSeries), dated: true) else { return .drop }
      return await postTrakt(path, body: body)
    case .wetrakr:
      guard WetrakrAccount.shared.isSignedIn, let body = body(commonIDs(ids, isSeries: isSeries), dated: false) else { return .drop }
      return await postWetrakr(path, body: body)
    case .simkl:
      guard let body = body(simklIDs(ids), dated: true) else { return .drop }
      return await postSimkl(path, body: body)
    case .shikimori:
      return await rateOnShikimori(ids: ids, season: job.season, score: score)
    case .anilist:
      return await rateOnAniList(ids: ids, season: job.season, score: score)
    case .myshows:
      return .drop
    }
  }

  /// A dated watched mark for the services with a history; nil hands the job to `send`'s own way.
  static func sendPlays(_ job: TrackerOutbox.Job, plays: [EpisodeNumber],
                        ids: [String: String]) async -> TrackerOutbox.Outcome? {
    let isSeries = job.isSeries ?? (job.season != nil)
    switch job.service {
    case .trakt:
      guard TraktAccount.shared.isSignedIn,
            let body = playsBody(commonIDs(ids, isSeries: isSeries), isSeries: isSeries, plays: plays,
                                 stamp: ["watched_at": job.playedAt.map(iso) ?? "unknown"]) else { return .drop }
      return await postTrakt("sync/history", body: body)
    case .wetrakr:
      let when: [String: Any] = job.playedAt.map { ["tracked_at": iso($0)] } ?? ["tracked_at_unknown": true]
      guard WetrakrAccount.shared.isSignedIn,
            let body = playsBody(commonIDs(ids, isSeries: isSeries), isSeries: isSeries, plays: plays,
                                 stamp: when.merging(["status": "watched"]) { $1 }) else { return .drop }
      return await postWetrakr("sync/tracking", body: body)
    case .simkl:
      // No «unknown» there: a mark without a date gets the day it arrives.
      let when: [String: Any] = job.playedAt.map { ["watched_at": iso($0)] } ?? [:]
      guard let body = playsBody(simklIDs(ids), isSeries: isSeries, plays: plays, stamp: when) else { return .drop }
      return await postSimkl("sync/history", body: body)
    case .shikimori, .anilist, .myshows:
      return nil
    }
  }

  // MARK: Bodies

  /// `movies: [{ids, rating}]`, `shows: [{ids, rating}]`, or the rating down on the season or
  /// the episode of its show. A score of 0 is a removal: the same body with no rating.
  static func ratingBody(_ known: [String: Any], isSeries: Bool, season: Int?, episode: Int?, score: Int,
                         ratedAt: Date?) -> [String: Any]? {
    guard !known.isEmpty else { return nil }
    var rating: [String: Any] = [:]
    if score > 0 {
      rating["rating"] = score
      if let ratedAt { rating["rated_at"] = iso(ratedAt) }
    }
    func with(_ fields: [String: Any]) -> [String: Any] { fields.merging(rating) { $1 } }
    guard isSeries else { return ["movies": [with(["ids": known])]] }
    guard let season else { return ["shows": [with(["ids": known])]] }
    guard let episode else { return ["shows": [["ids": known, "seasons": [with(["number": season])]]]] }
    return ["shows": [["ids": known, "seasons": [["number": season, "episodes": [with(["number": episode])]]]]]]
  }

  /// The history body: every episode by name, so a season's mark never covers one not out yet.
  static func playsBody(_ known: [String: Any], isSeries: Bool, plays: [EpisodeNumber],
                        stamp: [String: Any]) -> [String: Any]? {
    guard !known.isEmpty else { return nil }
    guard isSeries else { return ["movies": [["ids": known].merging(stamp) { $1 }]] }
    guard !plays.isEmpty else { return nil }
    let seasons = Dictionary(grouping: plays, by: \.season).sorted { $0.key < $1.key }.map { season, episodes in
      ["number": season,
       "episodes": Set(episodes.map(\.episode)).sorted().map { ["number": $0].merging(stamp) { $1 } }] as [String: Any]
    }
    return ["shows": [["ids": known, "seasons": seasons]]]
  }

  private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

  // MARK: Anime lists

  /// The list entry's score. With no entry yet one is made: a film as completed, a season
  /// as being watched.
  private static func rateOnShikimori(ids: [String: String], season: Int?, score: Int) async -> TrackerOutbox.Outcome {
    guard let token = await ShikimoriAccount.shared.validAccessToken() else {
      return withoutToken(ShikimoriAccount.shared.isSignedIn)
    }
    guard let userID = ShikimoriAccount.storedUserID,
          let mal = ids["mal"].flatMap(Int.init), let target = await animeEntry(mal: mal, season: season)?.mal else { return .drop }
    struct Rate: Decodable { let id: Int }
    let api = ShikimoriOAuth.apiBaseURL.appending(path: "v2/user_rates")
    var list = URLComponents(url: api, resolvingAgainstBaseURL: false)!
    list.queryItems = [URLQueryItem(name: "user_id", value: String(userID)),
                       URLQueryItem(name: "target_id", value: String(target)),
                       URLQueryItem(name: "target_type", value: "Anime")]
    guard let (data, status) = try? await shikimori(list.url!, method: "GET", token: token, body: nil) else { return .retry }
    guard status == 200 else { return outcome(status: status) }
    if let existing = (try? JSONDecoder().decode([Rate].self, from: data))?.first {
      return outcome(status: try? await shikimori(api.appending(path: String(existing.id)), method: "PATCH", token: token,
                                                  body: ["user_rate": ["score": score]]).1)
    }
    guard score > 0 else { return .done }
    return outcome(status: try? await shikimori(api, method: "POST", token: token, body: ["user_rate": [
      "user_id": userID, "target_id": target, "target_type": "Anime", "score": score,
      "status": season == nil ? "completed" : "watching",
    ]]).1)
  }

  private static func rateOnAniList(ids: [String: String], season: Int?, score: Int) async -> TrackerOutbox.Outcome {
    guard let token = AniListAccount.shared.validAccessToken(), let mal = ids["mal"].flatMap(Int.init),
          let entry = await animeEntry(mal: mal, season: season) else { return .drop }
    struct Answer: Decodable {
      struct DataBlock: Decodable {
        struct Media: Decodable {
          struct Entry: Decodable { let status: String? }
          let id: Int
          let mediaListEntry: Entry?
        }
        let Media: Media?
      }
      let data: DataBlock?
    }
    let query = entry.anilist == nil
      ? "query($id:Int){Media(idMal:$id,type:ANIME){id mediaListEntry{status}}}"
      : "query($id:Int){Media(id:$id,type:ANIME){id mediaListEntry{status}}}"
    guard let (data, status) = try? await AniListAccount.graphQL(query, variables: ["id": entry.anilist ?? entry.mal], token: token)
    else { return .retry }
    guard status == 200 else { return outcome(status: status) }
    guard let media = (try? JSONDecoder().decode(Answer.self, from: data))?.data?.Media else { return .drop }
    if media.mediaListEntry == nil, score == 0 { return .done }
    let mutation = "mutation($id:Int,$score:Int,$status:MediaListStatus){SaveMediaListEntry(mediaId:$id,scoreRaw:$score,status:$status){id}}"
    guard let (saved, savedStatus) = try? await AniListAccount.graphQL(mutation, variables: [
      "id": media.id, "score": score * 10,
      "status": media.mediaListEntry?.status ?? (season == nil ? "COMPLETED" : "CURRENT"),
    ], token: token) else { return .retry }
    return graphQLOutcome(saved, status: savedStatus)
  }

  /// GraphQL can refuse inside a 200: its own `errors`, each with a status or none.
  static func graphQLOutcome(_ data: Data, status: Int) -> TrackerOutbox.Outcome {
    struct Answer: Decodable {
      struct Failure: Decodable { let status: Int? }
      let errors: [Failure]?
    }
    guard (200..<300).contains(status), let errors = (try? JSONDecoder().decode(Answer.self, from: data))?.errors,
          !errors.isEmpty else { return outcome(status: status) }
    return errors.allSatisfy { outcome(status: $0.status) == .drop } ? .drop : .retry
  }
}

private extension Integration {
  /// An anime list, with an entry per season.
  var isAnimeList: Bool { self == .shikimori || self == .anilist }
}
