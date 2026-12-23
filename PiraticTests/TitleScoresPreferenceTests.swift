import XCTest
@testable import Piratic
import PiraticMetadata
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

  // MARK: - The score on a large episode card

  @MainActor
  func testEpisodeCardScoreSkipsAServiceSwitchedOff() {
    var episode = EpisodeSchedule(episodeNumber: 1, seasonNumber: 1, voteAverage: 7.5)
    episode.imdbRating = 8.1
    XCTAssertEqual(SeasonsRailView.cardScore(episode, scores: TitleScoresPreference()), 8.1)
    let withoutIMDb = TitleScoresPreference(showsAll: false, hidden: "imdb", ordersManually: false, order: "")
    XCTAssertEqual(SeasonsRailView.cardScore(episode, scores: withoutIMDb), 7.5)
  }

  @MainActor
  func testEpisodeCardHasNoScoreBeforeItsMinute() {
    let airs = Date()
    var episode = EpisodeSchedule(episodeNumber: 1, seasonNumber: 1, airDate: airs, voteAverage: 7.5)
    episode.hasAirTime = true
    let scores = TitleScoresPreference()
    XCTAssertNil(SeasonsRailView.cardScore(episode, scores: scores, now: airs.addingTimeInterval(-60)))
    XCTAssertEqual(SeasonsRailView.cardScore(episode, scores: scores, now: airs.addingTimeInterval(60)), 7.5)
  }

#if !os(tvOS)
  /// The settings preview crashed on a Home with cards in it.
  @MainActor
  func testEpisodeCardPreviewTakesDifferentSeries() {
    func card(_ id: Int, _ url: String, isSeries: Bool = true) -> MediaCard {
      MediaCard(id: id, posterURL: "", title: "Card", landscapeImageURL: url, isSeries: isSeries)
    }
    let cards = [card(1, "a"), card(1, "a"), card(2, "", isSeries: true), card(3, "film", isSeries: false),
                 card(4, "b"), card(5, "c"), card(6, "d"), card(7, "e")]
    XCTAssertEqual(EpisodeCardStylePreview.pictures(from: cards), ["a", "b", "c", "d"])
  }
#endif
}
