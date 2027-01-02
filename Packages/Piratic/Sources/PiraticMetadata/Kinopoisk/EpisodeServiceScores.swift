import Foundation

/// One outside service's id and score for one episode, from the worker's one table of them
/// (`GET /v1/episodes/scores?kinopub=…`, piratic-watch `src/episodescores.js`; Sasha
/// 2026-12-20: «хранение ID и оценок отдельных серий из других сервисов»). Trakt,
/// MyAnimeList, Kitsu, TVmaze, MyShows, IMDb, TMDB today; a source the worker adds later
/// arrives here with no app change, and shows in the episode Info once `logo` names a
/// `MediaScoreLogo.Source` the app has.
public struct EpisodeServiceScore: Sendable, Hashable, Codable {
  /// The worker's source id: «trakt», «mal», «kitsu».
  public let source: String
  /// The service's name: «Trakt», «MyAnimeList».
  public let label: String
  /// `MediaScoreLogo.Source` raw value, when the app has the mark.
  public let logo: String?
  /// Out of 10, whatever the service's own scale.
  public let score: Double?
  public let votes: Int?
  /// How many comments the service holds for the episode.
  public let comments: Int?
  /// The episode's id on that service.
  public let id: String?
  /// The episode's page there.
  public let url: URL?

  public init(source: String, label: String, logo: String? = nil, score: Double? = nil,
              votes: Int? = nil, comments: Int? = nil, id: String? = nil, url: URL? = nil) {
    self.source = source
    self.label = label
    self.logo = logo
    self.score = score
    self.votes = votes
    self.comments = comments
    self.id = id
    self.url = url
  }
}

public enum EpisodeServiceScores {
  public typealias Key = IMDbEpisodeScores.Key

  struct DTO: Decodable, Sendable {
    struct Source: Decodable, Sendable {
      let id: String
      let label: String?
      let logo: String?
    }
    struct Entry: Decodable, Sendable {
      let id: String?
      let score: Double?
      let votes: Int?
      var comments: Int? = nil
      let url: String?
    }
    let sources: [Source]
    /// season → episode → source id → entry, numbered as the title card (TMDB's).
    let episodes: [String: [String: [String: Entry]]]

    enum CodingKeys: String, CodingKey { case sources, episodes }

    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      sources = (try? c.decodeIfPresent([Source].self, forKey: .sources)) ?? []
      // An odd entry must not drop the rest: read each one apart.
      let raw = (try? c.decodeIfPresent([String: [String: [String: LenientEntry]]].self, forKey: .episodes)) ?? [:]
      episodes = raw.mapValues { $0.mapValues { $0.compactMapValues(\.entry) } }
    }

