//
//  SettingsCloudSync.swift
//  Piratic
//
//  **The viewer's settings follow them to every device signed in to the same Apple
//  Account** — Apple TV, iPhone, iPad, Mac (Sasha, 2026-12-01: subtitle mode and languages
//  set on the TV were not there on the phone, so the phone opened every episode bare).
//
//  The iCloud key-value store (`NSUbiquitousKeyValueStore`) carries them: it works on
//  tvOS, needs no server and no identity of our own, and is already how watch stats
//  travel (`WatchStatsStore`). One cloud key per setting, so two devices changing two
//  different settings never overwrite each other.
//
//  Which settings travel is `SyncedSettings`: what the viewer chooses about how the app
//  looks and plays. Not caches, not navigation state, not accounts (`AccountRelay` and
//  iCloud Keychain carry those), not things that are about the device
//  (stream quality, appearance, downloads).
//
//  What the app remembers per title travels too, under the same switch: dub and subtitle
//  picks through `TrackPreferenceStore`, the source it was watched from through
//  `VersionSourceStore`.
//

import Foundation
import Integrations
import KinoPubBackend
import Observation
import OSLog
import PiraticLogging
import PiraticUI

/// **This device, as the iCloud stores know it**, and the one switch every synced store
/// obeys. Not isolated: `TrackPreferenceStore` reads both from any thread.
enum CloudDevice {
  /// Shared with `WatchStatsStore`, which made the first one.
  static let idKey = "watchStats.deviceID"

  static func id(in defaults: UserDefaults) -> String {
    if let stored = defaults.string(forKey: idKey) { return stored }
    let made = UUID().uuidString
    defaults.set(made, forKey: idKey)
    return made
  }

  /// On by default: a viewer with two devices expects them to agree. Local to the device —
  /// turning sync off here must not turn it off everywhere.
  static let syncEnabledKey = "iCloudSync.enabled"

  static func isSyncEnabled(in defaults: UserDefaults) -> Bool {
    defaults.object(forKey: syncEnabledKey) as? Bool ?? true
  }
}

/// `UserDefaults` takes any thread; the SDK does not say so to the compiler. **Not to be read
/// under a lock that a `didChangeNotification` observer takes too** (an iPhone's launch
/// deadlocked on that, 2026-12-01).
struct CloudDefaults: @unchecked Sendable {
  let value: UserDefaults
  init(_ value: UserDefaults) { self.value = value }
}

/// **Which `UserDefaults` keys are settings that follow the viewer.**
enum SyncedSettings {

  /// Per-device on purpose, never listed here (Sasha, 2026-12-01): the Mac menu and the
  /// iPad sidebar differ, like a per-platform icon badge. Sidebar and tab layout
  /// (`hiddenSectionIDs`, `orderedBrowseTabIDs`, `sidebarPlaceVisibility`,
  /// `padSidebarCustomization.v2`), the tvOS sidebar-or-tab-bar choice and the app-icon badge
  /// stay on the device that set them.
  static let perDevice: Set<String> = [
    "hiddenSectionIDs", "orderedBrowseTabIDs", "sidebarPlaceVisibility", "padSidebarCustomization.v2",
    "padSidebarDeclaredOrder",
    // Where this device's network is, not a choice: a TV abroad changed it on the Mac (2026-12-26).
    "settings.whereToWatch.ipCountry",
  ]


  static let keys = Set([
    // Playback languages and subtitles
    PlaybackLanguagePreferences.audioLanguagesKey,
    PlaybackLanguagePreferences.subtitleLanguagesKey,
    PlaybackLanguagePreferences.minimumDubKindKey,
    PlaybackLanguagePreferences.subtitleModeKey,
    PlaybackLanguagePreferences.animeOriginalAudioKey,
    SubtitlePreferences.preferNonCCKey,
    SubtitlePreferences.dualSubtitlesKey,
    SubtitlePreferences.secondSubtitleLanguageKey,
    // Playback behaviour
    PlaybackPreferences.autoPlayNextEpisodeKey,
    PlaybackPreferences.autoPlayNextSeasonKey,
    ContinueWatchingPreferences.weeksKey,
    ContinueWatchingPreferences.includesBookmarksKey,
    AnimeVisibility.key,
    SkipChipPreferences.styleKey,
    SkipChipPreferences.delayKey,
    SkipChipPreferences.cancelKey,
    // Title page and lists
    MediaItemDisplayPreferences.showAgeRatingBadgeKey,
    MediaItemAboutLayout.storageKey,
    TitlePageBackdropPreference.storageKey,
    ArtworkColorBackdropPreference.storageKey,
    HistoryCardLayout.storageKey,
    HistoryGrouping.storageKey,
    HistorySectioning.storageKey,
    CoverArtworkPreferences.languageKey,
    NewEpisodesNotifier.enabledKey,
    // Data sources the viewer switched on or off. Keys themselves stay in the Keychain.
  ] + Integration.allCases.compactMap { $0.dataSwitch?.key })

