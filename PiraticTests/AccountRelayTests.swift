//
//  AccountRelayTests.swift
//  PiraticTests
//
//  Sign-ins between a Mac and an Apple TV through the key-value store, without iCloud.
//

import CryptoKit
import XCTest
import ProviderJellyfin
import Synchronization
@testable import Piratic

@MainActor
final class AccountRelayTests: XCTestCase {

  private final class Cloud: AccountRelayCloud {
    private let stored = Mutex<[String: Data]>([:])
    var values: [String: Data] { stored.withLock { $0 } }
    func relayValues() -> [String: Data] { values }
    func setRelayData(_ data: Data?, for key: String) { stored.withLock { $0[key] = data } }
  }

  private struct Unreadable: Error {}

  /// A device with one account, its Keychain a variable.
  @MainActor private final class Device {
    var session: Data?
    var isUnreadable = false
    /// Runs once, after the next read of the session.
    var afterRead: (@MainActor () -> Void)?
    var applied = 0
    private(set) var relay: AccountRelay!
    private let suite = "AccountRelayTests.\(UUID().uuidString)"

    init(_ cloud: Cloud, session: String? = nil, list: Bool = false, isReadOnly: Bool = false) {
      self.session = session.map { Data($0.utf8) }
      let key = Curve25519.KeyAgreement.PrivateKey()
      let join: @Sendable (Data, Data) -> Data = { mine, theirs in theirs + mine }
      let item = AccountRelay.Item(
        name: "account",
        read: { @MainActor [unowned self] in
          if isUnreadable { throw Unreadable() }
          defer {
            let after = afterRead
            afterRead = nil
            after?()
          }
          return self.session
        },
        write: { @MainActor [unowned self] in self.session = $0 },
        merge: list ? join : nil)
      relay = AccountRelay(items: [item], cloud: cloud, defaults: UserDefaults(suiteName: suite)!,
                           isReadOnly: isReadOnly,
                           loadKey: { key }, onApplied: { [unowned self] in applied += 1 })
    }

    var text: String? { session.map { String(decoding: $0, as: UTF8.self) } }

    func signOut() async {
      session = nil
      await relay.signedOut("account")
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }
  }

  func testASignInOnTheMacReachesAnAppleTVThatAppearedLater() async {
    let cloud = Cloud()
    let mac = Device(cloud, session: "secret-token"), tv = Device(cloud)
    await mac.relay.sync()
    await tv.relay.sync()
    XCTAssertNil(tv.text, "sealed before the Apple TV was known")
    await mac.relay.sync()
    await tv.relay.sync()
    XCTAssertEqual(tv.text, "secret-token")
    XCTAssertEqual(tv.applied, 1)
    await tv.relay.sync()
    XCTAssertEqual(tv.applied, 1, "nothing new, nothing taken")
  }

  func testNothingReadableIsStoredInICloud() async {
    let cloud = Cloud()
    let mac = Device(cloud, session: "secret-token"), tv = Device(cloud)
    await tv.relay.sync()
    await mac.relay.sync()
    for value in cloud.values.values {
      XCTAssertNil(value.range(of: Data("secret-token".utf8)))
      XCTAssertNil(value.range(of: Data(Data("secret-token".utf8).base64EncodedString().utf8)))
    }
  }

  func testASignInOnTheAppleTVReachesTheMacAndASignOutToo() async {
    let cloud = Cloud()
    let mac = Device(cloud), tv = Device(cloud)
    await mac.relay.sync()
    tv.session = Data("one".utf8)
    await tv.relay.sync()
    await mac.relay.sync()
    XCTAssertEqual(mac.text, "one")

    await mac.signOut()
    await tv.relay.sync()
    XCTAssertNil(tv.text)

    tv.session = Data("two".utf8)
    await tv.relay.sync()
    await mac.relay.sync()
    XCTAssertEqual(mac.text, "two")
  }

  /// A Keychain that lost or can't read the session is not the viewer signing out.
  func testAMissingSessionSignsNobodyOut() async {
    let cloud = Cloud()
    let mac = Device(cloud, session: "one"), tv = Device(cloud)
    await tv.relay.sync()
    await mac.relay.sync()
    await tv.relay.sync()
    mac.isUnreadable = true
    await mac.relay.sync()
    await mac.relay.signedOut("account")
    mac.isUnreadable = false
    mac.session = nil
    await mac.relay.sync()
    await tv.relay.sync()
    XCTAssertEqual(tv.text, "one")
  }

  func testAnOldSignOutLeavesADeviceThatHadItsOwnSessionAlone() async {
    let cloud = Cloud()
    let mac = Device(cloud, session: "one")
    await mac.relay.sync()
    await mac.signOut()
    let tv = Device(cloud, session: "own")
    await tv.relay.sync()
    await mac.relay.sync()
    XCTAssertEqual(tv.text, "own")
    XCTAssertEqual(mac.text, "own")
  }

  func testListsAreJoinedWhenDevicesFirstMeet() async {
    let cloud = Cloud()
    let mac = Device(cloud, session: "a", list: true), tv = Device(cloud, session: "b", list: true)
    await mac.relay.sync()
    await tv.relay.sync()
    XCTAssertEqual(tv.text, "b", "it can't read the Mac's yet, and must not push it out")
    await mac.relay.sync()
    await tv.relay.sync()
    await mac.relay.sync()
    XCTAssertEqual(tv.text, "ab")
    XCTAssertEqual(mac.text, "ab")
  }

  /// The viewer signs in here while an exchange is under way: iCloud's older session must not
  /// take the new one's place.
  func testASignInDuringAnExchangeIsNotOverwritten() async {
    let cloud = Cloud()
    let mac = Device(cloud, session: "one"), tv = Device(cloud)
    await tv.relay.sync()
    await mac.relay.sync()
    tv.afterRead = { tv.session = Data("new".utf8) }
    await tv.relay.sync()
    XCTAssertEqual(tv.text, "new")
    await tv.relay.sync()
    await mac.relay.sync()
    XCTAssertEqual(tv.text, "new")
    XCTAssertEqual(mac.text, "new", "the newer sign-in goes out")
  }

  /// The same while two lists meet for the first time: neither loses what only it has.
  func testAListChangedDuringTheFirstMeetingIsStillJoined() async {
    let cloud = Cloud()
    let mac = Device(cloud, session: "a", list: true), tv = Device(cloud, session: "b", list: true)
    await mac.relay.sync()
    await tv.relay.sync()
    await mac.relay.sync()
    tv.afterRead = { tv.session = Data("bc".utf8) }
    await tv.relay.sync()
    XCTAssertEqual(tv.text, "bc")
    await tv.relay.sync()
    await mac.relay.sync()
    XCTAssertEqual(tv.text, "abc")
    XCTAssertEqual(mac.text, "abc")
  }

  /// A test copy has the viewer's own Keychain.
  func testAReadOnlyDeviceTakesNothing() async {
    let cloud = Cloud()
    let mac = Device(cloud, session: "one"), copy = Device(cloud, isReadOnly: true)
    await copy.relay.sync()
    await mac.relay.sync()
    await copy.relay.sync()
    XCTAssertNil(copy.text)
    XCTAssertEqual(copy.applied, 0)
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
