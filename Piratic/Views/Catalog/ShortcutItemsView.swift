//
//  ShortcutItemsView.swift
//  Piratic
//

import Combine
import SwiftUI
import PiraticUI
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticMetadata

/// One Watch Now catalog shelf ("Hot Movies", "Fresh Series", …) opened as its own full,
/// paginated grid — the row header's "see all". Reuses `MediaCatalog` pinned to one
/// shortcut + content type, so paging, retry and context menus come for free. No sort
/// control: the shelf already stands for one specific shortcut, and a picker would make
/// the pushed page's title a lie.
///
/// iOS/macOS only. A tvOS row header never shows a chevron (see `MediaPosterShelf`), so
/// this is never pushed there.
struct ShortcutItemsView: View {
  private let title: String

  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL
  @StateObject private var catalog: MediaCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  init(title: String, catalog: @autoclosure @escaping () -> MediaCatalog) {
    self.title = title
    _catalog = StateObject(wrappedValue: catalog())
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    content
      .pullToRefresh { await catalog.reload() }
      .platformNavigationTitle(title)
      .background(Color.Piratic.background)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await catalog.fetchItems()
      }
      .task { await cardMenu.refreshFolders() }
      .mediaCardNewFolderAlert(cardMenu)
      .handleError(state: $errorHandler.state)
  }

  @ViewBuilder
  private var content: some View {
    if catalog.items.isEmpty && catalog.loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: {
        catalog.refresh()
      })
      .pageStateScrollRoot()
    } else if catalog.items.isEmpty && catalog.hasLoaded {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack", takesFocus: true)
        .pageStateScrollRoot()
    } else {
      grid
    }
  }

  private var grid: some View {
    ContentItemsListView(
      items: $catalog.items,
      onLoadMoreContent: { item in
        catalog.loadMoreContent(after: item)
      },
      navigationLinkProvider: { item in
        CatalogRoutesLinkProvider().link(for: item)
      },
      contextMenuProvider: { item in
        MediaCardContextMenus.entries(
          for: item,
          menu: cardMenu,
          pushRoute: { navigationState.push($0) },
          openURL: { openURL($0) }
        )
      },
      showsSkeleton: !catalog.hasLoaded,
      pagination: catalog.paginationState,
      onRetryPagination: {
        catalog.retryPagination()
      }
    )
  }

  static func make(shortcut: MediaShortcut,
                   contentType: MediaType,
                   title: String,
                   context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler) -> ShortcutItemsView {
    ShortcutItemsView(
      title: title,
      catalog: MediaCatalog(itemsService: context.contentService,
                            authState: authState,
                            errorHandler: errorHandler,
                            contentType: contentType,
                            shortcut: shortcut))
  }
}

/// A Home filter shelf (`Новинки`, `Топ недели`, …) or a genre of Кинопаб's as its own
/// paginated grid.
struct FilteredShelfView: View {
  private let title: String

  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL
  @StateObject private var catalog: FilteredShelfCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  init(title: String, catalog: @autoclosure @escaping () -> FilteredShelfCatalog) {
    self.title = title
    _catalog = StateObject(wrappedValue: catalog())
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    content.pullToRefresh { await catalog.reload() }
      .platformNavigationTitle(title)
#if os(macOS)
      // Podcasts' count under the page's name in the toolbar («Всего 1 234»).
      .navigationSubtitle(catalog.resultCount.map {
        String(format: String(localized: "Catalog_Total"), $0.formatted(.number.grouping(.automatic)))
      } ?? "")
#endif
      .background(Color.Piratic.background)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await catalog.loadIfNeeded()
      }
      .task { await cardMenu.refreshFolders() }
      .mediaCardNewFolderAlert(cardMenu)
      .handleError(state: $errorHandler.state)
  }

#if os(tvOS)
  /// As a guest list's page (`GuestListView`): the name, then the posters, in one collection
  /// as wide as every other page's. The bare grid had no name (tvOS has no navigation title)
  /// and was laid out inside the safe area, so it came out narrower than the row it was
  /// opened from (Sasha, 2026-12-26).
  private var content: some View {
    TVPage(
      sections: tvSections,
      status: tvStatus,
      accessibilityID: "piratic.page.shelf",
      onSelect: { _, item in
        if case .chip = item {
          catalog.retryPagination()
          return
        }
        guard let card = item.card else { return }
        let media = catalog.items.first { $0.id == card.itemID }
        navigationState.push(media.map { .details($0) } ?? .detailsById(card.itemID))
      },
      onNearEnd: { _ in
        if let last = catalog.items.last { catalog.loadMoreContent(after: last) }
      },
      contextMenuProvider: { card in
        MediaCardContextMenus.entries(
          for: card,
          surface: .shelf,
          menu: cardMenu,
          pushRoute: { navigationState.push($0) },
          openURL: { openURL($0) }
        )
      },
      onRetry: { catalog.refresh() },
      prefersFirstPosterFocus: true
    )
    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
  }

  private var tvSections: [TVPageSection] {
    let header = TVPageSection.masthead(id: "shelf-header", TVPageMasthead(style: .collection, title: title))
    guard !catalog.items.isEmpty else {
      // Failed or empty: the status speaks under the name.
      guard !catalog.loadFailed, !catalog.hasLoaded else { return [header] }
      return [header, .placeholder(id: "shelf", title: nil, kind: .poster, columns: 6, flow: .grid)]
    }
    // Inside a genre's page every cover would say it: the caption names the next genre.
    let posters = TVPageSection.posters(id: "shelf", title: nil, flow: .grid, caption: .always,
                                        loadsMore: catalog.hasMorePages && !catalog.paginationFailed,
                                        omittedCaptionGenreIDs: catalog.filter.captionOmittedGenreIDs,
                                        cards: catalog.items.map { MediaCard($0) })
    return catalog.paginationFailed ? [header, posters, .listRetry(id: "shelf-retry")] : [header, posters]
  }

  private var tvStatus: TVPageStatus {
    guard catalog.items.isEmpty else { return .content }
    if catalog.loadFailed {
      return .failed(message: catalog.loadError?.userFacingMessage
                       ?? "Check your connection and try again.".localized,
                     retryTitle: "Try Again".localized)
    }
    return catalog.hasLoaded ? .message("No Results".localized) : .content
  }
#else
  @ViewBuilder
  private var content: some View {
    if catalog.items.isEmpty && catalog.loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { catalog.refresh() })
        .pageStateScrollRoot()
    } else if catalog.items.isEmpty && catalog.hasLoaded {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack", takesFocus: true)
        .pageStateScrollRoot()
    } else {
      ContentItemsListView(
        items: $catalog.items,
        onLoadMoreContent: { item in
          catalog.loadMoreContent(after: item)
        },
        navigationLinkProvider: { item in
          CatalogRoutesLinkProvider().link(for: item)
        },
        contextMenuProvider: { item in
          MediaCardContextMenus.entries(
            for: item,
            menu: cardMenu,
            pushRoute: { navigationState.push($0) },
            openURL: { openURL($0) }
          )
        },
        showsSkeleton: !catalog.hasLoaded,
        pagination: catalog.paginationState,
        onRetryPagination: { catalog.retryPagination() }
      )
      // Inside Anime or a genre's page every cover would say it: the caption names the
      // next genre, as the TV catalog does («2026 Фэнтези», not «2026 Аниме-сериал»).
      .environment(\.catalogCaptionOmittedGenreIDs, catalog.filter.captionOmittedGenreIDs)
    }
  }
