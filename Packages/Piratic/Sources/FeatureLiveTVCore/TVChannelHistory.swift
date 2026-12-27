//
//  TVChannelHistory.swift
//  FeatureLiveTVCore
//

import Foundation

/// Which channels this device played, how often and when last — enough for the
/// «Недавние» and «Частые» orders. Local to the device, a few bytes per channel.
public enum TVChannelHistory {
  public struct Entry: Codable, Equatable {
    public var plays: Int
    public var lastAt: Date
  }

  public typealias Ledger = [Int: Entry]

  static let storageKey = "tvChannelHistory.v1"

  public static func ledger(in defaults: UserDefaults = .standard) -> Ledger {
    defaults.data(forKey: storageKey)
      .flatMap { try? JSONDecoder().decode(Ledger.self, from: $0) } ?? [:]
  }

  /// One play of `channelID`, as the live player opens it.
  public static func record(_ channelID: Int, at date: Date = Date(), in defaults: UserDefaults = .standard) {
    var ledger = ledger(in: defaults)
    var entry = ledger[channelID] ?? Entry(plays: 0, lastAt: date)
    entry.plays += 1
    entry.lastAt = date
    ledger[channelID] = entry
    guard let data = try? JSONEncoder().encode(ledger) else { return }
    defaults.set(data, forKey: storageKey)
  }
}
