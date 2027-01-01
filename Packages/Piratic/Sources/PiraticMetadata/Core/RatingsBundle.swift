import CryptoKit
import Foundation
import Synchronization

/// Every worker-side score of one title in one call: the worker's `GET /v1/ratings/all`
/// (`workers/tmdb-proxy/src/ratingsbundle.js`). The title page used to ask the worker once
/// per rating source and draw each score as it came (Sasha 2026-12-20: «ддосим» our own
/// worker, the scores «прилетают» one by one). The worker runs each source's own route with
/// its KV copy and answers within ~1.5 s; a source past that is listed in `missing`, goes on
/// there, and is asked once more a moment later (`MetadataService.bundleFollowUpDelay`).
///
/// `answers[key]` is that route's own status and body, so each source maps it with the code
/// that read the route on its own (`RatingsBundleMember.bundlePart`).
public struct RatingsBundle: Sendable, Equatable {
  public struct Answer: Sendable, Equatable {
    public let status: Int
    /// The route's JSON body as it answered it.
    public let body: Data

    public init(status: Int, body: Data) {
      self.status = status
      self.body = body
    }
  }

  public var answers: [String: Answer]
  /// Keys the worker is still reading (past its budget, or `pending`): asked again shortly.
  /// A pending key may have an answer too: what the route had so far.
  public var missing: Set<String>
  /// Keys whose route failed (an error, a 5xx): drawn as a source with no answer.
  public var failed: Set<String>
  /// The address asked, for the debug sheet.
  public var url: String
  public var elapsedMilliseconds: Int?

  public init(answers: [String: Answer] = [:], missing: Set<String> = [], failed: Set<String> = [],
              url: String = "", elapsedMilliseconds: Int? = nil) {
    self.answers = answers
    self.missing = missing
    self.failed = failed
    self.url = url
    self.elapsedMilliseconds = elapsedMilliseconds
  }

  /// No key is still being read: kept the full hour on the device.
  public var isSettled: Bool { missing.isEmpty && failed.isEmpty }

  /// The worker's answer, or nil when it is not one (an older worker without the route).
  public static func decode(_ data: Data, url: String = "") -> RatingsBundle? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let sources = object["sources"] as? [String: Any] else { return nil }
    var answers: [String: Answer] = [:]
    for (key, raw) in sources {
      guard let answer = raw as? [String: Any], let status = answer["status"] as? Int else { continue }
      let body = answer["body"].flatMap { value -> Data? in
        if value is NSNull { return nil }
        return try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
      } ?? Data("null".utf8)
      answers[key] = Answer(status: status, body: body)
    }
    let missing = Set((object["missing"] as? [String]) ?? [])
    let failed = Set((object["failed"] as? [String]) ?? [])
    return RatingsBundle(answers: answers, missing: missing, failed: failed, url: url)
  }

  /// The same JSON shape the worker answers, for the device cache.
  public func encoded() -> Data {
    var sources: [String: Any] = [:]
    for (key, answer) in answers {
      let body = (try? JSONSerialization.jsonObject(with: answer.body, options: [.fragmentsAllowed])) ?? NSNull()
      sources[key] = ["status": answer.status, "body": body]
    }
    let object: [String: Any] = ["sources": sources, "missing": missing.sorted(), "failed": failed.sorted()]
    return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
  }

  /// This answer with a later one laid over it: the later call's answers win, and a key is
  /// still missing only when the later call missed it too.
  public func merging(_ later: RatingsBundle) -> RatingsBundle {
    var result = self
    for (key, answer) in later.answers { result.answers[key] = answer }
    let asked = Set(later.answers.keys).union(later.missing).union(later.failed)
    result.missing = missing.subtracting(asked).union(later.missing)
    result.failed = failed.subtracting(asked).union(later.failed)
    result.url = later.url
    result.elapsedMilliseconds = later.elapsedMilliseconds
    return result
  }

  /// This answer with `earlier`'s for the keys it could not get (late or failed ones): the last
  /// known score is shown until a newer one comes, however old (Sasha, 2026-12-31). They stay
  /// `missing` / `failed`, so they are asked again as before.
  func keepingScores(of earlier: RatingsBundle) -> RatingsBundle {
    var result = self
    for key in missing.union(failed) where result.answers[key]?.status != 200 {
      if let answer = earlier.answers[key], answer.status == 200 { result.answers[key] = answer }
    }
    return result
  }

  /// Kinopoisk or IMDb was asked and had no score: a new film gets its first votes within
  /// hours, so an old copy saying so is not shown before the worker is asked again.
  var lacksOwnScore: Bool {
    ["kinopoisk", "imdb"].contains { key in
      switch outcome(key) {
      case .notFound?: return true
      case .body(let data)?:
        guard let dto = try? JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: data) else { return true }
        return ((key == "imdb" ? dto.imdb : dto.kinopoisk)?.value ?? 0) <= 0
      default: return false
      }
    }
  }

  /// How one key came back, for a source's part.
  public enum Outcome: Sendable, Equatable {
    /// The route answered 200 with this body (`pending` too: what it had so far).
    case body(Data)
    /// The route answered 404: a confirmed miss.
    case notFound
    /// Still being read on the worker.
    case pending
    /// The route failed, or answered something else.
    case noAnswer
  }

  /// Nil when the worker was not asked for `key` or did not ask its route (the title has
  /// nothing that route goes by).
  public func outcome(_ key: String) -> Outcome? {
    if let answer = answers[key] {
      switch answer.status {
      case 200: return .body(answer.body)
      case 404: return .notFound
      default: return .noAnswer
      }
    }
    if missing.contains(key) { return .pending }
    if failed.contains(key) { return .noAnswer }
    return nil
  }

  /// `key`'s body decoded as the route's own answer, with the debug line the route's own
  /// call wrote. `accept` is the source's test for a real hit (`{ "id": null }` is a miss).
  /// Nil entry: the key was not asked.
  func decoded<T: Decodable>(_ type: T.Type, key: String, source: MetadataSourceID, endpoint: String,
                             miss: String, accept: (T) -> Bool = { _ in true }) -> (value: T?, log: SourceDebugEntry?) {
    guard let outcome = outcome(key) else { return (nil, nil) }
    let label = "bundle:\(endpoint)"
    func failure(_ text: String) -> (value: T?, log: SourceDebugEntry?) {
      (nil, SourceDebugEntry(source: source, endpoint: label, url: url, proxied: true, succeeded: false,
                             responseBody: text, elapsedMilliseconds: elapsedMilliseconds))
    }
    switch outcome {
    case .pending:
      return failure("Still being read by the worker — asked again in a moment.")
    case .noAnswer:
      return failure("No answer — the worker could not reach the source.")
    case .notFound:
      return failure(miss)
    case .body(let data):
      guard let value = try? JSONDecoder().decode(T.self, from: data), accept(value) else {
        return failure(missing.contains(key) ? "Still being read by the worker — asked again in a moment." : miss)
      }
      return (value, SourceDebugEntry(source: source, endpoint: label, url: url, proxied: true, succeeded: true,
                                      responseBody: String(data: data, encoding: .utf8) ?? "",
                                      elapsedMilliseconds: elapsedMilliseconds))
    }
  }
}

