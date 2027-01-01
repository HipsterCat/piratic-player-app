//
//  IntegrationsTests.swift
//  IntegrationsTests
//
//  Each service's description of itself: nothing missing, nothing said twice, and the state
//  Settings shows for what is stored.
//

import Foundation
import XCTest
@testable import Integrations

final class IntegrationsTests: XCTestCase {
  private let defaults = UserDefaults.standard

  override func setUp() { forgetEverything() }
  override func tearDown() { forgetEverything() }

  private func forgetEverything() { Integration.storageKeys.forEach(defaults.removeObject) }

  // MARK: The descriptions

  func testEveryServiceIsListedOnce() {
    let ids = Integration.allCases.map(\.id)
    XCTAssertEqual(Set(ids).count, ids.count)
    XCTAssertEqual(Integration.withID("trakt"), .trakt)
    XCTAssertNil(Integration.withID("nobody"))
  }

  /// A file in `Services/` without its line in `allCases` would compile and never show.
  func testEveryFileHasItsLine() throws {
    let folder = package.appending(path: "Sources/Integrations/Services")
    let files = try FileManager.default.contentsOfDirectory(atPath: folder.path()).filter { $0.hasSuffix(".swift") }
    XCTAssertEqual(Set(files.map { $0.dropLast(".swift".count).lowercased() }),
                   Set(Integration.allCases.map { $0.id.lowercased() }))
  }

  func testNoTwoSwitchesShareAKey() {
    let keys = Integration.allCases.flatMap { service in
      [service.dataSwitch?.key, service.keyEntry?.validatedKey, service.keyEntry?.enabledKey,
       service.accountEntry?.storageKey].compactMap(\.self) + service.trackingSwitches.map(\.key)
    }
    XCTAssertEqual(Set(keys).count, keys.count)
    XCTAssertFalse(keys.contains { $0.contains(".") }, "TVSettingKit reads a dot as a path")
    let sources = Integration.allCases.compactMap(\.skipTimes)
    XCTAssertEqual(Set(sources).count, sources.count)
  }

