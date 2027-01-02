//
//  DownloadsCenter.swift
//  Piratic
//
//  One place every screen asks about downloads: what is in flight (HLS `.movpkg` on
//  iPhone and iPad, mp4 everywhere else and as their fallback), what is on disk, and the
//  controls the Apple TV app's Activity window has — pause and continue one, pause all,
//  and Simultaneous Downloads (off: one at a time; on: as many as kino.pub's CDN takes,
//  `DownloadConcurrencyGate`; the rest wait their turn).
//
//  Before this the Downloads screen read only the mp4 manager, so a film downloaded as
//  HLS on an iPhone never showed up in it, and each caller picked an engine on its own.
//

import Foundation
import Combine
import KinoPubBackend
import PiraticKit
import PiraticUI
import PiraticLogging
import OSLog
#if os(macOS)
import IOKit.ps
#elseif canImport(UIKit)
import UIKit
#endif

/// Why the system is holding downloads back, as far as the device says: Low Power Mode,
/// heat or a low battery — the conditions under which a background session's tasks
/// wait (Sasha 2026-12-07, Яндекс Музыка's «Сможем скачивать музыку после отключения
/// режима энергосбережения»). The session itself never says why a task waits.
enum DownloadHoldReason: Equatable {
  case lowPowerMode
  case thermal
  case lowBattery
  /// Kinopub is playing on another of the viewer's devices, by its name (`PlayingDevices`).
  case watching(on: String)

  /// The line the Downloads UI shows.
  var message: String {
    switch self {
    case .lowPowerMode: "Downloads_Held_LowPower".localized
    case .thermal: "Downloads_Held_Thermal".localized
    case .lowBattery: "Downloads_Held_Battery".localized
    case .watching(let device): String(format: "Downloads_Held_Watching".localized, device)
    }
  }

  /// What the device is doing now that would hold background transfers, most telling
  /// first. Nil when nothing would.
  @MainActor
  static func current() -> DownloadHoldReason? {
    let info = ProcessInfo.processInfo
    if info.isLowPowerModeEnabled { return .lowPowerMode }
    if info.thermalState == .serious || info.thermalState == .critical { return .thermal }
    if let level = batteryLevel(), level <= 0.2 { return .lowBattery }
    return nil
  }

  /// The battery's charge, 0…1; nil without a battery (a desktop Mac, the simulator).
  @MainActor
  private static func batteryLevel() -> Double? {
#if os(macOS)
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for source in sources {
      guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
            description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
            let current = description[kIOPSCurrentCapacityKey] as? Int,
            let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
      return Double(current) / Double(max)
    }
    return nil
#elseif os(iOS) || os(visionOS)
    let device = UIDevice.current
    if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
    return device.batteryLevel >= 0 ? Double(device.batteryLevel) : nil
#else
    return nil
#endif
  }
}

/// Why a download failed, as far as the Downloads UI tells it.
enum DownloadFailureReason: String, Codable {
  /// Kinopub's CDN answered 403 or the like.
  case refused
  case offline
  case noSpace
  case other

  init(_ error: NSError?) {
    self = .other
    var current = error
    while let ns = current {
      if ns.domain == NSURLErrorDomain,
         [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost,
          NSURLErrorDataNotAllowed].contains(ns.code) {
        self = .offline
        return
      }
      if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorNoPermissionsToReadFile || ns.code == -12660 {
        self = .refused
        return
      }
      current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
    }
  }

  /// `NSURLErrorDomain -1102 ‹ CoreMediaErrorDomain -12660`: kept in the system log, or a refusal
  /// could not be told apart afterwards (two of Кинопаб's on 2026-12-25). No addresses.
  static func codes(of error: NSError?) -> String {
    var parts: [String] = []
    var current = error
    while let ns = current, parts.count < 6 {
      parts.append("\(ns.domain) \(ns.code)")
      current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return parts.isEmpty ? "no error" : parts.joined(separator: " ‹ ")
  }

  /// `source`: another source's name when the download is not Кинопаб's.
  func message(source: String?) -> String {
    switch self {
    case .refused: source.map { String(format: "SourceUnavailable_NoVideo".localized, $0) } ?? "Downloads_Failed_Refused".localized
    case .offline: "Downloads_Failed_Offline".localized
    case .noSpace: "Downloads_NoSpaceTitle".localized
    case .other: "Downloads_Failed_Other".localized
    }
  }

  /// Under a cover there is room for about 18 characters.
  func shortMessage(source: String?) -> String {
    switch self {
    case .refused where source == nil: "Downloads_Failed_Refused_Short".localized
    case .offline: message(source: source)
    case .noSpace, .refused, .other: "Downloads_Failed_Other_Short".localized
    }
  }
}

/// A download that ended in an error. It stays on the Downloads page until it is tried
/// again or taken off: one that failed used to vanish, and all that was left was a
/// notification about something never seen there (Sasha, 2026-12-23).
struct FailedDownload: Codable, Equatable {
  let meta: DownloadMeta
  let reason: DownloadFailureReason
  /// What the source itself said, when it said more than `reason` does.
  var note: String?

  var key: String { HLSDownloadKey.make(for: meta) }
}

/// A download that has not finished yet, whichever engine runs it.
struct DownloadActivity: Identifiable, Equatable {
  enum Engine: Equatable {
    /// `HLSAssetDownloadManager`, by its `HLSDownloadKey`.
    case stream(key: String)
    /// `DownloadManager` (mp4), by the file's URL.
    case file(URL)
  }

  enum Phase: Equatable {
    case downloading
    case paused
    /// Waiting for its turn (Simultaneous Downloads off).
    case queued
    /// The last attempt broke off; the next one is set (`retryAt`).
    case retrying
    /// The app was force quit and the system dropped the transfer: it can only start over.
    case interrupted
    /// Asked for; its links and playlist are being read.
    case preparing
    /// Ended in an error (`failure`).
    case failed
  }

  let id: String
  let engine: Engine
  let meta: DownloadMeta
  var progress: Double
  var phase: Phase
  /// Bytes so far and expected; 0 when the engine does not know (HLS knows neither total).
  var bytesWritten: Int64 = 0
  var totalBytes: Int64 = 0
  var speed: Double = 0
  var remaining: TimeInterval?
  var failure: DownloadFailureReason?
  var failureNote: String?
  var retryAt: Date?

  /// Why it failed, in words.
  var failureText: String { failureNote ?? (failure ?? .other).message(source: meta.sourceName) }
  var shortFailureText: String { (failure ?? .other).shortMessage(source: meta.sourceName) }

  /// Nothing of it is on its way: it can only start over.
  var needsRetry: Bool { phase == .interrupted || phase == .failed }

  var isActive: Bool { phase == .downloading || phase == .retrying }

  /// Takes one of the places of what runs at once. A wait of minutes or hours does not: the
  /// rest of the season goes on meanwhile.
  var holdsPlace: Bool {
    phase == .downloading || phase == .retrying && (retryAt?.timeIntervalSinceNow ?? 0) <= 120
  }
}

/// A download on disk, ready to play offline.
struct DownloadedTitle: Identifiable {
  enum Source {
    case stream(HLSDownloadedAsset)
    case file(DownloadedFileInfo<DownloadMeta>)
  }

  let id: String
  let meta: DownloadMeta
  let date: Date
  let source: Source

  var localURL: URL {
    switch source {
    case .stream(let asset): asset.localFileURL
    case .file(let info): info.localFileURL
    }
  }

  /// Bytes on disk: a `.movpkg` is a folder, an mp4 a file.
  nonisolated static func diskSize(at url: URL) -> Int64 {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
    if isDirectory.boolValue { return HLSDownloadsStore.directorySize(at: url) }
    let size = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize
    return Int64(size ?? 0)
  }

