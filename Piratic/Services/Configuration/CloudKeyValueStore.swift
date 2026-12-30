//
//  CloudKeyValueStore.swift
//  Piratic
//
//  **The app's one way to the iCloud key-value store.** Every call on
//  `NSUbiquitousKeyValueStore` waits for the system's daemon (syncdefaultsd): thirteen
//  stores each reading it on the main thread whenever another device changed anything
//  froze the window for up to 0.7 s (Sasha's recording, 2026-12-30).
//
//  Here one serial queue makes every call, in the order asked for. One observer hears of
//  outside changes and reads the store once for everybody; only the stores whose keys
//  changed decode, on that queue, and get a ready value on the main actor.
//

import Foundation
import OSLog
import PiraticLogging
import Synchronization

/// What `CloudKeyValueStore` needs of `NSUbiquitousKeyValueStore`; tests hand in a dictionary.
protocol CloudValues: AnyObject {
  var dictionaryRepresentation: [String: Any] { get }
  func object(forKey key: String) -> Any?
  func set(_ value: Any?, forKey key: String)
  func removeObject(forKey key: String)
  @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: CloudValues {}

final class CloudKeyValueStore: Sendable {
  static let shared = CloudKeyValueStore(
    isHeld ? ReadOnlyCloudValues(NSUbiquitousKeyValueStore.default) : NSUbiquitousKeyValueStore.default,
    posting: NSUbiquitousKeyValueStore.default)

  /// This process only reads the viewer's iCloud: a test copy (`-PIRATICBackgroundCopy YES`)
  /// or a unit-test host, both of which have the viewer's own store on a Mac.
  static let isHeld = UserDefaults.standard.bool(forKey: "PIRATICBackgroundCopy") || isTestHost
  static let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

  enum Keys: Sendable {
    case key(String)
    case keys([String])
    case prefix(String)

    func includes(_ key: String) -> Bool {
      switch self {
      case .key(let own): key == own
      case .keys(let own): own.contains(key)
      case .prefix(let prefix): key.hasPrefix(prefix)
      }
    }
  }

  /// What the system said about a change from outside.
  struct Change: Sendable {
    /// `NSUbiquitousKeyValueStoreChangeReasonKey` of each notice.
    var reasons: Set<Int> = []
    /// Nil: any of them.
    var keys: Set<String>? = []

    func touches(_ wanted: Keys) -> Bool { keys?.contains(where: wanted.includes) ?? true }

    fileprivate mutating func add(reason: Int?, keys new: [String]?) {
      if let reason { reasons.insert(reason) }
      // Another Apple Account: every value is another one.
      if let new, reason != NSUbiquitousKeyValueStoreAccountChange { keys?.formUnion(new) } else { keys = nil }
    }
  }

  /// A store's standing request for its keys. The store keeps it; gone with it.
  final class Reader: Sendable {
    fileprivate let keys: Keys
    fileprivate let load: @Sendable ([String: Any]) -> Void
    private let owner: CloudKeyValueStore

    fileprivate init(keys: Keys, owner: CloudKeyValueStore, load: @escaping @Sendable ([String: Any]) -> Void) {
      self.keys = keys
      self.owner = owner
      self.load = load
    }

    /// Reads now, after every write asked for before.
    func read() {
      owner.perform { [self] values in
        switch keys {
        case .key(let key): load(values.object(forKey: key).map { [key: $0] } ?? [:])
        case .keys(let own): load(own.reduce(into: [:]) { $0[$1] = values.object(forKey: $1) })
        case .prefix: load(values.dictionaryRepresentation.filter { keys.includes($0.key) })
        }
      }
    }
  }

  private struct WeakReader { weak var reader: Reader? }

  private struct State {
    var readers: [WeakReader] = []
    var listeners: [@MainActor @Sendable (Change) -> Void] = []
    /// Outside changes not looked at yet; nil when no look is queued.
    var pending: Change?
  }

  /// Touched on `queue` only.
  private nonisolated(unsafe) let values: any CloudValues
  private let queue = DispatchQueue(label: "piratic.cloud-key-value", qos: .utility)
  private let state = Mutex(State())

  /// - Parameter source: the object `didChangeExternallyNotification` is posted with.
  init(_ values: any CloudValues, posting source: AnyObject) {
    self.values = values
    // No `queue:`: the poster never waits for the main thread.
    NotificationCenter.default.addObserver(
      forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: source, queue: nil
    ) { [weak self] note in
      self?.changed(reason: note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int,
                    keys: note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String])
    }
  }

