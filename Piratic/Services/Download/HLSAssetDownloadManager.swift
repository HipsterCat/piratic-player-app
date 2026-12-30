//
//  HLSAssetDownloadManager.swift
//  Piratic
//
//  Downloads HLS streams (master .m3u8) for offline playback using
//  AVAssetDownloadURLSession + AVAggregateAssetDownloadTask so that ALL audio
//  tracks (озвучки) and subtitles are downloaded alongside the video and remain
//  switchable during offline playback.
//
//  AVAssetDownloadURLSession / AVAggregateAssetDownloadTask exist on iOS, iPadOS,
//  visionOS and macOS (10.15+), not on tvOS: there this type is a no-op so shared
//  code compiles unchanged. (An older note here said «not on macOS»; Apple's docs
//  list macOS 10.15+, and the Mac now downloads this way too — its mp4 links could
//  not finish: kino.pub's CDN cuts every response at ~60 s and answers resumes deep
//  into a file with 504 or nothing, 2026-12-07…12-11. An HLS download is hundreds of
//  short segment requests, each one done long before the cut.)
//

import Foundation
import Combine
import KinoPubBackend
import PiraticKit
import PiraticLogging
import OSLog
import AVFoundation
import PiraticUI

/// Lightweight, UI-facing description of an in-flight HLS download.
public struct HLSActiveDownload: Identifiable, Equatable {
  public let id: String        // taskDescription key (meta id + video + season)
  public let meta: DownloadMeta
  public var progress: Float
  /// Current transfer rate in bytes/sec (from the .movpkg growing on disk).
  public var speed: Double
  /// Estimated time remaining, derived from the progress rate.
  public var remaining: TimeInterval?
  /// The viewer paused it (its task is suspended).
  public var isPaused: Bool
  /// kino.pub answered 429; the next attempt is scheduled (`earliestBeginDate`).
  public var isWaitingToRetry: Bool

  public init(id: String, meta: DownloadMeta, progress: Float, speed: Double = 0, remaining: TimeInterval? = nil,
              isPaused: Bool = false, isWaitingToRetry: Bool = false) {
    self.id = id
    self.meta = meta
    self.progress = progress
    self.speed = speed
    self.remaining = remaining
    self.isPaused = isPaused
    self.isWaitingToRetry = isWaitingToRetry
  }
}

/// A download that was interrupted by the app being force-quit (its background task didn't survive),
/// so it can't be resumed — surfaced in the UI so the user can re-download it.
public struct HLSInterruptedDownload: Identifiable, Equatable {
  public let id: String   // HLSDownloadKey
  public let meta: DownloadMeta

  public init(id: String, meta: DownloadMeta) {
    self.id = id
    self.meta = meta
  }
}

/// Outcome of trying to start an HLS download, so the UI can tell the user exactly what happened.
public enum HLSDownloadStartResult: Equatable {
  case started
  case alreadyDownloading
  case alreadyDownloaded
  case failed(String)
}

/// A missing HLS4 audio segment kills the entire aggregate task. HLS2 and the
/// per-quality HLS playlist carry audio in the video segments. Only switch away
/// from the original HLS4 master once, never between fallback URLs.
enum HLSDownloadRecovery {
  /// A file of the package on this device was not found: CoreMedia's -17913 is POSIX `ENOENT`
  /// (`convertPOSIXErrorToFigFileError`, read in the iOS 26.5 simulator), not the network's or
  /// the source's. Nothing fetched can be used, so the download starts over, twice at most.
  static func restartsAfterLostFile(_ error: NSError, attempt: Int) -> Bool {
    error.domain == "CoreMediaErrorDomain" && error.code == -17913 && attempt < 2
  }

  static func muxedURL(after error: NSError, current: URL, files: [FileInfo], quality: String?) -> URL? {
    guard error.code == -12938 || error.localizedDescription.contains("HTTP 404") else { return nil }
    let matches = files.filter { $0.url.hls4 == current.absoluteString }
    guard let file = matches.first(where: { $0.honestQualityLabel == quality }) ?? matches.first else { return nil }
    for value in [file.url.hls2, file.url.hls] {
      guard let url = URL(string: value), let scheme = url.scheme, ["https", "http"].contains(scheme),
            url.host != nil, !files.contains(where: { $0.url.hls4 == value }) else { continue }
      return url
    }
    return nil
  }
}

/// Stable key used as the task description so we can re-associate background
/// tasks with their metadata after an app relaunch.
enum HLSDownloadKey {
  static func make(for meta: DownloadMeta) -> String {
    "\(meta.id)|\(meta.metadata.video.map(String.init) ?? "-")|\(meta.metadata.season.map(String.init) ?? "-")"
  }
}

#if os(iOS) || os(visionOS) || os(macOS)
#if canImport(UIKit)
import UIKit
#endif

/// A few seconds of background execution for work that must finish before the system
/// suspends the app again (`beginBackgroundTask`). `end()` gives them back.
@MainActor
final class BackgroundWork {
#if canImport(UIKit)
  private var identifier = UIBackgroundTaskIdentifier.invalid

  init(_ name: String) {
    identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
      MainActor.assumeIsolated { self?.end() }
    }
  }

  func end() {
    guard identifier != .invalid else { return }
    UIApplication.shared.endBackgroundTask(identifier)
    identifier = .invalid
  }
#else
  // A Mac app is not suspended behind the viewer's back: nothing to ask for.
  init(_ name: String) {}
  func end() {}
