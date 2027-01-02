import Foundation
import KinoPubBackend
import KinoPubCards
import PiraticUI
import OSLog
import PiraticLogging
import Combine

/// Builds the Bookmarks overview: one row per folder with artwork. Watchlist lives
/// on its own sidebar tab now. Folder rows read through `ContentStore`, so a warm
/// cache paints instantly and a failed refresh keeps the last known folders instead
/// of blanking the tab.
@MainActor
class BookmarksCatalog: ObservableObject {

  private var authState: AuthState
  private var contentService: VideoContentService
  private var errorHandler: ErrorHandler
  private var store: ContentStore
  private var bag = Set<AnyCancellable>()

  /// Empty until the first folder lands; the screen shows a spinner until then
  /// rather than stand-in artwork.
  @Published public private(set) var rows: [MediaRow] = []
  @Published public private(set) var isLoaded: Bool = false
  /// True when the folder list failed and there's no cache to show — the view swaps
  /// the blank screen for a retry state. Cached rows always win over this flag.
  @Published public private(set) var loadFailed: Bool = false
  /// The failure behind `loadFailed`, so the retry state can say what actually went wrong.
  @Published public private(set) var loadError: Error?

  /// The folder list isn't row-cached — it's one cheap call, and we need it live to
  /// know which folders even exist. On failure the previous list stays.
  private var folders: [Bookmark] = []
  private var foldersFetchFailed = false
  private var foldersError: Error?