#endif

  static func make(filter: LibraryFilter,
                   shortcut: MediaShortcut? = nil,
                   title: String,
                   seed: @autoclosure @escaping () -> ShelfSeed? = nil,
                   context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler) -> FilteredShelfView {
    FilteredShelfView(
      title: title,
      catalog: FilteredShelfCatalog(filter: filter,
                                    shortcut: shortcut,
                                    itemsService: context.contentService,
                                    errorHandler: errorHandler,
                                    seed: seed()))
  }
}

/// What a Home shelf already holds, handed to its «›» page: the page opens on these
/// cards, in the shelf's order, and asks the server only for what comes after them
/// (Sasha, 2026-12-13: the page reloaded the list from zero behind a spinner).
struct ShelfSeed {
  let items: [MediaItem]
  /// How far into the server's list the shelf has read — its pages × the shelf's page
  /// size, which can be a card or two more than `items` (repeats are dropped).
  let offset: Int
}

@MainActor
final class FilteredShelfCatalog: ObservableObject {
  @Published var items: [MediaItem] = []
  @Published private(set) var isLoading = false
  @Published private(set) var loadFailed = false
  @Published private(set) var loadError: Error?
  @Published private(set) var paginationFailed = false
  @Published private(set) var isLoadingMore = false
  @Published var pagination: Pagination?

  let filter: LibraryFilter
  /// kino.pub's own list (hot / fresh / popular) in its order, narrowed by `filter`'s
  /// types and genre; nil = `/v1/items` with the filter's sort.
  private let shortcut: MediaShortcut?
  private let itemsService: VideoContentService
  private let errorHandler: ErrorHandler
  /// As many titles as the window shows and a row more (`GridScreenful`). Taken with the
  /// list's first request and kept: with one that changed on the way, the pages after it
  /// could only be small ones (`page(forOffset:maxPerPage:)`).
  private var perPage: Int?
  private var isFetching = false
  /// How far into the server's list the grid has read; nil until the first page (or a
  /// shelf's seed) is in. Paging goes by position, not by page number: a page opened
  /// from a shelf continues where the shelf's 12-card pages stopped.
  private var offset: Int?
  private var reachedEnd = false
  private var lateNames: AnyCancellable?
  private var animeChoice: AnyCancellable?
  /// Left out of the grid by «Скрыть аниме», though the server counts them.
  private var hiddenCount = 0

  /// The first page, or a shelf's seed, is in.
  var hasLoaded: Bool { offset != nil }
  var hasMorePages: Bool { hasLoaded && !reachedEnd }

  /// How many titles the listing holds, once page 1 says.
  var resultCount: Int? {
    pagination.map { max(items.count, $0.resultCount(loadedItemCount: items.count) - hiddenCount) }
  }

  var paginationState: PaginationState {
    if isLoadingMore { return PaginationState(phase: .loading, loadedCount: items.count) }
    if paginationFailed { return PaginationState(phase: .failed, loadedCount: items.count) }
    guard reachedEnd else { return .idle }
    return PaginationState(phase: .complete, loadedCount: items.count)
  }

  init(filter: LibraryFilter, shortcut: MediaShortcut? = nil,
       itemsService: VideoContentService, errorHandler: ErrorHandler,
       seed: ShelfSeed? = nil) {
    self.filter = filter
    self.shortcut = shortcut
    self.itemsService = itemsService
    self.errorHandler = errorHandler
    if let seed, !seed.items.isEmpty {
      items = seed.items.map(WorkerTitles.known)
      offset = seed.offset
    }
    lateNames = WorkerTitles.followLateNames(in: self, \.items)
    animeChoice = NotificationCenter.default.publisher(for: AnimeVisibility.didChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self, hasLoaded, !AnimeVisibility.asksForAnime(filter) else { return }
        Task { await self.reload() }
      }
  }

  /// The page's `.task`: page 1 when nothing is on screen yet. A seeded grid (or one
  /// coming back from a title) already has its cards; it pages on as it scrolls.
  func loadIfNeeded() async {
    guard offset == nil else { return }
    await fetchItems()
  }

  /// The server page that starts at `offset`: kino.pub pages by number, so the page
  /// size has to divide the offset. The largest such size up to `maxPerPage` keeps
  /// requests few — after a 12-card shelf: 12, then 24, then 48 at a time.
  nonisolated static func page(forOffset offset: Int, maxPerPage: Int) -> (page: Int, perPage: Int) {
    guard offset > 0 else { return (1, maxPerPage) }
    let size = stride(from: maxPerPage, through: 1, by: -1).first { offset % $0 == 0 } ?? 1
    return (offset / size + 1, size)
  }

  func fetchItems() async {
    let isFirstPage = offset == nil
    if !isFirstPage {
      guard !isFetching, !reachedEnd else { return }
    }
    isFetching = true
    defer { isFetching = false }
    isLoadingMore = !isFirstPage
    defer { isLoadingMore = false }
    if isFirstPage && items.isEmpty { isLoading = true }
    defer { isLoading = false }

    let largest: Int
    if let perPage, !isFirstPage { largest = perPage } else { largest = await GridViewport.shared.pageSize() }
    perPage = largest

    do {
      let (page, size) = Self.page(forOffset: offset ?? 0, maxPerPage: largest)
      let (data, hidden) = try await AnimeVisibility.firstShown(from: page, hides: AnimeVisibility.hides(in: filter)) { number in
        let asked = number == 1 ? nil : number
        if let shortcut {
          return try await itemsService.fetch(shortcut: shortcut, filter: filter, page: asked, perPage: size)
        }
        return try await itemsService.fetchItems(filter: filter, page: asked, perPage: size)
      }
      hiddenCount = isFirstPage ? hidden : hiddenCount + hidden
      if isFirstPage {
        items = data.items
      } else {
        // kino.pub repeats a title across page edges when its list moves under the
        // cursor; a repeated id in the grid's ForEach is a SwiftUI defect.
        let known = Set(items.map(\.id))
        items.append(contentsOf: data.items.filter { !known.contains($0.id) })
      }
      // The page read last: past one that had nothing to show.
      offset = max(page, data.pagination.current) * size
      reachedEnd = data.pagination.current >= data.pagination.total || data.items.isEmpty
      pagination = data.pagination
      loadFailed = false
      loadError = nil
      paginationFailed = false
    } catch {
      guard !error.isCancellation else { return }
      if isFirstPage && items.isEmpty {
        loadFailed = true
        loadError = error
      } else {
        paginationFailed = true
      }
    }
  }

