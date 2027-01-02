import FeatureLiveTVCore
import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticLogging
import PiraticMedia
import PiraticMetadata

/// A Home-style section's stack: Home, Movies, Series and the kind pages — `MainView` as
/// the root of the tab's `RouteStack`.
///
/// The stack is here, not in `MainView`: the page observes its catalog, which updates
/// many times while a launch fills the rows (cache, then each shelf, then artwork), and
/// a stack built in the page's body was rebuilt on every one of them — on a guest
/// launch, twice within 2 ms. Two rebuilds in one frame is what SwiftUI warns about as
/// `Update NavigationAuthority bound path tried to update multiple times per frame` and
/// `Update NavigationRequestObserver …` (Sasha's Mac, 2026-12-07). This view reads
/// nothing the catalog changes, so the stack is evaluated with the section and the page
/// re-renders inside it alone.
struct MainStack: View {
  private let tab: NavigationTabs
  private let catalog: () -> HomeCatalog
  private let settings: AnyView?
#if os(iOS) || os(visionOS)
  /// Pushed from iPhone's More list rather than a tab's root. Read here, outside the
  /// page's own stack: inside it the page is always that stack's root.
  @Environment(\.isPresented) private var isPushed
#endif

  init(tab: NavigationTabs = .home,
       catalog: @autoclosure @escaping () -> HomeCatalog,
       settings: AnyView? = nil) {
    self.tab = tab
    self.catalog = catalog
    self.settings = settings
  }

  var body: some View {
    RouteStack(tab: tab, zoom: true) {
#if os(iOS) || os(visionOS)
      MainView(tab: tab, catalog: catalog(), settings: settings, isPushed: isPushed)
#else
      MainView(tab: tab, catalog: catalog(), settings: settings)
#endif
    }
  }
}

/// How long the app was away before coming back to the front. A glance at another app
/// (Cmd-Tab and back, Control Center) asked kino.pub for the three watching lists and the
/// bookmarks again whenever the row was past its minute — on the Mac that was every
/// couple of minutes of work in other apps (Pulse log, 2026-12-13). Finishing an episode on
/// another device takes longer than `recheckAfter`, so the row still catches it.
@MainActor
enum AppAbsence {
  static let recheckAfter: TimeInterval = 90
  private static var leftAt: Date?

  static func left(at date: Date = Date()) {
    guard leftAt == nil else { return }
    leftAt = date
    lastAnswer = nil
  }

  /// True on first activation and after `recheckAfter` away; clears the mark either way.
  /// Several windows each ask once per return: the first answer is kept for a moment.
  static func returnedAfterLongAbsence(now: Date = Date()) -> Bool {
    if let answer = lastAnswer, now.timeIntervalSince(answer.at) < 2 { return answer.value }
    let value = leftAt.map { now.timeIntervalSince($0) >= recheckAfter } ?? true
    leftAt = nil
    lastAnswer = (now, value)
    return value
  }
  private static var lastAnswer: (at: Date, value: Bool)?
}

/// A genre's page (`ServiceGenre`): the shelves of Movies and Series, without their hero.
/// Drawn inside the stack that opened it.
struct ServiceGenreView: View {
  let genre: ServiceGenre
  @Environment(\.appContext) private var appContext
  @EnvironmentObject private var authState: AuthState
  @Environment(ErrorHandler.self) private var errorHandler

  var body: some View {
    MainView(tab: .genres,
             catalog: HomeCatalog(itemsService: appContext.contentService,
                                  authState: authState,
                                  errorHandler: errorHandler,
                                  contentType: genre.contentType,
                                  listPage: .init(title: genre.title, lists: genre.lists())),
             isPushed: true)
  }
}

struct MainView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @EnvironmentObject var authState: AuthState
  @Environment(\.appContext) var appContext
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase

  private let tab: NavigationTabs
  private let streamingService: StreamingService?
#if os(tvOS)
  @ObservedObject private var streamingFollows = TopicFollowStore.shared
#endif
  @State private var catalogStorage: LazyModel<HomeCatalog>
  private var catalog: HomeCatalog { catalogStorage.value }
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  /// The guest banner's «Смотреть»: «Где смотреть» over Home (`openGuestTitle`).
  @StateObject private var guestWhereToWatch = GuestWhereToWatch()
  @ObservedObject private var sectionStore = SectionVisibilityStore.shared
  @AppStorage(FeatureFlag.homeBanner.defaultsKey) private var homeBannerEnabled = true
  /// Settings › Diagnostics: off stops a banner trailer that is playing, at once.
  @AppStorage(FeatureFlag.homeHeroTrailer.defaultsKey) private var homeHeroTrailerEnabled = true
  /// «Позже» on Home's connect card (`SourceConnectCard`): put away for good.
  @AppStorage(SourceConnection.cardDismissedKey) private var sourceConnectDismissed = false
#if os(tvOS)
  @AppStorage(TVNavigationStyle.storageKey) private var tvNavigationStyleRaw = TVNavigationStyle.tabBar.rawValue
#endif

  /// Home without any source connected (Sasha, 2026-12-03): the page shows TMDB's lists
  /// and offers kino.pub above them until it is connected or put away.
  private var showsSourceConnect: Bool {
    tab == .home && !isPushed && catalog.isGuest && authState.userState != .authorized
      && !sourceConnectDismissed && !heroOffersConnect
  }

  /// The hero is up as the carousel, whose second button is the connect offer. The
  /// contained banner (carousel off) has no such button, so the card stays then. Its
  /// skeleton counts: it draws the same button, and a card shown only while the page
  /// loads pushed the shelves down and then took itself away (Sasha, 2026-12-04).
  private var heroOffersConnect: Bool {
    catalog.supportsHeroBanner && homeBannerEnabled && FeatureFlags.homeHeroCarouselEnabled
      && (!catalog.bannerCards.isEmpty || !catalog.hasFetched)
  }

  /// No connect offer on the banner any more: a guest's banner is «Смотреть» with the
  /// magnifying glass and Bookmarks, as a signed-in one is Play and Bookmarks; sources
  /// are connected from the «Смотреть» sheet (Sasha, 2026-12-14). The card above the
  /// rows stays only for a page with no hero.
  private var heroConnect: (label: String, action: () -> Void)? { nil }

  /// The hero's Bookmarks: kino.pub's folders, or for a TMDB title the device's own
  /// «Закладки» (`LocalBookmarkStore`), the circle the title page has.
  private var heroBookmarks: ((MediaCard) -> [MediaCardContextEntry])? {
    { card in
      if ExternalTitle(itemID: card.id) != nil {
        return MediaCardContextMenus.externalEntries(for: card, menu: cardMenu,
                                                     onGoToTitle: { _ = openGuestTitle(card) },
                                                     openURL: { openURL($0) })
          .flatMap(\.flattened)
          .filter { $0.id == MediaCardContextEntry.quickBookmarkID }
      }
      return menuEntries(for: card, surface: .banner, isContinueWatching: false, isHeroButton: true)
        .flatMap(\.flattened)
        .filter { $0.id == MediaCardContextMenus.bookmarksMenuID || $0.id == MediaCardContextEntry.quickBookmarkID }
    }
  }

  /// A guest hero's click and Details: the TMDB title's page. Its «Смотреть» opens the
  /// «Где смотреть» sheet right over Home, no page pushed under it (Sasha, 2026-12-16:
  /// «надо сразу шит открывать … с кнопки плей на баннере»).
  private func openGuestTitle(_ card: MediaCard, showingSources: Bool = false) -> Bool {
    guard let item = catalog.guestItem(for: card.id) else { return false }
    if showingSources, let external = ExternalTitle(itemID: item.id) {
      guestWhereToWatch.open(item: item, external: external, metadata: appContext.metadataService)
      return true
    }
    navigationState.push(Route.details(item))
    return true
  }

  /// A card menu's «Перейти к …», and a tap on its preview: the page the card's own press opens.
  /// Not every title on Home is among the guest items (Декстер in «Новые серии», 2026-12-30:
  /// the row did nothing).
  private func goToGuestTitle(_ card: MediaCard) {
    if !openGuestTitle(card) { navigationState.push(Route.detailsById(card.id)) }
  }

  /// kino.pub's row in the banner's «Где смотреть»: its page signed in, the sign-in otherwise.
  private func openKinoPubFromHome(_ id: Int) {
    if authState.userState == .authorized {
      navigationState.push(Route.detailsById(id))
    } else {
      SourceConnection.shared.connectKinoPub()
    }
  }
  /// The hero's title on screen, kept here so back from a pushed page it is the same one.
  @State private var heroIndex = 0
