//
//  UserRatingTests.swift
//  PiraticTests
//
//  The viewer's ratings: kept, merged between devices, and what each service is sent. No
//  test here talks to a service.
//

import XCTest
@testable import Piratic

@MainActor
final class UserRatingTests: XCTestCase {
  private func makeStore() -> (UserRatingStore, UserDefaults) {
    let suite = "UserRatingTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
    return (UserRatingStore(defaults: defaults, cloud: nil), defaults)
  }

  // MARK: Store

  func testTitleSeasonAndEpisodeAreSeparateAndKept() {
    let (store, defaults) = makeStore()
    store.setScore(9, itemID: 7)
    store.setScore(8, itemID: 7, season: 1)
    store.setScore(6, itemID: 7, season: 1, episode: 3)
    let reopened = UserRatingStore(defaults: defaults, cloud: nil)
    XCTAssertEqual(reopened.score(itemID: 7), 9)
    XCTAssertEqual(reopened.score(itemID: 7, season: 1), 8)
    XCTAssertEqual(reopened.score(itemID: 7, season: 1, episode: 3), 6)
    XCTAssertNil(reopened.score(itemID: 7, season: 2))
  }

  func testARatingTakenBackBeatsTheOlderOneOfAnotherDevice() {
    let old = Date(timeIntervalSince1970: 100), new = Date(timeIntervalSince1970: 200)
    let merged = UserRatingStore.merged(["7": UserRating(score: 0, ratedAt: new)],
                                        ["7": UserRating(score: 9, ratedAt: old), "8": UserRating(score: 5, ratedAt: old)])
    XCTAssertEqual(merged["7"]?.score, 0)
    XCTAssertEqual(merged["8"]?.score, 5)
    XCTAssertEqual(UserRatingStore.decode(UserRatingStore.encode(merged)), merged)
  }

  // MARK: The sheet's first state

  func testAWholeSeasonIsNeverMarkedUnasked() {
    let film = RatingTarget(itemID: 1, isSeries: false, name: "A")
    let episode = RatingTarget(itemID: 1, isSeries: true, season: 1, episode: 1, name: "A")
    let season = RatingTarget(itemID: 1, isSeries: true, season: 1, name: "A")
    let series = RatingTarget(itemID: 1, isSeries: true, name: "A")
    XCTAssertEqual(RatingSheet.initialWatched(film, saved: nil), .now)
    XCTAssertEqual(RatingSheet.initialWatched(episode, saved: nil), .now)
    XCTAssertEqual(RatingSheet.initialWatched(season, saved: nil), .keep)
    XCTAssertEqual(RatingSheet.initialWatched(series, saved: nil), .keep)
    XCTAssertEqual(RatingSheet.initialWatched(film, saved: 7), .keep)
    var watched = film
    watched.isWatched = true
    XCTAssertEqual(RatingSheet.initialWatched(watched, saved: nil), .keep)
  }

  func testARatingIsDatedInWholeSecondsAsItIsStored() {
    let (store, defaults) = makeStore()
    store.setScore(9, itemID: 7, at: Date(timeIntervalSince1970: 100.9))
    XCTAssertEqual(store.records, UserRatingStore(defaults: defaults, cloud: nil).records)
  }
}
