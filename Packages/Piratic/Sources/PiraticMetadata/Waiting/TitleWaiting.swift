import Foundation

/// How many people keep a title that is not out yet on their list at one service: the service's
/// own number, never added up across services (Sasha, 2027-01-01).
public struct WaitingCount: Sendable, Hashable, Decodable {
  /// The worker's name of the service: `imdb`, `kinopoisk`, `trakt`, `myshows`…
  public let source: String
  public let count: Int
  public let url: URL?

  public init(source: String, count: Int, url: URL? = nil) {
    self.source = source
    self.count = count
    self.url = url
  }
}

/// `GET /v1/waiting` through the worker (`workers/tmdb-proxy/src/waiting.js`), kept on the device
/// for hours; an older copy is served at once and asked again behind.
public final class TitleWaitingClient: Sendable {
  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache
  private static let ttl: TimeInterval = 60 * 60 * 6
  /// A service did not answer in time: the worker asks it again within ten minutes.
  private static let unsettledTTL: TimeInterval = 60 * 10

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  /// The largest first. Nil when the worker could not be asked; empty when nobody counts.
  public func counts(for identity: MediaIdentity) async -> [WaitingCount]? {
    guard let base = configuration.proxyBaseURL, let url = Self.url(base: base, identity: identity) else { return nil }
    let key = "waiting/\(identity.linkedTMDB ?? identity.imdb ?? "")"
    let held = await cache.entry(for: key, ttl: .infinity)
    let ttl = held.map { Self.isSettled($0.payload) } == false ? Self.unsettledTTL : Self.ttl
    let entry = await cache.deduped(key: key, ttl: ttl, serveStale: true) { [client] in
      (try? await client.getData(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        .map { MetadataCache.Entry(payload: $0) }
    }
    return entry.flatMap { Self.decode($0.payload) }
  }

  static func url(base: URL, identity: MediaIdentity) -> URL? {
    var items: [URLQueryItem] = []
    if let tmdb = identity.linkedTMDB, !tmdb.isEmpty { items.append(URLQueryItem(name: "tmdb", value: tmdb)) }
    if let imdb = identity.imdb, imdb.hasPrefix("tt") { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    guard !items.isEmpty else { return nil }
    if let kinopoisk = identity.kinopoisk, kinopoisk > 0 {
      items.append(URLQueryItem(name: "kp", value: String(kinopoisk)))
    }
    if let mal = identity.mal, mal > 0 { items.append(URLQueryItem(name: "mal", value: String(mal))) }
    if !identity.title.isEmpty { items.append(URLQueryItem(name: "ru", value: identity.title)) }
    if !identity.originalTitle.isEmpty { items.append(URLQueryItem(name: "title", value: identity.originalTitle)) }
    if identity.year > 0 { items.append(URLQueryItem(name: "year", value: String(identity.year))) }
    items.append(URLQueryItem(name: "series", value: identity.isSeries ? "1" : "0"))
    if identity.isAnime { items.append(URLQueryItem(name: "anime", value: "1")) }
    var components = URLComponents(url: base.appending(path: "v1/waiting"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    return components?.url
  }

  /// Every service the worker asked has answered.
  static func isSettled(_ data: Data) -> Bool {
    struct Answer: Decodable { let missing: [String]? }
    return (try? JSONDecoder().decode(Answer.self, from: data))?.missing?.isEmpty ?? true
  }

  static func decode(_ data: Data) -> [WaitingCount]? {
    struct Answer: Decodable { let waiting: [WaitingCount] }
    return (try? JSONDecoder().decode(Answer.self, from: data))?.waiting
      .filter { $0.count > 0 }
      .sorted { $0.count > $1.count }
  }
}
