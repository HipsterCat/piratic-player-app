import XCTest
@testable import PiraticUI

/// What an Apple TV poster says by the viewer's choice (`TVPosterLook`).
final class TVPosterLookTests: XCTestCase {
  private let all = MediaScores(imdb: 7.0, imdbVotes: 100, kinopoisk: 8.0, kinopoiskVotes: 900,
                                tmdb: 6.0, tmdbVotes: 5_000)

  private func sources(_ look: TVPosterLook, _ scores: MediaScores) -> [MediaScoreLogo.Source] {
    look.scores(of: scores).map(\.source)
  }

  func testTwoScoresAtMostAndTMDBOnlyForAMissingOne() {
    XCTAssertEqual(sources(TVPosterLook(), all), [.kinopoisk, .imdb])
    XCTAssertEqual(sources(TVPosterLook(sortsByVotes: false), all), [.imdb, .kinopoisk])
    XCTAssertEqual(sources(TVPosterLook(sources: .imdb), all), [.imdb])
    XCTAssertEqual(sources(TVPosterLook(sources: .kinopoisk), MediaScores(imdb: 7, tmdb: 6)), [.tmdb])
    XCTAssertEqual(sources(TVPosterLook(sortsByVotes: false), MediaScores(imdb: 7, tmdb: 6)), [.imdb, .tmdb])
    XCTAssertTrue(sources(TVPosterLook(), .empty).isEmpty)
    XCTAssertTrue(sources(TVPosterLook(), MediaScores(kinopoiskVotes: 40)).isEmpty, "voters, no score yet")
  }

  func testAServicesOwnPageShowsItsScoreAlone() {
    var scores = all
    scores.service = .init(source: .myAnimeList, score: 8.8, votes: 10)
    XCTAssertEqual(sources(TVPosterLook(sources: .kinopoisk), scores), [.myAnimeList])
  }

  func testMarksFollowTheAppUntilChosenHere() throws {
    let name = "TVPosterLookTests.marks"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    defer { defaults.removePersistentDomain(forName: name) }
    XCTAssertEqual(TVPosterLook.stored(in: defaults).marks, .color)
    defaults.set("monochrome", forKey: MediaScoreStyle.storageKey)
    XCTAssertEqual(TVPosterLook.stored(in: defaults).marks, .monochrome)
    defaults.set("colorOnFocus", forKey: TVPosterLook.marksKey)
    let marks = TVPosterLook.stored(in: defaults).marks
    XCTAssertEqual(marks, .colorOnFocus)
    XCTAssertEqual(marks.style(focused: false), .monochrome)
    XCTAssertEqual(marks.style(focused: true), .color)
  }

  func testRatingsStandInOnePlace() {
    for caption in [TVPosterLook.Caption.scores, .star] {
      for badge in [TVPosterLook.Badge.scores, .star] {
        let look = TVPosterLook(caption: caption, badge: badge)
        XCTAssertEqual(look.caption, .title)
        XCTAssertEqual(look.badge, badge)
      }
      XCTAssertEqual(TVPosterLook(caption: caption).caption, caption)
    }
    XCTAssertEqual(TVPosterLook(caption: .none, badge: .scores).caption, .none)
  }

  func testTheBadgeHasTheMostVotedOnTopWhateverTheLineDoes() {
    let look = TVPosterLook(sortsByVotes: false)
    XCTAssertEqual(look.scores(of: all, mostVotedFirst: true).map(\.source), [.kinopoisk, .imdb])
  }

  func testMarksStandLeftUntilChosen() throws {
    let name = "TVPosterLookTests.side"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    defer { defaults.removePersistentDomain(forName: name) }
    XCTAssertEqual(TVPosterLook.stored(in: defaults).badgeSide, .leading)
    defaults.set("trailing", forKey: TVPosterLook.badgeSideKey)
    XCTAssertEqual(TVPosterLook.stored(in: defaults).badgeSide, .trailing)
  }

  func testStoredChoices() throws {
    let name = "TVPosterLookTests"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    defer { defaults.removePersistentDomain(forName: name) }
    XCTAssertEqual(TVPosterLook.stored(in: defaults), TVPosterLook(), "a title on focus, no badge")

    defaults.set("star", forKey: TVPosterLook.captionKey)
    defaults.set("always", forKey: TVPosterLook.captionMomentKey)
    defaults.set("scores", forKey: TVPosterLook.badgeKey)
    defaults.set("junk", forKey: TVPosterLook.badgeMomentKey)
    // Hidden on the phone's covers: the Apple TV has its own switch for that.
    defaults.set(false, forKey: MediaCardDisplayPreferences.showIMDbRatingKey)
    defaults.set(false, forKey: MediaCardDisplayPreferences.showKinopoiskRatingKey)
    XCTAssertEqual(TVPosterLook.stored(in: defaults),
                   TVPosterLook(caption: .title, captionMoment: .always, badge: .scores, badgeMoment: .onFocus,
                                sources: .both))
  }
}
