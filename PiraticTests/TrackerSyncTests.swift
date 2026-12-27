//
//  TrackerSyncTests.swift
//  PiraticTests
//
//  The trackers in the app: their order, switches and accounts. What each service is sent
//  is tested without the app, in TrackersTests.
//

import XCTest
@testable import Piratic

@MainActor
final class TrackerSyncTests: XCTestCase {
  /// Queued marks name the service by this id, and go out in this order.
  func testEveryTrackerIsInTheListOnce() {
    XCTAssertEqual(TrackerSync.trackers.map(\.tracker.id.rawValue),
                   ["simkl", "shikimori", "anilist", "trakt", "wetrakr", "myshows"])
    XCTAssertEqual(Set(TrackerSync.trackers.map(\.integration)), Set(Integration.trackers))
  }

  func testMyShowsTokenAsPasted() {
    XCTAssertEqual(MyShowsAccount.normalized("  Bearer abc.def\n"), "abc.def")
    XCTAssertNil(MyShowsAccount.normalized("  \n"))
    XCTAssertNil(MyShowsAccount.normalized("токен"), "a header takes ASCII only")
  }

  // MARK: Settings › Watch Tracking

  func testEveryTrackerHasItsOwnHistorySwitch() {
    let keys = Integration.trackers.compactMap { $0.trackingKey(.watched) }
    XCTAssertEqual(keys.count, Integration.trackers.count)
    XCTAssertEqual(Set(keys).count, keys.count)
    XCTAssertFalse(keys.contains { $0.contains(".") }, "TVSettingKit reads a dot as a path")
  }

  func testWhatGoesWhere() {
    XCTAssertEqual(Integration.Tracked.watchingNow.trackers, [.trakt, .wetrakr])
    XCTAssertEqual(Integration.Tracked.watched.trackers, Integration.trackers)
    XCTAssertEqual(Integration.Tracked.bookmarks.trackers, [.trakt])
    XCTAssertNil(Integration.plex.trackingKey(.watched))
    XCTAssertEqual(Integration.Tracked.ratings.trackers, Integration.trackers.filter { $0 != .myShows })
    XCTAssertEqual(Integration.trakt.trackingSwitches.count, 3)
    XCTAssertEqual(Integration.simkl.trackingSwitches.count, 2)
    XCTAssertEqual(Integration.myShows.trackingSwitches.count, 1)
  }
}
