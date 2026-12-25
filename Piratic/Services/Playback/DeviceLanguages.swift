//
//  DeviceLanguages.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import Synchronization

/// **The languages of the viewer's other devices**, for an audio list nobody has changed.
///
/// A changed list travels as a setting (`SyncedSettings`) and wins everywhere. An unchanged
/// one is empty in storage, so nothing travelled, and an Apple TV set to English offered
/// English alone beside a Mac that knew Russian (Sasha, 2026-12-25: «если я на маке с
/// русским языком, то и туда русский перенесется»). So every device says which languages it
/// has, under its own iCloud key, and reads the others'.
///
/// **Whose come first.** A phone, tablet or Mac keeps its own order and adds what the others
/// have. An Apple TV takes theirs first: they are personal, a television's menu language
/// says little about what the viewer listens to.
final class DeviceLanguages: Sendable {
  static let shared = DeviceLanguages(cloud: .default)

  static let cloudKeyPrefix = "deviceLanguages.v1."
  /// A device not opened for this long no longer counts: sold, or forgotten in a drawer.
  static let lifetime: TimeInterval = 90 * 86_400
  /// How often an unchanged entry is sent again, to stay within `lifetime`.
  private static let renewal: TimeInterval = 7 * 86_400

  struct Entry: Codable, Equatable, Sendable {
    /// Language keys («ru», «en»), most preferred first.
    var languages: [String]
    var isTV: Bool
    /// When the list last changed there, and when the device last said it.
    var since: Date
    var seen: Date
  }

  nonisolated(unsafe) private let cloud: NSUbiquitousKeyValueStore?
  private let deviceID: String
  private let others = Mutex<[String: Entry]>([:])

  init(defaults: UserDefaults = .standard, cloud: NSUbiquitousKeyValueStore? = nil) {
    self.cloud = cloud
    deviceID = CloudDevice.id(in: defaults)
    guard let cloud else { return }
    NotificationCenter.default.addObserver(
      forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: nil
    ) { [weak self] _ in
      self?.reload()
    }
    if CloudDevice.isSyncEnabled(in: defaults) { reload() }
  }

  /// The one switch, Settings › Account (`SettingsCloudSync`).
  func setCloudSyncEnabled(_ enabled: Bool) {
    if enabled {
      reload()
      publish(PlaybackLanguageList.systemLanguages)
    } else {
      cloud?.removeObject(forKey: Self.cloudKeyPrefix + deviceID)
      others.withLock { $0 = [:] }
    }
  }

  /// At launch and when the interface language changes.
  func publish(_ languages: [String], now: Date = Date()) {
    guard let cloud, CloudDevice.isSyncEnabled(in: .standard) else { return }
    let key = Self.cloudKeyPrefix + deviceID
    let keys = Self.unique(languages)
    let sent = cloud.data(forKey: key).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
    if let sent, sent.languages == keys, now.timeIntervalSince(sent.seen) < Self.renewal { return }
    let entry = Entry(languages: keys, isTV: Self.isTV,
                      since: sent?.languages == keys ? sent?.since ?? now : now, seen: now)
    if let data = try? JSONEncoder().encode(entry) { cloud.set(data, forKey: key) }
  }

  /// `own`, with what the other devices have.
  func merged(with own: [String], now: Date = Date()) -> [String] {
    Self.merge(own: own, isTV: Self.isTV, others: others.withLock { Array($0.values) }, now: now)
  }

  static func merge(own: [String], isTV: Bool, others: [Entry], now: Date) -> [String] {
    let alive = others.filter { now.timeIntervalSince($0.seen) < lifetime }
      .sorted { ($0.since, $0.languages.joined()) > ($1.since, $1.languages.joined()) }
    let personal = alive.filter { !$0.isTV }.flatMap(\.languages)
    let televisions = alive.filter(\.isTV).flatMap(\.languages)
    return unique(isTV ? personal + own + televisions : own + personal + televisions)
  }

  // MARK: - Private

  private static var isTV: Bool {
#if os(tvOS)
    true
#else
    false
#endif
  }

  private func reload() {
    guard let cloud, CloudDevice.isSyncEnabled(in: .standard) else { return }
    var found: [String: Entry] = [:]
    for (key, value) in cloud.dictionaryRepresentation where key.hasPrefix(Self.cloudKeyPrefix) {
      let id = String(key.dropFirst(Self.cloudKeyPrefix.count))
      guard id != deviceID, let data = value as? Data,
            let entry = try? JSONDecoder().decode(Entry.self, from: data) else { continue }
      found[id] = entry
    }
    others.withLock { [found] in $0 = found }
  }

  private static func unique(_ codes: [String]) -> [String] {
    var seen = Set<String>()
    return codes.map(SubtitleTracks.languageKey).filter { !$0.isEmpty && seen.insert($0).inserted }
  }
}
