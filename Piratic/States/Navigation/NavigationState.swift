import Foundation
import SwiftUI
import KinoPubBackend
import PiraticLogging
import PiraticUI
import OSLog
#if os(macOS)
import AppKit
#endif

/// Filter + display title handed to Search when opening from an item-page chip.
struct PendingSearch: Equatable {
  var filter: LibraryFilter
  var title: String
}

/*
 PARKED — HomeBrowseSegment (macOS sidebar Home + For You/Movies/Series segmented).
 Only needed if we revive sidebarAdaptable / locked Home without Movies/Shows tabs.
 enum HomeBrowseSegment: String, CaseIterable, Identifiable, Hashable {
   case forYou, movies, series
 }
*/

/// `@Observable`, not `ObservableObject`: a view now depends only on the properties it
/// reads. As an `ObservableObject` every push, pop, tab switch or keystroke in the Mac
/// search field invalidated every view holding it — each tab's root, every `RouteStack`,
/// every mounted detail page — whether or not it read what changed. A view that only
/// calls `push` reads nothing and never re-renders for navigation.
@Observable
final class NavigationState {
  var selectedTab: NavigationTabs = .home {
    didSet {
#if DEBUG
      if selectedTab != oldValue { AppTrail.place("\(AppTrail.name(of: selectedTab)) chosen") }
#endif
#if os(macOS)
      if selectedTab != oldValue { arrivingTab = selectedTab }
#endif
      if let path = Self.routes(for: selectedTab) { lastPlaces[path] = selectedTab }
#if os(tvOS)
      placeDidChange(from: oldValue)
#endif
    }
  }
#if os(tvOS)
  /// The place the sidebar's `TabView` is told to show: `selectedTab`, one step later when
  /// the place left had pages open.
  ///
  /// `.sidebarAdaptable` draws a pushed page over the whole `TabView`, and SwiftUI takes it
  /// down only while its place is still the shown one: with the place changed under it, or
  /// in the same turn, the title stayed on screen over Settings (Sasha, 2026-12-25). So the
  /// left place's pages are parked first, and the shell follows once that is drawn
  /// (`showSelectedPlace`).
  private(set) var shownTab: NavigationTabs = .home
  /// The pages each left place had, back on its path when it is on screen again
  /// (`shownPlaceDidAppear`): a title stays for the next visit (Sasha, 2026-10-31). By
  /// place, not by path: the bookmark folders share one path.
  @ObservationIgnored private var parkedRoutes: [NavigationTabs: [Route]] = [:]

  /// Every way of changing the place ends in `selectedTab`, so all of them come through here.
  private func placeDidChange(from left: NavigationTabs) {
    guard left != selectedTab else { return }
    guard TVNavigationStyle.current == .sidebar else {
      shownTab = selectedTab
      return
    }
    if let path = Self.routes(for: left), !self[keyPath: path].isEmpty {
      // Not a player: coming back to a place does not start its film again.
      let pages = Array(self[keyPath: path].prefix { !$0.isPlayerRoute })
      if !pages.isEmpty { parkedRoutes[left] = pages }
      // Past `popToRoot`: the titles' models stay for the way back.
      self[keyPath: path] = []
    } else if shownTab == left {
      shownTab = selectedTab
      return
    }
    // Back before the shell had moved: nothing will appear, so its pages return now.
    if shownTab == selectedTab { shownPlaceDidAppear() }
  }

  /// Signed out: the pages the account left behind do not come back.
  func forgetParkedPages() {
    let tabs = Array(parkedRoutes.keys)
    parkedRoutes = [:]
    MainActor.assumeIsolated {
      for tab in tabs { MediaItemModelCache.shared.keep(only: [], on: tab) }
    }
  }

  /// The left place's pages are off the screen: the shell may show the new place.
  func showSelectedPlace() {
    if shownTab != selectedTab { shownTab = selectedTab }
  }

  /// `shownTab` is on screen: its pages come back, unless a link opened another one there.
  func shownPlaceDidAppear() {
    guard shownTab == selectedTab, let pages = parkedRoutes.removeValue(forKey: selectedTab),
          let path = Self.routes(for: selectedTab) else { return }
    if self[keyPath: path].isEmpty { self[keyPath: path] = pages }
    let ids = MediaItemModelCache.itemIDs(in: self[keyPath: path])
    let tab = selectedTab
    MainActor.assumeIsolated {
      MediaItemModelCache.shared.keep(only: ids, on: tab)
    }
  }
#endif
#if os(macOS)
  /// The place just switched to, until a page of its stack is on screen (`pageDidAppear`).
  ///
  /// `NavigationSplitView` empties the detail column's stack whenever the sidebar's
  /// selection changes (`popAllForSelectionChange`), and by then the column holds the new
  /// place's stack: a title handed over from another place, Back to a title and a place
  /// come back to all lost their page ~0.2 s after the switch (2026-12-25). Nobody can
  /// close a page that has not been shown, so until one is, an empty path is not the viewer's.
  @ObservationIgnored private var arrivingTab: NavigationTabs?
  /// The shown stack's identity (`RouteStack`), bumped when that write is refused: the stack
  /// has dropped its pages by then, and only a new one reads them from the path again.
  private(set) var refusedPops = 0