#if os(tvOS)
  /// A broadcast picked in the feed before it has begun.
  @State private var comingBroadcast: TVBroadcast?
#endif
  @State private var heroPendingPlayID: Int?
  @State private var heldHero: HomeHero?
  /// Whether the hero's picture is under the bar, for the Mac's toolbar title.
  @State private var heroPhase = HomeHeroPhase()
  /// Pushed, not a tab's root: iPhone's More list pushes Movies and the rest
  /// (`MainStack` reads it).
  private let isPushed: Bool
  /// How deep its stack was with this page on top.
  @State private var pushedDepth = Int.max
  /// The Settings sheet the hero's gear opens on iPhone, as Library's gear does.
  private let settings: AnyView?
  @State private var showsSettings = false

  /// Watch Now, Movies, or Series — same `MediaRowsView` stack of SwiftUI
  /// `Section(title) { rail }` shelves. On tvOS the rail is a TVUIKit representable;
  /// iOS/macOS keep SwiftUI cards. The catalog's `contentType` is what differs:
  /// `nil` is Watch Now (Continue Watching plus the configured shelves);
  /// `.movie` / `.serial` are the typed shelves.
  init(tab: NavigationTabs = .home,
       catalog: @autoclosure @escaping () -> HomeCatalog,
       settings: AnyView? = nil,
       isPushed: Bool = false,
       streamingService: StreamingService? = nil) {
    self.tab = tab
    self.settings = settings
    self.isPushed = isPushed
    self.streamingService = streamingService
    _catalogStorage = State(wrappedValue: LazyModel(catalog))
  }

  private var title: LocalizedStringKey {
    if let page = catalog.listPage { return LocalizedStringKey(page.title) }
    // The page's own name, not that of the section it is pushed in.
    if let service = catalog.service { return LocalizedStringKey(service.title) }
    switch tab {
    case .movies: return "Movies"
    case .series: return "Series"
    case .shelf(let shelf): return LocalizedStringKey(shelf.title)
    case .service(let service): return LocalizedStringKey(service.title)
    default: return "Home"
    }
  }

  /// Window › keeps the page's name even while the hero hides the visible toolbar title.
  private var windowTitle: String {
    if let page = catalog.listPage { return page.title }
    if let service = catalog.service { return service.title }
    switch tab {
    case .movies: return "Movies".localized
    case .series: return "Series".localized
    case .shelf(let shelf): return shelf.title
    case .service(let service): return service.title
    default: return "Home".localized
    }
  }

  var body: some View {
    let _ = PerfCounters.bump("home.body")
    @Bindable var errorHandler = errorHandler
    // No page-level material and no `backgroundExtensionEffect` on any platform.
    //
    // That modifier duplicates the view into *mirrored, blurred copies* laid into
    // whatever safe area is free. It exists for the detail column of a
    // `NavigationSplitView`, so artwork can bleed under an overlaying sidebar or
    // inspector. This app has no split view at all, and our sidebars are meant to
    // displace content, not float over it — so there is nothing for the copies to
    // sit behind. What it produced instead was mirrored rows smeared into the
    // navigation and tab bars, and, on a failed or empty load, a mirrored copy of
    // the error placeholder. The native Apple TV app does not do this.
    //
    // The navigation bar is likewise left to the system: on 26 it is already
    // Liquid Glass with the scroll-edge effect.
    titledRows
      .environment(\.scrollMemory, catalog.scrollMemory)
      // Anime / Cartoons / Documentaries pages: every cover would say the page's own
      // kind, so the caption names the next genre (`CatalogKind.redundantCaptionGenreID`).
      .environment(\.catalogCaptionOmittedGenreIDs,
                   catalog.kind?.redundantCaptionGenreID.map { [$0] } ?? [])
      // The banner's trailer (`HomeHeroTrailer`): the carousel reads it from the
      // environment (tvOS's UIKit hero too, Sasha 2026-12-17), the bar's speaker
      // reads it in its own modifier.
      .environment(\.heroVideo, homeTrailer)
      .environment(\.showsWiderPhoneHero, FeatureFlags.phoneHeroWiderPicture)
      .environment(\.railVideo, rowTrailer)
      .environment(\.railVideoIsActive, isFront)
#if !os(tvOS)
      .modifier(HomeHeroTrailerToolbar(source: homeTrailer, phase: heroPhase))
#endif
#if os(iOS) || os(visionOS)
      .modifier(HeroNavigationChrome(isActive: showsHeroChrome,
                                     isPushedOverHero: isPushed && (rowsHero != nil || catalog.service != nil)))
#endif
#if os(macOS)
      .macToolbarSearch()
#endif
      .handleError(state: $errorHandler.state)
      .modifier(GuestWhereToWatchPresenter(model: guestWhereToWatch,
                                           kinoPubConnected: authState.userState == .authorized,
                                           openKinoPub: openKinoPubFromHome,
                                           metadata: appContext.metadataService))
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await catalog.fetch()
#if DEBUG
        // `-PIRATICDemoErrorToast "<text>"`: raise the error toast over a loaded Home
        // for screenshots (with `-PIRATICStatusToastSeconds 60` to keep it up).
        if let demo = UserDefaults.standard.string(forKey: "PIRATICDemoErrorToast") {
          errorHandler.setMessage(demo)
        }
        // `-PIRATICDemoHudToast "<text>"`: a confirmation over a loaded Home, held the same way.
        if let demo = UserDefaults.standard.string(forKey: "PIRATICDemoHudToast") {
          cardMenu.hudToast = HudToast(systemImage: "bookmark.fill", title: demo)
        }
#endif
      }
      .onAppear {
        if isPushed { pushedDepth = navigationState[path: navigationState.selectedTab].count }
        catalog.repaintFromLocalProgress()
        // Back from a pushed page (the «Продолжить» list, a detail page): `.task` does not
        // run again, so a row older than its minute is asked for here.
        if catalog.includesContinueWatching {
          Task { await catalog.refreshContinueWatching(onlyIfStale: true) }
        }
        // A shelf or the hero that failed on the last fetch is asked again; `.task`
        // does not re-run, and a hole should not wait for pull-to-refresh.
        if catalog.hasFailedLoads {
          Task { await catalog.fetch() }
        }
        flushWatchMarks()
      }
      .onChange(of: scenePhase) { _, phase in
        if phase == .background { AppAbsence.left() }
        guard phase == .active else { return }
        returnedToForeground()
      }
#if os(macOS)
      // A Mac window stays `.active` while another app is in front, so switching back
      // never moved `scenePhase`: a title finished on the iPhone kept its card (Sasha,
      // 2026-12-09). The app coming forward is the Mac's foreground.
      // Only the row's refresh: Cmd-Tab is frequent, and nothing local changed meanwhile,
      // so no repaint of every mounted page.
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
        AppAbsence.left()
      }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        guard catalog.includesContinueWatching, AppAbsence.returnedAfterLongAbsence() else { return }
        Task {
          await catalog.refreshContinueWatching(onlyIfStale: true)
          await catalog.refreshOutdatedBanner()
        }
      }
#endif
      .onChange(of: homeBannerEnabled) { _, _ in
        catalog.applyHomeBannerVisibility()
      }
      .onChange(of: homeHeroTrailerEnabled) { _, enabled in
        if !enabled { catalog.heroTrailer.stopAll() }
      }
      .task {
        await cardMenu.refreshFolders()
      }
      .mediaCardNewFolderAlert(cardMenu)
      // The banner's bookmark drawn again when its title was saved or taken out elsewhere (a
      // title page, another device), so it never disagrees with that page.
      .onReceive(NotificationCenter.default.publisher(for: .bookmarkMembershipDidChange)) { note in
        let change = BookmarkFolderToggle.change(from: note)
        if change == nil || catalog.bannerCards.contains(where: { $0.itemID == change?.itemID }) {
          cardMenu.objectWillChange.send()
        }
      }
      .onReceive(PlaybackLauncher.shared.$pendingHeroID.removeDuplicates()) { id in
        heroPendingPlayID = heldHero == nil ? nil : id
        if id == nil { heldHero = nil }
      }
#if os(iOS) || os(visionOS)
      // The hero has its own gear; a page left without one keeps the way to Settings.
      .toolbar {
        if settings != nil, !isPushed, !showsHeroChrome {
          SettingsGearToolbarItem(label: "Settings".localized) { showsSettings = true }
        }
      }
      .settingsSheet(isPresented: $showsSettings) { settings }
#if DEBUG
      // `-PIRATICSettingsCategory <pane>`: Settings opens on that pane, as on the Mac.
      .task {
        guard settings != nil, !isPushed,
              UserDefaults.standard.string(forKey: "PIRATICSettingsCategory") != nil else { return }
        showsSettings = true
      }