  /// Whole families: every card option, every title-page and where-to-watch option.
  /// A new setting under one of these names travels without being listed.
  static let prefixes = ["card.", "settings.details.", "settings.whereToWatch."]

  static func includes(_ key: String) -> Bool {
    !perDevice.contains(key) && (keys.contains(key) || prefixes.contains { key.hasPrefix($0) })
  }
}

/// **Three-way merge of settings**: this device, iCloud, and what both agreed on last time.
///
/// A side that still holds the agreed value did not change it, so the other side's value
/// wins. When both changed the same setting, iCloud wins — the other device said it
/// first, as far as this one can know. A device that has never synced has agreed on
/// nothing, so it takes everything iCloud has and contributes what iCloud lacks.
///
/// Missing (`nil`) is a value like any other: a setting reset on one device is reset on
/// the others.
enum SettingsMerge {

  struct Result {
    /// Write to this device's defaults; `nil` removes the key.
    var apply: [String: Any?] = [:]
    /// Write to iCloud; `nil` removes the key.
    var push: [String: Any?] = [:]
    /// What both sides hold now.
    var base: [String: Any] = [:]
  }

  static func merge(local: [String: Any], cloud: [String: Any], base: [String: Any]) -> Result {
    var result = Result()
    let keys = Set(local.keys).union(cloud.keys).union(base.keys)
    for key in keys {
      let localValue = local[key], cloudValue = cloud[key], baseValue = base[key]
      let agreed: Any?
      if same(localValue, cloudValue) {
        agreed = localValue
      } else if same(cloudValue, baseValue) {
        // Only this device changed it.
        result.push[key] = .some(localValue)
        agreed = localValue
      } else {
        // iCloud changed it (and maybe this device too): iCloud wins.
        result.apply[key] = .some(cloudValue)
        agreed = cloudValue
      }
      if let agreed { result.base[key] = agreed }
    }
    return result
  }

  /// Whether to hold back until iCloud has answered. On a device's first launch the store
  /// is empty while it downloads, which looks just like a viewer with nothing in iCloud:
  /// a television with old settings of its own would send them over the ones the viewer
  /// chose elsewhere (English covers from a TV, Sasha 2026-12-26).
  static func waitsForCloud(hasAgreed: Bool, cloudIsEmpty: Bool, cloudAnswered: Bool) -> Bool {
    !hasAgreed && cloudIsEmpty && !cloudAnswered
  }

  /// Property-list equality, which is what both stores hold.
  static func same(_ lhs: Any?, _ rhs: Any?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): return true
    case let (lhs?, rhs?): return (lhs as AnyObject).isEqual(rhs)
    default: return false
    }
  }
}

@Observable
@MainActor
final class SettingsCloudSync {
  static let shared = SettingsCloudSync()

  nonisolated private static let baseKey = "iCloudSync.base"
  private static let lastSyncKey = "iCloudSync.lastSync"
  nonisolated static let cloudPrefix = "settings.v1."

  enum Problem: Equatable {
    /// No Apple Account with iCloud on this device.
    case noAccount
    /// The 1 MB store is full.
    case quotaExceeded
  }

  private(set) var isEnabled: Bool
  private(set) var lastSync: Date?
  private(set) var problem: Problem?
  /// Settings iCloud carries for this viewer right now.
  private(set) var syncedCount = 0

