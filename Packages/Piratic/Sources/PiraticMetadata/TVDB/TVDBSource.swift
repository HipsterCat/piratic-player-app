import Foundation

/// TheTVDB through our worker's `GET /v1/tvdb/show?imdb=` (its key stays on the worker; kept
/// there 12 h, a week for an ended show).
///
/// What it is for (Sasha 2026-12-25): Russian episode names and synopses TMDB does not have,
/// and episodes dated further ahead than TMDB and TVmaze list. It only fills gaps
/// (`TVDBOverlay`): where the days differ TheTVDB is as often the broadcast day as the drop.
public final class TVDBSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .tvdb

  public var isConfigured: Bool { configuration.isConfigured }

  /// Names and synopses are Russian ones; another language of the app takes only the days.
  let wantsRussian: Bool

  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60
  /// An extra that must not hold the title page: a long series is slow the first time anyone
  /// asks for it, and the worker keeps the answer for the next visit.
  private static let deadline: Double = 4

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.wantsRussian = configuration.language.lowercased().hasPrefix("ru")
    self.client = client
    self.cache = cache
  }

  /// The show, or nil when it is not a series, has no IMDb id, or TheTVDB does not know it.
  public func show(for identity: MediaIdentity) async -> (show: TVDBShow?, debug: SourceDebugEntry) {
    guard let base = configuration.proxyBaseURL else {
      return (nil, Self.debug(url: "(no proxy)", ok: false, body: "Worker URL is not configured."))
    }
    guard identity.isSeries, let imdb = identity.imdb, !imdb.isEmpty else {
      return (nil, Self.debug(url: "(no imdb id)", ok: false, body: "Skipped — not a series or no IMDb id."))
    }
    var components = URLComponents(url: base.appending(path: "v1/tvdb/show"), resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "imdb", value: imdb)]
    guard let url = components?.url else { return (nil, Self.debug(url: "(bad url)", ok: false, body: "")) }
    let start = ContinuousClock().now
    let entry = await withDeadline(seconds: Self.deadline) { [client, cache] in
      await cache.deduped(key: "tvdb/imdb/\(imdb)", ttl: Self.ttl, serveStale: true) {
        do {
          return MetadataCache.Entry(payload: try await client.getData(url: url))
        } catch MetadataError.httpStatus(404) {
          return MetadataCache.Entry(payload: Data(), isNegative: true)
        } catch {
          return nil
        }
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, !entry.isNegative,
          let show = try? client.decode(TVDBShow.self, from: entry.payload) else {
      return (nil, Self.debug(url: url.absoluteString, ok: false,
                              body: entry == nil ? "No response." : "TheTVDB does not know this show.",
                              elapsed: elapsed))
    }
    return (show, Self.debug(url: url.absoluteString, ok: true,
                             body: String(data: entry.payload.prefix(16 * 1024), encoding: .utf8) ?? "",
                             elapsed: elapsed))
  }

  /// Laid over the other sources' schedule by `MetadataService` (`TVDBOverlay`), not merged.
  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard isConfigured else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    let (show, debug) = await show(for: identity)
    meta.debugLog = [debug]
    guard let show else { return meta }
    meta.attribution.insert(.tvdb)
    meta.tvdb = show
    return meta
  }

  private static func debug(url: String, ok: Bool, body: String, elapsed: Int? = nil) -> SourceDebugEntry {
    SourceDebugEntry(source: .tvdb, endpoint: "v1/tvdb/show", url: url, proxied: true,
                     succeeded: ok, responseBody: body, elapsedMilliseconds: elapsed)
  }
}

/// The worker's `/v1/tvdb/show` answer: episodes in aired order, without specials.
public struct TVDBShow: Decodable, Sendable, Hashable {
  public struct Episode: Decodable, Sendable, Hashable {
    public let season: Int
    public let number: Int
    public let name: String?
    public let nameRu: String?
    public let overviewRu: String?
    /// «2027-01-08»: TheTVDB keeps the day only.
    public let airdate: String?

    enum CodingKeys: String, CodingKey {
      case season, number, name, airdate
      case nameRu = "name_ru"
      case overviewRu = "overview_ru"
    }
  }

  public let id: Int
  public let episodes: [Episode]
}

/// TheTVDB laid over a schedule the other sources already told, after TVmaze.
///
/// It speaks for a season only when its numbering is shown to agree there: the same numbers
/// air on the same days. It then fills what is missing and never argues about a day.
public enum TVDBOverlay {
  static let source = "TheTVDB"

  /// The days a matching episode may be apart: two, as for TVmaze, but under half the
  /// season's own step. A daily series shifted by one number would otherwise pass, and every
  /// episode would get its neighbour's name.
  static func tolerance(_ days: [Date]) -> TimeInterval {
    let sorted = Set(days.map { Calendar.current.startOfDay(for: $0) }).sorted()
    let steps = zip(sorted.dropFirst(), sorted).map { $0.timeIntervalSince($1) }.sorted()
    let most: TimeInterval = 2 * 24 * 3600
    guard !steps.isEmpty else { return most }
    return min(most, steps[steps.count / 2] / 2)
  }

