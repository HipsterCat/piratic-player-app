//
//  RouteDestination.swift
//  Piratic
//
//  Single destination registry for every tab's NavigationStack.
//

import SwiftUI
import KinoPubBackend
import PiraticKit
import PiraticMetadata
import PiraticUI

struct RouteDestination: View {
  let route: Route
  let linkProvider: NavigationLinkProvider
  /// Namespace for system zoom transitions sourced from cards / banners / cast.
  var transitionNamespace: Namespace.ID?

  @Environment(\.appContext) private var appContext
  @Environment(ErrorHandler.self) private var errorHandler
  @EnvironmentObject private var authState: AuthState
  @Environment(NavigationState.self) private var navigationState

  var body: some View {
    destination
      .modifier(ZoomDestinationModifier(route: route, namespace: transitionNamespace))
#if os(tvOS)
      // Product decision 2026-09-21 (Sasha): a pushed page owns the whole screen. The
      // tab bar stays with the tab root — no switching tabs from inside a stack, no bar
      // floating over a detail page fading in and out, and Menu pops instead of finding
      // the bar focused and quitting the app.
      //
      // One owner for the bar: where our zoom proxy runs, `TabBarSlide` hides it on push
      // and shows it on pop to the root. Hiding it here as well left SwiftUI's own record
      // at "hidden" after that pop (it never saw the bar come back), and SwiftUI re-applied
      // it on the next switch to this tab: the bar vanished from every tab after a title
      // and a popup in Catalog (Sasha, 2026-11-21; lldb: `_hideBarWithTransition` from a
      // SwiftUI update). `.hidden` stays for stacks without the proxy.
      .toolbar(TVNavigationZoom.isAvailable ? .automatic : .hidden, for: .tabBar)
      .tvNavigationZoom()
#endif
  }

