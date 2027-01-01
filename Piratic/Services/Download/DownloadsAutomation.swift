//
//  DownloadsAutomation.swift
//  Piratic
//
//  The two things the Downloads page's tips turn on (Sasha, 2026-12-03: «типсы на
//  автоматические загрузки» and «тип на удаление загрузок»), each a real setting with
//  its switch in Settings › Storage too:
//
//  - Automatic Downloads, as the TV app has it: the next two episodes of each series in
//    Continue Watching download by themselves, and go once watched.
//  - Remove Watched Downloads, as Podcasts' «Удаление старых загрузок»: a download that
//    has been watched is deleted.
//
//  Deleting never touches what is playing: the sweep skips the title on screen and
//  runs again once the player closes, when the Downloads page opens or the app comes back.
//

import Combine
import Foundation
import KinoPubBackend
import PiraticKit
import PiraticMedia
import PiraticLogging
import PiraticUI
import OSLog
import Network
import CoreGraphics
#if os(macOS)
import AppKit
#endif

/// An explicit cancellation or a terminal error ends automation for this episode.
/// Starting it by hand opts it back in. Only playable keys are persisted.
@MainActor
struct AutomaticDownloadExclusions {
  static let shared = AutomaticDownloadExclusions(defaults: .standard)
  let defaults: UserDefaults
  private let storageKey = "downloads.automatic.excluded"

  var keys: Set<String> { Set(defaults.stringArray(forKey: storageKey) ?? []) }

  func set(_ key: String, excluded: Bool) {
    var updated = keys
    guard updated.contains(key) != excluded else { return }
    if excluded { updated.insert(key) } else { updated.remove(key) }
    defaults.set(Array(updated), forKey: storageKey)
  }

  func clear() { defaults.removeObject(forKey: storageKey) }
}

/// «Не удалось загрузить» once per download (Sasha 2026-12-13: «Раскопки» 1×10 posted it
/// at every launch, as each launch tried again). Told again only after it has finished,
/// or once the viewer starts, continues or retries it by hand. By `HLSDownloadKey`,
/// either engine.
@MainActor
enum DownloadFailureNotices {
  private static let storageKey = "downloads.failureNotified"

  private static var keys: Set<String> {
    get { Set(UserDefaults.standard.stringArray(forKey: storageKey) ?? []) }
    set { UserDefaults.standard.set(Array(newValue), forKey: storageKey) }
  }

  /// True the first time `meta` fails since it was last cleared.
  static func shouldNotify(_ meta: DownloadMeta) -> Bool {
    var current = keys
    guard current.insert(HLSDownloadKey.make(for: meta)).inserted else { return false }
    keys = current
    return true
  }

  static func clear(_ meta: DownloadMeta) {
    var current = keys
    guard current.remove(HLSDownloadKey.make(for: meta)) != nil else { return }
    keys = current
  }
}

enum DownloadOrigin: Sendable {
  case manual, continueWatching, newEpisodes

  @MainActor
  func allows(id: Int, season: Int, episode: Episode, excluded: Set<String>,
              context: AppContext = .shared) -> Bool {
    guard self != .manual else { return true }
    guard !episode.isWatched, !excluded.contains("\(id)|\(season)|\(episode.number)") else { return false }
    return DownloadWatched.localMark(id: id, season: season, video: episode.number, context: context) != true
  }
}

@MainActor
enum AutoContinueDownloads {
  static let enabledKey = "downloads.autoContinueWatching"
  /// Keys (`DownloadsLibrary.key`) of what this downloaded, so «delete once watched»
  /// removes these and not what the viewer asked for by hand.
  private static let keysKey = "downloads.autoContinueWatching.keys"
  /// How many episodes ahead, from the one Continue Watching offers.
  nonisolated static let episodesAhead = 2

  static var isOn: Bool {
    get { UserDefaults.standard.bool(forKey: enabledKey) }
    set {
      UserDefaults.standard.set(newValue, forKey: enabledKey)
      if newValue { run(force: true) }
    }
  }

  static var downloadedKeys: Set<String> {
    get { Set(UserDefaults.standard.stringArray(forKey: keysKey) ?? []) }
    set { UserDefaults.standard.set(Array(newValue), forKey: keysKey) }
  }

  /// Drops a download from what this fetched (deleted, cancelled), so the same episode
  /// downloaded again by hand is not deleted once watched.
  static func forget(_ meta: DownloadMeta) {
    forget(key: DownloadsLibrary.key(meta))
  }

  static func forget(key: String) {
    var keys = downloadedKeys
    guard keys.remove(key) != nil else { return }
    downloadedKeys = keys
  }

  /// A failed transfer must not turn into a brand-new job at every Home refresh.
  static func failed(_ meta: DownloadMeta) {
    let key = DownloadsLibrary.key(meta)
    guard downloadedKeys.contains(key) else { return }
    AutomaticDownloadExclusions.shared.set(key, excluded: true)
    forget(key: key)
  }

  // MARK: - When a series may start

  /// A series is left alone this long after anything happened to it. Following it, marking
  /// an episode watched, watching one: each starts the hour over, wherever it was done.
  /// Following «Король Талсы» on the iPad used to make the Mac download it at once, before
  /// Sasha had marked what he had seen (2026-12-23: «время охлаждения не слышал??»).
  nonisolated static let cooldown: TimeInterval = 60 * 60

  /// Where a series stands in Continue Watching.
  struct Place: Equatable {
    let id: Int
    let season: Int
    let episode: Int
    /// Watched part of the offered episode, 0…1.
    var progress: Double = 0
    var mark: String { "\(season)|\(episode)|\(Int(progress * 100))" }
  }

  /// What was last seen of one series, and when it changed.
  private struct Seen: Codable {
    var mark: String
    var since: Date
    /// Here since the sign-in and untouched: not a request to download at all.
    var isQuiet: Bool
  }

  private static let seenKey = "downloads.autoContinueWatching.seen"

