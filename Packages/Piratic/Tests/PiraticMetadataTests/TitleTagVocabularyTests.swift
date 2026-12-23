import XCTest
@testable import PiraticMetadata

final class TitleTagVocabularyTests: XCTestCase {
  func testEveryKeywordAndNameBelongsToOneTag() {
    let ids = TitleTagVocabulary.all.flatMap(\.keywordIDs)
    XCTAssertEqual(ids.count, Set(ids).count)
    XCTAssertEqual(TitleTagVocabulary.all.count, Set(TitleTagVocabulary.all.map(\.ru)).count)
    XCTAssertEqual(TitleTagVocabulary.all.count, Set(TitleTagVocabulary.all.map(\.en)).count)
  }

  func testMoodsAreLeftOutAndSynonymsAreOneTag() {
    // Dexter: Resurrection's own keywords, «relentless cop» and «blood» among them.
    let keywords = [TitleKeyword(id: 242, name: "new york city"), TitleKeyword(id: 818, name: "based on novel or book"),
                    TitleKeyword(id: 9826, name: "murder"), TitleKeyword(id: 161982, name: "murder investigation"),
                    TitleKeyword(id: 10714, name: "serial killer"), TitleKeyword(id: 284439, name: "blood"),
                    TitleKeyword(id: 333304, name: "relentless cop")]
    XCTAssertEqual(TitleTagVocabulary.words(for: keywords).map(\.en),
                   ["Serial Killer", "Murder", "Based on a Book", "New York City"])
  }

  func testListPath() throws {
    let murder = try XCTUnwrap(TitleTagVocabulary.words(for: [TitleKeyword(id: 9826, name: "murder")]).first)
    XCTAssertEqual(murder.discoverPath(isSeries: true),
                   "discover/tv?with_keywords=9826%7C161982%7C207046&sort_by=popularity.desc")
  }
}
