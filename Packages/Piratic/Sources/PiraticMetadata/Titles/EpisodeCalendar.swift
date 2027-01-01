import Foundation
import PiraticMedia

/// One coming episode as the worker's `/v1/calendar` says it (piratic-watch src/calendar.js):
/// TVmaze's day where it numbers the series as TMDB does, else TMDB's next episode, the same
/// rule as the title page's episode rail.
public struct CalendarEpisode: Hashable, Sendable, Codable {
  public let season: Int
  public let episode: Int
  /// `yyyy-MM-dd`, the day it airs where it airs.
  public let airDate: String
  /// The minute it airs, only when it is known.
  public let airStamp: String?
  /// English or the original.
  public let name: String?
  public let nameRu: String?
  /// TMDB's frame of the episode, else TVmaze's. Nil while neither has one.
  public let still: String?

  enum CodingKeys: String, CodingKey {
    case season, episode, airDate = "air_date", airStamp = "air_stamp", name, nameRu = "name_ru", still
  }

  public init(season: Int, episode: Int, airDate: String, airStamp: String? = nil,
              name: String? = nil, nameRu: String? = nil, still: String? = nil) {
    self.name = name
    self.nameRu = nameRu
    self.still = still
    self.season = season
    self.episode = episode
    self.airDate = airDate
    self.airStamp = airStamp
  }

  /// Its name in the app's language, else in the other one; nil when it has none yet.
  public func title(language: MediaLanguage = .current) -> String? {
    (language == .ru ? [nameRu, name] : [name, nameRu]).lazy
      .compactMap { EpisodeTitle.meaningful($0, number: episode) }.first
  }

  /// The start of the viewer's day it comes out on: a US evening show with a known minute
  /// falls on the next day in Moscow; a day alone stays that day everywhere.
  public func day(calendar: Calendar = .current) -> Date? {
    if let airStamp, let date = try? Date(airStamp, strategy: .iso8601) {
      return calendar.startOfDay(for: date)
    }
    let parts = airDate.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone
    return gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
  }

  /// Out already: past its minute when that is known. A day alone is the day where the series
  /// comes out, not the viewer's: from the viewer's midnight «Король гольфа» 2×10 of 30 December
  /// counted as a new episode in Dubai half a day before Apple TV had it (Sasha, 2026-12-30).
  /// Such a day counts from its noon UTC, the hour TVmaze itself puts on an untimed streaming
  /// drop: the services' night drops are past by then.
  func isOut(now: Date, calendar: Calendar) -> Bool {
    outAt.map { $0 <= now } ?? false
  }

  /// The moment it counts as out from.
  var outAt: Date? { Self.outAt(airDate: airDate, airStamp: airStamp) }

  static func outAt(airDate: String, airStamp: String?) -> Date? {
    if let airStamp, let date = try? Date(airStamp, strategy: .iso8601) { return date }
    let parts = airDate.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = .gmt
    return utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
  }
}

/// What a series puts out next: the nearest day from today on, and everything of that day
/// (a season dropped whole is one entry, not ten).
public struct CalendarRelease: Hashable, Sendable {
  public let day: Date
  public let episodes: [CalendarEpisode]

  public static func next(of episodes: [CalendarEpisode], now: Date = Date(),
                          calendar: Calendar = .current) -> CalendarRelease? {
    all(of: episodes, now: now, calendar: calendar).first
  }

  /// Every coming day of the series, soonest first.
  public static func all(of episodes: [CalendarEpisode], now: Date = Date(),
                         calendar: Calendar = .current) -> [CalendarRelease] {
    let today = calendar.startOfDay(for: now)
    let coming = episodes.compactMap { episode in
      episode.day(calendar: calendar).flatMap { $0 >= today ? (day: $0, episode: episode) : nil }
    }
    return Dictionary(grouping: coming, by: \.day)
      .map { day, entries in
        CalendarRelease(day: day, episodes: entries.map(\.episode)
          .sorted { ($0.season, $0.episode) < ($1.season, $1.episode) })
      }
      .sorted { $0.day < $1.day }
  }
}

