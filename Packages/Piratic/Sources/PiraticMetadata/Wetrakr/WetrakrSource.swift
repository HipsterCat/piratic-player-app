import Foundation

/// WeTrakr's community score out of 10, its votes and how they fall (ten bars), through our
/// worker's `GET /v1/ratings/wetrakr` (Sasha, 2026-12-18: Avengers on wetrakr.com, «там есть
/// оценки … и доп цифры»). The worker finds WeTrakr's title by IMDb id, else TMDB id, and keeps
/// the answer a day; it holds WeTrakr's app key. Shown under «Зрители».
public final class WetrakrSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .wetrakr

  public var isConfigured: Bool { configuration.isConfigured }

  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 12

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard isConfigured, let base = configuration.proxyBaseURL else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    guard let url = Self.url(base: base, identity: identity) else { return meta }
    meta.attribution.insert(.wetrakr)
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "wetrakr/\(url.query ?? "")", ttl: Self.ttl, serveStale: true) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url))
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, let dto = try? client.decode(WetrakrRatingDTO.self, from: entry.payload),
          let rating = Self.rating(dto) else {
      meta.debugLog = [SourceDebugEntry(
        source: .wetrakr, endpoint: "ratings/wetrakr", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry.flatMap { String(data: $0.payload, encoding: .utf8) } ?? "No response — network error.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.debugLog = [SourceDebugEntry(
      source: .wetrakr, endpoint: "ratings/wetrakr", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    meta.externalRatings = [rating]
    return meta
  }

  /// The worker's address for this title; nil without an IMDb or TMDB id.
  static func url(base: URL, identity: MediaIdentity) -> URL? {
    var items: [URLQueryItem] = []
    if let imdb = identity.imdb, imdb.hasPrefix("tt") { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    if let tmdb = identity.linkedTMDB?.split(separator: "/").last, tmdb.allSatisfy(\.isNumber) {
      items.append(URLQueryItem(name: "tmdb", value: String(tmdb)))
    }
    guard !items.isEmpty else { return nil }
    items.append(URLQueryItem(name: "kind", value: identity.isSeries ? "show" : "movie"))
    var components = URLComponents(url: base.appending(path: "v1/ratings/wetrakr"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    return components?.url
  }

  static func rating(_ dto: WetrakrRatingDTO) -> ExternalRating? {
    guard let score = dto.wetrakr, let value = score.rating, value > 0, value <= 10 else { return nil }
    var rating = ExternalRating(kind: .wetrakr, value: value, votes: score.votes.flatMap { $0 > 0 ? $0 : nil },
                                url: score.url.flatMap(URL.init(string:)))
    // Ten bars, 1 first, as IMDb draws them.
    if let bars = score.distribution {
      let counts = (1...10).map { bars[String($0)] ?? 0 }
      if counts.contains(where: { $0 > 0 }) { rating.distribution = counts }
    }
    return rating
  }
}

/// The worker's answer (`workers/tmdb-proxy/src/wetrakr.js`); `wetrakr` is null on a miss.
struct WetrakrRatingDTO: Decodable {
  struct Score: Decodable {
    let rating: Double?
    let votes: Int?
    let url: String?
    let distribution: [String: Int]?
  }
  let wetrakr: Score?
}

// MARK: - Ratings bundle

extension WetrakrSource: RatingsBundleMember {
  public var bundleKeys: [String] { ["wetrakr"] }

  public func bundlePart(_ bundle: RatingsBundle, identity: MediaIdentity) async -> TitleMetadata {
    var meta = TitleMetadata()
    guard let base = configuration.proxyBaseURL, Self.url(base: base, identity: identity) != nil else { return meta }
    meta.attribution.insert(.wetrakr)
    let wetrakr = bundle.decoded(WetrakrRatingDTO.self, key: "wetrakr", source: .wetrakr, endpoint: "ratings/wetrakr",
                                 miss: "WeTrakr has no score for this title.", accept: { Self.rating($0) != nil })
    meta.debugLog = wetrakr.log.map { [$0] } ?? []
    if let dto = wetrakr.value, let rating = Self.rating(dto) { meta.externalRatings = [rating] }
    return meta
  }
}
