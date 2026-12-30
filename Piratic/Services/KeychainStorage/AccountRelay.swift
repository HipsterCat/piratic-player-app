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
import Synchronization

/// What the relay needs of `CloudKeyValueStore`; tests hand in a dictionary.
protocol AccountRelayCloud: Sendable {
  /// Everything under the relay's prefixes.
  func relayValues() -> [String: Data]
  func setRelayData(_ data: Data?, for key: String)
}

extension CloudKeyValueStore: AccountRelayCloud {
  func relayValues() -> [String: Data] {
    performAndWait { values in
      values.dictionaryRepresentation
        .filter { $0.key.hasPrefix(AccountRelay.devicePrefix) || $0.key.hasPrefix(AccountRelay.recordPrefix) }
        .compactMapValues { $0 as? Data }
    }
  }

  func setRelayData(_ data: Data?, for key: String) {
    if let data { set(data, forKey: key) } else { removeObject(forKey: key) }
  }
}

/// On a queue of its own: a look reads the Keychain once or twice for each account, and every
/// such read waits for the system (Sasha's recording, 2026-12-30: the window froze for it).
actor AccountRelay {

  /// One thing carried: a source's session, or the list of the viewer's servers.
  struct Item: Sendable {
    let name: String
    /// What this device holds. Throws when it can't be read now, which is not «signed out».
    var read: @Sendable () async throws -> Data?
    var write: @Sendable (Data?) async -> Void
    /// The part that counts as a change (a Plex server's address differs by network).
    var fingerprint: @Sendable (Data) -> Data = { $0 }
    /// This device's own and iCloud's, when both had something before they first met.
    var merge: (@Sendable (_ mine: Data, _ theirs: Data) -> Data)?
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

  private let queue = DispatchSerialQueue(label: "piratic.account-relay", qos: .utility)
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  private let items: [Item]
  private let cloud: any AccountRelayCloud
  private let defaults: CloudDefaults
  /// A test copy: nothing it finds is written to the Keychain, nor counted as agreed on,
  /// because its iCloud writes go nowhere (`CloudKeyValueStore.isHeld`).
  private let isReadOnly: Bool
  private let loadKey: @Sendable () -> Curve25519.KeyAgreement.PrivateKey?
  private let now: @Sendable () -> Date
  private let onApplied: @MainActor @Sendable () -> Void
  private var privateKey: Curve25519.KeyAgreement.PrivateKey?
  private var pending: Task<Void, Never>?
  private var last: Task<Void, Never>?
  private let started = Atomic(false)
  /// iCloud's values as this look read them, with what it wrote since.
  private var values: [String: Data] = [:]

  init(items: [Item], cloud: any AccountRelayCloud, defaults: UserDefaults, isReadOnly: Bool = false,
       loadKey: @escaping @Sendable () -> Curve25519.KeyAgreement.PrivateKey?,
       now: @escaping @Sendable () -> Date = { Date() }, onApplied: @escaping @MainActor @Sendable () -> Void = {}) {
    self.items = items
    self.cloud = cloud
    self.defaults = CloudDefaults(defaults)
    self.isReadOnly = isReadOnly
    self.loadKey = loadKey
    self.now = now
    self.onApplied = onApplied
  }

  // MARK: - When

  /// Once, at launch.
  nonisolated func start() {
    guard !started.exchange(true, ordering: .relaxed) else { return }
    CloudKeyValueStore.shared.onChange { [weak self] change in
      let isAnotherAccount = change.reasons.contains(NSUbiquitousKeyValueStoreAccountChange)
      guard change.touches(.prefix(Self.devicePrefix)) || change.touches(.prefix(Self.recordPrefix)) else { return }
      Task { await self?.cloudChanged(isAnotherAccount: isAnotherAccount) }
    }
    Task { await firstLook() }
  }

  private func firstLook() {
    guard isEnabled else { return }
    // The first time, iCloud gets a moment to deliver what the other devices already sent;
    // they learn of this one at once.
    let isFirst = agreed.isEmpty
    if isFirst {
      Task {
        await inTurn {
          if let key = self.identity() { self.announce(key) }
        }
      }
    }
    scheduleSync(after: isFirst ? .seconds(10) : .seconds(1))
  }

  private func cloudChanged(isAnotherAccount: Bool) async {
    // Another Apple Account: nothing was agreed with it yet.
    if isAnotherAccount { await inTurn { self.agreed = [:] } }
    scheduleSync()
  }

  /// Several changes in a row cost one look. Nothing before `start` (tests, previews).
  func scheduleSync(after delay: Duration = .milliseconds(300)) {
    guard isStarted, pending == nil else { return }
    pending = Task { [weak self] in
      try? await Task.sleep(for: delay)
      await self?.syncNow()
    }
  }

  private func syncNow() async {
    pending = nil
    await sync()
  }

  nonisolated var isStarted: Bool { started.load(ordering: .relaxed) }

  /// One whole exchange after another: an account's read may wait for the main actor, and
  /// another exchange must not start in between.
  private func inTurn(_ work: @escaping () async -> Void) async {
    let before = last
    let task = Task {
      await before?.value
      values = cloud.relayValues()
      await work()
    }
    last = task
    await task.value
  }

  /// The one switch every synced store obeys (Settings › iCloud).
  private var isEnabled: Bool { CloudDevice.isSyncEnabled(in: defaults.value) }

  // MARK: - Exchange

  func sync() async {
    guard isEnabled else { return }
    await inTurn {
      // Turned off while this waited its turn.
      guard self.isEnabled else { return }
      await self.exchangeAll()
    }
  }

  private func exchangeAll() async {
    guard let key = identity() else { return }
    announce(key)
    let devices = knownDevices()
    var applied = 0
    for item in items where await exchange(item, key: key, devices: devices) { applied += 1 }
    if applied > 0 {
      Logger.app.info("Accounts: took \(applied) from other devices")
      await onApplied()
    }
  }

  /// The viewer signed out here: said aloud, because a session merely missing from this
  /// device (a Keychain that can't be read, another build's) must not sign the others out.
  func signedOut(_ name: String) async {
    guard isEnabled, let item = items.first(where: { $0.name == name }) else { return }
    await inTurn {
      guard self.isEnabled else { return }
      await self.sayGone(item, name)
    }
  }

  private func sayGone(_ item: Item, _ name: String) async {
    guard await Self.isSignedOut(item),
          let record = record(name), record.sealed != nil else { return }
    let changed = stamp(after: record)
    store(Record(changed: changed, sealed: nil), name)
    agreed[name] = Agreed(changed: changed, print: nil)
  }

  private static func isSignedOut(_ item: Item) async -> Bool {
    do { return try await item.read() == nil } catch { return false }
  }

  /// Whether this device took something.
  private func exchange(_ item: Item, key: Curve25519.KeyAgreement.PrivateKey, devices: [String: Data]) async -> Bool {
    let mine: Data?
    do { mine = try await item.read() } catch { return false }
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
      if mine != nil {
        guard await take(nil, item, insteadOf: mine, from: record) else { return false }
      }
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
      guard await take(value, item, insteadOf: mine, from: record) else { return false }
      // Not kept: asked again next time.
      guard let kept = try? await item.read(), digest(kept, item) == digest(value, item) else { return false }
    }
    agreed[item.name] = Agreed(changed: record.changed, print: digest(value, item))
    if digest(value, item) != digest(theirs, item) {
      publish(value, item, devices: devices, after: record)
    } else {
      sealForNewDevices(record, item, key: key, devices: devices)
    }
    return isNew
  }

  /// Puts what iCloud brought in the place of what the look read. False when it did not:
  /// the viewer signed in or out here in the meantime, and that is the newer word. iCloud's
  /// counts as seen then, so the look their change asks for sends it out. Not so for lists
  /// that have yet to meet: that look joins them.
  private func take(_ value: Data?, _ item: Item, insteadOf mine: Data?, from record: Record) async -> Bool {
    guard !isReadOnly else { return false }
    let current: Data?
    do { current = try await item.read() } catch { return false }
    guard current.map({ digest($0, item) }) == mine.map({ digest($0, item) }) else {
      if item.merge == nil || agreed[item.name] != nil {
        agreed[item.name] = Agreed(changed: record.changed, print: value.map { digest($0, item) })
      }
      return false
    }
    await item.write(value)
    return true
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
    if let data = values[name], let mine = try? JSONDecoder().decode(Device.self, from: data),
       time - mine.seen < Self.announceEvery { return }
    put(try? JSONEncoder().encode(Device(key: publicKey, seen: time)), name)
  }

  private func knownDevices() -> [String: Data] {
    var devices: [String: Data] = [:]
    let oldest = now().timeIntervalSince1970 - Self.deviceLife
    for (name, data) in values where name.hasPrefix(Self.devicePrefix) {
      guard let device = try? JSONDecoder().decode(Device.self, from: data) else { continue }
      if device.seen < oldest {
        put(nil, name)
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
    values[Self.recordPrefix + name].flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
  }

  private func store(_ record: Record, _ name: String) {
    put(try? JSONEncoder().encode(record), Self.recordPrefix + name)
  }

  private func put(_ data: Data?, _ key: String) {
    values[key] = data
    cloud.setRelayData(data, for: key)
  }

  private var agreed: [String: Agreed] {
    get {
      defaults.value.data(forKey: Self.agreedKey).flatMap { try? JSONDecoder().decode([String: Agreed].self, from: $0) } ?? [:]
    }
    set {
      guard !isReadOnly else { return }
      defaults.value.set(try? JSONEncoder().encode(newValue), forKey: Self.agreedKey)
    }
  }
}

// MARK: - The app's accounts

extension AccountRelay {
  static let shared = AccountRelay(
    items: keychainItems.map { item(service: $0.service, key: $0.key) } + [addonsItem, serversItem],
    cloud: CloudKeyValueStore.shared, defaults: .standard, isReadOnly: CloudKeyValueStore.isHeld,
    loadKey: storedKey, onApplied: reloadAccounts)

  private static let keychainItems: [(service: String, key: String)] = [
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
  static func noteWrite(service: String, key: String, removed: Bool) {
    guard (keychainItems + [AddonStore.place]).contains(where: { $0.service == service && $0.key == key }) else { return }
    Task {
      guard shared.isStarted else { return }
      if removed { await shared.signedOut(name(service, key)) } else { await shared.scheduleSync() }
    }
  }

  /// `TVSourceStore` saved its list.
  static func noteServers(isEmpty: Bool) {
    // Later: the store may still be making itself.
    Task {
      guard shared.isStarted else { return }
      if isEmpty { await shared.signedOut(serversName) } else { await shared.scheduleSync() }
    }
  }

  private static func name(_ service: String, _ key: String) -> String { service + "/" + key }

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
         read: { await TVSourceStore.shared.sharedList() },
         write: { await TVSourceStore.shared.takeSharedList($0) },
         fingerprint: { TVSourceStore.fingerprint(ofSharedList: $0) },
         merge: { TVSourceStore.merged($0, $1) })
  }

  @Sendable private static func storedKey() -> Curve25519.KeyAgreement.PrivateKey? {
    let storage = KeychainStorageImpl(service: "com.soda.kinopub.accountRelay", syncsAcrossDevices: false)
    let name = Key<Data>(rawValue: "privateKey")
    if let raw: Data = storage.object(for: name),
       let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) { return key }
    // One that can't be read now is not replaced.
    guard storage.isMissing(name), !CloudKeyValueStore.isHeld else { return nil }
    let key = Curve25519.KeyAgreement.PrivateKey()
    return storage.save(key.rawRepresentation, for: name) ? key : nil
  }

  /// The objects the screens watch read the Keychain once: they are told to look again.
  @MainActor private static func reloadAccounts() {
    SourceAccounts.reload()
    MyShowsAccount.shared.syncWithKeychain()
    AddonStore.shared.reload()
    WorkerImageAdminTokenStore.reload()
    Task { await PlexAccount.shared.reload() }
  }
}