  func pageDidAppear() { arrivingTab = nil }
#endif
  /// The place each path was last shown for: «Подборки» and its rows share one, and so do
  /// all the bookmark folders.
  @ObservationIgnored private var lastPlaces: [PartialKeyPath<NavigationState>: NavigationTabs] = [:]
  var mainRoutes: [Route] = []
  var searchRoutes: [Route] = []
  var catalogRoutes: [Route] = []
  var moviesRoutes: [Route] = []
  var seriesRoutes: [Route] = []
  var collectionsRoutes: [Route] = []
  var tvRoutes: [Route] = []
  var libraryRoutes: [Route] = []
  private var savedTitlesRoutes: [SavedTitlesSource: [Route]] = [:]
  var watchlistRoutes: [Route] = []
  var recentlyWatchedRoutes: [Route] = []
  var bookmarksRoutes: [Route] = []
  var downloadsRoutes: [Route] = []
  var continueWatchingRoutes: [Route] = []
  var genresRoutes: [Route] = []
  /// One stack per catalogue kind: «Аниме» and «Мультфильмы» never share a path.
  var shelfRoutes: [SidebarShelf: [Route]] = [:]
  /// One stack per service's page.
  var serviceRoutes: [ServicePage: [Route]] = [:]
#if os(iOS) || os(visionOS)
  /// The player that is up, presented over the whole app rather than pushed onto a stack
  /// (`PresentedPlayerHost`). Pushed, it was a black page of its own under AVKit's
  /// presentation: the tab bar hid with it, a swipe down showed black instead of the page
  /// fading in under the film, and closing slid that page off afterwards (Sasha,
  /// 2026-12-14, against the TV app, where the page and its tabs lie under the player).
  private(set) var presentedPlayer: Route?
#endif

  /// A shelf's stack, empty until first pushed. `routes(for:)` needs a key path, and a
  /// key path can't use `[key, default:]` (its autoclosure index isn't Hashable).
  subscript(shelf shelf: SidebarShelf) -> [Route] {
    get { shelfRoutes[shelf] ?? [] }
    set { shelfRoutes[shelf] = newValue }
  }

  subscript(savedTitles source: SavedTitlesSource) -> [Route] {
    get { savedTitlesRoutes[source] ?? [] }
    set { savedTitlesRoutes[source] = newValue }
  }

  subscript(service service: ServicePage) -> [Route] {
    get { serviceRoutes[service] ?? [] }
    set { serviceRoutes[service] = newValue }
  }

  /// Applied once when Search becomes active — genre / country / year from the
  /// item page land here so Search opens already filtered, titled, and labeled.
  var pendingSearch: PendingSearch?
  /// Applied once when the Catalog tab becomes active from a quick preset chip.
  var pendingCatalogFilter: LibraryFilter?
  /// Tab to restore when the user backs out of a filter-driven Search jump.
  private(set) var searchReturnTab: NavigationTabs?
#if os(macOS)
  /// Shared with the always-visible trailing toolbar search field (Finder/Photos style).
  /// What is typed: it feeds the drop-down alone.
  var macSearchFieldText = ""
  /// What the Search page answers: set by Return, «Показать все» or a recent query, never by
  /// typing (Sasha, 2026-12-23: the full search ran on every letter).
  private(set) var macSearchQuery = ""
  /// The genre or country a filter jump put into the field: the page shows that filter, not
  /// a search for the word. Here and not in the page, which goes away with its place.
  var macSearchFilterAnchor: String?
  /// The query emptied by leaving Search; Back to its results brings it back.
  @ObservationIgnored private var macLeftSearchQuery = ""
  /// Recent queries for the searchable suggestion menu (Photos-style dropdown) — the
  /// same `SearchHistory` every platform keeps and Settings › Storage clears.
  private(set) var macSearchRecents: [String] = SearchHistory.recent
  /// Where a typed query looks — the menu under the field's magnifier, as Notes has one
  /// (Sasha, 2026-12-06): everywhere (`nil`), titles, actors or directors. kino.pub's
  /// `field=`; the Search page hands it to its catalog.
  var macSearchField: SearchItemsRequest.Field?
#endif

#if os(macOS)
  /// Bumped instead of appending whenever `push` redirects a `.player` / `.trailerPlayer`
  /// route to the dedicated window (see `push`). `RootView` holds the `openWindow`
  /// environment action and observes this to actually raise that window — `NavigationState` is a
  /// model, not a view, so it cannot call `openWindow` itself. A fresh
  /// UUID on every redirect makes a repeat request for the same item still fire the
  /// observer.
  private(set) var playerWindowRequestID: UUID?
  /// The window's one Back / Forward history, across places and Search
  /// (`MacNavigationHistory`).
  let macHistory = MacNavigationHistory()
  /// ⌘K over this window.
  let macCommandPalette = MacCommandPalette()
#endif

#if DEBUG
  /// `-PIRATICInitialTab catalog|library|watching|tv|settings` opens on that tab (the simulator's
  /// remote is too unreliable to walk there for every check; on iPhone the simulator does
  /// not always take a tap on the tab bar). `-PIRATICInitialRoute history` then pushes
  /// History onto it.
  init() {
    switch UserDefaults.standard.string(forKey: "PIRATICInitialTab") {
    case "search": selectedTab = .search
    case "catalog": selectedTab = .catalog
    case "series": selectedTab = .series
    case "movies": selectedTab = .movies
    case "library": selectedTab = .library
    case "watching": selectedTab = .watchlist
    case "tv": selectedTab = .tv
    case "settings": selectedTab = .settings
    case "genres": selectedTab = .genres
    case "history": selectedTab = .recentlyWatched
    case "downloads": selectedTab = .downloads
    case "bookmarks": selectedTab = .bookmarks
    case let raw? where raw.hasPrefix("service:"):
      if let service = ServicePage(rawValue: String(raw.dropFirst("service:".count))) { selectedTab = .service(service) }
    case let raw? where raw.hasPrefix("bookmark:"):
      if let id = Int(raw.dropFirst("bookmark:".count)) { selectedTab = .bookmark(id) }
    default: break
    }
#if os(tvOS)
    shownTab = selectedTab
#endif
    if let route = UserDefaults.standard.string(forKey: "PIRATICInitialRoute"),
       route.hasPrefix("item:"), let id = Int(route.dropFirst("item:".count)),
       let keyPath = Self.routes(for: selectedTab) {
      self[keyPath: keyPath] = [.detailsById(id)]
    }
    // `collection:<id>` — a collection page (title as the API gives it once loaded).
    if let route = UserDefaults.standard.string(forKey: "PIRATICInitialRoute"),
       route.hasPrefix("collection:"), let id = Int(route.dropFirst("collection:".count)),
       let keyPath = Self.routes(for: selectedTab) {
      self[keyPath: keyPath] = [.collection(Collection(id: id, title: ""))]
    }
    // `service:<id>` — a service's page pushed, as from its card on Home.
    if let route = UserDefaults.standard.string(forKey: "PIRATICInitialRoute"),
       route.hasPrefix("service:"), let service = ServicePage(rawValue: String(route.dropFirst("service:".count))),
       let keyPath = Self.routes(for: selectedTab) {
      self[keyPath: keyPath] = [.homePlace(.service(service))]
    }
    if UserDefaults.standard.string(forKey: "PIRATICInitialRoute") == "history" {
      libraryRoutes = [.history]
    }
    // `downloads`: «Загружено» on the Library tab (with `-PIRATICDownloadsFixture YES`);
    // `downloads:<id>` a series' page in it (Mac: on the Downloads place).
    if let route = UserDefaults.standard.string(forKey: "PIRATICInitialRoute"), route.hasPrefix("downloads") {
      let series = Int(route.dropFirst("downloads:".count)).map { [Route.downloadedSeries($0)] } ?? []
      if selectedTab == .downloads {
        downloadsRoutes = series
      } else {
        libraryRoutes = [.downloads] + series
      }
    }
  }
#endif