  func loadMoreContent(after item: MediaItem) {
    guard offset != nil, !reachedEnd,
          CatalogLoadMore.isThresholdItem(item, in: items) else { return }
    Task { await fetchItems() }
  }

  func retryPagination() {
    paginationFailed = false
    Task { await fetchItems() }
  }

  func refresh() {
    items = []
    offset = nil
    reachedEnd = false
    pagination = nil
    loadFailed = false
    loadError = nil
    paginationFailed = false
    Task { await fetchItems() }
  }

  /// Pull-to-refresh: page 1 again over the grid on screen — no spinner, no blank page.
  func reload() async {
    guard !isFetching else { return }
    offset = nil
    reachedEnd = false
    paginationFailed = false
    await fetchItems()
  }
}

/// The Library's «Недосмотрено» (Mac / iPad sidebar): kino.pub's unfinished series and
/// films, each in the server's order (`HomeCatalog.unfinishedCards`), in one grid. Not the
/// Home row's «see all» — that one ranks bookmarks and new episodes in (Sasha, 2026-11-29).
/// On the Mac the sidebar's Series / Films rows are the filter (`kind` comes from the
/// sidebar selection); without such rows it is a segmented control: in the toolbar on
/// iPhone, on the page under the top tabs on a wide iPad (`filterSitsOnPage`).
struct UnfinishedListView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL
  @EnvironmentObject private var authState: AuthState
  @State private var catalogStorage: LazyModel<HomeCatalog>
  private var catalog: HomeCatalog { catalogStorage.value }
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @State private var serials: [MediaCard] = []
  @State private var movies: [MediaCard] = []
  /// Moves with every load and every card taken off: an answer asked for before is the list
  /// as it was, and put a film just marked as watched back on the page.
  @State private var generation = 0
  @State private var isLoading = true
  @State private var loadFailed = false
  @State private var loadError: Error?
  @State private var localKind: MediaKindFilter = .all
  private let externalKind: Binding<MediaKindFilter>?
#if os(iOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

  init(catalog: @autoclosure @escaping () -> HomeCatalog, kind: Binding<MediaKindFilter>? = nil) {
    _catalogStorage = State(wrappedValue: LazyModel(catalog))
    externalKind = kind
  }

  private var kind: Binding<MediaKindFilter> { externalKind ?? $localKind }

  /// Series first, then films, as kino.pub lists them; the filter only hides one half.
  private var cards: [MediaCard] {
    switch kind.wrappedValue {
    case .all: serials + movies
    case .series: serials
    case .movies: movies
    }
  }

  /// How many the page lists; while it loads, the menu's number of the same titles.
  private var titleCount: String? {
    guard isLoading else {
      return TitleCountText.titles(cards.count, kind: kind.wrappedValue, onlyIsSeries: cards.first?.isSeries)
    }
    guard kind.wrappedValue == .all else { return nil }
    return WatchingListCache.shared.unfinishedTotal.map { TitleCountText.titles($0) }
  }

  /// Followed series live in Subscriptions, so Series here is only the abandoned ones,
  /// and each half speaks for itself (Sasha, 2026-12-25).
  private var emptyTitle: LocalizedStringKey {
    switch kind.wrappedValue {
    case .all: "Library_EmptyContinue"
    case .series: "Library_EmptyUnfinishedSeries"
    case .movies: "Library_EmptyUnfinishedMovies"
    }
  }

  private var emptyMessage: String {
    switch kind.wrappedValue {
    case .all: "Library_EmptyContinueMessage".localized
    case .series: "Library_EmptyUnfinishedSeriesMessage".localized
    case .movies: "Library_EmptyUnfinishedMoviesMessage".localized
    }
  }

  var body: some View {
    content
      .pullToRefresh { await reloadFromServer() }
      .platformNavigationTitle("Library_Unfinished".localized)
      .titleCount(titleCount)
      .background(Color.Piratic.background)
      .toolbar {
        // Only where the sidebar has no Series / Films rows (iPad, iPhone): on the Mac the
        // rows are the filter, and a second control for it is noise (Sasha, 2026-11-29).
        if externalKind == nil, !filterSitsOnPage {
          ToolbarItem(placement: .primaryAction) { kindPicker }
#if !os(tvOS) && !os(visionOS)
          // The segmented control is its own capsule: no toolbar glass around it, or it
          // reads as a capsule in a capsule (Sasha, 2026-12-06).
          .sharedBackgroundVisibility(.hidden)
#endif
        }
      }
#if os(iOS)
      .safeAreaBar(edge: .top) {
        if externalKind == nil, filterSitsOnPage {
          kindPicker.padding(.vertical, LibraryFilterMetrics.verticalPadding)
        }
      }
#endif
      // Anew when Кинопаб comes or goes: without it the list is the device's own.
      .task(id: authState.phase) {
        cardMenu.bind(errorHandler: errorHandler)
        await load()
      }
      .task { await cardMenu.refreshFolders() }
      .continueWatchingChanges(
        removed: { id in
          guard (serials + movies).contains(where: { $0.id == id }) else { return }
          generation += 1
          withAnimation {
            serials.removeAll { $0.id == id }
            movies.removeAll { $0.id == id }
          }
        },
        invalidated: { Task { await load() } }
      )
      .onReceive(NotificationCenter.default.publisher(for: .titlesNamedLate)) { _ in
        serials = serials.map(WorkerTitles.known)
        movies = movies.map(WorkerTitles.known)
      }
      .mediaCardNewFolderAlert(cardMenu)
  }

  /// A wide iPad has the app's tabs in the middle of the bar, and the control in the
  /// toolbar slid under them in portrait.
  private var filterSitsOnPage: Bool {
#if os(iOS)
    UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
#else
    false
#endif
  }

  private var kindPicker: some View {
    Picker("Show", selection: kind) {
      ForEach(MediaKindFilter.allCases) { option in
        Text(option.title).tag(option)
      }
    }
    .pickerStyle(.segmented)
    .fixedSize()
  }

  /// Pull-to-refresh: the watching lists again, not the copy cached a minute ago.
  private func reloadFromServer() async {
    WatchingListCache.shared.invalidate()
    await load()
  }

  @ViewBuilder
  private var content: some View {
    let hasAny = !(serials.isEmpty && movies.isEmpty)
    if !hasAny && isLoading {
      LoadingIndicatorView()
        .pageStateScrollRoot()
    } else if !hasAny && loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { Task { await load() } })
        .pageStateScrollRoot()
    } else if cards.isEmpty {
      UnavailableView(title: emptyTitle,
                      systemImage: "play.circle",
                      message: emptyMessage,
                      takesFocus: true)
        .pageStateScrollRoot()
    } else {
      MediaCardsListView(
        cards: cards,
        onLoadMoreContent: { _ in },
        navigationLinkProvider: { card in
          Route.detailsById(card.itemID)
        },
        onPlay: { card in
          cardMenu.play(card, navigation: navigationState)
        },
        contextMenuProvider: { card in
          MediaCardContextMenus.entries(
            for: card,
            surface: .shelf,
            menu: cardMenu,
            pushRoute: { navigationState.push($0) },
            openURL: { openURL($0) },
            isContinueWatchingStyle: true,
            onPlay: { cardMenu.play(card, navigation: navigationState) }
          )
        }
      )
    }
  }

  private func load() async {
    isLoading = serials.isEmpty && movies.isEmpty
    generation += 1
    let asked = generation
    do {
      let lists = try await catalog.unfinishedCards()
      guard asked == generation else { return }
      (serials, movies) = lists
      loadFailed = false
      loadError = nil
    } catch {
      // Left with the page: still loading, and asked again when it is back.
      guard !error.isCancellation, asked == generation else { return }
      loadError = error
      loadFailed = serials.isEmpty && movies.isEmpty
    }
    isLoading = false
  }

  static func make(context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler,
                   kind: Binding<MediaKindFilter>? = nil) -> UnfinishedListView {
    UnfinishedListView(
      catalog: HomeCatalog(itemsService: context.contentService,
                           authState: authState,
                           errorHandler: errorHandler,
                           watchesHome: false),
      kind: kind)
  }
}