  /// **Signing in is not a request to download.** Continue Watching arrives whole right
  /// after it, and two episodes of every series started at once, on the same account the
  /// viewer was watching with on the iPad (Sasha, 2026-12-23). With nothing seen yet, the
  /// next row is only noted; a series downloads once something happens to it.
  static func waitForNewsAfterSignIn(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: seenKey)
  }

  /// Notes where every series stands now and returns those that may download: something has
  /// happened to them, and nothing for `cooldown`. `atOnce`: Automatic Downloads was turned
  /// on by hand, which asks for what is there.
  static func due(_ places: [Place], atOnce: Bool = false, now: Date = Date(),
                  defaults: UserDefaults = .standard) -> [Place] {
    // An empty row says nothing yet: a first look waits for one that does.
    guard !places.isEmpty else { return [] }
    let stored = defaults.data(forKey: seenKey).flatMap { try? JSONDecoder().decode([String: Seen].self, from: $0) }
    var seen = stored ?? [:]
    for place in places {
      let key = String(place.id)
      if atOnce {
        seen[key] = Seen(mark: place.mark, since: .distantPast, isQuiet: false)
      } else if stored == nil {
        seen[key] = Seen(mark: place.mark, since: now, isQuiet: true)
      } else if seen[key]?.mark != place.mark {
        seen[key] = Seen(mark: place.mark, since: now, isQuiet: false)
      }
    }
    if let data = try? JSONEncoder().encode(seen) { defaults.set(data, forKey: seenKey) }
    return places.filter { place in
      guard let entry = seen[String(place.id)], !entry.isQuiet else { return false }
      return now.timeIntervalSince(entry.since) >= cooldown
    }
  }

  /// When the next series' hour of quiet ends; nil when none is waiting.
  static func nextDue(now: Date = Date(), defaults: UserDefaults = .standard) -> Date? {
    guard let data = defaults.data(forKey: seenKey),
          let seen = try? JSONDecoder().decode([String: Seen].self, from: data) else { return nil }
    return seen.values.filter { !$0.isQuiet }.map { $0.since.addingTimeInterval(cooldown) }.filter { $0 > now }.min()
  }

  /// When it is worth looking again: a series' hour ends, or a look that had to wait (another
  /// device playing, no Wi‑Fi) is tried once more.
  static func nextRun(now: Date = Date()) -> Date? {
    guard isOn, FeatureFlags.downloadsEnabled, !DownloadsReadOnly.isOn else { return nil }
    return [nextDue(now: now), postponed].compactMap { $0 }.min()
  }

  /// A look that had to wait.
  private static var postponed: Date?
  private static var timer: Task<Void, Never>?

  /// The app need not be opened again for a series whose hour has passed while it runs.
  private static func scheduleNextRun() {
    timer?.cancel()
    timer = nil
    guard let next = nextRun() else { return }
    timer = Task { @MainActor in
      try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow + 1)))
      guard !Task.isCancelled else { return }
      run()
    }
  }

  /// From the system's background refresh: returns once what is due has been handed to the
  /// download session, or the app would be suspended halfway.
  static func runInBackground() async {
    await run()?.value
  }

  private static var lastRun: Date = .distantPast
  private static var running = false
  private static var observer: NSObjectProtocol?
  private static var watchObservers: [NSObjectProtocol] = []
  private static var playbackObserver: AnyCancellable?

  /// Listens for Continue Watching to arrive, and for anything being watched (unfinished
  /// downloads of watched episodes are cancelled); called once at launch.
  static func install() {
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: .continueWatchingFetched, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        run()
        DownloadsCleanup.scheduleWatchedCancel()
        DownloadsCleanup.sweep()
      }
    }
    // The player writes progress every few seconds and marks the end; a mark from the
    // title page or another device arrives as a refetch of Continue Watching.
    for name in [Notification.Name.localWatchProgressDidChange, .contentStoreDidInvalidateWatch] {
      // A background progress writer must never wait synchronously for the main queue.
      watchObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
        Task { @MainActor in DownloadsCleanup.scheduleWatchedCancel() }
      })
    }
    // What played was kept while it was open (`PlaybackSession.playingTitleIDs`): once the
    // player closes or moves to another stream, the watched one goes, offline too, where no
    // Continue Watching arrives.
    playbackObserver = PlaybackSession.shared.managerChanges
      .dropFirst()
      .debounce(for: .seconds(3), scheduler: DispatchQueue.main)
      .sink { _ in MainActor.assumeIsolated { DownloadsCleanup.sweep() } }
    // What was left from before this launch, once the restored downloads are listed.
    DownloadsCleanup.scheduleWatchedCancel(after: 10)
  }

  /// Looks at Continue Watching and downloads what is missing of the series that are `due`.
  /// At most every ten minutes unless `force`; never on a network Wi‑Fi only rules out, nor
  /// while Kinopub plays on another device.
  @discardableResult
  static func run(force: Bool = false) -> Task<Void, Never>? {
    guard isOn, FeatureFlags.downloadsEnabled, !DownloadsReadOnly.isOn else { return nil }
    // Before every other rule: a change that goes unseen would not start the hour over.
    let places = due(AppContext.shared.contentStore.cards(.continueWatching).compactMap { card in
      guard let season = card.season, let video = card.video else { return nil }
      return Place(id: card.itemID, season: season, episode: video, progress: card.progress ?? 0)
    }, atOnce: force)
    postponed = nil
    defer { scheduleNextRun() }
    guard !places.isEmpty, !running else { return nil }
    guard force || PlayingDevices.shared.elsewhere == nil else {
      postponed = Date().addingTimeInterval(600)
      return nil
    }
    let since = Date().timeIntervalSince(lastRun)
    guard force || since > 600 else {
      postponed = Date().addingTimeInterval(601 - since)
      return nil
    }
    lastRun = Date()
    running = true
    return Task { @MainActor in
      defer { running = false }
      guard await AutoDownloads.networkAllows() else {
        Logger.app.info("[AUTO DL] Continue Watching waits: network not allowed")
        postponed = Date().addingTimeInterval(30 * 60)
        scheduleNextRun()
        return
      }
      var started: [String] = []
      for place in places {
        // Switched off, or out of background time: nothing more starts (what has started
        // keeps going).
        guard isOn, !Task.isCancelled else { break }
        if let title = await download(mediaId: place.id, from: place.season, episode: place.episode) {
          started.append(title)
        }
      }
      // One notice for all of them: nobody pressed anything, so it is said that it began.
      if !started.isEmpty {
        AppContext.shared.downloadNotificationManager.notifyAutomaticStarted(titles: started)
      }
    }
  }

  /// The offered episode and the one after it (into the next season when it ends).
  /// Never one before where the viewer is: the card may be an older snapshot, so the
  /// title's own answer (the episode Play opens, fetched now) is the floor, and watched
  /// episodes are skipped (Sasha, 2026-12-07: «нафига качать серию 1, если продолжаю
  /// с серии 2»). What this fetched earlier and is still on its way before that point
  /// is cancelled. Returns the series' name when something was queued.
  private static func download(mediaId: Int, from season: Int, episode: Int) async -> String? {
    let center = AppContext.shared.downloadsCenter
    let service = AppContext.shared.contentService
    // Run as Continue Watching lands, which has just kept (or confirmed) each card's
    // payload: asking kino.pub for it again was one `/v1/items` per series at every launch.
    var fetched = ContinueWatchingDetailCache.shared.anyItem(id: mediaId)
    if fetched == nil {
      fetched = try? await service.fetchDetails(for: "\(mediaId)", excludeLinks: true).item
    }
    guard var item = fetched else { return nil }
    item.stampSeasons()
    let ordered = (item.seasons ?? []).flatMap { block in block.episodes.map { (block, $0) } }
    guard let offered = ordered.firstIndex(where: { $0.0.number == season && $0.1.number == episode }) else { return nil }
    var start = offered
    if item.playbackAction == .playAgain {
      // Everything watched: nothing ahead to fetch.
      start = ordered.endIndex
    } else if let current = item.primaryEpisode,
              let index = ordered.firstIndex(where: { $0.0.number == current.season.number
                                                      && $0.1.number == current.episode.number }) {
      start = max(offered, index)
    }
    cancelAutomatic(mediaId: mediaId, before: ordered[..<start].map { ($0.0.number, $0.1.number) })
    let wanted = ordered[start...].filter { !$0.1.isWatched }.prefix(episodesAhead).filter { pair in
      !center.isLiveOrStarting(itemID: mediaId, season: pair.0.number, video: pair.1.number)
        && center.activity(itemID: mediaId, season: pair.0.number, video: pair.1.number) == nil
        && center.downloadedTitle(itemID: mediaId, season: pair.0.number, video: pair.1.number) == nil
    }
    guard !wanted.isEmpty, isOn else { return nil }
    let seasons: [Season] = (item.seasons ?? []).compactMap { block in
      let numbers = Set(wanted.filter { $0.0.number == block.number }.map(\.1.number))
      guard !numbers.isEmpty else { return nil }
      var picked = Season(id: block.id, title: block.title, number: block.number,
                          watching: block.watching,
                          episodes: block.episodes.filter { numbers.contains($0.number) })
      picked.mediaId = block.mediaId
      return picked
    }
    let outcome = await AppContext.shared.seasonDownloadManager.downloadSeasons(
      mediaId: mediaId, seriesTitle: item.localizedTitle, seasons: seasons,
      quality: nil, using: service, title: item, origin: .continueWatching)
    switch outcome {
    case .queued(let count):
      Logger.app.info("[AUTO DL] \(mediaId): \(count) episodes queued from S\(season)E\(episode)")
      return count > 0 ? item.localizedTitle : nil
    case .notEnoughSpace:
      // Automatic: no alert for something nobody pressed. Tried again next time.
      Logger.app.info("[AUTO DL] \(mediaId): not enough space, skipped")
      return nil
    }
  }
}