  var canReturnFromSearch: Bool { searchReturnTab != nil }

  /// Drops every pushed route before a shell remount (language or launch-time
  /// feature flags). Keeps the selected tab so Settings stays under the loader.
  func clearStacksForShellRemount() {
    mainRoutes = []
    searchRoutes = []
    catalogRoutes = []
    moviesRoutes = []
    seriesRoutes = []
    collectionsRoutes = []
    tvRoutes = []
    libraryRoutes = []
    savedTitlesRoutes = [:]
    watchlistRoutes = []
    recentlyWatchedRoutes = []
    bookmarksRoutes = []
    downloadsRoutes = []
    continueWatchingRoutes = []
    genresRoutes = []
    shelfRoutes = [:]
    serviceRoutes = [:]
#if os(tvOS)
    parkedRoutes = [:]
#endif
    pendingSearch = nil
    pendingCatalogFilter = nil
    searchReturnTab = nil
#if os(macOS)
    clearMacSearch()
#endif
  }

  /// Switch to Search with a filter already selected (and the stack at root).
  func openSearch(filter: LibraryFilter, title: String) {
    if selectedTab != .search {
      searchReturnTab = selectedTab
    }
    pendingSearch = PendingSearch(filter: filter, title: title)
    searchRoutes = []
#if os(macOS)
    macSearchFieldText = title
    macSearchQuery = title
    macSearchFilterAnchor = title
    rememberMacSearchRecent(title)
#endif
#if os(tvOS)
    parkedRoutes[.search] = nil
#endif
    selectedTab = .search
  }

  /// Switch to Catalog with a filter already selected if the Catalog tab is visible;
  /// otherwise falls back to `openSearch`.
  @MainActor
  func openCatalog(filter: LibraryFilter, title: String) {
    if SectionVisibilityStore.shared.isTabVisible("catalog") {
      pendingCatalogFilter = filter
      catalogRoutes = []
#if os(tvOS)
      parkedRoutes[.catalog] = nil
#endif
      selectedTab = .catalog
    } else {
      openSearch(filter: filter, title: title)
    }
  }

  /// Focus the search surface (toolbar field / Search tab) without a preselected filter.
  func enterSearch() {
    if selectedTab != .search {
      searchReturnTab = selectedTab
    }
    selectedTab = .search
  }

#if os(macOS)
  /// Return and «Показать все»: the results of what is typed, over whatever page is open. A
  /// title opened from Search sits on Search's own stack, and Return over it did nothing
  /// while that stack stayed (2026-12-23).
  func submitToolbarSearch() {
    let query = macSearchFieldText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return }
    rememberMacSearchRecent(query)
    macSearchQuery = query
    enterSearch()
    popToRoot(for: .search)
  }

  /// Typing leaves the page alone; only an emptied field empties the results under it.
  func toolbarSearchTextChanged() {
    guard macSearchFieldText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          selectedTab == .search, searchRoutes.isEmpty, !macSearchQuery.isEmpty else { return }
    macSearchQuery = ""
  }

  /// Another place picked in the sidebar, or reached with Back or Forward: the field empties,
  /// as the App Store's does (Sasha, 2026-12-23). A title opened from the results keeps it.
  func leaveSearch() {
    if !macSearchQuery.isEmpty { macLeftSearchQuery = macSearchQuery }
    macSearchFieldText = ""
    macSearchQuery = ""
  }

  /// Back or Forward to the results left for another place: they need their query.
  func restoreLeftSearch() {
    guard macSearchQuery.isEmpty, !macLeftSearchQuery.isEmpty else { return }
    macSearchQuery = macLeftSearchQuery
    macSearchFieldText = macLeftSearchQuery
  }

  /// A page opened from the drop-down goes over the place on screen, as a click on a card
  /// there does; Back returns to it.
  @MainActor
  func openFromSearchField(_ route: Route) {
    if !hasStack(selectedTab) { enterSearch() }
    push(route)
  }

  private func clearMacSearch() {
    macSearchFieldText = ""
    macSearchQuery = ""
    macSearchFilterAnchor = nil
  }

  func clearMacSearchRecents() {
    SearchHistory.clear()
    macSearchRecents = []
  }

  /// Settings › Storage may have cleared the list while the field was idle.
  func reloadMacSearchRecents() {
    let stored = SearchHistory.recent
    if stored != macSearchRecents { macSearchRecents = stored }
  }

  private func rememberMacSearchRecent(_ raw: String) {
    rememberSearchQuery(raw)
  }