#endif
}

/// Main actor, its delegate methods too: the session is made with `delegateQueue: .main`.
/// `AVAssetDownloadDelegate` cannot say so, hence `@preconcurrency` — the compiler checks on
/// entry to each method that it is on the main actor. They are not `nonisolated` with a hop:
/// `AVMediaSelection` is not `Sendable`, so it cannot be carried to another turn.
@MainActor
public final class HLSAssetDownloadManager: NSObject, ObservableObject, @preconcurrency AVAssetDownloadDelegate {

  /// In-flight downloads keyed by `HLSDownloadKey`.
  @Published public private(set) var activeDownloads: [HLSActiveDownload] = []
  /// Downloads whose background task didn't survive a force-quit — shown so the user can re-download.
  @Published public private(set) var interrupted: [HLSInterruptedDownload] = []
  /// Last download failure reason, surfaced to the user so a failed download isn't silent.
  @Published public var lastError: String?

  private let store: HLSDownloadsStore
  /// The frame a download stays within (Settings › Downloads › Quality, or the quality
  /// it was asked at), or nil for the sharpest rung.
  private let maxResolutionProvider: @MainActor (DownloadMeta) -> CGSize?
  /// Downloads (`HLSDownloadKey`) that wait for Wi‑Fi rather than use cellular
  /// (Settings › Downloads › Cellular), for their retries too, after a relaunch as well.
  private lazy var wifiOnlyKeys = Set(readPending().filter { $0.isWiFiOnly != false }.map(\.key))

  /// Notification hooks (mirrors the mp4 path). Optional so macOS / tests can omit.
  public var onDownloadFinished: (@MainActor (DownloadMeta) -> Void)?
  public var onDownloadFailed: (@MainActor (DownloadMeta, NSError?) -> Void)?
  /// Another source's stream has to start over: its address was for that one start and is not
  /// kept, so it is asked for again.
  public var onNeedsFreshLink: (@MainActor (DownloadMeta) -> Void)?

  // Per-running-task state.
  private struct TaskContext {
    let meta: DownloadMeta
    let hlsURL: URL
    let retryCount: Int
    var downloadURL: URL?      // the .movpkg location handed to us by the delegate
    // Aggregate progress across every media selection (video + each audio track + subtitles): the
    // delegate reports progress PER selection (each restarts from 0), so we keep the latest fraction
    // of each and average over the total, instead of showing one selection's progress and resetting.
    var totalSelections: Int = 1
    var selectionFractions: [String: Double] = [:]
    /// Loaded once at launch so progress callbacks can key selections without deprecated sync APIs.
    var audibleGroup: AVMediaSelectionGroup?
    var legibleGroup: AVMediaSelectionGroup?
    // Speed (from the .movpkg growing on disk) + ETA (from the progress rate).
    var lastBytes: Int64 = 0
    var lastBytesTime: Date?
    var speed: Double = 0
    var lastProgress: Float = 0
    var lastProgressTime: Date?
    var remaining: TimeInterval?
  }
  private var contexts: [Int: TaskContext] = [:]   // keyed by task.taskIdentifier
  /// The live task of each download, by `HLSDownloadKey` — what pause / resume act on.
  private var tasks: [String: AVAggregateAssetDownloadTask] = [:]
  // A replacement is cancellable even while AVFoundation is still loading its playlist.
  private var replacements: [String: Task<Void, Never>] = [:]

  /// The background session's identifier, for the app delegate to route its wake-up here.
  public static let sessionIdentifier = "com.piratic.hlsDownloadSession"

  /// Stored by the app delegate when the system wakes the app for this session's events
  /// (`application(_:handleEventsForBackgroundURLSession:completionHandler:)`); called once
  /// the session says it delivered them all.
  public var backgroundCompletionHandler: (() -> Void)?
  /// kino.pub rate-limits (HTTP 429) aggressive HLS downloads; we retry with backoff this many times.
  private let maxRetries = 5

  /// Persisted record of an in-flight download so it can be resumed (background task survived) or
  /// re-offered (force-quit) after a relaunch — the system keeps the task, but the meta lives only in
  /// memory, so without this the delegate can't recover it.
  private struct PendingHLSDownload: Codable, Equatable, Sendable {
    let key: String
    let meta: DownloadMeta
    let hlsURLString: String
    var retryCount: Int
    /// Relative path of the partial `.movpkg` (once the system hands us a location) so we can delete
    /// it on cleanup.
    var partialRelativePath: String?
    /// The viewer paused it. Optional so older entries decode.
    var isPaused: Bool?
    /// Must not use cellular. Nil in entries from before it was kept: treated as Wi‑Fi only.
    var isWiFiOnly: Bool?
  }

  private let pendingFileURL: URL = {
    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    return documents.appendingPathComponent("hlsPendingDownloads.plist")
  }()

  private func readPending() -> [PendingHLSDownload] {
    guard let data = try? Data(contentsOf: pendingFileURL),
          let decoded = try? PropertyListDecoder().decode([PendingHLSDownload].self, from: data) else { return [] }
    return decoded
  }

  private func writePending(_ items: [PendingHLSDownload]) {
    guard !DownloadsReadOnly.isOn else { return }
    if let data = try? PropertyListEncoder().encode(items) { try? data.write(to: pendingFileURL) }
  }

  private func savePending(_ entry: PendingHLSDownload) {
    var items = readPending()
    items.removeAll { $0.key == entry.key }
    items.append(entry)
    writePending(items)
  }