  /// `diskSize` of each, in order, read off the main thread (a `.movpkg` is hundreds of
  /// segment files).
  static func diskSizes(of urls: [URL]) async -> [Int64] {
    await Task.detached(priority: .utility) { urls.map(diskSize(at:)) }.value
  }
}

/// How many downloads there are, finished and in flight — the sidebar's «Загружено»
/// count, as «Подписки» has its own (Sasha, 2026-12-02). Its own object so the sidebar
/// redraws when the number changes, not on every progress tick of the center.
@MainActor
final class DownloadsBadge: ObservableObject {
  @Published private(set) var count = 0
  /// Bumps when a download starts, waits, fails, finishes or goes — not on progress. What the
  /// Downloads page redraws its list on; the rows read progress themselves.
  @Published private(set) var revision = 0
  private var signature: [String] = []

  func update(_ value: Int) {
    if value != count { count = value }
  }

  func update(signature value: [String]) {
    guard value != signature else { return }
    signature = value
    revision &+= 1
  }
}

@MainActor
final class DownloadsCenter: ObservableObject {

  @Published private(set) var activities: [DownloadActivity] = [] {
    didSet { publishCounts() }
  }
  @Published private(set) var downloaded: [DownloadedTitle] = [] {
    didSet { publishCounts() }
  }

  /// The sidebar's count and the cards' glyphs — both change only when a download
  /// starts, finishes or goes, so a progress tick republishes neither (the cards' progress
  /// rings read a separate value).
  private func publishCounts() {
    badge.update(activities.filter { $0.phase != .failed }.count + downloaded.count)
    badge.update(signature: activities.map { "a:\($0.id):\($0.phase)" } + downloaded.map { "d:\($0.id)" })
    let entry = { (meta: DownloadMeta) in
      MediaCardDownloadMarks.Entry(itemID: meta.id, season: meta.metadata.season, video: meta.metadata.video)
    }
    MediaCardDownloadMarks.shared.update(downloaded: downloaded.map { entry($0.meta) },
                                         downloading: activities.filter { $0.phase != .failed }.map { entry($0.meta) })
    // The cards' rings: only the few downloading cards read this, so a tick is cheap.
    MediaCardDownloadMarks.shared.update(progress: activities.map {
      (entry: entry($0.meta), progress: $0.needsRetry ? 0 : $0.progress)
    })
  }
  let badge = DownloadsBadge()

  /// The Activity window's checkbox, as the TV app has it; on by default, as there.
  @Published var simultaneous: Bool {
    didSet {
      guard simultaneous != oldValue else { return }
      UserDefaults.standard.set(simultaneous, forKey: Self.simultaneousKey)
      rebalance()
    }
  }

  static let simultaneousKey = "downloads.simultaneous"
  private static let queuedKey = "downloads.queued"
  private static let reservationsKey = "downloads.reservedBytes"
  private static let startedWatchedKey = "downloads.startedWatched"

  /// Downloads in flight (`DownloadsLibrary.key`) asked for when already watched: kept
  /// when unfinished downloads of watched episodes are cancelled
  /// (`DownloadsCleanup.cancelWatchedUnfinished`).
  private(set) var startedWatched: Set<String> {
    didSet {
      guard startedWatched != oldValue, !DownloadsReadOnly.isOn else { return }
      UserDefaults.standard.set(Array(startedWatched), forKey: Self.startedWatchedKey)
    }
  }

  /// Bytes each started download is expected to take (`HLSDownloadKey` → estimate), so a
  /// second season asked for while the first is still downloading is measured against
  /// what will be left, not what is free now. Kept across launches; dropped once the
  /// download is gone.
  private var reservations: [String: Reservation] {
    didSet {
      if !DownloadsReadOnly.isOn, let data = try? JSONEncoder().encode(reservations) {
        UserDefaults.standard.set(data, forKey: Self.reservationsKey)
      }
    }
  }

  private struct Reservation: Codable {
    let bytes: Int64
    let since: Date
  }

  /// How many may run with Simultaneous Downloads on: 2, halved by kino.pub's 429s and
  /// back one step per two quiet minutes (`DownloadConcurrencyGate`). A whole season
  /// asked at once used to start every episode together.
  private var gate = DownloadConcurrencyGate()
  /// Downloads that were waiting out a 429 at the last rebuild, so each 429 counts once.
  private var retryingIDs: Set<String> = []

  /// How many downloads run at once now.
  var runLimit: Int { simultaneous ? gate.limit : 1 }

  /// Downloads the viewer sent on although another device is playing; forgotten once it
  /// stops, so the next episode there holds them again.
  private var releasedWhileWatching: Set<String> = []

  /// Kinopub is playing on another device and this download waits for it. By hand too:
  /// it is the picture there that freezes (Sasha, 2026-12-23).
  /// Another source's download takes nothing from Кинопаб's picture and goes on.
  private func waitsForWatching(_ activity: DownloadActivity) -> Bool {
    PlayingDevices.shared.elsewhere != nil && activity.meta.source == nil
      && !releasedWhileWatching.contains(activity.id)
  }

  private func playingElsewhereChanged() {
    if PlayingDevices.shared.elsewhere == nil { releasedWhileWatching = [] }
    rebalance()
    updateHeldBack()
  }

  /// «Продолжить сейчас» in the note: everything waiting goes on despite the other device.
  func continueWhileWatching() {
    releasedWhileWatching.formUnion(activities.map(\.id))
    rebalance()
    updateHeldBack()
  }

  private var activeCount: Int { activities.filter(\.holdsPlace).count }

  /// Downloads waiting for a free slot (Simultaneous Downloads off, or the limit reached),
  /// in the order they wait.
  private var queued: [String] {
    didSet {
      guard !DownloadsReadOnly.isOn else { return }
      UserDefaults.standard.set(queued, forKey: Self.queuedKey)
    }
  }

  private let downloadManager: DownloadManager<DownloadMeta>
  private let hlsManager: HLSAssetDownloadManager
  private let hlsStore: HLSDownloadsStore
  private let filesDatabase: DownloadedFilesDatabase<DownloadMeta>
  private let library: MediaLibraryStore
  private var cancellables = Set<AnyCancellable>()
  private var downloadObservers: [URL: AnyCancellable] = [:]
  private let changes = PassthroughSubject<Void, Never>()

  init(downloadManager: DownloadManager<DownloadMeta>,
       hlsManager: HLSAssetDownloadManager,
       hlsStore: HLSDownloadsStore,
       filesDatabase: DownloadedFilesDatabase<DownloadMeta>,
       library: MediaLibraryStore) {
    self.downloadManager = downloadManager
    self.hlsManager = hlsManager
    self.hlsStore = hlsStore
    self.filesDatabase = filesDatabase
    self.library = library
    simultaneous = UserDefaults.standard.object(forKey: Self.simultaneousKey) as? Bool ?? true
    queued = UserDefaults.standard.stringArray(forKey: Self.queuedKey) ?? []
    startedWatched = Set(UserDefaults.standard.stringArray(forKey: Self.startedWatchedKey) ?? [])
    reservations = UserDefaults.standard.data(forKey: Self.reservationsKey)
      .flatMap { try? JSONDecoder().decode([String: Reservation].self, from: $0) } ?? [:]

    downloadManager.$activeDownloads
      .receive(on: DispatchQueue.main)
      .sink { [weak self] downloads in
        MainActor.assumeIsolated { self?.observe(downloads) }
      }
      .store(in: &cancellables)
    hlsManager.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        MainActor.assumeIsolated { self?.changes.send() }
      }
      .store(in: &cancellables)
    // Progress arrives many times a second per download; the lists redraw at most four.
    changes
      .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
      .sink { [weak self] in
        MainActor.assumeIsolated { self?.rebuild() }
      }
      .store(in: &cancellables)
    // Low Power Mode or heat coming and going changes what the Downloads UI says.
    for name in [Notification.Name.NSProcessInfoPowerStateDidChange,
                 ProcessInfo.thermalStateDidChangeNotification] {
      NotificationCenter.default.publisher(for: name)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
          MainActor.assumeIsolated { self?.updateHeldBack() }
        }
        .store(in: &cancellables)
    }
#if os(iOS) || os(visionOS)
    // Launched by the system for a download's events, with nobody at the screen.
    isAway = UIApplication.shared.applicationState == .background
    NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.leftForeground() } }
      .store(in: &cancellables)
    NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.returnedToForeground() } }
      .store(in: &cancellables)
