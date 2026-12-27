//
//  AccountRelay.swift
//  Piratic
//
//  **Sign-ins reach the Apple TV** (Sasha, 2026-12-25: signed in on the Mac, and Settings ›
//  Accounts on the Apple TV was empty). iCloud Keychain carries them between iPhone, iPad,
//  Mac and Vision Pro, but tvOS takes no part in it: «tvOS doesn't synchronize your app's
//  keychain items through iCloud» (Apple, `kSecAttrSynchronizable`). The iCloud key-value
//  store does work there, and already carries the settings (`SettingsCloudSync`).
//
//  That store is a plain file on a Mac and is not end-to-end encrypted by default, so no
//  session is ever put in it readable. Each device keeps a private key in its own Keychain
//  and publishes the public half; a session is sealed (HPKE) once for every device known.
//  A new device therefore gets the sign-ins after one that has them ran once more.
//
//  kino.pub's session is not here, by design: each device activates on its own
//  (`KeychainStorageImpl.syncsAcrossDevices`). Nor are the trackers: they rotate their tokens.
//

import CryptoKit
import Foundation
import OSLog
import PiraticLogging

/// What the relay needs of `NSUbiquitousKeyValueStore`; tests hand in a dictionary.
@MainActor
protocol AccountRelayCloud: AnyObject {
  func relayKeys(prefix: String) -> [String]
  func relayData(_ key: String) -> Data?
  func setRelayData(_ data: Data?, for key: String)
}

extension NSUbiquitousKeyValueStore: AccountRelayCloud {
  func relayKeys(prefix: String) -> [String] { dictionaryRepresentation.keys.filter { $0.hasPrefix(prefix) } }
  func relayData(_ key: String) -> Data? { data(forKey: key) }
  func setRelayData(_ data: Data?, for key: String) {
    if let data { set(data, forKey: key) } else { removeObject(forKey: key) }
  }
}

@MainActor
final class AccountRelay {

  /// One thing carried: a source's session, or the list of the viewer's servers.
  struct Item {
    let name: String
    /// What this device holds. Throws when it can't be read now, which is not «signed out».
    var read: @MainActor () throws -> Data?
    var write: @MainActor (Data?) -> Void
    /// The part that counts as a change (a Plex server's address differs by network).
    var fingerprint: @MainActor (Data) -> Data = { $0 }
    /// This device's own and iCloud's, when both had something before they first met.
    var merge: (@MainActor (_ mine: Data, _ theirs: Data) -> Data)?
  }

  /// A session as iCloud holds it. `sealed` by device; nil: signed out.
  struct Record: Codable {
    var changed: Double
    var sealed: [String: Sealed]?
  }

  struct Sealed: Codable {
    var key: Data
    var text: Data
  }

  private struct Device: Codable {
    var key: Data
    var seen: Double
  }

  /// What this device last agreed on with iCloud.
  private struct Agreed: Codable {
    var changed: Double
    var print: Data?
  }

  static let devicePrefix = "accountKeys.v1."
  static let recordPrefix = "accounts.v1."
  private static let agreedKey = "accountRelay.agreed.v1"
  /// A device says it is still there this often, and is forgotten after `deviceLife`.
  private static let announceEvery: TimeInterval = 7 * 86400
  private static let deviceLife: TimeInterval = 180 * 86400
  private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly

  private let items: [Item]
  private let cloud: any AccountRelayCloud
  private let defaults: UserDefaults
  private let loadKey: @MainActor () -> Curve25519.KeyAgreement.PrivateKey?
  private let now: () -> Date
  private let onApplied: @MainActor () -> Void
  private var privateKey: Curve25519.KeyAgreement.PrivateKey?
  private var observer: (any NSObjectProtocol)?
  private var pending: Task<Void, Never>?
  private var started = false

  init(items: [Item], cloud: any AccountRelayCloud, defaults: UserDefaults,
       loadKey: @escaping @MainActor () -> Curve25519.KeyAgreement.PrivateKey?,
       now: @escaping () -> Date = { Date() }, onApplied: @escaping @MainActor () -> Void = {}) {
    self.items = items
    self.cloud = cloud
    self.defaults = defaults
    self.loadKey = loadKey
    self.now = now
    self.onApplied = onApplied
  }