  private func removePending(key: String) {
    var items = readPending()
    let before = items.count
    items.removeAll { $0.key == key }
    if items.count != before { writePending(items) }
  }

  private func updatePendingPaused(key: String, paused: Bool) {
    var items = readPending()
    guard let idx = items.firstIndex(where: { $0.key == key }) else { return }
    items[idx].isPaused = paused
    writePending(items)
  }

  private func updatePendingPartial(key: String, relativePath: String) {
    var items = readPending()
    guard let idx = items.firstIndex(where: { $0.key == key }) else { return }
    items[idx].partialRelativePath = relativePath
    writePending(items)
  }

  /// Deletes the partial `.movpkg` left behind by an interrupted download, if its location was recorded.
  private func deletePartial(_ entry: PendingHLSDownload) {
    guard let relativePath = entry.partialRelativePath else { return }
    let url = HLSDownloadsStore.homeURL(relativePath)
    store.removeBundle(at: url)
  }

  public init(store: HLSDownloadsStore,
              maxResolutionProvider: @escaping @MainActor (DownloadMeta) -> CGSize? = { _ in nil }) {
    self.store = store
    self.maxResolutionProvider = maxResolutionProvider
    super.init()
    // `session` is left genuinely lazy: constructing an AVAssetDownloadURLSession with a
    // background identifier is an XPC round trip to nsurlsessiond (~20-25ms measured on the
    // simulator, likely more on device) on the main thread, since `AppContext.shared` — which
    // owns this instance — is resolved synchronously on the main thread before the first frame.
    // `restorePendingDownloads()` is what actually needs the session to reattach background
    // tasks, and it's deferred off that path (see its call site in `AppContext.shared`).
  }

  private lazy var session: AVAssetDownloadURLSession = {
    let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
    // Not discretionary: a download the viewer asked for runs now, not when the system
    // finds the phone on Wi‑Fi and power. Launch events: the app is woken (relaunched if
    // the system had ended it) to hear a download finished, so the asset is recorded and
    // the next queued one starts while the app stays in the background.
    config.isDiscretionary = false
    config.sessionSendsLaunchEvents = true
    config.allowsCellularAccess = true
    return AVAssetDownloadURLSession(configuration: config,
                                     assetDownloadDelegate: self,
                                     delegateQueue: .main)
  }()

  /// Reconnects to the background session so the system delivers its pending events —
  /// what Apple asks of an app woken by `handleEventsForBackgroundURLSession`.
  public func connect() {
    guard !DownloadsReadOnly.isOn else { return }
    _ = session
  }

  /// What another source's stream is asked with, by download key.
  private struct SourceRequest {
    let headers: [String: String]
    let maxSize: CGSize?
  }
  private var sourceRequests: [String: SourceRequest] = [:]

  /// The error for the log: of the viewer's own server only its code, the text repeats the
  /// address.
  private static func logged(_ error: any Error, _ meta: DownloadMeta) -> String {
    guard meta.source?.isOwnServer == true else { return "\(error)" }
    let error = error as NSError
    return "\(error.domain) \(error.code)"
  }

  // MARK: - Public API

  /// Starts (or no-ops if already running) an HLS download of `hlsURL` for `meta`, returning what
  /// happened so the caller can tell the user (including *why* it didn't start).
  /// - Parameter reportsFailure: false when the caller has somewhere else to go if this
  ///   refuses (the mp4): a refusal then posts no «Не удалось загрузить», as the download
  ///   goes on another way.
  @discardableResult
  public func startDownload(meta: DownloadMeta, hlsURL: URL, startPaused: Bool = false,
                            reportsFailure: Bool = true,
                            allowsCellular: Bool = true,
                            headers: [String: String] = [:],
                            maxSize: CGSize? = nil) async -> HLSDownloadStartResult {
    guard !DownloadsReadOnly.isOn else { return .failed("Downloads are read-only in a test copy") }
    let key = HLSDownloadKey.make(for: meta)
    sourceRequests[key] = meta.source == nil ? nil : SourceRequest(headers: headers, maxSize: maxSize)
    if allowsCellular { wifiOnlyKeys.remove(key) } else { wifiOnlyKeys.insert(key) }

    // Already downloading?
    if activeDownloads.contains(where: { $0.id == key }) {
      Logger.kit.debug("[HLS] download already active for key \(key)")
      return .alreadyDownloading
    }
    // Already downloaded?
    if store.asset(forId: meta.id, video: meta.metadata.video, season: meta.metadata.season) != nil {
      Logger.kit.debug("[HLS] asset already downloaded for key \(key)")
      return .alreadyDownloaded
    }
    return await launch(meta: meta, hlsURL: hlsURL, retryCount: 0, startPaused: startPaused,
                        reportsFailure: reportsFailure)
      ? .started
      : .failed(lastError ?? "Couldn't start download".localized)
  }

