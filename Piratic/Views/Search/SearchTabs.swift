//
//  SearchTabs.swift
//  Piratic
//
//  Search by source (Sasha 2026-12-22: «поиск чтобы там работал где возможно в виде табов в
//  поиске типа кинопаб/тмдб/другие источники»): the common list first, then each source that can
//  search and that the viewer has connected or that needs no sign-in.
//

import SwiftUI
import PiraticUI
import PiraticMetadata
import PiraticMedia
import KinoPubBackend

enum SearchTab: String, CaseIterable, Identifiable, Hashable {
  /// TMDB's order with Kinopub mixed in (`UnifiedSearch`); without Kinopub, TMDB alone.
  case all
  case kinopub
  case tmdb
  case soap4me
  case filmix
  case ivi
  /// Anime, by Russian and original names.
  case shikimori

  var id: String { rawValue }

  /// Brand names as their owners write them.
  func title(signedIn: Bool) -> String {
    switch self {
    // Without Kinopub the common list is TMDB's own, and says so.
    case .all: signedIn ? "All".localized : "TMDB"
    case .kinopub: "KinoPub".localized
    case .tmdb: "TMDB"
    case .soap4me: "soap4.me"
    case .filmix: "Filmix"
    case .ivi: "Search_Tab_Ivi".localized
    case .shikimori: "Shikimori"
    }
  }
}

/// Which tab is open and what each found. A tab asks its source only once it is opened, one page,
/// then a page at a time as its grid is scrolled to the end; nothing is kept after the launch.
@MainActor
@Observable
final class SearchTabs {
  static let shared = SearchTabs()

  var selected: SearchTab = .all
  /// One for all the sources' tabs: «Сериалы» picked on one stays on the next.
  @ObservationIgnored let filters = SearchResultsFilter()

  /// As far as the worker pages one source (`MAX_PAGE`, src/sourcesearch.js).
  private static let maxPages = 20
  @ObservationIgnored private var searches: [SearchTab: TitleSearch] = [:]

  static func available(signedIn: Bool) -> [SearchTab] {
    available(signedIn: signedIn,
              hasSoap4me: Soap4meAccount.shared.isSignedIn || WorkerImageAdminTokenStore.isConfigured)
  }

  /// Filmix, ivi and Shikimori answer without an account.
  nonisolated static func available(signedIn: Bool, hasSoap4me: Bool) -> [SearchTab] {
    [.all] + (signedIn ? [.kinopub, .tmdb] : []) + (hasSoap4me ? [.soap4me] : []) + [.filmix, .ivi, .shikimori]
  }

  /// The picked tab, or the first when its source has been signed out of.
  func current(signedIn: Bool) -> SearchTab {
    Self.available(signedIn: signedIn).contains(selected) ? selected : .all
  }

  /// The tab's own search; nil for the common list and Kinopub, which the page answers itself.
  func search(for tab: SearchTab) -> TitleSearch? {
    let source: String?
    switch tab {
    case .all, .kinopub: return nil
    case .tmdb: source = nil
    case .soap4me, .filmix, .ivi, .shikimori: source = tab.rawValue
    }
    if let search = searches[tab] { return search }
    let search = TitleSearch(source: source, maxPages: Self.maxPages)
    searches[tab] = search
    return search
  }
}

extension TitleSearch {
  /// A tab's cards in its source's order; with Kinopub connected, what it has opens there.
  /// No «Недоступно»: the tab says where the titles were found.
  func tabCards(signedIn: Bool, images: TitleImageRoute, filters: SearchResultsFilter? = nil) -> [MediaCard] {
    UnifiedSearch.merge(hits: filters?.apply(to: hits) ?? hits, links: signedIn ? links : [:], checkedKeys: [], kinopub: [], images: images)
  }
}

/// Type, genre, years and sort over a source's own answer. No service's search takes them, so
/// they are applied here, by what TMDB says of each title, over the pages that are in. Countries
/// are not offered: TMDB's search does not say a film's.
@MainActor
final class SearchResultsFilter: FilterBarDriver {
  /// `recentlyAdded` stands for the order the source answered in.
  @Published private(set) var filter = LibraryFilter()

  /// Something narrows or reorders the answer.
  var isActive: Bool { filter.hasActiveFilters || filter.sort != .recentlyAdded }

  /// By kino.pub's ids, which the filter holds; a genre kino.pub lacks is not offered.
  let genres: [MediaGenre] = GenreVocabulary.tmdbGenres.compactMap { genre in
    GenreVocabulary.kinopubIDs(ofGenre: genre.id).first.map { MediaGenre(id: $0, title: genre.name.ru) }
  }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
  let countries: [Country] = []
  var offersCountryFilter: Bool { false }
  /// TMDB tells films from series and nothing finer.
  var filterTypes: [MediaType] { [.movie, .serial] }

