//
//  AccountRelayTests.swift
//  PiraticTests
//
//  Sign-ins between a Mac and an Apple TV through the key-value store, without iCloud.
//

import CryptoKit
import XCTest
import ProviderJellyfin
@testable import Piratic

@MainActor
final class AccountRelayTests: XCTestCase {

  @MainActor private final class Cloud: AccountRelayCloud {
    var values: [String: Data] = [:]
    func relayKeys(prefix: String) -> [String] { values.keys.filter { $0.hasPrefix(prefix) } }
    func relayData(_ key: String) -> Data? { values[key] }
    func setRelayData(_ data: Data?, for key: String) { values[key] = data }
  }

  private struct Unreadable: Error {}

  /// A device with one account, its Keychain a variable.
  @MainActor private final class Device {
    var session: Data?
    var isUnreadable = false
    var applied = 0
    private(set) var relay: AccountRelay!
    private let suite = "AccountRelayTests.\(UUID().uuidString)"

    init(_ cloud: Cloud, session: String? = nil, list: Bool = false) {
      self.session = session.map { Data($0.utf8) }
      let key = Curve25519.KeyAgreement.PrivateKey()
      let join: @MainActor (Data, Data) -> Data = { mine, theirs in theirs + mine }
      let item = AccountRelay.Item(
        name: "account",
        read: { [unowned self] in
          if isUnreadable { throw Unreadable() }
          return self.session
        },
        write: { [unowned self] in self.session = $0 },
        merge: list ? join : nil)
      relay = AccountRelay(items: [item], cloud: cloud, defaults: UserDefaults(suiteName: suite)!,
                           loadKey: { key }, onApplied: { [unowned self] in applied += 1 })
    }

    var text: String? { session.map { String(decoding: $0, as: UTF8.self) } }

    func signOut() {
      session = nil
      relay.signedOut("account")
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }
  }

  func testASignInOnTheMacReachesAnAppleTVThatAppearedLater() {
    let cloud = Cloud()
    let mac = Device(cloud, session: "secret-token"), tv = Device(cloud)
    mac.relay.sync()
    tv.relay.sync()
    XCTAssertNil(tv.text, "sealed before the Apple TV was known")
    mac.relay.sync()
    tv.relay.sync()
    XCTAssertEqual(tv.text, "secret-token")
    XCTAssertEqual(tv.applied, 1)
    tv.relay.sync()
    XCTAssertEqual(tv.applied, 1, "nothing new, nothing taken")
  }

  func testNothingReadableIsStoredInICloud() {
    let cloud = Cloud()
    let mac = Device(cloud, session: "secret-token"), tv = Device(cloud)
    tv.relay.sync()
    mac.relay.sync()
    for value in cloud.values.values {
      XCTAssertNil(value.range(of: Data("secret-token".utf8)))
      XCTAssertNil(value.range(of: Data(Data("secret-token".utf8).base64EncodedString().utf8)))
    }
  }

  func testASignInOnTheAppleTVReachesTheMacAndASignOutToo() {
    let cloud = Cloud()
    let mac = Device(cloud), tv = Device(cloud)
    mac.relay.sync()
    tv.session = Data("one".utf8)
    tv.relay.sync()
    mac.relay.sync()
    XCTAssertEqual(mac.text, "one")

    mac.signOut()
    tv.relay.sync()
    XCTAssertNil(tv.text)

    tv.session = Data("two".utf8)
    tv.relay.sync()
    mac.relay.sync()
    XCTAssertEqual(mac.text, "two")
  }

  /// A Keychain that lost or can't read the session is not the viewer signing out.
  func testAMissingSessionSignsNobodyOut() {
    let cloud = Cloud()
    let mac = Device(cloud, session: "one"), tv = Device(cloud)
    tv.relay.sync()
    mac.relay.sync()
    tv.relay.sync()
    mac.isUnreadable = true
    mac.relay.sync()
    mac.relay.signedOut("account")
    mac.isUnreadable = false
    mac.session = nil
    mac.relay.sync()
    tv.relay.sync()
    XCTAssertEqual(tv.text, "one")
  }

  func testAnOldSignOutLeavesADeviceThatHadItsOwnSessionAlone() {
    let cloud = Cloud()
    let mac = Device(cloud, session: "one")
    mac.relay.sync()
    mac.signOut()
    let tv = Device(cloud, session: "own")
    tv.relay.sync()
    mac.relay.sync()
    XCTAssertEqual(tv.text, "own")
    XCTAssertEqual(mac.text, "own")
  }

  func testListsAreJoinedWhenDevicesFirstMeet() {
    let cloud = Cloud()
    let mac = Device(cloud, session: "a", list: true), tv = Device(cloud, session: "b", list: true)
    mac.relay.sync()
    tv.relay.sync()
    XCTAssertEqual(tv.text, "b", "it can't read the Mac's yet, and must not push it out")
    mac.relay.sync()
    tv.relay.sync()
    mac.relay.sync()
    XCTAssertEqual(tv.text, "ab")
    XCTAssertEqual(mac.text, "ab")
  }

  // MARK: - Servers

  private func list(_ sources: [TVSource]) -> Data { try! JSONEncoder().encode(sources) }

  func testAPlexAddressIsNotAChange() {
    var plex = TVSource(kind: .plex, name: "Home", url: URL(string: "http://10.0.0.2:32400")!, accountID: "m", token: "t")
    let before = TVSourceStore.fingerprint(ofSharedList: list([plex]))
    plex.url = URL(string: "https://relay.example")!
    plex.place = .relay
    XCTAssertEqual(TVSourceStore.fingerprint(ofSharedList: list([plex])), before)
    plex.token = "new"
    XCTAssertNotEqual(TVSourceStore.fingerprint(ofSharedList: list([plex])), before)
  }

  func testTheSameServerOnBothDevicesIsKeptOnce() throws {
    let url = URL(string: "http://10.0.0.3:8096")!
    let mine = TVSource(kind: .jellyfin, name: "J", url: url, accountID: "u", token: "tv")
    let other = TVSource(kind: .emby, name: "E", url: url, accountID: "e", token: "e")
    let theirs = TVSource(kind: .jellyfin, name: "J", url: url, accountID: "u", token: "mac")
    let merged = try JSONDecoder().decode([TVSource].self, from: TVSourceStore.merged(list([mine, other]), list([theirs])))
    XCTAssertEqual(merged.map(\.token), ["mac", "e"])
  }

  func testAServerSessionIsUsedWithTheDeviceItWasGivenTo() {
    var source = TVSource(kind: .jellyfin, name: "J", url: URL(string: "http://10.0.0.3:8096")!, token: "t")
    XCTAssertEqual(JellyfinClient(source).callingDeviceID, JellyfinClient.deviceID)
    source.deviceID = "mac"
    XCTAssertEqual(JellyfinClient(source).callingDeviceID, "mac")
  }
}