  /// Builds and resumes an aggregate download. Attempts 0…maxRetries-2 grab the audio (озвучки) and
  /// subtitles in the viewer's languages (`DownloadTrackFilter`); the final attempt narrows to the preferred selection (video + default audio) so
  /// a heavily rate-limited title can still complete rather than failing outright.
  @discardableResult
  private func launch(meta: DownloadMeta, hlsURL: URL, retryCount: Int,
                      after delay: TimeInterval = 0, startPaused: Bool = false,
                      reportsFailure: Bool = true) async -> Bool {
    let key = HLSDownloadKey.make(for: meta)
    guard !Task.isCancelled else { return false }
    // Waiting for Wi‑Fi is the asset's own option: the task holds until it is there.
    var assetOptions: [String: Any] = wifiOnlyKeys.contains(key) ? [AVURLAssetAllowsCellularAccessKey: false] : [:]
    let request = sourceRequests[key]
    if let headers = request?.headers, !headers.isEmpty { assetOptions["AVURLAssetHTTPHeaderFieldsKey"] = headers }
    let asset = AVURLAsset(url: hlsURL, options: assetOptions.isEmpty ? nil : assetOptions)
    let narrow = retryCount >= maxRetries - 1

    let preferred: AVMediaSelection
    do {
      preferred = try await asset.load(.preferredMediaSelection)
    } catch {
      guard !Task.isCancelled else { return false }
      Logger.kit.error("[HLS] failed to load preferredMediaSelection for key \(key): \(Self.logged(error, meta))")
      activeDownloads.removeAll(where: { $0.id == key })
      lastError = String(format: "Couldn't start downloading “%@” (the server didn't return a valid HLS stream).".localized,
                         meta.notificationTitle)
      removePending(key: key)
      if reportsFailure { onDownloadFailed?(meta, error as NSError) }
      return false
    }

    let audibleGroup = try? await asset.loadMediaSelectionGroup(for: .audible)
    let legibleGroup = try? await asset.loadMediaSelectionGroup(for: .legible)

    guard !Task.isCancelled else { return false }
    var mediaSelections: [AVMediaSelection] = []
    if !narrow, let baseSelection = preferred.mutableCopy() as? AVMutableMediaSelection {
      let wanted = DownloadTrackFilter()
      let groups: [(AVMediaSelectionGroup, [AVMediaSelectionOption])] = [
        audibleGroup.map { ($0, wanted.audio($0.options)) },
        legibleGroup.map { ($0, wanted.subtitles($0.options)) },
      ].compactMap { $0 }
      for (group, options) in groups {
        for option in options {
          guard let selection = baseSelection.mutableCopy() as? AVMutableMediaSelection else { continue }
          selection.select(option, in: group)
          mediaSelections.append(selection)
        }
      }
    }
    // Always include the preferred selection (video + default tracks).
    mediaSelections.append(preferred)

    var options: [String: Any] = [:]
    if let frame = meta.source == nil ? maxResolutionProvider(meta) : request?.maxSize {
      // The rung by the master's own ladder; a guess from the height when it can't be read.
      let ladder = await Self.ladder(hlsURL, headers: request?.headers ?? [:])
      if let bitrate = HLSLadderCap.downloadBitRate(for: ladder, maxSize: frame) {
        options[AVAssetDownloadTaskMinimumRequiredMediaBitrateKey] = Int(bitrate)
      } else if ladder.isEmpty {
        let height = Int(frame.height)
        options[AVAssetDownloadTaskMinimumRequiredMediaBitrateKey] = max(800_000, (height / 360) * 2_000_000)
      }
    }
    guard !Task.isCancelled else { return false }

    guard let task = session.aggregateAssetDownloadTask(with: asset,
                                                        mediaSelections: mediaSelections,
                                                        assetTitle: meta.localizedTitle,
                                                        assetArtworkData: nil,
                                                        options: options.isEmpty ? nil : options) else {
      Logger.kit.error("[HLS] failed to create aggregate download task for key \(key)")
      activeDownloads.removeAll(where: { $0.id == key })
      lastError = String(format: "Couldn't start downloading “%@” (the server didn't return a valid HLS stream).".localized,
                         meta.notificationTitle)
      removePending(key: key)
      if reportsFailure { onDownloadFailed?(meta, nil) }
      return false
    }

    let startPaused = startPaused || activeDownloads.first(where: { $0.id == key })?.isPaused == true
    task.taskDescription = key
    // A retry after 429 waits in the session, not in the app: a `Task.sleep` here never
    // woke up once the app was suspended in the background, and the download stalled.
    if delay > 0 { task.earliestBeginDate = Date().addingTimeInterval(delay) }
    tasks[key] = task
    var context = TaskContext(meta: meta, hlsURL: hlsURL, retryCount: retryCount)
    context.totalSelections = max(1, mediaSelections.count)
    context.audibleGroup = audibleGroup
    context.legibleGroup = legibleGroup
    contexts[task.taskIdentifier] = context
    // Persist so a relaunch can resume (task survived) or re-offer (force-quit) this download.
    // Another source's address holds a key of its own and serves one start only: not kept.
    let kept = meta.source.map { "\(DownloadMeta.sourceScheme)://\($0.id)" } ?? hlsURL.absoluteString
    savePending(PendingHLSDownload(key: key, meta: meta, hlsURLString: kept,
                                   retryCount: retryCount, partialRelativePath: nil,
                                   isPaused: startPaused, isWiFiOnly: wifiOnlyKeys.contains(key)))
    interrupted.removeAll { $0.id == key }
    if let idx = activeDownloads.firstIndex(where: { $0.id == key }) {
      activeDownloads[idx].progress = 0   // keep the row visible across retries
      activeDownloads[idx].isWaitingToRetry = delay > 0
      activeDownloads[idx].isPaused = startPaused
    } else {
      activeDownloads.append(HLSActiveDownload(id: key, meta: meta, progress: 0,
                                               isPaused: startPaused, isWaitingToRetry: delay > 0))
    }
    // A created task is suspended until resumed: a queued download (one at a time) waits so.
    if !startPaused { task.resume() }
    lastError = nil
    Logger.kit.debug("[HLS] started download for key \(key) (attempt \(retryCount + 1), narrow: \(narrow))")
    return true
  }