#endif
    PlayingDevices.shared.onChange = { [weak self] in self?.playingElsewhereChanged() }
    rebuild()
    reloadDownloaded()
  }

  // MARK: - Held back

  /// Set while running downloads get no bytes and the device is in a state the system
  /// holds transfers in (`DownloadHoldReason`): the Downloads UI says they continue once
  /// that passes. Nil otherwise, and for the first seconds of any start.
  @Published private(set) var heldBack: DownloadHoldReason?

  /// When each running download was first seen with no bytes yet.
  private var stalledSince: [String: Date] = [:]
  private var heldBackCheck: Task<Void, Never>?
  private static let heldBackGrace: TimeInterval = 8

  private func updateHeldBack() {
    let now = Date()
    let stalled = activities.filter {
      $0.phase == .downloading && $0.speed <= 0 && $0.bytesWritten == 0 && $0.progress < 0.999
    }
    let ids = Set(stalled.map(\.id))
    stalledSince = stalledSince.filter { ids.contains($0.key) }
    for id in ids where stalledSince[id] == nil { stalledSince[id] = now }
    let waiting = stalledSince.values.contains { now.timeIntervalSince($0) >= Self.heldBackGrace }
    let watching = activities.contains { $0.phase == .queued && waitsForWatching($0) }
      ? PlayingDevices.shared.elsewhere.map { DownloadHoldReason.watching(on: $0.device) } : nil
    let reason = watching ?? (waiting ? DownloadHoldReason.current() : nil)
    if reason != heldBack { heldBack = reason }
    // Nothing changes while a download waits, so look again a little later.
    heldBackCheck?.cancel()
    if !ids.isEmpty {
      heldBackCheck = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(Self.heldBackGrace))
        guard !Task.isCancelled else { return }
        self?.updateHeldBack()
      }
    }
  }

  // MARK: - Reading

  /// Downloads running or waiting — what the Mac's sidebar button and the Activity
  /// window show.
  var hasActivity: Bool { !activities.isEmpty }

  var isAnyActive: Bool { activities.contains(where: \.isActive) }

  /// Something «Resume Downloads» would continue (an interrupted one needs Retry).
  var isAnyResumable: Bool { activities.contains { $0.phase == .paused || $0.phase == .queued } }

  /// One fraction for everything in flight, for a progress ring.
  var overallProgress: Double {
    let running = activities.filter { !$0.needsRetry }
    guard !running.isEmpty else { return 0 }
    return running.map(\.progress).reduce(0, +) / Double(running.count)
  }

  // MARK: - Space

  /// Bytes the downloads already started still have to write.
  var committedBytes: Int64 {
    var live: [String: DownloadActivity] = [:]
    for activity in activities where !activity.needsRetry {
      live[HLSDownloadKey.make(for: activity.meta)] = activity
    }
    var total: Int64 = 0
    for (key, activity) in live {
      let expected = activity.totalBytes > 0 ? activity.totalBytes : reservations[key]?.bytes ?? 0
      let written = activity.bytesWritten > 0
        ? activity.bytesWritten : Int64(Double(expected) * activity.progress)
      total += max(0, expected - written)
    }
    // Started a moment ago, not running yet.
    for (key, reservation) in reservations where live[key] == nil { total += reservation.bytes }
    return total
  }

  /// What new downloads may take: free space, less what running ones will still write
  /// and the headroom the system keeps — and, under Settings › Downloads › Limit, no more
  /// than what the limit leaves.
  var freeBytesForNewDownloads: Int64 {
    let disk = DownloadSpace.availableBytes() - DownloadSpace.headroom - committedBytes
    guard let limit = DownloadStorageLimit.bytes else { return disk }
    return min(disk, limit - downloadedBytes - committedBytes)
  }

  /// Bytes the finished downloads take on disk; counted again off the main thread
  /// whenever the list is read.
  @Published private(set) var downloadedBytes: Int64 = 0
  private var sizing: Task<Void, Never>?

  private func measureDownloaded() {
    sizing?.cancel()
    let urls = downloaded.map(\.localURL)
    sizing = Task { @MainActor [weak self] in
      let sizes = await DownloadedTitle.diskSizes(of: urls)
      guard !Task.isCancelled, let self else { return }
      let total = sizes.reduce(0, +)
      if total != self.downloadedBytes { self.downloadedBytes = total }
    }
  }

  /// True when `meta` is downloaded or already on its way, so it needs no new space.
  func isDownloadedOrActive(_ meta: DownloadMeta) -> Bool {
    let key = HLSDownloadKey.make(for: meta)
    return isLiveOrStarting(key: key)
      || activities.contains { $0.phase != .failed && HLSDownloadKey.make(for: $0.meta) == key }
      || downloaded.contains { HLSDownloadKey.make(for: $0.meta) == key }
  }

  /// True when one playable is on its way: being handed to an engine, or held by one.
  /// Asks the engines, not `activities`, which is rebuilt a quarter of a second later —
  /// a second start in that gap made a second copy («Раскопки» 1×06 twice, 2026-12-10).
  func isLiveOrStarting(itemID: Int, season: Int?, video: Int?) -> Bool {
    isLiveOrStarting(key: "\(itemID)|\(video.map(String.init) ?? "-")|\(season.map(String.init) ?? "-")")
  }

  /// Whether a menu's «Скачать» has nothing left to do: queued, on its way, paused or on the
  /// device (Sasha, 2027-01-01: it stood under «Пауза» of the same download). One that failed
  /// can be asked for again.
  func holds(itemID: Int, season: Int?, video: Int?) -> Bool {
    func matches(_ meta: DownloadMeta) -> Bool {
      Self.names(meta, itemID: itemID, season: season, video: video)
    }
    return starting.values.contains(where: matches)
      || waitingSources.contains { matches($0.meta) }
      || activities.contains { $0.phase != .failed && matches($0.meta) }
      || hlsManager.activeDownloads.contains { matches($0.meta) }
      || downloadManager.activeDownloads.values.contains { matches($0.metadata) }
      || downloaded.contains { matches($0.meta) }
  }

  /// Whether some of these episodes are not `holds`: «Скачать сезон» has something to take.
  func lacksSome(of episodes: [Episode], itemID: Int, season: Int) -> Bool {
    episodes.contains { !holds(itemID: itemID, season: season, video: $0.number) }
  }

  /// A film's card may not know its video's number: then any download of the film is it. An
  /// episode needs both numbers.
  static func names(_ meta: DownloadMeta, itemID: Int, season: Int?, video: Int?) -> Bool {
    guard meta.id == itemID, meta.metadata.season == season else { return false }
    return meta.metadata.video == video || season == nil && (video == nil || meta.metadata.video == nil)
  }

  /// By `HLSDownloadKey`.
  func isLiveOrStarting(key: String) -> Bool {
    starting[key] != nil
      || waitingSources.contains { $0.key == key }
      || hlsManager.activeDownloads.contains { HLSDownloadKey.make(for: $0.meta) == key }
      || downloadManager.activeDownloads.values.contains { HLSDownloadKey.make(for: $0.metadata) == key }
  }

  /// Playables handed to `start` whose engine has not taken them yet (links, sidecars).
  private var starting: [String: DownloadMeta] = [:]

  // MARK: - Failed

  private static let failedKey = "downloads.failed"

  private var failed: [FailedDownload] = UserDefaults.standard.data(forKey: DownloadsCenter.failedKey)
    .flatMap { try? JSONDecoder().decode([FailedDownload].self, from: $0) } ?? [] {
    didSet {
      guard failed != oldValue, !DownloadsReadOnly.isOn else { return }
      UserDefaults.standard.set(try? JSONEncoder().encode(failed), forKey: Self.failedKey)
    }
  }

  func noteFailure(of meta: DownloadMeta, reason: DownloadFailureReason, note: String? = nil) {
    // Its links are signed and stale by the time anyone retries: fresh ones are asked for.
    var meta = meta
    meta.files = []
    let entry = FailedDownload(meta: meta, reason: reason, note: note)
    failed = Array((failed.filter { $0.key != entry.key } + [entry]).suffix(50))
    // The space held for it is free again; no row changes after a failure to prune it later.
    reservations[entry.key] = nil
    changes.send()
  }

  private func retryFailed(_ activity: DownloadActivity) { startAgain(activity.meta) }

  /// A download known by its meta alone, from its source with fresh links.
  func startAgain(_ meta: DownloadMeta) {
    guard !DownloadsReadOnly.isOn else { return }
    let key = HLSDownloadKey.make(for: meta)
    guard starting[key] == nil else { return }
    if meta.source != nil {
      start(fromSource: [meta])
      return
    }
    starting[key] = meta
    changes.send()
    Task { @MainActor in
      let file = await MediaLinksResolver.shared.freshFile(
        for: meta, replacing: URL(fileURLWithPath: "/"), using: AppContext.shared.contentService)
      // Cancelled meanwhile.
      guard starting[key] != nil else { return }
      starting[key] = nil
      if let file {
        var ready = meta
        ready.files = [file]
        start(meta: ready, file: file)
      } else {
        noteFailure(of: meta, reason: DownloadNetwork.isOffline ? .offline : .other)
      }
    }
  }

  /// Reservations whose download is gone — finished, cancelled, failed. One not running
  /// yet keeps its place for a minute, while its links and playlist load.
  private func pruneReservations() {
    let live = Set(activities.map { HLSDownloadKey.make(for: $0.meta) })
    let stale = reservations.filter { key, reservation in
      !live.contains(key) && reservation.since.timeIntervalSinceNow < -60
    }
    guard !stale.isEmpty else { return }
    for key in stale.keys { reservations[key] = nil }
  }

  // MARK: - Starting

  /// Starts downloading `file` of a playable: offline HLS where the platform has it (all
  /// dubs and subtitles stay switchable), the mp4 otherwise or when HLS refuses. Waits its
  /// turn when Simultaneous Downloads is off and something is already downloading.
  /// Sidecar SRTs are fetched while online and rewritten onto `meta` before the transfer.
  /// `estimatedBytes` (from `DownloadSpace`) is held against free space until the
  /// download ends; the caller has checked it fits.
  /// The returned task ends once the transfer has been handed to its engine.
  @discardableResult
  func start(meta: DownloadMeta, file: FileInfo, estimatedBytes: Int64 = 0,
             origin: DownloadOrigin = .manual) -> Task<Void, Never> {
    guard FeatureFlags.downloadsEnabled, !DownloadsReadOnly.isOn else { return Task {} }
    let key = HLSDownloadKey.make(for: meta)
    // Already on its way (another button, Automatic Downloads, a notification's action):
    // one copy per playable.
    guard !isLiveOrStarting(key: key) else { return Task {} }
    let libraryKey = DownloadsLibrary.key(meta)
    let watched = DownloadWatched.keys(of: [meta]).contains(libraryKey)
    if origin == .manual {
      DownloadFailureNotices.clear(meta)
      AutomaticDownloadExclusions.shared.set(libraryKey, excluded: false)
      AutoContinueDownloads.forget(meta)
      NewEpisodesKeep.downloadedKeys.remove(libraryKey)
      if watched { startedWatched.insert(libraryKey) }
    } else {
      // Link and skip lookups may have taken seconds. Check again before handing off.
      guard !watched, !AutomaticDownloadExclusions.shared.keys.contains(libraryKey),
            origin == .continueWatching ? AutoContinueDownloads.isOn : AutoDownloads.shared.isOn(meta.id)
      else { return Task {} }
      startedWatched.remove(libraryKey)
      if origin == .continueWatching { AutoContinueDownloads.downloadedKeys.insert(libraryKey) }
      if origin == .newEpisodes { NewEpisodesKeep.downloadedKeys.insert(libraryKey) }
    }
    let cellular = CellularDownloadPolicy.allowsCellular(meta, origin: origin)
    starting[key] = meta
    failed.removeAll { $0.key == key }
    changes.send()
    if estimatedBytes > 0 {
      reservations[HLSDownloadKey.make(for: meta)] = Reservation(bytes: estimatedBytes, since: Date())
    }
    let waits = PlayingDevices.shared.elsewhere != nil || activeCount >= runLimit
    // Its pictures now, while the network is here (`DownloadArtworkKeeper`).
    DownloadArtworkKeeper.keep(meta)
    return Task { @MainActor in
      defer {
        starting[key] = nil
        changes.send()
      }
      let ready = await SubtitleSidecarStore.localize(meta)
      // Cancelled while its subtitles loaded.
      guard starting[key] != nil else { return }
      // The Mac too: its mp4 downloads never finished (kino.pub's CDN cuts each response
      // at ~60 s and answers deep resumes with 504 or nothing, «Раскопки» 2026-12-11),
      // while HLS segments are short requests that all finish.
#if os(iOS) || os(visionOS) || os(macOS)
      if let hls = URL(string: file.url.hls4), !file.url.hls4.isEmpty {
        // By hand the mp4 takes over if HLS refuses: no failure to report then.
        let result = await hlsManager.startDownload(meta: ready, hlsURL: hls, startPaused: waits,
                                                    reportsFailure: origin != .manual,
                                                    allowsCellular: cellular)
        switch result {
        case .started:
          if starting[key] == nil {
            hlsManager.cancelDownload(key: key)
          } else if waits {
            enqueue(key)
          }
        case .alreadyDownloading, .alreadyDownloaded:
          return
        case .failed(let reason):
          guard origin == .manual, starting[key] != nil else { return }
          Logger.app.error("[DOWNLOADS] HLS refused \(ready.notificationTitle): \(reason); trying the file")
          startFile(meta: ready, file: file, waits: waits)
        }
        return
      }
#endif
      startFile(meta: ready, file: file, waits: waits)
    }
  }

  // MARK: - Other sources

  /// One download from another source that waits for its turn. Its address is asked for when
  /// the turn comes: a server's stream lives only for minutes.
  private struct WaitingSource: Codable, Equatable {
    var meta: DownloadMeta
    var isPaused = false

    var key: String { HLSDownloadKey.make(for: meta) }
  }

  private static let waitingSourcesKey = "downloads.sources.waiting"
  private var waitingSources: [WaitingSource] = UserDefaults.standard.data(forKey: DownloadsCenter.waitingSourcesKey)
    .flatMap { try? JSONDecoder().decode([WaitingSource].self, from: $0) } ?? [] {
    didSet {
      guard waitingSources != oldValue, !DownloadsReadOnly.isOn else { return }
      UserDefaults.standard.set(try? JSONEncoder().encode(waitingSources), forKey: Self.waitingSourcesKey)
    }
  }
  /// Fresh addresses asked for after a stream broke, per download: two, then it has failed.
  private var sourceRestarts: [String: Int] = [:]
  private static let sourceRestartLimit = 2

  /// Lines up downloads of `meta.source`, whatever of them is not here or on its way yet.
  func start(fromSource metas: [DownloadMeta]) {
    guard FeatureFlags.downloadsEnabled, !DownloadsReadOnly.isOn else { return }
    for meta in metas where meta.source != nil {
      let key = HLSDownloadKey.make(for: meta)
      guard !isLiveOrStarting(key: key), !downloaded.contains(where: { HLSDownloadKey.make(for: $0.meta) == key }) else { continue }
      let libraryKey = DownloadsLibrary.key(meta)
      DownloadFailureNotices.clear(meta)
      AutomaticDownloadExclusions.shared.set(libraryKey, excluded: false)
      if DownloadWatched.keys(of: [meta]).contains(libraryKey) { startedWatched.insert(libraryKey) }
      sourceRestarts[key] = nil
      failed.removeAll { $0.key == key }
      waitingSources.append(WaitingSource(meta: meta))
      DownloadArtworkKeeper.keep(meta)
    }
    startWaitingSources()
    changes.send()
  }

  /// A stream of another source broke, or its address is gone after a relaunch: it starts over
  /// from a fresh one. False once that did not help.
  func restartSource(_ meta: DownloadMeta, reason: DownloadFailureReason? = nil) -> Bool {
    let key = HLSDownloadKey.make(for: meta)
    guard meta.source != nil, reason != .offline, sourceRestarts[key, default: 0] < Self.sourceRestartLimit else { return false }
    if reason != nil { sourceRestarts[key, default: 0] += 1 }
    if !waitingSources.contains(where: { $0.key == key }) { waitingSources.insert(WaitingSource(meta: meta), at: 0) }
    changes.send()
    return true
  }

  /// Asked of the engines: `activities` lags a quarter of a second behind them.
  private var runningNow: Int {
    hlsManager.activeDownloads.filter { !$0.isPaused }.count
      + downloadManager.activeDownloads.values.filter { $0.state == .inProgress }.count
      + starting.count
  }

  private func startWaitingSources() {
    guard !DownloadsReadOnly.isOn else { return }
    while runningNow < runLimit, let index = waitingSources.firstIndex(where: { !$0.isPaused }) {
      let next = waitingSources.remove(at: index)
      starting[next.key] = next.meta
      Task { @MainActor in
        await handOver(next.meta, key: next.key)
        changes.send()
      }
    }
  }

  /// Asks the source for the video and hands it to an engine.
  private func handOver(_ meta: DownloadMeta, key: String) async {
    // Embedded subtitles join a server's stream; one that broke is asked for without them.
    let link: SourceDownloads.Link
    switch await SourceDownloads.shared.link(for: meta, withSubtitles: sourceRestarts[key, default: 0] == 0) {
    case .success(let found): link = found
    case .failure(let failure):
      guard starting.removeValue(forKey: key) != nil else { return }
      fail(meta, failure.reason, note: failure.text)
      return
    }
    guard starting[key] != nil else { return }
    let free = await DownloadStorageLimit.makeRoom(for: link.bytes, center: self)
    var ready = link.meta
    ready.files = []
    let localized = await SubtitleSidecarStore.localize(ready)
    // What did not load would be left as an address with the server's key in it.
    ready.subtitles = localized.subtitles.filter { $0.url.hasPrefix("file:") }
    // Cancelled meanwhile.
    guard starting[key] != nil else { return }
    defer { starting[key] = nil }
    guard link.bytes <= free else { return fail(meta, .noSpace) }
    if link.bytes > 0 { reservations[key] = Reservation(bytes: link.bytes, since: Date()) }
    guard link.isHLS else {
      guard downloadManager.activeDownloads[link.url] == nil else { return }
      _ = downloadManager.startDownload(url: link.url, withMetadata: ready)
      return
    }
    let result = await hlsManager.startDownload(
      meta: ready, hlsURL: link.url, reportsFailure: false,
      allowsCellular: CellularDownloadPolicy.allowsCellular(ready, origin: .manual),
      headers: link.headers, maxSize: link.maxSize)
    if starting[key] == nil { return hlsManager.cancelDownload(key: key) }
    if case .failed = result, !restartSource(meta, reason: .other) { fail(meta, .other) }
  }

  private func fail(_ meta: DownloadMeta, _ reason: DownloadFailureReason, note: String? = nil) {
    noteFailure(of: meta, reason: DownloadNetwork.isOffline ? .offline : reason, note: DownloadNetwork.isOffline ? nil : note)
    AppContext.shared.seasonDownloadManager.handleFailed(meta: meta)
  }

