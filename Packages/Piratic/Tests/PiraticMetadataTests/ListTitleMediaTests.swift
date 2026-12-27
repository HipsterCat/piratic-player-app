import PiraticMedia
import XCTest
@testable import PiraticMetadata

final class ListTitleMediaTests: XCTestCase {
  func testARowBecomesAFragmentInTheLanguageItWasAskedIn() {
    var row = CatalogTitlesClient.ListTitle(
      tmdbID: 259878, isSeries: true, title: "Воут: Восхождение", originalTitle: "Vought Rising", year: 2027,
      posterPath: nil, voteAverage: 8, voteCount: 12, overview: "")
    row.releaseDay = "2027-02-03"
    let fragment = row.mediaFragment(language: .ru)

    XCTAssertEqual(fragment.source, .tmdb)
    XCTAssertEqual(fragment.language, "ru")
    XCTAssertEqual(fragment.entity.kind, .show)
    XCTAssertEqual(fragment.entity.id(.tmdb), "259878")
    XCTAssertEqual(fragment.entity.title, "Воут: Восхождение")
    XCTAssertEqual(fragment.entity.originalTitle, "Vought Rising")
    XCTAssertEqual(fragment.entity.release, .day(year: 2027, month: 2, day: 3))
    XCTAssertEqual(fragment.entity.scores, [Score(.tmdb, value: 8, votes: 12)].compactMap { $0 })
    XCTAssertNil(fragment.entity.synopsis.best, "an empty overview is nothing said")
  }

  func testATitleWithNoDayKeepsItsYearAndOneWithNeitherSaysNothing() {
    func film(year: Int?) -> MediaEntity {
      CatalogTitlesClient.ListTitle(tmdbID: 1, isSeries: false, title: "Film", originalTitle: nil, year: year,
                                    posterPath: nil, voteAverage: nil, voteCount: nil, overview: nil)
        .mediaFragment(language: .en).entity
    }
    XCTAssertEqual(film(year: 1999).release, .year(1999))
    XCTAssertNil(film(year: nil).release)
    XCTAssertEqual(film(year: nil).kind, .movie)
  }
}