    init(sources: [Source], episodes: [String: [String: [String: Entry]]]) {
      self.sources = sources
      self.episodes = episodes
    }
  }

  private struct LenientEntry: Decodable {
    let entry: DTO.Entry?
    init(from decoder: Decoder) throws {
      entry = try? DTO.Entry(from: decoder)
    }
  }

  /// The worker answered before every service had: a title nobody had asked for yet.
  static func isPartial(_ payload: Data) -> Bool {
    struct Flag: Decodable { let partial: Bool? }
    return (try? JSONDecoder().decode(Flag.self, from: payload))?.partial == true
  }

  /// Each episode's services, in the worker's source order.
  static func scores(from dto: DTO) -> [Key: [EpisodeServiceScore]] {
    var out: [Key: [EpisodeServiceScore]] = [:]
    for (seasonText, episodes) in dto.episodes {
      guard let season = Int(seasonText) else { continue }
      for (episodeText, entries) in episodes {
        guard let episode = Int(episodeText) else { continue }
        var list: [EpisodeServiceScore] = []
        for source in dto.sources {
          guard let entry = entries[source.id] else { continue }
          let score = entry.score.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }
          let url = entry.url.flatMap { $0.hasPrefix("https://") ? URL(string: $0) : nil }
          guard score != nil || entry.id != nil else { continue }
          list.append(EpisodeServiceScore(
            source: source.id, label: source.label ?? source.id, logo: source.logo,
            score: score, votes: score == nil ? nil : entry.votes.flatMap { $0 > 0 ? $0 : nil },
            comments: entry.comments.flatMap { $0 > 0 ? $0 : nil },
            id: entry.id, url: url
          ))
        }
        if !list.isEmpty { out[Key(season: season, episode: episode)] = list }
      }
    }
    return out
  }

  /// The services on each episode with the same numbers. The worker already dropped a
  /// season a service numbers another way, so the numbers are matched as they are.
  public static func overlay(_ episodes: [EpisodeSchedule],
                             with scores: [Key: [EpisodeServiceScore]]) -> [EpisodeSchedule] {
    guard !scores.isEmpty else { return episodes }
    return episodes.map { episode in
      guard let list = scores[Key(season: episode.seasonNumber, episode: episode.episodeNumber)] else { return episode }
      var out = episode
      out.serviceScores = list
      return out
    }
  }

  /// A whole series' episodes, and whose numbers they carry.
  public struct Series: Sendable, Equatable {
    public var episodes: [EpisodeSchedule]
    /// IMDb's own numbers, not the schedule's: names, dates and stills of the same numbers
    /// belong to other episodes.
    public var isIMDbNumbered = false
  }

  /// The whole series' episodes: those known, the rest by their numbers alone, each with the
  /// scores of IMDb and every service laid over it. IMDb fills in a season nobody else numbers,
  /// and one the services score only in part when it has every season the others have. It
  /// numbers the whole series where its numbering is another one and the rest have scores for
  /// less than half of it: One Piece is one season of 1180 there and 23 on TMDB, of which only
  /// the seasons already opened were left.
  static func series(known: [EpisodeSchedule], imdb: [Key: IMDbEpisodeScores.Score],
                     services: [Key: [EpisodeServiceScore]]) -> Series {
    var held = Set(known.map { Key(season: $0.seasonNumber, episode: $0.episodeNumber) })
    var episodes = known
    func add(_ keys: some Sequence<Key>) {
      for key in keys where key.season > 0 && key.episode > 0 && held.insert(key).inserted {
        episodes.append(EpisodeSchedule(episodeNumber: key.episode, seasonNumber: key.season))
      }
    }
    add(services.keys)
    let sameSeasons = Set(episodes.map(\.seasonNumber).filter { $0 > 0 }).isSubset(of: imdb.keys.map(\.season))
    // Scores alone do not say how long a season is; a schedule does.
    let numbered = Set((sameSeasons ? known : episodes).map(\.seasonNumber))
    add(imdb.keys.filter { !numbered.contains($0.season) })
    var scored = overlay(IMDbEpisodeScores.overlay(episodes, with: imdb), with: services)
    let rated = Set(scored.filter(\.hasScore).map { Key(season: $0.seasonNumber, episode: $0.episodeNumber) })
    let own = imdb.keys.filter { $0.season > 0 && $0.episode > 0 }
    let isIMDbNumbered = rated.count * 2 < own.count
    if isIMDbNumbered {
      scored = IMDbEpisodeScores.overlay(
        own.map { EpisodeSchedule(episodeNumber: $0.episode, seasonNumber: $0.season) }, with: imdb)
    }
    return Series(
      episodes: scored.sorted { ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber) },
      isIMDbNumbered: isIMDbNumbered)
  }
}

private extension EpisodeSchedule {
  /// Any service has rated it.
  var hasScore: Bool {
    [voteAverage, imdbRating, soapRating, tvmazeRating].contains { ($0 ?? 0) > 0 }
      || serviceScores.contains { ($0.score ?? 0) > 0 }
  }
}

extension KinopoiskLiveRatingsSource {
  private static let serviceScoresTTL: TimeInterval = 6 * 60 * 60
  /// A partial answer is asked again on the next look: One Piece stood at 9.2 without Trakt's
  /// quarter of a million votes, which came seconds later, and would have for six hours.
  private static let partialScoresTTL: TimeInterval = 15

  /// Every service's id and score per episode of the title, from the worker: by its kino.pub
  /// id, or by the stand-in one of a series kino.pub lacks (`ExternalTitle.itemID`).
  /// Empty when the worker has none or cannot be reached.
  public func episodeServiceScores(kinopub: Int) async -> [EpisodeServiceScores.Key: [EpisodeServiceScore]] {
    guard kinopub != 0, let base = workerBaseURL else { return [:] }
    var components = URLComponents(url: base.appending(path: "v1/episodes/scores"), resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "kinopub", value: String(kinopub))]
    guard let url = components?.url else { return [:] }
    let key = "episodeServiceScores/\(kinopub)"
    // Only a partial copy is worth waiting for the whole one; an old whole one is shown at once.
    var wait: Duration?
    if await workerCache.entry(for: key, ttl: Self.serviceScoresTTL) == nil,
       let held = await workerCache.entry(for: key, ttl: .infinity), EpisodeServiceScores.isPartial(held.payload) {
      wait = .seconds(3)
    }
    let entry = await workerCache.deduped(key: key, ttl: Self.serviceScoresTTL,
                                          serveStale: true, staleBudget: wait) { [workerClient] in
      do {
        let payload = try await workerClient.getData(url: url)
        let age = EpisodeServiceScores.isPartial(payload) ? Self.serviceScoresTTL - Self.partialScoresTTL : 0
        return MetadataCache.Entry(storedAt: Date(timeIntervalSinceNow: -age), payload: payload)
      } catch {
        return nil
      }
    }
    guard let entry, !entry.isNegative,
          let dto = try? JSONDecoder().decode(EpisodeServiceScores.DTO.self, from: entry.payload) else { return [:] }
    return EpisodeServiceScores.scores(from: dto)
  }
}
