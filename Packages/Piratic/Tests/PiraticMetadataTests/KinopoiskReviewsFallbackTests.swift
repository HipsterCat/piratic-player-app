import Foundation
import Synchronization
import Testing
@testable import PiraticMetadata

/// The first page of Kinopoisk's reviews comes from our worker, kpapp.link behind it; later
/// pages the other way round.
@Suite(.serialized)
struct KinopoiskReviewsFallbackTests {
  private func source(proxy: String, worker: String?, cache: MetadataCache = Self.emptyCache()) -> KinopoiskProxySource {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ReviewsHostStub.self]
    ReviewsHostStub.hosts.withLock { $0 = [] }
    return KinopoiskProxySource(
      client: MetadataHTTPClient(session: URLSession(configuration: configuration)),
      cache: cache,
      baseURL: "https://\(proxy).reviews.test/films",
      reviewsWorker: worker.flatMap { URL(string: "https://\($0).reviews.test") }
    )
  }

  private var asked: [String] {
    ReviewsHostStub.hosts.withLock { $0.map { $0.replacingOccurrences(of: ".reviews.test", with: "") } }
  }

  /// Not the default folder: on a Mac that is the viewer's own cache.
  private static func emptyCache() -> MetadataCache {
    MetadataCache(directory: FileManager.default.temporaryDirectory
      .appending(path: "KinopoiskReviewsFallbackTests-\(UUID().uuidString)"))
  }

  private let filmId = 13_894_392

  @Test func theWorkersWholePageIsEnough() async {
    let part = await source(proxy: "empty", worker: "whole").reviewsPart(filmId: filmId)
    #expect(part.reviews.count == 1)
    #expect(part.reviewTotals[.kinopoisk] == 1)
    #expect(asked == ["whole"])
  }

  @Test func aSilentWorkerLeavesTheProxy() async {
    let part = await source(proxy: "ok", worker: "spent").reviewsPart(filmId: filmId)
    #expect(part.reviewTotals[.kinopoisk] == 41)
    #expect(asked == ["spent", "ok"])
  }

  @Test func aPartOfThePageStaysWhenTheProxyHasNoMore() async {
    let part = await source(proxy: "empty", worker: "ok").reviewsPart(filmId: filmId)
    #expect(part.reviews.count == 1)
    #expect(asked == ["ok", "empty"])
  }

  /// A held "none" of a new film is asked again soon, and the new answer is the one shown.
  @Test func aHeldEmptyAnswerIsAskedAgain() async {
    let cache = Self.emptyCache()
    let film = filmId
    let old = MetadataCache.Entry(storedAt: Date(timeIntervalSinceNow: -20 * 60),
                                  payload: Data(ReviewsHostStub.body(host: "empty").utf8))
    await cache.store(old, for: "kinopoiskProxy/reviews/\(film)")
    let part = await source(proxy: "empty", worker: "whole", cache: cache).reviewsPart(filmId: film)
    #expect(part.reviews.count == 1)
  }

  @Test func laterPagesAskTheProxyFirst() async throws {
    let page = try await source(proxy: "spent", worker: "ok").reviewPage(filmId: filmId, page: 2)
    #expect(page.total == 41)
    #expect(page.next == 3)
    #expect(asked == ["spent", "ok"])

    let missing = source(proxy: "missing", worker: "ok")
    await #expect(throws: MetadataError.httpStatus(404)) {
      try await missing.reviewPage(filmId: filmId, page: 2)
    }
    #expect(asked == ["missing"])
  }

  @Test func withoutAWorkerTheErrorStands() async {
    let part = await source(proxy: "spent", worker: nil).reviewsPart(filmId: filmId)
    #expect(part.reviews.isEmpty)
    #expect(asked == ["spent"])
  }
}

private final class ReviewsHostStub: URLProtocol {
  static let hosts = Mutex<[String]>([])

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    let host = url.host ?? ""
    Self.hosts.withLock { $0.append(host) }
    let status = host.hasPrefix("spent") ? 402 : host.hasPrefix("missing") ? 404 : 200
    let body = status == 200 ? Self.body(host: host) : #"{"message":"You exceeded the quota."}"#
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}

  /// `whole`: the only review. `empty`: none. Any other: one of 41.
  static func body(host: String) -> String {
    let total = host.hasPrefix("whole") ? 1 : host.hasPrefix("empty") ? 0 : 41
    let item = #"{"kinopoiskId":1,"type":"POSITIVE","date":"2023-12-01T10:00:00","author":"Анна","title":null,"description":"Текст"}"#
    return """
      {"total":\(total),"totalPages":\(total > 20 ? 3 : 1),"totalPositiveReviews":\(total),"totalNegativeReviews":0,
       "totalNeutralReviews":0,"items":[\(total == 0 ? "" : item)]}
      """
  }
}
