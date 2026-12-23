import XCTest
@testable import Piratic
import PiraticUI

/// Settings › Ratings: the tiles' switching rule and the covers' one choice.
final class TitleScoresPreferenceTests: XCTestCase {
  func testFirstTapFromAllHidesOnlyThatService() {
    // An older choice left in storage must not come back with the first tap.
    var preference = TitleScoresPreference(showsAll: true, hidden: "tmdb,trakt", ordersManually: false, order: "")
    preference.toggle(.letterboxd)
    XCTAssertFalse(preference.showsAll)
    XCTAssertEqual(preference.hidden, [.letterboxd])
    XCTAssertTrue(preference.isShown(.tmdb))
    XCTAssertFalse(preference.isShown(.letterboxd))
  }

  func testLastServiceBackOnIsAllAgain() {
    var preference = TitleScoresPreference(showsAll: false, hidden: "imdb", ordersManually: false, order: "")
    preference.toggle(.imdb)
    XCTAssertTrue(preference.showsAll)
    XCTAssertEqual(preference.storedHidden, "")
  }

  func testCoverChoiceMatchesTheTwoSwitches() {
    for choice in MediaCardCoverScores.allCases {
      XCTAssertEqual(MediaCardCoverScores(imdb: choice.showsIMDb, kinopoisk: choice.showsKinopoisk), choice)
    }
  }

  func testCoverScoresFollowTheChoice() {
    let scores = MediaScores(imdb: 8, kinopoisk: 7, tmdb: 6)
    XCTAssertFalse(scores.filteringPosterSources(imdb: false, kinopoisk: false).hasDisplayableScore)
    XCTAssertNil(scores.filteringPosterSources(imdb: true, kinopoisk: false).tmdbScore)
    XCTAssertEqual(MediaScores(kinopoisk: 7, tmdb: 6).filteringPosterSources(imdb: true, kinopoisk: false).tmdbScore, 6)
    XCTAssertEqual(scores.filteringPosterSources(imdb: true, kinopoisk: true), scores)
  }
}