#endif
#endif
  }

  /// Foreground: local progress now, the watching lists again once the row is past its
  /// minute (another device may have finished or started something), pending marks out.
  private func returnedToForeground() {
    catalog.repaintFromLocalProgress()
    if AppAbsence.returnedAfterLongAbsence() {
      Task {
        await catalog.refreshContinueWatching(onlyIfStale: true)
        await catalog.refreshOutdatedBanner()
      }
    }
    flushWatchMarks()
  }

  /// Watch positions the server did not take last time (offline, the app killed
  /// mid-request) go out at launch, on every return to the foreground, and as soon
  /// as the network path becomes usable again.
  private func flushWatchMarks() {
    // Trackers' watched marks that could not go out earlier (`TrackerOutbox`).
    MyShowsAccount.shared.syncWithKeychain()
    AddonStore.shared.reload()
    Task { await AccountRelay.shared.scheduleSync() }
    TrackerOutbox.shared.flush()
    // The path callback comes on the monitor's queue; the session lives on the main actor.
    WatchMarkNetworkRecovery.start {
      Task { @MainActor in
        guard (AppContext.shared.accessTokenService.token() as AccessToken?) != nil,
              !AuthState.isReconcilingAccount else { return }
        let service = AppContext.shared.actionsService
        Task.detached(priority: .utility) {
          await WatchMarkOutbox.shared.handlePathBecameSatisfied(using: service)
        }
      }
    }
    // No kino.pub session: the marks wait for one instead of each going out to a 401.
    guard (AppContext.shared.accessTokenService.token() as AccessToken?) != nil,
          !AuthState.isReconcilingAccount else { return }
    let service = AppContext.shared.actionsService
    Task.detached(priority: .utility) { await WatchMarkOutbox.shared.flush(using: service) }
  }

  @ViewBuilder
  private var titledRows: some View {
#if !os(tvOS)
    if let streamingService {
      rowsView.modifier(StreamingServicePageChrome(service: streamingService,
                                                  showsBanner: streamingService.headerPictureURL != nil
                                                    && !showsLoadingIndicator
                                                    && (!catalog.rows.isEmpty || !catalog.loadFailed)))
    } else {
      rowsView.modifier(PageTitle(title: title, windowTitle: windowTitle, isBlank: titleIsBlank, heroPhase: heroPhase,
                                  service: catalog.service, isPushed: isPushed, hasHero: rowsHero != nil))
    }
#else
    rowsView
#endif
  }

  /// Nothing on screen until the rows arrive, then a spinner if the wait drags on —
  /// the Apple TV app's own loading behaviour. A failed cold start (nothing cached,
  /// every shelf errored) gets a retry state instead of a blank page.
  @ViewBuilder
  var rowsView: some View {
#if os(tvOS)
    if FeatureFlags.tvPageSections || streamingService != nil {
      page
    } else {
      legacyRowsView
    }
#else
    legacyRowsView
#endif
  }

