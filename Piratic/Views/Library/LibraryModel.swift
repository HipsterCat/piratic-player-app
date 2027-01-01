//
//  LibraryModel.swift
//  Piratic
//

import Foundation
import Combine
import KinoPubBackend
import PiraticMedia
import PiraticUI
import PiraticLogging
import OSLog

/// Owns the Library sidebar: which section is selected, and the bookmark folders
/// (with their counts) that follow the fixed sections. Section *contents* belong to
/// `LibrarySectionCatalog` — this type never fetches items.
@MainActor
final class LibraryModel: ObservableObject {

  @Published private(set) var folders: [Bookmark] = []
  /// Library always has a selection; `.watchlist` is the product default when there
  /// is nothing remembered or the remembered folder is gone.
  @Published var selection: LibrarySection = .watchlist
  /// How many bookmarks the device itself keeps: part of «Закладки» and of its number.
  @Published private(set) var localBookmarkCount = 0
  @Published private(set) var foldersFailed = false
  @Published private(set) var foldersError: Error?

  /// New-folder alert state, driven from the sidebar's "Create bookmark" row.
  @Published var isCreatingFolder = false
  @Published var newFolderName = ""
  /// Rename alert: the folder being renamed, and the field.
  @Published var folderToRename: Bookmark?
  @Published var renameFolderName = ""
  /// Delete confirmation: the folder waiting on "Delete".
  @Published var folderToDelete: Bookmark?

  private let contentService: VideoContentService
  private let actionsService: UserActionsService
  private let authState: AuthState
  private let errorHandler: ErrorHandler
  private let store: ContentStore
  private let defaults: UserDefaults
  private let knownFolders: BookmarkFoldersStore
  private var bag = Set<AnyCancellable>()

  private static let selectionKey = "libraryLastSection"
  /// «Моё» without Кинопаб (Apple TV): the same shell, its rows this device's own
  /// Подписки, Недосмотрено, Закладки and История (Sasha, 2026-12-16: «Моё» stays the page he knows).
  let isGuest: Bool

  /// The rows of «Моё» without Кинопаб.
  static let guestSections: [LibrarySection] = [.watchlist, .unwatched, .allBookmarks, .history]

