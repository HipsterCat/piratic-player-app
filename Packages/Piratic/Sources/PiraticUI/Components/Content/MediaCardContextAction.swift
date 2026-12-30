//
//  MediaCardContextAction.swift
//

import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Where a card is shown — artwork URL for debug (and later surface-specific
/// actions) differs between shelf lockups and featured banners.
public enum MediaCardContextSurface: Sendable {
  case shelf
  case banner
  /// Detail-page seasons rail — episode tiles, not series shelves.
  case episodeRail
}

/// One entry in a card's long-press menu. Titles are resolved by the app so this
/// package stays free of localization tables.
public struct MediaCardContextAction: Identifiable {
  public let id: String
  public let title: String
  /// Nil: the row is its name alone (a bookmark folder).
  public let systemImage: String?
  public let role: ButtonRole?
  /// When true, render as a menu `Toggle` (leading checkmark when on) — bookmark folders.
  public let isSelection: Bool
  public let isOn: Bool
  public let handler: () -> Void
  /// Set: the row is the system Share (`ShareLink`) for this page, and `handler` is unused.
  public var shareURL: URL?
#if os(macOS)
  public var applicationIcon: NSImage?

  @MainActor @ViewBuilder
  public var menuLabel: some View {
    if let applicationIcon {
      Label {
        Text(title)
      } icon: {
        Image(nsImage: applicationIcon).renderingMode(.original)
      }
    } else {
      label
    }
  }
#endif

  /// The name, after its symbol if it has one.
  @MainActor @ViewBuilder
  public var label: some View {
    if let systemImage {
      Label(title, systemImage: systemImage)
    } else {
      Text(verbatim: title)
    }
  }

  public init(id: String,
              title: String,
              systemImage: String?,
              role: ButtonRole? = nil,
              isSelection: Bool = false,
              isOn: Bool = false,
              shareURL: URL? = nil,
              handler: @escaping () -> Void) {
    self.shareURL = shareURL
    self.id = id
    self.title = title
    self.systemImage = systemImage
    self.role = role
    self.isSelection = isSelection
    self.isOn = isOn
    self.handler = handler
  }
}

/// Flat list with dividers and one-level submenus — enough for Apple-style card menus.
public enum MediaCardContextEntry: Identifiable {
  case action(MediaCardContextAction)
  /// `footer` sits below the children, after a line (e.g. New Folder).
  case submenu(id: String,
               title: String,
               systemImage: String,
               children: [MediaCardContextAction],
               footer: [MediaCardContextAction])
  case divider(id: String)
  /// The row of small buttons at the top of an iOS menu, as Apple Podcasts draws
  /// Download · Save · Share (Sasha, 2026-12-18: Скачать · Сохранить · Подписаться/Инфо).
  /// iPhone/iPad draw it with a `ControlGroup` (icon over word); elsewhere its actions are
  /// plain rows.
  case quickRow(id: String, actions: [MediaCardContextAction])
  /// Rows under a small grey heading: a video's full name, which its card cuts short.
  case section(id: String, title: String, actions: [MediaCardContextAction])

  public var id: String {
    switch self {
    case .action(let action): return action.id
    case .submenu(let id, _, _, _, _): return id
    case .divider(let id): return id
    case .quickRow(let id, _): return id
    case .section(let id, _, _): return id
    }
  }

  /// The entry as plain rows: a quick row's actions one by one, anything else itself.
  public var flattened: [MediaCardContextEntry] {
    if case .quickRow(_, let actions) = self { return actions.map { .action($0) } }
    return [self]
  }
}

public extension MediaCardContextEntry {
  /// Safari's one-press «Add to Bookmarks» / «Remove from Bookmarks». A hero's Bookmarks
  /// button runs it on a press and keeps the folder submenu for the long press.
  static let quickBookmarkID = "bookmark-quick"
  /// The top row of small buttons (`quickRow`).
  static let quickRowID = "quick-row"

  /// The row that opens what the card stands for: the title's page, an episode's Info. A tap
  /// on the menu's enlarged preview does the same.
  static func opening(in entries: [MediaCardContextEntry]) -> MediaCardContextAction? {
    for entry in entries {
      if case .action(let action) = entry, ["go-to-title", "info"].contains(action.id) { return action }
    }
    return nil
  }

  /// The one-press bookmark action among `entries`, if the app offered one.
  static func quickBookmark(in entries: [MediaCardContextEntry]) -> MediaCardContextAction? {
    for entry in entries.flatMap(\.flattened) {
      if case .action(let action) = entry, action.id == quickBookmarkID { return action }
    }
    return nil
  }
}
