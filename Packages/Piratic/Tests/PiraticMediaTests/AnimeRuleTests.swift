import XCTest
@testable import PiraticMedia

final class AnimeRuleTests: XCTestCase {
  func testTheGenreDecidesWhereTheSourceHasIt() {
    XCTAssertTrue(AnimeRule.isAnime(genreIDs: ["anime", "action"], originalLanguage: "en"))
    XCTAssertFalse(AnimeRule.isAnime(genreIDs: ["drama"], originalLanguage: "ja"), "a Japanese film is not anime")
  }

  func testAnimationIsAnimeByItsLanguage() {
    XCTAssertTrue(AnimeRule.isAnime(genreIDs: ["animation"], originalLanguage: "ja"))
    XCTAssertTrue(AnimeRule.isAnime(genreIDs: ["animation"], originalLanguage: "zh"))
    XCTAssertFalse(AnimeRule.isAnime(genreIDs: ["animation"], originalLanguage: "en", countries: ["JP"]))
  }

  func testCountriesDecideOnlyWithoutALanguageAndAllTogether() {
    XCTAssertTrue(AnimeRule.isAnime(genreIDs: ["animation"], countries: ["JP"]))
    XCTAssertFalse(AnimeRule.isAnime(genreIDs: ["animation"], countries: ["US", "KR"]))
    XCTAssertFalse(AnimeRule.isAnime(genreIDs: ["animation"]))
  }
}
