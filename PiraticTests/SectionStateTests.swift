//
//  SectionStateTests.swift
//  PiraticTests
//
//  Switching sections keeps what each had (Sasha, 2026-10-31): a title opened in Search is
//  still there after a visit to Home, and Home's model — its banner — is the same one.
//

import XCTest
import Combine
import Observation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI
@testable import Piratic

@MainActor
final class SectionStateTests: XCTestCase {

  /// A section's stack torn down on leaving it writes back an empty path; the titles stay.
  func testLeavingASectionKeepsItsStack() {
    let navigation = NavigationState()
    navigation.selectedTab = .search
    navigation.path(for: .search).wrappedValue = [.detailsById(19288)]

    navigation.selectedTab = .home
    navigation.path(for: .search).wrappedValue = []   // the hidden stack's teardown

    navigation.selectedTab = .search
    XCTAssertEqual(navigation.searchRoutes.count, 1)
  }

#if os(macOS)
  /// Signed in, the Mac has no page behind the guest's «Закладки»: a launch that came back
  /// to it was an empty window (Sasha, 2026-12-25).
  func testGuestBookmarksAreNoPlaceOnceSignedIn() {
    XCTAssertTrue(TabsNavigationView.isGuestOnlyPlace(.bookmarks, hasSource: true))
    XCTAssertFalse(TabsNavigationView.isGuestOnlyPlace(.bookmarks, hasSource: false))
    XCTAssertFalse(TabsNavigationView.isGuestOnlyPlace(.bookmark(7), hasSource: true))
    XCTAssertFalse(TabsNavigationView.isGuestOnlyPlace(.home, hasSource: true))
  }
#endif

  /// Going back on the section on screen still empties it.
  func testBackOnTheShownSectionStillPops() {
    let navigation = NavigationState()
    navigation.selectedTab = .search
    navigation.path(for: .search).wrappedValue = [.detailsById(19288)]
#if os(macOS)
    navigation.pageDidAppear()
#endif
    navigation.path(for: .search).wrappedValue = []
    XCTAssertTrue(navigation.searchRoutes.isEmpty)
  }

#if os(macOS)
  /// The split view empties the stack it finds after a switch of places: a title that came
  /// with the switch (Handoff, Back, the place's own) stays, and its stack is made anew.
  func testATitleThatCameWithItsPlaceIsNotPoppedBeforeItIsShown() {
    let navigation = NavigationState()
    navigation.selectedTab = .bookmark(7)
    navigation.selectBrowseTab(.home)
    navigation.mainRoutes = [.detailsById(1)]

    navigation.path(for: .home).wrappedValue = []   // the split view's
    XCTAssertEqual(navigation.mainRoutes, [.detailsById(1)])
    XCTAssertEqual(navigation.refusedPops, 1)

    navigation.pageDidAppear()
    navigation.path(for: .home).wrappedValue = []   // the viewer's
    XCTAssertTrue(navigation.mainRoutes.isEmpty)
    XCTAssertEqual(navigation.refusedPops, 1)
  }

  /// Back to another place's root empties that place's path at once.
  func testBackToTheRootOfAnotherPlaceIsNotRefused() {
    let navigation = NavigationState()
    navigation.mainRoutes = [.detailsById(1)]
    navigation.selectedTab = .movies
    navigation.restore(NavigationLocation(tab: .home, path: []))
    XCTAssertTrue(navigation.mainRoutes.isEmpty)
  }
#endif

  /// The bookmark folders share one path: a title opened in one is not the next one's.
  func testAnotherFolderOpensAtItsRoot() {
    let navigation = NavigationState()
    navigation.selectedTab = .bookmark(7)
    navigation.bookmarksRoutes = [.detailsById(1)]
    navigation.selectedTab = .home

    navigation.popPagesOfAnotherPlace(before: .bookmark(7))
    XCTAssertEqual(navigation.bookmarksRoutes.count, 1)
    navigation.popPagesOfAnotherPlace(before: .bookmark(8))
    XCTAssertTrue(navigation.bookmarksRoutes.isEmpty)
  }

#if os(tvOS)
  private func withNavigationStyle(_ style: TVNavigationStyle, _ body: () -> Void) {
    let defaults = UserDefaults.standard
    let old = defaults.string(forKey: TVNavigationStyle.storageKey)
    defaults.set(style.rawValue, forKey: TVNavigationStyle.storageKey)
    defer { defaults.set(old, forKey: TVNavigationStyle.storageKey) }
    body()
  }

  /// The sidebar draws a pushed page over every place: the title leaves the path first, the
  /// shell follows, and the title is back with its place (Sasha, 2026-12-25).
  func testTheSidebarParksATitleAndBringsItBack() {
    withNavigationStyle(.sidebar) {
      let navigation = NavigationState()
      navigation.mainRoutes = [.detailsById(1)]

      navigation.selectedTab = .settings
      XCTAssertTrue(navigation.mainRoutes.isEmpty)
      XCTAssertEqual(navigation.shownTab, .home, "the shell moved before the title was gone")
      navigation.showSelectedPlace()
      XCTAssertEqual(navigation.shownTab, .settings)
      navigation.shownPlaceDidAppear()

      navigation.selectedTab = .home
      XCTAssertEqual(navigation.shownTab, .home, "nothing to wait for on Settings")
      navigation.shownPlaceDidAppear()
      XCTAssertEqual(navigation.mainRoutes, [.detailsById(1)])
    }
  }

  /// A link's page wins over the parked one; choosing the row again still goes to the root.
  func testALinkAndTheRootWinOverAParkedTitle() {
    withNavigationStyle(.sidebar) {
      let navigation = NavigationState()
      navigation.mainRoutes = [.detailsById(1)]
      navigation.selectedTab = .movies
      navigation.showSelectedPlace()
      navigation.selectBrowseTab(.home)
      navigation.mainRoutes = [.detailsById(2)]
      navigation.shownPlaceDidAppear()
      XCTAssertEqual(navigation.mainRoutes, [.detailsById(2)])

      navigation.reselect(.home)
      navigation.shownPlaceDidAppear()
      XCTAssertTrue(navigation.mainRoutes.isEmpty)
    }
  }

  /// Leaving Search for a place forgets its title, but still takes it off the screen first.
  func testASearchTitleIsForgottenOnLeavingForAPlace() {
    withNavigationStyle(.sidebar) {
      let navigation = NavigationState()
      navigation.enterSearch()
      navigation.searchRoutes = [.detailsById(1)]
      navigation.selectBrowseTab(.home)
      XCTAssertEqual(navigation.shownTab, .search)
      navigation.showSelectedPlace()
      navigation.enterSearch()
      navigation.shownPlaceDidAppear()
      XCTAssertTrue(navigation.searchRoutes.isEmpty)
    }
  }

  /// There and back before the shell moved: the title stays where it was.
  func testThereAndBackAtOnceKeepsTheTitle() {
    withNavigationStyle(.sidebar) {
      let navigation = NavigationState()
      navigation.mainRoutes = [.detailsById(1)]
      navigation.selectedTab = .settings
      navigation.selectedTab = .home
      XCTAssertEqual(navigation.shownTab, .home)
      XCTAssertEqual(navigation.mainRoutes, [.detailsById(1)])
    }
  }

  /// A remount or a sign-out leaves nothing to come back to.
  func testARemountAndASignOutForgetParkedTitles() {
    withNavigationStyle(.sidebar) {
      for forget in [{ (n: NavigationState) in n.clearStacksForShellRemount() }, { $0.forgetParkedPages() }] {
        let navigation = NavigationState()
        navigation.mainRoutes = [.detailsById(1)]
        navigation.selectedTab = .settings
        navigation.showSelectedPlace()
        forget(navigation)
        navigation.selectedTab = .home
        navigation.shownPlaceDidAppear()
        XCTAssertTrue(navigation.mainRoutes.isEmpty)
      }
    }
  }

