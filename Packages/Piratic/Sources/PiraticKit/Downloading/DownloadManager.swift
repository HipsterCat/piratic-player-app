import Foundation
import Combine
import OSLog
import PiraticLogging
import Synchronization

@MainActor
public protocol DownloadManaging {
  associatedtype Meta: Codable & Equatable & Sendable

  var session: URLSession { get }
  func startDownload(url: URL, withMetadata metadata: Meta) -> Download<Meta>
  func removeDownload(for url: URL)
  func completeDownload(_ url: URL)
  /// The request a file is asked with, its headers added at the last moment.
  func request(for url: URL, metadata: Meta) -> URLRequest
}

extension DownloadManaging {
  public func request(for url: URL, metadata: Meta) -> URLRequest { URLRequest(url: url) }
}

/// Lets a download's metadata supply a human-readable base filename (no extension), so saved files
/// read like "Бесстыжие S10E1 (480p).mp4" in the Files app instead of an opaque CDN hash.
public protocol DownloadFileNaming {
  var downloadFileBaseName: String? { get }
  /// The ending for a file whose address has none.
  var downloadFileExtension: String? { get }
  /// Set when the address leads to the viewer's own server: it stays out of the log, the
  /// session's resume data (which holds the request with its key) is not kept across launches,
  /// and the finished file is recorded under this address instead.
  var downloadRecordURL: URL? { get }
}

extension DownloadFileNaming {
  public var downloadFileExtension: String? { nil }
  public var downloadRecordURL: URL? { nil }
}

/// An address as the log may show it.
func loggedDownloadURL(_ url: URL, _ metadata: Any?) -> String {
  (metadata as? DownloadFileNaming)?.downloadRecordURL?.absoluteString ?? url.absoluteString
}

/// Main actor: the downloads drive the screens. The session calls its delegate on a
/// serial background queue; those methods are `nonisolated`, take what they need out of
/// the callback and bring it here through the main queue, so it arrives in the order the
/// session said it (and before `urlSessionDidFinishEvents`). Only a finished file is
/// dealt with right there: the system deletes it when the method returns.
@MainActor
public final class DownloadManager<Meta: Codable & Equatable & Sendable>: NSObject, URLSessionDownloadDelegate, DownloadManaging, ObservableObject {
  @Published public var activeDownloads: [URL: Download<Meta>] = [:] {
    didSet {
      let metadata = activeDownloads.mapValues(\.metadata)
      activeMetadata.withLock { $0 = metadata }
    }
  }
  /// What `activeDownloads` holds, for the delegate queue: whether a file finishing there
  /// is ours, and the name to save it under.
  private nonisolated let activeMetadata = Mutex<[URL: Meta]>([:])
  private nonisolated let fileSaver: FileSaving
  private nonisolated let database: DownloadedFilesDatabase<Meta>
  private let controlDatabase: DownloadsControlDatabase<Meta>?

  /// Completion handler stored by the app delegate when the system relaunches the app to finish
  /// background URLSession events. Invoked once the session reports it finished delivering events.
  public var backgroundCompletionHandler: (() -> Void)?

  /// Invoked when a download finishes successfully. The app uses this to post a
  /// local notification and to advance season-download groups. Kept generic so PiraticKit stays
  /// UI- and platform-agnostic.
  public var onDownloadFinished: (@MainActor (_ url: URL, _ metadata: Meta) -> Void)?

  /// Invoked when a download fails with an error.
  public var onDownloadFailed: (@MainActor (_ url: URL, _ metadata: Meta, _ error: Error) -> Void)?

  /// Asked when the server refuses a file's link for good (4xx: kino.pub's signed links
  /// expire after about a day): a fresh link to the same file, or nil when there is none.
  /// The download then starts over from it, on its own.
  public var refreshLink: (@MainActor (_ url: URL, _ metadata: Meta) async -> URL?)?

  /// Headers a file's server wants (its key, a Referer), asked for each request: they are
  /// never part of the address.
  public var requestHeaders: (@MainActor (_ url: URL, _ metadata: Meta) -> [String: String])?