  @ViewBuilder
  private var destination: some View {
    switch route {
    case .details(let item):
      detailsView(for: item.id, knownItem: item)
    case .detailsById(let id):
      detailsView(for: id)
    case .detailsFromBanner(let id, let artwork, let item):
      detailsView(for: id, knownItem: item, openingBackdropURLs: artwork, bannerItemID: id)
    case .history:
      HistoryView()
    case .bookmark(let bookmark):
      BookmarkView(model: BookmarkModel(bookmark: bookmark,
                                        itemsService: appContext.contentService,
                                        errorHandler: errorHandler))
      // Everything in a folder is bookmarked: the ribbon says nothing here.
      .environment(\.hidesMediaCardBookmarkSymbol, true)
    case .seasons(let seasons):
      SeasonsView(model: SeasonsModel(seasons: seasons, linkProvider: linkProvider))
    case .season(let season):
      SeasonView(model: SeasonModel(season: season, linkProvider: linkProvider))
    case .person(let person):
      PersonItemsView.make(person: person,
                           linkProvider: linkProvider,
                           context: appContext,
                           authState: authState,
                           errorHandler: errorHandler)
    case .collections:
      CollectionsView.make(context: appContext,
                           authState: authState,
                           errorHandler: errorHandler)
    case .collection(let collection):
      CollectionDetailView.make(collection: collection,
                                context: appContext,
                                errorHandler: errorHandler)
    case .shortcutItems(let shortcut, let contentType, let title):
      ShortcutItemsView.make(shortcut: shortcut,
                             contentType: contentType,
                             title: title,
                             context: appContext,
                             authState: authState,
                             errorHandler: errorHandler)
    case .filteredShelf(let filter, let title):
      FilteredShelfView.make(filter: filter,
                             title: title,
                             seed: HomeCatalog.shelfSeed(for: route, store: appContext.contentStore),
                             context: appContext,
                             authState: authState,
                             errorHandler: errorHandler)
    case .shortcutShelf(let shortcut, let filter, let title):
      FilteredShelfView.make(filter: filter,
                             shortcut: shortcut,
                             title: title,
                             seed: HomeCatalog.shelfSeed(for: route, store: appContext.contentStore),
                             context: appContext,
                             authState: authState,
                             errorHandler: errorHandler)
#if !os(tvOS)
    case .tmdbList(HomeCatalog.trailersPath, let title, _, _, _):
      TrailersListView(title: title, seed: HomeCatalog.guestListSeeds[HomeCatalog.trailersPath])
#endif
    case .tmdbList(let path, let title, let coming, let fromRow, let scoredBy):
      GuestListView(path: path, title: title, coming: coming, fromRow: fromRow, scoredBy: scoredBy,
                    seed: fromRow ? HomeCatalog.guestListSeeds[HomeCatalog.seedKey(path, scoredBy: scoredBy)] : nil)
    case .hub(let hub):
      CatalogHubView(hub: hub, isGuest: authState.userState != .authorized)
    case .serviceGenre(let genre):
      ServiceGenreView(genre: genre)
    case .homePlace(let place):
      HomePlaceView(place: place)
    case .guestCollections(let id):
      GuestCollectionsSubcategoryView(id: id)
    case .kinopubCatalog:
      FilterCatalogTabView(isPushed: true, catalog: LibraryCatalog(
        itemsService: appContext.contentService,
        authState: authState,
        errorHandler: errorHandler,
        savedFilterKey: "catalog.tab.filter"
      ))
    case .localBookmarks:
      LocalBookmarksView()
    case .watchlist:
      WatchlistView(embedded: true)
    case .calendar:
#if os(tvOS)
      // tvOS headers do not navigate; the rail is the whole list.
      EmptyView()
#else
      SubscriptionCalendarView()
#endif
    case .bookmarkFolders(let folders):
      BookmarkFoldersView(folders: folders)
    case .downloads:
      DownloadsView(embedded: true)
    case .downloadedSeries(let id):
      DownloadedSeriesPage(seriesID: id, center: appContext.downloadsCenter)
    case .continueWatching:
      ContinueWatchingListView.make(context: appContext,
                                    authState: authState,
                                    errorHandler: errorHandler)
    case .unfinished:
      UnfinishedListView.make(context: appContext,
                              authState: authState,
                              errorHandler: errorHandler)
    case .ratingsAndReviews(let payload):
#if os(tvOS)
      MediaItemReviewsTVPage(payload: payload)
#else
      MediaItemRatingsAndReviewsPage(payload: payload)
#endif
    case .episodeScores(let payload):
#if os(tvOS)
      // Nothing leads here on Apple TV: the grid is hundreds of stops for a remote.
      EmptyView()
#else
      EpisodeScoresPage(payload: payload)
#endif
    case .castAndCrew(let payload):
#if os(tvOS)
      // Navigating section headers are an iOS/macOS affordance; tvOS keeps the rail.
      EmptyView()
#else
      MediaItemCastAndCrewPage(payload: payload, linkProvider: linkProvider)
#endif
    case .awards(let payload):
#if os(tvOS)
      // tvOS headers do not navigate; its awards are the strip's cards and their popups.
      EmptyView()
#else
      MediaItemAwardsPage(payload: payload)
#endif
    case .titleVideos(let payload):
#if os(tvOS)
      // tvOS headers do not navigate; the rail is the whole list.
      EmptyView()
#else
      MediaItemVideosPage(payload: payload, linkProvider: linkProvider)
#endif
    case .titleLists(let payload):
#if os(tvOS)
      TitleListsTVPage(payload: payload)
#else
      TitleListsView(payload: payload)
#endif
    case .player, .trailerPlayer, .livePlayer:
#if os(iOS) || os(visionOS)
      // Presented over the app, never a page of a stack (`PresentedPlayerHost`).
      EmptyView()
#else
      if let play = route.playerRequest {
#if os(macOS)
        MacPlayerRouteGuard(item: play.item, mode: play.mode)
#else
        player(play.item, mode: play.mode, token: play.token)
#endif
      }
#endif
    }
  }

#if os(tvOS)
  @ViewBuilder
  private func player(_ item: any PlayableItem, mode: WatchMode, token: UUID) -> some View {
#if DEBUG
    if PlaybackSession.fixtureStandsIn {
      DetailFixturePlayer(item: item, mode: mode)
    } else {
      systemPlayer(token: token)
    }
#else
    systemPlayer(token: token)
#endif
  }

  private func systemPlayer(token: UUID) -> some View {
    ClaimedPlayer(token: token) { manager in
      TVFullScreenPlayerStage { PlayerView(manager: manager) }
    }
    .id(token)
  }
#endif

