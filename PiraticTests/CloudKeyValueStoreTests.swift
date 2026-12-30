//
//  CloudKeyValueStoreTests.swift
//  PiraticTests
//
//  What comes from iCloud is read away from the main thread and never undoes what the
//  viewer did meanwhile. A dictionary in iCloud's place.
//

import Combine
import Synchronization
import XCTest
@testable import Piratic

@MainActor
final class CloudKeyValueStoreTests: XCTestCase {

  private final class Values: CloudValues, Sendable {
    let stored = Mutex<[String: Data]>([:])
    let mainThreadCalls = Atomic(0)
    let snapshots = Atomic(0)
    let writes = Mutex<[String]>([])

    private func note() {
      if Thread.isMainThread { mainThreadCalls.add(1, ordering: .relaxed) }
    }

    var dictionaryRepresentation: [String: Any] {
      note()
      snapshots.add(1, ordering: .relaxed)
      return stored.withLock { $0 }
    }

    func object(forKey key: String) -> Any? {
      note()
      return stored.withLock { $0[key] }
    }

    func set(_ value: Any?, forKey key: String) {
      note()
      let data = value as? Data
      stored.withLock { $0[key] = data }
      writes.withLock { $0.append(key) }
    }

    func removeObject(forKey key: String) {
      note()
      stored.withLock { $0[key] = nil }
      writes.withLock { $0.append(key) }
    }

    func synchronize() -> Bool { true }
  }

  private let values = Values()
  private lazy var cloud = CloudKeyValueStore(values, posting: values)

  private func makeDefaults() throws -> UserDefaults {
    let name = "CloudKeyValueStoreTests.\(UUID().uuidString)"
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
    return try XCTUnwrap(UserDefaults(suiteName: name))
  }

  private func post(_ keys: [String]?, reason: Int = NSUbiquitousKeyValueStoreServerChange) {
    var info: [String: Any] = [NSUbiquitousKeyValueStoreChangeReasonKey: reason]
    info[NSUbiquitousKeyValueStoreChangedKeysKey] = keys
    NotificationCenter.default.post(name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                    object: values, userInfo: info)
  }

  /// Everything asked for so far is read, and delivered on the main actor.
  private func settle() async {
    await withCheckedContinuation { done in
      cloud.perform { _ in DispatchQueue.main.async { done.resume() } }
    }
  }

  // MARK: - The store

  func testReadsAndDecodesOffTheMainThread() async {
    let decodedOnMain = Mutex<Bool?>(nil)
    var delivered: [Int] = []
    let reader = cloud.reader(.prefix("a."), isOn: { true }, decode: { values in
      decodedOnMain.withLock { $0 = Thread.isMainThread }
      return values.count
    }, deliver: { delivered.append($0) })
    cloud.set(Data([1]), forKey: "a.1")
    cloud.set(Data([1]), forKey: "b.1")
    reader.read()
    await settle()
    XCTAssertEqual(decodedOnMain.withLock { $0 }, false)
    XCTAssertEqual(delivered, [1], "its own keys only, after the writes asked for before")
    XCTAssertEqual(values.mainThreadCalls.load(ordering: .relaxed), 0)
  }

  /// A test copy and a unit-test host: neither a write nor a removal reaches iCloud.
  func testAReadOnlyStoreChangesNothing() async {
    values.stored.withLock { $0["a"] = Data([1]) }
    let copy = CloudKeyValueStore(ReadOnlyCloudValues(values), posting: values)
    copy.set(Data([2]), forKey: "a")
    copy.set(forKey: "b") { Data([2]) }
    copy.removeObject(forKey: "a")
    let seen = await withCheckedContinuation { done in
      copy.perform { done.resume(returning: $0.object(forKey: "a") as? Data) }
    }
    XCTAssertEqual(seen, Data([1]))
    XCTAssertEqual(values.writes.withLock { $0 }, [])
  }

  func testOnlyTheStoreWhoseKeysChangedLooks() async {
    var a = 0, b = 0
    let first = cloud.reader(.prefix("a."), isOn: { true }, decode: { _ in 0 }, deliver: { _ in a += 1 })
    let second = cloud.reader(.key("b"), isOn: { true }, decode: { _ in 0 }, deliver: { _ in b += 1 })
    post(["a.1"])
    await settle()
    XCTAssertEqual([a, b], [1, 0])
    post(["c"])
    await settle()
    XCTAssertEqual([a, b], [1, 0])
    post(nil)
    await settle()
    XCTAssertEqual([a, b], [2, 1], "no names: any of them")
    withExtendedLifetime((first, second)) {}
  }

  func testChangesThatWaitTogetherCostOneRead() async {
    var delivered = 0
    let readers = (0..<13).map { index in
      cloud.reader(.prefix("s\(index)."), isOn: { true }, decode: { _ in 0 }, deliver: { _ in delivered += 1 })
    }
    let gate = DispatchSemaphore(value: 0)
    cloud.perform { _ in gate.wait() }
    for index in 0..<13 { post(["s\(index).x"]) }
    gate.signal()
    await settle()
    XCTAssertEqual(values.snapshots.load(ordering: .relaxed), 1)
    XCTAssertEqual(delivered, 13)
    withExtendedLifetime(readers) {}
  }

