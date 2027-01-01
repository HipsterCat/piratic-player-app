import Foundation
import PiraticLogging

/// Whether the viewer keeps a skip-times source on in Settings › Integrations.
public protocol SkipTimesAccessProviding: Sendable {
  func isEnabled(_ source: MetadataSourceID) -> Bool
}

/// SkipDB (skipdb.tv), the open skip-times database: intro, recap, outro and preview of
/// an episode or a film by IMDb id. Reading needs no key. With the stream's runtime in
/// seconds it picks the submission for this cut and shifts the times to it.
///
/// `GET https://api.skipdb.tv/api/segments?imdb_id=tt…&season=&episode=&duration=<s>`
/// answers `{segments: {intro, recap, outro, preview}}`, each null or
/// `{start_ms, end_ms, confidence, …}` (skipdb.tv/docs, 2026-11-09). Data under ODbL 1.0:
/// shown with attribution on the source's Settings page (Sasha, 2026-11-09).
public final class SkipDBSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .skipDB
  public var isConfigured: Bool { access.isEnabled(.skipDB) }

  public static let baseURL = URL(string: "https://api.skipdb.tv/api/segments")!

  private let access: SkipTimesAccessProviding
  private let session: URLSession
  private let cache: MetadataCache

  public init(access: SkipTimesAccessProviding, session: URLSession = .shared,
              cache: MetadataCache = MetadataCache()) {
    self.access = access
    self.session = session
    self.cache = cache
  }

  public func segments(for identity: MediaIdentity, season: Int?, episode: Int?,
                       durationMs: Int?) async throws -> SkipSegments? {
    guard isConfigured else { throw MetadataError.notConfigured }
    guard let url = Self.url(identity: identity, season: season, episode: episode, durationMs: durationMs)
    else { return nil }
    let entry = await cache.deduped(key: "skipdb/\(url.query ?? "")", ttl: SkipTimes.ttl, serveStale: true,
                                     staleBudget: SkipTimes.staleBudget) { [session] in
      await SkipTimes.get(url, session: session)
    }
    guard let entry, !entry.isNegative,
          let dto = try? SkipTimes.decoder.decode(SkipDBResponseDTO.self, from: entry.payload) else { return nil }
    let result = Self.segments(from: dto)
    return result.isEmpty ? nil : result
  }

  static func url(identity: MediaIdentity, season: Int?, episode: Int?, durationMs: Int?) -> URL? {
    guard let imdb = identity.imdb, imdb.hasPrefix("tt") else { return nil }
    var items = [URLQueryItem(name: "imdb_id", value: imdb)]
    if let season, let episode {
      items.append(URLQueryItem(name: "season", value: String(season)))
      items.append(URLQueryItem(name: "episode", value: String(episode)))
    }
    // Whole seconds: SkipDB asks for them (better CDN hits than milliseconds).
    if let durationMs, durationMs > 0 {
      items.append(URLQueryItem(name: "duration", value: String(durationMs / 1000)))
    }
    var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
    components?.queryItems = items
    return components?.url
  }

  static func segments(from dto: SkipDBResponseDTO) -> SkipSegments {
    func segment(_ raw: SkipDBResponseDTO.Segment?) -> SkipSegments.Segment? {
      guard let raw, let start = raw.startMs else { return nil }
      return SkipSegments.Segment(startMs: start, endMs: raw.endMs, source: .skipDB)
    }
    var result = SkipSegments()
    result[.intro] = segment(dto.segments?.intro)
    result[.recap] = segment(dto.segments?.recap)
    result[.credits] = segment(dto.segments?.outro)
    result[.preview] = segment(dto.segments?.preview)
    return result
  }
}

