import Foundation
import Synchronization
import Testing
@testable import PiraticMetadata

/// Kinopoisk's reviews come from kpapp.link; our worker is asked only when that fails.
@Suite(.serialized)
struct KinopoiskReviewsFallbackTests {
  private func source(primary: String, fallback: Bool = true) -> KinopoiskProxySource {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ReviewsHostStub.self]
    ReviewsHostStub.hosts.withLock { $0 = [] }
    return KinopoiskProxySource(
      client: MetadataHTTPClient(session: URLSession(configuration: configuration)),
      baseURL: "https://\(primary)/films",
      reviewsFallback: fallback ? URL(string: "https://worker.reviews.test") : nil
    )
  }

  /// A film id of its own per call: the source keeps first pages on disk.
  private var filmId: Int { Int.random(in: 1_000_000...999_999_999) }

  @Test func quotaSpentAsksTheWorker() async throws {
    let source = source(primary: "spent.reviews.test")
    let first = await source.reviewsPart(filmId: filmId)
    #expect(first.reviews.count == 1)
    #expect(first.reviewTotals[.kinopoisk] == 41)
    let page = try await source.reviewPage(filmId: filmId, page: 2)
    #expect(page.total == 41)
    #expect(page.next == 3)
    #expect(ReviewsHostStub.hosts.withLock { $0 }
      == ["spent.reviews.test", "worker.reviews.test", "spent.reviews.test", "worker.reviews.test"])
  }

  @Test func anAnswerOrA404NeverReachesTheWorker() async throws {
    let answering = source(primary: "ok.reviews.test")
    #expect(await answering.reviewsPart(filmId: filmId).reviews.count == 1)
    #expect(ReviewsHostStub.hosts.withLock { $0 } == ["ok.reviews.test"])

    let missing = source(primary: "missing.reviews.test")
    #expect(await missing.reviewsPart(filmId: filmId).reviews.isEmpty)
    await #expect(throws: MetadataError.httpStatus(404)) {
      try await missing.reviewPage(filmId: filmId, page: 2)
    }
    #expect(ReviewsHostStub.hosts.withLock { $0 } == ["missing.reviews.test", "missing.reviews.test"])
  }

  @Test func withoutAFallbackTheErrorStands() async {
    let source = source(primary: "spent.reviews.test", fallback: false)
    #expect(await source.reviewsPart(filmId: filmId).reviews.isEmpty)
    #expect(ReviewsHostStub.hosts.withLock { $0 } == ["spent.reviews.test"])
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
    let body = status == 200 ? """
      {"total":41,"totalPages":3,"totalPositiveReviews":30,"totalNegativeReviews":6,"totalNeutralReviews":5,
       "items":[{"kinopoiskId":1,"type":"POSITIVE","date":"2023-12-01T10:00:00","author":"Анна","title":null,"description":"Текст"}]}
      """ : #"{"message":"You exceeded the quota."}"#
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
