//
//  TrackerSyncTests.swift
//  PiraticTests
//
//  The trackers and the other services of Settings in the app: their order and accounts. What
//  each is sent and what it says about itself is tested without the app, in TrackersTests and
//  IntegrationsTests.
//

import Integrations
@testable import PiraticUI
import ProviderAddon
import XCTest
@testable import Piratic

@MainActor
final class TrackerSyncTests: XCTestCase {
  /// Queued marks name the service by this id, and go out in this order.
  func testEveryTrackerIsInTheListOnce() {
    XCTAssertEqual(TrackerSync.services.map(\.tracker.id.rawValue),
                   ["simkl", "shikimori", "anilist", "trakt", "wetrakr", "myshows", "cub"])
    XCTAssertEqual(Set(TrackerSync.services.compactMap(\.integration)), Set(Integration.trackers))
  }

  // MARK: Plugins by link

  private final class Keychain: KeychainDataStore, @unchecked Sendable {
    var items: [String: Data] = [:]
    var isLocked = false
    func getData(_ key: String) throws -> Data? {
      if isLocked { throw CocoaError(.fileReadNoPermission) }
      return items[key]
    }
    func set(_ value: Data, key: String) throws { items[key] = value }
    func remove(_ key: String) throws { items[key] = nil }
    func removeAll() throws { items = [:] }
  }

  private func plugin(_ id: String, host: String = "shelf.example") async throws -> Addon {
    let manifest = #"{"id": "\#(id)", "name": "\#(id)", "types": ["movie"], "resources": ["player"]}"#
    return try await Addon.connect(to: "https://\(host)/key/manifest.json") { _ in (Data(manifest.utf8), 200) }
  }

  func testPluginsAreKeptInTheKeychainAlone() async throws {
    let keychain = Keychain()
    let storage = KeychainStorageImpl(synchronizableStore: keychain, localStore: Keychain())
    let store = AddonStore(storage: storage)
    let (one, two) = (try await plugin("one"), try await plugin("two"))
    XCTAssertNil(store.add(one))
    XCTAssertNil(store.add(two))
    XCTAssertEqual(AddonStore(storage: storage).addons.map(\.id), [one.id, two.id])
    XCTAssertTrue(NetworkDiagnostics.isPrivate(one.address.manifestURL), "its link may hold a key")

    // A device that can't read its Keychain now has not lost its plugins, nor may add over them.
    keychain.isLocked = true
    store.reload()
    XCTAssertEqual(store.addons.count, 2)
    XCTAssertTrue(store.isUnreadable)
    let three = try await plugin("three")
    XCTAssertNotNil(store.add(three))
    keychain.isLocked = false

    store.remove(one)
    XCTAssertEqual(store.addons.map(\.id), [two.id])
    store.remove(two)
    XCTAssertTrue(keychain.items.isEmpty, "a removed link is forgotten")
  }

  func testAPluginIsNamedApartFromTheServices() async throws {
    let shelf = try await plugin("trakt")
    XCTAssertFalse(TrackerSync.services.contains { $0.tracker.id == shelf.id })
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
      (.myShows, MyShowsAccount.connectedDefaultsKey), (.cub, CubAccount.usernameDefaultsKey),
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