/// TheIntroDB (theintrodb.org): intro, recap, credits and preview, read without a key
/// (5 000 calls a day per address). Its data is not open, so it only fills what SkipDB
/// has not got.
///
/// `GET https://api.theintrodb.org/v4/media?imdb_id=tt…&season=&episode=&duration_ms=`
/// answers arrays per kind of `{start_ms, end_ms}`; a null start is the beginning, a null
/// end the end of the stream (the `theintrodb` npm SDK 4.0.0, 2026-11-09).
public final class TheIntroDBSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .introdb
  public var isConfigured: Bool { access.isEnabled(.introdb) }

  public static let baseURL = URL(string: "https://api.theintrodb.org/v4/media")!

  private let access: SkipTimesAccessProviding
  private let session: URLSession
  private let cache: MetadataCache

  public init(access: SkipTimesAccessProviding, session: URLSession = .shared,
              cache: MetadataCache = MetadataCache()) {
    self.access = access
    self.session = session
    self.cache = cache
  }

  public func segments(for identity: MediaIdentity, season: Int?, episode: Int?,
                       durationMs: Int?) async throws -> SkipSegments? {
    guard isConfigured else { throw MetadataError.notConfigured }
    guard let url = Self.url(identity: identity, season: season, episode: episode, durationMs: durationMs)
    else { return nil }
    let entry = await cache.deduped(key: "theintrodb/\(url.query ?? "")", ttl: SkipTimes.ttl, serveStale: true,
                                     staleBudget: SkipTimes.staleBudget) { [session] in
      await SkipTimes.get(url, session: session)
    }
    guard let entry, !entry.isNegative,
          let dto = try? SkipTimes.decoder.decode(TheIntroDBMediaDTO.self, from: entry.payload) else { return nil }
    let result = Self.segments(from: dto)
    return result.isEmpty ? nil : result
  }

  static func url(identity: MediaIdentity, season: Int?, episode: Int?, durationMs: Int?) -> URL? {
    guard let imdb = identity.imdb, imdb.hasPrefix("tt") else { return nil }
    var items = [URLQueryItem(name: "imdb_id", value: imdb)]
    if let season, let episode {
      items.append(URLQueryItem(name: "season", value: String(season)))
      items.append(URLQueryItem(name: "episode", value: String(episode)))
      // Only single episodes take a runtime (the SDK's own check).
      if let durationMs, durationMs > 0 {
        items.append(URLQueryItem(name: "duration_ms", value: String(durationMs)))
      }
    }
    var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
    components?.queryItems = items
    return components?.url
  }

  static func segments(from dto: TheIntroDBMediaDTO) -> SkipSegments {
    func segment(_ list: [TheIntroDBMediaDTO.Segment]?) -> SkipSegments.Segment? {
      // The best supported one first when the source says how sure it is.
      let best = list?.max { ($0.confidence ?? 0, $0.submissionCount ?? 0) < ($1.confidence ?? 0, $1.submissionCount ?? 0) }
      guard let best, best.startMs != nil || best.endMs != nil else { return nil }
      return SkipSegments.Segment(startMs: best.startMs ?? 0, endMs: best.endMs, source: .introdb)
    }
    var result = SkipSegments()
    result[.intro] = segment(dto.intro)
    result[.recap] = segment(dto.recap)
    result[.credits] = segment(dto.credits)
    result[.preview] = segment(dto.preview)
    return result
  }
}

/// IntroDB (introdb.app): intro, recap and end credits of episodes, end credits of films,
/// by IMDb id. Reading needs no key; the live data is also exported daily under ODbL 1.0
/// (introdb.app/docs/terms, 2026-11-29). It has no runtime matching, so it comes after
/// SkipDB, which fits its times to the stream.
///
/// `GET https://api.introdb.app/segments?imdb_id=tt…&season=&episode=` (films:
/// `&is_movie=true`) answers `{intro, recap, outro, post_credits}`, each null or
/// `{start_ms, end_ms, confidence, submission_count, …}`, plus `no_intro` / `no_recap` /
/// `no_outro` when the community confirmed there is none (api.introdb.app/openapi.json,
/// measured on Breaking Bad S1E2, 2026-11-29). A post-credits scene is something to
/// watch, not to skip: it is not read.
///
/// Кинопаб passes the same answers on at `/api2/introdb/segments` of its API hosts, with no
/// sign-in (compared on four titles, 2027-01-01): asked only when IntroDB itself does not
/// answer. «Nothing known» is an answer.
public final class IntroDBAppSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .introDBApp
  public var isConfigured: Bool { access.isEnabled(.introDBApp) }

  public static let baseURL = URL(string: "https://api.introdb.app/segments")!
  /// How long IntroDB gets before the mirror is asked: both fit in the time the player waits
  /// for skip times (`MetadataService.skipSourceDeadline`).
  static let timeoutBeforeMirror: TimeInterval = 2.5

  private let access: SkipTimesAccessProviding
  /// The API host in use, read anew for each request.
  private let mirrorHost: (@Sendable () -> URL?)?
  private let session: URLSession
  private let cache: MetadataCache

  public init(access: SkipTimesAccessProviding, mirrorHost: (@Sendable () -> URL?)? = nil,
              session: URLSession = .shared, cache: MetadataCache = MetadataCache()) {
    self.access = access
    self.mirrorHost = mirrorHost
    self.session = session
    self.cache = cache
  }

  public func segments(for identity: MediaIdentity, season: Int?, episode: Int?,
                       durationMs: Int?) async throws -> SkipSegments? {
    guard isConfigured else { throw MetadataError.notConfigured }
    guard let url = Self.url(identity: identity, season: season, episode: episode) else { return nil }
    let entry = await cache.deduped(key: "introdbapp/\(url.query ?? "")", ttl: SkipTimes.ttl, serveStale: true,
                                     staleBudget: SkipTimes.staleBudget) { [session, mirrorHost] in
      guard let mirrorHost else { return await SkipTimes.get(url, session: session) }
      if let entry = await SkipTimes.send(URLRequest(url: url, timeoutInterval: Self.timeoutBeforeMirror),
                                          session: session) { return entry }
      guard let host = mirrorHost() else { return nil }
      var request = URLRequest(url: Self.mirrorURL(of: url, host: host), timeoutInterval: 8)
      request.httpShouldHandleCookies = false
      // Only IntroDB's own answer about this title: a host without the route sends its 404
      // page, which says nothing about the episode and must not be kept as «nothing known».
      guard let entry = await SkipTimes.send(request, session: session), !entry.isNegative,
            let dto = try? SkipTimes.decoder.decode(IntroDBAppResponseDTO.self, from: entry.payload),
            dto.imdbId == identity.imdb else { return nil }
      return entry
    }
    guard let entry, !entry.isNegative,
          let dto = try? SkipTimes.decoder.decode(IntroDBAppResponseDTO.self, from: entry.payload) else { return nil }
    let result = Self.segments(from: dto, durationMs: durationMs)
    return result.isEmpty ? nil : result
  }

  static func url(identity: MediaIdentity, season: Int?, episode: Int?) -> URL? {
    guard let imdb = identity.imdb, imdb.hasPrefix("tt") else { return nil }
    var items = [URLQueryItem(name: "imdb_id", value: imdb)]
    if let season, let episode {
      items.append(URLQueryItem(name: "season", value: String(season)))
      items.append(URLQueryItem(name: "episode", value: String(episode)))
    } else {
      items.append(URLQueryItem(name: "is_movie", value: "true"))
    }
    var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
    components?.queryItems = items
    return components?.url
  }

  static func mirrorURL(of url: URL, host: URL) -> URL {
    host.appending(path: "api2/introdb/segments")
      .appending(queryItems: URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
  }

  /// Credits whose end lands within 10 s of the stream's end run to the end (SkipDB snaps
  /// the same way), so the player can treat them as closing credits.
  static func segments(from dto: IntroDBAppResponseDTO, durationMs: Int?) -> SkipSegments {
    func segment(_ raw: IntroDBAppResponseDTO.Segment?, snapsToEnd: Bool = false) -> SkipSegments.Segment? {
      guard let raw, let start = raw.startMs else { return nil }
      var end = raw.endMs
      if snapsToEnd, let durationMs, let value = end, abs(durationMs - value) <= 10_000 { end = nil }
      if let durationMs, durationMs > 0, start >= durationMs { return nil }
      return SkipSegments.Segment(startMs: start, endMs: end, source: .introDBApp)
    }
    var result = SkipSegments()
    result[.intro] = segment(dto.intro)
    result[.recap] = segment(dto.recap)
    result[.credits] = segment(dto.outro, snapsToEnd: true)
    return result
  }
}