  // MARK: - When

  /// Once, at launch.
  func start() {
    guard !started else { return }
    started = true
    observer = NotificationCenter.default.addObserver(
      forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: .main
    ) { [weak self] note in
      let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
      MainActor.assumeIsolated {
        guard let self else { return }
        // Another Apple Account: nothing was agreed with it yet.
        if reason == NSUbiquitousKeyValueStoreAccountChange { self.agreed = [:] }
        self.scheduleSync()
      }
    }
    guard isEnabled else { return }
    if let key = identity() { announce(key) }
    // The first time, iCloud gets a moment to deliver what the other devices already sent.
    scheduleSync(after: agreed.isEmpty ? .seconds(10) : .seconds(1))
  }

  /// Several changes in a row cost one look. Nothing before `start` (tests, previews).
  func scheduleSync(after delay: Duration = .milliseconds(300)) {
    guard started, pending == nil else { return }
    pending = Task { [weak self] in
      try? await Task.sleep(for: delay)
      self?.pending = nil
      self?.sync()
    }
  }

  /// The one switch every synced store obeys (Settings › iCloud).
  private var isEnabled: Bool { CloudDevice.isSyncEnabled(in: defaults) }

  // MARK: - Exchange

  func sync() {
    guard isEnabled, let key = identity() else { return }
    announce(key)
    let devices = knownDevices()
    var applied = 0
    for item in items where exchange(item, key: key, devices: devices) { applied += 1 }
    if applied > 0 {
      Logger.app.info("Accounts: took \(applied) from other devices")
      onApplied()
    }
  }

  /// The viewer signed out here: said aloud, because a session merely missing from this
  /// device (a Keychain that can't be read, another build's) must not sign the others out.
  func signedOut(_ name: String) {
    guard isEnabled, let item = items.first(where: { $0.name == name }),
          Self.isSignedOut(item),
          let record = record(name), record.sealed != nil else { return }
    let changed = stamp(after: record)
    store(Record(changed: changed, sealed: nil), name)
    agreed[name] = Agreed(changed: changed, print: nil)
  }

  private static func isSignedOut(_ item: Item) -> Bool {
    do { return try item.read() == nil } catch { return false }
  }

  /// Whether this device took something.
  private func exchange(_ item: Item, key: Curve25519.KeyAgreement.PrivateKey, devices: [String: Data]) -> Bool {
    let mine: Data?
    do { mine = try item.read() } catch { return false }
    let known = agreed[item.name]
    let isChangedHere = mine != nil && mine.map { digest($0, item) } != known?.print

    guard let record = record(item.name) else {
      if let mine { publish(mine, item, devices: devices, after: nil) }
      return false
    }

    guard record.changed > known?.changed ?? -.infinity else {
      if let mine, isChangedHere {
        publish(mine, item, devices: devices, after: record)
      } else {
        sealForNewDevices(record, item, key: key, devices: devices)
      }
      return false
    }

    guard record.sealed != nil else {
      // Signed out elsewhere. A session this device got since, or before it met iCloud, stays.
      if let mine, isChangedHere {
        publish(mine, item, devices: devices, after: record)
        return false
      }
      if mine != nil { item.write(nil) }
      agreed[item.name] = Agreed(changed: record.changed, print: nil)
      return mine != nil
    }

    guard let theirs = open(record, item.name, key: key) else {
      // Sealed before this device was known: one that can read it seals it again. A session
      // of our own serves everyone meanwhile; a list would push out what we can't see.
      if let mine, isChangedHere, item.merge == nil {
        publish(mine, item, devices: devices, after: record)
      }
      return false
    }
    var value = theirs
    if known == nil, let mine, let merge = item.merge { value = merge(mine, theirs) }
    let isNew = mine.map { digest($0, item) } != digest(value, item)
    if isNew {
      item.write(value)
      // Not kept: asked again next time.
      guard let kept = try? item.read(), digest(kept, item) == digest(value, item) else { return false }
    }
    agreed[item.name] = Agreed(changed: record.changed, print: digest(value, item))
    if digest(value, item) != digest(theirs, item) {
      publish(value, item, devices: devices, after: record)
    } else {
      sealForNewDevices(record, item, key: key, devices: devices)
    }
    return isNew
  }