  init(contentService: VideoContentService,
       actionsService: UserActionsService,
       authState: AuthState,
       errorHandler: ErrorHandler,
       store: ContentStore = AppContext.shared.contentStore,
       defaults: UserDefaults = .standard,
       knownFolders: BookmarkFoldersStore = .shared,
       isGuest: Bool = false) {
    self.isGuest = isGuest
    self.contentService = contentService
    self.actionsService = actionsService
    self.authState = authState
    self.errorHandler = errorHandler
    self.store = store
    self.defaults = defaults
    self.knownFolders = knownFolders
    if let saved = defaults.string(forKey: Self.selectionKey),
       let section = LibrarySection(persistenceID: saved),
       // A remembered Downloads selection outlives the flag being turned off.
       section != .downloads || FeatureFlags.downloadsEnabled {
      selection = section
    }
    if isGuest, !Self.guestSections.contains(selection) {
      selection = .allBookmarks
    }
    localBookmarkCount = currentLocalBookmarkCount
#if os(tvOS)
    if !isGuest {
      // The folders of the last visit, so the row of bookmarks opens under its own name
      // instead of changing from «Закладки» when the list answers.
      folders = knownFolders.folders.recentlyUpdatedFirst()
      keepSelectionOnBookmarkRows(was: [.allBookmarks])
      // A folder made or deleted from a card's menu reaches the rows at once.
      knownFolders.$folders
        .dropFirst()
        .receive(on: RunLoop.main)
        .sink { [weak self] in self?.showFolders($0.recentlyUpdatedFirst()) }
        .store(in: &bag)
    }
#endif
    LocalBookmarkStore.shared.$records
      .dropFirst()
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.localBookmarksChanged() }
      .store(in: &bag)
  }

  private var currentLocalBookmarkCount: Int {
    isGuest ? LocalBookmarkStore.shared.bookmarks.count : LocalBookmarkHome.deviceCount
  }

  private func localBookmarksChanged() {
    let count = currentLocalBookmarkCount
    guard count != localBookmarkCount else { return }
#if os(tvOS)
    let before = bookmarkRows
    localBookmarkCount = count
    if !isGuest { keepSelectionOnBookmarkRows(was: before) }
#else
    localBookmarkCount = count
#endif
  }

  // MARK: - Sidebar contents

  /// Every row the Apple TV sidebar draws: Подписки, Продолжить, the bookmark folders,
  /// История at the bottom.
  var sections: [LibrarySection] {
    let saved = SavedTitlesSource.connected.map(LibrarySection.savedTitles)
    if isGuest { return Self.guestSections + saved }
    return LibrarySection.leadingFixed.filter { $0 != .allBookmarks } + bookmarkRows
      + saved + LibrarySection.trailingFixed
  }

  private var bookmarkRows: [LibrarySection] {
    Self.bookmarkRows(folders, hasLocalBookmarks: localBookmarkCount > 0)
  }

  /// As many rows of bookmarks as there are folders: «Все закладки» above a single folder
  /// was the same list twice (Sasha, 2026-12-26: «когда две папки то две»). Without a folder
  /// the one row is «Закладки». The device's own bookmarks are in one of the folders; only
  /// among several, none of them «Закладки», do they need that row beside them.
  static func bookmarkRows(_ folders: [Bookmark], hasLocalBookmarks: Bool = false) -> [LibrarySection] {
    guard !folders.isEmpty else { return [.allBookmarks] }
    let needsOwnRow = hasLocalBookmarks && LocalBookmarkHome.folder(in: folders) == nil
    return (needsOwnRow ? [.localBookmarks] : []) + folders.map { .folder($0.id) }
  }

  /// The device's bookmarks among this section's titles.
  private func localCount(in section: LibrarySection) -> Int {
    switch section {
    case .allBookmarks, .localBookmarks: return localBookmarkCount
    case .folder(let id): return LocalBookmarkHome.folder(in: folders)?.id == id ? localBookmarkCount : 0
    case .watchlist, .unwatched, .history, .downloads, .savedTitles: return 0
    }
  }

  /// The row's symbol on Apple TV, where every folder has the bookmark.
  func symbol(for section: LibrarySection) -> String? {
    if case .folder = section { return LibrarySection.allBookmarks.systemImage }
    return section.systemImage
  }

  func title(for section: LibrarySection) -> String {
#if os(tvOS)
    // Drawn only while there are no folders: the one list is «Закладки».
    if section == .allBookmarks { return "Bookmarks".localized }
#endif
    if let fixed = section.fixedTitle { return fixed }
    guard case .folder(let id) = section else { return "" }
    return folders.first { $0.id == id }?.title ?? "Bookmarks".localized
  }

  /// Item count beside a sidebar row. A folder's number comes with the folder list.
  /// All Bookmarks is the sum of those — the same list, no second request. Подписки and
  /// Недосмотрено have the menus' own numbers (`WatchingListCache`, no fetch of their own).
  /// History stays blank: a first-page length would be a lie.
  func count(for section: LibrarySection) -> String? {
    switch section {
    case .localBookmarks:
      return localBookmarkCount > 0 ? "\(localBookmarkCount)" : nil
    case .folder(let id):
      guard let value = folders.first(where: { $0.id == id })?.count, !value.isEmpty else { return nil }
      return Int(value).map { "\($0 + localCount(in: section))" } ?? value
    case .allBookmarks:
      guard !folders.isEmpty else { return localBookmarkCount > 0 ? "\(localBookmarkCount)" : nil }
      return "\(folders.compactMap { Int($0.count) }.reduce(localBookmarkCount, +))"
    case .watchlist:
      return NewEpisodesCount.shared.known.flatMap { $0 > 0 ? "\($0)" : nil }
    case .unwatched:
      // Кинопаб's number; the device's own list says its own in the header.
      return isGuest ? nil : WatchingListCache.shared.unfinishedTotal.flatMap { $0 > 0 ? "\($0)" : nil }
    case .history, .downloads, .savedTitles:
      return nil
    }
  }

  /// The header's count: unwatched episodes on Following, the folder's own number,
  /// how many titles are unfinished on Continue, otherwise how many cards are on screen.
  func headerCount(for section: LibrarySection, cards: [MediaCard]) -> String? {
    switch section {
    case .watchlist:
      let left = cards.compactMap(\.unwatchedEpisodes).reduce(0, +)
      // No cards yet, or all of it watched: «0 серий» said neither (Sasha, 2026-12-26).
      return left > 0 ? UnwatchedEpisodesCountText(left).formatted() : nil
    case .folder:
      let value = count(for: section)
      return (value?.isEmpty == false) ? value : (cards.isEmpty ? nil : "\(cards.count)")
    case .allBookmarks:
      let total = folders.compactMap { Int($0.count) }.reduce(localBookmarkCount, +)
      return total > 0 ? "\(total)" : (cards.isEmpty ? nil : "\(cards.count)")
    case .unwatched, .history, .downloads, .savedTitles:
      return cards.isEmpty ? nil : "\(cards.count)"
    }
  }

  /// The one label the section header draws. The count *is* the title — «156
  /// непросмотренных серий», not that phrase beside «Подписки». A folder is
  /// «Всего 694», Continue «14 недосмотрено», never the bare number. History day groups
  /// keep their own day name. A narrowed grid counts what it shows, not the folder.
  func headerTitle(for section: LibrarySection, cards: [MediaCard], isFiltered: Bool = false) -> String {
    switch section {
    case .folder where isFiltered, .allBookmarks where isFiltered:
      return cards.isEmpty ? title(for: section) : TotalCountText(cards.count).formatted()
    case .unwatched:
      return cards.isEmpty ? title(for: section) : UnfinishedCountText(cards.count).formatted()
    case .folder, .allBookmarks:
      guard let raw = headerCount(for: section, cards: cards), let count = Int(raw) else {
        return title(for: section)
      }
      return TotalCountText(count).formatted()
    // Ungrouped it is one list, and only the pages loaded so far could be counted.
    case .history:
      return title(for: section)
    default:
      return headerCount(for: section, cards: cards) ?? title(for: section)
    }
  }

  func folder(with id: Int) -> Bookmark? {
    folders.first { $0.id == id }
  }

  // MARK: - Loading

  func load() async {
    guard !isGuest else { return }
    guard authState.userState == .authorized else {
      subscribeForAuth()
      return
    }
    await refreshFolders()
  }

  func refreshFolders() async {
    do {
      // Unlike the item rows this is not cached: it is one cheap call, and we need it
      // live to know which folders even exist before drawing the sidebar.
      let fetched = try await contentService.fetchBookmarks().items
      // This screen needs the live list anyway, so hand it to the shared store — that is
      // what keeps detail pages and card menus off `/v1/bookmarks` entirely.
      knownFolders.adopt(fetched)
      showFolders(fetched.recentlyUpdatedFirst())
      foldersFailed = false
      foldersError = nil
    } catch {
      Logger.app.debug("Library folders failed: \(error)")
      // Keep whatever we already knew rather than emptying the sidebar.
      foldersFailed = true
      foldersError = error
    }
    validateSelection()
  }

  private func showFolders(_ latest: [Bookmark]) {
#if os(tvOS)
    let before = bookmarkRows
    folders = latest
    keepSelectionOnBookmarkRows(was: before)
#else
    folders = latest
#endif
  }