extension AutoContinueDownloads {
  /// Stops what Automatic Downloads started for these episodes and has not finished
  /// (queued or downloading). Downloads started by hand are left alone; finished ones
  /// go with «delete once watched».
  fileprivate static func cancelAutomatic(mediaId: Int, before episodes: [(Int, Int)]) {
    guard !episodes.isEmpty, !DownloadsCleanup.isHeld else { return }
    let center = AppContext.shared.downloadsCenter
    let automatic = downloadedKeys
    for (season, video) in episodes where automatic.contains("\(mediaId)|\(season)|\(video)") {
      guard let activity = center.activity(itemID: mediaId, season: season, video: video) else { continue }
      Logger.app.info("[AUTO DL] \(mediaId): cancel S\(season)E\(video), before the current episode")
      center.cancel(activity, byUser: false)
    }
  }
}

@MainActor
enum DownloadsCleanup {
  nonisolated static let enabledKey = "downloads.deleteWatched"

  /// Remove Watched is on (after an hour, a day or a week: `WatchedRemoval`). Turning it
  /// on from the Downloads page's tip also deletes what is watched already, at once: the
  /// tip asks about that very space.
  static var isOn: Bool {
    get { WatchedRemoval.current != .never }
    set {
      if newValue, isOn { return }
      UserDefaults.standard.set((newValue ? WatchedRemoval.afterHour : .never).rawValue, forKey: WatchedRemoval.key)
      UserDefaults.standard.set(newValue, forKey: enabledKey)
      if newValue { sweep(atOnce: true) }
    }
  }

  /// Nothing may be deleted or cancelled by itself now: this is a test copy
  /// (`-PIRATICBackgroundCopy YES`), whose downloads are the viewer's own, or another copy
  /// is open beside it.
  static var isHeld: Bool {
    DownloadsReadOnly.isOn || anotherCopyRuns
  }