  private func publish(_ value: Data, _ item: Item, devices: [String: Data], after record: Record?) {
    let changed = stamp(after: record)
    store(Record(changed: changed, sealed: seal(value, item.name, for: devices)), item.name)
    agreed[item.name] = Agreed(changed: changed, print: digest(value, item))
  }

  /// The same session under the same date, readable by a device that appeared since.
  private func sealForNewDevices(_ record: Record, _ item: Item, key: Curve25519.KeyAgreement.PrivateKey,
                                 devices: [String: Data]) {
    guard var sealed = record.sealed else { return }
    let missing = devices.filter { sealed[$0.key] == nil }
    guard !missing.isEmpty, let value = open(record, item.name, key: key) else { return }
    sealed = sealed.filter { devices[$0.key] != nil }
    sealed.merge(seal(value, item.name, for: missing)) { old, _ in old }
    store(Record(changed: record.changed, sealed: sealed), item.name)
  }

  /// Later than what it replaces, even on a device whose clock is behind.
  private func stamp(after record: Record?) -> Double {
    max(now().timeIntervalSince1970, (record?.changed ?? 0) + 0.001)
  }

  private func digest(_ data: Data, _ item: Item) -> Data {
    Data(SHA256.hash(data: item.fingerprint(data)))
  }

  // MARK: - Devices

  private func identity() -> Curve25519.KeyAgreement.PrivateKey? {
    if privateKey == nil { privateKey = loadKey() }
    return privateKey
  }

  private static func id(of publicKey: Data) -> String {
    SHA256.hash(data: publicKey).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  private func announce(_ key: Curve25519.KeyAgreement.PrivateKey) {
    let publicKey = key.publicKey.rawRepresentation
    let name = Self.devicePrefix + Self.id(of: publicKey)
    let time = now().timeIntervalSince1970
    if let data = cloud.relayData(name), let mine = try? JSONDecoder().decode(Device.self, from: data),
       time - mine.seen < Self.announceEvery { return }
    cloud.setRelayData(try? JSONEncoder().encode(Device(key: publicKey, seen: time)), for: name)
  }

  private func knownDevices() -> [String: Data] {
    var devices: [String: Data] = [:]
    let oldest = now().timeIntervalSince1970 - Self.deviceLife
    for name in cloud.relayKeys(prefix: Self.devicePrefix) {
      guard let data = cloud.relayData(name), let device = try? JSONDecoder().decode(Device.self, from: data)
      else { continue }
      if device.seen < oldest {
        cloud.setRelayData(nil, for: name)
      } else {
        devices[Self.id(of: device.key)] = device.key
      }
    }
    return devices
  }

  // MARK: - Sealing

  private func seal(_ value: Data, _ name: String, for devices: [String: Data]) -> [String: Sealed] {
    devices.compactMapValues { raw in
      guard let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw),
            var sender = try? HPKE.Sender(recipientKey: key, ciphersuite: Self.suite, info: Self.info(name)),
            let text = try? sender.seal(value) else { return nil }
      return Sealed(key: sender.encapsulatedKey, text: text)
    }
  }

  private func open(_ record: Record, _ name: String, key: Curve25519.KeyAgreement.PrivateKey) -> Data? {
    guard let mine = record.sealed?[Self.id(of: key.publicKey.rawRepresentation)],
          var recipient = try? HPKE.Recipient(privateKey: key, ciphersuite: Self.suite, info: Self.info(name),
                                              encapsulatedKey: mine.key) else { return nil }
    return try? recipient.open(mine.text)
  }

