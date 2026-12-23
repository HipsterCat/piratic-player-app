import Foundation

/// Whether the viewer has Амедиатека switched on in Settings › Integrations.
public protocol AmediatekaAccessProviding: Sendable {
  var isAmediatekaEnabled: Bool { get }
}

/// Амедиатека (amediateka.ru) through our worker's `GET /v1/amediateka` (Sasha, 2026-12-14: «у
/// амедиатеки логотипы картинки трейлеры.. оценки»): its viewers' score out of 10 with their vote
/// count («Дом дракона» 9.2 from 10 701). Amediateka carries no external ids and its API answers
/// only Russian addresses, so the worker reads it through its Russian exit, by Kinopoisk's own
/// Amediateka link, else by its search on the Russian name (kept only on the same name, year and
/// kind). Its pictures, «Где смотреть» row and CIS episode stills come through the worker's
/// title document, not from here.
public final class AmediatekaSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .amediateka

  public var isConfigured: Bool { configuration.isConfigured && access.isAmediatekaEnabled }

  private let configuration: MetadataConfiguration
  private let access: AmediatekaAccessProviding
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 12

  public init(configuration: MetadataConfiguration,
              access: AmediatekaAccessProviding,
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
    meta.attribution.insert(.amediateka)
    var items: [URLQueryItem] = [URLQueryItem(name: "series", value: identity.isSeries ? "1" : "0")]
    if let kp { items.append(URLQueryItem(name: "kp", value: String(kp))) }
    if russian { items.append(URLQueryItem(name: "ru", value: identity.title)) }
    if identity.year > 0 { items.append(URLQueryItem(name: "year", value: String(identity.year))) }
    var components = URLComponents(url: base.appending(path: "v1/amediateka"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    guard let url = components?.url else { return meta }
    let key = kp.map { "amediateka/\($0)" } ?? "amediateka/\(identity.isSeries ? "series" : "film")/\(identity.title)/\(identity.year)"
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: key, ttl: Self.ttl, serveStale: true) { [client] in
      do {
        let payload = try await client.getData(url: url)
        // A malformed answer is not kept; `{ "id": null }` is a confirmed miss, so a refresh
        // that misses never replaces a stale score (the cache keeps the positive copy).
        guard let dto = try? client.decode(AmediatekaTitleDTO.self, from: payload) else { return nil }
        return MetadataCache.Entry(payload: payload, isNegative: dto.id == nil)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, let dto = try? client.decode(AmediatekaTitleDTO.self, from: entry.payload), dto.id != nil else {
      meta.debugLog = [SourceDebugEntry(
        source: .amediateka, endpoint: "amediateka", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry == nil ? "No response — network error." : "Амедиатека does not carry this title.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.debugLog = [SourceDebugEntry(
      source: .amediateka, endpoint: "amediateka", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    Self.apply(dto, to: &meta)
    return meta
  }

  static func apply(_ dto: AmediatekaTitleDTO, to meta: inout TitleMetadata) {
    guard let value = dto.score?.value, value > 0 else { return }
    meta.externalRatings = [ExternalRating(kind: .amediateka, value: value, votes: dto.score?.votes,
                                           url: dto.url.flatMap(URL.init(string:)))]
  }
}

/// The worker's answer (`workers/tmdb-proxy/src/amediateka.js`, `amediatekaTitle`); `{ "id": null }` on a miss.
struct AmediatekaTitleDTO: Decodable {
  struct Score: Decodable {
    let value: Double?
    let votes: Int?
  }

  let id: Int?
  let url: String?
  let score: Score?
}

// MARK: - Ratings bundle

extension AmediatekaSource: RatingsBundleMember {
  public var bundleKeys: [String] { ["amediateka"] }

  public func bundlePart(_ bundle: RatingsBundle, identity: MediaIdentity) async -> TitleMetadata {
    var meta = TitleMetadata()
    let kp = identity.kinopoisk.flatMap { $0 > 0 ? $0 : nil }
    // Without a Kinopoisk id only a Russian name with a year can find it.
    let russian = identity.title.range(of: "[а-яё]", options: [.regularExpression, .caseInsensitive]) != nil
    guard kp != nil || (russian && identity.year > 0) else { return meta }
    meta.attribution.insert(.amediateka)
    // A `pending` answer comes in `missing`: the bundle asks the key again in a moment.
    let found = bundle.decoded(AmediatekaTitleDTO.self, key: "amediateka", source: .amediateka, endpoint: "amediateka",
                               miss: "Амедиатека does not carry this title.", accept: { $0.id != nil })
    meta.debugLog = found.log.map { [$0] } ?? []
    if let dto = found.value { Self.apply(dto, to: &meta) }
    return meta
  }
}
