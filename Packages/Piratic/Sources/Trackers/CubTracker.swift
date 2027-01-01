import CoreModels
import Foundation
import OSLog
import PiraticLogging

/// CUB: what plays as it happens (`scrobble/…`, a view at 90 %) and dated views (`history/add`),
/// by TMDB id. No ratings of 1–10 there. And the viewer's bookmarks, told by the app.
public struct CubTracker: Tracker {
  public let id = ProviderID.cub
  public let scrobbles = true
  private let connection: TrackerConnection
  /// The token CUB no longer takes.
  private let refused: @Sendable (String) async -> Void

  public init(connection: TrackerConnection, refused: @escaping @Sendable (String) async -> Void = { _ in }) {
    self.connection = connection
    self.refused = refused
  }

  public func rates(_ subject: TrackerSubject) -> Bool { false }

  /// A call each: the same view sent again a minute later is a second one, so an episode that
  /// did not get through must not take the others along.
  public func marks(_ job: TrackerJob, of subject: TrackerSubject, plays: [EpisodeNumber],
                    at moment: WatchedMoment) -> [TrackerJob] {
    guard subject.isSeries else {
      var job = job
      job.plays = []
      return [job]
    }
    return plays.map { play in
      var one = job
      one.id = UUID()
      one.plays = [play]
      return one
    }
  }

  public func send(_ job: TrackerJob, ids: [String: String]) async -> TrackerOutcome {
    if job.score != nil { return .drop }
    if let plays = job.plays {
      // «release»: a view whose day is forgotten.
      let when = job.playedAt.map(Self.milliseconds) ?? "release"
      guard !job.isOfSeries || !plays.isEmpty else { return .drop }
      return await addView(ids, isSeries: job.isOfSeries, season: plays.first?.season, episode: plays.first?.episode, when)
    }
    // An end the scrobble could not deliver. CUB knows a repeat within 6 hours; later, the date.
    if job.watchedAt.timeIntervalSinceNow > -6 * 3600 {
      return await scrobble(.stop, item: job.scrobbleItem, progress: 100, ids: ids)
    }
    return await addView(ids, isSeries: job.isOfSeries, season: job.season, episode: job.episode,
                         Self.milliseconds(job.watchedAt))
  }

  public func scrobble(_ action: ScrobbleAction, item: ScrobbleItem, progress: Double,
                       ids: [String: String]) async -> TrackerOutcome {
    // No id it knows: kept while signed in, our catalogue may learn one.
    guard let body = Self.scrobbleBody(ids: ids, item: item, progress: progress) else {
      return await connection.access() == .signedOut ? .drop : .retry
    }
    return await call("scrobble/\(action.rawValue)", body).outcome
  }

  private func addView(_ ids: [String: String], isSeries: Bool, season: Int?, episode: Int?, _ when: String) async -> TrackerOutcome {
    guard let card = Self.cardID(ids, isSeries: isSeries) else { return .drop }
    var body: [String: Any] = ["card_id": card, "watched_at": when]
    if isSeries {
      guard let episode else { return .drop }
      body["season"] = season ?? 1
      body["episode"] = episode
    }
    return await call("history/add", body).outcome
  }

  // MARK: Bookmarks

  /// Adds the film or series to CUB's bookmarks. `details` is TMDB's own answer for it: CUB
  /// keeps the whole card and shows it as it came.
  public func addBookmark(details: Data) async -> TrackerOutcome {
    guard let card = Self.card(details: details) else { return .drop }
    return await call("bookmarks/add", ["type": "book", "data": card]).outcome
  }

  /// CUB removes by the entry's own id, so its list is asked first.
  public func removeBookmark(tmdbID: Int, isSeries: Bool) async -> TrackerOutcome {
    let (found, data) = await call("bookmarks/dump", nil)
    guard found == .done else { return found }
    let entries = Self.bookmarkIDs(in: data, tmdbID: tmdbID, isSeries: isSeries)
    guard !entries.isEmpty else { return .done }
    return await call("bookmarks/remove", entries.count == 1 ? ["id": entries[0]] : ["list": entries]).outcome
  }

  /// The card's fields CUB takes, as a string of JSON.
  static func card(details: Data) -> String? {
    guard let all = try? JSONSerialization.jsonObject(with: details) as? [String: Any], all["id"] is Int else { return nil }
    var card = all.filter { cardFields.contains($0.key) && !($0.value is NSNull) }
    if card["genre_ids"] == nil, let genres = all["genres"] as? [[String: Any]] { card["genre_ids"] = genres.compactMap { $0["id"] as? Int } }
    card["source"] = "tmdb"
    return (try? JSONSerialization.data(withJSONObject: card, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) }
  }