  public func request(for url: URL, metadata: Meta) -> URLRequest {
    var request = URLRequest(url: url)
    for (name, value) in requestHeaders?(url, metadata) ?? [:] { request.setValue(value, forHTTPHeaderField: name) }
    return request
  }

  /// What the log says of an address.
  private nonisolated func shown(_ url: URL) -> String {
    loggedDownloadURL(url, activeMetadata.withLock { $0[url] })
  }

  /// Links `refreshLink` gave: refused again, they are not refreshed a second time.
  private var refreshedLinks: Set<URL> = []

  public init(fileSaver: FileSaving,
              database: DownloadedFilesDatabase<Meta>,
              controlDatabase: DownloadsControlDatabase<Meta>? = nil) {
    self.fileSaver = fileSaver
    self.database = database
    self.controlDatabase = controlDatabase
    super.init()
    restoreDownloads()
  }

  lazy public var session: URLSession = {
    let identifier = "com.piratic.backgroundDownloadSession"
    let config = URLSessionConfiguration.background(withIdentifier: identifier)
    // Without this the system treats background transfers as discretionary and may defer them
    // indefinitely (downloads appear stuck / never start, especially in the simulator).
    // Tasks made while another app is in front are discretionary anyway, and the system
    // holds them on low battery, Low Power Mode or heat — left to it on purpose (Sasha
    // 2026-12-07); `DownloadsCenter.heldBack` says why in the Downloads UI.
    config.isDiscretionary = false
    config.sessionSendsLaunchEvents = true
    config.allowsCellularAccess = true
    // The CDN answers a ranged request (a resume) after about a second per 4 MB of offset:
    // from 240 MB in, the first byte took 45–60 s and the default 60 s timeout killed the
    // resume (2026-12-07). Generous, as the transfer itself is bounded by the resource
    // timeout.
    config.timeoutIntervalForRequest = 180
    return URLSession(configuration: config, delegate: self, delegateQueue: nil)
  }()

  public func startDownload(url: URL, withMetadata metadata: Meta) -> Download<Meta> {
    let download = Download(url: url, metadata: metadata, manager: self)
    guard !DownloadsReadOnly.isOn else { return download }
    observeStateChanges(of: download)
    download.resume()
    activeDownloads[url] = download
    persist(download)
    return download
  }

  /// Cancels the download for good. Not `pause()`: a pause's resume data arrives later and
  /// was written back to the control database, so a removed download came back on relaunch.
  public func removeDownload(for url: URL) {
    serverErrorRetries[url] = nil
    refreshedLinks.remove(url)
    retryTokens[url] = nil
    guard let download = activeDownloads[url] else {
      return
    }

    download.cancel()
    activeDownloads[url] = nil
    controlDatabase?.remove(url: url)
  }

  public func completeDownload(_ url: URL) {
    serverErrorRetries[url] = nil
    refreshedLinks.remove(url)
    retryTokens[url] = nil
    activeDownloads[url] = nil
    controlDatabase?.remove(url: url)
  }

  /// Rebuilds `activeDownloads` from persisted control info. Each comes back paused; the
  /// ones the viewer did not pause are picked up again by `reattachBackgroundTasks()`.
  public func restoreDownloads() {
    guard !DownloadsReadOnly.isOn, let stored = controlDatabase?.readData(), !stored.isEmpty else { return }
    for info in stored {
      let download = Download(url: info.originalURL,
                              metadata: info.metadata,
                              manager: self,
                              resumeData: info.resumeData,
                              progress: info.progress)
      download.state = .paused
      if info.isPaused != true { resumeOnReattach.insert(info.originalURL) }
      observeStateChanges(of: download)
      activeDownloads[info.originalURL] = download
      Logger.kit.debug("[DOWNLOAD] restored download for: \(self.shown(info.originalURL)) (paused by viewer: \(info.isPaused == true))")
    }
  }

  /// Restored downloads the viewer had not paused: running when the app went away.
  private var resumeOnReattach: Set<URL> = []