#if os(tvOS)
  /// One collection for the whole tab. Rows become typed sections; the column count is
  /// the section template's default (posters 6, stills 5) — change it there, once.
  private var page: some View {
    TVPage(
      sections: pageSections,
      status: pageStatus,
      accessibilityID: "piratic.page.\(tab)",
      onSelect: { section, item in
        if let feed = catalog.feed, feed.owns(section.id), item.card == nil {
          if let broadcast = HomeFeedTV.coming(item, in: section.id, feed: feed) {
            comingBroadcast = broadcast
          } else if let route = HomeFeedTV.route(for: item, in: section.id, feed: feed) {
            navigationState.push(route)
          } else {
            SourceConnection.shared.connectKinoPub()
          }
          return
        }
        if case .chip(let chip) = item {
          handleChipSelection(chip)
          return
        }
        if case .tile(let tile) = item, tile.id == Self.showAllTile.id {
          if let mix = HomeMix.allCases.first(where: { $0.rowID == section.id }) {
            navigationState.push(.homePlace(.mix(mix)))
          }
          return
        }
        if case .tile(let tile) = item, section.id == HomeCatalog.liveTVRowID {
          if let id = Int(tile.id),
             let channel = catalog.liveChannels.first(where: { $0.id == id }) {
            navigationState.push(.livePlayer(channel, token: UUID()))
          }
          return
        }
        // A TMDB title (`ExternalTitle`, ids ≤ -1e9) opens its page too: Home without kino.pub.
        guard let card = item.card, card.id > 0 || ExternalTitle(itemID: card.id) != nil
          || catalog.feed?.isOnCalendar(card) == true else { return }
        if catalog.feed?.isOnCalendar(card) == true {
          navigationState.push(SubscriptionCalendar.route(for: card))
          return
        }
        // The hero's Details opens the title, whatever a card's own Select would do.
        // No zoom: the banner has no matched source; a shelf poster behind it would
        // be the zoom origin and crashed on iPhone Duo (CVPixelBuffer -6680).
        if section.id == Self.heroSectionID {
          // A guest's TMDB title: its page (tvOS's Details button lands here too).
          if ExternalTitle(itemID: card.id) != nil, openGuestTitle(card) { return }
          navigationState.push(Route.detailsFromBanner(card.itemID))
          return
        }
        // Only a horizontal tile plays — the shape the row draws, which its first card
        // decides; a poster opens the title page (Sasha, 2026-12-06).
        if playRowTrailer(card) { return }
        if card.primaryAction == .play, section.kind == .still {
          cardMenu.play(card, navigation: navigationState)
        } else if card.opensCollection {
          navigationState.push(Route.collection(CollectionMediaCard.routeCollection(from: card)))
        } else if let item = catalog.guestItem(for: card.id) {
          navigationState.push(Route.details(item))
        } else {
          navigationState.push(Route.detailsById(card.id))
        }
      },
      onTitleSelect: { section in
        guard let route = homeRows.first(where: { $0.id == section.id })?.destination as? Route else { return }
        navigationState.push(route)
      },
      onNearEnd: { section in
        guard isUncovered else { return }
        catalog.loadMore(rowID: section.id)
      },
      onNearBottom: {
        // Out of the collection's own layout pass.
        Task {
          guard isUncovered else { return }
          catalog.loadMoreSections()
        }
      },
      contextMenuProvider: { card in
        guard !card.opensCollection else { return [] }
        if let entries = calendarMenu(for: card) { return entries }
        // A TMDB card on guest Home: no kino.pub item behind it to play or bookmark; its
        // page and Change Images, as on the rows.
        if ExternalTitle(itemID: card.id) != nil {
          return MediaCardContextMenus.youTubeEntries(for: card, menu: cardMenu) + MediaCardContextMenus.externalEntries(for: card, menu: cardMenu,
                                                       onGoToTitle: { goToGuestTitle(card) },
                                                       openURL: { openURL($0) },
                                                       pushRoute: { navigationState.push($0) },
                                                       onPlay: { cardMenu.play(card, navigation: navigationState) })
        }
        return MediaCardContextMenus.youTubeEntries(for: card, menu: cardMenu) + menuEntries(for: card, surface: .shelf, isContinueWatching: card.isLandscape && card.trailer == nil)
      },
      onPlay: { card in
        if playRowTrailer(card) { return }
        // One already started goes on; the rest of a guest's titles ask where to watch.
        if card.serverID == nil, card.continueWatchingActivityDate == nil,
           openGuestTitle(card, showingSources: true) { return }
        cardMenu.play(card, navigation: navigationState)
      },
      heroBookmarkEntries: heroBookmarks,
      onRetry: {
        Task { await catalog.refresh() }
      },
      prefersFirstPosterFocus: DebugLaunch.focusFirstPoster || (catalog.listPage != nil && streamingService == nil)
    )
    .modifier(TVComingBroadcastAlert(broadcast: $comingBroadcast))
    // Tab bar: the page spans the screen under the bar, the way a UIKit tab's content
    // does: the bar's region comes back to the collection as its top inset, rows scroll
    // beneath the bar, and the bar can hide and reveal from that scroll. Sections apply
    // the 80 pt HIG side insets; a rail's trailing peek runs out to the screen edge.
    // Sidebar: the host keeps the top, which counts the menu's button in, as every other
    // place does. Not the sides: the sections' 80 pt came on top of the screen's own 80
    // (Sasha, 2026-12-27).
    .ignoresSafeArea(edges: TVNavigationStyle(rawValue: tvNavigationStyleRaw) == .sidebar ? .horizontal : .all)
  }

  /// Every still row, Continue Watching too (Sasha, 2026-12-26): four across (HIG 410 at
  /// 1920). The detail page's episode and version rails take it as well (Sasha, 2026-10-04).
  static let stillColumns = 4

  /// The Home banner as the page's first row: the same sampled `bannerCards` the
  /// SwiftUI path draws (six at most), with their title logos, each once
  /// (`TVPageSection.banner`).
  private static let bannerSectionID = "home-banner"
  /// The same titles as one full-screen carousel (`FeatureFlags.homeHeroCarouselEnabled`).
  /// Only once there are titles: an empty hero would be inert space above the first row.
  private static let heroSectionID = "home-hero"
  /// «Все» and the genres on Кинопаб's page, under Continue Watching.
  private static let capsulesSectionID = "service-capsules"

  private var pageSections: [TVPageSection] {
    var result: [TVPageSection] = []
    if catalog.supportsHeroBanner && homeBannerEnabled && FeatureFlags.homeHeroCarouselEnabled {
      let features = catalog.bannerCards.isEmpty
        ? (0..<2).map { idx in
            TVPageFeature(card: MediaCard.placeholder(id: -201 - idx))
          }
        : bannerFeatures
      result.append(.hero(id: Self.heroSectionID, TVPageHero(features: features, labels: heroLabels)))
    } else if catalog.supportsHeroBanner && homeBannerEnabled {
      let banner = catalog.bannerCards
      if !banner.isEmpty {
        result.append(.banner(id: Self.bannerSectionID, features: bannerFeatures))
      } else {
        result.append(
          .banner(id: Self.bannerSectionID,
                  features: (0..<2).map { idx in
                    TVPageFeature(card: MediaCard.placeholder(id: -101 - idx))
                  })
        )
      }
    }

    // tvOS has no navigation title, and this page has no menu row that would name it.
    if let streamingService {
      let topic = TopicFollow(streaming: streamingService)
      let header = TVPageMasthead(style: .collection, title: streamingService.name,
                                  actions: [.follow(isFollowed: streamingFollows.contains(topic))],
                                  facts: [TVPageFact(value: "Service_Streaming".localized)],
                                  pictureURL: streamingService.headerPictureURL,
                                  compactPicture: true)
      result.append(.masthead(id: "list-page-header", header))
    } else if let page = catalog.listPage {
      result.append(.masthead(id: "list-page-header", TVPageMasthead(style: .collection, title: page.title)))
    }

    if showsSourceConnect {
      result.append(sourceConnectSection)
    }

    // No genre shortcut chips on any tab: Home lost them 2026-11-14 (they jumped to
    // Catalog and wiped active filters), Movies / Series 2026-12-16 (Sasha).
    let capsules = catalog.service?.capsules ?? []
    let capsuleSection = capsules.isEmpty ? nil : TVPageSection.chips(
      id: Self.capsulesSectionID, title: nil,
      chips: capsules.map { TVPageChip(id: $0.id, title: $0.title, picture: $0.picture) })
    if let capsuleSection, homeRows.first?.id != HomeCatalog.continueWatchingRowID { result.append(capsuleSection) }
    for row in homeRows {
      // Above the feed: nothing stands under it, where a quick Down would stop on it for good.
      if catalog.feed != nil, row.id == catalog.feed?.rows.first?.id { result.append(footerActionsSection) }
      if row.places != nil {
        if let section = HomeFeedTV.section(for: row, feed: catalog.feed) { result.append(section) }
      } else if row.cards.first?.isLandscape == true {
        // Named on focus, in one line, as the covers under them (`.onFocus`). Continue Watching
        // is named at rest too (`captionStandsAtRest`), with the runtime and the bar on the
        // focused card only, as the player's small cards have them (Sasha, 2026-10-26).
        result.append(.stills(id: row.id, title: row.title, count: row.count, columns: Self.stillColumns,
                              overlayOnFocus: row.id == HomeCatalog.continueWatchingRowID,
                              cards: row.cards))
      } else {
        // Poster rails — Watch Now, Movies, Series alike — name the focused cover only, like the
        // trailers' row (Sasha, 2026-12-26): that is `TVPageSection.posters`' own caption for a
        // rail. Catalog / collection / profile grids name every cover.
        let isCommon = HomeFeedTV.showsAllAtRowEnd && HomeMix.allCases.contains { $0.rowID == row.id }
        let posters = TVPageSection.posters(id: row.id, title: row.title, count: row.count,
                                            cards: isCommon ? Array(row.cards.prefix(Self.commonRowLength)) : row.cards)
        result.append(isCommon ? posters.appending(Self.showAllTile) : posters)
      }
      if HomeFeedTV.opensWhole(row), result.last?.id == row.id {
        result[result.count - 1] = result[result.count - 1].openingWhole().marked(row.mark)
      }
      if let capsuleSection, row.id == HomeCatalog.continueWatchingRowID { result.append(capsuleSection) }
    }

    // Home has the channels in its feed, with what is on, and nothing under the feed.
    if catalog.feed == nil, catalog.includesWatchNowExtras,
       catalog.activeHomeSections.contains(where: { $0.id == HomeCatalog.liveTVRowID }),
       !catalog.liveChannels.isEmpty {
      result.append(
        .tiles(
          id: HomeCatalog.liveTVRowID,
          title: "Спортивные и ТВ-каналы",
          count: "\(catalog.liveChannels.count)",
          columns: Self.stillColumns,
          flow: .rail,
          caption: .onFocus,
          tiles: catalog.liveChannels.map { TVChannelsView.tile(for: $0) }
        )
      )
    }

    if let feed = catalog.feed {
      if feed.didFail, catalog.hasMoreSections {
        result.append(.chips(id: "home-feed-retry", title: nil, chips: [
          TVPageChip(id: "footer-load-more", title: "Try Again".localized, systemImage: "arrow.clockwise",
                     revealsSections: true),
        ]))
      }
    } else if !homeRows.isEmpty, !catalog.hasMoreSections {
      // The end of the page: shelves that came above it would carry its focus away.
      result.append(footerActionsSection)
    }

    return result
  }

#endif

  /// «Все» and the genres on Кинопаб's page, in one row after Continue Watching.
  private var capsuleRow: MediaCapsuleRow? {
    guard let capsules = catalog.service?.capsules, !capsules.isEmpty else { return nil }
    return MediaCapsuleRow(capsules: capsules.map {
      .init(id: $0.id, title: $0.title, image: $0.image, destination: $0.route)
    }, afterRow: HomeCatalog.continueWatchingRowID)
  }

  private var sourceConnectHeader: AnyView? {
#if os(tvOS)
    nil // tvOS offers it as the page's chips (`sourceConnectSection`).
#else
    if let pictureURL = streamingService?.headerPictureURL {
      return AnyView(StreamingServiceHeader(pictureURL: pictureURL))
    }
    return showsSourceConnect ? AnyView(SourceConnectCard()) : nil
#endif
  }

