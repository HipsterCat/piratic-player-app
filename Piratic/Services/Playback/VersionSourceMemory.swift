//
//  VersionSourceMemory.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import Synchronization

/// Which source of «Выберите версию» a film or series was last played from, so «Продолжить»
/// — on its page and on a card — goes on there without asking again (Sasha 2026-12-14:
/// «понятно что хочу досмотреть»; 2026-12-22: «карточки в продолжить должны помнить
/// источник»). Voice-over is stored beside it, per title: a Filmix studio on one series
/// must not open the next series in that studio.
///
/// The names are the front door; `VersionSourceStore` keeps the picks and carries them to
/// the viewer's other devices.
enum VersionSourceMemory {
  static let kinoPub = "kinopub"

  static func last(for titleID: Int) -> String? {
#if DEBUG
    // `-PIRATICLastSource soap4me`: every title as if last watched there, for checking a
    // card's Play without touching what the viewer picked.
    if let forced = UserDefaults.standard.string(forKey: "PIRATICLastSource") { return forced }
#endif
    return VersionSourceStore.shared.source(for: titleID)
  }

  static func record(_ sourceID: String, for titleID: Int) {
    VersionSourceStore.shared.record(sourceID, for: titleID)
  }

  static func voice(for titleID: Int) -> String? { VersionSourceStore.shared.voice(for: titleID) }

  static func recordVoice(_ voice: String, for titleID: Int) {
    VersionSourceStore.shared.recordVoice(voice, for: titleID)
  }

  private static let downloadPrefix = "download-"

  /// The `sourceKey` of a copy of this source's video kept on the device.
  static func downloadKey(_ sourceID: String) -> String { downloadPrefix + sourceID }

  private static let addonPrefix = "addon:"

  /// A plugin added by a link: its id is its source's id.
  static func isAddon(_ sourceID: String) -> Bool { sourceID.hasPrefix(addonPrefix) }

  /// The `sourceKey` of a plugin's video; `video` holds no `|`, a plugin's id may.
  static func addonKey(_ sourceID: String, video: String) -> String { "\(sourceID)|\(video)" }

  /// The «Выберите версию» row id of another source's video, from its `sourceKey`.
  static func id(forSourceKey key: String) -> String? {
    if key.hasPrefix(downloadPrefix) { return String(key.dropFirst(downloadPrefix.count)) }
    if isAddon(key) { return key.lastIndex(of: "|").map { String(key[..<$0]) } ?? key }
    if key.hasPrefix("filmix") { return "filmix" }
    if key.hasPrefix("soap4me") { return "soap4me" }
    if key.hasPrefix("plex-") { return "plex" }
    if key.hasPrefix("jellyfin-") { return "jellyfin" }
    if key.hasPrefix("emby-") { return "emby" }
    if key.hasPrefix("online-vk") { return "vkvideo" }
    if key.hasPrefix("online-rutube") { return "rutube" }
    if key.hasPrefix("lampac-") {
      let module = String(key.dropFirst("lampac-".count)).split(separator: "-").first.map(String.init) ?? ""
      return lampacServiceID(module)
    }
    return nil
  }

  /// The source by its name, for a sentence about it.
  static func name(of sourceID: String) -> String {
    if let kind = TVSource.Kind(rawValue: sourceID) { return kind.title }
    if isAddon(sourceID) { return AddonStore.name(of: sourceID) ?? String(sourceID.dropFirst(addonPrefix.count)) }
    return switch sourceID {
    case "soap4me": "soap4.me"
    case "filmix": "Filmix"
    case "vkvideo": "VK Видео"
    case "rutube": "Rutube"
    case "hdrezka": "Rezka"
    case "anilibria": "AniLibria"
    default: sourceID.prefix(1).uppercased() + sourceID.dropFirst()
    }
  }

  /// A Lampac module id as the service whose mark «Выберите версию» shows.
  static func lampacServiceID(_ module: String) -> String {
    switch module {
    case "rezka", "hdrezka", "pizdatoehd": "hdrezka"
    case "aniliberty", "anilibria": "anilibria"
    case "rutubemovie": "rutube"
    case "vkmovie": "vkvideo"
    case "alloha", "phantom", "aladin", "spectre", "mirage": "alloha"
    default: module
    }
  }
}

/// The order of the sources wherever they are listed (Sasha 2026-12-25): the one this title was
/// last played from; the viewer's own servers, which hold what they downloaded themselves;
/// Кинопаб and soap4.me; then the rest. Within each group the better quality first, equal ones
/// as named here («по качеству думаю в рамках них можно»).
@MainActor
enum SourceOrder {
  static func tier(_ id: String, last: String?) -> Int {
    if id == last { return 0 }
    if MediaServers.sourceIDs.contains(id) { return 1 }
    switch id {
    case VersionSourceMemory.kinoPub, "soap4me": return 2
    default: return rest
    }
  }

