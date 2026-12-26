//
//  DevicePower.swift
//  PiraticUI
//

import Foundation

/// Hardware capability checks that change which rendering path we take.
public enum DevicePower {
#if os(tvOS)
  /// `AppleTV14,x` (A15, 3rd-gen 4K) is the first Apple TV with headroom for
  /// per-frame backdrop sampling over 4K video; earlier boxes opt into cheaper
  /// paths. False off tvOS hardware — the simulator reports the host machine
  /// string, so this never fires there.
  public static let isLowPowerAppleTV: Bool = {
    guard machine.hasPrefix("AppleTV") else { return false }
    let major = Int(machine.dropFirst("AppleTV".count).prefix(while: \.isNumber)) ?? 0
    return major > 0 && major < 14
  }()

  /// Apple TV HD and the first Apple TV 4K: tvOS 26 draws no Liquid Glass on them, and
  /// there is no API that says so. The simulator draws glass for these models too, unless
  /// the app is built with `UIDesignRequiresCompatibility`, so here it answers by the
  /// simulated model and only corners drawn into pictures change with it.
  public static let drawsFlatLook: Bool = {
    let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? machine
    return model == "AppleTV5,3" || model == "AppleTV6,2"
  }()

  private static let machine: String = {
    var systemInfo = utsname()
    uname(&systemInfo)
    return withUnsafeBytes(of: &systemInfo.machine) { raw in
      String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
  }()
#else
  public static let isLowPowerAppleTV = false
#endif
}