#if os(tvOS)
  private static let sourceConnectChipID = "source-connect-kinopub"
  private static let sourceLaterChipID = "source-connect-later"

  /// The same offer as iOS's and the Mac's `SourceConnectCard`, as the page's own chips.
  private var sourceConnectSection: TVPageSection {
    .chips(id: "source-connect", title: "Source_ConnectTitle".localized, chips: [
      TVPageChip(id: Self.sourceConnectChipID, title: "Source_ConnectKinoPub".localized, systemImage: "link"),
      TVPageChip(id: Self.sourceLaterChipID, title: "Source_Later".localized, systemImage: "xmark"),
    ])
  }

  private static let commonRowLength = 18

  private static var showAllTile: TVPageTile {
    TVPageTile(id: "show-all", title: "Search_ShowAll".localized, symbol: "square.grid.2x2",
               tint: TVUIKitTileArtwork.quietFill(), style: .flat)
  }

  private var footerActionsSection: TVPageSection {
    var chips: [TVPageChip] = []
    if catalog.includesWatchNowExtras {
      let excludeConcerts = sectionStore.excludeConcertsOnHome
      chips.append(
        TVPageChip(
          id: "footer-exclude-concerts",
          title: excludeConcerts ? "Без концертов: Вкл" : "Без концертов: Выкл",
          systemImage: excludeConcerts ? "checkmark.circle.fill" : "music.mic.slash",
          isActive: excludeConcerts
        )
      )
    }
    chips.append(
      TVPageChip(
        id: "footer-customize",
        title: "Настроить секции и вкладки",
        systemImage: "slider.horizontal.3"
      )
    )
    return .chips(id: "home-footer-actions", title: nil, chips: chips)
  }

  private func handleChipSelection(_ chip: TVPageChip) {
    switch chip.id {
    case TVPageChip.followID:
      if let streamingService { streamingFollows.toggle(TopicFollow(streaming: streamingService)) }
    case Self.sourceConnectChipID:
      SourceConnection.shared.connectKinoPub()
    case Self.sourceLaterChipID:
      sourceConnectDismissed = true
    case "footer-exclude-concerts":
      sectionStore.excludeConcertsOnHome.toggle()
    case "footer-load-more":
      catalog.loadMoreSections()
    case "footer-customize":
      UserDefaults.standard.set("tabs", forKey: "PIRATICOpenSettingsCategoryOnce")
      if settings != nil {
        showsSettings = true
      } else {
        navigationState.selectedTab = .settings
      }
    default:
      if let capsule = catalog.service?.capsules.first(where: { $0.id == chip.id }) {
        navigationState.push(capsule.route)
      }
    }
  }

  /// Contextual, never a bare spinner: "Loading Movies". Failure keeps a focusable
  /// Retry so the remote has somewhere to land.
  private var pageStatus: TVPageStatus {
    if catalog.rows.isEmpty && !catalog.isLoaded {
      return .loading(String(localized: "Loading \(pageTitle)"))
    }
    if catalog.rows.isEmpty && catalog.loadFailed {
      return .failed(message: catalog.loadError?.userFacingMessage
                       ?? "Check your connection and try again.".localized,
                     retryTitle: "Try Again".localized)
    }
    return .content
  }

  private var pageTitle: String {
    if let name = catalog.listPage?.title ?? catalog.service?.title { return name }
    return sectionTitle
  }

  private var sectionTitle: String {
    switch tab {
    case .movies: String(localized: "Movies")
    case .series: String(localized: "Series")
    case .shelf(let shelf): shelf.title
    case .service(let service): service.title
    default: String(localized: "Home")
    }
  }