  // MARK: - The viewer's lists

  private func bookmark(_ id: Int, _ title: String, at time: TimeInterval) -> LocalBookmark {
    LocalBookmark(itemID: id, title: title, year: nil, posterURL: nil, isSeries: false,
                  changedAt: Date(timeIntervalSince1970: time))
  }

  func testALocalChangeDuringAPullSurvivesAndGoesOut() async throws {
    let theirs = try JSONEncoder().encode([bookmark(-1, "Theirs", at: 100)])
    let store = LocalBookmarkStore(defaults: try makeDefaults(), cloud: cloud, mirrorsToSources: false, facts: { _ in nil })
    await settle()
    values.stored.withLock { $0[LocalBookmarkStore.storageKey] = theirs }
    post([LocalBookmarkStore.storageKey])
    // Before the pull lands on the main actor.
    store.toggle(bookmark(-2, "Mine", at: 0))
    await settle()
    await settle()
    XCTAssertEqual(Set(store.bookmarks.map(\.title)), ["Theirs", "Mine"])
    let sent = try JSONDecoder().decode([LocalBookmark].self,
                                        from: XCTUnwrap(values.stored.withLock { $0[LocalBookmarkStore.storageKey] }))
    XCTAssertEqual(Set(sent.map(\.title)), ["Theirs", "Mine"])
    XCTAssertEqual(values.mainThreadCalls.load(ordering: .relaxed), 0)
  }

  /// Nothing new: no assignment (each redraws whoever shows the list) and nothing written
  /// back, or two devices would answer each other for ever.
  func testAnEqualValueIsNeitherAssignedNorSentBack() async throws {
    let store = LocalBookmarkStore(defaults: try makeDefaults(), cloud: cloud, mirrorsToSources: false, facts: { _ in nil })
    // The store's own first read first: landing after the change, it sends that once more.
    await settle()
    store.toggle(bookmark(-1, "One", at: 0))
    await settle()
    let writes = values.writes.withLock { $0.count }
    var assigned = 0
    let watch = store.$records.dropFirst().sink { _ in assigned += 1 }
    for _ in 0..<3 {
      post(nil)
      await settle()
      await settle()
    }
    XCTAssertEqual(assigned, 0)
    XCTAssertEqual(values.writes.withLock { $0.count }, writes)
    watch.cancel()
  }

  // MARK: - Settings

  private func makeSettings() throws -> (SettingsCloudSync, UserDefaults) {
    let name = "CloudKeyValueStoreTests.settings.\(UUID().uuidString)"
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    return (SettingsCloudSync(defaults: defaults, domain: name, cloud: cloud), defaults)
  }

  private let setting = "card.test"
  private var cloudKey: String { SettingsCloudSync.cloudPrefix + setting }

  func testASettingFromAnotherDeviceIsTakenAndOneChangedMeanwhileIsNot() async throws {
    let (sync, defaults) = try makeSettings()
    defaults.set(Data("old".utf8), forKey: setting)
    values.stored.withLock { $0[cloudKey] = Data("old".utf8) }
    sync.start()
    await settle()
    XCTAssertEqual(sync.syncedCount, 1)

    values.stored.withLock { $0[cloudKey] = Data("theirs".utf8) }
    post([cloudKey])
    await settle()
    await settle()
    XCTAssertEqual(defaults.data(forKey: setting), Data("theirs".utf8))

    // The viewer's own change after the look has read the device, before it is taken in.
    values.stored.withLock { $0[cloudKey] = Data("theirs again".utf8) }
    sync.sync()
    cloud.flush()
    defaults.set(Data("mine".utf8), forKey: setting)
    await settle()
    XCTAssertEqual(defaults.data(forKey: setting), Data("mine".utf8))
    sync.sync()
    await settle()
    XCTAssertEqual(values.stored.withLock { $0[cloudKey] }, Data("mine".utf8), "the newer word goes out")
    XCTAssertEqual(values.mainThreadCalls.load(ordering: .relaxed), 0)
  }

  /// Another Apple Account: what was agreed with the last one says nothing here, and no
  /// setting of this device is dropped for being absent there.
  func testAnotherAccountClearsNothingHere() async throws {
    let (sync, defaults) = try makeSettings()
    defaults.set(Data("mine".utf8), forKey: setting)
    values.stored.withLock { $0[cloudKey] = Data("mine".utf8) }
    sync.start()
    await settle()
    values.stored.withLock { $0 = [:] }
    post(nil, reason: NSUbiquitousKeyValueStoreAccountChange)
    await settle()
    await settle()
    XCTAssertEqual(defaults.data(forKey: setting), Data("mine".utf8))
    XCTAssertTrue(values.stored.withLock { $0.isEmpty }, "not sent before the new account answered")
  }
}