  private static let cardFields: Set = [
    "poster_path", "overview", "release_date", "genre_ids", "id", "original_title", "original_language", "title",
    "backdrop_path", "popularity", "vote_count", "vote_average", "imdb_id", "original_name", "name",
    "first_air_date", "origin_country", "status", "number_of_seasons", "number_of_episodes", "next_episode_to_air",
  ]

  /// Entries of type `book`. A film and a series may share a TMDB number, and an entry names only
  /// the number: its card tells which it is, and one that doesn't is left alone.
  static func bookmarkIDs(in data: Data, tmdbID: Int, isSeries: Bool) -> [Int] {
    let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    return (root?["bookmarks"] as? [[String: Any]] ?? []).compactMap { entry in
      guard entry["type"] as? String == "book", entry["card_id"] as? Int == tmdbID,
            let card = (entry["data"] as? String).flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
              ?? entry["data"] as? [String: Any] else { return nil }
      let series = card["original_name"] != nil || card["first_air_date"] != nil || card["name"] != nil
      let film = card["original_title"] != nil || card["release_date"] != nil || card["title"] != nil
      guard series != film, series == isSeries else { return nil }
      return entry["id"] as? Int
    }
  }

  // MARK: Bodies

  /// `movie_603`, `tv_1399`.
  static func cardID(_ ids: [String: String], isSeries: Bool) -> String? {
    guard let number = tmdb(ids, isSeries: isSeries) else { return nil }
    return "\(isSeries ? "tv" : "movie")_\(number)"
  }

  /// Our keys read `movie/603` or `tv/1399`; one of the other kind is another title.
  private static func tmdb(_ ids: [String: String], isSeries: Bool) -> Int? {
    guard let parts = ids["tmdb"]?.split(separator: "/"), let number = parts.last.flatMap({ Int($0) }) else { return nil }
    return parts.count == 1 || parts[0] == (isSeries ? "tv" : "movie") ? number : nil
  }

  static func scrobbleBody(ids: [String: String], item: ScrobbleItem, progress: Double) -> [String: Any]? {
    var body: [String: Any] = [:]
    let prefix = item.isSeries ? "show_" : ""
    if let tmdb = tmdb(ids, isSeries: item.isSeries) { body["\(prefix)tmdb"] = tmdb }
    if let imdb = ids["imdb"], imdb.hasPrefix("tt") { body["\(prefix)imdb"] = imdb }
    if item.isSeries, let tvdb = ids["tvdb"].flatMap(Int.init) { body["show_tvdb"] = tvdb }
    guard !body.isEmpty else { return nil }
    body["type"] = item.isSeries ? "episode" : "movie"
    body["progress"] = (progress * 100).rounded() / 100
    if let duration = item.duration, duration.isFinite, duration > 0 { body["duration"] = Int(duration) }
    if item.isSeries {
      guard let episode = item.episode else { return nil }
      body["season"] = item.season ?? 1
      body["episode"] = episode
    }
    return body
  }

  private static func milliseconds(_ date: Date) -> String { String(Int(date.timeIntervalSince1970 * 1000)) }

  // MARK: The call

  public static func headers(token: String? = nil) -> [String: String] {
    var headers = ["Accept": "application/json", "Content-Type": "application/json", "User-Agent": "Piratic"]
    if let token { headers["Authorization"] = "Bearer \(token)" }
    return headers
  }

  private func call(_ path: String, _ body: [String: Any]?) async -> (outcome: TrackerOutcome, data: Data) {
    let token: String
    switch await connection.access() {
    case .signedOut: return (.drop, Data())
    case .renewing: return (.retry, Data())
    case .token(let value): token = value
    }
    var request = URLRequest(url: CubSession.apiURL.appending(path: path))
    Self.headers(token: token).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    if let body {
      request.httpMethod = "POST"
      request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    }
    guard let (data, status) = try? await connection.send(request) else { return (.retry, Data()) }
    let code = Self.errorCode(in: data)
    let outcome = Self.outcome(status: status, code: code)
    if code == 700 { await refused(token) }
    if outcome != .done { Logger.app.error("CUB \(path, privacy: .public): HTTP \(status), code \(code ?? 0)") }
    return (outcome, data)
  }

  /// CUB's own word on a failure. It comes with HTTP 500, which would read as «try again».
  static func errorCode(in data: Data) -> Int? {
    struct Answer: Decodable { let error: Bool?; let code: Int? }
    guard let answer = try? JSONDecoder().decode(Answer.self, from: data), answer.error == true else { return nil }
    return answer.code
  }

  static func outcome(status: Int, code: Int?) -> TrackerOutcome {
    switch code {
    case nil: TrackerConnection.outcome(status: status)
    // The token is renewed for the next try; 500 «could not load», 429 too many.
    case 700, 500, 429: .retry
    default: .drop
    }
  }
}

public extension ProviderID {
  static let cub: ProviderID = "cub"
}
