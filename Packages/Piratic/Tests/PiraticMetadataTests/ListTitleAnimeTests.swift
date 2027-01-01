import XCTest
@testable import PiraticMetadata

final class ListTitleAnimeTests: XCTestCase {
  private func first(_ json: String) throws -> CatalogTitlesClient.ListTitle {
    try XCTUnwrap(CatalogTitlesClient.listTitles(Data(json.utf8), kind: "tv")?.first)
  }

  func testTheWorkersWordWins() throws {
    let row = #"{"view":"rows","results":[{"type":"tv","title":"A","ids":{"tmdb":"tv/1"},"genres":["animation"],"countries":["JP"],"anime":false}]}"#
    XCTAssertFalse(try first(row).isAnime)
    XCTAssertTrue(try first(row.replacingOccurrences(of: "false", with: "true")).isAnime)
  }

  func testARowWithoutItGoesByGenreAndCountry() throws {
    let row = #"{"view":"rows","results":[{"type":"tv","title":"A","ids":{"tmdb":"tv/1"},"genres":["animation"],"countries":["JP"]}]}"#
    XCTAssertTrue(try first(row).isAnime)
  }

  func testTMDBsOwnListGoesByLanguage() throws {
    let list = #"{"results":[{"id":1,"name":"A","genre_ids":[16,10759],"original_language":"ja"}]}"#
    XCTAssertTrue(try first(list).isAnime)
    XCTAssertFalse(try first(list.replacingOccurrences(of: "\"ja\"", with: "\"en\"")).isAnime)
  }
}