#endif

  /// A query the user acted on — Return, or a quick result picked from the drop-down
  /// (since #365 the usual way, and it was never written down, so Recents stopped
  /// growing). Untouched typing is not remembered.
  func rememberSearchQuery(_ raw: String) {
    SearchHistory.record(raw)
#if os(macOS)
    macSearchRecents = SearchHistory.recent
#endif
  }

  /// Leave Search and restore the tab the filter jump came from.
  func returnFromSearch() {
    guard let tab = searchReturnTab else {
      selectedTab = .home
#if os(macOS)
      clearMacSearch()
#endif
      return
    }
    searchReturnTab = nil
    pendingSearch = nil
#if os(macOS)
    clearMacSearch()
#endif
    selectedTab = tab
  }

  /// Leave Search for an explicit browse tab (toolbar tab click while Search is up).
  func selectBrowseTab(_ tab: NavigationTabs) {
    searchReturnTab = nil
    pendingSearch = nil
#if os(tvOS)
    // Emptied by the switch itself, so a title open in Search is off the screen before the
    // place changes (`shownTab`); then forgotten, as on every platform.
    selectedTab = tab
    searchRoutes = []
    parkedRoutes[.search] = nil
#else
    searchRoutes = []
#if os(macOS)
    clearMacSearch()
#endif
    selectedTab = tab
#endif
  }

  /// Which array backs which tab. One table, because `push` and `popToRoot` used to
  /// carry a `switch` each over the same ten cases — two places to forget a tab in.
  /// `.settings` has no shared stack: tvOS Settings owns a local `NavigationPath`.
  private static func routes(for tab: NavigationTabs) -> ReferenceWritableKeyPath<NavigationState, [Route]>? {
    switch tab {
    case .search: \.searchRoutes
    case .home: \.mainRoutes
    case .catalog: \.catalogRoutes
    case .movies: \.moviesRoutes
    case .series: \.seriesRoutes
    case .collections, .collectionsGroup: \.collectionsRoutes
    case .tv: \.tvRoutes
    case .library: \.libraryRoutes
    case .watchlist: \.watchlistRoutes
    case .recentlyWatched: \.recentlyWatchedRoutes
    case .bookmarks, .bookmark: \.bookmarksRoutes
    case .savedTitles(let source): \.[savedTitles: source]
    case .downloads: \.downloadsRoutes
    case .continueWatching, .continueWatchingKind: \.continueWatchingRoutes
    case .genres: \.genresRoutes
    case .shelf(let shelf): \.[shelf: shelf]
    case .service(let service): \.[service: service]
    case .settings: nil
    }
  }

#if os(tvOS)
  /// The picture in front: the selected tab's top title, read from the path itself, so it
  /// changes on Select and on Menu — before any transition (`PageBackdropStage`).
  var backdropFront: String? {
    Route.backdropFront(of: self[path: selectedTab])
  }

  /// Every title any tab's path still holds; the stage forgets the rest.
  var backdropLiveKeys: Set<String> {
    let paths = [searchRoutes, mainRoutes, catalogRoutes, moviesRoutes, seriesRoutes,
                 collectionsRoutes, tvRoutes, libraryRoutes,
                 watchlistRoutes, recentlyWatchedRoutes, bookmarksRoutes, downloadsRoutes]
      + Array(serviceRoutes.values) + Array(savedTitlesRoutes.values) + Array(parkedRoutes.values)
    return paths.reduce(into: Set<String>()) { $0.formUnion(Route.backdropKeys(in: $1)) }
  }