  init(itemsService: VideoContentService,
       authState: AuthState,
       errorHandler: ErrorHandler,
       store: ContentStore = AppContext.shared.contentStore) {
    self.contentService = itemsService
    self.authState = authState
    self.errorHandler = errorHandler
    self.store = store
    NotificationCenter.default.publisher(for: .titlesNamedLate)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.assembleRows() }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .bookmarkMembershipDidChange)
      .compactMap { BookmarkFolderToggle.change(from: $0) }
      .receive(on: RunLoop.main)
      .sink { [weak self] in self?.membershipChanged(itemID: $0.itemID, folderIDs: $0.folderIDs) }
      .store(in: &bag)
    LocalBookmarkStore.shared.$records.dropFirst()
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.assembleRows() }
      .store(in: &bag)
  }

  private var shelfMembership = FolderShelfMembership()

  private func membershipChanged(itemID: Int, folderIDs: Set<Int>) {
    let refetch = shelfMembership.apply(itemID: itemID, folderIDs: folderIDs, folders: &folders, store: store)
    assembleRows()
    if refetch { Task { await fetchItems() } }
  }

  /// The folders whose shelf shows this title: its menu says «Убрать» from the first press.
  func foldersListing(_ itemID: Int) -> Set<Int> {
    Set(folders.map(\.id).filter { id in store.cards(.folder(id)).contains { $0.itemID == itemID } })
  }

  func fetchItems() async {
    guard authState.userState == .authorized else {
      subscribeForAuth()
      return
    }

    // The last run's folders and their kept rows first: the list of folders is a request.
    if folders.isEmpty {
      folders = Self.shown(BookmarkFoldersStore.shared.folders)
      assembleRows()
      isLoaded = !rows.isEmpty
    }
    await fetchFolders()

    // Cached rows first — instant paint on a warm store, still empty on a cold one.
    assembleRows()
    isLoaded = !rows.isEmpty

    await withTaskGroup(of: Void.self) { group in
      for folder in folders {
        group.addTask { [store, contentService] in
          await store.refreshIfStale(.folder(folder.id)) {
            let items = try await contentService.fetchBookmarkItems(id: "\(folder.id)", page: nil).items
            return items.map(RowItem.title)
          }
          // Each folder's row appears as soon as its own fetch lands.
          await self.assembleRows()
        }
      }
    }

    assembleRows()
    isLoaded = true
    let firstError = folders.lazy.compactMap { self.store.lastError(.folder($0.id)) }.first
    loadFailed = rows.isEmpty && (foldersFetchFailed || firstError != nil)
    loadError = rows.isEmpty ? (firstError ?? foldersError) : nil
  }

  private func fetchFolders() async {
    do {
      let fetched = try await contentService.fetchBookmarks().items
      // Unfiltered into the shared store: an empty folder is still one you can file a
      // title in from a card menu, even though this screen has nothing to draw for it.
      BookmarkFoldersStore.shared.adopt(fetched)
      folders = Self.shown(fetched)
      foldersFetchFailed = false
      foldersError = nil
    } catch {
      Logger.app.debug("fetch bookmarks error: \(error)")
      guard !error.isCancellation else { return }
      foldersFetchFailed = true
      foldersError = error
    }
  }

  private static func shown(_ folders: [Bookmark]) -> [Bookmark] {
    folders.filter { LocalBookmarkHome.isFilled($0) }.recentlyUpdatedFirst()
  }

  /// A folder the service still counts but returns nothing for never draws — a bare
  /// title over empty space is worse than no row at all.
  private func assembleRows() {
    let local = LocalBookmarkHome.items.map(MediaCard.init)
    let older = LocalBookmarkHome.importedItems.map(MediaCard.init)
    let home = LocalBookmarkHome.folder(in: BookmarkFoldersStore.shared.folders)?.id
    var assembled: [MediaRow] = folders.compactMap { folder in
      let cards = LocalBookmarkHome.byDateAdded(store.cards(.folder(folder.id)), folder: folder.id, isWhole: false,
                                                id: \.itemID, device: MediaCard.init)
        + (folder.id == home ? older : [])
      guard !cards.isEmpty else { return nil }
      return Self.row(for: folder, cards: cards)
    }
    // No folder takes the device's bookmarks in: a «Закладки» of their own.
    if home == nil, !(local + older).isEmpty {
      assembled.insert(MediaRow(id: "bookmark-local", title: "Bookmarks".localized,
                                count: "\(local.count + older.count)", cards: local + older, destination: Route.localBookmarks), at: 0)
    }
    rows = assembled
  }

  @Sendable @MainActor
  func refresh() async {
    errorHandler.reset()
    loadFailed = false
    loadError = nil
    store.invalidate(family: .bookmarks)
    Logger.app.debug("refetch bookmarks")
    await fetchItems()
  }

  // MARK: - Rows

  private static func rowID(for bookmark: Bookmark) -> String { "bookmark-\(bookmark.id)" }

  private static func row(for bookmark: Bookmark, cards: [MediaCard]) -> MediaRow {
    MediaRow(id: rowID(for: bookmark),
             title: bookmark.title,
             count: "\(LocalBookmarkHome.count(of: bookmark))",
             cards: cards,
             destination: BookmarksRoutes.bookmark(bookmark))
  }

  private func subscribeForAuth() {
    authState.$userState.filter({ $0 == .authorized }).first().sink { [weak self] _ in
      Task {
        await self?.refresh()
      }
    }.store(in: &bag)
  }

}

/// Folder shelves follow the bookmark: a title taken out leaves its shelf at once, and one
/// kino.pub refused to let go comes back.
@MainActor
struct FolderShelfMembership {
  /// Titles taken off a shelf here.
  private var dropped: Set<Int> = []

  /// Whether the shelves must be fetched again.
  mutating func apply(itemID: Int, folderIDs: Set<Int>, folders: inout [Bookmark], store: ContentStore) -> Bool {
    var refetch = false
    for index in folders.indices {
      let folder = folders[index]
      let listed = store.cards(.folder(folder.id)).contains { $0.itemID == itemID }
      if folderIDs.contains(folder.id) {
        guard !listed else { continue }
        store.invalidate([.folder(folder.id)])
        if dropped.contains(itemID) { refetch = true }
      } else if listed {
        store.removeCard(id: itemID, from: .folder(folder.id))
        dropped.insert(itemID)
        folders[index] = folder.countingOneLess
      }
    }
    if refetch { dropped.remove(itemID) }
    return refetch
  }
}

private extension Bookmark {
  var countingOneLess: Bookmark {
    guard let number = Int(count), number > 0 else { return self }
    return Bookmark(id: id, title: title, views: views, count: "\(number - 1)", created: created, updated: updated)
  }
}