#if os(macOS)
  /// mp4 downloads the Mac started before it downloaded HLS: they never finished (the
  /// CDN cuts every response at ~60 s and answers deep resumes with 504 or an empty
  /// body), so each starts over as HLS from a fresh copy of its file's links (`resolve`).
  /// One whose file kino.pub no longer gives is left as it is.
  func moveFileDownloadsToStreams(resolve: @MainActor (URL, DownloadMeta) async -> FileInfo?) async {
    let files = downloadManager.activeDownloads.values.sorted { $0.metadata.notificationTitle < $1.metadata.notificationTitle }
    for download in files where download.metadata.source == nil {
      let url = download.url
      guard let file = await resolve(url, download.metadata), let hls = URL(string: file.url.hls4),
            !file.url.hls4.isEmpty, downloadManager.activeDownloads[url] === download else { continue }
      var meta = download.metadata
      meta.files = [file]
      let ready = await SubtitleSidecarStore.localize(meta)
      let waits = PlayingDevices.shared.elsewhere != nil || activeCount >= runLimit
      // The stream first, the file dropped only once it has started. Dropping it first
      // lost the download whenever HLS refused, or — by hand — brought it back as an
      // mp4 with «Не удалось загрузить» posted, at every launch («Раскопки» 1×10,
      // 2026-12-13). A refusal now leaves the mp4 as it is, quietly.
      let result = await hlsManager.startDownload(meta: ready, hlsURL: hls, startPaused: waits,
                                                  reportsFailure: false)
      guard downloadManager.activeDownloads[url] === download else { continue }
      switch result {
      case .started, .alreadyDownloading, .alreadyDownloaded:
        Logger.app.info("[DOWNLOADS] \(ready.notificationTitle): mp4 → HLS (\(String(describing: result)))")
        queued.removeAll { $0 == url.absoluteString }
        downloadManager.removeDownload(for: url)
        if result == .started, waits { enqueue(HLSDownloadKey.make(for: ready)) }
      case .failed(let reason):
        Logger.app.error("[DOWNLOADS] \(ready.notificationTitle): HLS refused (\(reason)), the mp4 stays")
      }
    }
  }