  /// Master playlists read for a rung, by URL, for this launch.
  private static var ladders: [URL: [HLSLadderCap.Variant]] = [:]

  private static func ladder(_ url: URL, headers: [String: String]) async -> [HLSLadderCap.Variant] {
    if let known = ladders[url] { return known }
    var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 10)
    request.setValue("application/vnd.apple.mpegurl", forHTTPHeaderField: "Accept")
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    guard let (data, _) = try? await URLSession.shared.data(for: request),
          let text = String(data: data, encoding: .utf8) else { return [] }
    let variants = HLSLadderCap.variants(inMaster: text)
    ladders[url] = variants
    return variants
  }

  /// Cancels an in-flight download for the given key and deletes what it fetched.
  public func cancelDownload(key: String) {
    replacements.removeValue(forKey: key)?.cancel()
    if let task = tasks.removeValue(forKey: key) {
      contexts[task.taskIdentifier] = nil
      task.taskDescription = nil
      task.cancel()
    }
    activeDownloads.removeAll { $0.id == key }
    if let entry = readPending().first(where: { $0.key == key }) { deletePartial(entry) }
    removePending(key: key)
  }

  private func replace(_ meta: DownloadMeta, key: String, url: URL, retryCount: Int, delay: TimeInterval = 0) {
    if url.scheme == DownloadMeta.sourceScheme {
      activeDownloads.removeAll { $0.id == key }
      removePending(key: key)
      onNeedsFreshLink?(meta)
      return
    }
    // Only a wait after 429 counts as one: it halves how many downloads run at once.
    if delay > 0, let index = activeDownloads.firstIndex(where: { $0.id == key }) {
      activeDownloads[index].isWaitingToRetry = true
    }
    replacements[key] = Task { @MainActor [weak self] in
      guard let self, !Task.isCancelled else { return }
      let work = BackgroundWork("HLS retry")
      defer {
        work.end()
        if !Task.isCancelled { self.replacements[key] = nil }
      }
      _ = await self.launch(meta: meta, hlsURL: url, retryCount: retryCount, after: delay)
    }
  }

  /// Pauses a download: its task is suspended, keeping everything fetched so far.
  public func pauseDownload(key: String) {
    guard let idx = activeDownloads.firstIndex(where: { $0.id == key }) else { return }
    tasks[key]?.suspend()
    activeDownloads[idx].isPaused = true
    activeDownloads[idx].speed = 0
    activeDownloads[idx].remaining = nil
    updatePendingPaused(key: key, paused: true)
  }

  /// Continues a paused (or queued) download.
  public func resumeDownload(key: String) {
    guard activeDownloads.contains(where: { $0.id == key }) else { return }
    // A task the session already ended (failed or cancelled while suspended) ignores
    // `resume()`: Continue did nothing (Sasha 2026-12-13). Such a one starts again.
    if let task = tasks[key], task.state == .suspended || task.state == .running {
      task.resume()
    } else if replacements[key] == nil, let entry = readPending().first(where: { $0.key == key }), let url = URL(string: entry.hlsURLString) {
      // No task to resume (it did not survive, or has ended): fetch again.
      if let stale = tasks.removeValue(forKey: key) {
        contexts[stale.taskIdentifier] = nil
        stale.taskDescription = nil
      }
      deletePartial(entry)
      replace(entry.meta, key: key, url: url, retryCount: entry.retryCount)
    }
    // The row is gone when the stream has to be asked for anew (`onNeedsFreshLink`).
    if let idx = activeDownloads.firstIndex(where: { $0.id == key }) { activeDownloads[idx].isPaused = false }
    updatePendingPaused(key: key, paused: false)
  }

  /// Pauses every running download.
  public func pauseAll() {
    for download in activeDownloads where !download.isPaused {
      pauseDownload(key: download.id)
    }
  }

  /// After a relaunch: reattach any background task that survived (resume — rebuild its context so the
  /// delegate keeps reporting progress and persists on completion), and surface any whose task didn't
  /// survive a force-quit as `interrupted` so the user can re-download. Metadata comes from the
  /// persisted pending store (the system only gives us back the `taskDescription` key).
  public func restorePendingDownloads() {
    guard !DownloadsReadOnly.isOn else { return }
    let pending = readPending()
    // Reclaim orphaned .movpkg bundles left by failed/cancelled/retried downloads — keeping anything
    // still tracked (saved downloads + in-flight/interrupted partials).
    let keepPartials = Set(pending.compactMap { $0.partialRelativePath })
    // Not beside another copy of the app, whose downloads these are too.
    if !DownloadsCleanup.isHeld {
      DispatchQueue.global(qos: .utility).async { [store] in
        store.sweepOrphans(keepRelativePaths: keepPartials)
      }
    }
    guard !pending.isEmpty else { return }

    session.getAllTasks { @Sendable [weak self] tasks in
      DispatchQueue.main.async {
        guard let self else { return }
        var liveTasksByKey: [String: AVAggregateAssetDownloadTask] = [:]
        for task in tasks {
          if let aggregate = task as? AVAggregateAssetDownloadTask, let key = aggregate.taskDescription {
            liveTasksByKey[key] = aggregate
          }
        }
        var interruptedNow: [HLSInterruptedDownload] = []
        for entry in self.readPending() where self.replacements[entry.key] == nil && self.tasks[entry.key] == nil {
          // Completed in the background while we were away → already in the store; drop the pending row.
          if self.store.asset(forId: entry.meta.id,
                              video: entry.meta.metadata.video,
                              season: entry.meta.metadata.season) != nil {
            self.removePending(key: entry.key)
            continue
          }
          if let task = liveTasksByKey[entry.key], let url = URL(string: entry.hlsURLString) {
            // Background task survived → rebuild context so progress + completion resume.
            if self.contexts[task.taskIdentifier] == nil {
              self.contexts[task.taskIdentifier] = Self.context(from: entry, url: url)
            }
            self.tasks[entry.key] = task
            let paused = entry.isPaused == true
            if !paused, task.state == .suspended { task.resume() }
            if !self.activeDownloads.contains(where: { $0.id == entry.key }) {
              self.activeDownloads.append(HLSActiveDownload(id: entry.key, meta: entry.meta, progress: 0,
                                                            isPaused: paused))
            }
          } else {
            // No live task (force-quit) → can't resume; offer a re-download.
            interruptedNow.append(HLSInterruptedDownload(id: entry.key, meta: entry.meta))
          }
        }
        self.interrupted = interruptedNow
      }
    }
  }

  /// A task's context rebuilt from its persisted record — after the system relaunched the
  /// app for this session's events, the in-memory one is gone. Without the `.movpkg`
  /// location (handed over only once, when the download began) a finished download was
  /// reported as "no file produced" and never saved.
  private static func context(from entry: PendingHLSDownload, url: URL) -> TaskContext {
    var context = TaskContext(meta: entry.meta, hlsURL: url, retryCount: entry.retryCount)
    if let relative = entry.partialRelativePath {
      context.downloadURL = HLSDownloadsStore.homeURL(relative)
    }
    return context
  }

  /// The task's context: in memory, or rebuilt from the pending record by its key.
  private func context(for task: URLSessionTask) -> TaskContext? {
    if let context = contexts[task.taskIdentifier] { return context }
    guard let key = task.taskDescription,
          tasks[key] == nil || tasks[key]?.taskIdentifier == task.taskIdentifier,
          let entry = readPending().first(where: { $0.key == key }),
          let url = URL(string: entry.hlsURLString) else { return nil }
    let context = Self.context(from: entry, url: url)
    contexts[task.taskIdentifier] = context
    if let aggregate = task as? AVAggregateAssetDownloadTask { tasks[key] = aggregate }
    if !activeDownloads.contains(where: { $0.id == key }) {
      activeDownloads.append(HLSActiveDownload(id: key, meta: entry.meta, progress: 0, isPaused: entry.isPaused == true))
    }
    return context
  }

  /// A stable identifier for a media selection (its chosen audio + subtitle options), so progress
  /// callbacks for the same selection update one bucket instead of creating a new one each time.
  private static func selectionKey(for selection: AVMediaSelection,
                                   audible: AVMediaSelectionGroup?,
                                   legible: AVMediaSelectionGroup?) -> String {
    let audio = audible.flatMap { selection.selectedMediaOption(in: $0)?.displayName } ?? "-"
    let subs = legible.flatMap { selection.selectedMediaOption(in: $0)?.displayName } ?? "-"
    return "\(audio)|\(subs)"
  }

  // MARK: - AVAssetDownloadDelegate

  /// Gives us the local `.movpkg` location. Apple: persist the RELATIVE path and
  /// do not move the bundle.
  public func urlSession(_ session: URLSession,
                         aggregateAssetDownloadTask: AVAggregateAssetDownloadTask,
                         willDownloadTo location: URL) {
    Logger.kit.debug("[HLS] willDownloadTo \(location.relativePath)")
    _ = context(for: aggregateAssetDownloadTask)
    contexts[aggregateAssetDownloadTask.taskIdentifier]?.downloadURL = location
    if let key = aggregateAssetDownloadTask.taskDescription {
      updatePendingPartial(key: key, relativePath: HLSDownloadsStore.homeRelativePath(of: location))
    }
  }

  /// Progress for the currently-downloading media selection.
  public func urlSession(_ session: URLSession,
                         aggregateAssetDownloadTask: AVAggregateAssetDownloadTask,
                         didLoad timeRange: CMTimeRange,
                         totalTimeRangesLoaded loadedTimeRanges: [NSValue],
                         timeRangeExpectedToLoad: CMTimeRange,
                         for mediaSelection: AVMediaSelection) {
    let id = aggregateAssetDownloadTask.taskIdentifier
    guard var ctx = context(for: aggregateAssetDownloadTask) else { return }

    var loadedSeconds = 0.0
    for value in loadedTimeRanges {
      loadedSeconds += CMTimeGetSeconds(value.timeRangeValue.duration)
    }
    let expected = CMTimeGetSeconds(timeRangeExpectedToLoad.duration)
    guard expected > 0 else { return }

    // Record THIS selection's fraction, then average across all selections so the bar climbs smoothly
    // 0→100 over the whole container instead of resetting each time a new track starts downloading.
    ctx.selectionFractions[Self.selectionKey(for: mediaSelection,
                                             audible: ctx.audibleGroup,
                                             legible: ctx.legibleGroup)] = min(1.0, loadedSeconds / expected)
    let denominator = Double(max(ctx.totalSelections, ctx.selectionFractions.count))
    let averaged = Float(min(1.0, ctx.selectionFractions.values.reduce(0, +) / denominator))
    // The task's own `progress` first: Apple's word for numeric progress, and what the
    // system's download Live Activity shows («3,08 ГБ из 4,07 ГБ»). The average above
    // weighs a dub track as much as the 4K video, so with a dozen audio and subtitle
    // selections the hero ring sat near empty at 75 % (Sasha's iPad, 2026-12-09). The
    // average stays for a task that reports no total.
    let taskProgress = aggregateAssetDownloadTask.progress
    let progress = taskProgress.totalUnitCount > 0
      ? Float(min(1.0, max(0, taskProgress.fractionCompleted)))
      : averaged

    let now = Date()
    // ETA from the progress rate (EMA + damp upward jumps — same idea as the mp4 path).
    if let last = ctx.lastProgressTime {
      let dt = now.timeIntervalSince(last)
      if dt >= 1.0, progress > ctx.lastProgress {
        let rate = Double(progress - ctx.lastProgress) / dt   // fraction / sec
        if rate > 0 {
          let raw = Double(1 - progress) / rate
          if let previous = ctx.remaining, previous > 0 {
            var next = previous * 0.6 + raw * 0.4
            if next > previous * 2, progress > 0.2 { next = previous * 1.25 }
            if progress >= 0.5 { next = min(next, previous) }
            ctx.remaining = max(0, next)
          } else {
            ctx.remaining = raw
          }
        }
        ctx.lastProgress = progress
        ctx.lastProgressTime = now
      }
    } else {
      ctx.lastProgress = progress
      ctx.lastProgressTime = now
    }
    // Speed from the .movpkg growing on disk, sampled every ~2s (enumerating the bundle isn't free).
    if let location = ctx.downloadURL,
       ctx.lastBytesTime == nil || now.timeIntervalSince(ctx.lastBytesTime ?? now) >= 2.0 {
      let bytes = HLSDownloadsStore.directorySize(at: location)
      if let lastTime = ctx.lastBytesTime {
        let dt = now.timeIntervalSince(lastTime)
        if dt > 0 {
          let instant = max(0, Double(bytes - ctx.lastBytes) / dt)
          ctx.speed = ctx.speed > 0 ? (ctx.speed * 0.7 + instant * 0.3) : instant
        }
      }
      ctx.lastBytes = bytes
      ctx.lastBytesTime = now
    }
    contexts[id] = ctx

    if let key = aggregateAssetDownloadTask.taskDescription,
       let idx = activeDownloads.firstIndex(where: { $0.id == key }) {
      activeDownloads[idx].progress = progress
      activeDownloads[idx].speed = ctx.speed
      activeDownloads[idx].remaining = ctx.remaining
      activeDownloads[idx].isWaitingToRetry = false
    }
  }

  /// Completion. On success persist a record (relative path); on failure notify.
  public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let id = task.taskIdentifier
    guard let ctx = context(for: task) else { return }
    let key = task.taskDescription ?? HLSDownloadKey.make(for: ctx.meta)
    contexts[id] = nil
    if tasks[key]?.taskIdentifier == id { tasks[key] = nil }

    if let error = error as NSError? {
      if let partial = ctx.downloadURL { store.removeBundle(at: partial) }
      if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
        activeDownloads.removeAll(where: { $0.id == key })
        removePending(key: key)
        return
      }
      if let url = HLSDownloadRecovery.muxedURL(after: error, current: ctx.hlsURL,
                                                files: ctx.meta.files, quality: ctx.meta.quality) {
        Logger.kit.notice("[HLS] missing segment for key \(key), trying muxed audio once")
        replace(ctx.meta, key: key, url: url, retryCount: ctx.retryCount + 1)
        return
      }
      let rateLimited = error.code == -16845 || error.localizedDescription.contains("429")
      if rateLimited, ctx.retryCount < maxRetries {
        let delays: [TimeInterval] = [5, 15, 30, 60, 120]
        let seconds = delays[min(ctx.retryCount, delays.count - 1)]
        Logger.kit.error("[HLS] rate-limited (429) for key \(key); retry in \(seconds)s")
        replace(ctx.meta, key: key, url: ctx.hlsURL, retryCount: ctx.retryCount + 1, delay: seconds)
        return
      }
      // Another source's download is restarted by `DownloadsCenter`, with a limit of its own.
      if ctx.meta.source == nil, HLSDownloadRecovery.restartsAfterLostFile(error, attempt: ctx.retryCount) {
        Logger.kit.notice("[HLS] the package of key \(key) lost a file, starting it over")
        replace(ctx.meta, key: key, url: ctx.hlsURL, retryCount: ctx.retryCount + 1)
        return
      }
      Logger.kit.error("[HLS] download failed for key \(key): \(Self.logged(error, ctx.meta))")
      activeDownloads.removeAll(where: { $0.id == key })
      removePending(key: key)
      lastError = String(format: "“%@” failed to download: %@".localized,
                         ctx.meta.notificationTitle, error.localizedDescription)
      onDownloadFailed?(ctx.meta, error)
      return
    }

    activeDownloads.removeAll(where: { $0.id == key })
    guard let location = ctx.downloadURL else {
      Logger.kit.error("[HLS] download finished but no location for key \(key)")
      removePending(key: key)
      lastError = String(format: "“%@” failed to download (no file was produced).".localized,
                         ctx.meta.notificationTitle)
      onDownloadFailed?(ctx.meta, nil)
      return
    }

    let asset = HLSDownloadedAsset(meta: ctx.meta,
                                   relativePath: HLSDownloadsStore.homeRelativePath(of: location),
                                   downloadDate: Date())
    store.save(asset)
    removePending(key: key)
    Logger.kit.info("[HLS] download finished for key \(key)")
    onDownloadFinished?(ctx.meta)
  }

  /// The session delivered every event it held for the app; the system may suspend it again.
  public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    Logger.kit.debug("[HLS] background session finished events")
    let handler = backgroundCompletionHandler
    backgroundCompletionHandler = nil
    handler?()
  }

  // MARK: - Resume / re-download after relaunch

  /// Re-download an interrupted item from scratch (deleting any stale partial first).
  public func retryInterrupted(_ key: String) {
    guard interrupted.contains(where: { $0.id == key }) else { return }
    guard let entry = readPending().first(where: { $0.key == key }),
          let url = URL(string: entry.hlsURLString) else {
      interrupted.removeAll { $0.id == key }
      return
    }
    deletePartial(entry)
    interrupted.removeAll { $0.id == key }
    activeDownloads.append(HLSActiveDownload(id: key, meta: entry.meta, progress: 0))
    replace(entry.meta, key: key, url: url, retryCount: 0)
  }

  /// Drop an interrupted item and clean up its partial `.movpkg`.
  public func dismissInterrupted(_ key: String) {
    cancelDownload(key: key)
    interrupted.removeAll { $0.id == key }
  }
}