  /// Another copy of the app is open on this Mac (a build from Xcode beside the installed
  /// one, a test copy). Copies share the downloads and their settings, but one cannot see
  /// what the other plays: a copy opened for a minute most likely deleted the episode
  /// playing in the first (Sasha, 2026-12-30). The first cleanup
  /// after the other copy has quit does what waited.
  private static var anotherCopyRuns: Bool {
#if os(macOS)
    guard let id = Bundle.main.bundleIdentifier else { return false }
    return NSRunningApplication.runningApplications(withBundleIdentifier: id)
      .contains { $0.processIdentifier != getpid() && !$0.isTerminated }
#else
    false
#endif
  }

  /// When each download was first seen watched (`DownloadsLibrary.key` → time), so
  /// «через 24 часа» counts from the end of watching, not from the download.
  private static let watchedSinceKey = "downloads.watchedSince"

  /// A title open in the player is not in `keys`, so its time starts once it is closed.
  static func watchedTimes(_ keys: Set<String>, stored: [String: Double], now: Date) -> [String: Double] {
    var next: [String: Double] = [:]
    for key in keys { next[key] = stored[key] ?? now.timeIntervalSince1970 }
    return next
  }

  private static func watchedSince(_ keys: Set<String>, now: Date) -> [String: Date] {
    let stored = UserDefaults.standard.dictionary(forKey: watchedSinceKey) as? [String: Double] ?? [:]
    let next = watchedTimes(keys, stored: stored, now: now)
    if next != stored { UserDefaults.standard.set(next, forKey: watchedSinceKey) }
    return next.mapValues { Date(timeIntervalSince1970: $0) }
  }

  /// Finished downloads that may go now: watched ones once Remove Watched's delay has
  /// passed; the watched ones Automatic Downloads fetched, after the shortest delay when
  /// Remove Watched is off (the TV app deletes them once you finish). Never the title
  /// playing. `atOnce`: the viewer has just asked for the space, no delay.
  static func removable(center: DownloadsCenter = AppContext.shared.downloadsCenter,
                        watched: Set<String>? = nil, atOnce: Bool = false,
                        now: Date = Date()) -> [DownloadedTitle] {
    let watched = watched ?? DownloadWatched.keys(of: center.downloaded.map(\.meta))
    let playing = PlaybackSession.shared.playingTitleIDs
    let candidates = center.downloaded.filter {
      watched.contains(DownloadsLibrary.key($0.meta)) && !playing.contains($0.meta.id)
    }
    let since = watchedSince(Set(candidates.map { DownloadsLibrary.key($0.meta) }), now: now)
    let automatic = AutoContinueDownloads.downloadedKeys
    let chosen = WatchedRemoval.current.delay
    let delay = atOnce ? 0 : chosen ?? WatchedRemoval.shortestDelay
    scheduleSweep(at: since.values.map { $0.addingTimeInterval(delay) }.filter { $0 > now }.min(), now: now)
    return candidates.filter { title in
      let key = DownloadsLibrary.key(title.meta)
      guard chosen != nil || automatic.contains(key) else { return false }
      return now.timeIntervalSince(since[key] ?? now) >= delay
    }
  }

  private static var nextSweep: Task<Void, Never>?

  /// The next download's time to go, while the app is open; a later launch or visit to
  /// the Downloads page looks again anyway.
  private static func scheduleSweep(at date: Date?, now: Date) {
    nextSweep?.cancel()
    nextSweep = date.map { date in
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(date.timeIntervalSince(now) + 1))
        guard !Task.isCancelled else { return }
        sweep()
      }
    }
  }

  private static var watchedCancel: Task<Void, Never>?

  /// `cancelWatchedUnfinished` once things settle: progress arrives every few seconds.
  static func scheduleWatchedCancel(after seconds: Double = 3) {
    watchedCancel?.cancel()
    watchedCancel = Task { @MainActor in
      try? await Task.sleep(for: .seconds(seconds))
      guard !Task.isCancelled else { return }
      cancelWatchedUnfinished()
    }
  }

  /// Unfinished downloads (queued, paused, running) whose episode or film has been
  /// watched since they were asked for: nobody needs them any more (Sasha 2026-12-10,
  /// «че он не отменяет их после просмотра?»). Whoever started them — Automatic
  /// Downloads or a button — and whatever Remove Watched says, which is about finished
  /// files. Kept: one asked for when already watched (a rewatch offline), and the title
  /// playing.
  static func cancelWatchedUnfinished(center: DownloadsCenter = AppContext.shared.downloadsCenter) {
    guard FeatureFlags.downloadsEnabled, !center.activities.isEmpty, !isHeld else { return }
    let watched = DownloadWatched.keys(of: center.activities.map(\.meta))
    guard !watched.isEmpty else { return }
    let playing = PlaybackSession.shared.playingTitleIDs
    let automatic = AutoContinueDownloads.downloadedKeys
    let stale = center.activities.filter { activity in
      let key = DownloadsLibrary.key(activity.meta)
      return watched.contains(key) && !playing.contains(activity.meta.id)
        && (automatic.contains(key) || !center.startedWatched.contains(key))
    }
    guard !stale.isEmpty else { return }
    Logger.app.info("[DL CLEANUP] cancelling \(stale.count) unfinished downloads of watched episodes")
    for activity in stale { center.cancel(activity, byUser: false) }
  }

  /// New-episode downloads past «Загружать новые серии и хранить», a little later
  /// (the finished one must be in the list first).
  static func trimNewEpisodes(after seconds: Double = 0) {
    guard NewEpisodesKeep.current != .all else { return }
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(seconds))
      guard !isHeld else { return }
      let center = AppContext.shared.downloadsCenter
      let titles = NewEpisodesKeep.surplus(center: center)
      guard !titles.isEmpty else { return }
      Logger.app.info("[DL CLEANUP] keeping new episodes: removing \(titles.count)")
      center.delete(titles, byUser: false)
    }
  }

  /// Deletes what `removable` lists, and new episodes past «Загружать новые серии и
  /// хранить» (`NewEpisodesKeep`).
  static func sweep(atOnce: Bool = false) {
    guard !isHeld else { return }
    let center = AppContext.shared.downloadsCenter
    let removable = removable(center: center, atOnce: atOnce)
    let ids = Set(removable.map(\.id))
    let titles = removable + NewEpisodesKeep.surplus(center: center).filter { !ids.contains($0.id) }
    guard !titles.isEmpty else { return }
    Logger.app.info("[DL CLEANUP] removing \(titles.count) watched downloads")
    center.delete(titles, byUser: false)
    var automatic = AutoContinueDownloads.downloadedKeys
    automatic.subtract(titles.map { DownloadsLibrary.key($0.meta) })
    AutoContinueDownloads.downloadedKeys = automatic
  }
}