#endif

  @ViewBuilder
  private var legacyRowsView: some View {
    // `rows` stands in one branch only: in two, the skeleton's page was thrown away and
    // built again the moment the rows landed.
    if showsLoadingIndicator {
      LoadingIndicatorView()
        .pageStateScrollRoot()
    } else if catalog.rows.isEmpty && catalog.isLoaded && catalog.loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: {
        Task { await catalog.refresh() }
      })
      .pageStateScrollRoot()
    } else {
      rows
    }
  }

  private var showsLoadingIndicator: Bool {
    guard catalog.rows.isEmpty, !catalog.isLoaded else { return false }
#if os(tvOS)
    return true
#else
    // The hero's skeleton under Home's own bar (blank inline-large title, the gear),
    // not a spinner under a large «Главная»: the bar must not change its mode when the
    // rows land, or the large title stays stuck and never collapses (Sasha, 2026-11-30).
    return rowsHero == nil
#endif
  }

  /// The page is the one on screen: its section chosen and nothing pushed over it.
  /// Read when a rail asks for more, never in `body`.
  private var isUncovered: Bool {
    // A page pushed on another section's stack is not that stack's root: what covers it is
    // whatever came after it.
    if isPushed { return navigationState[path: navigationState.selectedTab].count <= pushedDepth }
    return navigationState.selectedTab == tab && navigationState[path: tab].isEmpty
  }

  @ViewBuilder
  private var rows: some View {
    let hero = heldHero ?? rowsHero
    MediaRowsView(
      rows: drawnRows,
      // Gated by `homeBannerEnabled`. When off, HomeCatalog also
      // skips sampling so wide-poster artwork is never requested.
      bannerCards: (catalog.supportsHeroBanner && homeBannerEnabled) ? catalog.bannerCards : [],
      hero: hero,
      onHeroPlay: { card in
        if openGuestTitle(card, showingSources: true) { return }
        heldHero = hero
        cardMenu.play(card, inHero: true, navigation: navigationState)
      },
      onHeroWarmPlay: { card in
        if ExternalTitle(itemID: card.id) == nil { cardMenu.warmBannerLinks(card) }
      },
      onHeroDetails: { card in
#if os(tvOS) || os(macOS)
        if openGuestTitle(card) { return }
#endif
        // Zooms from the banner, not from a poster — see `Route.detailsFromBanner`.
#if !os(tvOS)
        // The banner's picture goes with it: the title page opens on the same still.
        let artwork = hero?.features.first(where: { $0.card.id == card.id })?.backdropCandidates ?? []
#if os(iOS) || os(visionOS)
        HeroFlight.shared.willOpen(card.itemID)
        // A guest's TMDB title goes with it: only this catalogue knows it.
        navigationState.push(Route.detailsFromBanner(card.itemID, artwork: artwork,
                                                     item: catalog.guestItem(for: card.id)))
#else
        navigationState.push(Route.detailsFromBanner(card.itemID, artwork: artwork))
#endif
#else
        navigationState.push(Route.detailsFromBanner(card.itemID))
#endif
      },
      heroBookmarkEntries: heroBookmarks,
      heroConnect: heroConnect,
      heroIsActive: isFront,
      heroProfile: showsHeroChrome
        ? (label: "Settings".localized, action: {
          // The same sheet as Library's gear; a tab only where Settings is one.
          if settings != nil {
            showsSettings = true
          } else {
            navigationState.selectedTab = .settings
          }
        })
        : nil,
      heroIndex: $heroIndex,
      // Written into `heroPhase`, read by the bar's modifiers alone: the page does not re-run when
      // the picture crosses the toolbar.
      onHeroUnderBarChange: { [heroPhase] under in
        if heroPhase.isUnderBar != under { heroPhase.isUnderBar = under }
      },
      navigationLinkProvider: { card in
        if catalog.feed?.isOnCalendar(card) == true {
          SubscriptionCalendar.route(for: card)
        } else if let item = catalog.guestItem(for: card.id) {
          Route.details(item)
        } else if card.opensCollection {
          Route.collection(CollectionMediaCard.routeCollection(from: card))
        } else {
          Route.detailsById(card.id)
        }
      },
      onPlay: { card in
        if playRowTrailer(card) { return }
        cardMenu.play(card, navigation: navigationState)
      },
      onRowAppear: loadsAheadOfFoot ? { row in catalog.rowAppeared(row.id) } : nil,
      // Horizontal paging: the shelf reports its last card, the catalog decides whether
      // a next page exists. Continue Watching declines inside `loadMore`.
      onLoadMore: { row, _ in
        // Only a shelf the viewer can see pages. Under a pushed title the page is
        // still laid out, and an iPad's tab bar ↔ sidebar switch re-laid its rails
        // with every card on screen for a moment — another page of 20 per switch
        // (Sasha, 2026-11-23).
        guard isUncovered else { return }
        catalog.loadMore(rowID: row.id)
      },
      paginationProvider: { row in
        catalog.paginationState(rowID: row.id, loadedCount: row.cards.count)
      },
      onRetryPagination: { row in
        catalog.retryPagination(rowID: row.id)
      },
      // No `isUncovered` here: the foot is lazy, made only when this page scrolls to
      // it, and the first iPhone tab showing a section (Сериалы, Аниме…) is not the
      // `tab` it was built for, so the guard dropped every ask there (2026-12-01).
      onLoadMoreSections: catalog.hasMoreSections ? { catalog.loadMoreSections() } : nil,
      onSectionsFootVisible: catalog.hasMoreSections ? { catalog.setSectionsFootVisible($0) } : nil,
      contextMenuProvider: { card, surface in
        guard !card.opensCollection else { return [] }
        if let entries = calendarMenu(for: card) { return entries }
        // A TMDB card (no kino.pub) has no bookmarks, marks or play to offer: its page and
        // its pictures' URLs (Sasha, 2026-12-04: the menu was gone, no poster URL to see).
        if ExternalTitle(itemID: card.id) != nil {
          return MediaCardContextMenus.youTubeEntries(for: card, menu: cardMenu) + MediaCardContextMenus.externalEntries(for: card, surface: surface, menu: cardMenu,
                                                       onGoToTitle: { goToGuestTitle(card) },
                                                       openURL: { openURL($0) },
                                                       pushRoute: { navigationState.push($0) },
                                                       onPlay: { cardMenu.play(card, navigation: navigationState) })
        }
        return MediaCardContextMenus.youTubeEntries(for: card, menu: cardMenu) + menuEntries(for: card, surface: surface, isContinueWatching: card.isLandscape && card.trailer == nil)
      },
      header: sourceConnectHeader,
      headerUsesPageMargins: streamingService?.headerPictureURL == nil,
      capsules: capsuleRow,
      placesProvider: { row in
        AnyView(HomeFeedShelf(row: row, places: catalog.feed?.places[row.id]))
      }
    )
#if os(iOS) || os(visionOS)
    // Edge to edge, as the title page: the banner's picture runs under the iPad's open
    // sidebar and past the iPhone's notch — it stopped short of both and left bands of
    // page colour (2026-11-16) — while its words and every shelf's first card keep clear
    // of them by the page margins (`PageMargins`).
    .ignoresSafeArea(.container, edges: .horizontal)
    .providesPageMargins()
#endif
#if !os(tvOS)
    .environment(\.heroPendingPlayID, heroPendingPlayID)
#endif
    // Every shelf again, past its TTL or not (`HomeCatalog.refresh`). On the rows, not the
    // page: the Settings sheet is attached above and must keep its swipe-down dismiss.
    .pullToRefresh { await catalog.refresh() }
  }

  /// Each row's header already carries its own page (`HomeCatalog` sets `destination`).
  /// Continue Watching included: a longer cut of the same ranking, not the Library tab
  /// and not Catalog.
  private var homeRows: [MediaRow] {
    catalog.pageRows
  }

  /// The rows as drawn: under the hero's skeleton, the shelves' headers over skeleton
  /// tiles until the first answer (`HomeCatalog.placeholderRows`). tvOS draws its own.
  private var drawnRows: [MediaRow] {
#if os(tvOS)
    homeRows
#else
    guard rowsHero?.features.isEmpty == true else { return homeRows }
    let placeholders = catalog.placeholderRows
    return placeholders.isEmpty ? homeRows : placeholders
#endif
  }

  /// The banner titles with what the hero shows for each: the shelf card, the logo and
  /// textless picture from the worker, Play as the title page draws it.
  private var bannerFeatures: [TVPageFeature] {
    catalog.bannerCards.map {
      TVPageFeature(card: $0,
                    logo: catalog.bannerLogos[$0.id] ?? .pending,
                    backdrop: catalog.bannerBackdrops[$0.id],
                    play: catalog.bannerPlay[$0.id],
                    isBookmarked: heroIsBookmarked($0))
    }
  }

  /// A lazy page makes its rows as they come near, so the last ones coming up asks for the
  /// next before its foot is seen. iOS 26's page makes every row at once, where that would
  /// ask without end (`MediaRowsView.stack`).
  private var loadsAheadOfFoot: Bool {
#if os(iOS)
    if #available(iOS 27, *) { return catalog.feed != nil }
    return false
#else
    return catalog.feed != nil
#endif
  }

  /// A card of Home's calendar row: the series' own menu, as on «Подписки».
  private func calendarMenu(for card: MediaCard) -> [MediaCardContextEntry]? {
    guard catalog.feed?.isOnCalendar(card) == true else { return nil }
    return SubscriptionCalendar.menuEntries(for: card, following: SubscriptionCalendar.shared.following,
                                            menu: cardMenu,
                                            pushRoute: { navigationState.push($0) },
                                            openURL: { openURL($0) })
  }

  /// The banner's filled Bookmarks glyph: kino.pub's folders, or the device's own list
  /// for a TMDB title.
  private func heroIsBookmarked(_ card: MediaCard) -> Bool {
    if ExternalTitle(itemID: card.id) != nil { return LocalBookmarkStore.shared.contains(card.itemID) }
    return BookmarkQuickAdd.isBookmarked(itemID: card.itemID, in: cardMenu.containingFolders(for: card))
  }

  /// The guest page's «Смотреть» with the magnifying glass for every title, the
  /// skeleton's included; plain Play otherwise.
  private var heroPlay: MediaActionAppearance? {
    catalog.isGuest ? HomeCatalog.guestHeroPlay : nil
  }

  private var heroLabels: TVPageHero.Labels {
    .init(play: "Play".localized,
          details: "Hero.Details".localized,
          bookmark: "Bookmarks".localized,
          next: "Hero.Next".localized,
          previous: "Hero.Previous".localized,
          noBookmarkFolders: "No bookmark folders yet".localized)
  }

  /// iOS: under the hero the bar has no title and Settings sits at its trailing end
  /// (Sasha, 2026-10-30) — on a tab's root. Pushed from More, the page keeps the
  /// ordinary bar: a back button and a trailing item went onto two rows there.
  private var showsHeroChrome: Bool {
#if os(iOS) || os(visionOS)
    rowsHero != nil && !isPushed
#else
    false
#endif
  }

  /// No title over the hero, on iOS and the Mac alike: the picture runs up under the bar.
  /// On the Mac Home is always a sidebar root — and `isPresented` reads true at the root of
  /// the split view's detail column, so it cannot tell.
  private var titleIsBlank: Bool {
#if os(macOS)
    rowsHero != nil
#else
    showsHeroChrome
#endif
  }

  /// The trailers' row plays the card it rests on, while there is such a row.
  private var rowTrailer: HomeHeroTrailer? {
    catalog.rows.contains { $0.id == HomeCatalog.trailersRowID } ? catalog.rowTrailer : nil
  }

  /// This page is the one looked at: its section chosen, nothing pushed over it, no Settings.
  private var isFront: Bool {
    isUncovered && !showsSettings
  }

  /// A card of the trailers' row: its trailer with sound, in our player.
  private func playRowTrailer(_ card: MediaCard) -> Bool {
    guard card.trailer != nil else { return false }
    cardMenu.playTrailer(card) { navigationState.push($0) }
    return true
  }

  /// The banner's trailer, while there is a banner and the switch is on.
  private var homeTrailer: HomeHeroTrailer? {
    // The same conditions as `rowsHero`, without building the banner's features.
    guard homeHeroTrailerEnabled, catalog.supportsHeroBanner, homeBannerEnabled,
          FeatureFlags.homeHeroCarouselEnabled, !catalog.bannerCards.isEmpty else { return nil }
    return catalog.heroTrailer
  }

  /// iOS / iPadOS / macOS: the banner titles as `HomeHeroCarousel`, behind the same
  /// switch as tvOS's hero; nil leaves the banner shelf in its place. Empty features =
  /// the skeleton while the first fetch runs.
  private var rowsHero: HomeHero? {
    guard catalog.supportsHeroBanner, homeBannerEnabled, FeatureFlags.homeHeroCarouselEnabled else {
      return nil
    }
    // No titles yet but the first fetch still running: a hero with no features is its
    // skeleton (`MediaRowsView`), so the page has the hero's bar from its first frame.
    // Only a fetch that came back with no banner titles drops the hero.
    if catalog.bannerCards.isEmpty {
      return catalog.hasFetched ? nil : HomeHero(features: [], labels: heroLabels, play: heroPlay)
    }
    return HomeHero(features: bannerFeatures, labels: heroLabels, play: heroPlay)
  }

  private func menuEntries(for card: MediaCard,
                           surface: MediaCardContextSurface,
                           isContinueWatching: Bool,
                           /// The hero's Bookmarks circle, not a card's menu.
                           isHeroButton: Bool = false) -> [MediaCardContextEntry] {
    let containing = cardMenu.containingFolders(for: card)
    let folders = cardMenu.folders.map {
      MediaCardContextMenus.BookmarkFolderOption(
        id: $0.id,
        title: $0.title,
        isContaining: containing.contains($0.id)
      )
    }

    let canMarkWatched: Bool = {
      if isContinueWatching { return card.canToggleWatched || !card.isSeries }
      return !card.isSeries
    }()
    let watchedSubmenu: MediaCardContextMenus.WatchedSubmenu? = {
      guard canMarkWatched, !card.isWatched,
            card.isSeries, let season = card.season, let episode = card.video else { return nil }
      return MediaCardContextMenus.WatchedSubmenu(
        season: season,
        episode: episode,
        seasonCount: cardMenu.seasonCount(of: card),
        onMarkEpisode: {
          if isContinueWatching {
            catalog.toggleWatched(card)
          } else {
            cardMenu.toggleWatched(card, removeFromContinueWatching: false)
          }
        },
        onMarkSeason: {
          cardMenu.markSeasonWatched(card, removeFromContinueWatching: isContinueWatching)
        },
        onMarkAllEpisodes: {
          cardMenu.markAllEpisodesWatched(card, removeFromContinueWatching: isContinueWatching)
        }
      )
    }()
    let onToggleWatched: (() -> Void)? = {
      guard canMarkWatched, watchedSubmenu == nil else { return nil }
      if isContinueWatching {
        return { catalog.toggleWatched(card) }
      }
      return { cardMenu.toggleWatched(card, removeFromContinueWatching: false) }
    }()

    return MediaCardContextMenus.entries(
      for: card,
      surface: surface,
      bookmarkFolders: folders,
      onPlay: { cardMenu.play(card, navigation: navigationState) },
      onGoToTitle: { navigationState.push(.detailsById(card.itemID)) },
      onToggleWatchlist: card.isSeries ? { cardMenu.toggleWatchlist(card) } : nil,
      onToggleBookmarkFolder: { folderID in
        guard let folder = cardMenu.folders.first(where: { $0.id == folderID }) else { return }
        cardMenu.toggleBookmark(itemID: card.itemID,
                                folder: folder,
                                serverHint: card.viewerState.bookmarkFolderIDs ?? [])
      },
      onCreateBookmarkFolder: { cardMenu.promptNewFolder(for: card.itemID) },
      onQuickToggleBookmark: {
        cardMenu.quickToggleBookmark(itemID: card.itemID,
                                     serverHint: card.viewerState.bookmarkFolderIDs ?? [],
                                     subject: BookmarkSubject(card: card),
                                     isFromButton: isHeroButton)
      },
      isBookmarked: BookmarkQuickAdd.isBookmarked(itemID: card.itemID, in: containing),
      onToggleWatched: onToggleWatched,
      watchedSubmenu: watchedSubmenu,
      onHide: isContinueWatching ? { catalog.hide(card) } : nil,
      onChangeImages: cardMenu.canChangeImages ? { cardMenu.changeImages(card) } : nil,
      onOpenImageURL: { openURL($0) }
    )
  }
}