  @ObservationIgnored private let defaults: UserDefaults
  /// The domain `defaults` saves to: the bundle id for `.standard`, the suite name in tests.
  @ObservationIgnored private let domain: String?
  /// The synced settings as the last sync left them. A defaults change that leaves them
  /// as they were (our own `base`/`lastSync` write, any unrelated key, another instance of
  /// the app writing the shared prefs file) is not news, so it does not send anything.
  @ObservationIgnored private var lastLocal: NSDictionary?
  @ObservationIgnored private let cloud: CloudKeyValueStore
  /// One look at a time; another asked for meanwhile follows it.
  @ObservationIgnored private var isLooking = false
  @ObservationIgnored private var looksAgain = false
  /// Changes with the switch and the Apple Account: a look begun before that is dropped.
  @ObservationIgnored private var era = 0
  @ObservationIgnored private var hearsCloud = false
  @ObservationIgnored private var observers: [NSObjectProtocol] = []
  @ObservationIgnored private var pendingLocalSync: Task<Void, Never>?
  @ObservationIgnored private var isApplying = false
  /// iCloud sent something, or was given `firstAnswerWait` to.
  @ObservationIgnored private var cloudAnswered = false
  @ObservationIgnored private var firstAnswer: Task<Void, Never>?
  private static let firstAnswerWait: Swift.Duration = .seconds(60)
  @ObservationIgnored private var started = false

  init(defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier,
       cloud: CloudKeyValueStore = .shared) {
    self.defaults = defaults
    self.domain = domain
    self.cloud = cloud
    isEnabled = CloudDevice.isSyncEnabled(in: defaults)
    lastSync = defaults.object(forKey: Self.lastSyncKey) as? Date
  }

  /// Once, at launch.
  func start() {
    guard !started else { return }
    started = true
    guard isEnabled else { return }
    observe()
    cloud.synchronize()
    sync()
  }

  func setEnabled(_ enabled: Bool) {
    guard enabled != isEnabled else { return }
    isEnabled = enabled
    era += 1
    defaults.set(enabled, forKey: CloudDevice.syncEnabledKey)
    TrackPreferenceStore.shared.setCloudSyncEnabled(enabled)
    VersionSourceStore.shared.setCloudSyncEnabled(enabled)
    PlayingDevices.shared.setCloudSyncEnabled(enabled)
    DeviceLanguages.shared.setCloudSyncEnabled(enabled)
    LocalBookmarkStore.shared.setCloudSyncEnabled(enabled)
    LocalFollowStore.shared.setCloudSyncEnabled(enabled)
    TopicFollowStore.shared.setCloudSyncEnabled(enabled)
    UserRatingStore.shared.setCloudSyncEnabled(enabled)
    EpisodeMarkStore.shared.setCloudSyncEnabled(enabled)
    WatchProgressCloudSync.shared.setEnabled(enabled)
    if enabled {
      Task { await AccountRelay.shared.scheduleSync() }
      started = true
      observe()
      cloud.synchronize()
      sync()
    } else {
      stopObserving()
      problem = nil
    }
  }

  /// What the switch does, then where it stands — under the switch on every platform.
  var statusText: String {
    "Settings_ICloudSync_About".localized + "\n" + stateText
  }

  var stateText: String {
    guard isEnabled else { return "Settings_ICloudSync_Off".localized }
    switch problem {
    case .noAccount: return "Settings_ICloudSync_NoAccount".localized
    case .quotaExceeded: return "Settings_ICloudSync_Quota".localized
    case nil: break
    }
    guard let lastSync else { return "Settings_ICloudSync_Waiting".localized }
    let when = lastSync.formatted(.relative(presentation: .named).locale(AppLanguage.lookupLocale))
    return String(format: "Settings_ICloudSync_Synced %@".localized, when)
  }

