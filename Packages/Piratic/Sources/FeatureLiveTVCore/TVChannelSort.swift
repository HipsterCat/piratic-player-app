//
//  TVChannelSort.swift
//  FeatureLiveTVCore
//

import Foundation
import KinoPubBackend

/// How the TV page lists its channels: kino.pub's own order, the ones watched last or
/// most, or by name (Asana «TV page: контрол сортировки каналов», «TV: frequently
/// watched / recent»). Remembered per device.
/// The words of its menu are the app's (`LiveTVModule.swift`).
public enum TVChannelSort: String, CaseIterable, Identifiable {
  case standard, recent, frequent, title

  public static let storageKey = "tvChannelSort"

  public var id: String { rawValue }

  /// Ties keep kino.pub's order, so channels never watched stay where they were.
  public func sorted(_ channels: [TVChannel], history: TVChannelHistory.Ledger) -> [TVChannel] {
    let indexed = Array(channels.enumerated())
    func ordered(_ before: (TVChannel, TVChannel) -> Bool?) -> [TVChannel] {
      indexed.sorted { lhs, rhs in
        before(lhs.element, rhs.element) ?? (lhs.offset < rhs.offset)
      }.map(\.element)
    }
    switch self {
    case .standard:
      return channels
    case .recent:
      return ordered { lhs, rhs in
        let l = history[lhs.id]?.lastAt ?? .distantPast
        let r = history[rhs.id]?.lastAt ?? .distantPast
        return l == r ? nil : l > r
      }
    case .frequent:
      return ordered { lhs, rhs in
        let l = history[lhs.id]?.plays ?? 0
        let r = history[rhs.id]?.plays ?? 0
        return l == r ? nil : l > r
      }
    case .title:
      return ordered { lhs, rhs in
        switch lhs.title.localizedStandardCompare(rhs.title) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: nil
        }
      }
    }
  }
}