  /// One season's rows with TheTVDB's gaps filled and its later dated episodes added.
  /// Unchanged when the numbering cannot be shown to agree.
  public static func overlay(_ rows: [EpisodeSchedule], season: Int, with show: TVDBShow,
                             russian: Bool, now: Date = Date()) -> [EpisodeSchedule] {
    let episodes = show.episodes.filter { $0.season == season }
    guard !rows.isEmpty, !episodes.isEmpty else { return rows }
    let byNumber = Dictionary(episodes.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
    let allowed = tolerance(episodes.compactMap { $0.airdate.flatMap(day) })
    func apart(_ row: EpisodeSchedule) -> TimeInterval? {
      guard let own = row.airDate, let air = byNumber[row.episodeNumber]?.airdate.flatMap(day) else { return nil }
      return abs(own.timeIntervalSince(air))
    }
    let distances = rows.compactMap(apart)
    let matched = distances.filter { $0 <= allowed }.count
    guard matched > 0, (distances.count - matched) * 5 <= matched else { return rows }

    var result = rows.map { row -> EpisodeSchedule in
      guard let episode = byNumber[row.episodeNumber], (apart(row) ?? 0) <= allowed else { return row }
      var merged = row
      if russian {
        if !isRussian(merged.name), let name = russianName(episode) { merged.name = name }
        if !isRussian(merged.overview), let text = trimmed(episode.overviewRu), isRussian(text) {
          merged.overview = text
          merged.overviewSource = source
        }
      }
      if merged.airDate == nil, let air = episode.airdate.flatMap(day) {
        merged.airDate = air
        merged.hasAirTime = false
        merged.airDates = [EpisodeAirDate(source: source, date: air)]
      }
      return merged
    }
    result.append(contentsOf: later(than: rows, episodes: episodes, russian: russian, now: now))
    return result
  }

  /// Episodes still to come that follow the season's last row, one number after another. None
  /// past an episode the other source calls the season's last.
  private static func later(than rows: [EpisodeSchedule], episodes: [TVDBShow.Episode],
                            russian: Bool, now: Date) -> [EpisodeSchedule] {
    guard let last = rows.max(by: { $0.episodeNumber < $1.episodeNumber }), !last.isSeasonFinale else { return [] }
    let today = Calendar.current.startOfDay(for: now)
    var previous = max(today, last.airDate.map { Calendar.current.startOfDay(for: $0) } ?? today)
    var number = last.episodeNumber
    var added: [EpisodeSchedule] = []
    for episode in episodes.sorted(by: { $0.number < $1.number }) where episode.number > last.episodeNumber {
      guard episode.number == number + 1, let air = episode.airdate.flatMap(day), air >= previous else { break }
      var row = EpisodeSchedule(episodeNumber: episode.number, seasonNumber: episode.season,
                                name: (russian ? russianName(episode) : nil) ?? title(episode.name),
                                overview: russian ? trimmed(episode.overviewRu) : nil, airDate: air)
      row.airDates = [EpisodeAirDate(source: source, date: air)]
      if row.overview != nil { row.overviewSource = source }
      added.append(row)
      number = episode.number
      previous = air
    }
    return added
  }

  /// The whole title: every season it has rows of, and the next episode.
  public static func apply(_ show: TVDBShow, to meta: inout TitleMetadata, russian: Bool, now: Date = Date()) {
    // Seasons regrouped from TMDB's production groups are not numbered as aired.
    guard !meta.usesEpisodeGroupSeasons else { return }
    for (season, rows) in meta.schedule where season > 0 {
      meta.schedule[season] = overlay(rows, season: season, with: show, russian: russian, now: now)
    }
    if let next = meta.nextEpisode {
      if russian, !isRussian(next.name),
         let row = meta.schedule[next.seasonNumber]?.first(where: { $0.episodeNumber == next.episodeNumber }),
         isRussian(row.name) {
        meta.nextEpisode?.name = row.name
      }
    } else if !["ended", "canceled", "cancelled"].contains(meta.status?.lowercased() ?? "") {
      // Nobody else knows a next episode: the first one only TheTVDB dates.
      let today = Calendar.current.startOfDay(for: now)
      let ahead = meta.schedule.values.joined().filter { row in
        row.airDates.map(\.source) == [source] && (row.airDate ?? .distantPast) >= today
      }
      if let first = ahead.min(by: { ($0.airDate ?? .distantFuture, $0.episodeNumber)
                                   < ($1.airDate ?? .distantFuture, $1.episodeNumber) }) {
        meta.nextEpisode = EpisodeRef(seasonNumber: first.seasonNumber, episodeNumber: first.episodeNumber,
                                      name: first.name, airDate: first.airDate)
      }
    }
  }

  /// «2027-02-04» as that day's start in the viewer's calendar.
  static func day(_ raw: String) -> Date? {
    let parts = raw.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = Calendar.current.timeZone
    return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
  }

  /// Written in Russian letters and not a stand-in («Эпизод 5»).
  static func isRussian(_ text: String?) -> Bool {
    guard let text = trimmed(text), !isStandIn(text) else { return false }
    return text.range(of: "[а-яё]", options: [.regularExpression, .caseInsensitive]) != nil
  }

  private static func isStandIn(_ name: String) -> Bool {
    name.range(of: #"^(episode|эпизод|серия)\s*\d+$|^\d+[-\s]*(я\s+)?(серия|эпизод)$|^(tba|tbd)$"#,
               options: [.regularExpression, .caseInsensitive]) != nil
  }

  private static func russianName(_ episode: TVDBShow.Episode) -> String? {
    trimmed(episode.nameRu).flatMap { isRussian($0) ? $0 : nil }
  }

  private static func title(_ raw: String?) -> String? {
    trimmed(raw).flatMap { isStandIn($0) ? nil : $0 }
  }

  private static func trimmed(_ raw: String?) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    return raw
  }
}