#if os(tvOS)
  /// A row of bookmarks that is gone hands its place to the one now standing there, so the
  /// remote stays where it was: a deleted folder to its neighbour, the last one to
  /// «Закладки», «Закладки» to the first folder made.
  private func keepSelectionOnBookmarkRows(was before: [LibrarySection]) {
    let rows = bookmarkRows
    switch selection {
    case .allBookmarks, .folder:
      guard !rows.contains(selection) else { return }
      // The device's own row is gone because its titles are in a folder now: go with them.
      if selection == .localBookmarks {
        selection = LocalBookmarkHome.folder(in: folders).map { .folder($0.id) } ?? rows[0]
        return
      }
      // A folder remembered from the last launch, before any list is known: it may be there.
      if case .folder = selection, folders.isEmpty, !before.contains(selection) { return }
      selection = rows[min(before.firstIndex(of: selection) ?? 0, rows.count - 1)]
    default: return
    }
  }
#endif

  /// A remembered folder can be deleted from another device between launches; fall
  /// back to the default rather than showing a section that no longer exists.
  private func validateSelection() {
    guard case .folder(let id) = selection, selection != .localBookmarks else { return }
    guard !folders.isEmpty || !foldersFailed else { return }
    if folders.contains(where: { $0.id == id }) == false {
      selection = .watchlist
    }
  }

  func select(_ section: LibrarySection) {
    selection = section
    defaults.set(section.persistenceID, forKey: Self.selectionKey)
  }

  // MARK: - Folder actions

  func promptNewFolder() {
    newFolderName = ""
    isCreatingFolder = true
  }

  func confirmNewFolder() {
    let title = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    isCreatingFolder = false
    newFolderName = ""
    guard !title.isEmpty else { return }
    Task {
      do {
        let id = try await actionsService.createBookmarkFolder(title: title)
        store.invalidate(family: .bookmarks)
        await refreshFolders()
        // Land the user in the folder they just made — it is empty, and that is the
        // clearest confirmation that it exists.
        select(.folder(id))
      } catch {
        errorHandler.setError(error)
      }
    }
  }

  func promptRenameFolder(id: Int) {
    guard let folder = folder(with: id) else { return }
    folderToRename = folder
    renameFolderName = folder.title
  }

  func confirmRenameFolder() {
    let title = renameFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    let folder = folderToRename
    folderToRename = nil
    renameFolderName = ""
    guard let folder, !title.isEmpty, title != folder.title else { return }
    Task {
      do {
        try await actionsService.renameBookmarkFolder(id: folder.id, title: title)
        store.invalidate(family: .bookmarks)
        await refreshFolders()
        // Кинопаб documents no rename and its own apps have none: a success answer alone
        // proves nothing, the folder read back does.
        if !foldersFailed, self.folder(with: folder.id)?.title == folder.title {
          errorHandler.setMessage("Bookmark_RenameFailed".localized)
        }
      } catch {
        errorHandler.setError(error)
      }
    }
  }

  func promptDeleteFolder(id: Int) {
    folderToDelete = folder(with: id)
  }

  func confirmDeleteFolder() {
    guard let folder = folderToDelete else { return }
    folderToDelete = nil
    deleteFolder(id: folder.id)
  }

  func deleteFolder(id: Int) {
    Task {
      do {
        try await actionsService.removeBookmarkFolder(id: id)
#if os(tvOS)
        showFolders(folders.filter { $0.id != id })
#else
        if selection == .folder(id) {
          select(.watchlist)
        }
#endif
        store.invalidate(family: .bookmarks)
        await refreshFolders()
      } catch {
        errorHandler.setError(error)
      }
    }
  }

  private func subscribeForAuth() {
    authState.$userState.filter({ $0 == .authorized }).first().sink { [weak self] _ in
      Task { await self?.load() }
    }.store(in: &bag)
  }
}
