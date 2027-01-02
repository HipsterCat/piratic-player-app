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
#if os(macOS)
import AppKit
#endif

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
  /// The last attempt broke off; the next one is set for `retryAt`.
  public var isWaitingToRetry: Bool
  public var retryAt: Date?
  /// It broke off because the source asked to slow down (429).
  public var isRateLimited = false

  public init(id: String, meta: DownloadMeta, progress: Float, speed: Double = 0, remaining: TimeInterval? = nil,
              isPaused: Bool = false, isWaitingToRetry: Bool = false, retryAt: Date? = nil) {
    self.id = id
    self.meta = meta
    self.progress = progress
    self.speed = speed
    self.remaining = remaining
    self.isPaused = isPaused
    self.isWaitingToRetry = isWaitingToRetry
    self.retryAt = retryAt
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

  /// Why an attempt broke off, as far as trying again goes.
  enum Cause: Equatable {
    /// 429.
    case rateLimited
    /// 403 and the like: the signed link has run out, or Кинопаб refuses for now.
    case refused
    /// Silence, a lost connection, a server error, a transfer the system dropped.
    case broken
  }

  /// Nil when trying again cannot help: no space, or nothing there to download.
  static func cause(of error: NSError?) -> Cause? {
    guard let error else { return .broken }
    var chain: [NSError] = []
    var current: NSError? = error
    while let next = current, chain.count < 6 {
      chain.append(next)
      current = next.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    func has(_ domain: String, _ codes: Int...) -> Bool {
      chain.contains { $0.domain == domain && codes.contains($0.code) }
    }
    if has(NSPOSIXErrorDomain, Int(ENOSPC)) || has(NSCocoaErrorDomain, NSFileWriteOutOfSpaceError)
        || has(AVFoundationErrorDomain, AVError.Code.diskFull.rawValue) { return nil }
    if chain.contains(where: { $0.code == -16845 || $0.localizedDescription.contains("429") }) { return .rateLimited }
    if has("CoreMediaErrorDomain", -12660) || has(NSURLErrorDomain, NSURLErrorNoPermissionsToReadFile,
                                                  NSURLErrorUserAuthenticationRequired) { return .refused }
    // 404: another copy of the links may have it, the same one never will.
    if has("CoreMediaErrorDomain", -12938) || has(NSURLErrorDomain, NSURLErrorFileDoesNotExist) { return .refused }
    return .broken
  }

  /// The wait before try number `attempt + 1`, or nil once it has been tried enough. Short
  /// at first, then minutes, then hours: Кинопаб refuses for a while and lets go, and a
  /// download that gave up at the first refusal had to be pressed again and again (Sasha,
  /// 2027-01-01). Never at once: hurried repeats are what it refuses for.
  static func delay(_ cause: Cause, attempt: Int) -> TimeInterval? {
    let delays: [TimeInterval] = switch cause {
    case .rateLimited: [15, 30, 60, 120, 300, 900, 3600]
    case .refused, .broken: [10, 60, 300, 600, 3600, 6 * 3600]
    }
    return attempt >= 0 && attempt < delays.count ? delays[attempt] : nil
  }

  /// Whether what was fetched is worth going on from. A package goes on from its own folder
  /// with nothing asked twice (measured 2027-01-01 after 403, 429, 500 and a cancel), but
  /// only at the address it began with: a new link starts a new one. So the old address gets
  /// a few tries before what was fetched is given up for a fresh link: fewer when it refuses,
  /// as links seem tied to the network address they were asked from. `gained`: this attempt
  /// brought something.
  static func keepsPackage(after cause: Cause?, wasContinued: Bool, gained: Bool, attempt: Int) -> Bool {
    gained || (wasContinued && attempt < (cause == .refused ? 2 : 3))
  }

  /// Both links carry one dub: `hls` can be asked for any of them by number, `hls2` only has
  /// the first. So `audio`, the dub this download is for, goes first when it isn't the first.
  static func muxedURL(after error: NSError, current: URL, files: [FileInfo], quality: String?,
                       audio: Int? = nil) -> URL? {
    guard error.code == -12938 || error.localizedDescription.contains("HTTP 404") else { return nil }
    let matches = files.filter { $0.url.hls4 == current.absoluteString }
    guard let file = matches.first(where: { $0.honestQualityLabel == quality }) ?? matches.first else { return nil }
    let voiced = URL(string: file.url.hls).map { SingleVoiceStream.link($0, audio: audio).absoluteString }
    let links = voiced.map { $0 != file.url.hls ? [$0, file.url.hls2] : [file.url.hls2, $0] } ?? [file.url.hls2]
    for value in links {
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
  /// Кинопаб's file with fresh links: signed ones run out in about a day, and come from the
  /// API address that answers now. Nil when it can't be had.
  var freshFile: (@MainActor (DownloadMeta) async -> FileInfo?)?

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
    var estimate = DownloadTimeEstimate()
    /// It goes on from a package an earlier attempt left.
    var isContinued = false
    /// Progress at the first callback and now: what this attempt brought.
    var firstProgress: Float?
    var progress: Float = 0
    var gained: Bool { progress - (isContinued ? firstProgress ?? 0 : 0) > 0.002 }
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
  /// From this many refusals in a row on, only the video and its best dub are asked for: a
  /// playlist per track goes out at once, and no session setting spreads them (probe, 2027-01-01).
  private let narrowFrom = 4
  /// True once the downloads of the last run are listed: until then an empty list does not
  /// mean there are none.
  @Published public private(set) var isRestored = false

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
    /// Between two attempts: when the next one is.
    var retryAt: Date?
    /// The rung asked for: a package goes on at the one it began with.
    var bitrate: Int?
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

  /// The film with the one dub and the subtitles the player would open it with, then the
  /// dub's forced subtitles: each selection more is a playlist more to ask Кинопаб for.
  private func bestSelections(of meta: DownloadMeta, preferred: AVMediaSelection,
                              audible: AVMediaSelectionGroup?,
                              legible: AVMediaSelectionGroup?) -> [AVMediaSelection] {
    let profile = PlaybackSession.trackProfile(for: meta)
    let audio = audible?.options ?? []
    let subtitles = legible?.options ?? []
    let choice = OfflineTracks.best(audio: audio, subtitles: subtitles, apiTracks: meta.audioTracks) {
      PlaybackPreflight.shared.decision(for: meta, profile: profile, audioMenu: $0, subtitles: $1)
    }
    let texts: [Int?] = [choice.subtitle] + choice.forced.map(Optional.some)
    return texts.compactMap { text in
      guard let selection = preferred.mutableCopy() as? AVMutableMediaSelection else { return nil }
      if let audible, let index = choice.audio { selection.select(audio[index], in: audible) }
      if let legible, text != nil || legible.allowsEmptySelection {
        selection.select(text.map { subtitles[$0] }, in: legible)
      }
      return selection
    }
  }

  /// Builds and resumes an aggregate download with the best dub and its subtitles, or every
  /// one in the viewer's languages (`DownloadLanguages.onlyBest`, `DownloadTrackFilter`);
  /// `narrow` only the best dub, so a heavily rate-limited title can still complete.
  @discardableResult
  private func launch(meta: DownloadMeta, hlsURL: URL, retryCount: Int,
                      startPaused: Bool = false,
                      reportsFailure: Bool = true, narrow: Bool = false,
                      package: String? = nil) async -> Bool {
    let key = HLSDownloadKey.make(for: meta)
    guard !Task.isCancelled else { return false }
    // Waiting for Wi‑Fi is the asset's own option: the task holds until it is there.
    var assetOptions: [String: Any] = wifiOnlyKeys.contains(key) ? [AVURLAssetAllowsCellularAccessKey: false] : [:]
    let request = sourceRequests[key]
    if let headers = request?.headers, !headers.isEmpty { assetOptions["AVURLAssetHTTPHeaderFieldsKey"] = headers }
    let packageURL = package.map(HLSDownloadsStore.homeURL)
    let asset = AVURLAsset(url: packageURL ?? hlsURL, options: assetOptions.isEmpty ? nil : assetOptions)

    let preferred: AVMediaSelection
    do {
      preferred = try await asset.load(.preferredMediaSelection)
    } catch {
      guard !Task.isCancelled else { return false }
      Logger.kit.error("[HLS] failed to load preferredMediaSelection for key \(key): \(Self.logged(error, meta))")
      if let packageURL { store.removeBundle(at: packageURL) }
      // The playlist did not come: tried again later, like a transfer that broke off.
      if retryLater(meta, key: key, url: hlsURL, error: error as NSError, attempt: retryCount,
                    isPaused: startPaused) { return true }
      activeDownloads.removeAll(where: { $0.id == key })
      lastError = String(format: "Couldn't start downloading “%@” (the server didn't return a valid HLS stream).".localized,
                         meta.notificationTitle)
      removePending(key: key)
      if reportsFailure { onDownloadFailed?(meta, error as NSError) }
      return false
    }

    let audibleGroup = try? await asset.loadMediaSelectionGroup(for: .audible)
    // Before anything ranks a dub by name.
    if let audibleGroup { await RenditionNames.load(audibleGroup) }
    let legibleGroup = try? await asset.loadMediaSelectionGroup(for: .legible)

    guard !Task.isCancelled else { return false }
    var mediaSelections: [AVMediaSelection] = []
    if narrow || DownloadLanguages.onlyBest {
      let best = bestSelections(of: meta, preferred: preferred, audible: audibleGroup, legible: legibleGroup)
      mediaSelections = narrow ? Array(best.prefix(1)) : best
    } else if let baseSelection = preferred.mutableCopy() as? AVMutableMediaSelection {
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
      // Always include the preferred selection (video + default tracks).
      mediaSelections.append(preferred)
    }
    if mediaSelections.isEmpty { mediaSelections = [preferred] }

    var options: [String: Any] = [:]
    if packageURL != nil {
      if let bitrate = readPending().first(where: { $0.key == key })?.bitrate {
        options[AVAssetDownloadTaskMinimumRequiredMediaBitrateKey] = bitrate
      }
    } else if let frame = meta.source == nil ? maxResolutionProvider(meta) : request?.maxSize {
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
    tasks[key] = task
    var context = TaskContext(meta: meta, hlsURL: hlsURL, retryCount: retryCount)
    context.totalSelections = max(1, mediaSelections.count)
    context.audibleGroup = audibleGroup
    context.legibleGroup = legibleGroup
    context.downloadURL = packageURL
    context.isContinued = packageURL != nil
    contexts[task.taskIdentifier] = context
    // Persist so a relaunch can resume (task survived) or re-offer (force-quit) this download.
    // Another source's address holds a key of its own and serves one start only: not kept.
    let kept = meta.source.map { "\(DownloadMeta.sourceScheme)://\($0.id)" } ?? hlsURL.absoluteString
    savePending(PendingHLSDownload(key: key, meta: meta, hlsURLString: kept,
                                   retryCount: retryCount, partialRelativePath: package,
                                   isPaused: startPaused,
                                   bitrate: options[AVAssetDownloadTaskMinimumRequiredMediaBitrateKey] as? Int,
                                   isWiFiOnly: wifiOnlyKeys.contains(key)))
    interrupted.removeAll { $0.id == key }
    if let idx = activeDownloads.firstIndex(where: { $0.id == key }) {
      if package == nil { activeDownloads[idx].progress = 0 }   // the row stays across retries
      activeDownloads[idx].isWaitingToRetry = false
      activeDownloads[idx].retryAt = nil
      activeDownloads[idx].isRateLimited = false
      activeDownloads[idx].isPaused = startPaused
    } else {
      activeDownloads.append(HLSActiveDownload(id: key, meta: meta, progress: 0,
                                               isPaused: startPaused))
    }
    // A queued download (one at a time) waits suspended, but started first: a task never
    // started is started by the system itself as soon as the app quits («not resumed but client
    // disconnected, resuming it implicitly»), and the next launch logs «Failed to decode task
    // additional properties … requested key: 'root'» for it (2027-01-01).
    task.resume()
    if startPaused { task.suspend() }
#if os(macOS)
    if !startPaused { watchStart(of: task, key: key) }
    Logger.kit.notice("[HLS] task \(task.taskIdentifier) made, app active: \(NSApplication.shared.isActive), paused: \(startPaused)")
#endif
    lastError = nil
    Logger.kit.debug("[HLS] started download for key \(key) (attempt \(retryCount + 1), narrow: \(narrow))")
    return true
  }

#if os(macOS)
  /// **A download the Mac put off is made again.** The system at times takes a task of ours
  /// as one for a convenient moment, with `isDiscretionary` off, and held one for over an
  /// hour (Sasha's Mac, 2027-01-01; what it goes by is not known). A new task is judged anew:
  /// twice at most, and only one that has not had a byte in three minutes.
  private func watchStart(of task: AVAggregateAssetDownloadTask, key: String) {
    guard remade[key, default: 0] < 2 else { return }
    Task { @MainActor [weak self, weak task] in
      try? await Task.sleep(for: .seconds(180))
      guard let self, let task, self.tasks[key] === task, task.state == .running,
            task.countOfBytesReceived == 0, self.replacements[key] == nil,
            let row = self.activeDownloads.first(where: { $0.id == key }), !row.isPaused,
            let entry = self.readPending().first(where: { $0.key == key }), entry.meta.source == nil,
            let url = URL(string: entry.hlsURLString), DownloadHoldReason.current() == nil else { return }
      self.remade[key, default: 0] += 1
      Logger.kit.notice("[HLS] task \(task.taskIdentifier) had no byte in 3 min, made again")
      self.dropTask(key)
      self.wait(entry.meta, key: key, url: url, until: Date(), attempt: entry.retryCount,
                isRateLimited: false, isPaused: false, package: entry.partialRelativePath)
    }
  }

  private var remade: [String: Int] = [:]
#endif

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

  /// Sets the next attempt of a Кинопаб download that broke off, from what it has
  /// (`package`) or with fresh links. False when trying again cannot help, or was tried enough.
  private func retryLater(_ meta: DownloadMeta, key: String, url: URL, error: NSError?, attempt: Int,
                          isPaused: Bool = false, package: String? = nil) -> Bool {
    guard meta.source == nil, let cause = HLSDownloadRecovery.cause(of: error),
          let delay = HLSDownloadRecovery.delay(cause, attempt: attempt) else { return false }
    Logger.kit.notice("[HLS] \(DownloadFailureReason.codes(of: error), privacy: .public): try \(attempt + 2) in \(Int(delay)) s")
    wait(meta, key: key, url: url, until: Date().addingTimeInterval(delay), attempt: attempt + 1,
         isRateLimited: cause == .rateLimited, isRefused: cause == .refused, isPaused: isPaused, package: package)
    return true
  }

  /// Keeps the row and its record through the wait, and starts the next attempt.
  ///
  /// **The app itself waits.** A download task cannot: the system never sees the
  /// `earliestBeginDate` of an aggregate one and begins it at once (probe, 2027-01-01). An
  /// app suspended meanwhile starts what is due once it runs again: opened, woken by another
  /// transfer, or by the background refresh asked for then (`launchDue`).
  private func wait(_ meta: DownloadMeta, key: String, url: URL, until: Date, attempt: Int,
                    isRateLimited: Bool, isRefused: Bool = false, isPaused: Bool, package: String? = nil) {
    let before = readPending().first { $0.key == key }
    let package = package.flatMap { FileManager.default.fileExists(atPath: HLSDownloadsStore.homeURL($0).path) ? $0 : nil }
    savePending(PendingHLSDownload(key: key, meta: meta, hlsURLString: url.absoluteString, retryCount: attempt,
                                   partialRelativePath: package, isPaused: isPaused, retryAt: until,
                                   bitrate: package == nil ? nil : before?.bitrate,
                                   isWiFiOnly: wifiOnlyKeys.contains(key)))
    interrupted.removeAll { $0.id == key }
    var row = HLSActiveDownload(id: key, meta: meta, progress: 0, isPaused: isPaused,
                                isWaitingToRetry: true, retryAt: until)
    row.isRateLimited = isRateLimited
    if let index = activeDownloads.firstIndex(where: { $0.id == key }) {
      row.isPaused = isPaused || activeDownloads[index].isPaused
      if package != nil { row.progress = activeDownloads[index].progress }
      activeDownloads[index] = row
    } else {
      activeDownloads.append(row)
    }
    replacements[key]?.cancel()
    replacements[key] = Task { @MainActor [weak self] in
      guard let self else { return }
      guard let work = await Self.pause(until: until) else { return }
      if let package {
        _ = await self.launch(meta: meta, hlsURL: url, retryCount: attempt, package: package)
        work.end()
        if !Task.isCancelled, self.tasks[key] != nil { self.replacements[key] = nil }
        return
      }
      // Asked for after the wait: Кинопаб signs links for a time and an address.
      let fresh = await self.fresh(meta, url)
      guard !Task.isCancelled else { return work.end() }
      _ = await self.launch(meta: fresh.meta, hlsURL: fresh.url, retryCount: attempt,
                            narrow: (isRateLimited || isRefused) && attempt >= self.narrowFrom)
      work.end()
      // A launch that failed has put the next wait here.
      if !Task.isCancelled, self.tasks[key] != nil { self.replacements[key] = nil }
    }
  }

  private func fresh(_ meta: DownloadMeta, _ url: URL) async -> (meta: DownloadMeta, url: URL) {
    guard let file = await freshFile?(meta), let link = URL(string: file.url.hls4), link.host != nil else { return (meta, url) }
    var meta = meta
    meta.files = [file]
    return (meta, link)
  }

  /// Sleeps till then; a short wait is seen through also as the app leaves the screen. Nil
  /// when cancelled, else the background time the attempt goes on with.
  private static func pause(until: Date) async -> BackgroundWork? {
    let seconds = max(0, until.timeIntervalSinceNow)
    let early = seconds < 20 ? BackgroundWork("HLS retry") : nil
    try? await Task.sleep(for: .seconds(seconds))
    guard !Task.isCancelled else {
      early?.end()
      return nil
    }
    return early ?? BackgroundWork("HLS retry")
  }

  /// When the next attempt of anything is.
  public var nextRetry: Date? {
    activeDownloads.filter { $0.isWaitingToRetry && !$0.isPaused }.compactMap(\.retryAt).min()
  }

  /// From the system's background refresh: returns once the attempts that are due are made.
  public func launchDue() async {
    for _ in 0..<20 where !isRestored { try? await Task.sleep(for: .seconds(0.25)) }
    for row in activeDownloads where row.isWaitingToRetry && (row.retryAt?.timeIntervalSinceNow ?? 0) < 10 {
      await replacements[row.id]?.value
    }
  }

  /// The next attempt now: the viewer pressed.
  public func retryNow(key: String) {
    guard let row = activeDownloads.first(where: { $0.id == key }), row.isWaitingToRetry,
          let entry = readPending().first(where: { $0.key == key }), let url = URL(string: entry.hlsURLString) else { return }
    dropTask(key)
    guard entry.meta.source == nil else { return replace(entry.meta, key: key, url: url, retryCount: entry.retryCount) }
    wait(entry.meta, key: key, url: url, until: Date(), attempt: 0, isRateLimited: false, isPaused: false,
         package: entry.partialRelativePath)
  }

  /// Ends the live task of a download without giving the download up, or what it fetched.
  private func dropTask(_ key: String) {
    guard let task = tasks.removeValue(forKey: key) else { return }
    contexts[task.taskIdentifier] = nil
    task.taskDescription = nil
    task.cancel()
  }

  // MARK: - While the app is away

  /// Hands waiting downloads to the system as the app leaves the screen. A suspended task is
  /// never begun by the system, and while one is left the app is not woken either: of a whole
  /// season only the two that ran went on in the background. The system runs three at once,
  /// of all apps together, and the rest in turn.
  public func release(_ keys: [String]) {
    for key in keys {
      guard let index = activeDownloads.firstIndex(where: { $0.id == key }), activeDownloads[index].isPaused,
            let task = tasks[key], task.state == .suspended else { continue }
      activeDownloads[index].isPaused = false
      updatePendingPaused(key: key, paused: false)
      task.resume()
    }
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
      activeDownloads[index].retryAt = Date().addingTimeInterval(delay)
      activeDownloads[index].isRateLimited = true
    }
    replacements[key] = Task { @MainActor [weak self] in
      guard let self, let work = await Self.pause(until: Date().addingTimeInterval(delay)) else { return }
      defer {
        work.end()
        // A launch that failed has put the next wait here, cancelling this.
        if !Task.isCancelled { self.replacements[key] = nil }
      }
      _ = await self.launch(meta: meta, hlsURL: url, retryCount: retryCount,
                            narrow: delay > 0 && retryCount >= self.narrowFrom)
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
    guard let row = activeDownloads.first(where: { $0.id == key }) else { return }
    if row.isWaitingToRetry, row.meta.source == nil {
      retryNow(key: key)
      return
    }
    // A task the session already ended (failed or cancelled while suspended) ignores
    // `resume()`: Continue did nothing (Sasha 2026-12-13). Such a one starts again.
    if let task = tasks[key], task.state == .suspended || task.state == .running {
      task.resume()
#if os(macOS)
      watchStart(of: task, key: key)
#endif
    } else if replacements[key] == nil, let entry = readPending().first(where: { $0.key == key }), let url = URL(string: entry.hlsURLString) {
      // No task to resume (it did not survive, or has ended): fetch again.
      if let stale = tasks.removeValue(forKey: key) {
        contexts[stale.taskIdentifier] = nil
        stale.taskDescription = nil
      }
      if entry.meta.source == nil {
        wait(entry.meta, key: key, url: url, until: Date(), attempt: 0, isRateLimited: false, isPaused: false,
             package: entry.partialRelativePath)
      } else {
        deletePartial(entry)
        replace(entry.meta, key: key, url: url, retryCount: entry.retryCount)
      }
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
    guard !pending.isEmpty else {
      isRestored = true
      return
    }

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
            // Queued by a build that never started it: the system did, on quitting.
            if paused, task.state == .running { task.suspend() }
            if !self.activeDownloads.contains(where: { $0.id == entry.key }) {
              self.activeDownloads.append(HLSActiveDownload(id: entry.key, meta: entry.meta, progress: 0,
                                                            isPaused: paused))
            }
          } else if entry.meta.source == nil, let url = URL(string: entry.hlsURLString) {
            // Force quit, or the app left while it was waiting for the next attempt: it goes on
            // by itself, from what it has.
            self.restart(entry, url: url)
          } else {
            // No live task (force-quit) → can't resume; offer a re-download.
            interruptedNow.append(HLSInterruptedDownload(id: entry.key, meta: entry.meta))
          }
        }
        self.interrupted = interruptedNow
        self.isRestored = true
      }
    }
  }

  /// A download whose task is gone, from its record: by itself, or standing paused if it was.
  private func restart(_ entry: PendingHLSDownload, url: URL) {
    if entry.isPaused == true {
      if !activeDownloads.contains(where: { $0.id == entry.key }) {
        activeDownloads.append(HLSActiveDownload(id: entry.key, meta: entry.meta, progress: 0, isPaused: true))
      }
      return
    }
    wait(entry.meta, key: entry.key, url: url, until: max(Date().addingTimeInterval(3), entry.retryAt ?? .distantPast),
         attempt: entry.retryCount, isRateLimited: false, isPaused: false, package: entry.partialRelativePath)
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
    ctx.estimate.update(done: Double(progress), at: now)
    if ctx.firstProgress == nil { ctx.firstProgress = progress }
    ctx.progress = progress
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
      activeDownloads[idx].remaining = ctx.estimate.remaining
      activeDownloads[idx].isWaitingToRetry = false
      activeDownloads[idx].retryAt = nil
      activeDownloads[idx].isRateLimited = false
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
      if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
        // Our own cancels take the task's name and record away first: this one is the
        // system's (the app was force quit), and the download goes on by itself. It used to
        // vanish from the list without a word.
        if ctx.meta.source == nil, let entry = readPending().first(where: { $0.key == key }) {
          restart(entry, url: ctx.hlsURL)
          return
        }
        if let partial = ctx.downloadURL { store.removeBundle(at: partial) }
        activeDownloads.removeAll(where: { $0.id == key })
        removePending(key: key)
        return
      }
      // A lost file spoils the package; a missing segment is missing there for good.
      let isSpoiled = error.code == -17913 || error.code == -12938
      let keeps = ctx.meta.source == nil && !isSpoiled
        && HLSDownloadRecovery.keepsPackage(after: HLSDownloadRecovery.cause(of: error), wasContinued: ctx.isContinued, gained: ctx.gained, attempt: ctx.retryCount)
      let package = keeps ? ctx.downloadURL.map { HLSDownloadsStore.homeRelativePath(of: $0) } : nil
      if package == nil, let partial = ctx.downloadURL { store.removeBundle(at: partial) }
      if let url = HLSDownloadRecovery.muxedURL(after: error, current: ctx.hlsURL,
                                                files: ctx.meta.files, quality: ctx.meta.quality,
                                                audio: PlaybackPreflight.shared.decision(
                                                  for: ctx.meta, profile: PlaybackSession.trackProfile(for: ctx.meta)
                                                ).audio?.index) {
        Logger.kit.notice("[HLS] missing segment for key \(key), trying muxed audio once")
        replace(ctx.meta, key: key, url: url, retryCount: ctx.retryCount + 1)
        return
      }
      if ctx.meta.source != nil, let cause = HLSDownloadRecovery.cause(of: error), cause == .rateLimited,
         let seconds = HLSDownloadRecovery.delay(cause, attempt: ctx.retryCount) {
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
      if retryLater(ctx.meta, key: key, url: ctx.hlsURL, error: error,
                    // It got somewhere: the count starts over.
                    attempt: ctx.gained && package != nil ? 0 : ctx.retryCount,
                    isPaused: activeDownloads.first { $0.id == key }?.isPaused == true, package: package) { return }
      if let partial = ctx.downloadURL { store.removeBundle(at: partial) }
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
  public let isRestored = true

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

  var freshFile: (@MainActor (DownloadMeta) async -> FileInfo?)?

  public func retryNow(key: String) {}

  public func release(_ keys: [String]) {}

  public var nextRetry: Date? { nil }

  public func launchDue() async {}

  public func pauseAll() {}

  public func restorePendingDownloads() {}

  public func retryInterrupted(_ key: String) {}

  public func dismissInterrupted(_ key: String) {}
}

#endif

#if os(iOS) || os(visionOS) || os(macOS)
/// **What a download of every dub keeps of a stream's tracks** (Settings › Downloads ›
/// Languages); by default it takes one (`OfflineTracks`).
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