  /// Sends what changed here and takes what changed elsewhere.
  func sync() {
    guard isEnabled else { return }
    pendingLocalSync?.cancel()
    pendingLocalSync = nil
    // No `ubiquityIdentityToken` gate: that token belongs to iCloud documents (this app
    // has no container), and Sasha's Apple TV never got past it — not one iCloudSync key in
    // its defaults, so «Субтитры: всегда» set on the Mac never reached it (2026-12-21). The
    // key-value store needs no documents, and without an account it keeps values locally.
    if problem == .noAccount { problem = nil }

    guard !isLooking else {
      looksAgain = true
      return
    }
    isLooking = true
    let look = Look(defaults: CloudDefaults(defaults), domain: domain, cloudAnswered: cloudAnswered)
    let era = era
    cloud.perform { [weak self] cloud in
      let outcome = look.run(cloud)
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.finish(outcome, era: era) } }
    }
  }

  /// One exchange with iCloud, on the queue of `CloudKeyValueStore`: what the device and
  /// iCloud hold, and iCloud's side of the merge written. The device's side is `finish`'s.
  private struct Look: Sendable {
    let defaults: CloudDefaults
    let domain: String?
    let cloudAnswered: Bool

    /// Nil: iCloud has not answered yet, or the switch was turned off while this waited.
    func run(_ cloud: any CloudValues) -> Outcome? {
      guard CloudDevice.isSyncEnabled(in: defaults.value) else { return nil }
      let local = SettingsCloudSync.savedSettings(defaults.value, domain)
      var remote: [String: Any] = [:]
      for (key, value) in cloud.dictionaryRepresentation where key.hasPrefix(SettingsCloudSync.cloudPrefix) {
        let setting = String(key.dropFirst(SettingsCloudSync.cloudPrefix.count))
        guard SyncedSettings.includes(setting) else { continue }
        remote[setting] = value
      }
      let base = (defaults.value.dictionary(forKey: SettingsCloudSync.baseKey) ?? [:])
        .filter { SyncedSettings.includes($0.key) }
      if SettingsMerge.waitsForCloud(hasAgreed: !base.isEmpty, cloudIsEmpty: remote.isEmpty,
                                     cloudAnswered: cloudAnswered) { return nil }

      var result = SettingsMerge.merge(local: local, cloud: remote, base: base)
      var droppedWrite = false
      for (key, value) in result.push {
        let cloudKey = SettingsCloudSync.cloudPrefix + key
        if let value { cloud.set(value, forKey: cloudKey) } else { cloud.removeObject(forKey: cloudKey) }
        // A full store drops a write without an error. Read it back: a write that did not
        // land is not agreed on, so its key keeps the old base and goes again next time —
        // otherwise the missing cloud value would later read as "removed elsewhere".
        if !SettingsMerge.same(cloud.object(forKey: cloudKey), value) {
          result.base[key] = base[key]
          droppedWrite = true
        }
      }
      return Outcome(local: local, oldBase: base, result: result, droppedWrite: droppedWrite)
    }
  }

  /// Property-list values, handed from the queue to the main actor once.
  private struct Outcome: @unchecked Sendable {
    let local: [String: Any]
    let oldBase: [String: Any]
    let result: SettingsMerge.Result
    let droppedWrite: Bool
  }

  private func finish(_ outcome: Outcome?, era: Int) {
    isLooking = false
    defer {
      if looksAgain {
        looksAgain = false
        sync()
      }
    }
    guard isEnabled else { return }
    guard era == self.era else {
      looksAgain = true
      return
    }
    guard let outcome else {
      waitForFirstAnswer()
      return
    }
    let result = outcome.result

    // Our own writes post the same change notification a setting does; they are not news.
    isApplying = true
    defer { isApplying = false }
    var apply = result.apply
    if !apply.isEmpty {
      // Changed here since the look began: that is the newer word. The base has iCloud's
      // value, so the next look sees a change of this device's alone and sends it.
      let now = Self.savedSettings(defaults, domain)
      apply = apply.filter { SettingsMerge.same(now[$0.key], outcome.local[$0.key]) }
    }
    for (key, value) in apply {
      if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
    if !apply.isEmpty {
      Logger.app.info("iCloud settings: took \(apply.count) from other devices")
    }
    // The Continue Watching row refetches with its rules only when told, as the local
    // setters do (`ContinueWatchingPreferences`).
    if apply.keys.contains(ContinueWatchingPreferences.weeksKey)
        || apply.keys.contains(ContinueWatchingPreferences.includesBookmarksKey) {
      NotificationCenter.default.post(name: .contentStoreDidInvalidateWatch, object: nil)
    }
    // Pictures re-ask the worker in the new cover language only when told, as the local
    // setter does (`CoverArtworkPreferences.set`): rails and the Top Shelf.
    if apply.keys.contains(CoverArtworkPreferences.languageKey) {
      NotificationCenter.default.post(name: CoverArtworkPreferences.didChange, object: nil)
    }
    if apply.keys.contains(AnimeVisibility.key) {
      NotificationCenter.default.post(name: AnimeVisibility.didChange, object: nil)
    }
    // Every write landed: the store has room again.
    if !result.push.isEmpty, !outcome.droppedWrite, problem == .quotaExceeded { problem = nil }
    if !result.push.isEmpty {
      Logger.app.info("iCloud settings: sent \(result.push.keys.sorted().joined(separator: " "), privacy: .public)")
    }
    let changed = !apply.isEmpty || !result.push.isEmpty
    if changed || !SettingsMerge.same(result.base as NSDictionary, outcome.oldBase as NSDictionary) {
      defaults.set(result.base, forKey: Self.baseKey)
    }
    // As the look saw them, with what it brought: a change made meanwhile differs from this
    // and is news.
    var seen = outcome.local
    for (key, value) in apply { seen[key] = value }
    lastLocal = seen as NSDictionary
    if !(apply.count == result.apply.count) { scheduleLocalSync(evenWhileApplying: true) }
    if syncedCount != result.base.count { syncedCount = result.base.count }
    // When something last moved. Not touched by a look that found nothing: it is
    // observed (the tvOS row rebuilds on it), and a defaults write wakes every
    // `@AppStorage` view.
    if changed || lastSync == nil {
      lastSync = Date()
      defaults.set(lastSync, forKey: Self.lastSyncKey)
    }
  }

  // MARK: - Private

  /// The synced settings as saved on this device. Not `dictionaryRepresentation()`: that
  /// also holds launch arguments (`-artwork.colorBackdrop NO` for a screenshot run). With a
  /// second instance started that way, the two fought over the shared prefs file and
  /// iCloud copy — each re-sent its own value a second after the other's write, forever
  /// («iCloud settings: sent 1» every second, Sasha's Mac, 2026-12-05).
  nonisolated private static func savedSettings(_ defaults: UserDefaults, _ domain: String?) -> [String: Any] {
    let saved = domain.map { defaults.persistentDomain(forName: $0) ?? [:] }
      ?? defaults.dictionaryRepresentation()
    return saved.filter { SyncedSettings.includes($0.key) }
  }

  /// Whether a local look is worth it: some synced setting changed since the last sync.
  private var localSettingsChanged: Bool {
    guard let lastLocal else { return true }
    return !lastLocal.isEqual(to: Self.savedSettings(defaults, domain))
  }

  private func observe() {
    guard observers.isEmpty else { return }
    // Any write to defaults posts this — most are not settings, so it only schedules a
    // look a moment later, and several writes in a row cost one look.
    observers.append(Self.onDefaultsChange(defaults) { [weak self] in self?.scheduleLocalSync() })
    guard !hearsCloud else { return }
    hearsCloud = true
    cloud.onChange { [weak self] in self?.cloudChanged($0) }
  }

  /// Posted on the writing thread, which must never wait for the main one, as `queue: .main`
  /// makes it: a poster plate's first text drawn in the background writes defaults while
  /// UIKit holds its lock, the main thread drew the next plate, and Apple TV's Home froze
  /// (2026-12-27; `MediaCardDisplaySettings` has the iPhone's launch).
  static func onDefaultsChange(_ defaults: UserDefaults,
                               _ look: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
    NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
    ) { _ in
      if Thread.isMainThread {
        MainActor.assumeIsolated(look)
      } else {
        Task { @MainActor in look() }
      }
    }
  }

  /// Nothing after a minute: the viewer has no settings in iCloud, so this device's go there.
  private func waitForFirstAnswer() {
    guard firstAnswer == nil else { return }
    firstAnswer = Task { [weak self] in
      try? await Task.sleep(for: Self.firstAnswerWait)
      guard !Task.isCancelled, let self else { return }
      self.firstAnswer = nil
      self.cloudAnswered = true
      self.sync()
    }
  }

  private func stopObserving() {
    firstAnswer?.cancel()
    firstAnswer = nil
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    pendingLocalSync?.cancel()
    pendingLocalSync = nil
  }

  private func scheduleLocalSync(evenWhileApplying: Bool = false) {
    guard isEnabled, !isApplying || evenWhileApplying, pendingLocalSync == nil else { return }
    pendingLocalSync = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled else { return }
      guard let self else { return }
      self.pendingLocalSync = nil
      if self.localSettingsChanged { self.sync() }
    }
  }

  private func cloudChanged(_ change: CloudKeyValueStore.Change) {
    guard isEnabled else { return }
    if change.reasons.contains(NSUbiquitousKeyValueStoreQuotaViolationChange) {
      if problem != .quotaExceeded { problem = .quotaExceeded }
      if change.reasons.count == 1 { return }
    }
    if change.reasons.contains(NSUbiquitousKeyValueStoreAccountChange) {
      // Another account's settings: nothing was agreed with it yet.
      era += 1
      defaults.removeObject(forKey: Self.baseKey)
      cloudAnswered = false
      sync()
      return
    }
    // The first word from iCloud, about anything, says that it has answered.
    let isAnswer = !cloudAnswered
    cloudAnswered = true
    firstAnswer?.cancel()
    firstAnswer = nil
    if isAnswer || change.touches(.prefix(Self.cloudPrefix)) { sync() }
  }
}