struct MainView_Previews: PreviewProvider {
  static let navState = NavigationState()

  static var previews: some View {
    MainStack(tab: .home, catalog: HomeCatalog(itemsService: VideoContentServiceMock(),
                                  authState: AuthState(authService: AuthorizationServiceMock(),
                                                       accessTokenService: AccessTokenServiceMock()),
                                  errorHandler: ErrorHandler()))
      .environment(navState)
  }
}

#if os(iOS) || os(visionOS)
/// The bar over the Home hero: inline-large with no title (Sasha, 2026-10-30), the
/// picture under it. The Settings button is `MediaRowsView`'s, which
/// knows when the picture is under the bar.
private struct HeroNavigationChrome: ViewModifier {
  @Environment(\.barTitleReplaced) private var titleReplaced
  @Environment(\.horizontalSizeClass) private var sizeClass
  let isActive: Bool
  /// Pushed over a hero: the title inline, drawn by the page itself (`PageTitle`), since the
  /// system's stayed black on the picture. A service's page is so without a hero too: its
  /// title carries the mark.
  let isPushedOverHero: Bool

  func body(content: Content) -> some View {
    // Never `.automatic`: on a tab's root that is the big large title, which Home never
    // has — with the banner off, or a failed load, the page's title is inline-large like
    // every other page's (Sasha, 2026-11-30).
    //
    // iPad over the hero: inline. In the sidebar layout an inline-large bar drew the page's
    // large title over the picture, `.toolbar(removing: .title)` or not (iOS 27.3 simulator,
    // 2026-12-09); an inline title is taken off, as on the Apple TV app's iPad Home.
    let padHero = isActive && sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad
    content.toolbarTitleDisplayMode(padHero || titleReplaced || (!isActive && isPushedOverHero) ? .inline : .inlineLarge)
  }
}
#endif

/// Whether the Home hero's picture is under the bar. Its own object, so the modifiers that
/// read it (`PageTitle`, `HomeHeroTrailerToolbar`) re-run when it flips, not the page.
@Observable
final class HomeHeroPhase {
  var isUnderBar = true
#if os(macOS)
  /// As on the title page (`MediaItemHeroPhase.toolbarGlassStaysSystem`).
  var toolbarGlassStaysSystem = false
  /// Over the hero, the toolbar's buttons stand on dark glass (`MacDarkToolbarGlass`). Its
  /// skeleton counts: it is black too, so the glass does not turn when the picture lands.
  var isToolbarGlassDark: Bool { isUnderBar && !toolbarGlassStaysSystem }
#endif
}

/// The page's title, not shown over the iOS hero (Sasha, 2026-10-30). Never an empty
/// title on iOS: the Back menu lists it. (As a localized key "" was translated to "." —
/// the dot on the bar — and " " drew its quote marks.)
private struct PageTitle: ViewModifier {
  let title: LocalizedStringKey
  let windowTitle: String
  let isBlank: Bool
  let heroPhase: HomeHeroPhase
  let service: ServicePage?
  let isPushed: Bool
  let hasHero: Bool
#if os(iOS)
  /// The banner is under the bar, dark under the title (`heroCarriesBarTitle`).
  /// Read from `heroPhase`, which the hero's geometry already writes: a bound
  /// preference for the same Bool logged «tried to update multiple times per
  /// frame» as a Home place came (iPhone, 2027-01-02).
  private var isOverBanner: Bool { hasHero && heroPhase.isUnderBar }
  @State private var isNarrow = false
  /// iPad's top bar says only «Сервисы» while its sidebar is closed, and the tabs take the
  /// title's place in its middle: the page names itself at the leading end.
  @Environment(\.tabBarPlacement) private var tabBarPlacement
#endif
#if os(iOS) || os(visionOS)
  /// The section menu names the page (`PhoneSectionMenuChrome`).
  @Environment(\.barTitleReplaced) private var titleReplaced
#endif

  func body(content: Content) -> some View {
#if os(tvOS)
    content
#else
    // One modifier either way, so the page keeps its identity when the hero arrives.
#if os(macOS)
    // The TV app's large page title; none over the hero.
    // No toolbar title or backing while the hero's picture is under the toolbar, as the
    // Apple TV app's Home; «Главная» comes in once it has scrolled away (Sasha, 2026-11-29).
    let isGlassDark = isBlank && heroPhase.isToolbarGlassDark
    content.macPageTitle(Text(title), isBlank: isBlank, overPicture: isBlank && heroPhase.isUnderBar,
                         windowTitle: windowTitle)
      // Dark glass over the picture, as on the title page (Sasha, 2026-12-26); Back /
      // Forward and the Settings gear draw for it by the key.
      .preference(key: MacToolbarOverDarkPageKey.self, value: isGlassDark)
      .background {
        MacDarkToolbarGlass(isOn: isGlassDark) { heroPhase.toolbarGlassStaysSystem = true }
          .accessibilityHidden(true)
      }
#else
    // The title is always set and only taken off the bar over the hero: a blank title
    // left an empty row for Home in the Back button's long-press menu (Sasha, 2026-11-30).
#if os(iOS)
    // Read here so this modifier re-runs when the banner leaves the bar: a toolbar
    // builder does not always track `@Observable`.
    let _ = isOverBanner
#endif
    content
      .navigationTitle(Text(title))
      .toolbar(removing: isBlank || titleReplaced || namesService ? .title : nil)
#if os(iOS)
      .toolbar {
        if namesService {
          ToolbarItem(placement: .topBarLeading) {
            // Smaller than a title, as the tabs beside it, and no margins without the glass: an
            // upright 11-inch iPad has 123 pt before the tabs, and «MyAnimeList» that did not fit
            // was taken off the bar. An iPad mini has less still: the mark alone.
            barTitle(font: isBlank ? .headline : .subheadline.weight(.semibold),
                     markSide: isBlank || isNarrow ? 26 : 22, spacing: isBlank ? 7 : 5,
                     showsName: isBlank || !isNarrow)
              .fixedSize().padding(.horizontal, isBlank ? 8 : 0)
          }
          .sharedBackgroundVisibility(isBlank ? .automatic : .hidden)
        } else if drawsPushedTitle {
          // Stands in for the system's title in the bar alone; that one never goes light over
          // a dark banner (Sasha, 2027-01-01). Our own item, not a bar scheme: a forced scheme
          // stuck once the rows came under the bar (`HeroUnderChrome`).
          ToolbarItem(placement: .principal) { barTitle() }
        }
      }
      .environment(\.heroCarriesBarTitle, drawsPushedTitle)
      .onGeometryChange(for: Bool.self) { $0.size.width < 800 } action: { isNarrow = $0 }
#endif
#endif
#endif
  }

#if os(iOS)
  private var drawsPushedTitle: Bool { isPushed && (hasHero || service != nil) }

