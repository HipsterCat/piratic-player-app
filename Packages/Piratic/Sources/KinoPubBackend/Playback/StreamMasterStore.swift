//
//  StreamMasterStore.swift
//  KinoPubBackend
//
//  The master playlist of a Кинопаб stream: asked before the press, kept while its links
//  live, and asked at another of Кинопаб's addresses when the first one is silent.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization

/// Кинопаб serves the `hls4` / `hls2` master from its API host (docs/providers/kinopub/hls.md),
/// the one the links were asked at, and every start waits for it before the CDN hears
/// anything. On Sasha's Mac (2027-01-01) that host was a mirror which did not answer: 8 to
/// 25 s of every start went there.
///
/// - **Before the press:** `warm` fetches it with the links; the player takes the answer, or
///   joins the request already running.
/// - **No answer for `hedgeDelay`:** the same path is asked at the next address too, and the
///   first playlist wins. A slow address is not cancelled by it, only overtaken.
/// - **A refusal (403, 410) is final:** it is about the link, and the player gets fresh ones.
public final class StreamMasterStore: Sendable {

  public struct Master: Sendable, Equatable {
    public let data: Data
    /// Where it came from: what it names may be relative to that.
    public let base: URL
  }

  public typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  /// How long one address is waited for before the next is asked as well. A working one
  /// answers a fresh connection from Dubai in 0.8–1.3 s.
  public static let hedgeDelay: TimeInterval = 2
  /// As `MediaLinksResolver` keeps the links themselves.
  public static let lifetime: TimeInterval = 30 * 60
  private static let capacity = 24

  private struct Kept {
    let master: Master
    let at: Date
  }

  private struct State {
    var kept: [URL: Kept] = [:]
    var running: [URL: (id: UUID, task: Task<Master, any Error>)] = [:]
  }

  private let state = Mutex(State())
  private let send: Send
  private let addresses: @Sendable (URL) -> [URL]
  private let hedgeDelay: TimeInterval
  private let now: @Sendable () -> Date

  /// - Parameter addresses: where else the same master is served, in the order to ask.
  public init(send: @escaping Send, addresses: @escaping @Sendable (URL) -> [URL],
              hedgeDelay: TimeInterval = StreamMasterStore.hedgeDelay,
              now: @escaping @Sendable () -> Date = { Date() }) {
    self.send = send
    self.addresses = addresses
    self.hedgeDelay = hedgeDelay
    self.now = now
  }

  /// The master at `url`: kept, on its way, or asked now.
  public func master(at url: URL) async throws -> Master {
    let id = UUID()
    let task: Task<Master, any Error>
    let isNew: Bool
    (task, isNew) = state.withLock { state in
      if let kept = state.kept[url], now().timeIntervalSince(kept.at) < Self.lifetime {
        return (Task { kept.master }, false)
      }
      if let running = state.running[url] { return (running.task, false) }
      let made = Task { [send, addresses, hedgeDelay] in
        try await Self.fetch([url] + addresses(url), send: send, hedgeDelay: hedgeDelay)
      }
      state.running[url] = (id, made)
      return (made, true)
    }
    guard isNew else { return try await task.value }
    let result = await task.result
    state.withLock { state in
      // Dropped meanwhile: the answer is for who asked, not for the next play.
      guard state.running[url]?.id == id else { return }
      state.running[url] = nil
      guard case .success(let master) = result else { return }
      if state.kept.count >= Self.capacity,
         let oldest = state.kept.min(by: { $0.value.at < $1.value.at })?.key {
        state.kept[oldest] = nil
      }
      state.kept[url] = Kept(master: master, at: now())
    }
    return try result.get()
  }

  /// Has it ready for the press. Silent on failure: the player asks again and reports.
  public func warm(_ url: URL) async {
    _ = try? await master(at: url)
  }

  /// The stream did not open from it: the next start asks again.
  public func drop(_ url: URL) {
    state.withLock {
      $0.kept[url] = nil
      $0.running[url] = nil
    }
  }

  /// Another account, server or stream type.
  public func clear() {
    state.withLock { $0 = State() }
  }

  /// Кинопаб's own master, by its path: a CDN link or another source's playlist is left to
  /// whoever plays it.
  public static func isMaster(_ url: URL) -> Bool {
    url.pathExtension.lowercased() == "m3u8" && url.path.hasPrefix("/manifest/")
  }

  /// `url` at the other hosts. Only the ones that serve the API at their root: under a
  /// prefix (`kino.watch/api`) the path answers 404 (2027-01-01).
  public static func addresses(of url: URL, hosts: [URL]) -> [URL] {
    guard isMaster(url), let own = url.host,
          hosts.contains(where: { $0.host == own }) else { return [] }
    return hosts.compactMap { host in
      guard let name = host.host, name != own, host.path.isEmpty || host.path == "/",
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
      parts.host = name
      return parts.url
    }
  }

  // MARK: - Asking

  private enum Step: Sendable {
    case answered(Master)
    case failed(URLError, isFinal: Bool)
    case silent
  }

  private static func fetch(_ urls: [URL], send: @escaping Send, hedgeDelay: TimeInterval) async throws -> Master {
    try await withThrowingTaskGroup(of: Step.self) { group in
      var waiting = urls[...]
      var open = 0
      var lastError = URLError(.cannotConnectToHost)
      func askNext() {
        guard let url = waiting.popFirst() else { return }
        open += 1
        group.addTask { await ask(url, send: send) }
        guard !waiting.isEmpty else { return }
        group.addTask {
          try? await Task.sleep(nanoseconds: UInt64(hedgeDelay * 1_000_000_000))
          return .silent
        }
      }
      askNext()
      defer { group.cancelAll() }
      while let step = try await group.next() {
        switch step {
        case .answered(let master):
          return master
        case .failed(let error, let isFinal):
          open -= 1
          if isFinal { throw error }
          lastError = error
          if waiting.isEmpty, open == 0 { throw lastError }
          // A timer may still be running; asking now only asks sooner.
          askNext()
        case .silent:
          askNext()
        }
      }
      throw lastError
    }
  }

  private static func ask(_ url: URL, send: Send) async -> Step {
    do {
      let (data, response) = try await send(URLRequest(url: url))
      let status = (response as? HTTPURLResponse)?.statusCode ?? 200
      if [403, 410].contains(status) {
        return .failed(URLError(.noPermissionsToReadFile), isFinal: true)
      }
      // A front's own page with a 200 is no playlist either.
      guard (200..<300).contains(status), data.starts(with: Data("#EXTM3U".utf8)) else {
        return .failed(URLError(.badServerResponse), isFinal: false)
      }
      return .answered(Master(data: data, base: response.url ?? url))
    } catch {
      return .failed((error as? URLError) ?? URLError(.cannotConnectToHost), isFinal: false)
    }
  }
}