/// Continue Watching past the sideways cap: the same ranking, on its own page.
struct ContinueWatchingListView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL
  @State private var catalogStorage: LazyModel<HomeCatalog>
  private var catalog: HomeCatalog { catalogStorage.value }
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @State private var cards: [MediaCard] = []
  @State private var isLoading = true
  @State private var loadFailed = false
  @State private var loadError: Error?

  init(catalog: @autoclosure @escaping () -> HomeCatalog) {
    _catalogStorage = State(wrappedValue: LazyModel(catalog))
  }

  var body: some View {
    content
      .pullToRefresh { await reloadFromServer() }
      .platformNavigationTitle("Continue Watching")
      .background(Color.Piratic.background)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await load()
      }
      .task { await cardMenu.refreshFolders() }
      .continueWatchingChanges(
        removed: { id in
          guard cards.contains(where: { $0.id == id }) else { return }
          withAnimation { cards.removeAll { $0.id == id } }
        },
        invalidated: { Task { await load() } }
      )
      .onReceive(NotificationCenter.default.publisher(for: .titlesNamedLate)) { _ in
        cards = cards.map(WorkerTitles.known)
      }
      .mediaCardNewFolderAlert(cardMenu)
  }

  /// Pull-to-refresh: the watching lists again, not the copy cached a minute ago.
  private func reloadFromServer() async {
    WatchingListCache.shared.invalidate()
    await load()
  }

#if os(tvOS)
  /// The row's stills under the row's name, as many across as on Home.
  private var content: some View {
    TVPage(
      sections: tvSections,
      status: tvStatus,
      accessibilityID: "piratic.page.continueWatching",
      onSelect: { _, item in
        guard let card = item.card else { return }
        if card.primaryAction == .play {
          cardMenu.play(card, navigation: navigationState)
        } else {
          navigationState.push(route(to: card))
        }
      },
      contextMenuProvider: { menuEntries(for: $0) },
      onPlay: { cardMenu.play($0, navigation: navigationState) },
      onRetry: { Task { await load() } },
      prefersFirstPosterFocus: true
    )
    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
  }

  private var tvSections: [TVPageSection] {
    let header = TVPageSection.masthead(id: "continue-header",
                                        TVPageMasthead(style: .collection, title: "Continue Watching".localized))
    let columns = MainView.stillColumns
    guard !cards.isEmpty else {
      return isLoading
        ? [header, .placeholder(id: "continue", title: nil, kind: .still, columns: columns, flow: .grid)]
        : [header]
    }
    return [header, .stills(id: "continue", title: nil, columns: columns, flow: .grid, caption: .always,
                            overlayOnFocus: true, cards: cards)]
  }

  private var tvStatus: TVPageStatus {
    guard cards.isEmpty, !isLoading else { return .content }
    guard loadFailed else { return .message("No Results".localized) }
    return .failed(message: loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                   retryTitle: "Try Again".localized)
  }
#else
  @ViewBuilder
  private var content: some View {
    if cards.isEmpty && isLoading {
      LoadingIndicatorView()
        .pageStateScrollRoot()
    } else if cards.isEmpty && loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { Task { await load() } })
        .pageStateScrollRoot()
    } else if cards.isEmpty {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack", takesFocus: true)
        .pageStateScrollRoot()
    } else {
      MediaCardsListView(
        cards: cards,
        onLoadMoreContent: { _ in },
        navigationLinkProvider: { card in
          route(to: card)
        },
        onPlay: { card in
          cardMenu.play(card, navigation: navigationState)
        },
        contextMenuProvider: { menuEntries(for: $0) }
      )
    }
  }
#endif

  private func menuEntries(for card: MediaCard) -> [MediaCardContextEntry] {
    // From the viewer's own server, and not on kino.pub.
    if card.itemID < 0 {
      return MediaCardContextMenus.externalEntries(
        for: card, menu: cardMenu,
        onGoToTitle: { navigationState.push(route(to: card)) },
        openURL: { openURL($0) },
        pushRoute: { navigationState.push($0) },
        onPlay: { cardMenu.play(card, navigation: navigationState) }
      )
    }
    return MediaCardContextMenus.entries(
      for: card,
      surface: .shelf,
      menu: cardMenu,
      pushRoute: { navigationState.push($0) },
      openURL: { openURL($0) },
      isContinueWatchingStyle: true,
      onPlay: { cardMenu.play(card, navigation: navigationState) }
    )
  }

  private func route(to card: MediaCard) -> Route {
    ServerContinue.shared.item(for: card.itemID).map { Route.details($0) } ?? Route.detailsById(card.itemID)
  }

  private func load() async {
    isLoading = cards.isEmpty
    do {
      cards = try await catalog.expandedContinueWatching()
      loadFailed = false
      loadError = nil
      isLoading = false
    } catch {
      guard !error.isCancellation else { return }
      loadError = error
      loadFailed = cards.isEmpty
      isLoading = false
    }
  }

  static func make(context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler) -> ContinueWatchingListView {
    ContinueWatchingListView(
      catalog: HomeCatalog(itemsService: context.contentService,
                           authState: authState,
                           errorHandler: errorHandler,
                           watchesHome: false))
  }
}

