//
//  CatalogRowActions.swift
//  PiraticUI
//
//  The buttons at the end of a «Список» row: «Где смотреть», the watched mark, the bookmark
//  and «…» (Sasha, 2026-12-26). They run the row's own menu, so a press does here exactly
//  what the same line does under a right click.
//

import SwiftUI

/// What a row's buttons show: the viewer's marks on the title, and which it can take.
public struct CatalogRowMarks: Hashable, Sendable {
  public var isBookmarked: Bool
  public var isWatched: Bool
  /// A film, or a title marked as a whole on the device; a Кинопаб series is marked by
  /// episodes, on its page.
  public var canMarkWatched: Bool
  public var canFindWhereToWatch: Bool

  public init(isBookmarked: Bool = false, isWatched: Bool = false,
              canMarkWatched: Bool = false, canFindWhereToWatch: Bool = false) {
    self.isBookmarked = isBookmarked
    self.isWatched = isWatched
    self.canMarkWatched = canMarkWatched
    self.canFindWhereToWatch = canFindWhereToWatch
  }
}

/// Reads the marks from the app's stores. One object for the app's life: a closure in the
/// environment would look new on every pass and redraw every row.
public final class CatalogRowMarkReader: Sendable {
  public let marks: @MainActor @Sendable (MediaCard) -> CatalogRowMarks

  public init(_ marks: @escaping @MainActor @Sendable (MediaCard) -> CatalogRowMarks) {
    self.marks = marks
  }
}

private struct CatalogRowMarkReaderKey: EnvironmentKey {
  static let defaultValue: CatalogRowMarkReader? = nil
}

public extension EnvironmentValues {
  var catalogRowMarkReader: CatalogRowMarkReader? {
    get { self[CatalogRowMarkReaderKey.self] }
    set { self[CatalogRowMarkReaderKey.self] = newValue }
  }
}

public extension View {
  /// The row with its buttons beside it, outside its link: a press on them opens nothing.
  /// tvOS has none: there a row is one stop for the remote, and holding Select opens the menu.
  @ViewBuilder
  func catalogRowActions(_ card: MediaCard, entries: (() -> [MediaCardContextEntry])?) -> some View {
#if os(tvOS)
    self
#else
    if let entries {
      HStack(spacing: 8) {
        self
        CatalogRowButtons(card: card, entries: entries)
      }
    } else {
      self
    }
#endif
  }
}

#if !os(tvOS)
/// From the end: «…» and the bookmark, which every title has, stay in one column down the
/// list; what only some titles take stands before them. An iPhone's row keeps «…» alone.
private struct CatalogRowButtons: View {
  let card: MediaCard
  let entries: () -> [MediaCardContextEntry]

  @Environment(\.catalogRowMarkReader) private var reader
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  /// Moves after a press and when the row comes back on screen: the marks are read anew.
  @State private var revision = 0

  var body: some View {
    let _ = revision
    let marks = reader?.marks(card) ?? CatalogRowMarks()
    HStack(spacing: 0) {
      if horizontalSizeClass != .compact {
        if marks.canFindWhereToWatch {
          button("where-to-watch", "MediaItem_WhereToWatch", systemImage: "magnifyingglass")
        }
        if marks.canMarkWatched {
          button("toggle-watched", marks.isWatched ? "Menu_MarkUnwatched" : "MediaAction_MarkWatchedMenu",
                 systemImage: marks.isWatched ? "checkmark.circle.fill" : "checkmark.circle",
                 isOn: marks.isWatched)
        }
        button(MediaCardContextEntry.quickBookmarkID,
               marks.isBookmarked ? "Remove from Bookmarks" : "Add to Bookmarks",
               systemImage: marks.isBookmarked ? "bookmark.fill" : "bookmark",
               isOn: marks.isBookmarked)
      }
      Menu {
        DeferredMenuContent { MediaCardContextMenuItems(entries: entries()) }
      } label: {
        icon("ellipsis")
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
      .fixedSize()
      .accessibilityLabel(Text("SectionMenuMore"))
    }
    .onAppear { revision += 1 }
  }

  private func button(_ id: String, _ title: LocalizedStringKey, systemImage: String,
                      isOn: Bool = false) -> some View {
    Button {
      run(id)
    } label: {
      icon(systemImage, isOn: isOn)
        .contentTransition(.symbolEffect(.replace))
    }
    .buttonStyle(.plain)
    .help(Text(title))
    .accessibilityLabel(Text(title))
  }

  private func icon(_ name: String, isOn: Bool = false) -> some View {
    Image(systemName: name)
      .font(.body)
      .foregroundStyle(isOn ? Color.Piratic.text : Color.Piratic.subtitle)
      .frame(width: Self.side, height: Self.side)
      .contentShape(Rectangle())
  }

  /// The menu is built on the press, not for every row on screen.
  private func run(_ id: String) {
    for case .action(let action) in entries().flatMap(\.flattened) where action.id == id {
      action.handler()
      break
    }
    withAnimation { revision += 1 }
  }

#if os(macOS)
  private static let side: CGFloat = 32
#else
  private static let side: CGFloat = 44
#endif
}
#endif