/// A source whose worker route the ratings bundle answers. Its part from the bundle is the
/// part its own `titleMetadata(for:)` makes from the same route's answer: same guards, same
/// mapping (each source's `apply`), same debug lines.
public protocol RatingsBundleMember: MetadataSource {
  /// Its keys in the worker's `RATING_SOURCES` (`workers/tmdb-proxy/src/ratingsbundle.js`).
  var bundleKeys: [String] { get }
  /// False when this build asks the source some other way (MAL with its own Client ID and no worker).
  var isBundled: Bool { get }
  /// The part `titleMetadata(for:)` would have made from these answers.
  func bundlePart(_ bundle: RatingsBundle, identity: MediaIdentity) async -> TitleMetadata
}

public extension RatingsBundleMember {
  var isBundled: Bool { isConfigured }
}

/// Asks the worker for the bundle. A protocol so `MetadataService`'s tests can answer it.
public protocol RatingsBundleFetching: Sendable {
  /// One call for `keys`. `cached`: the device's copy may answer (the first call of a page);
  /// a follow-up goes to the worker. `previous`: what the page already has, which the
  /// follow-up's answers are laid over in the device's copy.
  func bundle(for identity: MediaIdentity, keys: Set<String>, cached: Bool,
              previous: RatingsBundle?) async -> RatingsBundle?
}

/// `GET /v1/ratings/all` through the worker, kept on the device an hour (a copy with a key
/// still missing only `unsettledTTL`), a stale copy served at once and refreshed behind.
public final class RatingsBundleClient: RatingsBundleFetching, Sendable {
  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  static let ttl: TimeInterval = 60 * 60
  static let unsettledTTL: TimeInterval = 60 * 2
  /// How long an old copy with no Kinopoisk or IMDb score waits for the worker's answer:
  /// under the page's early step, so nothing is drawn later for it.
  static let scorelessBudget: Duration = .milliseconds(1800)

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  public var isConfigured: Bool { configuration.isConfigured }

  /// When a title's ids last changed on this device (Title IDs saved or found some).
  private static let idsChanged = Mutex<Date?>(nil)
  /// The worker's edge keeps an answer this long, by its address.
  static let edgeTTL: TimeInterval = 60 * 5

  /// A title's ids changed: until the edge's copies from before run out, the bundle is asked by
  /// an address the edge has not seen, or the page would reload into the old scores.
  public static func noteIDsChanged(at date: Date = .now) {
    idsChanged.withLock { $0 = date }
  }

