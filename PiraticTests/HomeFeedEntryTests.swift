//
//  HomeFeedEntryTests.swift
//  PiraticTests
//
//  Home's feed: every part of the app is in it, and it goes on for hundreds of rows
//  (Sasha, 2026-12-25).
//

import XCTest
import PiraticMetadata
@testable import Piratic

@MainActor
final class HomeFeedEntryTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_798_000_000)  // 2026-12-23

  func testHoldsEveryPartOfTheAppNearTheTop() {
    let top = HomeFeedEntry.feed(collections: [], now: now).prefix(20).map(\.id)
    for part in ["themes-0", "calendar", "services", "channels", "critics-year", "alltime-films",
                 "alltime-series", "streaming", "anime", "reality", "people", "standup", "studios"] {
      XCTAssertTrue(top.contains("feed-\(part)"), part)
    }
  }

  func testGoesOnForHundredsOfRowsEachOnce() {
    let feed = HomeFeedEntry.feed(collections: [], now: now)
    XCTAssertGreaterThan(feed.count, 300)
    XCTAssertEqual(Set(feed.map(\.id)).count, feed.count)
  }

  func testIsTheSameAllDayAndAnotherTomorrow() {
    let ids = HomeFeedEntry.feed(collections: [], now: now).map(\.id)
    XCTAssertEqual(ids, HomeFeedEntry.feed(collections: [], now: now.addingTimeInterval(60)).map(\.id))
    XCTAssertNotEqual(ids, HomeFeedEntry.feed(collections: [], now: now.addingTimeInterval(86_400)).map(\.id))
  }

  func testLeavesOutTheListsAlreadyOnThePage() {
    let taken: Set<String> = ["trending/all/week", "movie/top_rated"]
    for case .list(let list) in HomeFeedEntry.feed(collections: [], taken: taken, now: now).map(\.kind) {
      XCTAssertFalse(taken.contains(list.path))
    }
  }

  func testEveryTitleIsTranslated() {
    for entry in HomeFeedEntry.feed(collections: [], now: now) {
      switch entry.kind {
      case .list(let list): XCTAssertFalse(list.titleKey.localized.contains("HomeFeed_"), list.titleKey)
      case .capsules(let key, let capsules):
        XCTAssertFalse(key.localized.contains("HomeFeed_"), key)
        for capsule in capsules { XCTAssertFalse(capsule.title.contains("HomeFeed_"), capsule.title) }
      default: break
      }
    }
  }
}
