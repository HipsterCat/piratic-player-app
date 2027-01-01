import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticUI
import OSLog
import PiraticLogging
import Combine

@MainActor
class MediaCatalog: ObservableObject {

  private var authState: AuthState
  private var errorHandler: ErrorHandler
  private var itemsService: VideoContentService
  /// As many titles as the window shows and a row more (`GridScreenful`). Taken with the
  /// first page and kept for the list: the server counts pages by it.
  private var perPage = GridScreenful.unmeasuredPage
  private var bag = Set<AnyCancellable>()
  private var isFetching = false

  @Published public var items: [MediaItem] = []
  /// Drives the spinner: only true while the first page is on its way, so paging
  /// further down never blanks the grid.
  @Published public private(set) var isLoading: Bool = false
  /// True when the first page failed — the grid has nothing to show, so the view
  /// swaps to a retry state.
  @Published public private(set) var loadFailed: Bool = false
  /// The failure behind `loadFailed`, so the retry state can say what actually went wrong.
  @Published public private(set) var loadError: Error?
  /// True when a page past the first failed — loaded items stay on screen and the
  /// grid offers an inline retry at the bottom instead of swapping to an error screen.
  @Published public private(set) var paginationFailed: Bool = false
  /// True while a page *after* the first is in flight — the first page has its own
  /// full-screen `isLoading`, and a spinner in both places at once reads as two loads.
  @Published public private(set) var isLoadingMore: Bool = false

  /// The first page is in. Before it (or while no one is signed in) the page is still loading.
  var hasLoaded: Bool { pagination != nil }

  /// What the grid footer should say.
  public var paginationState: PaginationState {
    if isLoadingMore { return PaginationState(phase: .loading, loadedCount: items.count) }
    if paginationFailed { return PaginationState(phase: .failed, loadedCount: items.count) }
    guard let pagination, pagination.current >= pagination.total else { return .idle }
    return PaginationState(phase: .complete, loadedCount: items.count)
  }
  @Published public var pagination: Pagination?
  @Published public var contentType: MediaType = .movie
  @Published public var shortcut: MediaShortcut = .hot
  @Published public var query: String = ""

  var title: String {
    contentType.title
  }

  init(itemsService: VideoContentService,
       authState: AuthState,
       errorHandler: ErrorHandler,
       contentType: MediaType = .movie,
       shortcut: MediaShortcut = .hot) {
    self.itemsService = itemsService
    self.authState = authState
    self.errorHandler = errorHandler
    self.contentType = contentType
    // Assigned before `subscribe()` so the `$shortcut.dropFirst()` sink doesn't fire a
    // spurious refresh when a catalog is pinned to a non-default shortcut at birth.
    self.shortcut = shortcut
    subscribe()
    WorkerTitles.followLateNames(in: self, \.items).store(in: &bag)
  }

  func fetchItems() async {
    guard authState.userState == .authorized else {
      subscribeForAuth()
      return
    }

    let isFirstPage = pagination == nil
    // Pagination triggers fire per visible cell — drop duplicates while a page is
    // already on its way. First-page loads (refresh, shortcut change) always run.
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

    if isFirstPage { perPage = await GridViewport.shared.pageSize() }

    do {
      let page = isFirstPage ? nil : pagination!.current + 1
      if !query.isEmpty {
        let data = try await itemsService.search(query: query, page: page, perPage: perPage)
        handleData(data, isFirstPage: isFirstPage)
      } else {
        let (data, _) = try await AnimeVisibility.firstShown(from: page ?? 1, hides: AnimeVisibility.isHidden) { number in
          try await itemsService.fetch(shortcut: shortcut, contentType: contentType,
                                       page: number == 1 ? nil : number, perPage: perPage)
        }
        handleData(data, isFirstPage: isFirstPage)
      }
      loadFailed = false
      loadError = nil
      paginationFailed = false
    } catch {
      guard !error.isCancellation else { return }
      if isFirstPage {
        loadFailed = true
        loadError = error
        Logger.app.error("Catalog first page fetch failed: \(error)")
      } else {
        paginationFailed = true
        Logger.app.debug("Catalog page fetch failed, keeping loaded items: \(error)")
      }
    }
  }

  /// Retries the page that failed — the grid and its scroll position stay as they are.
  func retryPagination() {
    paginationFailed = false
    Task { await fetchItems() }
  }

  private func handleData(_ data: PaginatedData<MediaItem>, isFirstPage: Bool) {
    // A film's 3D copy is its own kino.pub card: one card per film, the 3D one only on a
    // 3D shelf (docs/engineering/film-copies.md).
    let loaded = isFirstPage ? data.items : items + data.items
    items = loaded.collapsing3DCopies(preferring3D: contentType == .threeD)
    pagination = data.pagination
  }

  func loadMoreContent(after item: MediaItem) {
    guard let pagination = pagination else {
      return
    }

    // O(1) by id — never firstIndex(of:), which deep-compares MediaItem.
    guard CatalogLoadMore.isThresholdItem(item, in: items),
          pagination.current < pagination.total else {
      return
    }
    Logger.app.debug("load more content after item: \(item.id)")
    Task {
      await fetchItems()
    }
  }

  /// Pull-to-refresh: page 1 again over the grid on screen — no spinner, no blank page.
  func reload() async {
    guard !isFetching else { return }
    errorHandler.reset()
    pagination = nil
    paginationFailed = false
    await fetchItems()
  }

  @MainActor
  func refresh() {
    items = []
    pagination = nil
    loadFailed = false
    loadError = nil
    paginationFailed = false
    errorHandler.reset()
    Task {
      Logger.app.debug("refetch items")
      await fetchItems()
    }
  }

  private func subscribe() {
    NotificationCenter.default.publisher(for: AnimeVisibility.didChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self, hasLoaded, query.isEmpty else { return }
        refresh()
      }.store(in: &bag)

    $contentType
      .dropFirst()
      .removeDuplicates()
      .sink { [weak self] _ in
      self?.refresh()
    }.store(in: &bag)

    $shortcut
      .dropFirst()
      .removeDuplicates()
      .sink { [weak self] _ in
      self?.refresh()
    }.store(in: &bag)

    $query
      .dropFirst()
      .removeDuplicates()
      .debounce(for: .seconds(0.5), scheduler: DispatchQueue.main)
      .sink { [weak self] _ in
      self?.refresh()
    }.store(in: &bag)
  }

  private func subscribeForAuth() {
    authState.$userState.filter({ $0 == .authorized })
      .first()
      .removeDuplicates()
      .sink { [weak self] _ in
      self?.refresh()
    }.store(in: &bag)
  }

}