#endif

  /// Before `tab` is picked: pages another place left on the path they share go, so a
  /// bookmark folder never opens on a title pushed from a different one.
  func popPagesOfAnotherPlace(before tab: NavigationTabs) {
    guard let path = Self.routes(for: tab), let last = lastPlaces[path], last != tab else { return }
    popToRoot(for: last)
  }

  /// Whether a tab has a stack a route can be pushed on — Settings does not.
  func hasStack(_ tab: NavigationTabs) -> Bool {
    Self.routes(for: tab) != nil
  }

  /// A tab's path, bound by `path(for:)`. A key path, not a `Binding(get:set:)`: a closure binding is a new
  /// location every time the stack's parent is evaluated, so SwiftUI saw a "changed" path
  /// on each pass and updated the stack's bound path and destination registry several
  /// times in one frame (`Update NavigationAuthority bound path tried to update multiple
  /// times per frame`). A key path into this object compares equal from pass to pass.
  /// A tab with no shared stack reads empty and ignores writes — see `routes(for:)`.
  subscript(path tab: NavigationTabs) -> [Route] {
    get {
      guard let keyPath = Self.routes(for: tab) else { return [] }
      return self[keyPath: keyPath]
    }
    set {
      guard let keyPath = Self.routes(for: tab) else { return }
      let routes = newValue
      // A section's stack torn down on leaving it writes back an empty path; that is
      // not the viewer going back. Its titles stay for the next visit (Sasha,
      // 2026-10-31: a title opened in Search was gone).
      if routes.isEmpty, tab.stackTab != selectedTab.stackTab, !self[keyPath: keyPath].isEmpty { return }
#if os(macOS)
      if routes.isEmpty, let arrivingTab, tab.stackTab == arrivingTab.stackTab, !self[keyPath: keyPath].isEmpty {
        refusedPops += 1
        return
      }
#endif
      guard self[keyPath: keyPath] != routes else { return }
      let previous = self[keyPath: keyPath]
      self[keyPath: keyPath] = routes
      if PerfSignpost.page.isEnabled,
         routes.count > previous.count,
         let id = routes.last?.detailsItemID {
        PerfSignpost.beginTitleOpen(id: "\(id)")
      }
      let ids = MediaItemModelCache.itemIDs(in: routes)
      MainActor.assumeIsolated {
        MediaItemModelCache.shared.keep(only: ids, on: tab)
      }
    }
  }

  /// The path a tab's `NavigationStack` binds to — the key-path binding above.
  func path(for tab: NavigationTabs) -> Binding<[Route]> {
    Bindable(self)[path: tab]
  }

  /// Takes every player route off every stack, and whatever was pushed above one. Called
  /// before a page that comes from outside the app (a notification, Spotlight, Siri) is
  /// put on a stack (`PlayerExit`): a player left on another tab's stack stayed
  /// presented over the app, and one left under the new page hid the tab bar for good.
  func removePlayerRoutes() {
    let stacks: [ReferenceWritableKeyPath<NavigationState, [Route]>] = [
      \.searchRoutes, \.mainRoutes, \.catalogRoutes, \.moviesRoutes, \.seriesRoutes,
      \.collectionsRoutes, \.tvRoutes, \.libraryRoutes, \.watchlistRoutes,
      \.recentlyWatchedRoutes, \.bookmarksRoutes, \.downloadsRoutes,
      \.continueWatchingRoutes, \.genresRoutes,
    ] + shelfRoutes.keys.map { shelf -> ReferenceWritableKeyPath<NavigationState, [Route]> in
      \.[shelf: shelf]
    } + serviceRoutes.keys.map { service -> ReferenceWritableKeyPath<NavigationState, [Route]> in
      \.[service: service]
    }
    let savedStacks = savedTitlesRoutes.keys.map { source -> ReferenceWritableKeyPath<NavigationState, [Route]> in
      \.[savedTitles: source]
    }
    for keyPath in stacks + savedStacks {
      guard let first = self[keyPath: keyPath].firstIndex(where: \.isPlayerRoute) else { continue }
      self[keyPath: keyPath] = Array(self[keyPath: keyPath][..<first])
    }
#if os(iOS) || os(visionOS)
    presentedPlayer = nil
#endif
  }

#if os(iOS) || os(visionOS)
  /// Puts a player up over the app, in place of whatever player was up. Its stream is
  /// already the session's: started by `showPlayer`, or back from Picture in Picture.
  func presentPlayer(_ route: Route) {
    presentedPlayer = route
  }

  /// The player for `route` is gone (Done, a swipe down, the end of the film, Picture in
  /// Picture). A newer player that already took its place stays.
  func playerDidClose(_ route: Route) {
    guard presentedPlayer == route else { return }
    presentedPlayer = nil
  }
#endif

  /// Leaves the player and keeps the page it was opened from.
  ///
  /// SwiftUI `dismiss` from the player is the nearest presentation, not "pop one route".
  /// On tvOS `.sidebarAdaptable` the title and the player sit in one overlay above the
  /// sidebar place: `dismiss()` takes that overlay down, and the viewer lands on the
  /// place's root (Subscriptions, Home, Search…) even though Play was pressed on the
  /// title. Picture in Picture and the end of an episode both went through that
  /// `dismiss`. The bound path is the stack — drop only trailing player routes so the
  /// title stays. iOS / visionOS present the player over the app (`presentedPlayer`).
  func dismissPlayer() {
#if os(iOS) || os(visionOS)
    presentedPlayer = nil
#else
    popTrailingPlayerRoutes(from: selectedTab)
#endif
  }

  /// Drops player routes from the end of `tab`'s stack. Anything under them stays.
  func popTrailingPlayerRoutes(from tab: NavigationTabs) {
    var routes = self[path: tab]
    guard routes.last?.isPlayerRoute == true else { return }
    while let last = routes.last, last.isPlayerRoute { routes.removeLast() }
    self[path: tab] = routes
#if os(tvOS)
    // `TabView` re-applies the current tab when a covering player leaves. That write
    // is not a second click on the sidebar row — swallowing it keeps the title.
    ignoreReselectUntil = Date().addingTimeInterval(Self.playerLeaveReselectGrace)
#endif
  }

#if os(tvOS)
  /// Until this moment, `reselect` is a no-op. Leaving the player (PiP, the end of an
  /// episode) on the sidebar overlay re-applies the current tab, and that used to
  /// `popToRoot` the title the player was sitting on.
  private var ignoreReselectUntil: Date?
  private static let playerLeaveReselectGrace: TimeInterval = 1