  /// A Кинопаб card opened with nobody signed in to Кинопаб and nothing of the title on
  /// hand: its page from TMDB, found by the worker (`SignedOutTitleRedirect`), as every
  /// title is for a guest — not a page that asks Кинопаб and draws «Сессия истекла · HTTP
  /// 401» over everything (Sasha, 2026-12-16).
  @ViewBuilder
  private func detailsView(for id: Int, knownItem: MediaItem? = nil,
                           openingBackdropURLs: [URL] = [],
                           bannerItemID: Int? = nil) -> some View {
    let known = knownItem
      ?? appContext.localProgressStore.snapshot(for: id)
      ?? ListedItemCache.shared.item(id: id)
    // The title is the page's identity: a path whose title is replaced in place (Handoff,
    // Spotlight or a link over an open title) kept the old page, its model included.
    Group {
      if id > 0, known == nil, !Self.kinopubAnswers(authState) {
        SignedOutTitleRedirect(kinopubID: id) { (resolved: SignedOutResolvedTitle?) in
          kinopubOrExternalDetails(for: resolved?.itemID ?? id, knownItem: resolved?.item,
                                   openingBackdropURLs: openingBackdropURLs, bannerItemID: bannerItemID)
        }
      } else {
        kinopubOrExternalDetails(for: id, knownItem: known,
                                 openingBackdropURLs: openingBackdropURLs, bannerItemID: bannerItemID)
      }
    }
    .id(id)
  }

  private func kinopubOrExternalDetails(for id: Int, knownItem: MediaItem?,
                                        openingBackdropURLs: [URL],
                                        bannerItemID: Int?) -> some View {
    MediaItemView(openingBackdropURLs: openingBackdropURLs, bannerItemID: bannerItemID,
                  model: titleModel(for: id, knownItem: knownItem))
  }

  /// One model per title on a section's stack, kept while it is on the stack: a section
  /// left and come back to rebuilds the page around the same model, loaded and
  /// scrolled where it was (Sasha, 2026-10-31).
  private func titleModel(for id: Int, knownItem: MediaItem?) -> MediaItemModel {
    MediaItemModelCache.shared.model(tab: navigationState.selectedTab, itemID: id) {
      // Opened by id (Home, search, bookmarks, Go to Title): the fullest copy of the
      // title this session already has paints the page while the details load — the
      // last details payload, else the listing the card was drawn from, else what
      // «Календарь» knows of a followed series or search found, with the card it was opened
      // from, wherever that was (`ShownCards`).
      let known = knownItem ?? openingCopy(for: id)
      let model = MediaItemModel(mediaItemId: id,
                                 knownItem: known.map(WatchingListCache.shared.reconciled),
                                 itemsService: appContext.contentService,
                                 downloadManager: appContext.downloadManager,
                                 linkProvider: linkProvider,
                                 errorHandler: errorHandler)
      model.isKinopubSignedIn = { [weak authState] in authState.map(Self.kinopubAnswers) ?? false }
      model.reopenFromMemory()
      return model
    }
  }

  /// The first frame of a page nobody has a full copy for. **The one place every entrance
  /// goes through**: a row, a list or a page that opens a title by its id needs nothing of
  /// its own, its card was noted when it was drawn.
  private func openingCopy(for id: Int) -> MediaItem? {
    let row = SubscriptionCalendar.shared.standIn(for: id)
      ?? SearchTabs.shared.standIn(for: id, images: appContext.metadataService.images)
    guard let card = MediaItemModel.cardStandIn(for: id, contentStore: appContext.contentStore) else { return row }
    return row.map { MediaItemModel.laid($0, over: card) } ?? card
  }

  /// Someone is signed in to Кинопаб — or the detail fixture's stand-in Кинопаб answers
  /// (`DetailFixture.context`): its pages are a signed-in account's on a local API, with
  /// no session to sign in with. Without this the UI tests drew a guest's page — no
  /// details call, so no actors' or director's group in Similar and no watched mark after
  /// the stand-in player.
  @MainActor
  private static func kinopubAnswers(_ authState: AuthState) -> Bool {
#if DEBUG
    if DetailFixture.isActive { return true }
#endif
    return authState.userState == .authorized
  }
}

/// Applies `navigationTransition(.zoom)` when a matched source namespace is present.
#if os(tvOS)
/// **The player goes up over the whole app, not inside the tab.** Its route is still a
/// page of the tab's stack — every Play, Up Next, *Go to Title*, Picture in Picture's
/// return and `removePlayerRoutes` keep working on the path — but the page is only a
/// black stage: the player itself is a full-screen cover over it, as the TV app, Plozz
/// and Rivulet present theirs.
///
/// Laid out inside the tab, the player sat in the content area of the sidebar style's
/// `TabView` (Settings › Navigation › sidebar): 83 pt short of the top, under SwiftUI's
/// own sidebar, which shares the page's focus tree. AVKit took itself for an inline
/// player there (`_AVFocusContainerView`: «not full screen, playback is non-interactive»)
/// and left the remote's Left to the app, and SwiftUI's sidebar took it as a move to
/// its edge: it slid out over the film and took focus instead of skipping back (Sasha,
/// 2026-12-21; lldb: `FloatingNavigationSplitView` setting its focus state). A focus
/// veto on the player's container never ran — the sidebar moves focus by request, not
/// by heading. Presented, nothing of the tab lies beside the player.
///
/// Leaving: Menu (`TVVideoPlayer`'s `onMenuPress` → `dismiss`) closes the cover, and the
/// stage leaves the stack with it, without a slide of its own — the page Play was pressed
/// on is under the closing player.
struct TVFullScreenPlayerStage<Player: View>: View {
  @ViewBuilder let player: () -> Player
  @Environment(\.dismiss) private var dismiss
  @State private var isPresented = true