  /// `url` with the moment of that change, while the edge may still hold an older answer.
  static func pastEdge(_ url: URL, now: Date = .now) -> URL {
    guard let changed = idsChanged.withLock({ $0 }), now.timeIntervalSince(changed) < edgeTTL else { return url }
    return url.appending(queryItems: [URLQueryItem(name: "after", value: String(Int(changed.timeIntervalSince1970)))])
  }

  /// The bundle's address: the title's ids and names once, and the keys asked.
  static func url(base: URL, identity: MediaIdentity, keys: Set<String>) -> URL? {
    var items: [URLQueryItem] = []
    if identity.kinopubId > 0 { items.append(URLQueryItem(name: "kinopub", value: String(identity.kinopubId))) }
    if let imdb = identity.imdb, imdb.hasPrefix("tt"), imdb.count > 2 { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    if let kp = identity.kinopoisk, kp > 0 { items.append(URLQueryItem(name: "kp", value: String(kp))) }
    if let tmdb = identity.linkedTMDB, !tmdb.isEmpty { items.append(URLQueryItem(name: "tmdb", value: tmdb)) }
    if let mal = identity.mal, mal > 0 { items.append(URLQueryItem(name: "mal", value: String(mal))) }
    if !identity.title.isEmpty { items.append(URLQueryItem(name: "ru", value: identity.title)) }
    if !identity.originalTitle.isEmpty { items.append(URLQueryItem(name: "title", value: identity.originalTitle)) }
    if identity.year > 0 { items.append(URLQueryItem(name: "year", value: String(identity.year))) }
    if let runtime = identity.runtimeMinutes, runtime > 0 {
      items.append(URLQueryItem(name: "runtime", value: String(runtime)))
    }
    items.append(URLQueryItem(name: "series", value: identity.isSeries ? "1" : "0"))
    if identity.isAnime { items.append(URLQueryItem(name: "anime", value: "1")) }
    items.append(URLQueryItem(name: "sources", value: keys.sorted().joined(separator: ",")))
    var components = URLComponents(url: base.appending(path: "v1/ratings/all"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    return components?.url
  }

  /// One device copy per title and set of keys; the ids stand in the key so «clear this
  /// title's cache» (`MetadataCache.removeTitle`) finds it.
  static func cacheKey(identity: MediaIdentity, url: URL) -> String {
    let digest = SHA256.hash(data: Data((url.query ?? "").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    let own = identity.imdb == nil && (identity.kinopoisk ?? 0) <= 0 && identity.kinopubId > 0
      ? MetadataCache.kinopubKey(identity.kinopubId) + "/" : ""
    return "ratingsBundle/\(identity.imdb ?? "-")/\(identity.kinopoisk ?? 0)/\(own)\(digest)"
  }

  public func bundle(for identity: MediaIdentity, keys: Set<String>, cached: Bool,
                     previous: RatingsBundle?) async -> RatingsBundle? {
    guard !keys.isEmpty, let base = configuration.proxyBaseURL,
          let url = Self.url(base: base, identity: identity, keys: keys) else { return nil }
    let start = ContinuousClock().now
    let address = url.absoluteString
    let key = Self.cacheKey(identity: identity, url: url)
    let held = cached ? await cache.entry(for: key, ttl: .infinity) : nil
    let ask: @Sendable () async -> MetadataCache.Entry? = { [client] in
      // Its own cache here: not URLSession's on top.
      guard let payload = try? await client.getData(url: Self.pastEdge(url), cachePolicy: .reloadIgnoringLocalCacheData),
            let answer = RatingsBundle.decode(payload, url: address) else { return nil }
      // A source silent this time keeps the score this device already had from it.
      guard !answer.isSettled, let held, let before = RatingsBundle.decode(held.payload, url: address) else {
        return MetadataCache.Entry(payload: payload)
      }
      return MetadataCache.Entry(payload: answer.keepingScores(of: before).encoded())
    }
    guard cached else {
      // A follow-up: the worker only, its answers laid over the page's in the device copy.
      guard let entry = await ask(), var later = RatingsBundle.decode(entry.payload, url: address) else { return nil }
      later.elapsedMilliseconds = MetadataTiming.milliseconds(since: start)
      if let previous {
        let merged = previous.merging(later)
        if let firstURL = URL(string: previous.url) {
          await cache.store(MetadataCache.Entry(payload: merged.encoded()),
                            for: Self.cacheKey(identity: identity, url: firstURL))
        }
      }
      return later
    }
    // A copy with a key still being read is asked again after minutes, not the hour.
    var ttl = Self.ttl
    var staleBudget: Duration?
    if let held, let bundle = RatingsBundle.decode(held.payload) {
      if !bundle.isSettled { ttl = Self.unsettledTTL }
      if bundle.lacksOwnScore { staleBudget = Self.scorelessBudget }
    }
    guard let entry = await cache.deduped(key: key, ttl: ttl, serveStale: true, staleBudget: staleBudget, produce: ask),
          var bundle = RatingsBundle.decode(entry.payload, url: address) else { return nil }
    bundle.elapsedMilliseconds = MetadataTiming.milliseconds(since: start)
    return bundle
  }
}
