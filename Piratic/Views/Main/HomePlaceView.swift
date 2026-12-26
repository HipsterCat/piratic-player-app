//
//  HomePlaceView.swift
//  Piratic
//
//  The pages Home's cards and headers lead to (`Route.homePlace`): a service, a streaming
//  service, the channels, and the whole of a row mixed from several services.
//

import KinoPubBackend
import PiraticMetadata
import PiraticUI
import SwiftUI

enum HomePlace: Hashable {
  case service(ServicePage)
  case streaming(StreamingService)
  case mix(HomeMix)
  case section(HomeSection)
  case tv

  var title: String {
    switch self {
    case .service(let page): page.title
    case .streaming(let service): service.name
    case .mix(let mix): mix.titleKey.localized
    case .section(let section): section.titleKey.localized
    case .tv: "TV".localized
    }
  }
}

struct HomePlaceView: View {
  let place: HomePlace
  @Environment(\.appContext) private var appContext
  @EnvironmentObject private var authState: AuthState
  @Environment(ErrorHandler.self) private var errorHandler

  var body: some View {
    switch place {
    case .service(let page):
      MainView(tab: .home, catalog: catalog(service: page), isPushed: true)
        .requiresKinoPub(!page.showsLists)
    case .streaming(let service):
      MainView(tab: .home, catalog: catalog(listPage: service.page), isPushed: true)
    case .mix(let mix):
      HomeMixView(mix: mix, catalog: catalog())
    case .section(let section):
      HomeSectionView(section: section, isGuest: authState.userState != .authorized,
                      feed: HomeFeed(metadata: appContext.metadataService, contentService: appContext.contentService,
                                     store: appContext.contentStore))
    case .tv:
      HomeChannelsPage(contentService: appContext.contentService)
    }
  }

  private func catalog(service: ServicePage? = nil, listPage: HomeCatalog.ListPage? = nil) -> HomeCatalog {
    HomeCatalog(itemsService: appContext.contentService, authState: authState, errorHandler: errorHandler,
                listPage: listPage, service: service)
  }
}

/// «ТВ» opened from Home's row, over Home.
private struct HomeChannelsPage: View {
  @State private var model: TVChannelsModel

  init(contentService: VideoContentService) {
    _model = State(initialValue: TVChannelsModel(contentService: contentService))
  }

  var body: some View { TVChannelsView(model: model) }
}

/// A common row whole: it opens on the row's cards and goes on through every service's list.
private struct HomeMixView: View {
  let mix: HomeMix
  @State private var catalog: HomeCatalog
  @State private var cards: [MediaCard]
  @State private var items: [Int: MediaItem]
  @State private var nextPage = 1
  @State private var isLoading = false
  @State private var didFail = false
  @State private var isWhole = false
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @Environment(NavigationState.self) private var navigationState
  @Environment(\.openURL) private var openURL

  init(mix: HomeMix, catalog: HomeCatalog) {
    self.mix = mix
    let seed = HomeCatalog.mixSeeds[mix]
    _catalog = State(initialValue: catalog)
    _cards = State(initialValue: seed?.cards ?? [])
    _items = State(initialValue: seed?.items ?? [:])
    _nextPage = State(initialValue: seed?.nextPage ?? 1)
    _isWhole = State(initialValue: seed?.isWhole ?? false)
  }

  var body: some View {
    content
      .platformNavigationTitle(mix.titleKey.localized)
      .background(Color.Piratic.background)
#if !os(tvOS)
      .catalogGridChrome()
#endif
      .task { if cards.isEmpty { await loadNext() } }
      .mediaCardNewFolderAlert(cardMenu)
  }

  private func route(for card: MediaCard) -> Route {
    items[card.id].map { .details($0) } ?? .detailsById(card.itemID)
  }

  private func menu(for card: MediaCard) -> [MediaCardContextEntry] {
    MediaCardContextMenus.externalEntries(for: card, menu: cardMenu,
                                          onGoToTitle: { navigationState.push(route(for: card)) },
                                          openURL: { openURL($0) },
                                          pushRoute: { navigationState.push($0) })
  }

  /// The next page that adds something.
  private func loadNext() async {
    guard !isLoading, !isWhole else { return }
    isLoading = true
    defer { isLoading = false }
    didFail = false
    while nextPage <= HomeCatalog.guestLastPage, !Task.isCancelled {
      guard let page = await catalog.mixPage(mix, number: nextPage) else {
        didFail = true
        return
      }
      nextPage += 1
      isWhole = page.isLast
      items.merge(page.items) { current, _ in current }
      let more = HomeCatalog.mixed([cards + page.cards])
      guard more.count > cards.count || page.isLast else { continue }
      cards = more
      return
    }
    isWhole = true
  }

#if os(tvOS)
  private var content: some View {
    TVPage(
      sections: sections,
      status: status,
      accessibilityID: "piratic.page.homeMix",
      onSelect: { _, item in
        if case .chip = item {
          Task { await loadNext() }
        } else if let card = item.card {
          navigationState.push(route(for: card))
        }
      },
      onNearEnd: { _ in Task { await loadNext() } },
      contextMenuProvider: { menu(for: $0) },
      onRetry: { Task { await loadNext() } },
      prefersFirstPosterFocus: true
    )
    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
  }

  private var sections: [TVPageSection] {
    let header = TVPageSection.masthead(id: "home-mix-header",
                                        TVPageMasthead(style: .collection, title: mix.titleKey.localized))
    guard !cards.isEmpty else {
      return didFail || isWhole ? [header]
        : [header, .placeholder(id: "home-mix", title: nil, kind: .poster, columns: 6, flow: .grid)]
    }
    let posters = TVPageSection.posters(id: "home-mix", title: nil, flow: .grid, caption: .always,
                                        loadsMore: !isWhole && !didFail, cards: cards)
    guard didFail else { return [header, posters] }
    return [header, posters,
            .chips(id: "home-mix-retry", title: nil,
                   chips: [TVPageChip(id: "home-mix.retry", title: "Try Again".localized, systemImage: "arrow.clockwise")])]
  }

  private var status: TVPageStatus {
    guard cards.isEmpty else { return .content }
    if didFail {
      return .failed(message: "Check your connection and try again.".localized, retryTitle: "Try Again".localized)
    }
    return isWhole ? .message("No Results".localized) : .content
  }
#else
  @ViewBuilder
  private var content: some View {
    if !cards.isEmpty {
      MediaCardsListView(
        cards: cards,
        onLoadMoreContent: { card in
          guard card.id == cards.last?.id else { return }
          Task { await loadNext() }
        },
        navigationLinkProvider: { route(for: $0) },
        contextMenuProvider: { menu(for: $0) },
        pagination: pagination,
        onRetryPagination: { Task { await loadNext() } }
      )
    } else if didFail {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { Task { await loadNext() } })
    } else if isWhole {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack")
    } else {
      LoadingIndicatorView()
    }
  }

  private var pagination: PaginationState {
    if isLoading { return PaginationState(phase: .loading, loadedCount: cards.count) }
    if didFail { return PaginationState(phase: .failed, loadedCount: cards.count) }
    return isWhole ? PaginationState(phase: .complete, loadedCount: cards.count) : .idle
  }
#endif
}