#else

// tvOS (no AVAssetDownloadURLSession): no-op shim with the same public surface so
// shared code compiles.
@MainActor
public final class HLSAssetDownloadManager: ObservableObject {

  @Published public private(set) var activeDownloads: [HLSActiveDownload] = []
  @Published public private(set) var interrupted: [HLSInterruptedDownload] = []
  @Published public var lastError: String?

  public var onDownloadFinished: (@MainActor (DownloadMeta) -> Void)?
  public var onDownloadFailed: (@MainActor (DownloadMeta, NSError?) -> Void)?
  /// Another source's stream has to start over: its address was for that one start and is not
  /// kept, so it is asked for again.
  public var onNeedsFreshLink: (@MainActor (DownloadMeta) -> Void)?

  public init(store: HLSDownloadsStore,
              maxResolutionProvider: @escaping @MainActor (DownloadMeta) -> CGSize? = { _ in nil }) {}

  @discardableResult
  public func startDownload(meta: DownloadMeta, hlsURL: URL, startPaused: Bool = false,
                            reportsFailure: Bool = true,
                            allowsCellular: Bool = true,
                            headers: [String: String] = [:],
                            maxSize: CGSize? = nil) async -> HLSDownloadStartResult {
    Logger.kit.debug("[HLS] HLS downloads are not supported on this platform; ignoring.")
    return .failed("HLS downloads are not supported on this platform.")
  }