#endif

  /// Clears the selected tab's stack so a second click on the same tab
  /// returns to that tab's root (Apple Music / Apple TV behaviour).
  func popToRoot(for tab: NavigationTabs) {
    guard let keyPath = Self.routes(for: tab) else { return }
    self[keyPath: keyPath] = []
#if os(tvOS)
    parkedRoutes[tab] = nil
#endif
    MainActor.assumeIsolated {
      MediaItemModelCache.shared.keep(only: [], on: tab)
    }
  }

  /// Bumped per section when it is chosen again at its root; its page scrolls to the top
  /// (`scrollToTopRequest`).
  private(set) var scrollToTopRequests: [NavigationTabs: Int] = [:]

  /// The shown section chosen again — its tab, its sidebar row: back to its root, and at
  /// the root to the top of the page, as Apple's tab bars do (Sasha, 2026-10-31).
  func reselect(_ tab: NavigationTabs) {
#if os(tvOS)
    if let until = ignoreReselectUntil, Date() < until { return }
    ignoreReselectUntil = nil
#endif
    if let keyPath = Self.routes(for: tab), !self[keyPath: keyPath].isEmpty {
      popToRoot(for: tab)
    } else {
      scrollToTopRequests[tab.stackTab, default: 0] += 1
    }
  }

  /// Appends onto the selected tab's navigation stack (context-menu Play, etc.).
  ///
  /// `.player` / `.trailerPlayer` never join that stack on macOS — the player is always
  /// its own window there (see `ROADMAP.md`, "macOS
  /// presentation"). Every push-based Play entry point (card context menus, etc.) goes
  /// through this one function, so redirecting here covers all of them without having to
  /// track down each call site individually.
  @MainActor
  func push(_ route: Route) {
#if os(macOS)
    if case .player(let item, let token) = route {
      // The window comes up once the stream is ready, the spinner on the card meanwhile.
      PlaybackLauncher.shared.launch(item: item, mode: .media, token: nil, cardTicket: token,
                                     navigation: self) { [weak self] in
        self?.showPlayer(route)
      }
      return
    }
#else
    // A film's player is pushed once its stream is ready (`PlaybackLauncher`): the card
    // shows a spinner meanwhile, and leaving the page drops the wait — no player turns up
    // late over another page, none stacks on another.
    if case .player(let item, let token) = route {
      PlaybackLauncher.shared.launch(item: item, mode: .media, token: token, cardTicket: token,
                                     navigation: self) { [weak self] in
        self?.showPlayer(route)
      }
      return
    }
#endif
    if route.isPlayerRoute {
      showPlayer(route)
    } else {
      append(route)
    }
  }

  /// Starts a player route's stream and puts its screen up. The one place a player goes up
  /// from: the screen only looks its stream up (`ClaimedPlayer`), so a route put on a stack
  /// any other way has nothing to show. `tab`: whose stack takes it on Apple TV — the
  /// selected one by default.
  @MainActor
  func showPlayer(_ route: Route, on tab: NavigationTabs? = nil) {
#if os(macOS)
    guard let play = route.playerRequest else { return }
    PlaybackWindowState.shared.show(item: play.item, mode: play.mode, from: self)
    playerWindowRequestID = UUID()
#else
#if os(tvOS)
    // No stack, no screen: Settings puts its own up (`PlayerCasesView`). Started anyway,
    // the film would only be heard.
    guard hasStack(tab ?? selectedTab) else {
      Logger.app.error("Player: \(String(describing: tab ?? self.selectedTab), privacy: .public) has no stack to show it on")
      PlaybackSession.shared.discardPrewarm()
      return
    }
    PlaybackSession.shared.begin(route)
    append(route, on: tab)
#else
    PlaybackSession.shared.begin(route)
    presentPlayer(route)
#endif
#endif
  }

  /// The player for a video a list's row has already prepared (`VersionRowLoader`): goes up
  /// at once, and takes the waiting stream by its token.
  @MainActor
  func openPrepared(_ video: PreparedVideo) {
#if os(macOS)
    // `open`, not `show`: `show` only fills the player window, it does not bring it up, so
    // «Кинопаб» did nothing unless a film was already playing (Sasha 2026-12-15).
    PlaybackWindowState.shared.open(item: video.item, mode: video.mode, from: self)
#else
    guard let token = video.token else { return }
    showPlayer(video.mode == .media ? .player(video.item, token: token) : .trailerPlayer(video.item, token: token))
#endif
  }

  @MainActor
  private func append(_ route: Route, on tab: NavigationTabs? = nil) {
    guard let keyPath = Self.routes(for: tab ?? selectedTab) else { return }
    self[keyPath: keyPath].append(route)
    if PerfSignpost.page.isEnabled, let id = route.detailsItemID {
      PerfSignpost.beginTitleOpen(id: "\(id)")
    }
  }
}

extension View {
  /// Sibling `NavigationStack`s in one column can steal `NavigationLink`s when multiple
  /// tab roots stay mounted. Only the selected tab may expose a stack; classic tab bars
  /// already isolate content on most platforms. Keep the root mounted so `@StateObject`
  /// catalogs survive switches.
  ///
  /// `selected` is read on the Mac alone: read elsewhere for nothing, it ran every tab's
  /// stack again with each change of tab.
  @ViewBuilder
  func navigationStackActive(for tab: NavigationTabs,
                             selected: @autoclosure () -> NavigationTabs) -> some View {
#if os(macOS)
    if selected().stackTab == tab.stackTab {
      self
    }
#else
    self
#endif
  }
}

#if os(macOS)
extension View {
  /// The legacy chrome's field (`macLegacySearchChrome`): in the toolbar of the Search page
  /// alone, beside a «Поиск» row in the sidebar. Without the legacy chrome the field is at
  /// the top of the sidebar (`macSidebarSearch`) and this does nothing.
  func macToolbarSearch() -> some View {
    modifier(MacToolbarSearchModifier())
  }

  /// The Mac's search field at the top of the sidebar, as System Settings and Infuse have
  /// it. Neither a click nor typing changes the page: the drop-down under the field shows
  /// quick results, Return or its «Показать все» opens the Search page (Sasha, 2026-12-23;
  /// until then the page opened on the first letter). Its magnifier carries
  /// Notes' menu: where the query looks (`macSearchField`).
  func macSidebarSearch() -> some View {
    modifier(MacSearchField(inSidebar: true))
  }
}

private struct MacToolbarSearchModifier: ViewModifier {
  @Environment(NavigationState.self) private var navigationState

  func body(content: Content) -> some View {
    if FeatureFlags.macSidebarEnabled && !FeatureFlags.macLegacySearchChrome {
      content
    } else if FeatureFlags.macSidebarEnabled && navigationState.selectedTab != .search {
      content
    } else {
      content.modifier(MacSearchField(inSidebar: false))
    }
  }
}

