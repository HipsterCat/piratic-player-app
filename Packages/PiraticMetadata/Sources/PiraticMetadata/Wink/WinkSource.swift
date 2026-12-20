import Foundation

/// Whether the viewer has Wink switched on in Settings › Integrations.
public protocol WinkAccessProviding: Sendable {
  var isWinkEnabled: Bool { get }
}

/// Wink (wink.ru, Rostelecom) through our worker's `GET /v1/wink` (Sasha, 2026-12-14: «где отзывы
/// винка оценка оттуда?»): its viewers' score out of 10 («Пираты XXI века» 8.6). Wink shows no
/// vote count and no written reviews. It carries no external ids and answers only Russian
/// addresses, so the worker reads it through its Russian exit, by Kinopoisk's own Wink link,
/// else by Wink's search on the Russian name (kept only on the same name, year and kind). Its
/// episode stills reach the rail through the worker's episode-still fill, not from here.
public final class WinkSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .wink

  public var isConfigured: Bool { configuration.isConfigured && access.isWinkEnabled }

  private let configuration: MetadataConfiguration
  private let access: WinkAccessProviding
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 12

  public init(configuration: MetadataConfiguration,
              access: WinkAccessProviding,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.access = access
    self.client = client
    self.cache = cache
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard isConfigured, let base = configuration.proxyBaseURL else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    let kp = identity.kinopoisk.flatMap { $0 > 0 ? $0 : nil }
    // Without a Kinopoisk id only a Russian name with a year can find it.
    let russian = identity.title.range(of: "[а-яё]", options: [.regularExpression, .caseInsensitive]) != nil
    guard kp != nil || (russian && identity.year > 0) else { return meta }
    meta.attribution.insert(.wink)
    var items: [URLQueryItem] = [URLQueryItem(name: "series", value: identity.isSeries ? "1" : "0")]
    if let kp { items.append(URLQueryItem(name: "kp", value: String(kp))) }
    if russian { items.append(URLQueryItem(name: "ru", value: identity.title)) }
    if identity.year > 0 { items.append(URLQueryItem(name: "year", value: String(identity.year))) }
    var components = URLComponents(url: base.appending(path: "v1/wink"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    guard let url = components?.url else { return meta }
    let key = kp.map { "wink/\($0)" } ?? "wink/\(identity.isSeries ? "series" : "film")/\(identity.title)/\(identity.year)"
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: key, ttl: Self.ttl, serveStale: true) { [client] in
      do {
        let payload = try await client.getData(url: url)
        // A malformed answer is not kept; `{ "id": null }` is a confirmed miss, so a refresh
        // that misses never replaces a stale score (the cache keeps the positive copy).
        guard let dto = try? client.decode(WinkTitleDTO.self, from: payload) else { return nil }
        // `pending`: the worker is still reading Wink for a title nobody asked for yet (it
        // waits 4 s at most). Not kept, so the next visit gets the whole answer.
        if dto.pending == true { return nil }
        return MetadataCache.Entry(payload: payload, isNegative: dto.id == nil)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, let dto = try? client.decode(WinkTitleDTO.self, from: entry.payload), dto.id != nil else {
      meta.debugLog = [SourceDebugEntry(
        source: .wink, endpoint: "wink", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry == nil ? "No answer yet — still looking (pending) or network error." : "Wink does not carry this title.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.debugLog = [SourceDebugEntry(
      source: .wink, endpoint: "wink", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    Self.apply(dto, to: &meta)
    return meta
  }

  static func apply(_ dto: WinkTitleDTO, to meta: inout TitleMetadata) {
    guard let value = dto.score?.value, value > 0 else { return }
    meta.externalRatings = [ExternalRating(kind: .wink, value: value, url: dto.url.flatMap(URL.init(string:)))]
  }
}

/// The worker's answer (`workers/tmdb-proxy/src/wink.js`, `winkTitle`); `{ "id": null }` on a miss.
struct WinkTitleDTO: Decodable {
  struct Score: Decodable {
    let value: Double?
  }

  let id: Int?
  let url: String?
  let score: Score?
  /// The worker answered within its 4 s budget without the title; not kept.
  let pending: Bool?
}

// MARK: - Ratings bundle

extension WinkSource: RatingsBundleMember {
  public var bundleKeys: [String] { ["wink"] }

  public func bundlePart(_ bundle: RatingsBundle, identity: MediaIdentity) async -> TitleMetadata {
    var meta = TitleMetadata()
    let kp = identity.kinopoisk.flatMap { $0 > 0 ? $0 : nil }
    // Without a Kinopoisk id only a Russian name with a year can find it.
    let russian = identity.title.range(of: "[а-яё]", options: [.regularExpression, .caseInsensitive]) != nil
    guard kp != nil || (russian && identity.year > 0) else { return meta }
    meta.attribution.insert(.wink)
    // A `pending` answer comes in `missing`: the bundle asks the key again in a moment.
    let found = bundle.decoded(WinkTitleDTO.self, key: "wink", source: .wink, endpoint: "wink",
                               miss: "Wink does not carry this title.", accept: { $0.id != nil })
    meta.debugLog = found.log.map { [$0] } ?? []
    if let dto = found.value { Self.apply(dto, to: &meta) }
    return meta
  }
}