  public var backgroundCompletionHandler: (() -> Void)?
  public static let sessionIdentifier = "com.piratic.hlsDownloadSession"

  public func connect() {}

  public func cancelDownload(key: String) {}

  public func pauseDownload(key: String) {}

  public func resumeDownload(key: String) {}

  public func pauseAll() {}

  public func restorePendingDownloads() {}

  public func retryInterrupted(_ key: String) {}

  public func dismissInterrupted(_ key: String) {}
}

#endif

#if os(iOS) || os(visionOS) || os(macOS)
/// **What a download keeps of a stream's tracks** (Settings › Downloads › Languages).
///
/// - Audio: every dub in the download's audio languages — playback's audio and subtitle
///   languages until changed (whoever reads English subtitles may well want the English
///   original). Nothing matches → all. (Narrowing audio still avoids 429s from grabbing
///   every dub — Sasha, 2026-11-16.)
/// - Subtitles: **all** legible options by default — offline playback keeps every
///   language the master lists (KP-91); or the chosen languages and the dubs' own.
/// The stream's default selection is always added on top by the caller.
struct DownloadTrackFilter {
  let audioLanguages: Set<String>
  /// Nil: every subtitle.
  let subtitleLanguages: Set<String>?

  @MainActor
  init() {
    self.init(audio: DownloadLanguages.audio, subtitles: DownloadLanguages.subtitles)
  }

  init(audio: [String], subtitles: [String]?) {
    let system = Locale.preferredLanguages.map(Self.base)
    let audio = audio.isEmpty ? system : audio.map(Self.base)
    audioLanguages = Set(audio)
    subtitleLanguages = subtitles.map { Set($0.map(Self.base)) }
  }

  func audio(_ options: [AVMediaSelectionOption]) -> [AVMediaSelectionOption] {
    let kept = options.filter { audioLanguages.contains(Self.base($0.renditionLanguageCode)) }
    return kept.isEmpty ? options : kept
  }

  func subtitles(_ options: [AVMediaSelectionOption]) -> [AVMediaSelectionOption] {
    guard let subtitleLanguages else { return options }
    return options.filter { subtitleLanguages.contains(Self.base($0.renditionLanguageCode)) }
  }

  /// "ru-RU", "ru" and "rus" read as one language; Norwegian "nb"/"no" too.
  static func base(_ code: String) -> String {
    let language = Locale.Language(identifier: code).languageCode?.identifier(.alpha2)
      ?? Locale.Language(identifier: code).languageCode?.identifier
      ?? code.lowercased()
    return language == "nb" || language == "nn" ? "no" : language
  }
}
#endif
