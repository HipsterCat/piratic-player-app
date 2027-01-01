//
//  ConnectionTest.swift
//  KinoPubBackend
//
//  Settings › Network › «Тест соединения»: what exactly does not get through — the API, the
//  pictures or the video. Each part downloads a little of the real thing, because a server
//  that answers is not yet one that delivers: some networks let a connection open and cut it
//  after the first kilobytes.
//

import Foundation
import PiraticLogging
import Synchronization

public enum ConnectionTest {

  /// What one address did.
  public enum Outcome: Sendable, Equatable {
    /// `milliseconds` to the first byte. `megabitsPerSecond` only for the video.
    case works(host: String, milliseconds: Int, megabitsPerSecond: Double?)
    case failed(host: String?, Failure)

    public var isWorking: Bool {
      if case .works = self { return true }
      return false
    }
    var milliseconds: Int? {
      if case .works(_, let milliseconds, _) = self { return milliseconds }
      return nil
    }
    var megabitsPerSecond: Double? {
      if case .works(_, _, let speed) = self { return speed }
      return nil
    }
  }

  public enum Failure: Sendable, Equatable {
    case offline
    /// The name did not resolve.
    case addressNotFound
    case cannotConnect
    case notSecure
    case silent
    /// It began to answer and stopped.
    case cutOff
    case refused(status: Int)
    /// Something answered, but not with what was asked: a provider's or a Wi-Fi's own page.
    case foreignPage
    /// Кинопаб gave no link to a video to try.
    case noLink
  }

  // MARK: - Parts

  /// The API hosts all at once, with no token: a refusal in JSON is an answer.
  public static func api(_ hosts: [APIHostPool.Host], using download: @escaping Download = ConnectionSample.download) async -> Outcome {
    await best(of: hosts.map { $0.url.appendingPathComponent("v1/types") }, limit: 64_000, using: download) { sample in
      if let status = sample.status, APIHostPool.isGatewayFailure(status) { return .refused(status: status) }
      guard sample.status == 401 || (!sample.head.isEmpty && !APIHostPool.isHostPageBody(sample.head)) else {
        return .foreignPage
      }
      return nil
    }
  }

  /// The pictures. Each group is one source with its spare addresses: a source works when one
  /// of them does, the pictures when every source does.
  public static func pictures(_ groups: [[URL]], using download: @escaping Download = ConnectionSample.download) async -> [Outcome] {
    await withTaskGroup(of: (Int, Outcome).self) { tasks in
      for (index, group) in groups.enumerated() {
        tasks.addTask {
          (index, await best(of: group, limit: 256_000, using: download) { sample in
            if let status = sample.status, !(200..<300).contains(status) { return .refused(status: status) }
            return isPicture(sample.head) ? nil : .foreignPage
          })
        }
      }
      var found: [(Int, Outcome)] = []
      for await one in tasks { found.append(one) }
      return found.sorted { $0.0 < $1.0 }.map(\.1)
    }
  }

  /// Several sources as one line: the first that failed, else the slowest.
  public static func summary(_ outcomes: [Outcome]) -> Outcome? {
    outcomes.first { !$0.isWorking } ?? outcomes.max { ($0.milliseconds ?? 0) < ($1.milliseconds ?? 0) }
  }

  /// The most the video part downloads.
  public static let videoBytes = 10_000_000

  /// The beginning of a film's file from the CDN, for its speed.
  public static func video(_ url: URL, using download: @escaping Download = ConnectionSample.download) async -> Outcome {
    await speed(of: url, limit: videoBytes, using: download)
  }

  private static func speed(of url: URL, limit: Int, using download: @escaping Download) async -> Outcome {
    outcome(of: await download(request(url, limit: limit), limit), from: url, measuresSpeed: true) { sample in
      if let status = sample.status, !(200..<300).contains(status) { return .refused(status: status) }
      return sample.head.first == UInt8(ascii: "<") ? .foreignPage : nil
    }
  }