extension Notification.Name {
  /// Continue Watching came from the network (`ContentStore`): Automatic Downloads looks.
  static let continueWatchingFetched = Notification.Name("Piratic.continueWatchingFetched")
}

// MARK: - Settings › Downloads (Sasha 2026-12-14: «мы делаем хорошо и функционала у нас
// больше чем у эппла») — the Apple TV app's Download Options and Podcasts' download
// settings, each a real rule the downloads follow.

/// **What quality a download asks for.** The Apple TV app's «High Quality / Fast
/// Downloads», plus the rungs in between and «as when watching» (Playback › Quality,
/// which downloads followed before this setting). One for Wi‑Fi, one for cellular.
enum DownloadQuality: String, CaseIterable, Identifiable, Sendable {
  /// The sharpest rung: slower, takes the most space.
  case best
  case fhd1080
  /// 720p: Apple's «Fast Downloads».
  case fast
  case sd480
  /// Whatever Playback › Quality caps streaming at.
  case playback

  var id: String { rawValue }

  static let wifiKey = "downloads.quality"
  static let cellularKey = "downloads.quality.cellular"

  /// The height the download stays within; nil for no cap.
  var maxHeight: Int? {
    switch self {
    case .best: nil
    case .fhd1080: 1080
    case .fast: 720
    case .sd480: 480
    case .playback: StreamQuality.current.maxHeight
    }
  }

  var title: String {
    switch self {
    case .best: "DownloadQuality_Best".localized
    case .fhd1080: "1080p"
    case .fast: "DownloadQuality_Fast".localized
    case .sd480: "480p"
    case .playback: "DownloadQuality_Playback".localized
    }
  }

  /// The second line under the title, as Apple's picker has it.
  var detail: String {
    switch self {
    case .best: "DownloadQuality_BestDetail".localized
    case .fhd1080: "DownloadQuality_1080Detail".localized
    case .fast: "DownloadQuality_FastDetail".localized
    case .sd480: "DownloadQuality_480Detail".localized
    case .playback: String(format: "DownloadQuality_PlaybackDetail".localized, StreamQuality.current.title)
    }
  }

  static func stored(cellular: Bool) -> DownloadQuality {
    let raw = UserDefaults.standard.string(forKey: cellular ? cellularKey : wifiKey)
    return raw.flatMap(DownloadQuality.init(rawValue:)) ?? (cellular ? .fast : .best)
  }

  /// The setting for the network the device is on now.
  static func current() async -> DownloadQuality {
#if os(iOS) || os(visionOS)
    stored(cellular: await DownloadNetwork.isCellular())
#else
    stored(cellular: false)
#endif
  }

  /// The nominal frame a cap of `height` allows: kino.pub's anamorphic 1920×800 is a
  /// 1080p file, so the width is the real gate (as `StreamQuality.maxResolution`).
  static func frame(height: Int) -> (width: Int, height: Int) {
    (height * 16 / 9, height)
  }

  /// The file to download within `maxHeight`: the sharpest one that fits, else the
  /// smallest there is. Nil `maxHeight`: the sharpest.
  static func pick(from files: [FileInfo], maxHeight: Int?) -> FileInfo? {
    guard let maxHeight else { return files.max { $0.downloadRank < $1.downloadRank } }
    let frame = frame(height: maxHeight)
    let fitting = files.filter { file in
      let height = file.downloadRank
      let width = file.w > 0 ? file.w : height * 16 / 9
      return height <= frame.height && width <= frame.width
    }
    return fitting.max { $0.downloadRank < $1.downloadRank }
      ?? files.min { $0.downloadRank < $1.downloadRank }
  }

  /// The frame an HLS download of `meta` stays within: the size of the file it was asked
  /// at (`meta.quality` is that file's label). Nil when that is the sharpest file, or
  /// when it cannot be told: the master's top rung then.
  static func hlsFrame(for meta: DownloadMeta) -> CGSize? {
    let files = meta.files.filter { $0.downloadRank > 0 }
    guard let top = files.max(by: { $0.downloadRank < $1.downloadRank }),
          let asked = files.first(where: { $0.honestQualityLabel == meta.quality }),
          asked.downloadRank < top.downloadRank else { return nil }
    let width = asked.w > 0 ? asked.w : asked.downloadRank * 16 / 9
    return CGSize(width: max(width, frame(height: asked.downloadRank).width), height: asked.downloadRank)
  }
}

/// The network a download would go over now.
enum DownloadNetwork {
  static func path() async -> NWPath {
    await withCheckedContinuation { (done: CheckedContinuation<NWPath, Never>) in
      let monitor = NWPathMonitor()
      monitor.pathUpdateHandler = { path in
        monitor.cancel()
        done.resume(returning: path)
      }
      monitor.start(queue: DispatchQueue(label: "piratic.downloads.path"))
    }
  }

  /// No network path right now (a plane), as last seen by one monitor kept for the app's
  /// life. Started on first use; until its first answer, online.
  static var isOffline: Bool {
    watch.isOffline
  }

  private static let watch = PathWatch()

  private final class PathWatch: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var offline = false

    init() {
      monitor.pathUpdateHandler = { [weak self] path in
        guard let self else { return }
        self.lock.withLock { self.offline = path.status != .satisfied }
      }
      monitor.start(queue: DispatchQueue(label: "piratic.downloads.offline"))
    }

    var isOffline: Bool { lock.withLock { offline } }
  }

  /// On cellular (or a personal hotspot): what Apple's cellular settings are about.
  static func isCellular() async -> Bool {
    let path = await path()
    return path.status == .satisfied && path.isExpensive
  }
}

