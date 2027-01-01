//
//  LibrarySection.swift
//  Piratic
//

import Foundation
import KinoPubBackend

/// One entry of the Library sidebar. Sections are the *destinations* of the Library
/// tab — each shows its own vertical poster grid, none of them is a shelf row.
///
/// Order (Sasha, 2026-10-11): Подписки, Продолжить, Все закладки, bookmark folders,
/// История at the bottom. Apple TV has no «Все закладки» row beside the folders
/// (`LibraryModel.bookmarkRows`).
///
/// `folder` carries only the id on purpose. A `Bookmark` value changes whenever its
/// item count or `updated` stamp does, so selecting on the whole model would drop the
/// user's selection every time the folder list refreshes. Titles and counts come from
/// `LibraryModel.folders` at draw time.
enum LibrarySection: Hashable, Codable {
  case watchlist
  case unwatched
  case allBookmarks
  case history
  case downloads
  case savedTitles(SavedTitlesSource)
  case folder(Int)

  /// The device's own bookmarks as a «Закладки» row beside the account's folders: only when
  /// none of those is the one that lists them (`LocalBookmarkHome.folder`).
  static let localBookmarks = LibrarySection.folder(LocalBookmarkStore.folderID)

  /// The account's folder of the row; the device's own row is not a folder to rename.
  var renamableFolderID: Int? {
    guard case .folder(let id) = self, self != .localBookmarks else { return nil }
    return id
  }

  /// Fixed rows above the folders, in sidebar order. History is not here — it sits
  /// under the folders. Downloads stays behind `FeatureFlags.downloadsEnabled`.
  static var leadingFixed: [LibrarySection] {
    [.watchlist, .unwatched, .allBookmarks]
  }

  static var trailingFixed: [LibrarySection] {
    FeatureFlags.downloadsEnabled ? [.downloads, .history] : [.history]
  }

  /// Legacy name used by macOS's `List` of non-folder rows.
  static var fixed: [LibrarySection] { leadingFixed + trailingFixed }

  /// SF Symbol for a fixed row. Folders have none here; Apple TV gives them the bookmark
  /// (`LibraryModel.symbol(for:)`).
  var systemImage: String? {
    switch self {
    case .watchlist: return "bell.fill"
    case .unwatched: return "play.circle.fill"
    case .allBookmarks: return "bookmark.fill"
    case .history: return "clock.fill"
    case .downloads: return "arrow.down.to.line"
    case .savedTitles(let source): return source.systemImage
    case .folder: return nil
    }
  }

  /// Title for everything but folders — a folder's title is whatever the user named
  /// it, so it comes from `LibraryModel.title(for:)`.
  var fixedTitle: String? {
    switch self {
    case .watchlist: return "Library_Subscriptions".localized
    case .unwatched: return "Library_Unfinished".localized
    case .allBookmarks: return "Library_AllBookmarks".localized
    case .history: return "History".localized
    case .downloads: return "Downloaded".localized
    case .savedTitles(let source): return source.title
    case .folder: return nil
    }
  }

  /// Following and bookmark grids are membership lists — a ribbon on every poster
  /// would be noise. Continue / History / Downloads keep the normal bookmark glyph.
  var hidesCardBookmarkSymbol: Bool {
    switch self {
    case .watchlist, .allBookmarks, .folder: return true
    case .unwatched, .history, .downloads, .savedTitles: return false
    }
  }

  /// Its cards are 16:9 stills, so its skeleton is too; every other list is of covers.
  var listsStills: Bool {
    switch self {
    case .unwatched, .history: return true
    case .watchlist, .allBookmarks, .folder, .downloads, .savedTitles: return false
    }
  }

  /// Where this section's first page lives in `ContentStore`. `nil` for Downloads —
  /// those are local files owned by `DownloadsCenter`, nothing to cache from network.
  var rowKey: RowKey? {
    switch self {
    case .watchlist: return .watchlist
    case .unwatched: return .unfinishedSerials
    case .allBookmarks: return .allBookmarks
    case .history: return .history
    case .downloads, .localBookmarks, .savedTitles: return nil
    case .folder(let id): return .folder(id)
    }
  }

  /// History, folders, and the combined bookmarks list keep paging; watching endpoints
  /// answer in one shot.
  var isPaginated: Bool {
    switch self {
    case .localBookmarks: return false
    case .history, .folder, .allBookmarks: return true
    case .watchlist, .unwatched, .downloads, .savedTitles: return false
    }
  }

  var usesCardGrid: Bool {
    if case .savedTitles = self { return false }
    return self != .downloads
  }

  // MARK: - Persistence

  /// Stable string for remembering the last selection across the session. Must not
  /// encode anything that changes with a refresh.
  var persistenceID: String {
    switch self {
    case .watchlist: return "watchlist"
    case .unwatched: return "unwatched"
    case .allBookmarks: return "allBookmarks"
    case .history: return "history"
    case .downloads: return "downloads"
    case .savedTitles(let source): return "savedTitles:\(source.rawValue)"
    case .folder(let id): return "folder:\(id)"
    }
  }

  init?(persistenceID: String) {
    switch persistenceID {
    case "watchlist": self = .watchlist
    case "unwatched": self = .unwatched
    case "allBookmarks": self = .allBookmarks
    case "history": self = .history
    case "downloads": self = .downloads
    // The row «Не на Кинопабе» was until 2026-12-26.
    case "notOnKinopub": self = .localBookmarks
    default:
      guard persistenceID.hasPrefix("folder:"),
            let id = Int(persistenceID.dropFirst("folder:".count)) else { return nil }
      self = .folder(id)
    }
  }
}

/// What an empty Library pane says. No buttons: the header chips (sort,
/// a folder's Rename / Delete) stay, and they are the way out.
struct LibraryPaneEmpty: Equatable {
  var titleKey: String
  var systemImage: String
  var messageKey: String

  /// `nil` when the pane has something to show, or it is Downloads (that screen has
  /// its own empty state). A filter that removed every card speaks for the filter.
  static func make(section: LibrarySection,
                    visibleCount: Int,
                    filtersActive: Bool,
                    hasOlder: Bool = false) -> LibraryPaneEmpty? {
    guard visibleCount == 0 else { return nil }
    if filtersActive {
      return LibraryPaneEmpty(titleKey: "No Results",
                              systemImage: "magnifyingglass",
                              messageKey: hasOlder ? "History_NoneOfTypeYet" : "Nothing Matches These Filters")
    }
    let symbol = section.systemImage ?? "bookmark"
    switch section {
    case .watchlist:
      return LibraryPaneEmpty(titleKey: "Library_EmptySubscriptions",
                              systemImage: symbol,
                              messageKey: "Library_EmptySubscriptionsMessage")
    case .unwatched:
      return LibraryPaneEmpty(titleKey: "Library_EmptyContinue",
                              systemImage: symbol,
                              messageKey: "Library_EmptyContinueMessage")
    case .history:
      return LibraryPaneEmpty(titleKey: "No History",
                              systemImage: symbol,
                              messageKey: "Library_EmptyHistoryMessage")
    case .allBookmarks, .localBookmarks:
      return LibraryPaneEmpty(titleKey: "No Bookmarks",
                              systemImage: symbol,
                              messageKey: "Library_EmptyBookmarksMessage")
    case .folder:
      return LibraryPaneEmpty(titleKey: "Library_EmptyFolder",
                              systemImage: symbol,
                              messageKey: "Library_EmptyFolderMessage")
    case .downloads, .savedTitles:
      return nil
    }
  }
}
