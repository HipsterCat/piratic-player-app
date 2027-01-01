//
//  AppIconBadgePreferences.swift
//  Piratic
//
//  Settings › Notifications › App Icon Badge, and the number of new episodes it shares
//  with the menus and tabs.
//

import Foundation
import KinoPubBackend
import Observation
#if os(macOS)
import AppKit
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

enum AppIconBadgePreferences {
  static let enabledKey = "settings.appIconBadge.enabled"
  static let modeKey = "settings.appIconBadge.mode"

  /// On by default (Sasha, 2026-12-01). Only an explicit Off in Settings is stored,
  /// so viewers who never touched the toggle get the default too.
  static let enabledByDefault = true

  static var isEnabled: Bool {
    UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? enabledByDefault
  }

  static var mode: Mode {
    guard let raw = UserDefaults.standard.string(forKey: modeKey),
          let value = Mode(rawValue: raw) else {
      return .unwatchedEpisodes
    }
    return value
  }

  enum Mode: String, CaseIterable, Identifiable {
    case unwatchedEpisodes
    case showsWithNewEpisodes

    var id: String { rawValue }

    var titleKey: String {
      switch self {
      case .unwatchedEpisodes: return "Unwatched episodes"
      case .showsWithNewEpisodes: return "Shows with new episodes"
      }
    }
  }
}

/// New episodes of the followed series, as one number: on the app icon, beside «Подписки» in
/// the menus and on the tab that leads there. It counts what Settings › Notifications says the
/// icon counts, so whoever saw 20 on the icon finds the same 20 inside (Sasha, 2026-12-26).
@MainActor
@Observable
final class NewEpisodesCount {
  static let shared = NewEpisodesCount()

  /// A copy of the setting, observed: `UserDefaults` alone would not repaint the menus.
  private var mode = AppIconBadgePreferences.mode

  /// nil until the followed list has been fetched. Without an account it is the device's own
  /// follows, and what the last account left that is not among them yet.
  var known: Int? { count(isSignedOut: KinoPubKeptLibrary.shared.isSignedOut) }

  func count(isSignedOut: Bool) -> Int? {
    let lists = WatchingListCache.shared
    let local = SubscriptionCalendar.shared
    if isSignedOut {
      let kept = KinoPubKeptLibrary.shared.unplacedFollows.compactMap(\.unwatchedEpisodes)
      return mode == .unwatchedEpisodes ? kept.reduce(local.localUnwatchedTotal, +) : kept.count + local.localUnwatched.count
    }
    switch mode {
    case .unwatchedEpisodes:
      return lists.followedEpisodeTotal.map { $0 + local.localUnwatchedTotal }
    case .showsWithNewEpisodes:
      return lists.followedShowsWithNew.map { $0 + local.localUnwatched.count }
    }
  }

  func readSetting() {
    let current = AppIconBadgePreferences.mode
    if mode != current { mode = current }
  }
}

/// Pushes `NewEpisodesCount` to the Home Screen / Dock icon.
@MainActor
enum AppIconBadgeController {
  /// After a fetched followed list, a watched episode of a series Кинопаб lacks, or a change
  /// in Settings. With no list fetched yet the icon keeps the number it has.
  static func refresh() {
    NewEpisodesCount.shared.readSetting()
    guard AppIconBadgePreferences.isEnabled else {
      clear()
      return
    }
    // Never asks here: this runs at launch. Without permission the system just shows no
    // badge; the ask comes from following a series or the Settings toggle
    // (`NotificationPermission`, Sasha 2026-12-03).
    guard let count = NewEpisodesCount.shared.known else { return }
    setBadge(count)
  }

  static func signedOut() { clear() }

  private static func clear() {
    setBadge(0)
  }

  private static func setBadge(_ count: Int) {
#if os(macOS)
    // The Dock tile's own badge: `setBadgeCount` left the Dock icon bare on the Mac
    // while Settings said on and allowed (Sasha, 2026-12-03). Number in the system's
    // format, not a forced one.
    NSApplication.shared.dockTile.badgeLabel = count > 0
      ? count.formatted(.number.grouping(.never)) : nil
#elseif canImport(UserNotifications)
    UNUserNotificationCenter.current().setBadgeCount(count) { _ in }
#endif
  }
}