  /// The file to try: what most people watch, 1080p or the nearest below.
  public static func videoFile(in files: [FileInfo]) -> URL? {
    let playable = files.filter { !$0.url.http.isEmpty }
    let file = playable.filter { $0.downloadRank <= 1080 }.max { $0.downloadRank < $1.downloadRank }
      ?? playable.min { $0.downloadRank < $1.downloadRank }
    return file.flatMap { URL(string: $0.url.http) }
  }

  // MARK: - Video servers

  /// Where Кинопаб sends video from («Расположение сервера»).
  public enum VideoServer: String, CaseIterable, Sendable {
    case netherlands, russia

    /// Кинопаб's own speed test there, which needs no account (their Apple TV script
    /// 1.59.1): 5 MB of noise. Two machines at each place, the second a spare.
    var testURLs: [URL] {
      let machines = switch self {
      case .netherlands: ["ams-static-14", "ams-static-15"]
      case .russia: ["msk-static-05", "msk-static-06"]
      }
      return machines.compactMap { URL(string: "https://speed.\($0).cdntogo.net/speedtest/garbage.php?ckSize=5") }
    }
  }

  static let serverBytes = 5_000_000

  /// One server's speed. Ask one after another: together they would share the line.
  public static func speed(of server: VideoServer, using download: @escaping Download = ConnectionSample.download) async -> Outcome {
    var first: Outcome?
    for url in server.testURLs {
      let outcome = await speed(of: url, limit: serverBytes, using: download)
      if outcome.isWorking { return outcome }
      first = first ?? outcome
    }
    return first ?? .failed(host: nil, .noLink)
  }

  /// Every server's speed. One sample on an uneven line can name the wrong server, so before
  /// a change is suggested each is measured once more, and its faster time counts.
  public static func servers(current: VideoServer?, isolation: isolated (any Actor)? = #isolation, using download: @escaping Download = ConnectionSample.download,
                             update: (VideoServer, Outcome) -> Void) async -> [VideoServer: Outcome] {
    var outcomes: [VideoServer: Outcome] = [:]
    for _ in 1...2 {
      for server in VideoServer.allCases {
        let outcome = await speed(of: server, using: download)
        if let known = outcomes[server], (known.megabitsPerSecond ?? 0) >= (outcome.megabitsPerSecond ?? 0) { continue }
        outcomes[server] = outcome
        update(server, outcome)
      }
      guard case .choose = advice(outcomes, current: current) else { break }
    }
    return outcomes
  }

  public enum ServerAdvice: Sendable, Equatable {
    case keep(VideoServer)
    case choose(VideoServer)
    /// No server is in use (no account) and neither is clearly better.
    case either
    /// Neither is fast, so the trouble is on the viewer's side and changing would not help.
    case allSlow
    case noneAnswers
  }

  /// Enough for 4K: a server this fast is not worth leaving.
  static let plentyMegabits = 25.0
  /// How many times faster another server must be to be worth changing to.
  static let clearlyFaster = 1.5

  /// Which server to have. Nil until both were measured. Servers should change rarely, so the
  /// one in use stays unless it fails or is both slow and clearly behind.
  public static func advice(_ outcomes: [VideoServer: Outcome], current: VideoServer?) -> ServerAdvice? {
    guard outcomes.count == VideoServer.allCases.count else { return nil }
    func speed(_ server: VideoServer) -> Double { outcomes[server]?.megabitsPerSecond ?? 0 }
    let ranked = VideoServer.allCases.sorted { speed($0) > speed($1) }
    let (best, other) = (ranked[0], ranked[1])
    guard speed(best) > 0 else { return .noneAnswers }
    let isClear = speed(best) >= speed(other) * clearlyFaster
    if speed(best) < slowMegabits { return .allSlow }
    if isClear, speed(other) < plentyMegabits, current != best { return .choose(best) }
    return current.map { .keep($0) } ?? .either
  }