  var body: some View {
    Color.black
      .ignoresSafeArea()
      .fullScreenCover(isPresented: Binding(
        get: { isPresented },
        set: { presented in
          isPresented = presented
          guard !presented else { return }
          var transaction = Transaction()
          transaction.disablesAnimations = true
          withTransaction(transaction) { dismiss() }
        }
      )) {
        player()
      }
  }
}
#endif

private struct ZoomDestinationModifier: ViewModifier {
  let route: Route
  let namespace: Namespace.ID?
#if os(iOS) || os(visionOS)
  /// Decided once, as the page is pushed: the card it grows from — the pressed one when
  /// the title is on two shelves. With none on screen, a plain push (`ZoomSourceRegistry`).
  @State private var sourceID: String?

  init(route: Route, namespace: Namespace.ID?) {
    self.route = route
    self.namespace = namespace
    if case .detailsFromBanner = route {
      _sourceID = State(initialValue: HeroFlight.shared.zoomSourceID)
    } else {
      _sourceID = State(initialValue: route.zoomSourceID.flatMap(ZoomSourceRegistry.source(for:)))
    }
  }
#endif

  func body(content: Content) -> some View {
    // Not tvOS: the zoom has no effect there (Apple's docs), and a preferred transition
    // on the pushed page would stand in front of `TVNavigationZoom`.
#if os(iOS) || os(visionOS)
    if let namespace, let sourceID {
      content.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
    } else {
      content
    }
#else
    content
#endif
  }
}

#if os(macOS)
/// Safety net, not the fix: the player is never supposed to reach the main stack on
/// macOS — every Play entry point either uses `PlayerLink` or routes through
/// `NavigationState.push`, both of which open the dedicated window directly (see
/// `ROADMAP.md`, "macOS presentation"). If a
/// `.player` / `.trailerPlayer` route still lands here, open the window and pop this
/// destination instead of showing the player inline next to the sidebar.
private struct MacPlayerRouteGuard: View {
  let item: any PlayableItem
  let mode: WatchMode

  @Environment(\.openWindow) private var openWindow
  @Environment(\.dismiss) private var dismiss
  @Environment(NavigationState.self) private var navigationState

  var body: some View {
    Color.clear
      .onAppear {
        assertionFailure("'.player'/'.trailerPlayer' reached the main stack on macOS — route through PlayerLink instead")
        PlaybackWindowState.shared.show(item: item, mode: mode, from: navigationState)
        openWindow(id: PlaybackWindowState.windowID)
        dismiss()
      }
  }
}
#endif

extension Route {
  /// Stable zoom source id shared with `matchedTransitionSource` on cards.
  var zoomSourceID: String? {
    switch self {
    case .details(let item):
      return "media-\(item.id)"
    case .detailsById(let id):
      return "media-\(id)"
    case .detailsFromBanner:
      // Grows out of the banner, not a card — see `Route.detailsFromBanner`.
      return nil
    case .person(let person):
      return "person-\(person.id)"
    case .ratingsAndReviews(let payload):
      // The viewers' and critics' cards zoom into their tab; the section's title has no
      // card to grow out of.
      return payload.tab == .all ? nil : RatingsAndReviews.zoomSourceID(item: payload.item.id, tab: payload.tab)
    default:
      return nil
    }
  }
}

/// The title pages' models, one per title on each section's stack. Kept while the title
/// is on that stack; let go when it is popped (`NavigationState` tells it).
@MainActor
final class MediaItemModelCache {
  static let shared = MediaItemModelCache()

  private var models: [String: MediaItemModel] = [:]

  func model(tab: NavigationTabs, itemID: Int, make: () -> MediaItemModel) -> MediaItemModel {
    let key = Self.key(tab, itemID)
    if let model = models[key] { return model }
    let model = make()
    models[key] = model
    return model
  }

