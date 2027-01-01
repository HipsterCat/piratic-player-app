import Synchronization
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PiraticMetadata

/// A video added on TMDB after the page was opened (Sasha, 2027-01-02, «Хирург»): a new
/// title is asked again on the next opening, and its copy stays when TMDB is silent.
final class TMDBNewVideosTests: XCTestCase {
  private let key = "tmdb/details/egroups-videos-tr-ru-en/movie/1479429"
  private let film = MediaIdentity(kinopubId: 1, imdb: nil, kinopoisk: nil, title: "Хирург",
                                   originalTitle: "The Surgeon", year: 2027, isSeries: false,
                                   linkedTMDB: "movie/1479429")

  private func details(released: String, video: String?) -> Data {
    let videos = video.map { #"{"key":"\#($0)","site":"YouTube","type":"Trailer"}"# } ?? ""
    return Data(#"{"id":1479429,"original_language":"en","release_date":"\#(released)","videos":{"results":[\#(videos)]}}"#.utf8)
  }

  private func day(_ offset: TimeInterval) -> String {
    String(ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: offset * 86_400)).prefix(10))
  }

  private func source(holding payload: Data, age: TimeInterval) async -> (TMDBSource, MetadataCache) {
    let cache = MetadataCache(directory: FileManager.default.temporaryDirectory
      .appendingPathComponent("TMDBNewVideosTests-\(UUID().uuidString)", isDirectory: true))
    await cache.store(.init(storedAt: Date(timeIntervalSinceNow: -age), payload: payload), for: key)
    let session = URLSessionConfiguration.ephemeral
    session.protocolClasses = [VideosStub.self]
    return (TMDBSource(configuration: MetadataConfiguration(proxyBaseURL: URL(string: "https://worker.test")),
                       client: MetadataHTTPClient(session: URLSession(configuration: session)), cache: cache), cache)
  }

  private func videos(_ source: TMDBSource) async throws -> [String] {
    try await source.titleMetadata(for: film)?.trailers.map(\.key) ?? []
  }

  func testNewTitleShowsTheAddedVideoOnTheNextOpening() async throws {
    VideosStub.answer.withLock { $0 = details(released: day(90), video: "added") }
    let (source, _) = await source(holding: details(released: day(90), video: nil), age: 20 * 60)
    let keys = try await videos(source)
    XCTAssertEqual(keys, ["added"])
  }

  func testNewTitleKeepsItsCopyWhenTMDBFails() async throws {
    VideosStub.answer.withLock { $0 = nil }
    let (source, _) = await source(holding: details(released: day(90), video: "old"), age: 3 * 86_400)
    let keys = try await videos(source)
    XCTAssertEqual(keys, ["old"])
  }

  func testSettledTitleShowsItsCopyAndIsAskedBehindIt() async throws {
    VideosStub.answer.withLock { $0 = details(released: "1999-03-31", video: "added") }
    let (source, cache) = await source(holding: details(released: "1999-03-31", video: "old"), age: 2 * 86_400)
    let first = try await videos(source)
    XCTAssertEqual(first, ["old"])
    for _ in 0..<100 where await cache.entry(for: key, ttl: 60) == nil {
      try await Task.sleep(for: .milliseconds(20))
    }
    let second = try await videos(source)
    XCTAssertEqual(second, ["added"])
  }

  func testCurrentListChangesByTheMinute() {
    let start = Date(timeIntervalSince1970: 0)
    XCTAssertEqual(TMDBSource.currentList("ru,en", now: start), "ru,en,qaa")
    XCTAssertEqual(TMDBSource.currentList("ru,en", now: start.addingTimeInterval(60)), "ru,en,qab")
    XCTAssertEqual(TMDBSource.currentList("ru,en", now: start.addingTimeInterval(519 * 60)), "ru,en,qtz")
  }
}

private final class VideosStub: URLProtocol {
  static let answer = Mutex<Data?>(nil)

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    let data = Self.answer.withLock { $0 }
    let response = HTTPURLResponse(url: request.url!, statusCode: data == nil ? 502 : 200,
                                   httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data ?? Data())
    client?.urlProtocolDidFinishLoading(self)
  }
}