  // MARK: - Verdict

  public enum Verdict: Sendable, Equatable {
    case allWorks
    /// Everything that was tried failed.
    case nothingAnswers
    /// The API is silent while pictures arrive: the internet is there.
    case kinopubDoesNotAnswer
    case noPictures
    case noVideo
    case noPicturesNoVideo
    case slowVideo
  }

  /// Below this a 1080p film stops to load.
  static let slowMegabits = 8.0

  /// `video` is nil when it was not tried (no account).
  public static func verdict(api: Outcome, pictures: [Outcome], video: Outcome?) -> Verdict {
    let picturesWork = pictures.allSatisfy(\.isWorking)
    guard api.isWorking else {
      return pictures.contains(where: \.isWorking) || video?.isWorking == true ? .kinopubDoesNotAnswer : .nothingAnswers
    }
    let videoFails = video?.isWorking == false
    if !picturesWork { return videoFails ? .noPicturesNoVideo : .noPictures }
    if videoFails { return .noVideo }
    if case .works(_, _, let speed?) = video, speed < slowMegabits { return .slowVideo }
    return .allWorks
  }

  // MARK: - One address

  public typealias Download = @Sendable (URLRequest, _ limit: Int) async -> ConnectionSample

  private static func request(_ url: URL, limit: Int) -> URLRequest {
    var request = URLRequest(url: url)
    request.timeoutInterval = ConnectionSample.silence
    request.cachePolicy = .reloadIgnoringLocalCacheData
    // Only the video is larger than what is read of it.
    if limit == videoBytes { request.setValue("bytes=0-\(limit - 1)", forHTTPHeaderField: "Range") }
    return request
  }

  /// The quickest address that works, else the first one's failure.
  private static func best(of urls: [URL], limit: Int, using download: @escaping Download,
                           problem: @Sendable @escaping (ConnectionSample) -> Failure?) async -> Outcome {
    let outcomes = await withTaskGroup(of: (Int, Outcome).self) { tasks in
      for (index, url) in urls.enumerated() {
        tasks.addTask {
          (index, outcome(of: await download(request(url, limit: limit), limit), from: url, problem: problem))
        }
      }
      var found: [(Int, Outcome)] = []
      for await one in tasks { found.append(one) }
      return found.sorted { $0.0 < $1.0 }.map(\.1)
    }
    return outcomes.filter(\.isWorking).min { ($0.milliseconds ?? 0) < ($1.milliseconds ?? 0) }
      ?? outcomes.first ?? .failed(host: nil, .noLink)
  }

  static func outcome(of sample: ConnectionSample, from url: URL, measuresSpeed: Bool = false,
                      problem: (ConnectionSample) -> Failure?) -> Outcome {
    let host = sample.host ?? url.host
    if let error = sample.error {
      return .failed(host: host, sample.bytes > 0 ? .cutOff : failure(error))
    }
    if let problem = problem(sample) { return .failed(host: host, problem) }
    return .works(host: host ?? "", milliseconds: max(1, Int(sample.firstByte * 1000)),
                  megabitsPerSecond: measuresSpeed ? sample.megabitsPerSecond : nil)
  }

  static func failure(_ code: URLError.Code) -> Failure {
    switch code {
    case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: .offline
    case .cannotFindHost, .dnsLookupFailed: .addressNotFound
    case .timedOut: .silent
    case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
         .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
         .appTransportSecurityRequiresSecureConnection: .notSecure
    default: .cannotConnect
    }
  }

  /// JPEG, PNG or WebP by its first bytes: a block page can be an HTTP 200 named `.jpg`.
  static func isPicture(_ head: Data) -> Bool {
    head.starts(with: [0xFF, 0xD8, 0xFF]) || head.starts(with: [0x89, 0x50, 0x4E, 0x47])
      || (head.starts(with: Data("RIFF".utf8)) && head.dropFirst(8).starts(with: Data("WEBP".utf8)))
      || head.dropFirst(4).starts(with: Data("ftypavif".utf8))
  }
}

