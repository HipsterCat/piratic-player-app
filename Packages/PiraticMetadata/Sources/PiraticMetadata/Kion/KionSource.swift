import Foundation

/// Whether the viewer has KION switched on in Settings › Integrations.
public protocol KionAccessProviding: Sendable {
  var isKionEnabled: Bool { get }
}

/// KION (kion.ru, MTS) through our worker's `GET /v1/kion` (Sasha, 2026-12-14: «кион изучить …
/// там есть оценки»): its viewers' score out of 10 (Dexter 9.1), without a vote count: the
/// «10 920 votes» kion.ru and Google show is always the score × 1200, not voters. KION
/// carries no external ids, so the worker finds its page by Kinopoisk's own KION link, else by
/// KION's slug guessed from the Russian name (kept only on the same name and year). «Где
/// смотреть» gets KION's page and sale models from the worker's `/v1/watch`, its pictures come
/// through the artwork ladder, not from here.
public final class KionSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .kion

  public var isConfigured: Bool { configuration.isConfigured && access.isKionEnabled }

  private let configuration: MetadataConfiguration
  private let access: KionAccessProviding
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 12

  public init(configuration: MetadataConfiguration,
              access: KionAccessProviding,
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
    meta.attribution.insert(.kion)
    var items: [URLQueryItem] = [URLQueryItem(name: "series", value: identity.isSeries ? "1" : "0")]
    if let kp { items.append(URLQueryItem(name: "kp", value: String(kp))) }
    if russian { items.append(URLQueryItem(name: "ru", value: identity.title)) }
    if identity.year > 0 { items.append(URLQueryItem(name: "year", value: String(identity.year))) }
    var components = URLComponents(url: base.appending(path: "v1/kion"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    guard let url = components?.url else { return meta }
    let key = kp.map { "kion/\($0)" } ?? "kion/\(identity.title)/\(identity.year)"
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: key, ttl: Self.ttl, serveStale: true) { [client] in
      do {
        let payload = try await client.getData(url: url)
        // A malformed answer is not kept; `{ "slug": null }` is a confirmed miss, so a refresh
        // that misses never replaces a stale score (the cache keeps the positive copy).
        guard let dto = try? client.decode(KionTitleDTO.self, from: payload) else { return nil }
        // `pending`: the worker is still reading KION for a title nobody asked for yet (it
        // waits 4 s at most). Not kept, so the next visit gets the whole answer.
        if dto.pending == true { return nil }
        return MetadataCache.Entry(payload: payload, isNegative: dto.slug == nil)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, let dto = try? client.decode(KionTitleDTO.self, from: entry.payload), dto.slug != nil else {
      meta.debugLog = [SourceDebugEntry(
        source: .kion, endpoint: "kion", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry == nil ? "No answer yet — still looking (pending) or network error." : "KION does not carry this title.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.debugLog = [SourceDebugEntry(
      source: .kion, endpoint: "kion", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    Self.apply(dto, to: &meta)
    return meta
  }

  static func apply(_ dto: KionTitleDTO, to meta: inout TitleMetadata) {
    guard let value = dto.score, value > 0 else { return }
    meta.externalRatings = [ExternalRating(kind: .kion, value: value, url: dto.url.flatMap(URL.init(string:)))]
  }
}

/// The worker's answer (`workers/tmdb-proxy/src/kion.js`, `parseKionPage`); `{ "slug": null }` on a miss.
struct KionTitleDTO: Decodable {
  let slug: String?
  let url: String?
  let score: Double?
  let paid: [String]?
  /// The worker answered within its 4 s budget without the title; not kept.
  let pending: Bool?
}

// MARK: - Ratings bundle

extension KionSource: RatingsBundleMember {
  public var bundleKeys: [String] { ["kion"] }

  public func bundlePart(_ bundle: RatingsBundle, identity: MediaIdentity) async -> TitleMetadata {
    var meta = TitleMetadata()
    let kp = identity.kinopoisk.flatMap { $0 > 0 ? $0 : nil }
    // Without a Kinopoisk id only a Russian name with a year can find it.
    let russian = identity.title.range(of: "[а-яё]", options: [.regularExpression, .caseInsensitive]) != nil
    guard kp != nil || (russian && identity.year > 0) else { return meta }
    meta.attribution.insert(.kion)
    // A `pending` answer comes in `missing`: the bundle asks the key again in a moment.
    let found = bundle.decoded(KionTitleDTO.self, key: "kion", source: .kion, endpoint: "kion",
                               miss: "KION does not carry this title.", accept: { $0.slug != nil })
    meta.debugLog = found.log.map { [$0] } ?? []
    if let dto = found.value { Self.apply(dto, to: &meta) }
    return meta
  }
}
