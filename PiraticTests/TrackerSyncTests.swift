//
//  TrackerSyncTests.swift
//  PiraticTests
//
//  The trackers and the other services of Settings in the app: their order and accounts. What
//  each is sent and what it says about itself is tested without the app, in TrackersTests and
//  IntegrationsTests.
//

import Integrations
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

  // MARK: Settings › Integrations

  /// The module names where each account and key is kept; the account itself writes there.
  func testAccountsAreKeptWhereTheirServicesSay() {
    let accounts: [(Integration, String)] = [
      (.trakt, TraktAccount.usernameDefaultsKey), (.plex, PlexAccount.usernameDefaultsKey),
      (.simkl, SimklAccount.usernameDefaultsKey), (.shikimori, ShikimoriAccount.usernameDefaultsKey),
      (.anilist, AniListAccount.usernameDefaultsKey), (.wetrakr, WetrakrAccount.usernameDefaultsKey),
      (.myShows, MyShowsAccount.connectedDefaultsKey),
    ]
    for (service, key) in accounts { XCTAssertEqual(service.accountEntry?.storageKey, key, service.id) }
    XCTAssertEqual(Set(accounts.map(\.0)), Set(Integration.allCases.filter { $0.accountEntry != nil }))
  }

  func testEveryAccountCanSignIn() {
    for service in Integration.allCases where service.accountEntry != nil {
      XCTAssertEqual(service.tokenAccount != nil, service.tokenEntry != nil, service.id)
      XCTAssertEqual(service.account != nil, service.tokenEntry == nil, service.id)
    }
  }

  /// A page that draws the state is drawn again when a switch changes.
  func testAChangedSwitchIsCounted() {
    let key = "doubanMetadataEnabled"
    let before = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(before, forKey: key) }
    let count = IntegrationChanges.shared.count
    UserDefaults.standard.set(Integration.douban.isDataOn ? false : true, forKey: key)
    XCTAssertGreaterThan(IntegrationChanges.shared.count, count)
  }

  func testEverySwitchFollowsTheViewer() {
    for service in Integration.allCases {
      if let key = service.dataSwitch?.key { XCTAssertTrue(SyncedSettings.includes(key), service.id) }
    }
  }
}