private extension View {
  /// The «Продолжить» pages keep their own copy of the list (a longer cut than Home's
  /// row), so they follow the same two signals Home's row does: a card taken off by a
  /// menu anywhere (drop it now, no request) and a watch mark that reached the server
  /// (load again; not while the player is up — progress must not refetch shelves).
  func continueWatchingChanges(removed: @escaping (Int) -> Void,
                               invalidated: @escaping () -> Void) -> some View {
    onReceive(NotificationCenter.default.publisher(for: .continueWatchingCardRemoved)) { note in
      guard let id = note.userInfo?[ContentStore.removedCardIDKey] as? Int else { return }
      removed(id)
    }
    .onReceive(NotificationCenter.default.publisher(for: .contentStoreDidInvalidateWatch)) { _ in
      guard PlaybackSession.shared.currentManager == nil else { return }
      invalidated()
    }
  }
}

#if os(tvOS)
private extension TVPageSection {
  /// A later page of a list failed: the posters stay, and this row under them asks again.
  static func listRetry(id: String) -> TVPageSection {
    .chips(id: id, title: nil, chips: [TVPageChip(id: "\(id).again", title: "Try Again".localized,
                                                  systemImage: "arrow.clockwise")])
  }
}
#endif

/// A guest page's TMDB row (no source connected) opened as its own grid, page after page
/// of the same list — the row header's «see all» (Sasha, 2026-12-04). Cards and the title
/// page they open are the row's own (`HomeCatalog.guestEntry`).
struct GuestListView: View {
  let path: String
  let title: String
  let coming: Bool
  /// A row's «see all»: opens in the row's order, and its Sort lasts while it is open.
  /// The remembered Sort is for lists opened on their own (genres, «Подборки» cards): a year
  /// order picked there once turned every row's page into another list (Sasha, 2026-12-23).
  private let fromRow: Bool
  /// Opened from this service's page: the cards keep its scores.
  private let scoredBy: ServicePage?
  /// What the row already shows; the page starts from it and pages on.
  private let seed: HomeCatalog.GuestListSeed?

  @Environment(NavigationState.self) private var navigationState
  @EnvironmentObject private var authState: AuthState
  @Environment(\.openURL) private var openURL
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var cards: [MediaCard]
  @State private var items: [Int: MediaItem]
  @State private var nextPage: Int
  @State private var isLoading = false
  @State private var loadFailed = false
  @State private var reachedEnd: Bool
  /// Somebody's collection: its page has the header with a picture, as Кинопаб's own do.
  private let collection: CollectionSource?
  @State private var pictureURL: URL?
  @State private var counts: CatalogTitlesClient.ListPage?
#if !os(tvOS)
  @State private var headerLayout = PictureHeaderLayout()
  @State private var editedArt: PageArtTarget?
#endif
  /// The list is mostly anime, by its first page: shown whole (`AnimeVisibility.isAboutAnime`).
  @State private var isAboutAnime = false
  /// Hosts Change Images for the cards' menus (admin only).
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  /// Pages asked in a row that add nothing (all still in cinemas, say) before the list is
  /// taken as ended.
  private static let emptyPagesInARow = 10

  /// Posters or rows, the one switch every listing shares (`MediaGridLayout`).
  @AppStorage(MediaGridLayout.storageKey) private var layoutRaw = MediaGridLayout.posters.rawValue
  @AppStorage(GuestListItemSort.storageKey) private var storedSort = GuestListItemSort.listOrder
  @AppStorage(GuestListItemSort.descendingKey) private var storedDescending = false
  @State private var rowSort = GuestListItemSort.listOrder
  @State private var rowDescending = false

  init(path: String, title: String, coming: Bool, fromRow: Bool = false,
       scoredBy: ServicePage? = nil, seed: HomeCatalog.GuestListSeed? = nil) {
    self.path = path
    self.title = title
    self.coming = coming
    self.fromRow = fromRow
    self.scoredBy = scoredBy
    self.seed = seed
    let collection = coming ? nil : CollectionSource(path: path)
    self.collection = collection
    _cards = State(initialValue: seed?.cards ?? [])
    _items = State(initialValue: seed?.items ?? [:])
    _pictureURL = State(initialValue: collection == nil ? nil
      : (seed?.cards.first).flatMap { CollectionSource.picture(itemID: $0.itemID) })
    _nextPage = State(initialValue: seed?.nextPage ?? 1)
    _reachedEnd = State(initialValue: seed?.reachedEnd ?? false)
  }

  private var sort: Binding<GuestListItemSort> { fromRow ? $rowSort : $storedSort }
  private var descending: Binding<Bool> { fromRow ? $rowDescending : $storedDescending }

  var body: some View {
    titled
      .background(Color.Piratic.background)
#if !os(tvOS)
      // As a kino.pub collection's page: View (posters / list), then Sort.
      .toolbar {
        if let collection, PageArtStore.canEdit {
          ToolbarItem(placement: .primaryAction) {
            CollectionPicturesButton(source: collection, title: title, pictureURL: pictureURL, target: $editedArt)
          }
        }
        ToolbarItem(placement: .primaryAction) { LibraryViewOptionsMenu() }
        // TMDB's trending / popular / top lists come in their own order only: no Sort.
        if offeredSorts.count > 1 {
          ToolbarItem(placement: .primaryAction) { sortMenu }
        }
      }
      .catalogGridChrome()
      .pageArtEditor(item: $editedArt)
#endif
      .task { if cards.isEmpty { await loadNext() } }
      .onReceive(NotificationCenter.default.publisher(for: AnimeVisibility.didChange)) { _ in
        guard !AnimeVisibility.isAnimeList(path) else { return }
        cards = []
        items = [:]
        nextPage = 1
        reachedEnd = false
        Task {
          while isLoading { try? await Task.sleep(for: .milliseconds(100)) }
          await loadNext()
        }
      }
      // TMDB's discover sorts on the server (Sasha, 2026-12-06: loading every page and
      // sorting here made the grid jump until the last one, then a giant list): another
      // order is another list, from its first page.
      .onChange(of: serverPath) {
        // Back in the list's own order: the row's cards again.
        let start = effectiveSort == .listOrder ? seed : nil
        cards = start?.cards ?? []
        items = start?.items ?? [:]
        nextPage = start?.nextPage ?? 1
        reachedEnd = start?.reachedEnd ?? false
        loadFailed = false
        guard cards.isEmpty else { return }
        Task {
          // A page of the old order still on its way gives up when it lands (`loadNext`).
          while isLoading { try? await Task.sleep(for: .milliseconds(100)) }
          await loadNext()
        }
      }
      // The worker's own lists are short (a franchise, a curator's list): sorted here,
      // they load whole first and show once, in order (`shownCards`).
      // Keyed by the failure too: a successful retry starts the loop again.
      .task(id: "\(effectiveSort.rawValue)|\(loadFailed)") {
        guard sorting == .device, effectiveSort != .listOrder else { return }
        while !reachedEnd && !loadFailed && !Task.isCancelled {
          if isLoading { try? await Task.sleep(for: .milliseconds(200)); continue }
          await loadNext()
        }
      }
      .mediaCardNewFolderAlert(cardMenu)
  }

