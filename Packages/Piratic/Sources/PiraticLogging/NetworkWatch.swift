//
//  NetworkWatch.swift
//  PiraticLogging
//

#if canImport(Network)
import Foundation
import Network
import Synchronization

/// Tells one network from another by its kind and router, for `EncryptedDNS` and the API
/// hosts. Not by the Wi-Fi's name: that takes the location permission. Two places whose
/// routers share an address look the same; who listens must notice the rest by failures.
public final class NetworkWatch: Sendable {

  public static let shared = NetworkWatch()

  /// A network has settled once the device stayed on it this long: a drop-out or the
  /// cellular minute between two Wi-Fi points is no move.
  private static let settling: DispatchTimeInterval = .seconds(5)

  private struct State {
    /// The last mark, nil with no network. `isKnown` from the first report on.
    var mark: String?
    var isKnown = false
    /// Counts the changes: one that another has followed is not settled.
    var changes = 0
    var onChange: [@Sendable (String?) -> Void] = []
    var onSettled: [@Sendable (String) -> Void] = []
  }

  private let monitor = NWPathMonitor()
  private let queue = DispatchQueue(label: "piratic.network-watch")
  private let state = Mutex(State())

  private init() {
    monitor.pathUpdateHandler = { [weak self] in self?.report(Self.mark(of: $0)) }
    monitor.start(queue: queue)
  }

  /// Every change as it happens, nil for no network; the present one first.
  public func onChange(_ handler: @escaping @Sendable (String?) -> Void) {
    queue.async { [self] in
      let (isKnown, mark) = state.withLock { state in
        state.onChange.append(handler)
        return (state.isKnown, state.mark)
      }
      if isKnown { handler(mark) }
    }
  }

  /// A network the device has stayed on; the present one first.
  public func onSettled(_ handler: @escaping @Sendable (String) -> Void) {
    queue.async { [self] in
      state.withLock { $0.onSettled.append(handler) }
      settle(state.withLock { $0.changes })
    }
  }

  private func report(_ mark: String?) {
    let (change, handlers) = state.withLock { state in
      state.changes += 1
      (state.mark, state.isKnown) = (mark, true)
      return (state.changes, state.onChange)
    }
    handlers.forEach { $0(mark) }
    settle(change)
  }

  private func settle(_ change: Int) {
    queue.asyncAfter(deadline: .now() + Self.settling) { [weak self] in
      guard let self else { return }
      let (mark, handlers) = state.withLock { ($0.changes == change ? $0.mark : nil, $0.onSettled) }
      if let mark { handlers.forEach { $0(mark) } }
    }
  }

  private static func mark(of path: NWPath) -> String? {
    guard path.status == .satisfied else { return nil }
    let isTunnelled = path.usesInterfaceType(.other)
    let kind = path.usesInterfaceType(.cellular) ? "cellular"
      : path.usesInterfaceType(.wifi) ? "wifi"
      : path.usesInterfaceType(.wiredEthernet) ? "wired" : "other"
    // A carrier's gateway changes by the hour.
    let routers = kind == "cellular" ? [] : path.gateways.compactMap { gateway -> String? in
      guard case .hostPort(let host, _) = gateway else { return nil }
      return "\(host)"
    }
    // The IPv6 one may turn up seconds later: the IPv4 one, when there is one.
    let router = routers.filter { $0.contains(".") }.min() ?? routers.min() ?? ""
    return [kind, router, isTunnelled ? "vpn" : ""].filter { !$0.isEmpty }.joined(separator: " ")
  }
}
#endif
