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

/// Which source is open and what each found. It is a tab on the Mac and Apple TV and
/// the first pill's pick on iPhone and iPad. A tab asks its source only once it is opened, one page,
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

  /// A Kinopub title some search has found, as the item its page opens on: the page draws
  /// what the card said instead of waiting for Kinopub's details.
  func standIn(for itemID: Int, images: TitleImageRoute) -> MediaItem? {
    guard itemID > 0 else { return nil }
    for search in [TitleSearch.shared] + searches.values {
      if let title = search.linkedTitle(kinopubID: itemID),
         let item = MediaItemModel.standIn(for: itemID, title: title, images: images) { return item }
    }
#if os(macOS)
    return SearchSuggestions.shared.standIn(for: itemID, images: images)
#else
    return nil
#endif
  }
}

extension TitleSearch {
  /// A tab's cards in its source's order; with Kinopub connected, what it has opens there.
  func tabCards(signedIn: Bool, images: TitleImageRoute, filters: SearchResultsFilter? = nil) -> [MediaCard] {
    UnifiedSearch.merge(hits: filters?.apply(to: hits) ?? hits, links: signedIn ? links : [:], kinopub: [], images: images)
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

  /// The common list sorted across TMDB's finds and Kinopub's own. A Kinopub card has no TMDB
  /// score, so it is taken from the hit it stands for.
  func sorted(_ cards: [MediaCard], hits: [UnifiedSearch.Hit], links: [String: CatalogTitle]) -> [MediaCard] {
    guard filter.sort != .recentlyAdded else { return cards }
    var scores: [Int: Double] = [:]
    if filter.sort == .rating {
      for hit in hits {
        let score = Self.score(hit.card)
        for id in [hit.card.id] + (links[hit.key]?.kinopubIDs ?? []) { scores[id] = score }
      }
    }
    return sorted(cards, card: { $0 }, score: { scores[$0.id] ?? Self.score($0) })
  }

  /// Within a year the later day leads, with «newest first» on. Equals keep the order of
  /// relevance either way: reversing the list put the best match of a year last.
  private func sorted<Entry>(_ entries: [Entry], card: (Entry) -> MediaCard, score: (Entry) -> Double) -> [Entry] {
    func precedes(_ first: Entry, _ second: Entry) -> Bool {
      switch filter.sort {
      case .title:
        return card(first).title.localizedCaseInsensitiveCompare(card(second).title) == .orderedAscending
      case .year:
        return (card(first).year ?? 0, card(first).releaseDate ?? .distantPast)
          < (card(second).year ?? 0, card(second).releaseDate ?? .distantPast)
      default:
        return score(first) < score(second)
      }
    }
    return entries.sorted { filter.sortDescending ? precedes($1, $0) : precedes($0, $1) }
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
    // One page: `UnifiedSearch.merge` keeps pages apart, and a sort goes across them.
    return sorted(kept, card: { $0.card }, score: { Self.score($0.card) }).map {
      UnifiedSearch.Hit(card: $0.card, key: $0.key, page: 1, names: $0.names, genreIDs: $0.genreIDs)
    }
  }
}

#if os(iOS) || os(visionOS)
/// Where to search, then what narrows it: one row of pills under the field (Sasha 2026-12-23 of
/// the tabs that stood above it: «мб сделать как и фильтр это в той же полоске?»). The source
/// opened changes the menus after its own; the row stays the same one. Applied inside
/// `.searchable` to read `isSearching`.
struct SearchPillsBar<Menus: View>: ViewModifier {
  let signedIn: Bool
  /// A typed query, which every source can be asked.
  let showsSource: Bool
  /// A genre jump names the field too, with no source to pick.
  let hasQuery: Bool
  /// Kinopub's picks, each with its ×: what no menu of the row shows while there is a query,
  /// every one with nothing typed, when the row is them alone.
  var activeFilters: [ActiveFilter] = []
  var onRemoveFilter: (ActiveFilter) -> Void = { _ in }
  /// The open source's own menus (`FilterBarMenus`).
  @ViewBuilder let menus: () -> Menus

  @Environment(\.isSearching) private var isSearching
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var width: CGFloat = 390
  /// Kinopub's filters narrow its listing with nothing typed as well.
  private var showsMenus: Bool { hasQuery || (signedIn && isSearching) }
  private var isShown: Bool { showsMenus || !activeFilters.isEmpty }

  func body(content: Content) -> some View {
    content
      .safeAreaBar(edge: .top) {
        if isShown { row }
      }
#if !os(visionOS)
      // The soft scroll edge, as the library's, whatever `.automatic` picks on this iOS.
      // visionOS has no scroll edge effect.
      .scrollEdgeEffectStyle(.soft, for: .top)
#endif
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
  }

  private var row: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: LibraryFilterMetrics.spacing) {
        if showsMenus {
          if showsSource { SearchSourceMenu(signedIn: signedIn) }
          menus()
        }
        ActiveFilterChips(filters: showsMenus ? activeFilters.filter { !$0.hasMenu } : activeFilters,
                          onRemove: onRemoveFilter)
      }
      // Every chip as tall as the tallest (`filterMenu`'s label fills the row).
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, LibraryFilterMetrics.verticalPadding)
    }
    // From the posters' own edge.
    .contentMargins(.horizontal, ShelfMetrics.posters(width: width, typeSize: typeSize).inset, for: .scrollContent)
    .accessibilityIdentifier("piratic.filter-bar")
  }
}

/// Named for the picked source; «Источник» while it is the common list, as «Тип» and «Жанр».
private struct SearchSourceMenu: View {
  let signedIn: Bool