  @ViewBuilder
  private var titled: some View {
#if os(tvOS)
    content.platformNavigationTitle(title)
#else
    if collection != nil {
      content.modifier(PictureHeaderPage(title: title, showsHeader: !cards.isEmpty || showsSkeleton,
                                         layout: $headerLayout))
    } else {
      content.platformNavigationTitle(title)
    }
#endif
  }

#if !os(tvOS)
  private func header(inset: CGFloat) -> AnyView {
    guard let collection else { return AnyView(EmptyView()) }
    return AnyView(CollectionPageHeader(source: collection, title: title, pictureURL: pictureURL,
                                        count: reachedEnd ? cards.count : counts?.itemCount,
                                        watchers: counts?.watchers, views: counts?.views,
                                        inset: inset, layout: $headerLayout))
  }

  /// nil, not an empty view: a list with no header has no place for one.
  private var gridHeader: ((CGFloat) -> AnyView)? {
    collection == nil ? nil : { header(inset: $0) }
  }

  private var showsSkeleton: Bool {
    (cards.isEmpty && (isLoading || (!loadFailed && !reachedEnd))) || waitsForWholeList
  }

  private var sortMenu: some View {
    Menu {
      SortMenuSections(fields: offeredSorts,
                       field: Binding(get: { effectiveSort }, set: { sort.wrappedValue = $0; descending.wrappedValue = $0.prefersDescending }),
                       descending: descending,
                       titleKey: \.titleKey,
                       descendingTitleKey: \.descendingTitleKey,
                       ascendingTitleKey: \.ascendingTitleKey,
                       hasDirection: { $0 != .listOrder })
    } label: {
      Label("Sort_By", systemImage: "arrow.up.arrow.down")
        .labelStyle(.iconOnly)
    }
    .help(Text("Sort_By"))
  }
#endif

  /// The loaded cards in the chosen order; the list's own order is the source's.
  private var shownCards: [MediaCard] {
    // Sorted on the server, or the list's own order: as it came.
    guard sorting == .device else { return cards }
    let ordered: [MediaCard]
    switch effectiveSort {
    case .listOrder:
      // No direction, as Podcasts' «Manual»: the source's order as it is.
      return cards
    case .title:
      ordered = cards.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    case .year:
      ordered = cards.sorted { ($0.year ?? 0) < ($1.year ?? 0) }
    case .rating:
      ordered = cards.sorted { ($0.scores.tmdb ?? 0) < ($1.scores.tmdb ?? 0) }
    }
    return descending.wrappedValue ? ordered.reversed() : ordered
  }

  private var sorting: GuestListItemSort.Source { .of(path: path, coming: coming) }

  /// The orders this list can really be shown in (`GuestListItemSort.Source`).
  /// tvOS draws no Sort here, so a choice made on another device does not reorder it.
  private var offeredSorts: [GuestListItemSort] {
#if os(tvOS)
    []
#else
    sorting.offered
#endif
  }

  /// The chosen order, where this list offers it (the remembered one is shared by every
  /// list not opened from a row); the list's own order where it does not.
  private var effectiveSort: GuestListItemSort {
    offeredSorts.contains(sort.wrappedValue) ? sort.wrappedValue : .listOrder
  }

  /// The list as asked of TMDB: discover's own `sort_by` for the chosen order.
  private var serverPath: String {
    guard sorting == .server else { return path }
    return GuestListItemSort.serverPath(path, sort: effectiveSort, descending: descending.wrappedValue)
  }

  /// A list sorted here shows nothing until it is whole: no grid that jumps as each
  /// page lands in the middle of it.
  private var waitsForWholeList: Bool {
    sorting == .device && effectiveSort != .listOrder && !reachedEnd && !loadFailed
  }

  @ViewBuilder
  private var content: some View {
#if os(tvOS)
    tvPage
      .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
#else
    listing
#endif
  }

#if os(tvOS)
  /// As a kino.pub collection's page (`CollectionDetailView`): the list's name, then the
  /// posters, in one collection. tvOS has no navigation title, so the grid alone never said
  /// which list was open.
  private var tvPage: some View {
    TVPage(
      sections: tvSections,
      status: tvStatus,
      accessibilityID: "piratic.page.guestList",
      onSelect: { _, item in
        if case .chip = item {
          Task { await loadNext() }
          return
        }
        guard let card = item.card else { return }
        navigationState.push(items[card.id].map { .details($0) } ?? .detailsById(card.id))
      },
      onNearEnd: { _ in Task { await loadNext() } },
      contextMenuProvider: { card in
        MediaCardContextMenus.externalEntries(
          for: card,
          menu: cardMenu,
          onGoToTitle: { if let item = items[card.id] { navigationState.push(.details(item)) } },
          openURL: { openURL($0) },
          pushRoute: { navigationState.push($0) })
      },
      onRetry: { Task { await loadNext() } },
      prefersFirstPosterFocus: true
    )
  }

  private var tvSections: [TVPageSection] {
    let header = TVPageSection.masthead(id: "guest-list-header",
                                        TVPageMasthead(style: .collection, title: title,
                                                       companyLogoURL: collection?.chosenLogoURL, facts: facts,
                                                       pictureURL: collection?.chosenPictureURL ?? pictureURL))
    guard !cards.isEmpty else {
      // Failed or empty: the status speaks under the name.
      guard !loadFailed, !reachedEnd else { return [header] }
      return [header, .placeholder(id: "guest-list", title: nil, kind: .poster, columns: 6, flow: .grid)]
    }
    let posters = TVPageSection.posters(id: "guest-list", title: nil, flow: .grid, caption: .always,
                                        loadsMore: !reachedEnd && !loadFailed, cards: cards)
    return loadFailed ? [header, posters, .listRetry(id: "guest-list-retry")] : [header, posters]
  }

  private var facts: [TVPageFact] {
    guard collection != nil else { return [] }
    let known = CollectionCounts.facts(total: reachedEnd ? cards.count : counts?.itemCount,
                                       watchers: counts?.watchers, views: counts?.views)
    // On its way: the line is held, so the posters do not move when it comes.
    return known.isEmpty && !reachedEnd && !loadFailed ? [TVPageFact(value: " ", spoken: "")] : known
  }