  /// Lets go of the titles no longer on `tab`'s stack.
  nonisolated static func itemIDs(in routes: [Route]) -> Set<Int> {
    Set(routes.compactMap { route -> Int? in
      switch route {
      case .details(let item): item.id
      case .detailsById(let id), .detailsFromBanner(let id, _, _): id
      default: nil
      }
    })
  }

  func keep(only ids: Set<Int>, on tab: NavigationTabs) {
    // A narrowed row (Подборки › Trakt) shares its page's stack, so its titles too.
    let prefix = "\(tab.stackTab)#"
    for key in models.keys where key.hasPrefix(prefix) {
      if let id = Int(key.dropFirst(prefix.count)), !ids.contains(id) {
        models[key]?.remember()
        models[key]?.cancelPageLoads()
        models[key] = nil
      }
    }
  }

  var count: Int { models.count }

  private static func key(_ tab: NavigationTabs, _ id: Int) -> String { "\(tab.stackTab)#\(id)" }
}

/// The TMDB title a Кинопаб card stands for, for its page while signed out. Outside the
/// generic view: nested in it, the closure's parameter type hung on `Content` and nothing
/// could be inferred.
struct SignedOutResolvedTitle {
  let itemID: Int
  let item: MediaItem
}

/// A Кинопаб card's page while nobody is signed in to Кинопаб: the worker names its TMDB
/// title (`/v1/title?any=kinopub:`), and the page opens as any guest title page does,
/// from TMDB, with «Где смотреть» and the offer to connect a source. With no answer (the
/// worker does not know the card) the Кинопаб page opens as before.
struct SignedOutTitleRedirect<Content: View>: View {
  typealias Resolved = SignedOutResolvedTitle

  let kinopubID: Int
  let content: (Resolved?) -> Content

  init(kinopubID: Int, @ViewBuilder content: @escaping (SignedOutResolvedTitle?) -> Content) {
    self.kinopubID = kinopubID
    self.content = content
  }

  @State private var resolved: Resolved?
  @State private var answered = false

  var body: some View {
    Group {
      if answered {
        content(resolved)
      } else {
        waiting
      }
    }
    .task(id: kinopubID) {
      guard !answered else { return }
      resolved = await Self.resolve(kinopubID)
      answered = true
    }
  }

  /// The pressed card's name on its poster's colours, not an empty page.
  @ViewBuilder
  private var waiting: some View {
#if os(tvOS)
    LoadingIndicatorView(delay: .milliseconds(700))
#else
    if let card = ShownCards.shared.card(for: kinopubID), TitlePageBackdropPreference.isBlurred {
      let poster = URL(string: card.coverURL)
      ZStack {
        MediaItemBlurredBackdrop(urls: [poster].compactMap(\.self), placeholder: poster)
          .ignoresSafeArea()
        Text(card.title)
          .font(TypeScale.heroTitle)
          .foregroundStyle(.white)
          .multilineTextAlignment(.center)
          .padding()
      }
    } else {
      LoadingIndicatorView(delay: .milliseconds(700))
    }
#endif
  }

  @MainActor
  static func resolve(_ kinopubID: Int) async -> Resolved? {
    let metadata = AppContext.shared.metadataService
    guard let lookup = metadata.catalogTitles,
          let title = await lookup.byKinopub(kinopubID),
          let key = title.ids["tmdb"] else { return nil }
    let parts = key.split(separator: "/")
    guard parts.count == 2, let tmdbID = Int(parts[1]), tmdbID > 0 else { return nil }
    let external = ExternalTitle(tmdbID: tmdbID, isSeries: parts[0] == "tv")
    let names = [title.title?.ru, title.title?.original].compactMap { $0 }
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    let name = names.first ?? ""
    let poster = metadata.images.url(.poster, kinopubID: kinopubID, imdb: nil, width: 500)?.absoluteString
    let scores = ExternalTitle.CardScores(
      imdb: title.ids["imdb"].flatMap { Int($0.dropFirst(2)) },
      imdbRating: title.ratings["imdb"]?.value, imdbVotes: title.ratings["imdb"]?.votes,
      kinopoisk: title.ids["kinopoisk"].flatMap(Int.init),
      kinopoiskRating: title.ratings["kinopoisk"]?.value, kinopoiskVotes: title.ratings["kinopoisk"]?.votes)
    let item = external.item(title: name, originalTitle: title.title?.original, year: title.year,
                             posterURL: poster, imdb: title.ids["imdb"], scores: scores)
    return Resolved(itemID: external.itemID, item: item)
  }
}