/// **Podcasts' «Cellular Downloads»**, plus the TV app's switch: Always Allow, Ask if
/// over 200 MB, Always Ask, or Wi‑Fi only (the download waits for Wi‑Fi). iPhone and iPad.
enum CellularDownloadPolicy: String, CaseIterable, Identifiable, Sendable {
  case always
  case askOverLimit
  case alwaysAsk
  case wifiOnly

  var id: String { rawValue }

  static let key = "downloads.cellular"
  private static let confirmedKey = "downloads.cellular.confirmed"
  /// Podcasts' figure.
  static let askLimit: Int64 = 200_000_000

  var title: String {
    switch self {
    case .always: "CellularDownloads_Always".localized
    case .askOverLimit: String(format: "CellularDownloads_AskOver".localized,
                               ByteCountFormatter.string(fromByteCount: Self.askLimit, countStyle: .file))
    case .alwaysAsk: "CellularDownloads_AlwaysAsk".localized
    case .wifiOnly: "CellularDownloads_WifiOnly".localized
    }
  }

  static var current: CellularDownloadPolicy {
    UserDefaults.standard.string(forKey: key).flatMap(CellularDownloadPolicy.init(rawValue:)) ?? .always
  }

  enum Decision: Equatable {
    /// Start; `cellular` false makes the transfer wait for Wi‑Fi.
    case start(cellular: Bool)
    /// Ask first: on cellular, the policy wants a yes for this many bytes.
    case ask
  }

  /// What a download the viewer asked for of `bytes` does now.
  @MainActor
  static func decision(bytes: Int64) async -> Decision {
#if os(iOS) || os(visionOS)
    let policy = current
    switch policy {
    case .always: return .start(cellular: true)
    case .wifiOnly: return .start(cellular: false)
    case .askOverLimit, .alwaysAsk:
      guard await DownloadNetwork.isCellular() else { return .start(cellular: false) }
      if policy == .askOverLimit, bytes <= askLimit { return .start(cellular: true) }
      return .ask
    }
#else
    return .start(cellular: true)
#endif
  }

  /// Downloads (`HLSDownloadKey`) the viewer said yes to over cellular.
  @MainActor
  static func confirm(_ keys: [String]) {
    var stored = Set(UserDefaults.standard.stringArray(forKey: confirmedKey) ?? [])
    stored.formUnion(keys)
    // Only what is still on its way matters; a few hundred at most.
    UserDefaults.standard.set(Array(stored.suffix(400)), forKey: confirmedKey)
  }

  /// Whether this download may use cellular: always under Always Allow; under the asking
  /// ones only once said yes to; never under Wi‑Fi only. Automatic downloads follow
  /// «Только по Wi‑Fi» instead (`AutoDownloads.wifiOnly`).
  @MainActor
  static func allowsCellular(_ meta: DownloadMeta, origin: DownloadOrigin) -> Bool {
#if os(iOS) || os(visionOS)
    if origin != .manual { return !AutoDownloads.wifiOnly }
    switch current {
    case .always: return true
    case .wifiOnly: return false
    case .askOverLimit, .alwaysAsk:
      let confirmed = Set(UserDefaults.standard.stringArray(forKey: confirmedKey) ?? [])
      return confirmed.contains(HLSDownloadKey.make(for: meta))
    }
#else
    return true
#endif
  }
}

/// **Podcasts' «Remove Played Downloads»**, with a choice of when.
enum WatchedRemoval: Int, CaseIterable, Identifiable, Sendable {
  case never = -1
  /// Stored as 0: it used to mean «at once», which took the file with the credits still
  /// ahead (Sasha, 2026-12-30: «ну пусть удаляет не сразу а с задержкой»).
  case afterHour = 0
  case afterDay = 24
  case afterWeek = 168

  var id: Int { rawValue }

  static let key = "downloads.deleteWatchedAfter"

  var title: String {
    switch self {
    case .never: "WatchedRemoval_Never".localized
    case .afterHour: "WatchedRemoval_Hour".localized
    case .afterDay: "WatchedRemoval_Day".localized
    case .afterWeek: "WatchedRemoval_Week".localized
    }
  }

  static let shortestDelay: TimeInterval = 3_600

  /// Counted from when the player closed on it (`DownloadsCleanup.watchedTimes`).
  var delay: TimeInterval? {
    self == .never ? nil : max(TimeInterval(rawValue) * 3_600, Self.shortestDelay)
  }

  /// The old on/off switch (`downloads.deleteWatched`) reads as the shortest delay.
  static var current: WatchedRemoval {
    let defaults = UserDefaults.standard
    if let raw = defaults.object(forKey: key) as? Int, let value = WatchedRemoval(rawValue: raw) { return value }
    return defaults.bool(forKey: DownloadsCleanup.enabledKey) ? .afterHour : .never
  }
}

/// **Podcasts' «Download and Keep»** for series with «Скачивать новые серии»: how many
/// of the episodes that came by themselves stay. Older ones go; what was downloaded by
/// hand never does.
enum NewEpisodesKeep: String, CaseIterable, Identifiable, Sendable {
  case all
  case latest1, latest2, latest3, latest5, latest10
  case day, week, twoWeeks, month

  var id: String { rawValue }

  static let key = "downloads.newEpisodes.keep"
  /// `DownloadsLibrary.key`s of what arrived as a new episode.
  static let keysKey = "downloads.newEpisodes.keys"

  static var current: NewEpisodesKeep {
    UserDefaults.standard.string(forKey: key).flatMap(NewEpisodesKeep.init(rawValue:)) ?? .all
  }

  var count: Int? {
    switch self {
    case .latest1: 1
    case .latest2: 2
    case .latest3: 3
    case .latest5: 5
    case .latest10: 10
    default: nil
    }
  }

  var age: TimeInterval? {
    switch self {
    case .day: 86_400
    case .week: 7 * 86_400
    case .twoWeeks: 14 * 86_400
    case .month: 30 * 86_400
    default: nil
    }
  }

