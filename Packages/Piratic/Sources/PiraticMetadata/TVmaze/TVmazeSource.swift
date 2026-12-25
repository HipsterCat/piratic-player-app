import Foundation

/// Whether the viewer has TVmaze switched on in Settings › Integrations.
public protocol TVmazeAccessProviding: Sendable {
  var isTVmazeEnabled: Bool { get }
}

/// TVmaze through our worker's `GET /v1/tvmaze/show?imdb=` or `?tmdb=tv/…` (kept there 6 h, 3 days
/// for an ended show). Keyless (Sasha, 2026-11-29).
///
/// What it is for: the minute each episode airs (`airstamp`, in UTC from the channel's
/// own time zone). TMDB gives only a calendar day, and for a US evening show that is
/// the day before the one a viewer in Moscow can watch it. TVmaze's times go over
/// TMDB's dates (`TVmazeOverlay`); where TMDB has no episodes at all, TVmaze's names,
/// descriptions and stills stand in for them.
public final class TVmazeSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .tvmaze

  public var isConfigured: Bool { configuration.isConfigured && access.isTVmazeEnabled }

  private let configuration: MetadataConfiguration
  private let access: TVmazeAccessProviding
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60

  public init(configuration: MetadataConfiguration,
              access: TVmazeAccessProviding,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.access = access
    self.client = client
    self.cache = cache
  }

  /// How the worker is asked: by IMDb id, else by TMDB id, which it answers from the TVmaze id
  /// our title holds — set by hand in Title IDs, or found (Sasha 2026-12-25, «Подслушано в
  /// Выборге»: no IMDb id anywhere, so its TVmaze id did nothing).
  static func lookup(for identity: MediaIdentity) -> URLQueryItem? {
    guard identity.isSeries else { return nil }
    if let imdb = identity.imdb, !imdb.isEmpty { return URLQueryItem(name: "imdb", value: imdb) }
    if let tmdb = identity.linkedTMDB, tmdb.hasPrefix("tv/") { return URLQueryItem(name: "tmdb", value: tmdb) }
    return nil
  }

  /// The show, or nil when it is not a series, has no id to ask by, or TVmaze does not know it.
  public func show(for identity: MediaIdentity) async -> (show: TVmazeShow?, debug: SourceDebugEntry) {
    guard let base = configuration.proxyBaseURL else {
      return (nil, Self.debug(url: "(no proxy)", ok: false, body: "Worker URL is not configured."))
    }
    guard let lookup = Self.lookup(for: identity), let value = lookup.value else {
      return (nil, Self.debug(url: "(no id)", ok: false, body: "Skipped — not a series, or no IMDb or TMDB id."))
    }
    var components = URLComponents(url: base.appending(path: "v1/tvmaze/show"), resolvingAgainstBaseURL: false)
    components?.queryItems = [lookup]
    guard let url = components?.url else { return (nil, Self.debug(url: "(bad url)", ok: false, body: "")) }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "tvmaze/\(lookup.name)/\(value)", ttl: Self.ttl, serveStale: true) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url))
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, !entry.isNegative,
          let show = try? client.decode(TVmazeShow.self, from: entry.payload) else {
      return (nil, Self.debug(url: url.absoluteString, ok: false,
                              body: entry == nil ? "No response." : "TVmaze does not know this show.",
                              elapsed: elapsed))
    }
    return (show, Self.debug(url: url.absoluteString, ok: true,
                             body: String(data: entry.payload.prefix(16 * 1024), encoding: .utf8) ?? "",
                             elapsed: elapsed))
  }

  /// Next and last episode with their times, and the show's page. The schedule itself is
  /// laid over the other sources' by `MetadataService` (`TVmazeOverlay`), not merged.
  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard isConfigured else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    meta.attribution.insert(.tvmaze)
    let (show, debug) = await show(for: identity)
    meta.debugLog = [debug]
    guard let show else { return meta }
    meta.tvmaze = show
    meta.nextEpisode = show.next.flatMap(TVmazeOverlay.ref)
    meta.lastEpisode = show.previous.flatMap(TVmazeOverlay.ref)
    return meta
  }

  /// One season from TVmaze alone: what the episode list falls back to when no other
  /// source has it.
  public func schedule(for identity: MediaIdentity, season: Int) async throws -> [EpisodeSchedule] {
    guard isConfigured, let show = await show(for: identity).show else { return [] }
    return show.episodes.filter { $0.season == season }.map { TVmazeOverlay.schedule($0, network: show.network) }
  }

  private static func debug(url: String, ok: Bool, body: String, elapsed: Int? = nil) -> SourceDebugEntry {
    SourceDebugEntry(source: .tvmaze, endpoint: "v1/tvmaze/show", url: url, proxied: true,
                     succeeded: ok, responseBody: body, elapsedMilliseconds: elapsed)
  }
}

