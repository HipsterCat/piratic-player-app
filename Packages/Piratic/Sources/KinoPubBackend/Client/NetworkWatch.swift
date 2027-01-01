//
//  NetworkWatch.swift
//  KinoPubBackend
//

#if canImport(Network)
import Foundation
import Network
import Synchronization

/// Tells one network from another for `APIHostPool`, by its kind and router. Not the Wi-Fi's
/// name: that takes the location permission. Two places whose routers share an address look
/// the same; there the pool notices a blocked host by its failures.
public final class NetworkWatch: Sendable {

  /// A network counts once the device has stayed on it this long: a drop-out or the cellular
  /// minute between two Wi-Fi points is no move.
  private static let settling: DispatchTimeInterval = .seconds(5)

  private let monitor = NWPathMonitor()
  private let queue = DispatchQueue(label: "piratic.network-watch")
  /// Counts the changes: one that another has followed is dropped.
  private let changes = Mutex(0)

  public init(onChange: @escaping @Sendable (String) -> Void) {
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      let change = changes.withLock { count in
        count += 1
        return count
      }
      guard let mark = Self.mark(of: path) else { return }
      queue.asyncAfter(deadline: .now() + Self.settling) { [weak self] in
        guard let self, changes.withLock({ $0 }) == change else { return }
        onChange(mark)
      }
    }
    monitor.start(queue: queue)
  }

  deinit { monitor.cancel() }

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