  private var tvStatus: TVPageStatus {
    guard cards.isEmpty else { return .content }
    if loadFailed {
      return .failed(message: "Check your connection and try again.".localized, retryTitle: "Try Again".localized)
    }
    return reachedEnd ? .message("No Results".localized) : .content
  }
#else
  @ViewBuilder
  private var listing: some View {
    if showsSkeleton {
      MediaCardsListView(cards: [], onLoadMoreContent: { _ in }, navigationLinkProvider: { $0.id },
                         header: gridHeader, skeleton: .poster)
    } else if cards.isEmpty && loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { Task { await loadNext() } })
        .pageStateScrollRoot()
    } else if cards.isEmpty {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack")
        .pageStateScrollRoot()
    } else if MediaGridLayout.resolved(from: layoutRaw) == .list {
      let shown = shownCards
      let cardsByID = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      ContentItemsListView(
        items: .constant(shown.compactMap { items[$0.id] }),
        onLoadMoreContent: { item in
          guard item.id == shown.last?.id else { return }
          Task { await loadNext() }
        },
        navigationLinkProvider: { item in Route.details(item) },
        contextMenuProvider: { item in
          guard let card = cardsByID[item.id] else { return [] }
          return MediaCardContextMenus.externalEntries(
            for: card,
            menu: cardMenu,
            onGoToTitle: { navigationState.push(.details(item)) },
            openURL: { openURL($0) },
            pushRoute: { navigationState.push($0) })
        },
        pagination: pagination,
        onRetryPagination: { Task { await loadNext() } },
        // The rows keep the cards' TMDB scores and dates.
        rowCard: { item in cardsByID[item.id] ?? MediaCard(item) }
      ) { header(inset: ShelfMetrics.posters(width: headerLayout.width, typeSize: typeSize).inset) }
    } else {
      let shown = shownCards
      MediaCardsListView(
        cards: shown,
        onLoadMoreContent: { card in
          guard card.id == shown.last?.id else { return }
          Task { await loadNext() }
        },
        navigationLinkProvider: { card in
          items[card.id].map { Route.details($0) } ?? Route.detailsById(card.id)
        },
        // As on the guest rows: the title's page and its pictures' URLs.
        contextMenuProvider: { card in
          MediaCardContextMenus.externalEntries(
            for: card,
            menu: cardMenu,
            onGoToTitle: { if let item = items[card.id] { navigationState.push(.details(item)) } },
            openURL: { openURL($0) },
            pushRoute: { navigationState.push($0) })
        },
        pagination: pagination,
        onRetryPagination: { Task { await loadNext() } },
        header: gridHeader
      )
    }
  }

#endif

  private var pagination: PaginationState {
    if isLoading && !cards.isEmpty { return PaginationState(phase: .loading, loadedCount: cards.count) }
    if loadFailed { return PaginationState(phase: .failed, loadedCount: cards.count) }
    if reachedEnd { return PaginationState(phase: .complete, loadedCount: cards.count) }
    return .idle
  }

  /// The opened list holds what its shelf does.
  private var digitalOnly: Bool {
    ServiceListStore.shared.digitalOnly && !authState.usesKinopub
  }

  private func loadNext() async {
    guard !isLoading, !reachedEnd else { return }
    let metadata = AppContext.shared.metadataService
    guard let lookup = metadata.catalogTitles else {
      loadFailed = true
      return
    }
    isLoading = true
    defer { isLoading = false }
    if coming {
      await loadComing(lookup, images: metadata.images)
      return
    }
    let list = serverPath
    var asked = 0
    while nextPage <= CatalogTitlesClient.lastListPage, asked < Self.emptyPagesInARow {
      asked += 1
      let number = nextPage
      guard let page = await lookup.tmdbListPage(list, page: number) else {
        guard list == serverPath else { return }
        loadFailed = true
        return
      }
      // The order changed while this page was on its way: it belongs to the old list.
      guard list == serverPath, number == nextPage else { return }
      loadFailed = false
      if collection != nil, number == 1 {
        counts = page
        pictureURL = page.backdropURL ?? pictureURL
      }
      nextPage += 1
      let seen = Set(cards.map(\.id))
      if number == 1 { isAboutAnime = AnimeVisibility.isAboutAnime(list, firstPage: page.titles) }
      let fresh = HomeCatalog.openedListShown(page.titles, path: list, digitalOnly: digitalOnly,
                                              hidesAnime: !isAboutAnime && AnimeVisibility.hides(inList: list))
        .map { HomeCatalog.guestEntry($0, images: metadata.images, scoredBy: scoredBy) }
        .filter { !seen.contains($0.card.id) }
      for entry in fresh { items[entry.card.id] = entry.item }
      cards += fresh.map(\.card)
      if collection != nil, pictureURL == nil { pictureURL = cards.first.flatMap { CollectionSource.picture(itemID: $0.itemID) } }
      if page.isLast { break }
      if !fresh.isEmpty { return }
    }
    reachedEnd = true
  }

  /// «Скоро» whole, soonest first, exactly as its row has it (`HomeCatalog.comingTitles`).
  private func loadComing(_ lookup: CatalogTitlesClient, images: TitleImageRoute) async {
    guard let titles = await HomeCatalog.comingTitles(path, lookup: lookup), !titles.isEmpty else {
      loadFailed = true
      return
    }
    loadFailed = false
    let entries = HomeCatalog.guestShown(titles, coming: true, hidesAnime: AnimeVisibility.hides(inList: path))
      .map { HomeCatalog.guestEntry($0, images: images, scoredBy: scoredBy) }
    for entry in entries { items[entry.card.id] = entry.item }
    cards = entries.map(\.card)
    reachedEnd = true
  }
}

/// «Трейлеры и тизеры» in full, behind the row's «›» or its title on Apple TV: the row's own
/// cards in its order (soonest first), so no Sort and no list layout. A still plays its trailer
/// with sound, its caption opens the title (Apple TV: the held card's menu); under the pointer or
/// the focus the trailer plays on the still, as in the row.
struct TrailersListView: View {
  let title: String

  @Environment(NavigationState.self) private var navigationState
  @Environment(ErrorHandler.self) private var errorHandler
  @EnvironmentObject private var authState: AuthState
  @Environment(\.openURL) private var openURL
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @State private var cards: [MediaCard]
  @State private var items: [Int: MediaItem]
  @State private var loadFailed = false
  @State private var hasLoaded: Bool
  /// Made with the cards: the page may be built many times before it is ever shown.
  @State private var trailer: HomeHeroTrailer?

  init(title: String, seed: HomeCatalog.GuestListSeed?) {
    self.title = title
    _cards = State(initialValue: seed?.cards ?? [])
    _items = State(initialValue: seed?.items ?? [:])
    _hasLoaded = State(initialValue: seed != nil)
  }

  var body: some View {
    content
      .platformNavigationTitle(title)
      .background(Color.Piratic.background)
      .environment(\.railVideo, trailer)
      .environment(\.railVideoIsActive, isFront)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        if !hasLoaded { await load() }
        prepareTrailer()
      }
      .task { await cardMenu.refreshFolders() }
      .mediaCardNewFolderAlert(cardMenu)
  }

  /// Nothing pushed over the page.
  private var isFront: Bool {
    navigationState.path(for: navigationState.selectedTab).wrappedValue.last == HomeCatalog.trailersPage(title: title)
  }