#endif

  private func startFile(meta: DownloadMeta, file: FileInfo, waits: Bool) {
    guard let url = URL(string: file.url.http), !file.url.http.isEmpty else {
      Logger.app.error("[DOWNLOADS] no link to download \(meta.notificationTitle)")
      noteFailure(of: meta, reason: .other)
      return
    }
    guard downloadManager.activeDownloads[url] == nil else { return }
    let key = HLSDownloadKey.make(for: meta)
    guard !downloadManager.activeDownloads.values.contains(where: { HLSDownloadKey.make(for: $0.metadata) == key }) else {
      return
    }
    let download = downloadManager.startDownload(url: url, withMetadata: meta)
    if waits {
      download.pause()
      enqueue(url.absoluteString)
    }
  }

  private func enqueue(_ id: String) {
    if !queued.contains(id) { queued.append(id) }
    // Nobody is here to start it when its turn comes.
    if isAway { handQueueToSystem() }
    changes.send()
  }

  // MARK: - Controls

  func pause(_ activity: DownloadActivity) {
    queued.removeAll { $0 == activity.id }
    switch activity.engine {
    case .stream(let key): hlsManager.pauseDownload(key: key)
    case .file(let url): downloadManager.activeDownloads[url]?.pause()
    }
    changes.send()
  }

  /// Continues a paused download — or lines it up next, when only one may run at a time.
  func resume(_ activity: DownloadActivity) {
    DownloadFailureNotices.clear(activity.meta)
    if PlayingDevices.shared.elsewhere != nil { releasedWhileWatching.insert(activity.id) }
    if activity.phase == .preparing { return }
    if activity.needsRetry {
      retry(activity)
      return
    }
    if let index = waitingSources.firstIndex(where: { $0.key == activity.id }) {
      // Next in line.
      var next = waitingSources.remove(at: index)
      next.isPaused = false
      waitingSources.insert(next, at: 0)
      startWaitingSources()
      changes.send()
      return
    }
    if activities.filter({ $0.holdsPlace && $0.id != activity.id }).count >= runLimit {
      queued.removeAll { $0 == activity.id }
      queued.insert(activity.id, at: 0)
      changes.send()
      return
    }
    queued.removeAll { $0 == activity.id }
    resumeNow(activity)
  }

  private func resumeNow(_ activity: DownloadActivity) {
    switch activity.engine {
    case .stream(let key): hlsManager.resumeDownload(key: key)
    case .file(let url): downloadManager.activeDownloads[url]?.resume()
    }
    changes.send()
  }

  /// Stops a download and throws away what it fetched.
  func cancel(_ activity: DownloadActivity, byUser: Bool = true) {
    guard !DownloadsReadOnly.isOn else { return }
    if byUser { AutomaticDownloadExclusions.shared.set(DownloadsLibrary.key(activity.meta), excluded: true) }
    queued.removeAll { $0 == activity.id }
    AutoContinueDownloads.forget(activity.meta)
    let key = HLSDownloadKey.make(for: activity.meta)
    let wasWaiting = waitingSources.contains { $0.key == key }
    waitingSources.removeAll { $0.key == key }
    starting[key] = nil
    failed.removeAll { $0.key == key }
    if wasWaiting || activity.phase == .failed || activity.phase == .preparing {
      changes.send()
      return
    }
    switch activity.engine {
    case .stream(let key):
      if activity.phase == .interrupted {
        hlsManager.dismissInterrupted(key)
      } else {
        hlsManager.cancelDownload(key: key)
      }
    case .file(let url):
      downloadManager.removeDownload(for: url)
    }
    changes.send()
  }

  func retry(_ activity: DownloadActivity) {
    if activity.phase == .failed {
      retryFailed(activity)
      return
    }
    guard case .stream(let key) = activity.engine else { return }
    hlsManager.retryInterrupted(key)
  }

  /// «Pause Downloads»: everything stops where it is.
  func pauseAll() {
    queued = []
    for index in waitingSources.indices { waitingSources[index].isPaused = true }
    hlsManager.pauseAll()
    downloadManager.pauseAll()
    changes.send()
  }

  /// «Resume Downloads»: everything paused lines up and continues as slots free.
  func resumeAll() {
    if PlayingDevices.shared.elsewhere != nil { releasedWhileWatching.formUnion(activities.map(\.id)) }
    for index in waitingSources.indices { waitingSources[index].isPaused = false }
    let waiting = Set(waitingSources.map(\.key))
    for activity in activities where activity.phase == .paused || activity.phase == .queued {
      if waiting.contains(activity.id) { continue }
      if !queued.contains(activity.id) { queued.append(activity.id) }
    }
    rebalance()
    changes.send()
  }

  /// The download in flight for one playable (`season` nil for a film's video).
  func activity(itemID: Int, season: Int?, video: Int?) -> DownloadActivity? {
    activities.first {
      $0.meta.id == itemID && $0.meta.metadata.season == season && $0.meta.metadata.video == video
    }
  }

  /// The finished download of one playable.
  func downloadedTitle(itemID: Int, season: Int?, video: Int?) -> DownloadedTitle? {
    downloaded.first {
      $0.meta.id == itemID && $0.meta.metadata.season == season && $0.meta.metadata.video == video
    }
  }

  /// The finished download of a film or an episode (official numbering) from one source.
  func downloadedTitle(itemID: Int, sourceID: String, season: Int?, episode: Int?) -> DownloadedTitle? {
    downloaded.first {
      $0.meta.id == itemID && $0.meta.source?.id == sourceID
        && $0.meta.source?.season == season && $0.meta.source?.episode == episode
    }
  }

  /// Every download, finished or not — the Downloads menu's «Удалить все загрузки».
  func deleteAll() {
    for activity in activities { cancel(activity) }
    for title in downloaded { remove(title) }
    reloadDownloaded()
  }

  /// Several finished downloads at once, one reload at the end.
  func delete(_ titles: [DownloadedTitle], byUser: Bool = true) {
    guard !titles.isEmpty else { return }
    for title in titles { remove(title, byUser: byUser) }
    reloadDownloaded()
  }

  // MARK: - On disk

  func reloadDownloaded() {
#if DEBUG
    // `-PIRATICDownloadsFixture YES`: the page filled from Home's cached cards, for
    // screenshots in a simulator that cannot download HLS. After launch, so the
    // context the fixture reads is built.
    if DownloadsFixture.isOn {
      Task { @MainActor in
        let fixture = DownloadsFixture.make()
        self.downloaded = fixture.downloaded
        self.activities = fixture.activities
      }
      return
    }
#endif
    var titles: [DownloadedTitle] = []
    for asset in hlsStore.readData() where asset.fileExists {
      titles.append(DownloadedTitle(id: "hls:" + asset.relativePath, meta: asset.meta,
                                    date: asset.downloadDate, source: .stream(asset)))
    }
    for info in filesDatabase.readData() ?? []
    where FileManager.default.fileExists(atPath: info.localFileURL.path) {
      titles.append(DownloadedTitle(id: "file:" + info.originalURL.absoluteString, meta: info.metadata,
                                    date: info.downloadDate, source: .file(info)))
    }
    downloaded = titles.sorted { $0.date > $1.date }
    measureDownloaded()
    // On the next turn: the first reload runs inside `AppContext.shared`'s own
    // initializer, and the keeper reads the context (a dispatch_once re-entered).
    let metas = downloaded.map(\.meta) + activities.map(\.meta)
    Task { @MainActor in DownloadArtworkKeeper.sync(metas) }
    // The path monitor starts here, so it has an answer by the time a download ends.
    _ = DownloadNetwork.isOffline
  }

  func delete(_ title: DownloadedTitle) {
    remove(title)
    reloadDownloaded()
  }

  private func remove(_ title: DownloadedTitle, byUser: Bool = true) {
    guard !DownloadsReadOnly.isOn else { return }
    if byUser { AutomaticDownloadExclusions.shared.set(DownloadsLibrary.key(title.meta), excluded: true) }
    // Gone, so no longer Automatic Downloads': the same episode downloaded again by
    // hand is the viewer's, not swept once watched.
    AutoContinueDownloads.forget(title.meta)
    NewEpisodesKeep.downloadedKeys.remove(DownloadsLibrary.key(title.meta))
    switch title.source {
    case .stream(let asset): hlsStore.remove(asset)
    case .file(let info): filesDatabase.remove(fileInfo: info)
    }
    library.deleteDownload(itemId: title.meta.id, video: title.meta.metadata.video,
                           season: title.meta.metadata.season)
  }

  // MARK: - Building the list

  private func observe(_ downloads: [URL: Download<DownloadMeta>]) {
    downloadObservers = downloadObservers.filter { downloads[$0.key] != nil }
    for (url, download) in downloads where downloadObservers[url] == nil {
      downloadObservers[url] = download.objectWillChange
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
          MainActor.assumeIsolated { self?.changes.send() }
        }
    }
    changes.send()
  }

  private func rebuild() {
#if DEBUG
    if DownloadsFixture.isOn { return }
#endif
    removeDuplicateFiles()
    var rows: [DownloadActivity] = []
    for hls in hlsManager.activeDownloads {
      let phase: DownloadActivity.Phase =
        hls.isPaused ? (queued.contains(hls.id) ? .queued : .paused)
        : hls.isWaitingToRetry ? .retrying
        : .downloading
      rows.append(DownloadActivity(id: hls.id, engine: .stream(key: hls.id), meta: hls.meta,
                                   progress: Double(hls.progress), phase: phase,
                                   speed: hls.speed, remaining: hls.remaining,
                                   retryAt: hls.isWaitingToRetry ? hls.retryAt : nil))
    }
    for lost in hlsManager.interrupted {
      rows.append(DownloadActivity(id: lost.id, engine: .stream(key: lost.id), meta: lost.meta,
                                   progress: 0, phase: .interrupted))
    }
    for download in downloadManager.activeDownloads.values.sorted(by: { $0.url.absoluteString < $1.url.absoluteString }) {
      let id = download.url.absoluteString
      let phase: DownloadActivity.Phase = switch download.state {
      case .inProgress: .downloading
      case .paused: queued.contains(id) ? .queued : .paused
      case .queued, .notStarted: .queued
      }
      rows.append(DownloadActivity(id: id, engine: .file(download.url), meta: download.metadata,
                                   progress: Double(download.progress), phase: phase,
                                   bytesWritten: download.bytesWritten, totalBytes: download.totalBytes,
                                   speed: download.speed, remaining: download.remainingTime))
    }
    // Asked for a moment ago, and what ended in an error: neither is with an engine.
    var listed = Set(rows.map { HLSDownloadKey.make(for: $0.meta) })
    for (key, meta) in starting where listed.insert(key).inserted {
      rows.append(DownloadActivity(id: key, engine: .stream(key: key), meta: meta, progress: 0, phase: .preparing))
    }
    for waiting in waitingSources where listed.insert(waiting.key).inserted {
      rows.append(DownloadActivity(id: waiting.key, engine: .stream(key: waiting.key), meta: waiting.meta, progress: 0,
                                   phase: waiting.isPaused ? .paused : .queued))
    }
    let finished = Set(downloaded.map { HLSDownloadKey.make(for: $0.meta) })
    for entry in failed where !finished.contains(entry.key) && listed.insert(entry.key).inserted {
      rows.append(DownloadActivity(id: "failed:" + entry.key, engine: .stream(key: entry.key), meta: entry.meta,
                                   progress: 0, phase: .failed, failure: entry.reason, failureNote: entry.note))
    }
    // Waiting ones in the order they wait, after whatever runs.
    let order = Dictionary(queued.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    // Episodes by number, not by text: «S1E10» sorted before «S1E2» (Sasha 2026-12-07).
    rows.sort { lhs, rhs in
      let l = (order[lhs.id] ?? -1, lhs.meta.recordedTitle, lhs.meta.metadata.season ?? 0, lhs.meta.metadata.video ?? 0)
      let r = (order[rhs.id] ?? -1, rhs.meta.recordedTitle, rhs.meta.metadata.season ?? 0, rhs.meta.metadata.video ?? 0)
      return l < r
    }
    // Each download newly waiting out a 429 narrows how many run at once.
    let retrying = Set(hlsManager.activeDownloads.filter(\.isRateLimited).map(\.id))
    for id in retrying.subtracting(retryingIDs) {
      gate.penalize()
      Logger.app.info("[DOWNLOADS] 429 for \(id): \(self.gate.limit) at once now")
    }
    retryingIDs = retrying
    let finishedSomething = rows.count < activities.count
    if rows != activities { activities = rows }
    // Forget waiting ids whose download is gone (finished, cancelled elsewhere).
    // Not before the last run's downloads are listed: the whole queue used to be forgotten at
    // every launch, and what had waited its turn stood paused until pressed.
    let live = Set(rows.map(\.id))
    if hlsManager.isRestored, queued.contains(where: { !live.contains($0) }) { queued.removeAll { !live.contains($0) } }
    // Gone (finished, cancelled): no longer kept from the watched sweep. Not while one is
    // still being handed over, which is in no list yet.
    if starting.isEmpty {
      let inFlight = Set(rows.map { DownloadsLibrary.key($0.meta) })
      if !startedWatched.isSubset(of: inFlight) { startedWatched.formIntersection(inFlight) }
    }
    if finishedSomething { reloadDownloaded() }
    pruneReservations()
    rebalance()
    updateHeldBack()
  }

  /// Two mp4 downloads of one playable — each start fetched fresh signed links, so the
  /// URL, the manager's key, differed (2026-12-10). The furthest along stays.
  private func removeDuplicateFiles() {
    let byKey = Dictionary(grouping: downloadManager.activeDownloads.values) { HLSDownloadKey.make(for: $0.metadata) }
    for (key, copies) in byKey where copies.count > 1 {
      let keep = copies.max { lhs, rhs in
        (lhs.progress, lhs.state == .inProgress ? 1 : 0) < (rhs.progress, rhs.state == .inProgress ? 1 : 0)
      }
      for copy in copies where copy !== keep {
        Logger.app.info("[DOWNLOADS] duplicate of \(key) dropped")
        queued.removeAll { $0 == copy.url.absoluteString }
        downloadManager.removeDownload(for: copy.url)
      }
    }
  }

  /// At most `runLimit` run (one with Simultaneous Downloads off); the rest wait, and
  /// each that ends lets the next start — also in the background, where a finished task
  /// wakes the app. One waiting out a 429 keeps its slot and is never paused here.
  private func rebalance() {
    if gate.recover() { Logger.app.info("[DOWNLOADS] no 429 lately: \(self.gate.limit) at once now") }
    startWaitingSources()
    let limit = runLimit
    // Back in the order they ran, ahead of the ones that were already waiting.
    let held = activities.filter { $0.phase == .downloading && waitsForWatching($0) }
    if !held.isEmpty {
      Logger.app.info("[DOWNLOADS] \(held.count) waiting for another device")
      for download in held.reversed() { pauseForItsTurn(download) }
      changes.send()
      return
    }
    let running = activities.filter(\.holdsPlace)
    if running.count > limit {
      // The system has the queue, and runs it in turn.
      guard !isAway else { return }
      let retrying = running.filter { $0.phase == .retrying }
      // What has got furthest stays.
      let extras = running.filter { $0.phase == .downloading }.sorted { $0.progress > $1.progress }.dropFirst(max(0, limit - retrying.count))
      guard !extras.isEmpty else { return }
      for extra in extras.reversed() { pauseForItsTurn(extra) }
      changes.send()
    } else if running.count < limit {
      let waiting = queued.compactMap { id in activities.first { $0.id == id } }
      for activity in waiting.filter({ !waitsForWatching($0) }).prefix(limit - running.count) {
        queued.removeAll { $0 == activity.id }
        resumeNow(activity)
      }
    }
  }

  // MARK: - While the app is away

  /// The app is off the screen (iPhone, iPad): the system runs the queue, this does not.
  private var isAway = false

  /// Everything that waits for its turn is handed to the system, which begins it without the
  /// app. What the viewer paused, or what waits for another device, stays.
  func leftForeground() {
    guard !DownloadsReadOnly.isOn, !isAway else { return }
    rebuild()
    isAway = true
    handQueueToSystem()
    changes.send()
  }

  private func handQueueToSystem() {
    // Asked of the engine: `activities` does not have one started a moment ago.
    let waiting = queued.filter { id in
      hlsManager.activeDownloads.contains {
        $0.id == id && $0.isPaused && $0.meta.source == nil
          && (PlayingDevices.shared.elsewhere == nil || releasedWhileWatching.contains(id))
      }
    }
    hlsManager.release(waiting)
    let released = Set(hlsManager.activeDownloads.filter { !$0.isPaused }.map(\.id))
    queued.removeAll { released.contains($0) }
  }

  func returnedToForeground() {
    guard isAway else { return }
    isAway = false
    changes.send()
  }

  /// A download between two attempts: the next one now.
  func retryNow(_ activity: DownloadActivity) {
    guard case .stream(let key) = activity.engine else { return }
    DownloadFailureNotices.clear(activity.meta)
    hlsManager.retryNow(key: key)
    changes.send()
  }

  private func pauseForItsTurn(_ activity: DownloadActivity) {
    switch activity.engine {
    case .stream(let key): hlsManager.pauseDownload(key: key)
    case .file(let url): downloadManager.activeDownloads[url]?.pause()
    }
    if !queued.contains(activity.id) { queued.insert(activity.id, at: 0) }
  }
}