  var title: String {
    switch self {
    case .all: "NewEpisodesKeep_All".localized
    case .latest1: "NewEpisodesKeep_Latest1".localized
    case .latest2: "NewEpisodesKeep_Latest2".localized
    case .latest3: "NewEpisodesKeep_Latest3".localized
    case .latest5: "NewEpisodesKeep_Latest5".localized
    case .latest10: "NewEpisodesKeep_Latest10".localized
    case .day: "NewEpisodesKeep_Day".localized
    case .week: String(format: "NewEpisodesKeep_Days".localized, 7)
    case .twoWeeks: String(format: "NewEpisodesKeep_Days".localized, 14)
    case .month: String(format: "NewEpisodesKeep_Days".localized, 30)
    }
  }

  @MainActor
  static var downloadedKeys: Set<String> {
    get { Set(UserDefaults.standard.stringArray(forKey: keysKey) ?? []) }
    set { UserDefaults.standard.set(Array(newValue), forKey: keysKey) }
  }

  /// Finished new-episode downloads the rule no longer keeps: per series, beyond the
  /// latest N episodes, or downloaded longer ago than the window. Never the title playing.
  @MainActor
  static func surplus(center: DownloadsCenter = AppContext.shared.downloadsCenter,
                      now: Date = Date()) -> [DownloadedTitle] {
    let rule = current
    guard rule != .all else { return [] }
    let automatic = downloadedKeys
    let playing = PlaybackSession.shared.playingTitleIDs
    let mine = center.downloaded.filter {
      automatic.contains(DownloadsLibrary.key($0.meta)) && !playing.contains($0.meta.id)
    }
    return surplus(of: mine, rule: rule, now: now)
  }

  /// `surplus` without the app around it.
  static func surplus(of titles: [DownloadedTitle], rule: NewEpisodesKeep, now: Date) -> [DownloadedTitle] {
    if let age = rule.age {
      return titles.filter { now.timeIntervalSince($0.date) > age }
    }
    guard let count = rule.count else { return [] }
    return Dictionary(grouping: titles, by: \.meta.id).values.flatMap { series in
      series.sorted {
        ($0.meta.metadata.season ?? 0, $0.meta.metadata.video ?? 0)
          > ($1.meta.metadata.season ?? 0, $1.meta.metadata.video ?? 0)
      }.dropFirst(count)
    }
  }
}

/// **Podcasts' «Download When Saving»**: a title put into a bookmark folder by hand
/// downloads — a film whole, a series its next episode.
@MainActor
enum DownloadWhenSaving {
  static let key = "downloads.whenSaving"

  static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }

  /// Called once kino.pub holds the title in the folder.
  static func saved(itemID: Int) {
#if !os(tvOS)
    guard isOn, FeatureFlags.downloadsEnabled else { return }
    Task { @MainActor in
      let service = AppContext.shared.contentService
      guard var item = try? await service.fetchDetails(for: "\(itemID)", excludeLinks: true).item else { return }
      item.stampSeasons()
      if let (season, episode) = item.primaryEpisode {
        var picked = Season(id: season.id, title: season.title, number: season.number,
                            watching: season.watching, episodes: [episode])
        picked.mediaId = season.mediaId
        let outcome = await AppContext.shared.seasonDownloadManager.downloadSeasons(
          mediaId: item.id, seriesTitle: item.localizedTitle, seasons: [picked],
          quality: nil, using: service, title: item)
        if case .notEnoughSpace(let shortage) = outcome {
          NewEpisodesNotifier.postShortage(shortage, title: item.localizedTitle)
        }
      } else {
        // A film's links come with its own payload, not `nolinks`.
        guard let full = try? await service.fetchDetails(for: "\(itemID)", excludeLinks: false).item,
              let video = full.primaryVideo else { return }
        let outcome = await DownloadStarter.start(
          item: DownloadableMediaItem(name: full.localizedTitle, files: video.files, mediaItem: full,
                                      watchingMetadata: WatchingMetadata(id: full.id, video: video.number, season: nil)),
          quality: nil, confirm: nil)
        if case .notEnoughSpace(let shortage) = outcome {
          NewEpisodesNotifier.postShortage(shortage, title: full.localizedTitle)
        }
      }
    }
#endif
  }
}

/// **The limit Settings › Downloads sets on what downloads may take**, as Music's
/// «Optimize Storage» keeps a floor: past it, the oldest watched downloads go to make
/// room for a new one, and only then is a download refused.
enum DownloadStorageLimit {
  static let key = "downloads.limitGB"
  static let choices = [0, 8, 16, 32, 64, 128, 256]

  /// Bytes, or nil for no limit.
  static var bytes: Int64? {
    let gigabytes = UserDefaults.standard.integer(forKey: key)
    return gigabytes > 0 ? Int64(gigabytes) * 1_000_000_000 : nil
  }

  /// Makes room for `needed` bytes when a limit is set: deletes watched downloads,
  /// oldest first (never the title playing), until it fits. Returns what is free for new
  /// downloads after.
  @MainActor
  static func makeRoom(for needed: Int64, center: DownloadsCenter = AppContext.shared.downloadsCenter) async -> Int64 {
    var free = center.freeBytesForNewDownloads
    guard bytes != nil, needed > free, !DownloadsCleanup.isHeld else { return free }
    let watched = DownloadWatched.keys(of: center.downloaded.map(\.meta))
    let playing = PlaybackSession.shared.playingTitleIDs
    let candidates = center.downloaded
      .filter { watched.contains(DownloadsLibrary.key($0.meta)) && !playing.contains($0.meta.id) }
      .sorted { $0.date < $1.date }
    guard !candidates.isEmpty else { return free }
    let sizes = await DownloadedTitle.diskSizes(of: candidates.map(\.localURL))
    var victims: [DownloadedTitle] = []
    for (title, size) in zip(candidates, sizes) where needed > free {
      victims.append(title)
      free += size
    }
    Logger.app.info("[DOWNLOADS] limit: removing \(victims.count) watched downloads for \(needed) bytes")
    center.delete(victims, byUser: false)
    return center.freeBytesForNewDownloads
  }
}

