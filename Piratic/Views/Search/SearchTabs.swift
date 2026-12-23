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
  func tabCards(signedIn: Bool, images: TitleImageRoute) -> [MediaCard] {
    UnifiedSearch.merge(hits: hits, links: signedIn ? links : [:], checkedKeys: [], kinopub: [], images: images)
  }
}

#if !os(tvOS)
extension View {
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

  @Environment(NavigationState.self) private var navigationState
  @Environment(\.openURL) private var openURL
  @Environment(\.appContext) private var appContext
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  var body: some View {
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .mediaCardNewFolderAlert(cardMenu)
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
      grid
    }
  }

  private var grid: some View {
    let cards = search.tabCards(signedIn: signedIn, images: appContext.metadataService.images)
    let people = search.people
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
      pagination: pagination,
      onRetryPagination: { search.retry() },
      header: people.isEmpty ? nil : { inset in
        AnyView(SearchPeopleRail(title: "Search_People", people: people, inset: inset))
      }
    )
  }

  private func route(_ card: MediaCard) -> Route {
    search.item(for: card).map { Route.details($0) } ?? .detailsById(card.id)
  }

  private var pagination: PaginationState {
    let count = search.cards.count
    guard search.answeredQuery == search.query else { return .idle }
    if search.isLoading { return PaginationState(phase: .loading, loadedCount: count) }
    if search.loadFailed { return PaginationState(phase: .failed, loadedCount: count) }
    return search.reachedEnd ? PaginationState(phase: .complete, loadedCount: count) : .idle
  }
}
#endif