enum SkipTimes {
  /// Times change rarely once approved, but a new episode gets its first ones in the days
  /// after it airs: six hours keeps one episode to a few calls a day and lets a later
  /// sitting see what was added. Past it the source is asked again and waited for up to
  /// `staleBudget`; the copy on disk answers only when the source is slow or down
  /// (Sasha, 2026-12-13: a backup for when they do not answer). Serving the copy at once
  /// kept an episode started before its credits were timed without them (2026-12-21).
  static let ttl: TimeInterval = 60 * 60 * 6
  static let staleBudget: Duration = .seconds(4)

  static var decoder: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return decoder
  }

  /// The body on 200; a negative entry on 404 (nothing known), nil on anything else so a
  /// failed call is asked again next time.
  static func get(_ url: URL, session: URLSession) async -> MetadataCache.Entry? {
    await send(URLRequest(url: url, timeoutInterval: 8), session: session)
  }

  /// Any request (GraphQL POSTs too), answered the same way as `get`.
  static func send(_ request: URLRequest, session: URLSession) async -> MetadataCache.Entry? {
    var request = request
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Piratic/1.0 (https://github.com/HipsterCat/piratic-player-app)",
                     forHTTPHeaderField: "User-Agent")
    guard let (data, response) = try? await session.resolvedData(for: request),
          let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
    switch status {
    case 200: return MetadataCache.Entry(payload: data)
    case 404: return MetadataCache.Entry(payload: Data(), isNegative: true)
    default: return nil
    }
  }
}

// MARK: - DTOs

struct SkipDBResponseDTO: Decodable {
  struct Segment: Decodable {
    let startMs: Int?
    let endMs: Int?
    let confidence: Double?
  }
  struct Segments: Decodable {
    let intro: Segment?
    let recap: Segment?
    let outro: Segment?
    let preview: Segment?
  }
  let segments: Segments?
}

struct IntroDBAppResponseDTO: Decodable {
  struct Segment: Decodable {
    let startMs: Int?
    let endMs: Int?
    let confidence: Double?
    let submissionCount: Int?
  }
  let imdbId: String?
  let intro: Segment?
  let recap: Segment?
  let outro: Segment?
}

struct TheIntroDBMediaDTO: Decodable {
  struct Segment: Decodable {
    let startMs: Int?
    let endMs: Int?
    let confidence: Double?
    let submissionCount: Int?
  }
  let intro: [Segment]?
  let recap: [Segment]?
  let credits: [Segment]?
  let preview: [Segment]?
}