extension CatalogTitlesClient {
  /// A series is named as the worker names it back: `kinopub:82852`, `tmdb:tv/1396`.
  public typealias CalendarKnown = [String: CalendarAnswer]

  public struct CalendarAnswer: Codable, Sendable, Equatable {
    public let askedAt: Date
    public let episodes: [CalendarEpisode]
    /// How many episodes of each season came out before `episodes`, specials left out. Nil
    /// when the worker does not know.
    public let aired: [Int: Int]?
    /// The series' ids we know: `tmdb` («tv/1396»), `imdb` («tt0903747»), `kinopoisk`.
    public let ids: [String: String]?
    /// The year it began.
    public let year: Int?
    /// The newest episode out before `episodes`. Nil when there is none, the worker does not
    /// know, or the answer was kept from before it said.
    public let lastAired: LastAired?

    public struct LastAired: Codable, Sendable, Equatable {
      public let airDate: String
      public let airStamp: String?

      enum CodingKeys: String, CodingKey {
        case airDate = "air_date", airStamp = "air_stamp"
      }

      public init(airDate: String, airStamp: String? = nil) {
        self.airDate = airDate
        self.airStamp = airStamp
      }
    }

    public init(askedAt: Date, episodes: [CalendarEpisode], aired: [Int: Int]? = nil,
                ids: [String: String]? = nil, year: Int? = nil, lastAired: LastAired? = nil) {
      self.lastAired = lastAired
      self.askedAt = askedAt
      self.episodes = episodes
      self.aired = aired
      self.ids = ids
      self.year = year
    }

    /// How long each season is, those out and those announced together. Empty when what came
    /// out is not known: the listed ones alone would be a wrong count.
    public var seasonSummaries: [SeasonSummary] {
      guard let aired else { return [] }
      return episodes.reduce(into: aired) { $0[$1.season, default: 0] += 1 }
        .filter { $0.key > 0 && $0.value > 0 }
        .sorted { $0.key < $1.key }
        .map { SeasonSummary(seasonNumber: $0.key, episodeCount: $0.value) }
    }

    /// The next episode, dated as the title page's sources date it: the minute when it is
    /// known, else TMDB's day.
    public func nextEpisode(now: Date = Date(), calendar: Calendar = .current) -> EpisodeRef? {
      guard let next = episodes.first(where: { !$0.isOut(now: now, calendar: calendar) }) else { return nil }
      let minute = next.airStamp.flatMap { try? Date($0, strategy: .iso8601) }
      return EpisodeRef(seasonNumber: next.season, episodeNumber: next.episode, name: next.title(),
                        airDate: minute ?? TMDBSource.parseDate(next.airDate), hasAirTime: minute != nil)
    }

    /// When its newest episode came out, by the rule that counts an episode as out: «Подписки»
    /// stands the followed series by it, newest first (Sasha, 2026-12-30). An episode still
    /// to come never moves a series up.
    public func newestOut(now: Date = Date()) -> Date? {
      let listed = episodes.compactMap(\.outAt).filter { $0 <= now }
      let before = lastAired.flatMap { CalendarEpisode.outAt(airDate: $0.airDate, airStamp: $0.airStamp) }
      return (listed + [before].compactMap { $0 }).max()
    }

    /// When each of the episodes still to come counts as out, soonest first.
    public func comingOut(after now: Date = Date()) -> [Date] {
      episodes.compactMap(\.outAt).filter { $0 > now }.sorted()
    }

    /// How many episodes of each season are out by now, the listed ones included.
    public func released(now: Date = Date(), calendar: Calendar = .current) -> [Int: Int]? {
      guard let aired else { return nil }
      return episodes.reduce(into: aired) { counts, episode in
        if episode.isOut(now: now, calendar: calendar) { counts[episode.season, default: 0] += 1 }
      }
    }