/// Starts one film or episode download the way the title page's button does: the
/// quality setting (or `quality`), skip timings while online, the space check (making
/// room under a limit) and the cellular rule. `confirm` asks about cellular; nil
/// starts without asking (nobody pressed anything, e.g. Download When Saving).
@MainActor
enum DownloadStarter {
  enum Outcome {
    case started
    /// Already downloaded or on its way, or nothing to download.
    case skipped
    case declined
    case notEnoughSpace(DownloadSpaceShortage)
  }

  static func start(item: DownloadableMediaItem, quality: String?,
                    confirm: (@MainActor (Int64) async -> Bool)?) async -> Outcome {
#if os(tvOS)
    return .skipped
#else
    guard FeatureFlags.downloadsEnabled else { return .skipped }
    let cap = await DownloadQuality.current().maxHeight
    let file = quality.flatMap { label in item.files.first { $0.honestQualityLabel == label } }
      ?? DownloadQuality.pick(from: item.files, maxHeight: cap)
    guard let file else { return .skipped }
    // «Загрузка завершена» is a notification — ask as the download starts.
    NotificationPermission.shared.requestInContext()
    let center = AppContext.shared.downloadsCenter
    var meta = DownloadMeta.make(from: item, quality: file.honestQualityLabel.isEmpty ? file.quality : file.honestQualityLabel)
    guard !center.isDownloadedOrActive(meta) else { return .skipped }
    let duration = MediaItemModel.durationSeconds(of: item)
    // The size check runs beside the skip-timings fetch (`DownloadableMediaItem` is not
    // Sendable, so the fetch stays on the main actor and the estimate goes off it).
    async let estimate = DownloadSpace.estimatedBytes(of: file, durationSeconds: duration)
    let (segments, resolved) = await MediaItemModel.fetchSkipSegmentsForDownload(
      item: item, service: AppContext.shared.metadataService)
    let bytes = await estimate
    meta.skipSegments = segments
    meta.skipSegmentsResolved = resolved
    guard !center.isDownloadedOrActive(meta) else { return .skipped }
    let free = await DownloadStorageLimit.makeRoom(for: bytes, center: center)
    guard bytes <= free else {
      return .notEnoughSpace(DownloadSpaceShortage(
        neededBytes: bytes, freeBytes: free, total: 1, fitting: 0, startFitting: {}))
    }
    switch await CellularDownloadPolicy.decision(bytes: bytes) {
    case .start: break
    case .ask:
      guard let confirm else { break }
      guard await confirm(bytes) else { return .declined }
      CellularDownloadPolicy.confirm([HLSDownloadKey.make(for: meta)])
    }
    await center.start(meta: meta, file: file, estimatedBytes: bytes).value
    return .started
#endif
  }
}

/// **The Apple TV app's download «Languages»**: the dubs a download takes along (each
/// one adds to its size) and its subtitles — every language by default, as downloads
/// always had (KP-91), or only the chosen ones and the dubs' own.
enum DownloadLanguages {
  static let audioKey = "downloads.audioLanguages"
  static let subtitlesKey = "downloads.subtitleLanguages"
  static let allSubtitlesKey = "downloads.allSubtitles"
  static let onlyBestKey = "downloads.onlyBestTrack"

  /// One dub and its subtitles, as the player would pick them (Sasha, 2027-01-01: «достаточно
  /// одной наилучшей»); off takes all in the languages below.
  static var onlyBest: Bool {
    UserDefaults.standard.object(forKey: onlyBestKey) as? Bool ?? true
  }

  static var allSubtitles: Bool {
    UserDefaults.standard.object(forKey: allSubtitlesKey) as? Bool ?? true
  }

  static var audio: [String] { PlaybackLanguageList.languages(.downloadAudio) }

  /// Nil: every subtitle language there is.
  static var subtitles: [String]? {
    guard !allSubtitles else { return nil }
    var seen = Set<String>()
    return (PlaybackLanguageList.languages(.downloadSubtitles) + audio).filter { seen.insert($0).inserted }
  }
}

/// **«Спрашивать качество»** (Settings › Downloads): Download first asks which quality,
/// with each one's size, instead of taking the setting's.
enum DownloadAsk {
  static let qualityKey = "downloads.askQuality"
  static var quality: Bool { UserDefaults.standard.bool(forKey: qualityKey) }
}

/// One answer to «Качество загрузки»: a rung and, for one film or episode, its size.
struct DownloadQualityOption: Hashable, Identifiable, Sendable {
  let label: String
  let bytes: Int64?

  var id: String { label }

  var title: String {
    guard let bytes, bytes > 0 else { return label }
    return "\(label) · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
  }

  /// Every rung of `files`, sharpest first, with its size.
  static func options(for files: [FileInfo], durationSeconds: Int) async -> [DownloadQualityOption] {
    var seen = Set<String>()
    let rungs = files.sorted { $0.downloadRank > $1.downloadRank }
      .filter { !$0.honestQualityLabel.isEmpty && seen.insert($0.honestQualityLabel).inserted }
    let sizes = await DownloadSpace.estimatedBytes(of: rungs.map { ($0, durationSeconds) })
    return zip(rungs, sizes).map { DownloadQualityOption(label: $0.honestQualityLabel, bytes: $1) }
  }
}

/// A question the title page puts before a download (`MediaItemModel.ask`).
struct DownloadPrompt: Identifiable {
  enum Kind {
    case quality([DownloadQualityOption])
    /// On cellular under an asking rule; about this many bytes.
    case cellular(bytes: Int64)
  }

  let id = UUID()
  let kind: Kind
  /// The label picked, «yes», or nil for Cancel.
  let answer: @MainActor (String?) -> Void

  /// The answer is taken once: a button and the dialog's dismissal both report.
  @MainActor
  final class Once {
    private var taken = false
    func take() -> Bool {
      defer { taken = true }
      return !taken
    }
  }
}