/// The worker's `/v1/tvmaze/show` answer.
public struct TVmazeShow: Decodable, Sendable, Hashable {
  public struct Episode: Decodable, Sendable, Hashable {
    public let id: Int
    public let season: Int
    public let number: Int
    public let name: String?
    public let airdate: String?
    /// «21:00» on the channel's clock; empty when TVmaze does not know the minute — then
    /// `airstamp` is a stand-in noon UTC (every Paramount+ drop says 12:00Z), not a time.
    public let airtime: String?
    public let airstamp: String?
    public let runtime: Int?
    public let image: String?
    public let summary: String?
    /// TVmaze's viewers' average, 0…10 (the worker's `rating`); nil when nobody rated it.
    public let rating: Double?
  }

  public let id: Int
  public let url: String?
  public let name: String?
  public let status: String?
  public let timezone: String?
  /// The channel or service: «Paramount+», «HBO».
  public let network: String?
  public let next: Episode?
  public let previous: Episode?
  public let episodes: [Episode]
  /// Every season TVmaze lists, announced ones too. Absent in copies the worker kept
  /// from before it sent them.
  public let seasons: [Season]?

  public struct Season: Decodable, Sendable, Hashable {
    public let number: Int
    public let name: String?
    public let episodeOrder: Int?
    /// «2027-02-04», or nil while TVmaze knows no day.
    public let premiereDate: String?
    /// The year the season page announces when there is no day (worker reads it there).
    public let premiereYear: Int?
    public let image: String?
  }
}

/// TVmaze laid over what TMDB (through the title card or directly) already said.
///
/// The two number seasons the same way for nearly every show, but not all (anime,
/// split seasons). So TVmaze only speaks for an episode when its numbering is shown to
/// agree: the same season and episode number with a day no more than two apart. Then
/// its time replaces TMDB's midnight, and it fills a name, description or still TMDB
/// left empty (never the runtime: TVmaze's is a broadcast slot). Where TMDB has no episodes at all, TVmaze's are used as they are.
public enum TVmazeOverlay {
  /// The day apart a matching episode may be: TMDB's date is the channel's calendar day,
  /// TVmaze's the instant, which for a US evening show is the next day in UTC.
  static let toleranceDays: TimeInterval = 2 * 24 * 3600

  private nonisolated(unsafe) static let stampFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()