  // MARK: - Reading

  /// `decode` runs on the queue with the current values of `keys`, `deliver` on the main
  /// actor with what it made: after `read()`, and whenever one of the keys changed outside.
  /// Neither runs while `isOn` says no.
  func reader<Value: Sendable>(_ keys: Keys, isOn: @escaping @Sendable () -> Bool,
                               decode: @escaping @Sendable ([String: Any]) -> Value,
                               deliver: @escaping @MainActor @Sendable (Value) -> Void) -> Reader {
    let reader = Reader(keys: keys, owner: self) { values in
      guard isOn() else { return }
      let value = decode(values)
      // The main queue keeps the order; tasks do not promise it.
      DispatchQueue.main.async { MainActor.assumeIsolated { deliver(value) } }
    }
    state.withLock { state in
      state.readers.removeAll { $0.reader == nil }
      state.readers.append(WeakReader(reader: reader))
    }
    return reader
  }

  /// Told of every outside change on the main actor, for as long as the app runs.
  func onChange(_ listener: @escaping @MainActor @Sendable (Change) -> Void) {
    state.withLock { $0.listeners.append(listener) }
  }

  /// The changes that come while a look waits its turn are part of that look. It is not put
  /// off for more of them: a write of ours asked for meanwhile would land first and hide
  /// what the other device wrote.
  private func changed(reason: Int?, keys: [String]?) {
    let isFirst = state.withLock { state in
      let isFirst = state.pending == nil
      state.pending = state.pending ?? Change()
      state.pending?.add(reason: reason, keys: keys)
      return isFirst
    }
    guard isFirst else { return }
    queue.async { [self] in look() }
  }

  private func look() {
    let (change, readers, listeners) = state.withLock { state in
      defer { state.pending = nil }
      return (state.pending ?? Change(), state.readers.compactMap(\.reader), state.listeners)
    }
    // Names only: the values are the viewer's.
    Logger.app.info("iCloud changed: \(change.keys?.sorted().joined(separator: " ") ?? "everything", privacy: .public)")
    let concerned = readers.filter { change.touches($0.keys) }
    if !concerned.isEmpty {
      let all = values.dictionaryRepresentation
      for reader in concerned { reader.load(all.filter { reader.keys.includes($0.key) }) }
    }
    DispatchQueue.main.async { MainActor.assumeIsolated { listeners.forEach { $0(change) } } }
  }

  // MARK: - Writing

  func set(_ value: Data?, forKey key: String) {
    queue.async { [self] in put(value, key) }
  }

  func removeObject(forKey key: String) {
    queue.async { [self] in put(nil, key) }
  }

  /// `encode` runs on the queue: with nil nothing is written.
  func set(forKey key: String, _ encode: @escaping @Sendable () -> Data?) {
    queue.async { [self] in
      if let data = encode() { put(data, key) }
    }
  }

  private func put(_ value: Data?, _ key: String) {
    let said = values is ReadOnlyCloudValues ? "iCloud write held" : "iCloud write"
    Logger.app.info("\(said, privacy: .public): \(key, privacy: .public) \(value?.count ?? 0) bytes")
    if let value { values.set(value, forKey: key) } else { values.removeObject(forKey: key) }
  }

  /// Asks iCloud for what changed; a notice brings the answer.
  func synchronize() {
    queue.async { [self] in _ = values.synchronize() }
  }

  /// Several calls that belong together.
  func perform(_ work: @escaping @Sendable (any CloudValues) -> Void) {
    queue.async { [self] in work(values) }
  }

  /// `perform`, waiting for the answer. Not from the main thread.
  func performAndWait<Value: Sendable>(_ work: @Sendable (any CloudValues) -> Value) -> Value {
    dispatchPrecondition(condition: .notOnQueue(.main))
    return queue.sync { work(values) }
  }

  /// Returns once everything asked for so far is done: for leaving the app, and for the few
  /// who need the first answer at once.
  func flush() {
    queue.sync {}
  }
}

/// The viewer's values, never written.
final class ReadOnlyCloudValues: CloudValues {
  private let values: any CloudValues
  init(_ values: any CloudValues) { self.values = values }
  var dictionaryRepresentation: [String: Any] { values.dictionaryRepresentation }
  func object(forKey key: String) -> Any? { values.object(forKey: key) }
  func set(_ value: Any?, forKey key: String) {}
  func removeObject(forKey key: String) {}
  func synchronize() -> Bool { values.synchronize() }
}
