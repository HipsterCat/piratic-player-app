import Foundation
import Synchronization
import XCTest
@testable import PiraticMetadata

/// The texts an admin writes over a title's sources (piratic-watch `src/titleedits.js`).
final class TitleDetailsTests: XCTestCase {
  func testTitleCarriesHandWrittenTexts() throws {
    let edited = try JSONDecoder().decode(CatalogTitle.self, from: Data("""
    {"query":"kinopub:7","title":{"ru":"Имя"},"edits":{"ru":{"title":"Имя","overview":"Своё"}}}
    """.utf8))
    XCTAssertEqual(edited.edits, ["ru": .init(title: "Имя", overview: "Своё")])
    let plain = try JSONDecoder().decode(CatalogTitle.self, from: Data(#"{"query":"kinopub:8"}"#.utf8))
    XCTAssertTrue(plain.edits.isEmpty)
  }

  func testSaveSendsNullForATextTakenAway() async throws {
    DetailsStub.body.withLock { $0 = nil }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [DetailsStub.self]
    let client = WorkerImageAdminClient(baseURL: URL(string: "https://details.test")!, token: "t",
                                        fallbackBaseURLs: [], session: URLSession(configuration: configuration))
    let answer = try await client.saveTitleDetails(kinopubID: 7, edits: ["ru": ["overview": "Своё", "tagline": nil]])
    XCTAssertEqual(answer.sources["ru"]?.overview, "Чужое")
    XCTAssertEqual(answer.edits["ru"]?.overview, "Своё")
    let sent = try XCTUnwrap(DetailsStub.body.withLock { $0 })
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: sent) as? [String: [String: [String: Any]]])
    XCTAssertEqual(json["edits"]?["ru"]?["overview"] as? String, "Своё")
    XCTAssertTrue(json["edits"]?["ru"]?["tagline"] is NSNull)
  }

  func testForgetNamesDropsEveryAnswerThatNamesTitles() async {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = MetadataCache(directory: directory)
    for key in ["v1/title/kinopub/1,2", "v2/titles/ru/movie/603", "3/movie/popular/1/"] {
      await cache.store(MetadataCache.Entry(payload: Data("{}".utf8)), for: key)
    }
    await cache.remove(prefixes: ["v1/title/", "v2/titles/"])
    let named = await cache.entry(for: "v1/title/kinopub/1,2", ttl: 60)
    let rows = await cache.entry(for: "v2/titles/ru/movie/603", ttl: 60)
    let list = await cache.entry(for: "3/movie/popular/1/", ttl: 60)
    XCTAssertNil(named)
    XCTAssertNil(rows)
    XCTAssertNotNil(list)
  }
}

private final class DetailsStub: URLProtocol {
  static let body = Mutex<Data?>(nil)

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    var sent = request.httpBody
    if sent == nil, let stream = request.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
      while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
      sent = data
    }
    Self.body.withLock { $0 = sent }
    let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("""
    {"ok":true,"id":"7","sources":{"ru":{"overview":"Чужое"},"en":{}},"edits":{"ru":{"overview":"Своё"},"en":{}}}
    """.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}