/// The one search field, wherever it sits: its suggestions, recents, and what typing and
/// Return do.
private struct MacSearchField: ViewModifier {
  let inSidebar: Bool
  @Environment(NavigationState.self) private var navigationState
  @EnvironmentObject private var authState: AuthState
  @FocusState private var isFocused: Bool
  @State private var returnKey = MacSearchReturnKey()
  @State private var dropDown = MacSearchDropDown()

  private var sections: [MacSearchSection] {
    MacSearchSection.current(navigationState, signedIn: authState.phase == .signedIn,
                             close: { close() }, submit: { submit() })
  }

  /// What the person types; `fieldTextChanged` tells it from the app's own changes.
  private var typedText: Binding<String> {
    Binding {
      navigationState.macSearchFieldText
    } set: { text in
      returnKey.typedText = text
      navigationState.macSearchFieldText = text
    }
  }

  /// SwiftUI focuses the field and opens its drop-down whenever the app changes the text
  /// (a sidebar place empties it, Back restores it; probed on macOS 27, Xcode 27.3).
  /// That focus comes within this update and is given back as it comes. Never ahead of it:
  /// `isFocused = false` on an unfocused field waits, and takes the focus at the next letter.
  private func fieldTextChanged(to text: String) {
    guard text != returnKey.typedText else { return }
    returnKey.typedText = text
    if isFocused { isFocused = false }
    returnKey.refusesFocus = true
    DispatchQueue.main.async { returnKey.refusesFocus = false }
  }

  /// A row was picked or the query submitted: the drop-down goes with the field's focus.
  private func close() {
    isFocused = false
  }

  private func submit() {
    close()
    navigationState.submitToolbarSearch()
  }

  func body(content: Content) -> some View {
    content
      // Probe: `.toolbar` = compact trailing field beside `.tabBarOnly` tabs (Finder/Photos).
      // `.automatic` / no placement on this shell can still stretch; `.toolbarPrincipal` is the giant center field.
      .searchable(
        text: typedText,
        placement: inSidebar ? .sidebar : .toolbar,
        prompt: "Search"
      )
      .modifier(MacSystemSearchSuggestions(sections: MacSearchDropDown.usesSystemList ? sections : []))
      .onChange(of: navigationState.macSearchFieldText) { _, text in
        fieldTextChanged(to: text)
        dropDown.textChanged()
        navigationState.toolbarSearchTextChanged()
        SearchSuggestions.shared.update(query: text, signedIn: authState.phase == .signedIn)
      }
      .task {
        TitleSearch.shared.loadTrending()
        // `-PIRATICSearchQuery <text>`: open on Search with that query (headless checks).
        if let query = DebugLaunch.searchQuery, navigationState.macSearchFieldText.isEmpty {
          navigationState.macSearchFieldText = query
          navigationState.submitToolbarSearch()
        }
      }
      // No `onSubmit(of: .search)`: it runs for every picked row too (`MacSearchReturnKey`).
      .searchFocused($isFocused)
      // A click into the field opens nothing but its drop-down.
      .onChange(of: isFocused) { _, focused in
        if focused, returnKey.refusesFocus {
          isFocused = false
          return
        }
        if focused { navigationState.reloadMacSearchRecents() }
        if MacSearchDropDown.usesSystemList {
          returnKey.watch(focused) { submit() }
        } else if focused {
          dropDown.begin { submit() }
        } else {
          dropDown.end()
        }
      }
      .onDisappear {
        returnKey.watch(false) {}
        dropDown.end()
      }
      .background {
        if !MacSearchDropDown.usesSystemList {
          MacSearchDropDownAnchor(dropDown: dropDown, sections: sections)
        }
      }
      // Notes' magnifier menu: where the query looks.
      .background {
        MacSearchFieldMenu(field: navigationState.macSearchField,
                           onPick: { navigationState.macSearchField = $0 })
      }
  }
}

// MARK: - Return over the drop-down (adapter)

/// Adapter — `onSubmit(of: .search)` cannot tell a search from a pick (probed on macOS 27,
/// Xcode 27.3). With the drop-down open and no row highlighted SwiftUI spends Return on
/// closing it and never calls it: only a second Return searched (Sasha, 2026-12-23: «ентер не
/// спасает»). For a row picked by click or Return it runs beside the row's action, so the
/// Search page opened first (Sasha, 2026-12-25). So Return submits from here: the key still
/// goes to SwiftUI, and with a row highlighted it is that row's alone.
/// Expires when `onSubmit` runs for each Return without a row, and only then. The app's own
/// drop-down (`MacSearchDropDown`) reads its keys itself.
@MainActor
private final class MacSearchReturnKey {
  /// The field's text as last typed, or as the app last set it.
  var typedText = ""
  /// The app has just changed the text: the focus SwiftUI gives the field is not the person's.
  var refusesFocus = false
  private var monitor: Any?

  func watch(_ focused: Bool, submit: @escaping () -> Void) {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    guard focused else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      // Return, the keypad's Enter; an input method's own Return accepts its text.
      guard event.keyCode == 36 || event.keyCode == 76, let window = event.window,
            let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
            editor.delegate is NSSearchField, !editor.hasMarkedText(),
            !Self.hasHighlightedRow(under: window) else { return event }
      DispatchQueue.main.async { submit() }
      return event
    }
  }

  /// The drop-down is a child window with a list; the mouse and the arrows both highlight a
  /// row by selecting it there.
  private static func hasHighlightedRow(under window: NSWindow) -> Bool {
    (window.childWindows ?? []).contains { child in
      child.isVisible && (child.contentView.flatMap(firstTable(in:))?.selectedRow ?? -1) >= 0
    }
  }

  private static func firstTable(in view: NSView) -> NSTableView? {
    if let table = view as? NSTableView { return table }
    for subview in view.subviews {
      if let table = firstTable(in: subview) { return table }
    }
    return nil
  }
}

