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

/// Кинопаб serves the `hls4` / `hls2` master from its API host (piratic-watch docs/player-app/providers/kinopub/hls.md),
/// the one the links were asked at, and every start waits for it before the CDN hears
/// anything. On Sasha's Mac (2027-01-01) that host was a mirror which did not answer: 8 to
/// 25 s of every start went there.
///
/// - **Before the press:** `warm` fetches it with the links; the player takes the answer, or
///   joins the request already running.
/// - **No answer for `hedgeDelay` after a press:** the same path is asked at one more address,
///   and the first playlist wins. One, and only for a viewer who waits: on a weak network
///   everything is slow, and asking ahead must not double the requests. Other addresses are
///   tried only after a failure.
/// - **A refusal (403, 410) is final:** it is about the link, and the player gets fresh ones.
public final class StreamMasterStore: Sendable {

  public struct Master: Sendable, Equatable {
    public let data: Data
    /// Where it came from: what it names may be relative to that.
    public let base: URL
  }

  public typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  /// How long a press waits for one address before one more is asked. A working one answers
  /// a fresh connection from Dubai in 0.8–1.3 s, so this is silence, not slowness.
  public static let hedgeDelay: TimeInterval = 4
  /// As `MediaLinksResolver` keeps the links themselves.
  public static let lifetime: TimeInterval = 30 * 60
  private static let capacity = 24

  private struct Kept {
    let master: Master
    let at: Date
  }

  private struct Running {
    let id = UUID()
    let task: Task<Master, any Error>
    let at: Date
    /// Asked ahead of a press: at the link's own address alone.
    let isAhead: Bool
  }

  private struct State {
    var kept: [URL: Kept] = [:]
    var running: [URL: Running] = [:]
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

  /// The master at `url` for a viewer who waits: kept, on its way, or asked now.
  public func master(at url: URL) async throws -> Master {
    try await master(at: url, ahead: false)
  }

  /// Has it ready for the press. Silent on failure: the player asks again and reports.
  public func warm(_ url: URL) async {
    _ = try? await master(at: url, ahead: true)
  }

  private func master(at url: URL, ahead: Bool) async throws -> Master {
    enum Found { case kept(Master), running(Running), asked(Running) }
    let found: Found = state.withLock { state in
      if let kept = state.kept[url], now().timeIntervalSince(kept.at) < Self.lifetime { return .kept(kept.master) }
      let current = state.running[url]
      if let current, ahead || !current.isAhead { return .running(current) }
      let others = ahead ? [] : addresses(url)
      let made = Task { [send, hedgeDelay] in
        // The press takes over the request made ahead of it, and its time counts.
        let head = current.map { current in Head(task: current.task, waited: Date().timeIntervalSince(current.at)) }
        return try await Self.fetch([url] + others, head: head, send: send, hedgeDelay: hedgeDelay)
      }
      let running = Running(task: made, at: Date(), isAhead: ahead)
      state.running[url] = running
      return .asked(running)
    }
    switch found {
    case .kept(let master): return master
    case .running(let running): return try await running.task.value
    case .asked(let running):
      let result = await running.task.result
      state.withLock { state in
        // Dropped or taken over meanwhile: the answer is for who asked.
        guard state.running[url]?.id == running.id else { return }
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

  /// A request for the first address that is already on its way.
  private struct Head: Sendable {
    let task: Task<Master, any Error>
    let waited: TimeInterval
  }

  private static func fetch(_ urls: [URL], head: Head?, send: @escaping Send,
                            hedgeDelay: TimeInterval) async throws -> Master {
    try await withThrowingTaskGroup(of: Step.self) { group in
      defer { group.cancelAll() }
      var waiting = urls.dropFirst()
      var open = 1
      if let head {
        group.addTask { await value(of: head.task) }
      } else {
        let first = urls[0]
        group.addTask { await ask(first, send: send) }
      }
      if !waiting.isEmpty {
        let delay = max(0, hedgeDelay - (head?.waited ?? 0))
        group.addTask {
          try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
          return .silent
        }
      }
      var overtaken = false
      while let step = try await group.next() {
        switch step {
        case .answered(let master):
          return master
        case .failed(let error, let isFinal):
          open -= 1
          if isFinal || (waiting.isEmpty && open == 0) { throw error }
          // Another is still asked: its answer first.
          guard open == 0 else { continue }
        case .silent:
          // The first has failed already, and the next is being asked in its place.
          guard !overtaken else { continue }
        }
        overtaken = true
        guard let next = waiting.popFirst() else { continue }
        open += 1
        group.addTask { await ask(next, send: send) }
      }
      throw URLError(.cannotConnectToHost)
    }
  }

  /// Awaiting a task's value ignores cancellation, and an overtaken request must not hold
  /// the answer back: the request is dropped with the wait.
  private static func value(of task: Task<Master, any Error>) async -> Step {
    await withTaskCancellationHandler {
      do { return .answered(try await task.value) } catch {
        let error = (error as? URLError) ?? URLError(.cannotConnectToHost)
        return .failed(error, isFinal: error.code == .noPermissionsToReadFile)
      }
    } onCancel: {
      task.cancel()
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
