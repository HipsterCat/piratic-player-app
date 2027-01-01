import PiraticMedia
import XCTest
@testable import KinoPubBackend

/// Which payloads say that a title is a TV show, so its episodes are «выпуски».
final class ShowTitlesFeedTests: XCTestCase {

  private func decodeItem(id: Int, type: String, genres: String = "[]") throws {
    let json = """
    {"id": \(id), "type": "\(type)", "title": "A", "genres": \(genres),
     "duration": {"average": 1, "total": 1}, "posters": {"small": "", "medium": "", "big": ""}}
    """
    _ = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
  }

  func testKinopubsOwnTypeDecides() throws {
    try decodeItem(id: 990_001, type: "tvshow")
    XCTAssertEqual(EpisodeNoun.of(990_001), .issue)
    try decodeItem(id: 990_002, type: "docuserial")
    try decodeItem(id: 990_003, type: "serial", genres: #"[{"id": 114, "title": "Реалити"}]"#)
    XCTAssertEqual(EpisodeNoun.of(990_002), .episode)
    XCTAssertEqual(EpisodeNoun.of(990_003), .episode)
  }

  /// A page's stand-in says `serial` of a show: what is known stays.
  func testAStandInDoesNotTakeItBack() throws {
    try decodeItem(id: 990_004, type: "tvshow")
    try decodeItem(id: 990_004, type: "serial")
    XCTAssertEqual(EpisodeNoun.of(990_004), .issue)
  }

  func testOffKinopubTheGenresDecide() throws {
    try decodeItem(id: -1_990_000_001, type: "serial", genres: #"[{"id": 114, "title": "Реалити"}]"#)
    XCTAssertEqual(EpisodeNoun.of(-1_990_000_001), .issue)
    try decodeItem(id: -1_990_000_002, type: "serial", genres: #"[{"id": 1, "title": "Комедия"}]"#)
    XCTAssertEqual(EpisodeNoun.of(-1_990_000_002), .episode)
  }

  func testListsAndHistorySayItToo() throws {
    let posters = #"{"small": "", "medium": "", "big": ""}"#
    _ = try JSONDecoder().decode(WatchingItem.self, from: Data(
      #"{"id": 990_005, "type": "tvshow", "title": "A", "posters": \#(posters)}"#
        .replacingOccurrences(of: "990_005", with: "990005").utf8))
    _ = try JSONDecoder().decode(HistoryEntry.Item.self, from: Data(#"{"id": 990006, "type": "tvshow"}"#.utf8))
    XCTAssertEqual(EpisodeNoun.of(990_005), .issue)
    XCTAssertEqual(EpisodeNoun.of(990_006), .issue)
  }
}
