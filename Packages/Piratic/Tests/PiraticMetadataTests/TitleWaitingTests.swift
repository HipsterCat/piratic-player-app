import XCTest
@testable import PiraticMetadata

final class TitleWaitingTests: XCTestCase {
  func testAsksByTheTitlesIDs() throws {
    let vought = MediaIdentity(kinopubId: -1, imdb: "tt33041431", kinopoisk: nil, title: "Восход корпорации Vought",
                               originalTitle: "Vought Rising", year: 2027, isSeries: true, linkedTMDB: "tv/259878")
    let url = try XCTUnwrap(TitleWaitingClient.url(base: URL(string: "https://w.test")!, identity: vought))
    let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    XCTAssertEqual(url.path, "/v1/waiting")
    XCTAssertEqual(items.first { $0.name == "tmdb" }?.value, "tv/259878")
    XCTAssertEqual(items.first { $0.name == "imdb" }?.value, "tt33041431")
    XCTAssertEqual(items.first { $0.name == "series" }?.value, "1")
    let unknown = MediaIdentity(kinopubId: 5, imdb: nil, kinopoisk: nil, title: "Дар", originalTitle: "", year: 2027,
                                isSeries: false)
    XCTAssertNil(TitleWaitingClient.url(base: URL(string: "https://w.test")!, identity: unknown))
  }

  func testLargestFirstWithoutTheEmptyOnes() throws {
    let answer = #"""
    {"waiting":[{"source":"must","count":378,"url":null},{"source":"imdb","count":48200,"url":"https://www.imdb.com/title/tt33041431/"},
    {"source":"douban","count":0,"url":null}],"missing":["wetrakr"]}
    """#
    let counts = try XCTUnwrap(TitleWaitingClient.decode(Data(answer.utf8)))
    XCTAssertEqual(counts.map(\.source), ["imdb", "must"])
    XCTAssertEqual(counts.first?.count, 48_200)
    XCTAssertFalse(TitleWaitingClient.isSettled(Data(answer.utf8)))
    XCTAssertTrue(TitleWaitingClient.isSettled(Data(#"{"waiting":[],"missing":[]}"#.utf8)))
    XCTAssertNil(TitleWaitingClient.decode(Data(#"{"error":"bad_request"}"#.utf8)))
  }
}