  func testEveryWordIsInTheAppsStrings() throws {
    struct Catalog: Decodable {
      struct Entry: Decodable { let localizations: [String: Localization]? }
      struct Localization: Decodable {}
      let strings: [String: Entry]
    }
    let file = package.appending(path: "../../Piratic/Resources/Localizable.xcstrings")
    let strings = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file)).strings
    for service in Integration.allCases {
      var keys = [service.aboutKey, service.helpKey]
      keys += service.provides.map(\.titleKey) + service.notes.flatMap { [$0.titleKey, $0.textKey] }
      keys += ([service.dataSwitch].compactMap(\.self) + service.trackingSwitches).flatMap { [$0.titleKey, $0.footerKey] }
      keys += [service.keyEntry?.promptKey, service.keyEntry?.rejectedKey, service.tokenEntry?.promptKey,
               service.accountEntry?.titleKey, service.accountEntry?.signOutKey,
               service.tracking?.benefitKey].compactMap(\.self)
      for key in keys {
        XCTAssertNotNil(strings[key]?.localizations?["ru"], "\(service.id): «\(key)» has no Russian")
      }
    }
  }

  func testEveryMarkIsInTheCatalogue() throws {
    let catalogue = package.appending(path: "Sources/PiraticUI/Media.xcassets").path()
    let marks = Set(try FileManager.default.subpathsOfDirectory(atPath: catalogue)
      .filter { $0.hasSuffix(".imageset") }.compactMap { $0.split(separator: "/").last.map(String.init) })
    for service in Integration.allCases {
      for mark in [service.icon.mark].compactMap(\.self) + service.provides.compactMap(\.mark) {
        XCTAssertTrue(marks.contains("\(mark).imageset"), "\(service.id): \(mark)")
      }
    }
  }

  // MARK: The state

  func testASourceOfTheWorkerIsOnUntilSwitchedOff() {
    XCTAssertEqual(Integration.douban.status, .byDefault)
    XCTAssertTrue(Integration.douban.hasDataSwitch)
    defaults.set(false, forKey: "doubanMetadataEnabled")
    XCTAssertEqual(Integration.douban.status, .notConnected)
    XCTAssertFalse(Integration.douban.isDataOn)
    XCTAssertEqual(Integration.imdb.status, .byDefault, "no switch of its own: always on")
  }

  func testAKeyOfOnesOwn() {
    XCTAssertEqual(Integration.kinopoisk.status, .byDefault)
    XCTAssertEqual(Integration.omdb.status, .notConnected)
    XCTAssertTrue(Integration.additional.contains(.omdb))
    defaults.set(true, forKey: "omdbAPIKeyValidated")
    XCTAssertEqual(Integration.omdb.status, .apiKey)
    XCTAssertTrue(Integration.available.contains(.omdb))
    defaults.set(false, forKey: "omdbAPIKeyEnabled")
    XCTAssertEqual(Integration.omdb.status, .notConnected)
    XCTAssertTrue(Integration.omdb.isConnected, "switched off, still stored")
  }

  func testAnAccount() {
    XCTAssertEqual(Integration.plex.status, .notConnected)
    XCTAssertEqual(Integration.anilist.status, .byDefault, "its scores need no account")
    defaults.set("sasha", forKey: "anilistUsername")
    XCTAssertEqual(Integration.anilist.status, .account("sasha"))
    // Without the app's Client ID (there is none in a test) Trakt has nothing to show.
    XCTAssertEqual(Integration.trakt.status, .notConnected)
    XCTAssertFalse(Integration.trakt.hasDataSwitch)
  }

  func testAnAccountByTokenHasNoName() {
    XCTAssertEqual(Integration.myShows.status, .byDefault)
    defaults.set(true, forKey: "myShowsConnected")
    XCTAssertEqual(Integration.myShows.status, .connected)
  }

  // MARK: Watch Tracking

  func testWhatGoesWhere() {
    XCTAssertEqual(Set(Integration.trackers), Set(Integration.allCases.filter { $0.tracking != nil }))
    XCTAssertEqual(Integration.Tracked.watchingNow.trackers, [.trakt, .wetrakr, .cub])
    XCTAssertEqual(Integration.Tracked.watched.trackers, Integration.trackers)
    XCTAssertEqual(Integration.Tracked.bookmarks.trackers, [.trakt, .cub])
    XCTAssertEqual(Integration.Tracked.ratings.trackers, Integration.trackers.filter { $0 != .myShows && $0 != .cub })
    XCTAssertEqual(Integration.trakt.trackingSwitches.count, 3)
    XCTAssertEqual(Integration.simkl.trackingSwitches.count, 2)
    XCTAssertEqual(Integration.myShows.trackingSwitches.count, 1)
  }

  func testATrackerIsToldOnlyWhenSignedInAndOn() {
    XCTAssertFalse(Integration.simkl.isTracking(.watched))
    defaults.set("sasha", forKey: "simklUsername")
    XCTAssertTrue(Integration.simkl.isTracking(.watched))
    XCTAssertFalse(Integration.simkl.isTracking(.bookmarks))
    defaults.set(false, forKey: "simklHistoryEnabled")
    XCTAssertFalse(Integration.simkl.isTracking(.watched))
    XCTAssertTrue(Integration.simkl.isTracking(.ratings))
  }

  func testCUBIsToldOfBookmarksOnlyWhenAsked() {
    defaults.set("sasha", forKey: "cubUsername")
    XCTAssertTrue(Integration.cub.isTracking(.watched))
    XCTAssertFalse(Integration.cub.isTracking(.bookmarks))
    defaults.set(true, forKey: "cubBookmarksEnabled")
    XCTAssertTrue(Integration.cub.isTracking(.bookmarks))
  }

  /// `Packages/Piratic`.
  private var package: URL {
    URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }
}