  static let rest = 3

  /// A quality mark (`TitlePlaybackFacts.quality`) as a number; 0 where none is known.
  static func quality(_ mark: String?) -> Int {
    switch mark {
    case "4K": 4
    case "HD": 3
    case TitlePlaybackItems.typedQuality: 2
    case "SD", "480p": 1
    default: 0
    }
  }

  /// `items` in that order. The rest, and a nil `id`, stay as they came.
  static func sorted<Item>(_ items: [Item], last: String?, quality: (Item) -> Int = { _ in 0 },
                           id: (Item) -> String?) -> [Item] {
    items.enumerated()
      .map { offset, item in
        let tier = id(item).map { Self.tier($0, last: last) } ?? rest
        return (tier: tier, quality: tier == rest ? 0 : quality(item), offset: offset, item: item)
      }
      .sorted { ($0.tier, -$0.quality, $0.offset) < ($1.tier, -$1.quality, $1.offset) }
      .map(\.item)
  }

  /// The same for a list on screen while its sources still answer: the last group stands as it
  /// `arrived`, so one found later moves none before it; `settled`, it takes its order once,
  /// the better quality first, then more voices.
  static func arriving<Item>(_ items: [Item], last: String?, arrived: [String], settled: Bool,
                             quality: (Item) -> Int, voices: (Item) -> Int, id: (Item) -> String?) -> [Item] {
    let places = Dictionary(arrived.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    func rank(_ item: Item) -> (Int, Int) {
      settled ? (-quality(item), -voices(item)) : (id(item).flatMap { places[$0] } ?? .max, 0)
    }
    func isRest(_ item: Item) -> Bool { id(item).map { tier($0, last: last) } ?? rest == rest }
    let inOrder = items.enumerated().filter { isRest($0.element) }
      .map { offset, item in (rank: rank(item), offset: offset, item: item) }
      .sorted { ($0.rank.0, $0.rank.1, $0.offset) < ($1.rank.0, $1.rank.1, $1.offset) }
      .map(\.item)
    return sorted(items.filter { !isRest($0) } + inOrder, last: last, quality: quality, id: id)
  }

  /// `arrived` once `ids` are on screen: all of them when settled, else the new ones at the end.
  static func arrivals(_ arrived: [String], showing ids: [String], settled: Bool) -> [String] {
    settled ? ids : arrived + ids.filter { !arrived.contains($0) }
  }
}

/// The picks themselves. **Other devices** follow `TrackPreferenceStore`'s shape: each
/// device sends only its own picks, under its own iCloud key, and reads everyone else's; for
/// a title the latest pick wins, wherever it was made. The switch is the one in Settings.
final class VersionSourceStore: Sendable {
  static let shared = VersionSourceStore(cloud: .default)

  struct Pick: Codable, Equatable, Sendable {
    var value: String
    var date: Date
  }

  /// What one device keeps and sends, by title id.
  struct Picks: Codable, Equatable, Sendable {
    var sources: [String: Pick] = [:]
    var voices: [String: Pick] = [:]
  }

  static let cloudKeyPrefix = "versionSource.v1."
  private static let storageKey = "versionSourcePicks.v2"
  /// Before picks were dated: `[title: value]`.
  private static let undatedSourcesKey = "versionSourceLast.v1"
  private static let undatedVoicesKey = "versionSourceVoice.v1"
  static let limit = 200

  private struct State {
    var own: Picks
    var others: [String: Picks] = [:]
    /// Title → the source that is only standing in for the remembered one (`noteStandIn`).
    var standIns: [Int: String] = [:]
    var cloudEnabled: Bool
  }

  private let suite: DefaultsSuite
  nonisolated(unsafe) private let cloud: NSUbiquitousKeyValueStore?
  private let deviceID: String
  private let state: Mutex<State>

  init(defaults suite: DefaultsSuite = .standard, cloud: NSUbiquitousKeyValueStore? = nil) {
    self.suite = suite
    self.cloud = cloud
    let defaults = suite.defaults
    deviceID = CloudDevice.id(in: defaults)
    state = Mutex(State(own: Self.load(from: defaults),
                        cloudEnabled: cloud != nil && CloudDevice.isSyncEnabled(in: defaults)))
    guard let cloud else { return }
    NotificationCenter.default.addObserver(
      forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: nil
    ) { [weak self] _ in
      self?.reloadFromCloud()
    }
    reloadFromCloud()
    push()
  }

  // MARK: - Reading

