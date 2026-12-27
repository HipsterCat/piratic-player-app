@testable import PiraticMetadata
import XCTest

/// What the title editor's «Information» reads from the worker's title.
final class WorkerTitleReportTests: XCTestCase {
  func testReadsATitle() throws {
    let answer = """
    {"title_id": 42, "kind": "show", "type": "series", "title": {"ru": "Имя", "original": "Name"}, "year": 2024,
     "genres": ["drama"], "countries": ["US"],
     "ratings": {"imdb": {"value": 7.8, "votes": 1200}, "kinopoisk": {"value": 8}, "odd": "7"},
     "keys": [{"source": "imdb", "value": "tt1", "method": "manual", "confidence": 0.5},
              {"source": "kinopoisk", "value": "2", "method": "title", "confidence": 0.8},
              {"source": "tmdb", "value": "tv/3", "method": "imdb"}]}
    """
    let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any])
    let report = WorkerTitleReport(json: json)
    XCTAssertEqual(report.titleID, 42)
    XCTAssertEqual(report.russianName, "Имя")
    XCTAssertEqual(report.originalName, "Name")
    XCTAssertEqual(report.year, 2024)
    XCTAssertEqual(report.ratings["imdb"], .init(value: 7.8, votes: 1200))
    XCTAssertEqual(report.ratings["kinopoisk"], .init(value: 8, votes: nil))
    XCTAssertNil(report.ratings["odd"])
    XCTAssertEqual([report.idCount, report.manualIDCount, report.doubtfulIDCount], [3, 1, 1])
  }

  func testLeavesOutWhatIsNotThere() {
    let report = WorkerTitleReport(json: ["title": ["ru": ""], "year": NSNull()])
    XCTAssertNil(report.russianName)
    XCTAssertNil(report.year)
    XCTAssertEqual(report.idCount, 0)
  }
}