    /// Episodes out and not among `watched` (season → episode numbers).
    public func unwatchedCount(watched: [Int: Set<Int>], now: Date = Date(),
                               calendar: Calendar = .current) -> Int? {
      released(now: now, calendar: calendar)?.reduce(0) { total, season in
        total + max(0, season.value - (watched[season.key]?.count ?? 0))
      }
    }
  }

  static let calendarBatch = 50
  private static let calendarKey = "v1/calendar/known/3"
  /// Kept before the answers had `lastAired`: drawn at once, asked anew.
  private static let olderCalendarKey = "v1/calendar/known/2"
  /// Dates move rarely; the worker's own copies live about as long.
  private static let calendarTTL: TimeInterval = 60 * 60 * 2

  /// Every answer kept from before, at any age: the page draws it at once.
  public func knownCalendar() async -> CalendarKnown {
    if let entry = await cache.entry(for: Self.calendarKey, ttl: .infinity) {
      return (try? JSONDecoder().decode(CalendarKnown.self, from: entry.payload)) ?? [:]
    }
    guard let entry = await cache.entry(for: Self.olderCalendarKey, ttl: .infinity),
          let older = try? JSONDecoder().decode(CalendarKnown.self, from: entry.payload) else { return [:] }
    return older.mapValues {
      CalendarAnswer(askedAt: .distantPast, episodes: $0.episodes, aired: $0.aired, ids: $0.ids, year: $0.year)
    }
  }

  /// `known` with the series among `refs` that were never asked, or not lately, asked anew,
  /// 50 a request. A series the worker could not answer keeps what it had.
  public func refreshedCalendar(_ refs: [String], known: CalendarKnown, force: Bool = false,
                                now: Date = Date()) async -> CalendarKnown {
    let wanted = Array(Set(refs)).sorted()
    let due = wanted.filter { ref in
      force || known[ref].map { now.timeIntervalSince($0.askedAt) > Self.calendarTTL } ?? true
    }
    guard !due.isEmpty else { return known }
    // Unfollowed series leave with the next answer.
    let kept = Set(wanted)
    var out = known.filter { kept.contains($0.key) }
    let slices = stride(from: 0, to: due.count, by: Self.calendarBatch).map {
      Array(due[$0..<min($0 + Self.calendarBatch, due.count)])
    }
    await withTaskGroup(of: [CalendarBody.Row]?.self) { group in
      for slice in slices { group.addTask { [self] in await fetchCalendar(slice) } }
      for await rows in group {
        for row in rows ?? [] { out[row.query] = CalendarAnswer(askedAt: now, episodes: row.episodes, aired: row.aired,
                                                              ids: row.ids, year: row.year,
                                                              lastAired: row.lastAired) }
      }
    }
    if let payload = try? JSONEncoder().encode(out) {
      await cache.store(MetadataCache.Entry(payload: payload), for: Self.calendarKey)
    }
    return out
  }

  struct CalendarBody: Decodable {
    struct Row: Decodable {
      let query: String
      let episodes: [CalendarEpisode]
      let aired: [Int: Int]?
      let ids: [String: String]?
      let year: Int?
      let lastAired: CalendarAnswer.LastAired?

      enum CodingKeys: String, CodingKey {
        case query, episodes, aired, ids, year, lastAired = "last_aired"
      }
    }
    let results: [Row]
  }

  private func fetchCalendar(_ refs: [String]) async -> [CalendarBody.Row]? {
    guard let base = configuration.proxyBaseURL,
          var components = URLComponents(url: base.appending(path: "v1/calendar"), resolvingAgainstBaseURL: false)
    else { return nil }
    components.queryItems = ["kinopub", "tmdb"].compactMap { source in
      let values = refs.filter { $0.hasPrefix("\(source):") }.map { String($0.dropFirst(source.count + 1)) }
      return values.isEmpty ? nil : URLQueryItem(name: source, value: values.joined(separator: ","))
    }
    guard let url = components.url, let data = try? await client.getData(url: url) else { return nil }
    return (try? JSONDecoder().decode(CalendarBody.self, from: data))?.results
  }
}