  /// The top tab bar keeps each path in place, as before.
  func testTheTabBarParksNothing() {
    withNavigationStyle(.tabBar) {
      let navigation = NavigationState()
      navigation.mainRoutes = [.detailsById(1)]
      navigation.selectedTab = .settings
      XCTAssertEqual(navigation.shownTab, .settings)
      XCTAssertEqual(navigation.mainRoutes, [.detailsById(1)])
    }
  }
#endif

  /// One model per section for the whole run: Home's banner is not drawn again.
  func testSectionModelIsMadeOnce() {
    let models = SectionModels()
    var made = 0
    let first = models.model("shelves-home") { made += 1; return NSObject() }
    let again = models.model("shelves-home") { made += 1; return NSObject() }
    XCTAssertTrue(first === again)
    XCTAssertEqual(made, 1)
  }

  /// A title kept for its stack: the same model on coming back, let go when popped.
  func testTitleModelLivesWhileOnTheStack() {
    let cache = MediaItemModelCache()
    var made = 0
    let make: () -> MediaItemModel = {
      made += 1
      return MediaItemModel(mediaItemId: 7, itemsService: VideoContentServiceMock(),
                            downloadManager: AppContext.shared.downloadManager,
                            linkProvider: AppRoutesLinkProvider(),
                            errorHandler: ErrorHandler())
    }
    let first = cache.model(tab: .search, itemID: 7, make: make)
    XCTAssertTrue(first === cache.model(tab: .search, itemID: 7, make: make))
    XCTAssertEqual(made, 1)
    cache.keep(only: [], on: .search)
    _ = cache.model(tab: .search, itemID: 7, make: make)
    XCTAssertEqual(made, 2)
  }

  /// A TMDB card that shows Кинопаб's page of the title: the route is the card's, the page's
  /// model and backdrop are Кинопаб's.
  func testAPageShownForAnotherIdLivesWithItsRoute() {
    let external = ExternalTitle(tmdbID: 303630, isSeries: true).itemID
    TitlePageTwins.shared.note(route: external, page: 128098)
    defer { TitlePageTwins.shared.note(route: external, page: nil) }
    XCTAssertEqual(Route.detailsById(external).detailsItemID, 128098)
    XCTAssertEqual(TitlePageTwins.shared.externalID(showing: 128098), external)
    XCTAssertEqual(Route.detailsById(external).backdrop, Route.detailsById(128098).backdrop)

    let cache = MediaItemModelCache()
    var made = 0
    let make: () -> MediaItemModel = {
      made += 1
      return MediaItemModel(mediaItemId: 128098, itemsService: VideoContentServiceMock(),
                            downloadManager: AppContext.shared.downloadManager,
                            linkProvider: AppRoutesLinkProvider(),
                            errorHandler: ErrorHandler())
    }
    _ = cache.model(tab: .search, itemID: 128098, make: make)
    cache.keep(only: [external], on: .search)
    _ = cache.model(tab: .search, itemID: 128098, make: make)
    XCTAssertEqual(made, 1)
  }

  /// Watched pressed just before Back: the page's loads stop, the action goes on to its end.
  func testAnActionOutlivesThePageAndItsLoads() async {
    let cache = MediaItemModelCache()
    let model = cache.model(tab: .search, itemID: 11) {
      MediaItemModel(mediaItemId: 11, itemsService: VideoContentServiceMock(),
                     downloadManager: AppContext.shared.downloadManager,
                     linkProvider: AppRoutesLinkProvider(),
                     errorHandler: ErrorHandler())
    }
    var actionWasCut = true
    var loadWasCut = false
    let action = model.runUserAction { _ in
      try? await Task.sleep(for: .milliseconds(100))
      actionWasCut = Task.isCancelled
    }
    let load = model.trackPageTask(.load) {
      try? await Task.sleep(for: .seconds(30))
      loadWasCut = Task.isCancelled
    }
    await Task.yield()
    cache.keep(only: [], on: .search)
    await action.value
    await load.value
    XCTAssertFalse(actionWasCut)
    XCTAssertTrue(loadWasCut || load.isCancelled)
  }

  /// A page asked again keeps the sources it asks once per title (soap4.me, Plex, Lampac).
  func testAReloadKeepsTheSourcesOnTheirWay() async {
    let model = MediaItemModel(mediaItemId: 12, itemsService: VideoContentServiceMock(),
                               downloadManager: AppContext.shared.downloadManager,
                               linkProvider: AppRoutesLinkProvider(),
                               errorHandler: ErrorHandler())
    let source = model.trackPageTask { try? await Task.sleep(for: .milliseconds(100)) }
    let load = model.trackPageTask(.load) { try? await Task.sleep(for: .seconds(30)) }
    model.fetchData()
    XCTAssertFalse(source.isCancelled)
    XCTAssertTrue(load.isCancelled)
    model.cancelPageLoads()
  }

  func testPlexLogoReplacesTheWorkerOnlyAfterAMissAndASuccessfulDecode() async throws {
    let model = MediaItemModel(mediaItemId: -1_000_469_527, itemsService: VideoContentServiceMock(),
                               downloadManager: AppContext.shared.downloadManager,
                               linkProvider: AppRoutesLinkProvider(),
                               errorHandler: ErrorHandler())
    let worker = try XCTUnwrap(model.heroLogoURL)
    let logo = try XCTUnwrap(URL(string: "https://images.example.com/logo.png"))
    var plex = TitleMetadata()
    plex.artwork.titleLogo = logo
    model.externalMetadata.parts[.plex] = plex
    let probe = try XCTUnwrap(model.plexHeroPictureProbe(.logo))

    model.loadHeroPicture = { _, _ in .failed }
    await model.checkPlexHeroPictureFallback(.logo, probe: probe)
    XCTAssertEqual(model.heroLogoURL, worker)

    model.loadHeroPicture = { _, url in url == worker ? .missing : .failed }
    await model.checkPlexHeroPictureFallback(.logo, probe: probe)
    XCTAssertEqual(model.heroLogoURL, worker)

    model.loadHeroPicture = { _, url in url == worker ? .missing : .loaded }
    await model.checkPlexHeroPictureFallback(.logo, probe: probe)
    XCTAssertEqual(model.heroLogoURL, logo)
  }

  /// New pictures replace the hero's only once they are here: over a dead connection a save in
  /// Title IDs left the page with no logo and no backdrop (Sasha 2026-12-25).
  func testTheHeroKeepsItsPicturesUntilNewOnesLoad() async throws {
    let model = MediaItemModel(mediaItemId: -1_000_469_527, itemsService: VideoContentServiceMock(),
                               downloadManager: AppContext.shared.downloadManager,
                               linkProvider: AppRoutesLinkProvider(),
                               errorHandler: ErrorHandler())
    let logo = try XCTUnwrap(model.heroLogoURL)
    let backdrop = try XCTUnwrap(model.heroBackdropURL)
    let epoch = model.localCacheEpoch

    model.heroPictureDelays = [0, 0]
    model.loadHeroPicture = { _, _ in .failed }
    model.refreshArtwork()
    await model.heroPictureRenewal?.value
    XCTAssertEqual(model.heroLogoURL, logo)
    XCTAssertEqual(model.heroBackdropURL, backdrop)
    XCTAssertEqual(model.localCacheEpoch, epoch)

    model.loadHeroPicture = { kind, _ in kind == .logo ? .loaded : .failed }
    model.refreshArtwork()
    await model.heroPictureRenewal?.value
    XCTAssertTrue(model.heroLogoURL?.query()?.contains("edit=") == true)
    XCTAssertEqual(model.heroBackdropURL, backdrop)
    XCTAssertEqual(model.localCacheEpoch, epoch + 1)
  }