#if DEBUG
/// `-PIRATICUnfinishedDownloads YES`: a launch that finds two paused downloads from last
/// time, in a file of its own. Simulators only: the list also tidies the kept queue, which
/// on a Mac or a phone is the viewer's own. They are listed while `AppContext.shared` is being built,
/// which `DownloadsFixture` (after launch) never exercises.
@MainActor
enum UnfinishedDownloadsFixture {
  static var database: DownloadsControlDatabase<DownloadMeta>? {
#if targetEnvironment(simulator)
    guard UserDefaults.standard.bool(forKey: "PIRATICUnfinishedDownloads") else { return nil }
    let database = DownloadsControlDatabase<DownloadMeta>(fileSaver: TemporaryFiles())
    database.writeData([(128098, "Купертино"), (129352, "Раскопки")].compactMap { id, title in
      URL(string: "https://example.invalid/\(id).mp4").map {
        DownloadControlInfo(originalURL: $0, resumeData: nil, progress: 0.4,
                            metadata: DownloadMeta(id: id, files: [], originalTitle: title, localizedTitle: title,
                                                   imageUrl: "",
                                                   metadata: WatchingMetadata(id: id, video: 1, season: 1)),
                            isPaused: true)
      }
    })
    return database
#else
    return nil
#endif
  }