  private static let dayFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }()

  /// The airstamp when TVmaze knows the minute; else the bare date (the viewer's
  /// midnight of the channel's day). A streaming drop has no `airtime`, and its airstamp
  /// is then noon UTC by convention — said as a time it read «пт в 16:00» in Dubai for an
  /// episode nobody had timed (Sasha 2026-12-02).
  static func airDate(_ episode: TVmazeShow.Episode) -> (date: Date, exact: Bool)? {
    let timed = episode.airtime?.trimmingCharacters(in: .whitespaces).isEmpty == false
    if timed, let stamp = episode.airstamp, let date = stampFormatter.date(from: stamp) { return (date, true) }
    if let day = episode.airdate, let date = dayFormatter.date(from: day) { return (date, false) }
    if let stamp = episode.airstamp, let date = stampFormatter.date(from: stamp) { return (date, false) }
    return nil
  }

  static func ref(_ episode: TVmazeShow.Episode) -> EpisodeRef? {
    let air = airDate(episode)
    return EpisodeRef(seasonNumber: episode.season, episodeNumber: episode.number,
                      name: title(episode.name), airDate: air?.date, hasAirTime: air?.exact ?? false)
  }

  static func schedule(_ episode: TVmazeShow.Episode, network: String? = nil) -> EpisodeSchedule {
    let air = airDate(episode)
    var row = EpisodeSchedule(
      episodeNumber: episode.number,
      seasonNumber: episode.season,
      name: title(episode.name),
      overview: nonEmpty(episode.summary),
      airDate: air?.date,
      runtime: episode.runtime,
      still: episode.image.flatMap(URL.init(string:))
    )
    row.hasAirTime = air?.exact ?? false
    // Named as TVmaze's, so the episode Info never calls it TMDB's.
    if let air { row.airDates = [airDateEntry(air, network: network)] }
    if row.overview != nil { row.overviewSource = "TVmaze" }
    row.tvmazeRating = score(episode.rating)
    return row
  }

  static func airDateEntry(_ air: (date: Date, exact: Bool), network: String?) -> EpisodeAirDate {
    EpisodeAirDate(source: "TVmaze", network: network, date: air.date, hasTime: air.exact)
  }

  /// `rows` with TVmaze's times and gaps filled where the numbering agrees.
  public static func overlay(_ rows: [EpisodeSchedule], with show: TVmazeShow) -> [EpisodeSchedule] {
    let byNumber = Dictionary(show.episodes.map { ("\($0.season):\($0.number)", $0) },
                              uniquingKeysWith: { first, _ in first })
    return rows.map { row in
      guard let episode = byNumber["\(row.seasonNumber):\(row.episodeNumber)"],
            let air = airDate(episode), agrees(row.airDate, air.date) else { return row }
      var merged = row
      // Both days side by side for the episode Info, TMDB's first.
      if merged.airDates.isEmpty, let own = row.airDate {
        merged.airDates = [EpisodeAirDate(source: "TMDB", date: own, hasTime: row.hasAirTime)]
      }
      merged.airDates.removeAll { $0.source == "TVmaze" }
      merged.airDates.append(airDateEntry(air, network: show.network))
      if air.exact {
        merged.airDate = air.date
        merged.hasAirTime = true
      } else {
        // An untimed TVmaze day is a streaming drop: the service's own day, and it wins
        // over TMDB's either way. TMDB keeps a show's broadcast day days after the drop,
        // and kino.pub follows the drop (Dexter: Resurrection — Paramount+ on Friday,
        // Showtime on Sunday); and for Apple TV it gives the US Tuesday evening of a
        // Wednesday release — «Новая серия сегодня» a day early (Stick 2x08, Sasha
        // 2026-12-15: «выходит по средам»; TVmaze and MyShows both say Wednesday).
        merged.airDate = air.date
        merged.hasAirTime = false
      }
      if merged.name == nil { merged.name = title(episode.name) }
      if merged.overview == nil {
        merged.overview = nonEmpty(episode.summary)
        if merged.overview != nil { merged.overviewSource = "TVmaze" }
      }
      if merged.still == nil { merged.still = episode.image.flatMap(URL.init(string:)) }
      // TVmaze's viewers' score for the episode Info and the episode hero (Sasha 2026-12-14).
      if merged.tvmazeRating == nil { merged.tvmazeRating = score(episode.rating) }
      // Never TVmaze's runtime: for a broadcast show it is the slot with ads (CBS's 60 for
      // a 43-minute episode). Filling TMDB's gap with it made the episode's runtime
      // disagree with kino.pub's file, so the grid match left the episode kino.pub has as
      // a «Недоступно» card beside the playable one (Cupertino 1x08, Sasha 2026-12-09).
      return merged
    }
  }

  private static func startOfDay(_ date: Date) -> Date { Calendar.current.startOfDay(for: date) }

  /// A TVmaze average on its 0…10 scale; 0 is «nobody rated it».
  static func score(_ value: Double?) -> Double? {
    value.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }
  }

  /// Whether a TMDB row and TVmaze agree on when an episode airs. A row with no date
  /// cannot disagree.
  static func agrees(_ tmdb: Date?, _ tvmaze: Date) -> Bool {
    guard let tmdb else { return true }
    return abs(tmdb.timeIntervalSince(tvmaze)) <= toleranceDays
  }

  /// Whether TVmaze numbers this show's episodes the way `schedule` does: some episode
  /// both list airs within the tolerance, and none of them is days apart.
  public static func numberingAgrees(_ schedule: [Int: [EpisodeSchedule]], with show: TVmazeShow) -> Bool {
    let byNumber = Dictionary(show.episodes.map { ("\($0.season):\($0.number)", $0) },
                              uniquingKeysWith: { first, _ in first })
    var matched = 0
    var mismatched = 0
    for row in schedule.values.joined() {
      guard let tmdb = row.airDate, let episode = byNumber["\(row.seasonNumber):\(row.episodeNumber)"],
            let air = airDate(episode) else { continue }
      if agrees(tmdb, air.date) { matched += 1 } else { mismatched += 1 }
    }
    return matched > 0 && mismatched * 5 <= matched
  }

  /// The whole title: schedule, next and last episode. TVmaze alone when nothing else
  /// had episodes; laid over the others when its numbering agrees; left out otherwise.
  public static func apply(_ show: TVmazeShow, to meta: inout TitleMetadata, now: Date = Date()) {
    // By TMDB's own last episode, so before TVmaze's replaces it.
    let added = missingSeasons(show, in: meta)
    layOver(show, on: &meta)
    add(added, of: show, to: &meta, now: now)
    correctStatus(&meta, show: show, addedSeasons: !added.isEmpty, now: now)
  }

  private static func layOver(_ show: TVmazeShow, on meta: inout TitleMetadata) {
    let hasOwnEpisodes = meta.schedule.values.contains { !$0.isEmpty }
    if !hasOwnEpisodes {
      meta.schedule = Dictionary(grouping: show.episodes.map { schedule($0, network: show.network) },
                                 by: \.seasonNumber)
      if let next = show.next.flatMap(ref) { meta.nextEpisode = keepingName(next, meta.nextEpisode) }
      if let last = show.previous.flatMap(ref) { meta.lastEpisode = keepingName(last, meta.lastEpisode) }
      meta.announcedSeasons = announced(show)
      return
    }
    guard numberingAgrees(meta.schedule, with: show) else { return }
    meta.announcedSeasons = announced(show)
    for (season, rows) in meta.schedule {
      meta.schedule[season] = overlay(rows, with: show)
    }
    if let next = show.next.flatMap(ref) { meta.nextEpisode = keepingName(next, meta.nextEpisode) }
    if let last = show.previous.flatMap(ref) { meta.lastEpisode = keepingName(last, meta.lastEpisode) }
  }

  /// TVmaze's dated seasons that follow everything TMDB has: TMDB lists the later season of
  /// some anime as a series of its own and calls the first one ended (Twisted-Wonderland 2,
  /// Sasha 2026-12-23: «окончен» beside «Новый сезон», and no day on the new episode).
  ///
  /// Only when TVmaze has TMDB's last aired episode under the same number, as the last of
  /// its season, and the season starts after it. A run TMDB keeps as one long season and
  /// TVmaze splits fails that, so nothing is counted twice.
  static func missingSeasons(_ show: TVmazeShow, in meta: TitleMetadata) -> [Int: [TVmazeShow.Episode]] {
    guard !meta.usesEpisodeGroupSeasons, let last = meta.lastEpisode, let lastDay = last.airDate,
          meta.seasonSummaries.contains(where: { $0.seasonNumber == last.seasonNumber }),
          let same = show.episodes.first(where: {
            $0.season == last.seasonNumber && $0.number == last.episodeNumber
          }),
          let sameAir = airDate(same), agrees(lastDay, sameAir.date),
          !show.episodes.contains(where: { $0.season == same.season && $0.number > same.number })
    else { return [:] }
    // A season TMDB dates, or has a dated episode of, is TMDB's to tell.
    var known = Set(meta.seasonSummaries.filter { $0.airDate != nil }.map(\.seasonNumber))
    known.formUnion(meta.schedule.filter { $0.value.contains { $0.airDate != nil } }.keys)
    let later = Dictionary(grouping: show.episodes.filter { $0.season > last.seasonNumber }, by: \.season)
    return later.filter { season, episodes in
      guard !known.contains(season), let first = episodes.compactMap({ airDate($0)?.date }).min() else { return false }
      return first > sameAir.date
    }
  }

  private static func add(_ seasons: [Int: [TVmazeShow.Episode]], of show: TVmazeShow,
                          to meta: inout TitleMetadata, now: Date) {
    for (number, episodes) in seasons.sorted(by: { $0.key < $1.key }) {
      let listed = show.seasons?.first { $0.number == number }
      let count = max(episodes.count, listed?.episodeOrder ?? 0)
      let premiere = episodes.compactMap { airDate($0)?.date }.min()
      var before = 0
      if let index = meta.seasonSummaries.firstIndex(where: { $0.seasonNumber == number }) {
        before = meta.seasonSummaries[index].episodeCount ?? 0
        meta.seasonSummaries[index].airDate = premiere
        meta.seasonSummaries[index].episodeCount = max(before, count)
      } else {
        meta.seasonSummaries.append(SeasonSummary(
          seasonNumber: number, name: nonEmpty(listed?.name), episodeCount: count, airDate: premiere,
          poster: listed?.image.flatMap(URL.init(string:))))
        meta.numberOfSeasons = meta.numberOfSeasons.map { $0 + 1 }
      }
      meta.numberOfEpisodes = meta.numberOfEpisodes.map { $0 + max(0, count - before) }
      // Rows the source had without days got them from `overlay`; the rest are TVmaze's.
      // Without any schedule of its own the page asks for a season when it needs it.
      if !meta.schedule.isEmpty {
        let rows = meta.schedule[number] ?? []
        let have = Set(rows.map(\.episodeNumber))
        meta.schedule[number] = rows + episodes.filter { !have.contains($0.number) }
          .map { schedule($0, network: show.network) }
      }
      if let aired = episodes.compactMap({ airDate($0)?.date }).filter({ $0 <= now }).max() {
        meta.lastAirDate = max(meta.lastAirDate ?? aired, aired)
      }
    }
  }

  /// «Ended» cannot stand while an episode is still to come, whoever says so.
  private static func correctStatus(_ meta: inout TitleMetadata, show: TVmazeShow,
                                    addedSeasons: Bool, now: Date) {
    guard ["ended", "canceled", "cancelled"].contains(meta.status?.lowercased() ?? "") else { return }
    guard meta.hasEpisodeAhead(now: now) || (addedSeasons && show.status == "Running") else { return }
    meta.status = "Returning Series"
    meta.inProduction = true
  }

  /// Seasons past every one that has aired an episode: listed by TVmaze, with no aired
  /// episode yet. The day is TVmaze's premiere date when it knows one.
  static func announced(_ show: TVmazeShow, now: Date = Date()) -> [SeasonSummary] {
    let today = startOfDay(now)
    let aired = show.episodes.filter { episode in
      guard let air = airDate(episode) else { return false }
      return startOfDay(air.date) <= today
    }
    let lastAired = aired.map(\.season).max() ?? 0
    return (show.seasons ?? [])
      .filter { $0.number > lastAired }
      .sorted { $0.number < $1.number }
      .map { season in
        SeasonSummary(seasonNumber: season.number,
                      name: nonEmpty(season.name),
                      episodeCount: season.episodeOrder.flatMap { $0 > 0 ? $0 : nil },
                      airDate: season.premiereDate.flatMap(day),
                      poster: season.image.flatMap(URL.init(string:)),
                      premiereYear: season.premiereYear)
      }
  }

  /// «2027-02-04» as that day's start in the viewer's calendar.
  private static func day(_ raw: String) -> Date? {
    let parts = raw.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = Calendar.current.timeZone
    return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
  }

  /// TVmaze's episode and time, with the name the other source gave the same episode
  /// (TMDB's is in the viewer's language; TVmaze's is English).
  private static func keepingName(_ tvmaze: EpisodeRef, _ other: EpisodeRef?) -> EpisodeRef {
    var ref = tvmaze
    if let other, other.seasonNumber == tvmaze.seasonNumber, other.episodeNumber == tvmaze.episodeNumber,
       let name = other.name {
      ref.name = name
    }
    return ref
  }

  /// An episode's name; nil for TVmaze's stand-in «TBA» of one not named yet.
  private static func title(_ raw: String?) -> String? {
    guard let name = nonEmpty(raw), !["TBA", "TBD"].contains(name.uppercased()) else { return nil }
    return name
  }

  private static func nonEmpty(_ raw: String?) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    return raw
  }
}