  /// `@State` builds its value on every init of the view; the model behind it is built once.
  /// The hero lays out for a wide picture until it is known that there is none.
  func testTheHeroExpectsAPictureUntilItIsKnownMissing() throws {
    let item = MediaItem.mock(id: 77)
    let route = try XCTUnwrap(URL(string: "https://stub.test/\(UUID().uuidString)"))
    XCTAssertTrue(MediaItemHeroView.expectsPicture(candidates: [route], item: item, lookupComplete: true))
    XCTAssertTrue(MediaItemHeroView.expectsPicture(candidates: [], item: item, lookupComplete: false))
    XCTAssertFalse(MediaItemHeroView.expectsPicture(candidates: [], item: item, lookupComplete: true))
  }

  func testLazyModelIsMadeOnFirstUseOnly() {
    var made = 0
    let lazy = LazyModel { made += 1; return NSObject() }
    XCTAssertEqual(made, 0)
    XCTAssertTrue(lazy.value === lazy.value)
    XCTAssertEqual(made, 1)
  }

  /// The memory a page scrolls with outlives the page itself.
  func testScrollMemoryLivesInTheModel() {
    let models = SectionModels()
    let memory = models.model("search-memory") { ScrollMemory() }
    memory.y = 840
    XCTAssertEqual(models.model("search-memory") { ScrollMemory() }.y, 840)
  }

  /// What a title page shows — the hero it settled on, the season it stands on — lives
  /// in its cached model, so the page rebuilt on coming back is the same page.
  func testTitlePageStateLivesInTheCachedModel() {
    let cache = MediaItemModelCache()
    let make: () -> MediaItemModel = {
      MediaItemModel(mediaItemId: 9, itemsService: VideoContentServiceMock(),
                     downloadManager: AppContext.shared.downloadManager,
                     linkProvider: AppRoutesLinkProvider(),
                     errorHandler: ErrorHandler())
    }
    let model = cache.model(tab: .home, itemID: 9, make: make)
    model.heroPhase.backdropOutcome = ("a|b", true)
    model.heroPhase.titleLogoMark = .text
    model.seasonsRail.selectedTabID = 3
    model.seasonsRail.leadingEntryID = 42
    let back = cache.model(tab: .home, itemID: 9, make: make)
    XCTAssertEqual(back.heroPhase.backdropOutcome?.key, "a|b")
    XCTAssertEqual(back.heroPhase.titleLogoMark, .text)
    XCTAssertEqual(back.seasonsRail.selectedTabID, 3)
    XCTAssertEqual(back.seasonsRail.leadingEntryID, 42)
  }

  /// The shown section chosen again: back to its root first, then to the top of its page.
  func testReselectPopsThenScrollsToTop() {
    let navigation = NavigationState()
    navigation.selectedTab = .home
    navigation.path(for: .home).wrappedValue = [.detailsById(1), .detailsById(2)]

    navigation.reselect(.home)
    XCTAssertTrue(navigation.mainRoutes.isEmpty)
    XCTAssertNil(navigation.scrollToTopRequests[.home])

    navigation.reselect(.home)
    XCTAssertEqual(navigation.scrollToTopRequests[.home], 1)
    XCTAssertEqual(navigation.selectedTab, .home)
  }

  /// Back walks the section's own stack and nothing else: at Search's root it stays in
  /// Search, and Home's stack is untouched.
  func testBackStaysInItsSection() {
    let navigation = NavigationState()
    navigation.selectedTab = .home
    navigation.path(for: .home).wrappedValue = [.detailsById(1)]
    navigation.enterSearch()
    navigation.path(for: .search).wrappedValue = [.detailsById(2)]
#if os(macOS)
    navigation.pageDidAppear()
#endif

    navigation.path(for: .search).wrappedValue = []   // Back
    XCTAssertEqual(navigation.selectedTab, .search)
    XCTAssertTrue(navigation.searchRoutes.isEmpty)
    XCTAssertEqual(navigation.mainRoutes.count, 1)
  }

  // MARK: - A title opened again

#if DEBUG
  func testFollowingCardWithUnwatchedEpisodesOpensWithPlayOverAStaleReplay() {
    var stale = DetailFixture.awaiting.makeItem()
    for id in (stale.seasons ?? []).flatMap(\.episodes).map(\.id) {
      stale.updateEpisode(id: id) { $0.watched = 1 }
    }
    XCTAssertEqual(stale.playbackAction, .playAgain)
    let card = MediaCard(id: stale.id, posterURL: stale.posters.medium, title: stale.localizedTitle,
                         isSeries: true, viewerState: ViewerState(isFollowing: true),
                         unwatchedEpisodes: 1)
    let model = MediaItemModel(mediaItemId: stale.id, knownItem: stale, openingCard: card,
                               itemsService: VideoContentServiceMock(),
                               downloadManager: AppContext.shared.downloadManager,
                               linkProvider: AppRoutesLinkProvider(), errorHandler: ErrorHandler())
    model.reopenFromMemory()
    XCTAssertTrue(model.isInWatchlist)
    XCTAssertFalse(model.isWatched)
    XCTAssertEqual(model.mediaItem.playbackAction, .play)
    XCTAssertTrue(model.playAwaitsDetails)
    XCTAssertFalse(MediaItemHeroView.promotesFollow(mediaItem: model.mediaItem,
                                                     awaitedEpisodeAirDate: Date(), canFollow: true))
    model.toggleWatched()
    XCTAssertFalse(model.isWatched, "Wait for the episode before applying a watched mark")
  }
#endif

  /// A source whose answer the test changes between visits.
  private final class StubSource: MetadataSource, @unchecked Sendable {
    let id: MetadataSourceID
    let isConfigured = true
    private let lock = NSLock()
    private var answer: TitleMetadata?
    private var delay: Double = 0

    init(_ id: MetadataSourceID, _ answer: TitleMetadata) {
      self.id = id
      self.answer = answer
    }

    /// `nil`: the source fails.
    func set(_ answer: TitleMetadata?, delay: Double = 0) {
      lock.withLock { self.answer = answer; self.delay = delay }
    }

