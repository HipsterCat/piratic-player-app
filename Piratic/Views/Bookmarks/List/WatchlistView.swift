//
//  WatchlistView.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticMedia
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
  @ObservedObject private var topicFollows = TopicFollowStore.shared

  /// Pushed onto another tab's stack (`Route.watchlist`) rather than a tab of its own:
  /// no stack of its own then.
  var embedded = false

  /// iPhone and iPad: Settings behind the gear in the bar, the last item on the right as
  /// on every first-level page (Library, Home). Not when pushed: inner pages drop it.
  var settings: AnyView? = nil
  @State private var showsSettings = false

  /// The list as `load` last read it; nil until then.
  @State private var loadedCards: [MediaCard]?
  @State private var isLoaded = false
  @State private var loadFailed = false
  @State private var loadError: Error?
  private let calendar = SubscriptionCalendar.shared

  /// The kept list from the page's first pass: waiting for `load` opened it empty, with the
  /// covers coming a moment later (Sasha, 2026-12-25: «моргает»).
  private var cards: [MediaCard] {
    isSignedOut ? KinoPubKeptLibrary.shared.unplacedFollows
      : loadedCards ?? appContext.contentStore.cards(.watchlist)
  }

  /// Without Кинопаб the page lists the series followed on the device: nothing to fetch.
  private var isSignedOut: Bool { authState.phase == .signedOut }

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
        .task(id: isSignedOut) {
          cardMenu.bind(errorHandler: errorHandler)
          await load()
        }
        .task { await cardMenu.refreshFolders() }
        .onReceive(NotificationCenter.default.publisher(for: .titlesNamedLate)) { _ in
          if loadedCards != nil { loadedCards = appContext.contentStore.cards(.watchlist) }
        }
        // A follow, an unfollow or a fresher list fetched anywhere (the badge, Home):
        // repaint from it. The page used to load once per appearance and keep what it had.
        .onChange(of: WatchingListCache.shared.followedListRevision) { _, _ in
          Task { await load() }
        }
        .task(id: calendarKey) {
          await calendar.refresh(cards: cards, client: appContext.metadataService.catalogTitles)
          if isLoaded, !loadFailed, !isSignedOut { calendar.confirmFollows(listed: cards, service: appContext.contentService) }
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
            SettingsGearToolbarItem(label: "Settings".localized) { showsSettings = true }
          }
        }
        .settingsSheet(isPresented: $showsSettings) { settings }
#endif
  }

  @ViewBuilder
  private var content: some View {
    // Everything watched leaves the list empty, and the calendar is still there to read.
    let shown = calendar.followedCards(cards, images: appContext.metadataService.images)
    let coming = calendar.cards(following: cards, images: appContext.metadataService.images)
#if os(tvOS)
    // Followed on the other devices; Apple TV has no pages for them to open.
    let topics: [TopicFollow] = []
#else
    let topics = topicFollows.follows
#endif
    if shown.isEmpty && !isLoaded {
      LoadingIndicatorView()
        .pageStateScrollRoot()
    } else if shown.isEmpty && loadFailed {
      UnavailableView(loadError: loadError) {
        Task { await load(force: true) }
      }
      .pageStateScrollRoot()
    } else if shown.isEmpty, coming.isEmpty, topics.isEmpty {
      UnavailableView(title: "Library_EmptySubscriptions", systemImage: "bell",
                      message: "Library_EmptySubscriptionsMessage".localized,
                      takesFocus: true)
        .pageStateScrollRoot()
    } else {
      MediaCardsListView(
        cards: shown,
        onLoadMoreContent: { _ in },
        navigationLinkProvider: { SubscriptionCalendar.route(for: $0) },
        contextMenuProvider: { card in
          SubscriptionCalendar.menuEntries(for: card, following: cards, menu: cardMenu,
                                           pushRoute: { navigationState.push($0) },
                                           openURL: { openURL($0) })
        },
        footer: coming.isEmpty && topics.isEmpty ? nil : AnyView(rails(coming, topics))
      )
    }
  }

  /// Under the followed series: the calendar, then the followed people and studios.
  private func rails(_ coming: [MediaCard], _ topics: [TopicFollow]) -> some View {
    VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
      if !coming.isEmpty { calendarRail(coming) }
#if !os(tvOS)
      if !topics.isEmpty { FollowedTopicsRails(topics: topics) }
#endif
    }
  }

  /// When the next episodes come out: a section under the posters. The followed series come
  /// first, straight under the page's title (Sasha, 2026-12-23).
  private func calendarRail(_ coming: [MediaCard]) -> some View {
    MediaPosterShelf<Int>(
      title: "Library_Calendar".localized,
      cards: coming,
      destination: Route.calendar,
      navigationLinkProvider: { SubscriptionCalendar.route(for: $0) },
      contextMenuProvider: { card in
        SubscriptionCalendar.menuEntries(for: card, following: cards, menu: cardMenu,
                                         pushRoute: { navigationState.push($0) },
                                         openURL: { openURL($0) })
      }
    )
  }

  /// The followed series, device-local ones included: a change asks for the new ones' dates.
  private var calendarKey: [Int] {
    cards.map(\.itemID) + localFollows.follows.map(\.itemID)
      + FollowedSeriesStore.shared.followed.map(\.itemID).sorted() + [isLoaded ? 1 : 0]
  }

  private func load(force: Bool = false) async {
    guard !isSignedOut else {
      await calendar.prepare(client: appContext.metadataService.catalogTitles)
      // Another account's list must not come back with the next sign-in.
      loadedCards = nil
      loadFailed = false
      loadError = nil
      isLoaded = true
      calendar.following = cards
      if force {
        await calendar.refresh(cards: cards, client: appContext.metadataService.catalogTitles, force: true)
      }
      return
    }
    let store = appContext.contentStore
    loadedCards = store.cards(.watchlist)
    // A later pass over a list that is loaded and empty keeps saying so; after a failure
    // the page waits again.
    isLoaded = !cards.isEmpty || (isLoaded && !loadFailed)
    loadFailed = false
    loadError = nil
    // Read at launch already; here for a page opened before that.
    await calendar.prepare(client: appContext.metadataService.catalogTitles)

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

    loadedCards = store.cards(.watchlist)
    isLoaded = true
    loadFailed = cards.isEmpty && store.lastError(.watchlist) != nil
    loadError = cards.isEmpty ? store.lastError(.watchlist) : nil
    // The calendar's own page follows, down to the last series unfollowed.
    if !loadFailed { calendar.following = cards }
    if force {
      await calendar.refresh(cards: cards, client: appContext.metadataService.catalogTitles, force: true)
    }
    if willFetch, !cards.isEmpty || !calendar.localUnwatched.isEmpty, let error = store.lastError(.watchlist) {
      errorHandler.setError(error)
    }
  }

  /// Episodes still unwatched across the followed serials — the tab badge's number
  /// (`WatchingListCache.followedEpisodeTotal`); before the list is fetched this launch,
  /// what the covers from disk paint, summed. The series Кинопаб lacks on top, as the badge.
  private var newEpisodesSubtitle: String {
    let total = Self.newEpisodesTotal(cached: isSignedOut ? nil : WatchingListCache.shared.followedEpisodeTotal,
                                      cards: cards) + calendar.localUnwatchedTotal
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
