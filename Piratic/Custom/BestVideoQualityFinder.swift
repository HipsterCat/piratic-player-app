//
//  BestVideoQualityFinder.swift
//  Piratic

import Foundation
#if canImport(UIKit)
import UIKit
#endif
import SystemConfiguration
import Reachability
import KinoPubBackend

@MainActor
struct BestVideoQualityFinder {
  // visionOS has no `UIScreen` to cap the rung by, so it takes the top hls4 rung, as the Mac.

#if canImport(UIKit) && !os(macOS) && !os(visionOS)
  /// Vertical display capability in pixels, matched against `FileInfo.resolution` (e.g. 1080 from "1080p").
  /// Uses `nativeBounds` so Apple TV 4K reports ~2160 rather than the 1080pt UI buffer.
  private static var deviceCapabilitySize: CGFloat {
    guard let screen = preferredScreen() else { return 1080 }
    let pixels = screen.nativeBounds.size
    return min(pixels.width, pixels.height)
  }

  private static func preferredScreen() -> UIScreen? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    if let active = scenes.first(where: { $0.activationState == .foregroundActive }) {
      return active.screen
    }
    return scenes
      .max {
        min($0.screen.nativeBounds.width, $0.screen.nativeBounds.height)
          < min($1.screen.nativeBounds.width, $1.screen.nativeBounds.height)
      }?
      .screen
  }
#endif

  private static func currentNetworkStatus() -> Reachability.Connection {
    guard let reachability = try? Reachability() else { return .unavailable }
    return reachability.connection
  }

  private static func isConnectionGood() -> Bool {
    currentNetworkStatus() == .wifi
  }

  /// The display height to fit the hls4 rung to, when the connection is good enough to
  /// choose one; nil takes the top rung (the Mac, visionOS, cellular).
  private static var fittingHeight: Int? {
#if canImport(UIKit) && !os(macOS) && !os(visionOS)
    isConnectionGood() ? Int(deviceCapabilitySize) : nil
#else
    nil
#endif
  }

  /// The rules live in `KinoPubDelivery` (KinoPubBackend), shared with `KinoPubProvider`;
  /// this only adds what the device knows: its screen and its connection.
  static func findBestURL(for files: [FileInfo]) -> String {
    KinoPubDelivery.bestURL(in: files, fitting: fittingHeight)
  }

  // MARK: - Delivery fallbacks

  /// The same title by every way kino.pub delivers it, in the order the player tries them
  /// (`KinoPubDelivery.chain`).
  static func deliveryChain(for files: [FileInfo],
                            maxHeight: Int? = StreamQuality.current.maxHeight) -> [URL] {
    KinoPubDelivery.chain(for: files, fitting: fittingHeight, maxHeight: maxHeight)
  }

  /// `chain` with the links on `hosts` moved to the end, order otherwise kept: a host that
  /// just failed to start a stream is tried last, not first, on the next title.
  static func demoting(_ chain: [URL], hosts: Set<String>) -> [URL] {
    KinoPubDelivery.demoting(chain, hosts: hosts)
  }
}

/// Stream hosts that recently could not start a stream, for this run of the app only. With
/// kino.pub's manifest host blocked, every episode would otherwise spend the start watchdog
/// on it before the CDN link plays. A host that starts a stream is forgiven at once.
@MainActor
enum StreamHostHealth {
  static let memory: TimeInterval = 15 * 60
  private static var failures: [String: Date] = [:]

  static func noteFailure(_ url: URL?, now: Date = Date()) {
    guard let host = url?.host else { return }
    failures[host] = now
  }

  static func noteSuccess(_ url: URL?) {
    guard let host = url?.host else { return }
    failures[host] = nil
  }

  static func recentlyFailed(now: Date = Date()) -> Set<String> {
    Set(failures.filter { now.timeIntervalSince($0.value) < memory }.keys)
  }

  static func reset() { failures = [:] }
}
