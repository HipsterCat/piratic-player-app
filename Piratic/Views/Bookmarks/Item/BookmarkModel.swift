import Foundation
import Combine
import KinoPubBackend
import PiraticMedia
import PiraticUI
import OSLog
import PiraticLogging

@MainActor
class BookmarkModel: ObservableObject {

  private var contentService: VideoContentService
  private var errorHandler: ErrorHandler
  private var isFetching = false

  public var bookmark: Bookmark
  /// The folder's titles by the date they were bookmarked, the device's own among kino.pub's
  /// when this is the folder that lists them (`LocalBookmarkHome`), then the earlier accounts' ones.
  @Published public var items: [MediaItem] = []
  /// kino.pub's titles, the pages loaded so far.
  private var serverItems: [MediaItem] = [] {
    didSet { assembleItems() }
  }
  private var bag = Set<AnyCancellable>()
  @Published public private(set) var isLoading: Bool = false
  @Published public private(set) var paginationFailed: Bool = false
  /// A page past the first is in flight — the first page has its own loading state.
  @Published public private(set) var isLoadingMore: Bool = false

  /// What the grid footer should say.
  public var paginationState: PaginationState {
    if isLoadingMore { return PaginationState(phase: .loading, loadedCount: items.count) }
    if paginationFailed { return PaginationState(phase: .failed, loadedCount: items.count) }
    guard let pagination, pagination.current >= pagination.total else { return .idle }
    return PaginationState(phase: .complete, loadedCount: items.count)
  }
  @Published public private(set) var pagination: Pagination?

  /// Taken out of the folder here since Кинопаб last counted it.
  private var takenOut: Set<Int> = []

  /// How many titles the folder holds: what is listed once the last page is in, and until then
  /// Кинопаб's own number, which the folder list brought (no request of its own).
  var titleCount: Int {
    if let pagination, pagination.current >= pagination.total { return items.count }
    let folder = BookmarkFoldersStore.shared.folders.first { $0.id == bookmark.id } ?? bookmark
    return max(items.count, LocalBookmarkHome.count(of: folder) - takenOut.count)
  }

  init(bookmark: Bookmark, itemsService: VideoContentService, errorHandler: ErrorHandler) {
    self.contentService = itemsService
    self.bookmark = bookmark
    self.errorHandler = errorHandler
    assembleItems()
    WorkerTitles.followLateNames(in: self, \.serverItems)
      .store(in: &bag)
    LocalBookmarkStore.shared.$records.dropFirst()
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.assembleItems() }
      .store(in: &bag)
    BookmarkFoldersStore.shared.$folders.dropFirst()
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.takenOut = []
        self?.assembleItems()
      }
      .store(in: &bag)
  }

  private func assembleItems() {
    let hasEveryPage = pagination.map { $0.current >= $0.total } ?? false
    let older = hasEveryPage && LocalBookmarkHome.holds(bookmark.id) ? LocalBookmarkHome.importedItems : []
    items = LocalBookmarkHome.byDateAdded(serverItems, folder: bookmark.id, isWhole: hasEveryPage || paginationFailed,
                                          id: \.id, device: { $0 }) + older
  }

  /// A title taken out of this folder leaves the grid now; one put back (kino.pub
  /// refused the removal) brings a refetch.
  func membershipChanged(itemID: Int, folderIDs: Set<Int>) {
    // The device's own bookmark comes with `LocalBookmarkStore.records`.
    guard ExternalTitle(itemID: itemID) == nil else { return }
    let inFolder = folderIDs.contains(bookmark.id)
    let listed = serverItems.contains { $0.id == itemID }
    if !inFolder, listed {
      takenOut.insert(itemID)
      serverItems.removeAll { $0.id == itemID }
    } else if inFolder, !listed {
      takenOut.remove(itemID)
      Task { await reload() }
    }
  }

  func fetchItems() async {
    await fetchPage(reset: true)
  }

  func loadMoreContent(after item: MediaItem) {
    guard let pagination,
          CatalogLoadMore.isThresholdItem(item, in: items),
          pagination.current < pagination.total else {
      return
    }
    Task { await fetchPage(reset: false) }
  }

  func retryPagination() {
    paginationFailed = false
    Task { await fetchPage(reset: false) }
  }

  private func fetchPage(reset: Bool) async {
    let isFirstPage = reset || pagination == nil
    if !isFirstPage {
      guard !isFetching else { return }
    }
    isFetching = true
    defer { isFetching = false }
    // Only pages after the first: the first page owns the full-screen loading state.
    isLoadingMore = !isFirstPage
    defer { isLoadingMore = false }

    if isFirstPage { isLoading = true }
    defer { isLoading = false }

    do {
      let page = isFirstPage ? nil : pagination.map { $0.current + 1 }
      let data = try await contentService.fetchBookmarkItems(id: "\(bookmark.id)", page: page)
      pagination = data.pagination
      if isFirstPage {
        serverItems = data.items
      } else {
        let last = items.last?.id
        serverItems.append(contentsOf: data.items)
        // All of it went above the last poster: no poster is left to ask for the next page.
        if items.last?.id == last, let next = data.pagination, next.current < next.total {
          Task { await fetchPage(reset: false) }
        }
      }
      paginationFailed = false
    } catch {
      Logger.app.debug("fetch bookmark items error: \(error)")
      guard !error.isCancellation else { return }
      if isFirstPage {
        errorHandler.setError(error)
      } else {
        paginationFailed = true
        assembleItems()
      }
    }
  }

  /// Pull-to-refresh: page 1 again over the grid on screen — no spinner, no blank page.
  func reload() async {
    paginationFailed = false
    await fetchPage(reset: true)
  }

  @MainActor
  func refresh() {
    serverItems = []
    pagination = nil
    paginationFailed = false
    Task {
      Logger.app.debug("refetch bookmark items")
      await fetchItems()
    }
  }

}