  func source(for titleID: Int) -> String? { latest { $0.sources[String(titleID)] } }
  func voice(for titleID: Int) -> String? { latest { $0.voices[String(titleID)] } }

  private func latest(_ pick: (Picks) -> Pick?) -> String? {
    state.withLock { ([$0.own] + $0.others.values).compactMap(pick).max(by: Self.isOlder)?.value }
  }

  /// Picks kept before they were dated all tie; there kino.pub loses, because cards wrote it
  /// over the viewer's own pick by always opening kino.pub.
  private static func isOlder(_ lhs: Pick, _ rhs: Pick) -> Bool {
    if lhs.date != rhs.date { return lhs.date < rhs.date }
    let left = lhs.value != VersionSourceMemory.kinoPub, right = rhs.value != VersionSourceMemory.kinoPub
    return left == right ? lhs.value < rhs.value : !left
  }

  // MARK: - Writing

  /// The viewer's own pick.
  func record(_ sourceID: String, for titleID: Int, at date: Date = Date()) {
    update { state in
      state.standIns[titleID] = nil
      Self.put(Pick(value: sourceID, date: date), for: titleID, in: &state.own.sources)
    }
  }

  func recordVoice(_ voice: String, for titleID: Int, at date: Date = Date()) {
    update { Self.put(Pick(value: voice, date: date), for: titleID, in: &$0.own.voices) }
  }

  /// `sourceID` plays only because the remembered source gave nothing this time: playing it
  /// must not replace the viewer's pick (`recordPlayed`).
  func noteStandIn(_ sourceID: String, for titleID: Int) {
    state.withLock { $0.standIns[titleID] = sourceID }
  }

  /// A source's picture moved: that is where the title goes on, unless it only stands in.
  func recordPlayed(_ sourceID: String, for titleID: Int, at date: Date = Date()) {
#if DEBUG
    if UserDefaults.standard.string(forKey: "PIRATICLastSource") != nil { return }
#endif
    guard state.withLock({ $0.standIns[titleID] }) != sourceID else { return }
    record(sourceID, for: titleID, at: date)
  }

  private static func put(_ pick: Pick, for titleID: Int, in picks: inout [String: Pick]) {
    picks[String(titleID)] = pick
    if picks.count > limit, let oldest = picks.min(by: { $0.value.date < $1.value.date })?.key {
      picks[oldest] = nil
    }
  }

  /// One change, saved before the lock is let go: the disk sees them in order.
  private func update(_ change: (inout State) -> Void) {
    state.withLock { state in
      change(&state)
      if let data = try? JSONEncoder().encode(state.own) {
        suite.defaults.set(data, forKey: Self.storageKey)
      }
    }
    push()
  }

  // MARK: - iCloud

  /// The switch in Settings › Account (`SettingsCloudSync`).
  func setCloudSyncEnabled(_ enabled: Bool) {
    guard cloud != nil else { return }
    state.withLock { state in
      state.cloudEnabled = enabled
      if !enabled { state.others = [:] }
    }
    reloadFromCloud()
    push()
  }

  /// Every device's picks as iCloud delivered them. Also what the tests hand in directly.
  func receive(_ payloads: [String: Picks]) {
    let others = payloads.filter { $0.key != deviceID }
    state.withLock { $0.others = others }
  }

  private func reloadFromCloud() {
    guard let cloud, state.withLock({ $0.cloudEnabled }) else { return }
    var payloads: [String: Picks] = [:]
    for (key, value) in cloud.dictionaryRepresentation where key.hasPrefix(Self.cloudKeyPrefix) {
      guard let data = value as? Data, let picks = try? JSONDecoder().decode(Picks.self, from: data) else { continue }
      payloads[String(key.dropFirst(Self.cloudKeyPrefix.count))] = picks
    }
    receive(payloads)
  }

  private func push() {
    guard let cloud else { return }
    let own = state.withLock { $0.cloudEnabled ? $0.own : nil }
    guard let own, own != Picks(), let data = try? JSONEncoder().encode(own) else { return }
    cloud.set(data, forKey: Self.cloudKeyPrefix + deviceID)
  }

  private static func load(from defaults: UserDefaults) -> Picks {
    if let data = defaults.data(forKey: storageKey), let picks = try? JSONDecoder().decode(Picks.self, from: data) {
      return picks
    }
    func undated(_ key: String) -> [String: Pick] {
      ((defaults.dictionary(forKey: key) as? [String: String]) ?? [:])
        .mapValues { Pick(value: $0, date: Date(timeIntervalSince1970: 0)) }
    }
    return Picks(sources: undated(undatedSourcesKey), voices: undated(undatedVoicesKey))
  }
}
