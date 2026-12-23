//
//  WatchlistView.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticLogging
import PiraticMetadata
import OSLog

/// Serials the user is following for new episodes — vertical poster grid.
/// Reads through `ContentStore`, so a warm cache paints instantly and a failed
/// refresh keeps the last known list instead of blanking the tab.
struct WatchlistView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @EnvironmentObject var authState: AuthState
  @Environment(\.appContext) var appContext
  @Environment(\.openURL) private var openURL
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @ObservedObject private var localFollows = LocalFollowStore.shared

  /// Pushed onto another tab's stack (`Route.watchlist`) rather than a tab of its own:
  /// no stack of its own then.
  var embedded = false

  /// iPhone and iPad: Settings behind the gear in the bar, the last item on the right as
  /// on every first-level page (Library, Home). Not when pushed: inner pages drop it.
  var settings: AnyView? = nil
  @State private var showsSettings = false

  @State private var cards: [MediaCard] = []
  @State private var isLoaded = false
  @State private var loadFailed = false
  @State private var loadError: Error?
  private let calendar = SubscriptionCalendar.shared

  var body: some View {
    if embedded {
      page
    } else {
      RouteStack(tab: .watchlist, zoom: true) { page }
    }
  }

  private var page: some View {
    @Bindable var errorHandler = errorHandler
    return content
        .pullToRefresh { await load(force: true) }
        // «Подписки» (was «Новые серии», renamed 2026-11-29) and how many — the same number as the tab's badge, so it is
        // clear where that comes from (Sasha, 2026-10-30).
        .platformNavigationTitle("Library_Subscriptions".localized)
#if !os(tvOS) && !os(visionOS)
        .navigationSubtitle(newEpisodesSubtitle)
#endif
        .background(Color.Piratic.background)
        // Every poster here is a subscription — a bookmark ribbon would sit on all of
        // them and mean nothing (Sasha, 2026-11-20).
        .environment(\.hidesMediaCardBookmarkSymbol, true)
        // Rows as tall as their own captions: no blank year/score line reserved under
        // posters that have only «N серий» or nothing (Sasha, 2026-12-17).
        .environment(\.mediaCardPadsCaption, false)
        .task {
          cardMenu.bind(errorHandler: errorHandler)
          await load()
        }
        .task { await cardMenu.refreshFolders() }
        // A follow, an unfollow or a fresher list fetched anywhere (the badge, Home):
        // repaint from it. The page used to load once per appearance and keep what it had.
        .onChange(of: WatchingListCache.shared.followedListRevision) { _, _ in
          Task { await load() }
        }
        .task(id: calendarKey) {
          await calendar.refresh(cards: cards, client: appContext.metadataService.catalogTitles)
        }
        .mediaCardNewFolderAlert(cardMenu)
        .handleError(state: $errorHandler.state)
#if os(iOS)
        // The system's soft scroll edge under the bar, not the hard opaque plate that
        // `.automatic` gave this inline-large page once posters went under it (Sasha,
        // 2026-12-17).
        .scrollEdgeEffectStyle(.soft, for: .top)
#endif
#if os(iOS) || os(visionOS)
        .toolbar {
          if settings != nil, !embedded {
            ToolbarItem(placement: .primaryAction) {
              Button {
                showsSettings = true
              } label: {
                Label("Settings", systemImage: "gear")
              }
            }
          }
        }
        .sheet(isPresented: $showsSettings) {
          settings
            .environment(\.isSettingsSheet, true)
        }
#endif
  }

  @ViewBuilder
  private var content: some View {
    if cards.isEmpty && !isLoaded {
      LoadingIndicatorView()
    } else if cards.isEmpty && loadFailed {
      UnavailableView(loadError: loadError) {
        Task { await load(force: true) }
      }
    } else if cards.isEmpty {
      UnavailableView(title: "No Results", systemImage: "text.append")
    } else {
      let coming = calendar.cards(following: cards, images: appContext.metadataService.images)
      MediaCardsListView(
        cards: cards,
        onLoadMoreContent: { _ in },
        navigationLinkProvider: { card in BookmarksRoutes.detailsById(card.id) },
        contextMenuProvider: { menuEntries(for: $0) },
        header: coming.isEmpty ? nil : { inset in AnyView(calendarRail(coming, inset: inset)) },
        headerBleeds: true
      )
    }
  }

  /// When the next episodes come out, above the posters; those then get a heading of their
  /// own, so they do not read as part of the calendar.
  private func calendarRail(_ coming: [MediaCard], inset: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
      MediaPosterShelf<Int>(
        title: "Library_Calendar".localized,
        cards: coming,
        navigationLinkProvider: { SubscriptionCalendar.route(for: $0) },
        contextMenuProvider: { card in
          guard ExternalTitle(itemID: card.itemID) != nil else {
            // The grid's own card: the same menu for the same series.
            return menuEntries(for: cards.first { $0.itemID == card.itemID } ?? card)
          }
          let route = SubscriptionCalendar.route(for: card)
          return MediaCardContextMenus.externalEntries(for: card,
                                                       menu: cardMenu,
                                                       onGoToTitle: { navigationState.push(route) },
                                                       openURL: { openURL($0) },
                                                       pushRoute: { navigationState.push($0) })
        }
      )
      SectionHeader(title: "Library_AllSubscriptions".localized, leadingInset: inset)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func menuEntries(for card: MediaCard) -> [MediaCardContextEntry] {
    MediaCardContextMenus.entries(
      for: card,
      surface: .shelf,
      menu: cardMenu,
      pushRoute: { navigationState.push($0) },
      openURL: { openURL($0) }
    )
  }

  /// The followed series, device-local ones included: a change asks for the new ones' dates.
  private var calendarKey: [Int] {
    cards.map(\.itemID) + localFollows.follows.map(\.itemID)
  }

  private func load(force: Bool = false) async {
    let store = appContext.contentStore
    await calendar.prepare(client: appContext.metadataService.catalogTitles)
    cards = store.cards(.watchlist)
    isLoaded = !cards.isEmpty
    loadFailed = false
    loadError = nil

    let willFetch = force || store.isStale(.watchlist)
    let service = appContext.contentService
    let fetch: @Sendable () async throws -> [RowItem] = {
      let items = try await WatchingListCache.shared.serials(subscribedOnly: true,
                                                            using: service,
                                                            force: force)
      return items.map { RowItem.card(Self.card(for: $0)) }
    }
    if force {
      await store.refresh(.watchlist, fetch: fetch)
    } else {
      await store.refreshIfStale(.watchlist, fetch: fetch)
    }

    cards = store.cards(.watchlist)
    isLoaded = true
    loadFailed = cards.isEmpty && store.lastError(.watchlist) != nil
    loadError = cards.isEmpty ? store.lastError(.watchlist) : nil
    if force {
      await calendar.refresh(cards: cards, client: appContext.metadataService.catalogTitles, force: true)
    }
    if willFetch, !cards.isEmpty, let error = store.lastError(.watchlist) {
      errorHandler.setError(error)
    }
  }

  /// Episodes still unwatched across the followed serials — the tab badge's number
  /// (`WatchingListCache.followedEpisodeTotal`); before the list is fetched this launch,
  /// what the covers from disk paint, summed.
  private var newEpisodesSubtitle: String {
    let total = Self.newEpisodesTotal(cached: WatchingListCache.shared.followedEpisodeTotal,
                                      cards: cards)
    return total > 0 ? String.localizedStringWithFormat("NewEpisodesCount".localized, total) : ""
  }

  nonisolated static func newEpisodesTotal(cached: Int?, cards: [MediaCard]) -> Int {
    cached ?? cards.compactMap(\.followedUnwatchedEpisodes).reduce(0, +)
  }

  nonisolated static func card(for item: WatchingItem) -> MediaCard {
    let left = item.unwatchedCount.flatMap { $0 > 0 ? $0 : nil }
    return MediaCard(id: item.id,
              posterURL: item.posters.medium,
              title: item.localizedTitle,
              subtitle: item.originalTitle,
              backdropURL: item.posters.wideURL ?? item.posters.big,
              isSeries: true,
              viewerState: ViewerState(isFollowing: true),
              unwatchedEpisodes: left,
              kinopoiskID: item.kinopoisk,
              originalTitle: item.originalTitle)
  }
}