  var sortOrders: [MediaSortOrder] { [.recentlyAdded, .title, .year, .rating] }
  func sortTitleKey(_ order: MediaSortOrder) -> String {
    switch order {
    case .recentlyAdded: "Relevance"
    case .rating: "Sort_TmdbRating"
    default: order.titleKey
    }
  }
  func sortHasDirection(_ order: MediaSortOrder) -> Bool { order != .recentlyAdded }

  func update(_ transform: (inout LibraryFilter) -> Void) {
    var updated = filter
    transform(&updated)
    if updated != filter { filter = updated }
  }

  /// The filters alone; the sort stays, as in the library.
  func clearFilters() {
    filter = LibraryFilter(sort: filter.sort, sortDescending: filter.sortDescending)
  }

  /// The field was emptied: the next search starts plain.
  func reset() {
    if filter != LibraryFilter() { filter = LibraryFilter() }
  }

  /// One viewer's 10 is not a rating: under ten votes a title sorts with the unrated.
  private static func score(_ card: MediaCard) -> Double {
    (card.scores.tmdbVotes ?? 0) >= 10 ? card.scores.tmdb ?? 0 : 0
  }

  func apply(to hits: [UnifiedSearch.Hit]) -> [UnifiedSearch.Hit] {
    guard isActive else { return hits }
    let types = filter.contentTypes
    let wanted = Set(filter.genreIDs)
    let kept = hits.filter { hit in
      if !types.isEmpty, !types.contains(hit.card.isSeries ? .serial : .movie) { return false }
      if let years = filter.years {
        guard let year = hit.card.year, (years.from...years.to).contains(year) else { return false }
      }
      return wanted.isEmpty
        || hit.genreIDs.contains { !wanted.isDisjoint(with: GenreVocabulary.kinopubIDs(ofGenre: $0)) }
    }
    guard filter.sort != .recentlyAdded else { return kept }
    let ascending = kept.sorted { first, second in
      switch filter.sort {
      case .title: first.card.title.localizedCaseInsensitiveCompare(second.card.title) == .orderedAscending
      case .year: (first.card.year ?? 0) < (second.card.year ?? 0)
      default: Self.score(first.card) < Self.score(second.card)
      }
    }
    // One page: `UnifiedSearch.merge` keeps pages apart, and a sort goes across them.
    return (filter.sortDescending ? ascending.reversed() : ascending).map {
      UnifiedSearch.Hit(card: $0.card, key: $0.key, page: 1, names: $0.names, genreIDs: $0.genreIDs)
    }
  }
}

#if !os(tvOS)
extension View {
  /// The sources' filter pills under the tabs, on iPhone and iPad; the Mac has its filters in
  /// the window's toolbar.
  func searchResultsFilterBar(_ filters: SearchResultsFilter, isShown: Bool) -> some View {
#if os(macOS)
    self
#else
    safeAreaBar(edge: .top) {
      if isShown { LibraryFiltersBar(catalog: filters) }
    }
#endif
  }

  /// The sources' tabs under the search field, while there is a query. tvOS has the search
  /// controller's own scope bar (`TVSearchPage.scopes`).
  func searchTabsBar(signedIn: Bool, isShown: Bool) -> some View {
    safeAreaBar(edge: .top) {
      if isShown { SearchTabsBar(signedIn: signedIn) }
    }
  }
}

/// The system's segmented control where it fits. Where it does not (seven sources on an iPhone),
/// a row of glass capsules that scrolls: a segmented control inside a scroll view takes the drag
/// for itself, and the last sources could not be reached (iPhone 17e, 2026-12-23).
private struct SearchTabsBar: View {
  let signedIn: Bool

  var body: some View {
    ViewThatFits(in: .horizontal) {
      picker
      capsules
    }
    .frame(maxWidth: .infinity)
    .accessibilityIdentifier("piratic.search.tabs")
  }

  private var available: [SearchTab] { SearchTabs.available(signedIn: signedIn) }
  private var current: SearchTab { SearchTabs.shared.current(signedIn: signedIn) }