  private var current: SearchTab { SearchTabs.shared.current(signedIn: signedIn) }

  var body: some View {
    Menu {
      // Not a `Picker`: an inline one shows no heading in a menu, whichever way it is titled
      // (iOS 27.3). A toggle draws the same checkmark.
      Section("Search_SourceMenu") {
        ForEach(SearchTabs.available(signedIn: signedIn)) { tab in
          Toggle(isOn: Binding(get: { current == tab },
                               set: { if $0 { SearchTabs.shared.selected = tab } })) {
            Text(verbatim: tab.title(signedIn: signedIn))
          }
        }
      }
    } label: {
      Label {
        if signedIn, current == .all {
          Text("Source")
        } else {
          Text(verbatim: current.title(signedIn: signedIn))
        }
      } icon: {
        Image(systemName: "square.stack")
      }
      .labelStyle(.titleAndIcon)
      .lineLimit(1)
      .frame(maxHeight: .infinity)
    }
    .modifier(LibraryFilterGlassStyle(isProminent: current != .all))
    .accessibilityIdentifier("piratic.search.source")
  }
}
#endif

#if os(macOS)
extension View {
  /// The sources' tabs under the window's toolbar, while there is a query. tvOS has the search
  /// controller's own scope bar (`TVSearchPage.scopes`), iPhone and iPad a menu (`SearchPillsBar`).
  func searchTabsBar(signedIn: Bool, isShown: Bool) -> some View {
    // The first row stands clear of the bar's edge: the posters have no heading over them.
    contentMargins(.top, isShown ? LibraryFilterMetrics.spacing : 0, for: .scrollContent)
    .safeAreaBar(edge: .top) {
      if isShown {
        SearchTabsBar(signedIn: signedIn)
          // One solid strip with the toolbar's (`macSolidToolbar`): no row shows between them.
          .background(Color.Piratic.background)
      }
    }
  }
}

/// One row of glass capsules from the posters' own edge, as the filters' (Sasha, 2026-12-23:
/// «табы сделать не сегментом а стеклянными кнопками»). It scrolls in a narrow window.
private struct SearchTabsBar: View {
  let signedIn: Bool

  private var available: [SearchTab] { SearchTabs.available(signedIn: signedIn) }
  private var current: SearchTab { SearchTabs.shared.current(signedIn: signedIn) }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: LibraryFilterMetrics.spacing) {
          ForEach(available) { tab in
            Button { SearchTabs.shared.selected = tab } label: {
              Text(verbatim: tab.title(signedIn: signedIn)).lineLimit(1)
            }
            .buttonStyle(SearchTabStyle(isSelected: tab == current))
            .accessibilityAddTraits(tab == current ? .isSelected : [])
            .id(tab)
          }
        }
        .fixedSize()
        .padding(.vertical, LibraryFilterMetrics.verticalPadding)
        // The margin of every Mac grid (`MediaCardsListView`).
        .scenePadding(.horizontal)
      }
      .scrollClipDisabled()
      .onAppear { proxy.scrollTo(current) }
      .onChange(of: current) { _, tab in
        withAnimation { proxy.scrollTo(tab) }
      }
    }
    .accessibilityIdentifier("piratic.search.tabs")
  }
}

/// The filter chips' glass and size; the open tab is filled over the same glass, so the row
/// does not shift with the pick. Not a glass tint: an inactive window draws glass without it.
private struct SearchTabStyle: ButtonStyle {
  let isSelected: Bool

  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    configuration.label
      .font(LibraryFilterMetrics.font)
      .foregroundStyle(isSelected ? Color.Piratic.background : Color.Piratic.text)
      .padding(.horizontal, LibraryFilterMetrics.chipHorizontalPadding)
      .padding(.vertical, LibraryFilterMetrics.chipVerticalPadding)
      .background(Color.Piratic.text.opacity(isSelected ? 1 : 0), in: .capsule)
      .contentShape(.capsule)
      .piraticGlass(in: .capsule, interactive: true)
      .opacity(configuration.isPressed ? 0.7 : 1)
  }
}

#endif

#if !os(tvOS)
extension MediaCardSection {
  /// The found titles under a heading, or bare without one.
  static func titles(_ cards: [MediaCard], title: String?) -> [MediaCardSection] {
    guard let title, !cards.isEmpty else { return [] }
    return [MediaCardSection(id: "titles", title: title, cards: cards)]
  }

  /// A search's titles, then the near misses under their own heading, which the titles then need too.
  static func search(_ cards: [MediaCard], besidePeople: Bool, similar: [MediaCard]) -> [MediaCardSection] {
    guard !similar.isEmpty else { return titles(cards, title: searchTitle(besidePeople: besidePeople)) }
    return titles(cards, title: "Search_Titles".localized)
      + [MediaCardSection(id: "similar", title: "Search_Similar".localized, cards: similar)]
  }

  /// «Фильмы и сериалы» tells them from the people above; alone on the Mac it says nothing
  /// (Sasha, 2026-12-23: «только они же и найдены»).
  static func searchTitle(besidePeople: Bool) -> String? {
#if os(macOS)
    besidePeople ? "Search_Titles".localized : nil
#else
    "Search_Titles".localized
#endif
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
        SearchFoundNothing(text: search.query)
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
      sections: MediaCardSection.titles(cards, title: people.isEmpty ? nil : "Search_Titles".localized),
      pagination: pagination(shown: cards.count),
      onRetryPagination: { search.retry() },
      header: people.isEmpty ? nil : { inset in
        AnyView(SearchPeopleRail(title: "Search_People", people: people, inset: inset))
      },
      offersListLayout: true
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