  private static func info(_ name: String) -> Data { Data((recordPrefix + name).utf8) }

  // MARK: - Storage

  private func record(_ name: String) -> Record? {
    cloud.relayData(Self.recordPrefix + name).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
  }

  private func store(_ record: Record, _ name: String) {
    cloud.setRelayData(try? JSONEncoder().encode(record), for: Self.recordPrefix + name)
  }

  private var agreed: [String: Agreed] {
    get {
      defaults.data(forKey: Self.agreedKey).flatMap { try? JSONDecoder().decode([String: Agreed].self, from: $0) } ?? [:]
    }
    set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.agreedKey) }
  }
}

// MARK: - The app's accounts

extension AccountRelay {
  static let shared = AccountRelay(
    items: keychainItems.map { item(service: $0.service, key: $0.key) } + [addonsItem, serversItem],
    cloud: NSUbiquitousKeyValueStore.default, defaults: .standard, loadKey: storedKey, onApplied: reloadAccounts)

  nonisolated private static let keychainItems: [(service: String, key: String)] = [
    ("com.soda.kinopub.soap4me.shared", "session"),
    ("com.soda.kinopub.sakhtv.shared", "token"),
    ("com.soda.kinopub.filmix.shared", "token"),
    ("com.soda.kinopub.lampac", "server"),
    ("com.soda.kinopub.plex", "token"),
    ("com.soda.kinopub.myshows", "token"),
    ("com.soda.kinopub.workerImageAdmin", "adminToken"),
  ]

  private static let serversName = "servers"

  /// `KeychainStorageImpl` wrote or removed an item that follows the viewer.
  nonisolated static func noteWrite(service: String, key: String, removed: Bool) {
    guard (keychainItems + [AddonStore.place]).contains(where: { $0.service == service && $0.key == key }) else { return }
    Task { @MainActor in
      guard shared.started else { return }
      if removed { shared.signedOut(name(service, key)) } else { shared.scheduleSync() }
    }
  }

  /// `TVSourceStore` saved its list.
  static func noteServers(isEmpty: Bool) {
    // Later: the store may still be making itself.
    Task { @MainActor in
      guard shared.started else { return }
      if isEmpty { shared.signedOut(serversName) } else { shared.scheduleSync() }
    }
  }

  nonisolated private static func name(_ service: String, _ key: String) -> String { service + "/" + key }

  private static func item(service: String, key: String) -> Item {
    let storage = KeychainStorageImpl(service: service)
    return Item(name: name(service, key),
                read: { try storage.rawData(key) },
                write: { storage.setRawData($0, key) })
  }

  /// The plugins added by a link.
  private static var addonsItem: Item {
    var list = item(service: AddonStore.place.service, key: AddonStore.place.key)
    list.merge = { AddonStore.merged($0, $1) }
    return list
  }

  private static var serversItem: Item {
    Item(name: serversName,
         read: { TVSourceStore.shared.sharedList() },
         write: { TVSourceStore.shared.takeSharedList($0) },
         fingerprint: { TVSourceStore.fingerprint(ofSharedList: $0) },
         merge: { TVSourceStore.merged($0, $1) })
  }

  private static func storedKey() -> Curve25519.KeyAgreement.PrivateKey? {
    let storage = KeychainStorageImpl(service: "com.soda.kinopub.accountRelay", syncsAcrossDevices: false)
    let name = Key<Data>(rawValue: "privateKey")
    if let raw: Data = storage.object(for: name),
       let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) { return key }
    // One that can't be read now is not replaced.
    guard storage.isMissing(name) else { return nil }
    let key = Curve25519.KeyAgreement.PrivateKey()
    return storage.save(key.rawRepresentation, for: name) ? key : nil
  }

  /// The objects the screens watch read the Keychain once: they are told to look again.
  private static func reloadAccounts() {
    SourceAccounts.reload()
    MyShowsAccount.shared.syncWithKeychain()
    AddonStore.shared.reload()
    WorkerImageAdminTokenStore.reload()
    Task { await PlexAccount.shared.reload() }
  }
}