  private struct TemporaryFiles: FileSaving {
    func saveFile(from sourceURL: URL, to destinationURL: URL) throws {}
    func removeFile(at sourceURL: URL) throws {}
    func getDocumentsDirectoryURL(forFilename filename: String) -> URL {
      FileManager.default.temporaryDirectory.appendingPathComponent("unfinished-" + filename)
    }
  }
}

/// Fake downloads made of real titles from Home's cache, so their pictures load.
@MainActor
enum DownloadsFixture {
  static var isOn: Bool { UserDefaults.standard.bool(forKey: "PIRATICDownloadsFixture") }

  /// The first set made, kept: rebuilt on each reload it followed Home's cache as it
  /// changed, and the cards on screen no longer matched the page (simulator).
  private static var made: (downloaded: [DownloadedTitle], activities: [DownloadActivity])?

  static func make() -> (downloaded: [DownloadedTitle], activities: [DownloadActivity]) {
    if let made { return made }
    let result = build()
    if !result.downloaded.isEmpty { made = result }
    return result
  }

  static func offers(for meta: DownloadMeta) -> [String] {
    meta.metadata.video == 4 ? [TVSource.Kind.plex.rawValue] : [TVSource.Kind.plex.rawValue, "soap4me"]
  }

  /// The first series' id: its S1E1 reads watched and S1E2 half-way (`watchState`).
  private static var firstSeries: Int?

