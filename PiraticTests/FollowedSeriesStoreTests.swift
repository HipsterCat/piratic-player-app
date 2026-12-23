//
//  FollowedSeriesStoreTests.swift
//  PiraticTests
//

import XCTest
import KinoPubBackend
import PiraticUI
@testable import Piratic

@MainActor
final class FollowedSeriesStoreTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let day: TimeInterval = 24 * 60 * 60

  private func item(_ id: Int) -> WatchingItem {
    WatchingItem(id: id, type: "serial", title: "Дом Дракона / House of the Dragon",
                 posters: MediaItem.mock(id: id).posters, total: 18, watched: 16, new: 2)
  }

  func testASeriesThatLeftTheListStaysFollowed() {
    let store = FollowedSeriesStore(fileURL: nil)
    store.observe([item(1), item(2)], now: now)
    store.observe([item(2)], now: now)
    XCTAssertEqual(Set(store.followed.map(\.itemID)), [1, 2])
    XCTAssertEqual(store.series[1]?.title, "Дом Дракона")
  }

  func testAnUnfollowLeavesAtOnceAndAFailedOneReturns() {
    let store = FollowedSeriesStore(fileURL: nil)
    store.observe([item(1)], now: now)
    store.mark(1, isFollowed: false, now: now)
    XCTAssertTrue(store.followed.isEmpty)
    XCTAssertTrue(store.isUnfollowed(1))
    store.mark(1, isFollowed: true, now: now)
    XCTAssertEqual(store.followed.map(\.itemID), [1])
  }

  func testAListThatLeftBeforeTheUnfollowDoesNotBringItBack() {
    let store = FollowedSeriesStore(fileURL: nil)
    store.observe([item(1)], now: now)
    store.mark(1, isFollowed: false, now: now)
    store.observe([item(1)], now: now, isFollowed: { _ in false })
    XCTAssertTrue(store.followed.isEmpty)
  }

  func testOnlyASeriesGoneFromTheListIsAskedAndOnceADay() {
    let store = FollowedSeriesStore(fileURL: nil)
    store.observe([item(1), item(2), item(3)], now: now)
    XCTAssertEqual(store.unconfirmed(among: [1, 2], listed: [2], now: now), [1], "3 has no date to show")
    store.confirm(1, now: now)
    XCTAssertEqual(store.unconfirmed(among: [1, 2], listed: [2], now: now.addingTimeInterval(day - 1)), [])
    XCTAssertEqual(store.unconfirmed(among: [1, 2], listed: [2], now: now.addingTimeInterval(day)), [1])
  }

  func testANeverFollowedSeriesIsNotKept() {
    let store = FollowedSeriesStore(fileURL: nil)
    store.observe(MediaCard(id: 1, posterURL: "", title: "A", isSeries: true), isFollowed: false, now: now)
    store.observe(MediaCard(id: 2, posterURL: "", title: "B", isSeries: true), isFollowed: true, now: now)
    XCTAssertEqual(Array(store.series.keys), [2])
  }

  func testItIsReadBackAndClearedWithTheAccount() {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("followed-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let store = FollowedSeriesStore(fileURL: url)
    store.observe([item(1)], now: now)
    XCTAssertEqual(FollowedSeriesStore(fileURL: url).series, store.series)
    store.clear()
    XCTAssertTrue(FollowedSeriesStore(fileURL: url).series.isEmpty)
  }
}
