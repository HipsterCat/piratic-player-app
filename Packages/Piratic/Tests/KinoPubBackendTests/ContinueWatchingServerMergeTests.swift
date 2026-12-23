//
//  ContinueWatchingServerMergeTests.swift
//

import XCTest
@testable import KinoPubBackend

final class ContinueWatchingServerMergeTests: XCTestCase {
  private typealias Merge = ContinueWatchingServerMerge

  private func at(_ minutes: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60) }

  func testWithoutServersTheRowIsLeftAsItIs() {
    let cards = [Merge.Card(itemID: 1, date: at(1)), .init(itemID: 2), .init(itemID: 3, date: at(9))]
    XCTAssertEqual(Merge.plan(cards: cards, places: [], plays: [:]), .init(order: [1, 2, 3], taken: [:]))
  }

  func testATitleOfTheServerAloneRanksByItsLastPlay() {
    let cards = [Merge.Card(itemID: 1, date: at(30)), .init(itemID: 2, date: at(10)), .init(itemID: 3)]
    let plan = Merge.plan(cards: cards, places: [.init(itemID: 9, progress: 0.3, date: at(20)),
                                                 .init(itemID: 8, season: 1, episode: 2, date: at(5))], plays: [:])
    XCTAssertEqual(plan.order, [1, 9, 2, 8, 3])
    XCTAssertEqual(plan.taken, [9: 0, 8: 1])
  }

  func testOneCardForATitleTwoServersAndTheRowHave() {
    let plan = Merge.plan(cards: [.init(itemID: 1, date: at(30)), .init(itemID: 2, progress: 0.1, date: at(10))],
                          places: [.init(itemID: 2, progress: 0.4, date: at(40)),
                                   .init(itemID: 2, progress: 0.6, date: at(20))], plays: [:])
    XCTAssertEqual(plan.order, [2, 1])
    XCTAssertEqual(plan.taken, [2: 0], "the place played last")
  }

  func testAPlaceBehindTheRowNeverTakesTheViewerBack() {
    let cards = [Merge.Card(itemID: 1, date: at(30)), .init(itemID: 2, season: 2, video: 3, progress: 0.2, date: at(10)),
                 .init(itemID: 3, progress: 0.7, date: at(5))]
    let plan = Merge.plan(cards: cards, places: [.init(itemID: 2, season: 1, episode: 9, progress: 0.9, date: at(40)),
                                                 .init(itemID: 3, progress: 0.5, date: at(4))], plays: [:])
    XCTAssertEqual(plan.order, [2, 1, 3], "watched there last, so it goes up")
    XCTAssertEqual(plan.taken, [:])
  }

  func testTheSameEpisodeNotBegunThereKeepsItsBar() {
    let cards = [Merge.Card(itemID: 2, season: 1, video: 3, progress: 0.2, date: at(10))]
    XCTAssertEqual(Merge.plan(cards: cards, places: [.init(itemID: 2, season: 1, episode: 3, date: at(40))], plays: [:]).taken, [:])
  }

  func testABookmarkedSeriesTakesTheServersEpisode() {
    let cards = [Merge.Card(itemID: 2, date: at(10))]
    XCTAssertEqual(Merge.plan(cards: cards, places: [.init(itemID: 2, season: 1, episode: 3, date: at(9))], plays: [:]).taken, [2: 0])
  }

  /// A play in our player is reported to the server: its place is that same play.
  func testThisDevicesOwnPlayStands() {
    let cards = [Merge.Card(itemID: 2, progress: 0.5, date: at(10))]
    let plays = [2: Merge.Play(date: at(10), isFinished: false), 7: Merge.Play(date: at(10), isFinished: true)]
    let plan = Merge.plan(cards: cards, places: [.init(itemID: 2, progress: 0.51, date: at(11)),
                                                 .init(itemID: 7, progress: 0.88, date: at(11))], plays: plays)
    XCTAssertEqual(plan.taken, [:], "a film finished here does not come back")
    XCTAssertEqual(plan.order, [2])
    XCTAssertEqual(Merge.plan(cards: cards, places: [.init(itemID: 2, progress: 0.8, date: at(60))], plays: plays).taken, [2: 0],
                   "watched on there since")
  }

  func testAfterAnEpisodeFinishedHereTheServersNextOne() {
    let plays = [5: Merge.Play(date: at(10), season: 1, episode: 4, isFinished: true)]
    func taken(_ season: Int, _ episode: Int) -> [Int: Int] {
      Merge.plan(cards: [], places: [.init(itemID: 5, season: season, episode: episode, date: at(9))], plays: plays).taken
    }
    XCTAssertEqual(taken(1, 4), [:])
    XCTAssertEqual(taken(1, 5), [5: 0])
    XCTAssertEqual(taken(2, 1), [5: 0])
  }
}
