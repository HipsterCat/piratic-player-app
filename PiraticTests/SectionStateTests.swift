//
//  SectionStateTests.swift
//  PiraticTests
//
//  Switching sections keeps what each had (Sasha, 2026-10-31): a title opened in Search is
//  still there after a visit to Home, and Home's model — its banner — is the same one.
//

import XCTest
import KinoPubBackend
import PiraticMedia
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

  /// Going back on the section on screen still empties it.
  func testBackOnTheShownSectionStillPops() {
    let navigation = NavigationState()
    navigation.selectedTab = .search
    navigation.path(for: .search).wrappedValue = [.detailsById(19288)]
    navigation.path(for: .search).wrappedValue = []
    XCTAssertTrue(navigation.searchRoutes.isEmpty)
  }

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

    navigation.path(for: .search).wrappedValue = []   // Back
    XCTAssertEqual(navigation.selectedTab, .search)
    XCTAssertTrue(navigation.searchRoutes.isEmpty)
    XCTAssertEqual(navigation.mainRoutes.count, 1)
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