/// What came of reading the beginning of one address.
public struct ConnectionSample: Sendable {
  public var status: Int?
  /// The host that answered in the end, after redirects.
  public var host: String?
  /// The first bytes, to tell what came.
  public var head = Data()
  public var bytes = 0
  /// Seconds from asking to the first byte.
  public var firstByte: TimeInterval = 0
  /// Seconds from the first byte to the last, and the bytes of that stretch.
  public var transfer: TimeInterval = 0
  public var transferred = 0
  public var error: URLError.Code?

  public init() {}

  public var megabitsPerSecond: Double? {
    guard transfer > 0, transferred > 0 else { return nil }
    return Double(transferred) * 8 / transfer / 1_000_000
  }

  /// How long an address may say nothing.
  static let silence: TimeInterval = 8
  /// How long one address is read at most, so that a slow video still ends the test.
  static let longest: TimeInterval = 6

  /// Reads `request` until `limit` bytes or `longest` seconds have passed. Once more when the
  /// network's DNS gave a wrong address: the app itself gets past that (`EncryptedDNS`).
  public static let download: ConnectionTest.Download = { request, limit in
    let start = Date()
    let sample = await read(request, limit: limit, configuration: .ephemeral)
    guard let error = sample.error, sample.bytes == 0,
          await EncryptedDNS.shared.helps(host: request.url?.host, error: URLError(error), since: start),
          !Task.isCancelled else { return sample }
    return await read(request, limit: limit, configuration: .ephemeral)
  }

  static func read(_ request: URLRequest, limit: Int, configuration: URLSessionConfiguration) async -> ConnectionSample {
    let reader = Reader(limit: limit)
    let session = URLSession(configuration: configuration, delegate: reader, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let task = session.dataTask(with: request)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        reader.start(continuation)
        task.resume()
      }
    } onCancel: {
      task.cancel()
    }
  }

  private final class Reader: NSObject, URLSessionDataDelegate {
    private struct State {
      var sample = ConnectionSample()
      var started = Date()
      var firstByteAt: Date?
      var firstChunk = 0
      var isFull = false
      var continuation: CheckedContinuation<ConnectionSample, Never>?
    }

    private let state = Mutex(State())
    private let limit: Int

    init(limit: Int) { self.limit = limit }

    func start(_ continuation: CheckedContinuation<ConnectionSample, Never>) {
      state.withLock {
        $0.continuation = continuation
        $0.started = Date()
      }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
      state.withLock {
        $0.sample.status = (response as? HTTPURLResponse)?.statusCode
        $0.sample.host = response.url?.host
      }
      completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
      let now = Date()
      let isFull = state.withLock { state in
        guard !state.isFull else { return false }
        if state.sample.head.count < 16 { state.sample.head.append(data.prefix(16 - state.sample.head.count)) }
        state.sample.bytes += data.count
        if let first = state.firstByteAt {
          state.sample.transfer = now.timeIntervalSince(first)
          state.sample.transferred = state.sample.bytes - state.firstChunk
        } else {
          state.firstByteAt = now
          state.firstChunk = data.count
          state.sample.firstByte = now.timeIntervalSince(state.started)
        }
        state.isFull = state.sample.bytes >= limit || state.sample.transfer >= ConnectionSample.longest
        return state.isFull
      }
      if isFull { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      let (continuation, sample) = state.withLock { state in
        // An answer with no body has a first byte too: its headers.
        if state.firstByteAt == nil { state.sample.firstByte = Date().timeIntervalSince(state.started) }
        // Cancelled by `isFull`: that is the end, not a failure.
        if let error, !state.isFull { state.sample.error = (error as? URLError)?.code ?? .unknown }
        defer { state.continuation = nil }
        return (state.continuation, state.sample)
      }
      continuation?.resume(returning: sample)
    }
  }
}