#if os(tvOS)
  private var content: some View {
    TVPage(
      sections: sections,
      status: status,
      accessibilityID: "piratic.page.trailers",
      onSelect: { _, item in
        if let card = item.card { play(card) }
      },
      contextMenuProvider: { menuEntries(for: $0) },
      onPlay: { play($0) },
      onRetry: { Task { await load() } },
      prefersFirstPosterFocus: true
    )
    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
  }

  private var sections: [TVPageSection] {
    let header = TVPageSection.masthead(id: "trailers-header", TVPageMasthead(style: .collection, title: title))
    guard !cards.isEmpty else {
      return loadFailed || hasLoaded ? [header]
        : [header, .placeholder(id: "trailers", title: nil, kind: .still, columns: MainView.stillColumns, flow: .grid)]
    }
    return [header, .stills(id: "trailers", title: nil, columns: MainView.stillColumns, flow: .grid,
                            caption: .always, cards: cards)]
  }

  private var status: TVPageStatus {
    guard cards.isEmpty else { return .content }
    if loadFailed {
      return .failed(message: "Check your connection and try again.".localized, retryTitle: "Try Again".localized)
    }
    return hasLoaded ? .message("No Results".localized) : .content
  }
#else
  @ViewBuilder
  private var content: some View {
    if !cards.isEmpty {
      MediaCardsListView(
        cards: cards,
        onLoadMoreContent: { _ in },
        navigationLinkProvider: { route(to: $0) },
        onPlay: { play($0) },
        contextMenuProvider: { menuEntries(for: $0) }
      )
    } else if loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { Task { await load() } })
        .pageStateScrollRoot()
    } else if hasLoaded {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack")
        .pageStateScrollRoot()
    } else {
      MediaCardsListView(cards: [], onLoadMoreContent: { _ in }, navigationLinkProvider: { $0.id },
                         skeleton: .landscape)
    }
  }
#endif

  private func play(_ card: MediaCard) {
    cardMenu.playTrailer(card) { route in
      // The trailer is looked up first: a viewer who has left the page by then gets no player.
      guard isFront else { return }
      navigationState.push(route)
    }
  }

  private func route(to card: MediaCard) -> Route {
    items[card.id].map { .details($0) } ?? .detailsById(card.itemID)
  }

  private func menuEntries(for card: MediaCard) -> [MediaCardContextEntry] {
    let youTube = MediaCardContextMenus.youTubeEntries(for: card, menu: cardMenu)
    if ExternalTitle(itemID: card.id) != nil {
      return youTube + MediaCardContextMenus.externalEntries(
        for: card, menu: cardMenu,
        onGoToTitle: { navigationState.push(route(to: card)) },
        openURL: { openURL($0) },
        pushRoute: { navigationState.push($0) })
    }
    return youTube + MediaCardContextMenus.entries(
      for: card, surface: .shelf, menu: cardMenu,
      pushRoute: { navigationState.push($0) },
      openURL: { openURL($0) },
      onPlay: { cardMenu.play(card, navigation: navigationState) })
  }

  private func load() async {
    loadFailed = false
    let entries = await HomeCatalog.trailersList(metadata: AppContext.shared.metadataService,
                                                 isGuest: !authState.usesKinopub)
    guard !Task.isCancelled else { return }
    guard let entries else {
      loadFailed = true
      return
    }
    for entry in entries { items[entry.card.id] = entry.item }
    cards = entries.map(\.card)
    hasLoaded = true
    prepareTrailer()
  }

  private func prepareTrailer() {
    guard trailer == nil, !cards.isEmpty else { return }
    let byID = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    trailer = HomeCatalog.trailerPlayer(metadata: AppContext.shared.metadataService) { byID[$0] }
  }
}

/// How an opened guest list orders what it has loaded (its Sort menu). The list's own
/// order first: a franchise in story order, a curator's ranking.
enum GuestListItemSort: String, CaseIterable, Hashable {
  case listOrder
  case title
  case year
  case rating

  static let storageKey = "guestList.sort"
  static let descendingKey = "guestList.sortDescending"

  var titleKey: String {
    switch self {
    case .listOrder: return "Sort_ListOrder"
    case .title: return "Sort_Title"
    case .year: return "Sort_Year"
    case .rating: return "Sort_TMDBRating"
    }
  }
  var descendingTitleKey: String {
    switch self {
    case .title: return "Sort_ZtoA"
    case .year: return "Sort_LatestFirst"
    default: return "Sort_HighToLow"
    }
  }
  var ascendingTitleKey: String {
    switch self {
    case .title: return "Sort_AtoZ"
    case .year: return "Sort_EarliestFirst"
    default: return "Sort_LowToHigh"
    }
  }
  var prefersDescending: Bool { self == .year || self == .rating }

  /// Where a list's order can come from — only orders that really work are offered
  /// (Sasha, 2026-12-06).
  enum Source: Equatable {
    /// TMDB's discover: `sort_by` on the server, page after page as before. No
    /// «Название»: a whole genre from «0» to «Я» is a list nobody reads.
    case server
    /// The worker's own lists (`v1/lists/…`: franchises, Trakt, Кинопаб's copies) are
    /// short: loaded whole, sorted here.
    case device
    /// TMDB's trending / popular / top rated / now playing, «Скоро» and a service's whole
    /// catalogue, which has no end to load it to: one order.
    case none

    static func of(path: String, coming: Bool) -> Source {
      if coming { return .none }
      if path.hasPrefix("discover/") { return .server }
      if HomeCatalog.GuestList.isCatalogue(path) { return .none }
      if path.hasPrefix("v1/lists/") { return .device }
      return .none
    }

    var offered: [GuestListItemSort] {
      switch self {
      case .server: return [.listOrder, .year, .rating]
      case .device: return GuestListItemSort.allCases
      case .none: return []
      }
    }
  }

  /// A discover list with the order's own `sort_by`: release date up to today (no
  /// announced films with no date or poster ahead of the released), rating among titles
  /// with enough votes (a single 10 is not a top). The list's own order is the path.
  static func serverPath(_ path: String, sort: GuestListItemSort, descending: Bool,
                         today: Date = Date()) -> String {
    guard sort != .listOrder else { return path }
    let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
    let route = parts[0]
    var query = parts.count == 2 ? parts[1].split(separator: "&").map(String.init) : []
    func value(_ key: String) -> String? {
      query.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
    }
    func set(_ key: String, _ newValue: String) {
      query.removeAll { $0.hasPrefix(key + "=") }
      query.append("\(key)=\(newValue)")
    }
    func atLeast(_ key: String, _ floor: Int) {
      if let current = value(key).flatMap(Int.init), current >= floor { return }
      set(key, String(floor))
    }
    let direction = descending ? "desc" : "asc"
    switch sort {
    case .year:
      let field = route == "discover/tv" ? "first_air_date" : "primary_release_date"
      set("sort_by", "\(field).\(direction)")
      if value("\(field).lte") == nil { set("\(field).lte", dayString(today)) }
      atLeast("vote_count.gte", 20)
    case .rating:
      set("sort_by", "vote_average.\(direction)")
      atLeast("vote_count.gte", 100)
    case .title, .listOrder:
      return path
    }
    return route + "?" + query.joined(separator: "&")
  }

  private static func dayString(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
  }
}