extension NSWindow {
  /// The field `.searchable` made, in the toolbar or in the sidebar. Not the cast page's own.
  var appSearchField: NSSearchField? {
    toolbar?.items
      .compactMap { ($0 as? NSSearchToolbarItem)?.searchField }
      .first { !($0 is MacToolbarSearchField.Field) }
      ?? contentView.flatMap(Self.firstSearchField(in:))
  }

  private static func firstSearchField(in view: NSView) -> NSSearchField? {
    if let field = view as? NSSearchField, !(field is MacToolbarSearchField.Field) { return field }
    for subview in view.subviews {
      if let field = firstSearchField(in: subview) { return field }
    }
    return nil
  }
}

// MARK: - Magnifier menu (adapter)

/// Adapter — SwiftUI's `.searchable` has no way to give the Mac field the menu Notes has
/// under its magnifier («Q⌄»); `.searchScopes` draws a scope bar instead. The field
/// `.searchable` makes is an `NSSearchField` (in the sidebar, or an `NSSearchToolbarItem`'s
/// in the toolbar; probed on macOS 27, Xcode 27.3); its `searchMenuTemplate` is that menu.
/// Looked up in the window each update, as SwiftUI may make the field again. Only the
/// app's search field: the cast page's own (`MacToolbarSearchField`) is tagged out.
/// Expires when SwiftUI offers a search menu of its own.
private struct MacSearchFieldMenu: NSViewRepresentable {
  let field: SearchItemsRequest.Field?
  let onPick: (SearchItemsRequest.Field?) -> Void

  /// kino.pub's `field=`: everywhere, then one field each. The words tvOS's chip uses.
  static let options: [(field: SearchItemsRequest.Field?, titleKey: String)] = [
    (nil, "Scope_Everywhere"), (.title, "Scope_TitlesOnly"),
    (.cast, "Scope_InActors"), (.director, "Scope_InDirectors"),
  ]

  @MainActor final class Coordinator: NSObject {
    var onPick: (SearchItemsRequest.Field?) -> Void = { _ in }
    var field: SearchItemsRequest.Field?

    /// What the field wears now: the menu is made again only for another field or another tick.
    private weak var dressedField: NSSearchField?
    private var dressedChoice: SearchItemsRequest.Field??

    func apply(in window: NSWindow?) {
      guard let searchField = window?.appSearchField else { return }
      if searchField === dressedField, dressedChoice == .some(field), searchField.searchMenuTemplate != nil { return }
      let hadMenu = searchField.searchMenuTemplate != nil
      let menu = NSMenu()
      for (index, option) in MacSearchFieldMenu.options.enumerated() {
        let item = NSMenuItem(title: option.titleKey.localized, action: #selector(pick(_:)), keyEquivalent: "")
        item.target = self
        item.tag = index
        item.state = option.field == field ? .on : .off
        menu.addItem(item)
      }
      searchField.searchMenuTemplate = menu
      dressedField = searchField
      dressedChoice = .some(field)
      // The magnifier grows a chevron with its first menu, and the prompt kept its old
      // place, flush against the chevron, until the field's first focus (Sasha,
      // 2026-12-30). A layout pass moves it: one is enough on macOS 27; on 26 the first
      // only widens the magnifier and the second moves the prompt (probed on 26.7, 27.0.1).
      if !hadMenu {
        searchField.needsLayout = true
        searchField.layoutSubtreeIfNeeded()
        searchField.needsLayout = true
      }
    }

    @objc func pick(_ item: NSMenuItem) {
      guard MacSearchFieldMenu.options.indices.contains(item.tag) else { return }
      onPick(MacSearchFieldMenu.options[item.tag].field)
    }
  }

  final class WindowProbe: NSView {
    weak var coordinator: Coordinator?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      // The toolbar's items arrive a turn after the window does.
      DispatchQueue.main.async { [weak self] in self?.coordinator?.apply(in: self?.window) }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> WindowProbe {
    let view = WindowProbe()
    view.coordinator = context.coordinator
    return view
  }

  func updateNSView(_ view: WindowProbe, context: Context) {
    let coordinator = context.coordinator
    coordinator.onPick = onPick
    coordinator.field = field
    DispatchQueue.main.async { [weak view] in coordinator.apply(in: view?.window) }
  }
}

// MARK: - A page's own toolbar field

/// A search field in a page's toolbar that filters that page alone — the cast list's
/// «Поиск по составу», as Music's «Find in Artists» (Sasha, 2026-12-06: «поиск будет в
/// тулбаре для актеров тока»). An `NSSearchField` of its own, not `.searchable`: the window
/// already has one (the sidebar's), and a second `.searchable` took its prompt and sent the
/// typing into catalogue Search.
struct MacToolbarSearchField: NSViewRepresentable {
  final class Field: NSSearchField {}

  let prompt: String
  @Binding var text: String

  final class Coordinator: NSObject, NSSearchFieldDelegate {
    var text: Binding<String>
    init(text: Binding<String>) { self.text = text }

    func controlTextDidChange(_ note: Notification) {
      guard let field = note.object as? NSSearchField else { return }
      text.wrappedValue = field.stringValue
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

  func makeNSView(context: Context) -> Field {
    let field = Field()
    field.placeholderString = prompt
    field.delegate = context.coordinator
    field.sendsSearchStringImmediately = true
    // The width the window's own toolbar search fields start at.
    field.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
    return field
  }

  func updateNSView(_ field: Field, context: Context) {
    context.coordinator.text = $text
    if field.stringValue != text { field.stringValue = text }
    field.placeholderString = prompt
  }
}
#endif