    func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
      let (answer, delay) = lock.withLock { (self.answer, self.delay) }
      if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
      guard let answer else { throw URLError(.timedOut) }
      return answer
    }
  }

  private func scores(_ kind: ExternalRating.Kind, _ value: Double) -> TitleMetadata {
    var part = TitleMetadata()
    part.externalRatings = [ExternalRating(kind: kind, value: value, votes: 100)]
    return part
  }

  private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    XCTAssertTrue(condition())
  }

  /// A title opened by its id alone (search) is drawn from the worker's row while Кинопаб is
  /// still out: the page was plain black until it answered (Sasha, 2026-12-25).
  func testAPageOpenedByIDIsDrawnBeforeKinopubAnswers() async throws {
    let id = 990_091
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("SectionStateTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = MetadataCache(directory: directory)
    let row = Data(#"{"results":[{"query":"kinopub:990091","kind":"show","title":{"ru":"Видения","original":"Visions"},"year":2021,"ids":{"imdb":"tt13622982"}}]}"#.utf8)
    _ = await cache.deduped(key: "v1/title/any/kinopub:\(id)", ttl: 60) { MetadataCache.Entry(payload: row) }
    let worker = CatalogTitlesClient(
      configuration: MetadataConfiguration(proxyBaseURL: URL(string: "https://worker.invalid")), cache: cache)
    var service = VideoContentServiceMock()
    service.details = { _ in
      Thread.sleep(forTimeInterval: 2)
      return nil
    }
    let model = MediaItemModel(mediaItemId: id, itemsService: service,
                               downloadManager: AppContext.shared.downloadManager,
                               linkProvider: AppRoutesLinkProvider(), errorHandler: ErrorHandler(),
                               metadataService: MetadataService(sources: [], catalogTitles: worker))
    XCTAssertFalse(model.hasPaintedItem)
    model.fetchData()
    try await waitUntil { model.hasPaintedItem }
    XCTAssertFalse(model.itemLoaded)
    XCTAssertEqual(model.mediaItem.title, "Видения / Visions")
    XCTAssertEqual(model.mediaItem.imdb, 13_622_982)
    XCTAssertTrue(model.playAwaitsDetails, "Play waits in its place: a stand-in has nothing to play")
    model.cancelPageLoads()
  }

  /// What the drop-down's row says is enough for the page's first frame.
  func testAnOpeningCopyFromNamesAlone() {
    let item = MediaItemModel.standIn(for: 7, title: "Видения", originalTitle: "Visions", year: 2021,
                                      isSeries: true, images: TitleImageRoute(baseURL: nil))
    XCTAssertEqual(item.id, 7)
    XCTAssertEqual(item.title, "Видения / Visions")
    XCTAssertTrue(item.isEpisodicType)
  }

  /// A service's row opens a title by its id alone: the page starts from everything its card
  /// showed, and the worker's row adds ids without taking any of it away («Живая книга»,
  /// 129694, black from Иви's row, Sasha 2026-12-25).
  func testAPageOpensOnWhatItsCardShowed() {
    let poster = "https://example.com/img/poster/by/kinopub/129694?w=500"
    let card = MediaCard(id: 129_694, posterURL: poster, title: "Живая книга",
                         scores: MediaScores(imdb: 3.3, imdbVotes: 46), isSeries: true, year: 2026,
                         originalTitle: "The Living Book")
    ShownCards.shared.note(card)
    let opening = MediaItemModel.standIn(for: 129_694, card: ShownCards.shared.card(for: 129_694)!)
    XCTAssertEqual(opening.title, "Живая книга / The Living Book")
    XCTAssertEqual(opening.year, 2026)
    XCTAssertEqual(opening.imdbRating, 3.3)
    XCTAssertEqual(opening.imdbVotes, 46)
    XCTAssertEqual(opening.posters.medium, card.coverURL, "the picture the card has in the cache")
    XCTAssertTrue(opening.isEpisodicType)

    let row = MediaItemModel.standIn(for: 129_694, title: "Живая книга", originalTitle: nil, year: nil,
                                     isSeries: true, images: TitleImageRoute(baseURL: nil))
    let laid = MediaItemModel.laid(row, over: opening)
    XCTAssertEqual(laid.year, 2026)
    XCTAssertEqual(laid.imdbRating, 3.3)
    XCTAssertEqual(laid.imdbVotes, 46)
    XCTAssertEqual(laid.posters.medium, card.coverURL)
  }

  func testAHistoryCardOpensItsTitleNotItsEpisode() {
    let card = MediaCard(id: 1, posterURL: "", title: "Купертино · S1 E8", landscapeImageURL: "",
                         itemID: 128_098, video: 8, season: 1, isSeries: true, isInHistory: true)
    XCTAssertEqual(MediaItemModel.standIn(for: 128_098, card: card).title, "Купертино")
  }

  /// A row with no kind yet («Видения. Девятый джедай», 125905) is a series by its TMDB id.
  func testAWorkerRowWithoutAKindIsASeriesByItsTMDBID() throws {
    let images = TitleImageRoute(baseURL: nil)
    let json = Data(#"{"query":"kinopub:125905","kind":null,"type":null,"title":{"ru":"Видения"}}"#.utf8)
    var row = try JSONDecoder().decode(CatalogTitle.self, from: json)
    XCTAssertEqual(MediaItemModel.standIn(for: 125_905, title: row, images: images)?.isEpisodicType, false)
    XCTAssertEqual(MediaItemModel.standIn(for: 125_905, title: row, images: images, seriesIfUnsaid: true)?
      .isEpisodicType, true)
    row.ids = ["tmdb": "tv/289324"]
    XCTAssertEqual(MediaItemModel.standIn(for: 125_905, title: row, images: images)?.isEpisodicType, true)
  }

  /// Closed and opened again, a title has its scores before anything is asked; the sources
  /// answering again change them in place, and one that fails does not take its score away.
  func testAReopenedTitleKeepsItsScores() async throws {
    TitlePageMemory.shared.clear()
    defer { TitlePageMemory.shared.clear() }
    let external = ExternalTitle(tmdbID: 990_077, isSeries: true)
    var card = TitleMetadata()
    card.tmdbId = external.tmdbID
    card.overview = "Plot"
    // Out already: a title with no status, day or year is «only announced», and then no
    // source that rates it is asked.
    card.status = "Ended"
    let tmdb = StubSource(.tmdb, card)
    let trakt = StubSource(.trakt, scores(.trakt, 7))
    let must = StubSource(.must, scores(.must, 6))
    let service = MetadataService(sources: [tmdb, trakt, must])
    let make: () -> MediaItemModel = {
      let model = MediaItemModel(mediaItemId: external.itemID, itemsService: VideoContentServiceMock(),
                                 downloadManager: AppContext.shared.downloadManager,
                                 linkProvider: AppRoutesLinkProvider(),
                                 errorHandler: ErrorHandler(), metadataService: service)
      model.reopenFromMemory()
      return model
    }
    func value(_ model: MediaItemModel, _ kind: ExternalRating.Kind) -> Double? {
      model.externalMetadata.externalRatings.first { $0.kind == kind }?.value
    }

    let first = make()
    XCTAssertTrue(first.externalMetadata.externalRatings.isEmpty)
    first.fetchData()
    try await waitUntil { TitlePageMemory.shared.copy(id: external.itemID) != nil }
    XCTAssertEqual(value(first, .trakt), 7)

    trakt.set(scores(.trakt, 8), delay: 0.3)
    must.set(nil)
    let again = make()
    XCTAssertEqual(value(again, .trakt), 7, "drawn before anything is asked")
    XCTAssertEqual(value(again, .must), 6)
    XCTAssertEqual(again.mediaItem.plot, "Plot")
    let watch = RatingsBlinkWatch(again)
    watch.arm()
    again.fetchData()
    XCTAssertTrue(again.externalMetadataLoaded)
    try await waitUntil { value(again, .trakt) == 8 }
    XCTAssertEqual(value(again, .must), 6, "a source that failed keeps its last score")
    XCTAssertFalse(watch.blinked)
  }

#if !os(tvOS)
  // MARK: - The videos' place on a title page

  func testVideosPlaceRules() {
    func place(_ has: Bool, _ all: Bool, _ over: Bool, _ from: TitleVideosPlace = .unknown) -> TitleVideosPlace {
      .resolve(hasVideos: has, allAnswered: all, waitOver: over, from: from)
    }
    XCTAssertEqual(place(false, false, false), .unknown)
    XCTAssertEqual(place(true, false, false), .coming, "one source is enough for a place")
    XCTAssertEqual(place(false, true, false), .absent)
    XCTAssertEqual(place(false, false, true), .assumed, "the wait is over: a place is held")
    XCTAssertEqual(place(false, false, true, .assumed), .assumed)
    XCTAssertEqual(place(true, false, true, .assumed), .coming)
    XCTAssertEqual(place(false, true, true, .assumed), .absent, "every source answered without one")
    XCTAssertEqual(place(false, false, true, .absent), .absent)
    XCTAssertEqual(place(true, true, true, .absent), .coming, "late videos still show")
    XCTAssertEqual(place(false, true, false, .coming), .absent, "every one was removed")
    // A reload asks again; what is drawn stays.
    XCTAssertEqual(place(false, false, false, .coming), .coming)
    XCTAssertEqual(place(false, false, false, .absent), .absent)
  }

  /// A series kino.pub does not have holds its seasons' place until TMDB answers.
  func testASeriesFromTMDBHoldsItsSeasonsPlace() async throws {
    TitlePageMemory.shared.clear()
    let external = ExternalTitle(tmdbID: 990_086, isSeries: true)
    var card = TitleMetadata()
    card.tmdbId = external.tmdbID
    card.status = "Ended"
    let tmdb = StubSource(.tmdb, card)
    tmdb.set(card, delay: 0.3)
    let model = MediaItemModel(mediaItemId: external.itemID, itemsService: VideoContentServiceMock(),
                               downloadManager: AppContext.shared.downloadManager,
                               linkProvider: AppRoutesLinkProvider(),
                               errorHandler: ErrorHandler(), metadataService: MetadataService(sources: [tmdb]))
    model.fetchData()
    XCTAssertTrue(model.kinopubEpisodesPending)
    try await waitUntil { !model.kinopubEpisodesPending }
    model.cancelPageLoads()
    TitlePageMemory.shared.clear()
  }

  /// A page of a TMDB title whose TMDB answers with `videos` after `delay` seconds.
  private func videosPage(_ id: Int, videos: [TrailerRef], delay: Double = 0) -> MediaItemModel {
    let external = ExternalTitle(tmdbID: id, isSeries: false)
    var card = TitleMetadata()
    card.tmdbId = external.tmdbID
    card.status = "Released"
    card.trailers = videos
    let tmdb = StubSource(.tmdb, card)
    tmdb.set(card, delay: delay)
    let model = MediaItemModel(mediaItemId: external.itemID, itemsService: VideoContentServiceMock(),
                               downloadManager: AppContext.shared.downloadManager,
                               linkProvider: AppRoutesLinkProvider(),
                               errorHandler: ErrorHandler(), metadataService: MetadataService(sources: [tmdb]))
    model.reopenFromMemory()
    return model
  }

  /// A page's places in order, up to `done`. `wait` is how long its rows wait for the answer:
  /// where the answer must come first, longer than any stall of a busy CI Mac.
  private func videosPlaces(_ id: Int, videos: [TrailerRef], delay: Double = 0, wait: Swift.Duration? = nil,
                            until done: TitleVideosPlace) async throws -> [TitleVideosPlace] {
    TitlePageMemory.shared.clear()
    let model = videosPage(id, videos: videos, delay: delay)
    if let wait { model.videosWaitLimit = wait }
    let watch = VideosPlaceWatch(model)
    watch.arm()
    model.fetchData()
    model.videosRowsAppeared()
    try await waitUntil { watch.seen.contains(done) }
    model.cancelPageLoads()
    TitlePageMemory.shared.clear()
    // Up to the place waited for: the made-up video is then looked up, and found removed.
    return Array(watch.seen.prefix { $0 != done }) + [done]
  }

  func testATitleWithVideosHoldsTheirPlace() async throws {
    let video = TrailerRef(site: "YouTube", key: "piratic-test", type: "Trailer", official: true,
                           language: "en", name: "Trailer")
    let seen = try await videosPlaces(990_078, videos: [video], wait: .seconds(120), until: .coming)
    XCTAssertEqual(seen, [.unknown, .coming])
  }

  func testATitleWithoutVideosNeverHoldsAPlace() async throws {
    let seen = try await videosPlaces(990_079, videos: [], wait: .seconds(120), until: .absent)
    XCTAssertEqual(seen, [.unknown, .absent])
  }

  /// The main thread was busy past the whole wait, and the answer came meanwhile: it counts
  /// before the wait does, or the rows would jump as the held place closes.
  func testABusyMainThreadDoesNotHoldAPlace() async throws {
    TitlePageMemory.shared.clear()
    let model = videosPage(990_087, videos: [], delay: 0.1)
    let watch = VideosPlaceWatch(model)
    watch.arm()
    model.fetchData()
    model.videosRowsAppeared()
    // Both the ask and the wait are on their way.
    try await Task.sleep(for: .milliseconds(40))
    holdMainThread(for: 0.8)
    try await waitUntil { watch.seen.contains(.absent) }
    model.cancelPageLoads()
    TitlePageMemory.shared.clear()
    XCTAssertEqual(watch.seen, [.unknown, .absent])
  }

  private func holdMainThread(for seconds: TimeInterval) {
    Thread.sleep(forTimeInterval: seconds)
  }

  /// TMDB does not answer in time: the rows show soon, under a place held for the videos.
  func testTheWaitForVideosIsBounded() async throws {
    let began = ContinuousClock.now
    let seen = try await videosPlaces(990_080, videos: [], delay: 20, until: .assumed)
    XCTAssertEqual(seen, [.unknown, .assumed])
    // Far short of the answer's 20 s, and room for a CI Mac that took 3.8 s.
    XCTAssertLessThan(ContinuousClock.now - began, .seconds(10))
  }

  /// Opened from its trailer: the videos' place is there before anything is asked, and closes
  /// only when every source has answered without one.
  func testAPageOpenedFromItsTrailerHoldsThePlaceAtOnce() async throws {
    TitlePageMemory.shared.clear()
    let id = ExternalTitle(tmdbID: 990_088, isSeries: false).itemID
    defer { KnownTrailers.shared.forget(itemID: id) }
    let stream = HeroTrailerStream(url: try XCTUnwrap(URL(string: "https://trailers.invalid/film.m3u8")))
    KnownTrailers.shared.note(stream, itemID: id)
    let model = videosPage(990_088, videos: [], delay: 0.3)
    XCTAssertEqual(model.videosPlace, .assumed)
    XCTAssertEqual(model.knownTrailer?.video?.streamURL, stream.url)
    model.fetchData()
    XCTAssertEqual(model.videosPlace, .assumed)
    try await waitUntil { model.videosPlace == .absent }
    model.cancelPageLoads()
    TitlePageMemory.shared.clear()
  }

  func testKnownTrailersGiveAPressSomethingWithSound() throws {
    let known = KnownTrailers()
    let silent = try XCTUnwrap(URL(string: "https://trailers.invalid/background.mp4"))
    let full = try XCTUnwrap(URL(string: "https://trailers.invalid/full.mp4"))
    known.note(HeroTrailerStream(url: silent, hasSound: false), itemID: 1)
    XCTAssertNotNil(known.trailer(forPage: 1))
    XCTAssertNil(known.trailer(forPage: 1)?.video, "nothing to hear: no button")
    var stream = HeroTrailerStream(url: silent, hasSound: false)
    stream.alternatives = [HeroTrailerStream(url: full)]
    known.note(stream, itemID: 1)
    XCTAssertEqual(known.trailer(forPage: 1)?.video?.streamURL, full)
    XCTAssertEqual(known.trailer(forPage: 1)?.video?.isHLS, false)

    known.note(MediaCardTrailer(tmdbKey: "movie/2", youTubeKey: "abc", youTubeName: "Trailer"), itemID: 2)
    XCTAssertEqual(known.trailer(forPage: 2)?.video?.key, "abc")
    XCTAssertNil(known.trailer(forPage: 3))
  }

  /// A late answer turns the held place into the rail's, or closes it. Late by far: a busy
  /// machine can hold up the rows' own wait (0.25 s) for more than a second.
  func testALateAnswerSettlesTheHeldPlace() async throws {
    let video = TrailerRef(site: "YouTube", key: "piratic-test", type: "Trailer", official: true,
                           language: "en", name: "Trailer")
    let with = try await videosPlaces(990_083, videos: [video], delay: 3, until: .coming)
    XCTAssertEqual(with, [.unknown, .assumed, .coming])
    let without = try await videosPlaces(990_084, videos: [], delay: 3, until: .absent)
    XCTAssertEqual(without, [.unknown, .assumed, .absent])
  }

  /// The wait is the rows', not the load's: it starts when they are laid out.
  func testTheWaitForVideosStartsWithTheRows() async throws {
    TitlePageMemory.shared.clear()
    let model = videosPage(990_085, videos: [], delay: 20)
    model.fetchData()
    try await Task.sleep(for: model.videosWaitLimit * 2)
    XCTAssertEqual(model.videosPlace, .unknown)
    model.videosRowsAppeared()
    try await waitUntil { model.videosPlace == .assumed }
    model.cancelPageLoads()
    TitlePageMemory.shared.clear()
  }

  /// Asked again while it is not known: the wait dropped with the first load starts anew.
  func testAReloadWhileUnknownStillShowsTheRows() async throws {
    TitlePageMemory.shared.clear()
    let model = videosPage(990_081, videos: [], delay: 20)
    model.fetchData()
    model.videosRowsAppeared()
    model.fetchData()
    XCTAssertEqual(model.videosPlace, .unknown)
    try await waitUntil { model.videosPlace == .assumed }
    // Once drawn, a reload does not hide them again.
    model.fetchData()
    XCTAssertEqual(model.videosPlace, .assumed)
    model.cancelPageLoads()
    TitlePageMemory.shared.clear()
  }

  /// Popped while it is not known: the page let go is settled, one opened again waits anew.
  func testAPageLeftWhileUnknownStillShowsTheRows() async throws {
    TitlePageMemory.shared.clear()
    let left = videosPage(990_082, videos: [], delay: 20)
    left.fetchData()
    left.videosRowsAppeared()
    left.remember()
    left.cancelPageLoads()
    XCTAssertEqual(left.videosPlace, .absent)
    let again = videosPage(990_082, videos: [], delay: 20)
    XCTAssertEqual(again.videosPlace, .unknown)
    again.fetchData()
    again.videosRowsAppeared()
    try await waitUntil { again.videosPlace == .assumed }
    again.cancelPageLoads()
    TitlePageMemory.shared.clear()
  }
#endif

  /// The memory holds the last titles only.
  func testTitlePageMemoryIsBounded() {
    let memory = TitlePageMemory()
    let context = TitlePageCopy.Context(sources: [], usesTitleCard: false)
    for id in 0...TitlePageMemory.limit {
      memory.keep(TitlePageCopy(context: context, metadata: TitleMetadata()), id: id)
    }
    XCTAssertNil(memory.copy(id: 0))
    XCTAssertNotNil(memory.copy(id: TitlePageMemory.limit))
  }

  /// A memory warning leaves the titles just closed: opened again they are known pages.
  func testAMemoryWarningKeepsTheLastTitles() {
    let memory = TitlePageMemory()
    let context = TitlePageCopy.Context(sources: [], usesTitleCard: false)
    for id in 0..<TitlePageMemory.limit {
      memory.keep(TitlePageCopy(context: context, metadata: TitleMetadata()), id: id)
    }
    memory.trim()
    XCTAssertNil(memory.copy(id: 0))
    XCTAssertNil(memory.copy(id: TitlePageMemory.limit - TitlePageMemory.kept - 1))
    XCTAssertNotNil(memory.copy(id: TitlePageMemory.limit - TitlePageMemory.kept))
    XCTAssertNotNil(memory.copy(id: TitlePageMemory.limit - 1))
  }

  /// The first page of a launch opens on what the disk has of it: how long the season is,
  /// the episode's synopsis, the scores, the age and the bookmark, before anything is asked.
  func testATitleOpensOnItsKeptFacts() throws {
    let id = 990_052
    let item = try markedSeries(id: id)
    let service = MetadataService(sources: [StubSource(.tmdb, TitleMetadata())])
    let store = TitlePageFactsStore.shared
    defer {
      store.remove(id: id)
      AppContext.shared.localProgressStore.clear(id: id)
    }
    TitlePageMemory.shared.clear()
    var facts = TitlePageFacts(context: .init(sources: service.configuredSourceIDs,
                                              usesTitleCard: FeatureFlags.titleCardMetadata,
                                              language: TitleImageRoute.appLanguage))
    facts.folderIDs = [5]
    facts.tmdbID = 77
    facts.ageRating = "18+"
    facts.ratings = [ExternalRating(kind: .trakt, value: 7, votes: 10)]
    facts.seasons = [SeasonSummary(seasonNumber: 1, episodeCount: 3)]
    facts.announcedSeasons = [SeasonSummary(seasonNumber: 2)]
    facts.relayedIMDbRating = 8.1
    facts.episodes = (1...3).map {
      EpisodeSchedule(episodeNumber: $0, seasonNumber: 1, name: "Name \($0)", overview: "Overview \($0)")
    }
    facts.heroEpisodeScores = HeroEpisodeScores(season: 1, episode: 2, extras: [.init(source: .myShows, score: 9)])
    store.save(facts, id: id)
    store.flush()

    let make: (MetadataService) -> MediaItemModel = { metadata in
      let model = MediaItemModel(mediaItemId: id, knownItem: item, itemsService: VideoContentServiceMock(),
                                 downloadManager: AppContext.shared.downloadManager,
                                 linkProvider: AppRoutesLinkProvider(),
                                 errorHandler: ErrorHandler(), metadataService: metadata)
      model.reopenFromMemory()
      return model
    }
    let model = make(service)
    XCTAssertTrue(model.isBookmarked)
    XCTAssertEqual(model.externalMetadata.ageRating, "18+")
    XCTAssertEqual(model.externalMetadata.announcedSeasons.map(\.seasonNumber), [2])
    XCTAssertEqual(model.externalMetadata.relayedIMDbRating, 8.1)
    XCTAssertEqual(model.externalMetadata.externalRatings.first?.value, 7)
    XCTAssertEqual(model.externalMetadata.seasonSummaries.first?.episodeCount, 3)
    XCTAssertEqual(model.primaryEpisodeSchedule?.overview, "Overview 2")
    XCTAssertEqual(model.heroEpisodeScores?.extras(for: model.primaryEpisodeSchedule).map(\.score), [9])
    XCTAssertTrue(model.opensOnKnownPage)
    XCTAssertFalse(model.externalMetadataLoaded, "the sources are still asked")

    // Another set of sources: its scores are not drawn, the bookmark still is.
    let other = make(MetadataService(sources: []))
    XCTAssertTrue(other.externalMetadata.externalRatings.isEmpty)
    XCTAssertTrue(other.isBookmarked)
  }

  /// A bookmark is on the page from its first frame, and one made since the title's copy
  /// was kept beats that copy.
  func testABookmarkIsKnownBeforeThePageAsks() throws {
    let id = 990_053
    let membership = BookmarkMembershipStore.shared
    defer {
      membership.replace(itemID: id, folderIDs: [])
      AppContext.shared.localProgressStore.clear(id: id)
    }
    membership.replace(itemID: id, folderIDs: [3])
    let model = MediaItemModel(mediaItemId: id, knownItem: try markedSeries(id: id),
                               itemsService: VideoContentServiceMock(),
                               downloadManager: AppContext.shared.downloadManager,
                               linkProvider: AppRoutesLinkProvider(), errorHandler: ErrorHandler())
    XCTAssertEqual(model.folderIDsContainingItem, [3])
  }

  /// Signed out of Кинопаб the page goes on without its details: the hero keeps no empty
  /// lines for a synopsis that cannot come.
  func testASynopsisIsNotAwaitedWithoutKinopub() async throws {
    let model = MediaItemModel(mediaItemId: 990_091, knownItem: MediaItem.mock(id: 990_091),
                               itemsService: VideoContentServiceMock(),
                               downloadManager: AppContext.shared.downloadManager,
                               linkProvider: AppRoutesLinkProvider(), errorHandler: ErrorHandler(),
                               metadataService: MetadataService(sources: []))
    model.isKinopubSignedIn = { false }
    XCTAssertTrue(model.awaitsSynopsis, "the details are not asked yet")
    model.fetchData()
    try await waitUntil { model.kinopubDetailsMissing }
    XCTAssertFalse(model.awaitsSynopsis)
  }

  // MARK: - Watched marks

  private func markedSeries(id: Int) throws -> MediaItem {
    let watching = try JSONDecoder().decode(SeasonWatching.self, from: Data(#"{"status": 0}"#.utf8))
    var item = MediaItem.mock(id: id, type: "serial")
    item.seasons = [Season(id: 1, title: "", number: 1, watching: watching, episodes: (1...3).map {
      Episode(id: 10 + $0, title: "", thumbnail: "", duration: 2_400, tracks: 1, number: $0, ac3: 0,
              audios: [], watched: $0 == 1 ? 1 : -1, watching: EpisodeWatching(status: 0, time: 0),
              subtitles: [], files: [])
    })]
    return item
  }

  /// A mark made in the rail is on the page's item and in the copy the player reads, and a
  /// rail still holding the copy from before it toggles the mark back, not on again.
  func testAnEpisodeMarkReachesThePageAndThePlayersCopy() throws {
    let id = 990_041
    let item = try markedSeries(id: id)
    let store = AppContext.shared.localProgressStore
    let library = AppContext.shared.libraryState
    defer {
      store.clear(id: id)
      let refs = (1...3).map { MediaRef.episode(id, season: 1, number: $0) }
      library.reconcileWatched(Dictionary(uniqueKeysWithValues: refs.map { ($0, true) }))
      library.reconcileWatched(Dictionary(uniqueKeysWithValues: refs.map { ($0, false) }))
    }
    let model = MediaItemModel(mediaItemId: id, knownItem: item, itemsService: VideoContentServiceMock(),
                               downloadManager: AppContext.shared.downloadManager,
                               linkProvider: AppRoutesLinkProvider(),
                               errorHandler: ErrorHandler(),
                               actionsService: UserActionsServiceMock())
    let season = try XCTUnwrap(item.seasons?.first)
    let second = season.episodes[1]

    model.toggleWatched(episode: second, season: season)
    XCTAssertEqual(model.mediaItem.seasons?[0].episodes.map(\.isWatched), [true, true, false])
    XCTAssertEqual(store.snapshot(for: id)?.seasons?[0].episodes.map(\.isWatched), [true, true, false])
    XCTAssertFalse(second.isWatched, "the rail's copy is its own")

    model.toggleWatched(episode: second, season: season)
    XCTAssertEqual(model.mediaItem.seasons?[0].episodes.map(\.isWatched), [true, false, false])
  }
}

/// Re-arms `withObservationTracking` so a ratings blink during refetch is seen.
@MainActor
private final class RatingsBlinkWatch {
  var blinked = false
  private let model: MediaItemModel

  init(_ model: MediaItemModel) { self.model = model }

  func arm() {
    withObservationTracking {
      if model.externalMetadata.externalRatings.count < 2 { blinked = true }
    } onChange: { [weak self] in
      Task { @MainActor in self?.arm() }
    }
  }
}

#if !os(tvOS)
/// The places a page's videos were given, in order.
@MainActor
private final class VideosPlaceWatch {
  private(set) var seen: [TitleVideosPlace] = []
  private let model: MediaItemModel

  init(_ model: MediaItemModel) { self.model = model }

  func arm() {
    withObservationTracking {
      if seen.last != model.playback.videosPlace { seen.append(model.playback.videosPlace) }
    } onChange: { [weak self] in
      Task { @MainActor in self?.arm() }
    }
  }
}
#endif

#if DEBUG
/// Leaving the player (Menu, Picture in Picture, the end of an episode) must keep the
/// title it was opened from — on every sidebar place, not only Home.
@MainActor
final class PlayerDismissalNavigationTests: XCTestCase {

  private var item: MediaItem { DetailFixture.seasonStrip.makeItem() }
  private var details: Route { .detailsById(item.id) }
  private func player() -> Route { .player(item, token: UUID()) }

  /// The places the tvOS sidebar can open a title from (Subscriptions, Home, Search…).
  private let places: [NavigationTabs] = [
    .watchlist, .home, .search, .library, .recentlyWatched, .catalog, .series, .bookmarks,
  ]

  func testPopTrailingPlayerRoutesLeavesTheTitleOnEveryPlace() {
    for tab in places {
      let navigation = NavigationState()
      navigation.selectedTab = tab
      let player = player()
      navigation.path(for: tab).wrappedValue = [details, player]
      navigation.popTrailingPlayerRoutes(from: tab)
      XCTAssertEqual(navigation.path(for: tab).wrappedValue, [details], "\(tab)")
    }
  }

  /// Play from a card, no title in between: leaving the player is back at the place's root.
  func testPopTrailingPlayerRoutesFromACardLeavesThePlaceRoot() {
    let navigation = NavigationState()
    navigation.selectedTab = .watchlist
    navigation.path(for: .watchlist).wrappedValue = [player()]
    navigation.popTrailingPlayerRoutes(from: .watchlist)
    XCTAssertTrue(navigation.watchlistRoutes.isEmpty)
  }

  /// A title open on another place is not the player leaving.
  func testPopTrailingPlayerRoutesDoesNotTouchAnotherPlace() {
    let navigation = NavigationState()
    navigation.selectedTab = .watchlist
    navigation.path(for: .home).wrappedValue = [.detailsById(1)]
    navigation.path(for: .watchlist).wrappedValue = [details, player()]
    navigation.popTrailingPlayerRoutes(from: .watchlist)
    XCTAssertEqual(navigation.mainRoutes, [.detailsById(1)])
    XCTAssertEqual(navigation.watchlistRoutes, [details])
  }

  /// Nothing to drop: a title-only stack is left alone.
  func testPopTrailingPlayerRoutesNoopsWithoutAPlayer() {
    let navigation = NavigationState()
    navigation.selectedTab = .home
    navigation.path(for: .home).wrappedValue = [details]
    navigation.popTrailingPlayerRoutes(from: .home)
    XCTAssertEqual(navigation.mainRoutes, [details])
  }

#if !os(iOS) && !os(visionOS)
  /// Info tab *Go to Show*: the player comes off, the title under it stays, a different
  /// title takes the player's place (`PlayerView.goToTitle`).
  func testLeavingPlayerForAnotherTitleKeepsThePageUnderIt() {
    let navigation = NavigationState()
    navigation.selectedTab = .home
    navigation.path(for: .home).wrappedValue = [.detailsById(1), player()]
    navigation.dismissPlayer()
    var routes = navigation.mainRoutes
    if routes.last?.detailsItemID != 2 {
      routes.append(.detailsById(2))
    }
    navigation.path(for: .home).wrappedValue = routes
    XCTAssertEqual(navigation.mainRoutes.map(\.detailsItemID), [1, 2])
  }
#endif

#if os(iOS) || os(visionOS)
  func testDismissPlayerClearsThePresentedPlayerAndKeepsTheTitle() {
    let navigation = NavigationState()
    navigation.selectedTab = .watchlist
    navigation.path(for: .watchlist).wrappedValue = [details]
    let route = player()
    navigation.presentPlayer(route)
    navigation.dismissPlayer()
    XCTAssertNil(navigation.presentedPlayer)
    XCTAssertEqual(navigation.watchlistRoutes, [details])
  }
#else
  func testDismissPlayerPopsOnlyThePlayerOnTheSelectedPlace() {
    let navigation = NavigationState()
    navigation.selectedTab = .watchlist
    navigation.path(for: .watchlist).wrappedValue = [details, player()]
    navigation.dismissPlayer()
    XCTAssertEqual(navigation.watchlistRoutes, [details])
  }
#endif

#if os(tvOS)
  /// After Picture in Picture or the end of an episode, `TabView` re-applies the current
  /// sidebar row. That is not a second click — the title the player sat on stays.
  func testReselectAfterDismissingPlayerKeepsTheTitle() {
    let navigation = NavigationState()
    navigation.selectedTab = .watchlist
    navigation.path(for: .watchlist).wrappedValue = [details, player()]
    navigation.dismissPlayer()
    navigation.reselect(.watchlist)
    XCTAssertEqual(navigation.watchlistRoutes, [details])
  }

  /// A real second click on the place still returns to its root.
  func testReselectStillPopsWhenThePlayerIsNotLeaving() {
    let navigation = NavigationState()
    navigation.selectedTab = .watchlist
    navigation.path(for: .watchlist).wrappedValue = [details]
    navigation.reselect(.watchlist)
    XCTAssertTrue(navigation.watchlistRoutes.isEmpty)
  }
#endif
}
#endif

#if os(iOS) && DEBUG
/// iPhone/iPad: a player goes up over the app (`PresentedPlayerHost`), never onto a section's
/// stack, so the tab bar and the page stay under it (Sasha, 2026-12-14).
@MainActor
final class PresentedPlayerTests: XCTestCase {
  override func tearDown() async throws { PlaybackSession.shared.clear() }

  func testTrailerIsPresentedNotPushed() {
    let navigation = NavigationState()
    navigation.selectedTab = .home
    navigation.path(for: .home).wrappedValue = [.detailsById(1)]
    let route = Route.trailerPlayer(DetailFixture.seasonStrip.makeItem(), token: UUID())

    navigation.push(route)

    XCTAssertEqual(navigation.presentedPlayer, route)
    XCTAssertEqual(navigation.mainRoutes, [.detailsById(1)], "the page under the player stays as it was")
  }

  /// A late close of an older player leaves the newer one up.
  func testCloseOfAnOlderPlayerKeepsTheNewOne() {
    let navigation = NavigationState()
    let item = DetailFixture.seasonStrip.makeItem()
    let first = Route.trailerPlayer(item, token: UUID())
    let second = Route.trailerPlayer(item, token: UUID())

    navigation.push(first)
    navigation.push(second)
    navigation.playerDidClose(first)
    XCTAssertEqual(navigation.presentedPlayer, second)

    navigation.playerDidClose(second)
    XCTAssertNil(navigation.presentedPlayer)
  }
}
#endif

#if !os(macOS)
/// A player's stream starts with the press, and its screen only looks it up: drawn again
/// while it is leaving, it must not start the closed film over.
@MainActor
final class PlaybackSessionRouteTests: XCTestCase {
  private let session = PlaybackSession.shared

  override func setUp() async throws { session.clear() }
  override func tearDown() async throws { session.clear() }

  private func channel(_ id: Int) -> TVChannel {
    TVChannel(id: id, title: "\(id)", stream: "https://fixture.invalid/\(id).m3u8")
  }

  private func stop() throws { session.stop(try XCTUnwrap(session.currentManager)) }

  func testShowingAPlayerStartsItsStreamAndPutsItsScreenUp() {
    let navigation = NavigationState()
    navigation.selectedTab = .home
    let token = UUID()
    let route = Route.livePlayer(channel(1), token: token)

    navigation.showPlayer(route)

    XCTAssertNotNil(session.currentManager)
    XCTAssertTrue(session.manager(forRoute: token) === session.currentManager)
#if os(tvOS)
    XCTAssertEqual(navigation.mainRoutes, [route])
#else
    XCTAssertEqual(navigation.presentedPlayer, route)
#endif
  }

#if os(tvOS)
  /// Settings has no stack: nothing to show the film on, so nothing is started.
  func testAPlayerWithNowhereToGoIsNotStarted() {
    let navigation = NavigationState()
    navigation.selectedTab = .settings
    navigation.push(.livePlayer(channel(1), token: UUID()))
    XCTAssertNil(session.currentManager)
  }

  /// A link's player belongs over the page the link opened, whatever tab is chosen meanwhile.
  func testALinksPlayerGoesOnTheTabItNames() {
    let navigation = NavigationState()
    navigation.selectedTab = .library
    let route = Route.livePlayer(channel(1), token: UUID())
    navigation.showPlayer(route, on: .home)
    XCTAssertEqual(navigation.mainRoutes, [route])
    XCTAssertTrue(navigation.libraryRoutes.isEmpty)
  }
#endif

  func testLookingUpARouteStartsNothing() throws {
    let token = UUID()
    XCTAssertNil(session.manager(forRoute: token))
    XCTAssertNil(session.currentManager)

    session.begin(.livePlayer(channel(1), token: token))
    try stop()

    XCTAssertNil(session.manager(forRoute: token), "the film that was closed stays closed")
    XCTAssertNil(session.currentManager)
  }

  func testTheNextPlayerTakesTheSessionFromTheLast() throws {
    let first = UUID(), second = UUID()
    session.begin(.livePlayer(channel(1), token: first))
    let old = try XCTUnwrap(session.currentManager)
    session.begin(.livePlayer(channel(2), token: second))

    XCTAssertNil(session.manager(forRoute: first))
    XCTAssertFalse(session.manager(forRoute: second) === old)
    XCTAssertFalse(session.stop(old), "the first screen leaving late does not end the second film")
    XCTAssertNotNil(session.manager(forRoute: second))
  }

  /// An episode's own id is its media id, while its download carries the series': the
  /// automatic cleanup deleted the episode being watched (Sasha, 2026-12-30).
  func testAnEpisodePlayingKeepsItsSeriesDownloads() throws {
    XCTAssertTrue(session.playingTitleIDs.isEmpty)
    let series = DetailFixture.seasonStrip.makeItem()
    let season = try XCTUnwrap(series.seasons?.first)
    let episode = try XCTUnwrap(season.episodes.first)
      .stamped(season: season.number, mediaId: 987_654, seriesTitle: "Series")
    XCTAssertNotEqual(episode.id, 987_654)

    session.play(item: episode, mode: .media, token: UUID(),
                 downloadedFilesDatabase: AppContext.shared.downloadedFilesDatabase,
                 actionsService: AppContext.shared.actionsService)
    XCTAssertTrue(session.playingTitleIDs.contains(987_654))

    try stop()
    XCTAssertTrue(session.playingTitleIDs.isEmpty, "closed, so a watched download may go")
  }

  /// Up Next plays on in the same screen and has no token of its own.
  func testUpNextStaysOnTheScreenItStartedFrom() throws {
    let token = UUID()
    session.begin(.livePlayer(channel(1), token: token))
    let manager = try XCTUnwrap(session.currentManager)
    session.play(item: channel(2), mode: .live,
                 downloadedFilesDatabase: AppContext.shared.downloadedFilesDatabase,
                 actionsService: AppContext.shared.actionsService)

    XCTAssertEqual(session.request?.itemID, 2)
    XCTAssertTrue(session.manager(forRoute: token) === manager)
  }

  /// Picture in Picture back to full screen: a new screen, the same stream.
  func testARestoredScreenFindsTheStreamInTheWindow() throws {
    let first = UUID(), restored = UUID()
    session.begin(.livePlayer(channel(1), token: first))
    let manager = try XCTUnwrap(session.currentManager)

    XCTAssertTrue(session.adopt(manager, token: restored))

    XCTAssertTrue(session.manager(forRoute: restored) === manager)
    XCTAssertNil(session.manager(forRoute: first))
  }

  /// Home and the title page repaint on this: the session already reads as they are told.
  func testAChangeIsToldOnceTheSessionHasIt() throws {
    var heard: [Bool] = []
    let watch = session.managerChanges.dropFirst().sink { manager in
      MainActor.assumeIsolated {
        XCTAssertTrue(PlaybackSession.shared.currentManager === manager)
        heard.append(manager != nil)
      }
    }
    session.begin(.livePlayer(channel(1), token: UUID()))
    try stop()
    watch.cancel()
    XCTAssertEqual(heard, [true, false])
  }
}
#endif