  private func barTitle(font: Font = .headline, markSide: CGFloat = 26, spacing: CGFloat = 7,
                        showsName: Bool = true) -> some View {
    HStack(spacing: spacing) {
      if let service {
        ServiceMarkDisc(mark: service.rowMark, side: markSide)
      }
      if showsName {
        Text(title)
          .font(font)
          .lineLimit(1)
          .foregroundStyle(titleColor)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(title))
    .accessibilityAddTraits(.isHeader)
    .animation(.easeInOut(duration: 0.2), value: isOverBanner)
  }

  /// A tab's root stands on glass there, which picks its letters itself.
  private var titleColor: Color {
    isPushed && isOverBanner ? .white : .primary
  }

  private var namesService: Bool {
    service != nil && UIDevice.current.userInterfaceIdiom == .pad && tabBarPlacement != .sidebar
  }
#elseif os(visionOS)
  private var namesService: Bool { false }
#endif
}

/// «Где смотреть» for a TMDB title straight from Home (the guest banner's and the rows'
/// «Смотреть»): the services in the country Settings name, and whether Кинопаб has it. The
/// card's own ids ask; nothing waits for the title page, which is not opened.
@MainActor
final class GuestWhereToWatch: ObservableObject {
  struct Shown: Equatable {
    let itemID: Int
    let title: String
    let external: ExternalTitle
    let item: MediaItem

    static func == (lhs: Shown, rhs: Shown) -> Bool { lhs.itemID == rhs.itemID }
  }

  @Published var shown: Shown?
  /// The services — the TV's list: Settings' country; the popup elsewhere: the whole world,
  /// which it lays out by that country (Sasha 2026-12-20) — and VK Видео's and Rutube's live
  /// search (`OnlineSearch`), read where they are drawn.
  let feed = WhereToWatchFeed()
  @Published private(set) var kinoPubCatalogID: Int?
  private var task: Task<Void, Never>?
  private var onlineTask: Task<Void, Never>?

  func open(item: MediaItem, external: ExternalTitle, metadata: MetadataService) {
    if shown?.itemID != item.id {
      feed.offers = nil
      kinoPubCatalogID = nil
      feed.online = [:]
    }
    shown = Shown(itemID: item.id, title: item.displayTitle, external: external, item: item)
    load(metadata: metadata)
  }

  /// Not out yet, festivals aside, as its page would say: the list's dating, else TMDB's.
  private static func isUnreleased(_ item: MediaItem, external: ExternalTitle, metadata: MetadataService) async -> Bool {
    if ExternalTitle.releasedHints[external.itemID] == false { return true }
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled else {
      return item.year > Calendar.current.component(.year, from: Date())
    }
    let identity = MediaIdentity(kinopubId: external.itemID, imdb: nil, kinopoisk: nil,
                                 title: item.localizedTitle, originalTitle: item.originalTitle,
                                 year: item.year, isSeries: external.isSeries, linkedTMDB: external.tmdbKey)
    let meta = await metadata.metadata(for: identity, only: [.tmdb], excluding: [], base: nil)
    return meta.isFestivalOnly() || (ExternalTitle.releasedHints[external.itemID].map { !$0 }
      ?? ExternalTitle.isUnreleased(meta, year: item.year))
  }

  private func searchOnline(item: MediaItem, external: ExternalTitle) {
    onlineTask?.cancel()
    feed.online = OnlineSearch.checking
    let title = item.localizedTitle.isEmpty ? item.title : item.localizedTitle
    let original = item.originalTitle.isEmpty ? nil : item.originalTitle
    let year = item.year > 0 ? item.year : nil
    let series = external.isSeries
    let noun = EpisodeNoun.of(item.id)
    onlineTask = Task { [weak self] in
      let states = await OnlineSearch.states(series: series, title: title, original: original,
                                             year: year, runtime: nil, noun: noun)
      guard let self, !Task.isCancelled, self.shown?.itemID == item.id else { return }
      self.feed.online = states
    }
  }

  private func load(metadata: MetadataService) {
    guard let shown else { return }
    task?.cancel()
#if os(tvOS)
    let country = WhereToWatchPreferences.country
    let near = WhereToWatchPreferences.near(for: country)
#else
    let country = WhereToWatchPreferences.allCountries
    let chosen = WhereToWatchPreferences.country
    let near = chosen == country ? WhereToWatchPreferences.near(for: country) : chosen
#endif
    let item = shown.item
    let external = shown.external
    feed.loading = true
    onlineTask?.cancel()
    task = Task { [weak self] in
      async let kinoPub = Self.kinoPubID(external, metadata: metadata)
      let isUnreleased = await Self.isUnreleased(item, external: external, metadata: metadata)
      guard !Task.isCancelled, self?.shown?.itemID == item.id else { return }
#if !os(tvOS)
      if isUnreleased {
        // As on its page: a search by name finds only other titles before the release.
        self?.feed.online = OnlineSearch.notAsked
      } else {
        self?.searchOnline(item: item, external: external)
        // VK Видео's and Rutube's searches need only the title: there before the services
        // (a title the worker has not cached yet takes it ~40 s).
        if self?.feed.offers == nil, let client = metadata.whereToWatch {
          let seed = client.searchOffers(title: item.localizedTitle.isEmpty ? item.title : item.localizedTitle,
                                         year: item.year > 0 ? item.year : nil)
            .excluding(WhereToWatchPreferences.hiddenProviders)
          if !seed.isEmpty { self?.feed.offers = seed }
        }
      }
#endif
      var found: [WatchOffer] = []
      if let client = metadata.whereToWatch {
        let original = item.originalTitle.isEmpty ? item.title : item.originalTitle
        var query = WatchQuery(tmdb: external.tmdbKey, imdb: nil, kinopoisk: nil,
                               kinopub: nil, title: original,
                               ru: item.localizedTitle.isEmpty ? nil : item.localizedTitle,
                               year: item.year > 0 ? item.year : nil,
                               country: country, near: near)
        query.isUnreleased = isUnreleased
        found = WhereToWatchPreferences.linked(await client.offers(query) ?? [], query: query,
                                               series: item.isSeriesTitle)
#if !os(tvOS)
        // Rutube and VK Видео: a search for the title, as on the page (no browser on the TV).
        if !isUnreleased {
          let known = Set(found.map(\.provider.id))
          found += client.searchOffers(title: item.localizedTitle.isEmpty ? item.title : item.localizedTitle,
                                       year: item.year > 0 ? item.year : nil)
            .filter { !known.contains($0.provider.id) }
        }
#endif
      }
      let kinoPubID = await kinoPub
      guard let self, !Task.isCancelled, self.shown?.itemID == item.id else { return }
      self.kinoPubCatalogID = kinoPubID
      self.feed.offers = WhereToWatchPreferences.ordered(found.excluding(WhereToWatchPreferences.hiddenProviders))
      self.feed.loading = false
    }
  }
}

extension GuestWhereToWatch {
  /// Кинопаб's own id for the title, when it has it (as the title page asks).
  static func kinoPubID(_ external: ExternalTitle, metadata: MetadataService) async -> Int? {
    guard let lookup = metadata.catalogTitles else { return nil }
    return await lookup.byTMDB([external.tmdbKey])?[external.tmdbKey]?.kinopubIDs.first
  }
}

/// Puts `GuestWhereToWatch` up: the TV's card list, the shared popup elsewhere.
struct GuestWhereToWatchPresenter: ViewModifier {
  @ObservedObject var model: GuestWhereToWatch
  let kinoPubConnected: Bool
  let openKinoPub: (Int) -> Void
  let metadata: MetadataService

  private var isShown: Binding<Bool> {
    Binding(get: { model.shown != nil }, set: { if !$0 { model.shown = nil } })
  }

#if os(tvOS)
  /// The TV's list, reading the feed in its own body.
  private struct TVFeedList: View {
    let feed: WhereToWatchFeed
    let kinoPubCatalogID: Int?
    let kinoPubConnected: Bool
    let openKinoPub: (Int) -> Void

    var body: some View {
      WhereToWatchTVSheet(offers: feed.loading && feed.offers == nil ? nil : feed.offers,
                          kinoPubCatalogID: kinoPubCatalogID,
                          kinoPubConnected: kinoPubConnected, openKinoPub: openKinoPub)
    }
  }
#endif

  func body(content: Content) -> some View {
#if os(tvOS)
    content
      .fullScreenCover(isPresented: isShown) {
        TVFeedList(feed: model.feed, kinoPubCatalogID: model.kinoPubCatalogID,
                   kinoPubConnected: kinoPubConnected, openKinoPub: openKinoPub)
          .presentationBackground(.clear)
          .pageColorScheme()
      }
#else
    content
      .modifier(WhereToWatchPopup(request: isShown,
                                  title: nil,
                                  feed: model.feed,
                                  kinoPubCatalogID: model.kinoPubCatalogID,
                                  kinoPubConnected: kinoPubConnected,
                                  openKinoPub: openKinoPub))
#endif
  }
}
