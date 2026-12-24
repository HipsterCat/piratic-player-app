import Foundation

/// Кино Mail's viewers' score out of 10 and its votes, through our worker's
/// `GET /v1/ratings/kinomail` (Sasha, 2026-12-23, «Бедняков +1»: «только на меилру похоже есть
/// оценка к шоу»). The worker finds the title by name, kind and year, so a title without a year
/// is not asked. Shown under «Зрители».
public final class KinoMailSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .kinoMail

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
    meta.attribution.insert(.kinoMail)
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "kinomail/\(url.query ?? "")", ttl: Self.ttl, serveStale: true) { [client] in
      do {
        let payload = try await client.getData(url: url)
        // `pending`: the worker is still reading the site; that answer is not kept.
        guard let dto = try? client.decode(KinoMailRatingDTO.self, from: payload), dto.pending != true else { return nil }
        return MetadataCache.Entry(payload: payload, isNegative: Self.rating(dto) == nil)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    let rating = entry.flatMap { try? client.decode(KinoMailRatingDTO.self, from: $0.payload) }.flatMap(Self.rating)
    meta.debugLog = [SourceDebugEntry(
      source: .kinoMail, endpoint: "ratings/kinomail", url: url.absoluteString, proxied: true, succeeded: rating != nil,
      responseBody: entry.flatMap { String(data: $0.payload, encoding: .utf8) } ?? "No answer yet, or a network error.",
      elapsedMilliseconds: elapsed)]
    if let rating { meta.externalRatings = [rating] }
    return meta
  }

  /// The worker's address for this title; nil without a name or a year.
  static func url(base: URL, identity: MediaIdentity) -> URL? {
    guard identity.year > 0, identity.title.count >= 2 else { return nil }
    var items = [URLQueryItem(name: "ru", value: identity.title)]
    if identity.originalTitle != identity.title, identity.originalTitle.count >= 2 {
      items.append(URLQueryItem(name: "title", value: identity.originalTitle))
    }
    items.append(URLQueryItem(name: "year", value: String(identity.year)))
    items.append(URLQueryItem(name: "series", value: identity.isSeries ? "1" : "0"))
    if let imdb = identity.imdb, imdb.hasPrefix("tt") { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    var components = URLComponents(url: base.appending(path: "v1/ratings/kinomail"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    return components?.url
  }

  static func rating(_ dto: KinoMailRatingDTO) -> ExternalRating? {
    guard let score = dto.kinomail, let value = score.value, value > 0, value <= 10 else { return nil }
    return ExternalRating(kind: .kinoMail, value: value, votes: score.votes.flatMap { $0 > 0 ? $0 : nil },
                          url: score.url.flatMap(URL.init(string:)))
  }
}

/// The worker's answer (`workers/tmdb-proxy/src/kinomail.js`); `kinomail` is null on a miss.
struct KinoMailRatingDTO: Decodable {
  struct Score: Decodable {
    let value: Double?
    let votes: Int?
    let url: String?
  }
  let kinomail: Score?
  let pending: Bool?
}

// MARK: - Ratings bundle

extension KinoMailSource: RatingsBundleMember {
  public var bundleKeys: [String] { ["kinomail"] }

  public func bundlePart(_ bundle: RatingsBundle, identity: MediaIdentity) async -> TitleMetadata {
    var meta = TitleMetadata()
    guard let base = configuration.proxyBaseURL, Self.url(base: base, identity: identity) != nil else { return meta }
    meta.attribution.insert(.kinoMail)
    let found = bundle.decoded(KinoMailRatingDTO.self, key: "kinomail", source: .kinoMail, endpoint: "ratings/kinomail",
                               miss: "Кино Mail has no score for this title.", accept: { Self.rating($0) != nil })
    meta.debugLog = found.log.map { [$0] } ?? []
    if let dto = found.value, let rating = Self.rating(dto) { meta.externalRatings = [rating] }
    return meta
  }
}