  /// Fixture viewing for the rows' still: S1E1 watched, S1E2 at 40 %.
  static func watchState(of meta: DownloadMeta) -> DownloadWatched.State? {
    guard isOn, meta.id == firstSeries, meta.metadata.season == 1 else { return nil }
    switch meta.metadata.video {
    case 1: return .init(progress: nil, isWatched: true)
    case 2: return .init(progress: 0.4, isWatched: false)
    default: return nil
    }
  }

  private static let knownTitles: [MediaCard] = [
    MediaCard(id: 128098, posterURL: "", title: "Купертино", itemID: 128098, isSeries: true),
    MediaCard(id: 129352, posterURL: "", title: "Раскопки", itemID: 129352, isSeries: true),
    MediaCard(id: 129553, posterURL: "", title: "Перезапуск", itemID: 129553, isSeries: true),
    MediaCard(id: 129589, posterURL: "", title: "Перезапуск (2016)", itemID: 129589, isSeries: false)
  ]

  private static func build() -> (downloaded: [DownloadedTitle], activities: [DownloadActivity]) {
    // A simulator without Kinopub has no Home cache: two known series and a film by id,
    // their pictures from the worker's routes as on every page.
    let cached = AppContext.shared.contentStore.allCards
    let cards = cached.isEmpty ? Self.knownTitles : cached
    var seen = Set<Int>()
    let unique = cards.filter { seen.insert($0.itemID).inserted && $0.itemID > 0 }
    let series = Array(unique.filter(\.isSeries).prefix(3))
    let films = Array(unique.filter { !$0.isSeries }.prefix(2))
    var downloaded: [DownloadedTitle] = []
    var activities: [DownloadActivity] = []
    var date = Date().addingTimeInterval(-3600)
    func meta(_ card: MediaCard, season: Int?, episode: Int?) -> DownloadMeta {
      DownloadMeta(id: card.itemID, files: [], originalTitle: card.title, localizedTitle: card.title,
                   imageUrl: card.posterURL,
                   metadata: WatchingMetadata(id: card.itemID, video: episode ?? 1, season: season),
                   quality: "1080p", episode: season.map { "S\($0)E\(episode ?? 1)" })
        .described(posterUrl: card.posterURL, stillUrl: nil,
                   episodeTitle: season.map { _ in "Серия \(episode ?? 1)" },
                   durationSeconds: season == nil ? 6_360 : 2_400, year: card.year)
    }
    func title(_ meta: DownloadMeta) -> DownloadedTitle? {
      let json: [String: Any] = [
        "originalURL": "https://example.invalid/\(meta.id)-\(meta.metadata.season ?? 0)-\(meta.metadata.video ?? 0).mp4",
        "localFilename": "fixture-\(meta.id)-\(meta.metadata.video ?? 0).mp4",
        "downloadDate": date.timeIntervalSinceReferenceDate,
        "metadata": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(meta))) ?? [:]
      ]
      date = date.addingTimeInterval(-5400)
      guard let data = try? JSONSerialization.data(withJSONObject: json),
            let info = try? JSONDecoder().decode(DownloadedFileInfo<DownloadMeta>.self, from: data) else { return nil }
      return DownloadedTitle(id: "file:\(info.originalURL.absoluteString)", meta: meta,
                             date: info.downloadDate, source: .file(info))
    }
    for (index, card) in series.enumerated() {
      let episodes = index == 0 ? [(1, 1), (1, 2), (2, 1), (2, 2)] : [(1, index + 1)]
      if index == 0 { firstSeries = card.itemID }
      for (season, episode) in episodes {
        if let made = title(meta(card, season: season, episode: episode)) { downloaded.append(made) }
      }
      if index == 0 {
        let going = meta(card, season: 2, episode: 3)
        activities.append(DownloadActivity(id: "fixture-active", engine: .file(URL(string: "https://example.invalid/a.mp4")!),
                                           meta: going, progress: 0.42, phase: .downloading,
                                           bytesWritten: 420_000_000, totalBytes: 1_000_000_000, speed: 0,
                                           remaining: 300))
        for episode in [4, 5] {
          var refused = meta(card, season: 2, episode: episode)
          refused.quality = "1740p"
          activities.append(DownloadActivity(id: "fixture-refused-\(episode)", engine: .stream(key: "fixture"), meta: refused, progress: 0,
                                             phase: .failed, failure: .refused))
        }
      }
    }
    // One episode alone and a film, beside the series with several.
    if series.count > 1 {
      activities.append(DownloadActivity(id: "fixture-alone", engine: .stream(key: "fixture"),
                                         meta: meta(series[1], season: 1, episode: 9), progress: 0.36, phase: .paused))
    }
    if let film = films.first {
      activities.append(DownloadActivity(id: "fixture-film", engine: .stream(key: "fixture"),
                                         meta: meta(film, season: nil, episode: nil), progress: 0, phase: .queued))
    }
    for card in films {
      if let made = title(meta(card, season: nil, episode: nil)) { downloaded.append(made) }
    }
    return (downloaded, activities)
  }
}
#endif