  /// After a launch: the background session may still be running (or have finished) the
  /// transfers of a previous run. Creating the session reconnects it — its events are then
  /// delivered — and each live task is adopted by its download instead of a second copy
  /// being started. A download that was running and has no live task (force quit, reboot)
  /// starts again from its resume data. Deferred by the caller: creating a background
  /// session is an XPC round trip.
  public func reattachBackgroundTasks() {
    guard !DownloadsReadOnly.isOn else { return }
    session.getAllTasks { @Sendable [weak self] tasks in
      let live = tasks.compactMap { $0 as? URLSessionDownloadTask }
      DispatchQueue.main.async {
        guard let self else { return }
        var adopted = Set<URL>()
        for task in live {
          guard let url = task.originalRequest?.url, let download = self.activeDownloads[url] else { continue }
          download.attach(task)
          adopted.insert(url)
          Logger.kit.debug("[DOWNLOAD] reattached live task for: \(self.shown(url))")
        }
        let toResume = self.resumeOnReattach.subtracting(adopted)
        self.resumeOnReattach = []
        // A beat later: a task the system cancelled while the app was gone reports in with
        // its resume data once the session exists, and resuming from that beats starting over.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
          for url in toResume {
            guard let download = self.activeDownloads[url], !download.hasTask else { continue }
            download.resume()
          }
        }
      }
    }
  }

  /// Pauses every running download.
  public func pauseAll() {
    for download in activeDownloads.values where download.state == .inProgress {
      download.pause()
    }
  }

  // MARK: - Persistence helpers

  private func observeStateChanges(of download: Download<Meta>) {
    download.onStateChange = { [weak self] download in
      self?.persist(download)
    }
  }

  private func persist(_ download: Download<Meta>) {
    let info = DownloadControlInfo(originalURL: download.url,
                                   resumeData: (download.metadata as? DownloadFileNaming)?.downloadRecordURL == nil
                                     ? download.resumeData : nil,
                                   progress: download.progress,
                                   metadata: download.metadata,
                                   isPaused: download.state == .paused)
    controlDatabase?.save(controlInfo: info)
  }

  // MARK: URLSessionDownloadDelegate methods

  public nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    guard let sourceURL = downloadTask.originalRequest?.url,
          let metadata = activeMetadata.withLock({ $0[sourceURL] }) else { return }
    Logger.kit.debug("[DOWNLOAD] Download finished: \(location)")

    // URLSession reports an HTTP error (403 / expired signature / etc.) as a successful "finish" and
    // hands us the tiny error body. Saving it produced broken ~160-byte "videos", so reject anything
    // that isn't a 2xx response or is implausibly small for media.
    if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
      let status = http.statusCode
      Logger.kit.error("[DOWNLOAD] HTTP \(status) for \(self.shown(sourceURL)) — discarding error body")
      try? FileManager.default.removeItem(at: location)
      let taskID = downloadTask.taskIdentifier
      let retryAfter = Self.retryAfter(http.value(forHTTPHeaderField: "Retry-After"))
      DispatchQueue.main.async {
        self.keepAfterBadAnswer(sourceURL, status: status, taskID: taskID, retryAfter: retryAfter)
      }
      return
    }
    // Only reject when we can actually read a (small) size — a real video is many MB, so anything
    // under ~100 KB is an error page. If the file's attributes can't be read, fall through and let
    // the file saver handle it (keeps this mockable in tests).
    if let attrs = try? FileManager.default.attributesOfItem(atPath: location.path),
       let fileSize = attrs[.size] as? Int64, fileSize < 100_000 {
      Logger.kit.error("[DOWNLOAD] file too small (\(fileSize) bytes) for \(self.shown(sourceURL)) — likely an error page, discarding")
      try? FileManager.default.removeItem(at: location)
      DispatchQueue.main.async { self.keepAfterBadAnswer(sourceURL) }
      return
    }

    // Prefer a human-readable filename (keeps the source extension); fall back to the URL's last path
    // component. This is what shows in the Files app.
    let filename: String = {
      let naming = metadata as? DownloadFileNaming
      let ext = sourceURL.pathExtension.isEmpty ? naming?.downloadFileExtension ?? "" : sourceURL.pathExtension
      if let base = naming?.downloadFileBaseName, !base.isEmpty {
        return ext.isEmpty ? base : "\(base).\(ext)"
      }
      return sourceURL.lastPathComponent
    }()
    let destinationURL = fileSaver.getDocumentsDirectoryURL(forFilename: filename)

    do {
      try fileSaver.saveFile(from: location, to: destinationURL)
      Logger.kit.info("[DOWNLOAD] File: \(location) moved to documents folder as \(filename)")

      let recordURL = (metadata as? DownloadFileNaming)?.downloadRecordURL ?? sourceURL
      let fileInfo = DownloadedFileInfo(originalURL: recordURL, localFilename: filename, downloadDate: Date(), metadata: metadata)
      database.save(fileInfo: fileInfo)
    } catch {
      Logger.kit.error("[DOWNLOAD] Error during moving file: \(error)")
    }

    DispatchQueue.main.async {
      self.onDownloadFinished?(sourceURL, metadata)
      self.completeDownload(sourceURL)
    }
  }

  public nonisolated func urlSession(_ session: URLSession,
                                     downloadTask: URLSessionDownloadTask,
                                     didWriteData bytesWritten: Int64,
                                     totalBytesWritten: Int64,
                                     totalBytesExpectedToWrite: Int64) {
    guard totalBytesExpectedToWrite > 0, let url = downloadTask.originalRequest?.url else { return }
    // An error page (a 504 from the CDN) is a "download" too: its few bytes read as 100 %
    // until the finish rejects them (2026-12-09). Only the file's bytes count.
    if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { return }
    DispatchQueue.main.async {
      guard let download = self.activeDownloads[url] else { return }
      self.serverErrorRetries[url] = nil
      let progress = Float(totalBytesWritten) / Float(totalBytesExpectedToWrite)
      Logger.kit.debug("[DOWNLOAD] progress for download: \(self.shown(url)), value: \(progress)")
      // Persist a progress checkpoint (throttled to whole-percent steps) so a partially
      // completed download survives a relaunch without writing the plist on every callback.
      let shouldCheckpoint = Int(progress * 100) != Int(download.progress * 100)
      download.updateProgress(progress)
      download.updateTransfer(bytesWritten: totalBytesWritten, totalBytes: totalBytesExpectedToWrite)
      if shouldCheckpoint {
        self.persist(download)
      }
    }
  }

  public nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let error, let url = task.originalRequest?.url else { return }
    let nsError = error as NSError
    // The error's own text repeats the address.
    let isPrivate = activeMetadata.withLock { ($0[url] as? DownloadFileNaming)?.downloadRecordURL != nil }
    Logger.kit.debug("[DOWNLOAD] Download error for \(self.shown(url)): \(isPrivate ? "\(nsError.domain) \(nsError.code)" : "\(error)")")
    let code = nsError.code
    let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
    DispatchQueue.main.async {
      self.transferEnded(url, error: error, code: code, resumeData: resumeData)
    }
  }

  /// The server answered with an error page or an empty body instead of the file (a
  /// resume after the CDN cut the connection came back «200, 0 bytes», 2026-12-07). The
  /// download used to be dropped without a word, its 14 % gone: it stays, paused, from
  /// the start (the resume data was spent on that request), and the failure is reported.
  ///
  /// A gateway error (`status` 5xx / 408 / 429) is the CDN having a bad moment, not a
  /// verdict on the file: «Раскопки» 1×07–1×10 each got one 504 (2026-12-09), often on a
  /// resume deep into the file, and were reported «Не удалось загрузить». Those start over
  /// on their own after a pause (`serverErrorRetryDelay`); only when the retries run out
  /// does the download stop, paused, with the failure reported.
  /// `retryAfter`: the server's own `Retry-After` on a 429 / 503, which replaces the
  /// fixed pause (the kino.pub downloaders niazlv/kinopub-downloader and yt-dlp-kinopub
  /// honour it too, 2026-12-21), capped at `maxRetryAfter`.
  func keepAfterBadAnswer(_ url: URL, status: Int? = nil, taskID: Int? = nil,
                          retryAfter: TimeInterval? = nil) {
    guard let download = activeDownloads[url] else { return }
    // The viewer paused and resumed while this answer was on its way: it belongs to a task
    // the download no longer runs, and must not detach the new one.
    if let taskID, let current = download.task, current.taskIdentifier != taskID { return }
    download.updateProgress(0)
    let attempt = serverErrorRetries[url, default: 0]
    if let status, var delay = Self.serverErrorRetryDelay(status: status, attempt: attempt) {
      if let retryAfter, [429, 503].contains(status) { delay = min(retryAfter, Self.maxRetryAfter) }
      serverErrorRetries[url] = attempt + 1
      Logger.kit.info("[DOWNLOAD] HTTP \(status): retry \(attempt + 1) in \(Int(delay)) s for \(self.shown(url))")
      download.awaitingRetry()
      scheduleRetry(url, download, after: delay)
      return
    }
    serverErrorRetries[url] = nil
    retryTokens[url] = nil
    // The link itself is dead: kino.pub signs each file link for about a day (`e=` in
    // its token), and a download left paused past that is refused on every tap
    // («Раскопки» 1×08–1×10 at «Пауза · 0 %», 2026-12-11). The download knows its title,
    // season and episode, so it asks for a fresh link and starts over from it. Only when
    // there is none (or that one is refused too) does it go, reported.
    if let status, (400..<500).contains(status) {
      if let refreshLink, !refreshedLinks.contains(url) {
        Logger.kit.info("[DOWNLOAD] HTTP \(status): asking a fresh link for \(self.shown(url))")
        download.awaitingRetry()
        let metadata = download.metadata
        Task { @MainActor [weak self, weak download] in
          let fresh = await refreshLink(url, metadata)
          // Paused, removed or restarted by the viewer meanwhile: leave it.
          guard let self, let download, self.activeDownloads[url] === download,
                download.state == .inProgress, !download.hasTask else { return }
          if let fresh, fresh != url, self.activeDownloads[fresh] == nil {
            Logger.kit.info("[DOWNLOAD] fresh link for \(self.shown(url)): \(loggedDownloadURL(fresh, metadata))")
            self.refreshedLinks.insert(fresh)
            self.completeDownload(url)
            _ = self.startDownload(url: fresh, withMetadata: download.metadata)
          } else {
            self.dropRefused(url, download)
          }
        }
        return
      }
      dropRefused(url, download)
      return
    }
    download.interrupted(resumeData: nil)
    onDownloadFailed?(url, download.metadata, URLError(.badServerResponse))
  }

  /// Starts `download` again after `delay` (scaled in tests), unless the viewer paused,
  /// removed or restarted it meanwhile. Only the latest timer may restart it: an older one
  /// (the viewer resumed, that request failed too and scheduled its own) would cut the
  /// new backoff short.
  private func scheduleRetry(_ url: URL, _ download: Download<Meta>, after delay: TimeInterval) {
    let token = UUID()
    retryTokens[url] = token
    DispatchQueue.main.asyncAfter(deadline: .now() + delay * retryDelayScale) { [weak self, weak download] in
      guard let self, let download, self.retryTokens[url] == token,
            self.activeDownloads[url] === download,
            download.state == .inProgress, !download.hasTask else { return }
      self.retryTokens[url] = nil
      download.resume()
    }
  }

  /// A link refused for good with no fresh one to take its place: the row goes, reported.
  private func dropRefused(_ url: URL, _ download: Download<Meta>) {
    onDownloadFailed?(url, download.metadata, URLError(.noPermissionsToReadFile))
    download.cancel()
    completeDownload(url)
  }

  /// Gateway errors retried in a row, per download; cleared by the file's first bytes.
  private var serverErrorRetries: [URL: Int] = [:]
  /// The pending restart timer of each download, by token.
  private var retryTokens: [URL: UUID] = [:]
  /// Tests shrink the backoff.
  var retryDelayScale: Double = 1

  /// The wait before automatic retry number `attempt + 1` after an HTTP `status`, or nil
  /// when that answer is not worth retrying or the retries are spent.
  nonisolated static func serverErrorRetryDelay(status: Int, attempt: Int) -> TimeInterval? {
    guard [408, 429, 500, 502, 503, 504].contains(status) else { return nil }
    let delays: [TimeInterval] = [5, 30, 120]
    return attempt < delays.count ? delays[attempt] : nil
  }

  /// The longest server-asked pause a download waits out before its retry.
  nonisolated static var maxRetryAfter: TimeInterval { 10 * 60 }

  /// A `Retry-After` value in seconds: a number, or an HTTP date from now. Nil when it is
  /// absent, malformed or already past.
  nonisolated static func retryAfter(_ value: String?, now: Date = Date()) -> TimeInterval? {
    guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
    if let seconds = TimeInterval(value) { return seconds > 0 ? seconds : nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    guard let date = formatter.date(from: value) else { return nil }
    let wait = date.timeIntervalSince(now)
    return wait > 0 ? wait : nil
  }

  /// The wait before continuing a broken transfer from its resume data, attempt
  /// `attempt + 1`, or nil once the attempts in a row are spent.
  nonisolated static func interruptionRetryDelay(attempt: Int) -> TimeInterval? {
    let delays: [TimeInterval] = [2, 10, 30, 120]
    return attempt < delays.count ? delays[attempt] : nil
  }

  /// The session stopped a transfer with `error` (its code, `code`).
  func transferEnded(_ url: URL, error: Error, code: Int, resumeData: Data?) {
    guard let download = activeDownloads[url] else { return }
    // The viewer's pause, or a download restored paused whose old task reports in after
    // a force quit: the row stays paused, and keeps the resume data the session handed over.
    if download.state == .paused, code == NSURLErrorCancelled {
      if let resumeData { download.interrupted(resumeData: resumeData) }
      return
    }
    // A stale callback for a task this download no longer runs (it was resumed since).
    if download.state == .inProgress, download.hasTask, code == NSURLErrorCancelled { return }
    // The connection broke and the session left resume data (the CDN cuts every response
    // at about a minute, a network change): it continues from there on its own, after a
    // pause, as a gateway error does. It used to stop, paused, with «Не удалось
    // загрузить» posted each time («Раскопки» 1×10 at 1 %, every launch, 2026-12-13).
    // The count clears with the first new bytes, so a download cut again and again
    // while it gets somewhere keeps going.
    if resumeData != nil, code != NSURLErrorCancelled, download.state == .inProgress {
      let attempt = serverErrorRetries[url, default: 0]
      if let delay = Self.interruptionRetryDelay(attempt: attempt) {
        serverErrorRetries[url] = attempt + 1
        Logger.kit.info("[DOWNLOAD] interrupted (\(code)): continuing in \(Int(delay)) s for \(self.shown(url))")
        download.awaitingRetry(resumeData: resumeData)
        scheduleRetry(url, download, after: delay)
        return
      }
      serverErrorRetries[url] = nil
    }
    // The session gave up but left resume data (lost network, the app was force quit):
    // keep the row, paused, so it continues from where it stopped instead of vanishing.
    if resumeData != nil {
      download.interrupted(resumeData: resumeData)
      if code != NSURLErrorCancelled {
        onDownloadFailed?(url, download.metadata, error)
      }
      return
    }
    if code != NSURLErrorCancelled {
      onDownloadFailed?(url, download.metadata, error)
    }
    completeDownload(url)
  }

  public nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    Logger.kit.debug("[DOWNLOAD] background session finished events")
    DispatchQueue.main.async {
      let handler = self.backgroundCompletionHandler
      self.backgroundCompletionHandler = nil
      handler?()
    }
  }
}