  private var picker: some View {
    Picker("Source", selection: Binding(get: { current }, set: { SearchTabs.shared.selected = $0 })) {
      ForEach(available) { tab in
        Text(verbatim: tab.title(signedIn: signedIn)).tag(tab)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
    .padding(.horizontal, LibraryFilterMetrics.horizontalInset)
    .padding(.vertical, LibraryFilterMetrics.verticalPadding)
  }

  private var capsules: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: LibraryFilterMetrics.spacing) {
          ForEach(available) { tab in
            Button { SearchTabs.shared.selected = tab } label: {
              Text(verbatim: tab.title(signedIn: signedIn)).lineLimit(1)
            }
            .modifier(LibraryFilterGlassStyle(isProminent: tab == current))
            .accessibilityAddTraits(tab == current ? .isSelected : [])
            .id(tab)
          }
        }
        .fixedSize()
        .padding(.horizontal, LibraryFilterMetrics.horizontalInset)
        .padding(.vertical, LibraryFilterMetrics.verticalPadding)
      }
      .scrollClipDisabled()
      .onAppear { proxy.scrollTo(current, anchor: .center) }
      .onChange(of: current) { _, tab in
        withAnimation { proxy.scrollTo(tab, anchor: .center) }
      }
    }
  }
}

/// One source's answer: its titles as the common list's cards, with its people above when it
/// has them (TMDB).
struct SourceSearchResults: View {
  let search: TitleSearch
  let signedIn: Bool
  @ObservedObject var filters: SearchResultsFilter

  @Environment(NavigationState.self) private var navigationState
  @Environment(\.openURL) private var openURL
  @Environment(\.appContext) private var appContext
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  var body: some View {
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .mediaCardNewFolderAlert(cardMenu)
      // A pick asks a few more pages, one at a time: each that lands asks the next.
      .onChange(of: FillState(isActive: filters.isActive, loaded: search.cards.count,
                              isLoading: search.isLoading), initial: true) { _, state in
        if state.isActive, !state.isLoading { search.fillForFilter() }
      }
  }

  private struct FillState: Equatable {
    let isActive: Bool
    let loaded: Int
    let isLoading: Bool
  }

  private var cards: [MediaCard] {
    search.tabCards(signedIn: signedIn, images: appContext.metadataService.images, filters: filters)
  }

  @ViewBuilder
  private var content: some View {
    if search.cards.isEmpty && search.people.isEmpty {
      if search.loadFailed {
        UnavailableView(title: "Couldn't Load",
                        systemImage: "wifi.exclamationmark",
                        message: "Check your connection and try again.".localized,
                        retryTitle: "Try Again",
                        onRetry: { search.retry() })
      } else if search.isLoading || search.answeredQuery != search.query {
        LoadingIndicatorView()
      } else {
        ContentUnavailableView.search(text: search.query)
      }
    } else {
      let cards = cards
      if filters.isActive, cards.isEmpty {
        if search.isLoading {
          LoadingIndicatorView()
        } else {
          ContentUnavailableView {
            Text("Nothing Matches These Filters")
          } actions: {
            Button("Clear All Filters") { filters.clearFilters() }
          }
        }
      } else {
        grid(cards)
      }
    }
  }

  private func grid(_ cards: [MediaCard]) -> some View {
    // The filters are about titles.
    let people = filters.isActive ? [] : search.people
    return MediaCardsListView(
      cards: cards,
      onLoadMoreContent: { card in
        if card.id == cards.last?.id { search.loadNextPage() }
      },
      navigationLinkProvider: { card in route(card) },
      contextMenuProvider: { card in
        if card.id > 0 {
          return MediaCardContextMenus.entries(for: card, surface: .shelf, menu: cardMenu,
                                               pushRoute: { navigationState.push($0) },
                                               openURL: { openURL($0) })
        }
        return MediaCardContextMenus.externalEntries(
          for: card,
          menu: cardMenu,
          onGoToTitle: { navigationState.push(route(card)) },
          openURL: { openURL($0) },
          pushRoute: { navigationState.push($0) })
      },
      sections: people.isEmpty || cards.isEmpty
        ? [] : [MediaCardSection(id: "titles", title: "Search_Titles".localized, cards: cards)],
      pagination: pagination(shown: cards.count),
      onRetryPagination: { search.retry() },
      header: people.isEmpty ? nil : { inset in
        AnyView(SearchPeopleRail(title: "Search_People", people: people, inset: inset))
      }
    )
  }

  private func route(_ card: MediaCard) -> Route {
    search.item(for: card).map { Route.details($0) } ?? .detailsById(card.id)
  }

  /// `count`: what the grid shows — a filter leaves fewer than were loaded.
  private func pagination(shown count: Int) -> PaginationState {
    guard search.answeredQuery == search.query else { return .idle }
    if search.isLoading { return PaginationState(phase: .loading, loadedCount: count) }
    if search.loadFailed { return PaginationState(phase: .failed, loadedCount: count) }
    return search.reachedEnd ? PaginationState(phase: .complete, loadedCount: count) : .idle
  }
}
#endif
