//
//  LibrarySectionCardsTests.swift
//  PiraticTests
//

import XCTest
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI
@testable import Piratic

final class LibrarySectionCardsTests: XCTestCase {

  func testSidebarOrderIsSubscriptionsContinueAllBookmarksThenHistory() {
    XCTAssertEqual(LibrarySection.leadingFixed, [.watchlist, .unwatched, .allBookmarks])
    XCTAssertEqual(LibrarySection.trailingFixed.last, .history)
    XCTAssertEqual(LibrarySection.watchlist.systemImage, "bell.fill")
    XCTAssertEqual(LibrarySection.unwatched.systemImage, "play.circle.fill")
    XCTAssertEqual(LibrarySection.allBookmarks.systemImage, "bookmark.fill")
    XCTAssertEqual(LibrarySection.history.systemImage, "clock.fill")
    XCTAssertNil(LibrarySection.folder(1).systemImage)
    XCTAssertNil(LibrarySection.folder(1).fixedTitle)
  }

  @MainActor
  func testAppleTVHasAsManyBookmarkRowsAsFolders() {
    func folder(_ id: Int) -> Bookmark {
      Bookmark(id: id, title: "F\(id)", views: 0, count: "1", created: id, updated: id)
    }
    XCTAssertEqual(LibraryModel.bookmarkRows([]), [.allBookmarks])
    XCTAssertEqual(LibraryModel.bookmarkRows([folder(1)]), [.folder(1)],
                   "one folder is one row, not «Все закладки» and the same list under it")
    XCTAssertEqual(LibraryModel.bookmarkRows([folder(2), folder(1)]), [.folder(2), .folder(1)])
  }

  /// What Кинопаб lacks is in «Закладки», not in a row of its own.
  @MainActor
  func testTheDevicesBookmarksAreInAFolder() {
    func folder(_ id: Int, _ title: String) -> Bookmark {
      Bookmark(id: id, title: title, views: 0, count: "1", created: id, updated: id)
    }
    let later = folder(1, "Потом"), main = folder(2, "Закладки"), kids = folder(3, "Детям")
    XCTAssertEqual(LocalBookmarkHome.folder(in: [later, main])?.id, 2)
    XCTAssertEqual(LocalBookmarkHome.folder(in: [later])?.id, 1, "the only folder is the bookmarks")
    XCTAssertNil(LocalBookmarkHome.folder(in: [later, kids]))
    XCTAssertEqual(LibraryModel.bookmarkRows([], hasLocalBookmarks: true), [.allBookmarks])
    XCTAssertEqual(LibraryModel.bookmarkRows([later, main], hasLocalBookmarks: true), [.folder(1), .folder(2)])
    XCTAssertEqual(LibraryModel.bookmarkRows([later, kids], hasLocalBookmarks: true),
                   [.localBookmarks, .folder(1), .folder(3)])
    XCTAssertTrue(LocalBookmarkHome.needsOwnRow(beside: [], hasLocalBookmarks: false),
                  "no folder known: «Закладки» is in the sidebar all the same")
    XCTAssertFalse(LocalBookmarkHome.needsOwnRow(beside: [later, kids], hasLocalBookmarks: false))
    XCTAssertFalse(LocalBookmarkHome.needsOwnRow(beside: [later, main], hasLocalBookmarks: true))
    XCTAssertEqual(LibrarySection(persistenceID: "notOnKinopub"), .localBookmarks,
                   "a launch that remembers the old row opens the list")
  }

#if os(tvOS)
  /// A folder made, a second one, then both deleted: the selection stays on the row of
  /// bookmarks, never on a row that is gone.
  @MainActor
  func testSelectionFollowsTheBookmarkRows() async throws {
    func folder(_ id: Int) -> Bookmark {
      Bookmark(id: id, title: "F\(id)", views: 0, count: "1", created: id, updated: id)
    }
    let suite = "LibrarySectionCardsTests.selection"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    let store = BookmarkFoldersStore(defaults: defaults)
    let model = LibraryModel(contentService: VideoContentServiceMock(),
                             actionsService: UserActionsServiceMock(),
                             authState: AuthState(authService: AuthorizationServiceMock(),
                                                  accessTokenService: AccessTokenServiceMock()),
                             errorHandler: ErrorHandler(), defaults: defaults, knownFolders: store)
    model.select(.allBookmarks)
    XCTAssertTrue(model.sections.contains(.allBookmarks))
    XCTAssertEqual(model.title(for: .allBookmarks), "Bookmarks".localized)

    func show(_ folders: [Bookmark]) async throws {
      store.adopt(folders)
      try await Task.sleep(for: .milliseconds(100))
    }
    try await show([folder(1)])
    XCTAssertEqual(model.selection, .folder(1))
    XCTAssertFalse(model.sections.contains(.allBookmarks))
    XCTAssertEqual(model.symbol(for: .folder(1)), "bookmark.fill")

    try await show([folder(1), folder(2)])
    XCTAssertEqual(model.selection, .folder(1), "a new folder above does not take the selection")
    XCTAssertEqual(model.sections.filter { $0 == .folder(1) || $0 == .folder(2) }, [.folder(2), .folder(1)])

    try await show([folder(2)])
    XCTAssertEqual(model.selection, .folder(2))
    try await show([])
    XCTAssertEqual(model.selection, .allBookmarks)
  }
#endif

  /// «Закладки»'s count is the whole folder's from the first frame, not the loaded pages', and
  /// what is listed once the last page is in.
  @MainActor
  func testFolderTitleCountIsTheWholeFolders() async {
    @Sendable func items(_ ids: Range<Int>) -> [MediaItem] { ids.map { MediaItem.mock(id: $0) } }
    let folder = Bookmark(id: 77_001, title: "F", views: 0, count: "25", created: 0, updated: 0)
    let model = BookmarkModel(bookmark: folder,
                              itemsService: VideoContentServiceMock(bookmarkItems: { _, page in
      BookmarkFolderItemsData(items: page == 1 ? items(1..<21) : items(21..<25),
                              pagination: Pagination(total: 2, current: page, perpage: 20))
    }), errorHandler: ErrorHandler())
    XCTAssertEqual(model.titleCount, 25)
    await model.fetchItems()
    XCTAssertEqual(model.items.count, 20)
    XCTAssertEqual(model.titleCount, 25)
    model.membershipChanged(itemID: 3, folderIDs: [])
    XCTAssertEqual(model.titleCount, 24)
    if let last = model.items.last { model.loadMoreContent(after: last) }
    for _ in 0..<50 where model.items.count < 23 { try? await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(model.titleCount, 23, "Кинопаб counted one title more than it lists")
  }

  @MainActor
  func testTitleCountWords() {
    XCTAssertEqual(TitleCountText.titles(0), "")
    XCTAssertEqual(TitleCountText.titles(1, onlyIsSeries: false), TitleCountText.titles(1, kind: .movies))
    XCTAssertNotEqual(TitleCountText.titles(5, onlyIsSeries: false), TitleCountText.titles(5, kind: .movies))
    XCTAssertEqual(TitleCountText.downloads(episodes: 0, films: 0), "")
    XCTAssertEqual(TitleCountText.downloads(episodes: 0, films: 2), TitleCountText.titles(2, kind: .movies))
    XCTAssertEqual(TitleCountText.downloads(episodes: 12, films: 3),
                   episodeCount(12, .episode) + " · " + TitleCountText.titles(3, kind: .movies))
    for count in [1, 3, 12, 61] {
      XCTAssertTrue(TitleCountText.titles(count).contains("\(count)"), TitleCountText.titles(count))
    }
  }

  @MainActor
  func testFollowingHeaderCountsUnwatchedEpisodes() {
    let cards = [
      MediaCard(id: 1, posterURL: "", title: "A", unwatchedEpisodes: 2),
      MediaCard(id: 2, posterURL: "", title: "B", unwatchedEpisodes: 154)
    ]
    let model = LibraryModel(contentService: VideoContentServiceMock(),
                             actionsService: UserActionsServiceMock(),
                             authState: AuthState(authService: AuthorizationServiceMock(),
                                                  accessTokenService: AccessTokenServiceMock()),
                             errorHandler: ErrorHandler())
    XCTAssertEqual(model.headerCount(for: .watchlist, cards: cards),
                   UnwatchedEpisodesCountText(156).formatted())
    XCTAssertEqual(model.headerTitle(for: .watchlist, cards: cards),
                   UnwatchedEpisodesCountText(156).formatted(),
                   "the count is the title — Подписки stays in the sidebar")
    XCTAssertNotEqual(model.headerTitle(for: .watchlist, cards: cards),
                      model.title(for: .watchlist))
    // Not loaded, or all watched: the section's name, never «0 серий».
    XCTAssertNil(model.headerCount(for: .watchlist, cards: []))
    XCTAssertEqual(model.headerTitle(for: .watchlist, cards: []), model.title(for: .watchlist))
  }

  func testAnEmptyPaneSaysWhatBelongsThere() {
    let subscriptions = LibraryPaneEmpty.make(section: .watchlist, visibleCount: 0,
                                              filtersActive: false)
    XCTAssertEqual(subscriptions?.titleKey, "Library_EmptySubscriptions")
    XCTAssertEqual(subscriptions?.systemImage, "bell.fill")
    XCTAssertEqual(subscriptions?.messageKey, "Library_EmptySubscriptionsMessage")

    let listed = LibraryPaneEmpty.make(section: .watchlist, visibleCount: 2,
                                            filtersActive: false)
    XCTAssertNil(listed)

    XCTAssertEqual(LibraryPaneEmpty.make(section: .unwatched, visibleCount: 0,
                                         filtersActive: false)?.titleKey,
                   "Library_EmptyContinue")
    XCTAssertEqual(LibraryPaneEmpty.make(section: .history, visibleCount: 0,
                                         filtersActive: false)?.titleKey,
                   "No History")
    XCTAssertEqual(LibraryPaneEmpty.make(section: .folder(3), visibleCount: 0,
                                         filtersActive: false)?.titleKey,
                   "Library_EmptyFolder")
    XCTAssertEqual(LibraryPaneEmpty.make(section: .folder(3), visibleCount: 0,
                                         filtersActive: false)?.systemImage,
                   "bookmark")
    XCTAssertEqual(LibraryPaneEmpty.make(section: .allBookmarks, visibleCount: 0,
                                         filtersActive: false)?.titleKey,
                   "No Bookmarks")
    XCTAssertNil(LibraryPaneEmpty.make(section: .downloads, visibleCount: 0,
                                       filtersActive: false))
  }

  func testAFilterThatEmptiesThePaneSaysSo() {
    let filtered = LibraryPaneEmpty.make(section: .folder(1), visibleCount: 0,
                                         filtersActive: true)
    XCTAssertEqual(filtered?.titleKey, "No Results")
    XCTAssertEqual(filtered?.messageKey, "Nothing Matches These Filters")
  }

  @MainActor
  func testASectionHeaderIsOneLabel() throws {
    let suite = "LibrarySectionCardsTests.header"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    let cards = [
      MediaCard(id: 1, posterURL: "", title: "A"),
      MediaCard(id: 2, posterURL: "", title: "B")
    ]
    let model = LibraryModel(contentService: VideoContentServiceMock(),
                             actionsService: UserActionsServiceMock(),
                             authState: AuthState(authService: AuthorizationServiceMock(),
                                                  accessTokenService: AccessTokenServiceMock()),
                             errorHandler: ErrorHandler(),
                             knownFolders: BookmarkFoldersStore(defaults: defaults))
    XCTAssertEqual(model.headerTitle(for: .unwatched, cards: cards),
                   UnfinishedCountText(2).formatted(),
                   "Continue is «2 недосмотрено», never the bare number")
    XCTAssertEqual(model.headerTitle(for: .history, cards: cards), model.title(for: .history))
    XCTAssertEqual(model.headerTitle(for: .history, cards: []),
                   model.title(for: .history),
                   "with no count the section name is the one label")
    XCTAssertEqual(model.headerTitle(for: .folder(1), cards: cards),
                   TotalCountText(2).formatted(),
                   "a folder header is «Всего N», never the bare number")
    XCTAssertEqual(model.headerTitle(for: .allBookmarks, cards: cards),
                   TotalCountText(2).formatted())
    XCTAssertEqual(model.headerTitle(for: .allBookmarks, cards: Array(cards.prefix(1)), isFiltered: true),
                   TotalCountText(1).formatted(), "a narrowed grid counts what it shows")
  }


  private let posters = Posters(small: "s.jpg",
                                medium: "https://x/item/medium/1.jpg",
                                big: "https://x/item/big/1.jpg",
                                wide: "https://x/item/wide/1.jpg")

  func testFollowingSubtitleIsTheUnwatchedCount() {
    let item = WatchingItem(id: 1, type: "serial", title: "Дом Дракона / House of the Dragon",
                            posters: posters, total: 18, watched: 16, new: nil)
    let card = LibrarySectionCatalog.followingCard(for: item)
    XCTAssertEqual(card.unwatchedEpisodes, 2)
    XCTAssertEqual(card.subtitle, item.originalTitle,
                   "unwatched count is on unwatchedEpisodes, not stuffed into subtitle")
    XCTAssertFalse(card.isLandscape)
    XCTAssertEqual(card.primaryAction, .openDetail)
  }

  func testFollowingUnwatchedCountHasNoLeadingPlusBadge() {
    let item = WatchingItem(id: 1, type: "serial", title: "Show",
                            posters: posters, total: 10, watched: 3, new: 7)
    let card = LibrarySectionCatalog.followingCard(for: item)
    XCTAssertEqual(card.unwatchedEpisodes, 7)
    XCTAssertNil(card.badge, "chrome reads unwatchedEpisodes, not card.badge")
  }

  func testFollowingCaughtUpHasNoUnwatchedCount() {
    let item = WatchingItem(id: 2, type: "serial", title: "The Bear",
                            posters: posters, total: 28, watched: 28, new: 0)
    let card = LibrarySectionCatalog.followingCard(for: item)
    XCTAssertNil(card.unwatchedEpisodes)
    XCTAssertEqual(card.subtitle, item.originalTitle)
  }

#if os(tvOS)
  @MainActor
  func testSubscriptionsHeaderOnlySorts() {
    let catalog = LibrarySectionCatalog(contentService: VideoContentServiceMock(),
                                        authState: AuthState(authService: AuthorizationServiceMock(),
                                                             accessTokenService: AccessTokenServiceMock()),
                                        errorHandler: ErrorHandler())
    let chips = TVSearchFilters.libraryHeaderChips(catalog: catalog, section: .watchlist)
    XCTAssertEqual(chips.map(\.id), [TVSearchFilters.sort])
  }

  @MainActor
  func testAFolderHeaderPutsEllipsisBeforeSort() {
    let catalog = LibrarySectionCatalog(contentService: VideoContentServiceMock(),
                                        authState: AuthState(authService: AuthorizationServiceMock(),
                                                             accessTokenService: AccessTokenServiceMock()),
                                        errorHandler: ErrorHandler())
    let chips = TVSearchFilters.libraryHeaderChips(catalog: catalog, section: .folder(1))
    XCTAssertEqual(chips.first?.id, TVSearchFilters.folderActions)
    XCTAssertEqual(chips.first?.systemImage, "ellipsis")
    XCTAssertEqual(chips.first?.showsTitle, false)
    XCTAssertEqual(chips.dropFirst().first?.id, TVSearchFilters.sort)
    let menuIDs = chips.first?.menu?.nodes.compactMap { node -> String? in
      if case let .option(option, _) = node { return option.id }
      return nil
    }
    XCTAssertEqual(menuIDs, [TVSearchFilters.folderDelete])
    switch chips.first?.menu?.nodes.last {
    case .option(let option, _)?:
      XCTAssertTrue(option.isDestructive)
    default:
      XCTFail("Delete Folder is the last menu option")
    }
  }
#endif

  func testATypeFilterKeepsOnlySeries() {
    let movie = MediaCard(id: 1, posterURL: "", title: "Film", isSeries: false, year: 2020)
    let show = MediaCard(id: 2, posterURL: "", title: "Show", isSeries: true, year: 2021)
    var filter = LibraryFilter()
    filter.kinds = [.series]
    let kept = LibrarySectionCatalog.apply(filter, to: [movie, show], sorted: false)
    XCTAssertEqual(kept.map(\.id), [2])
  }

  /// The bookmark chips set `contentTypes` and a decade (`years`), not `kinds` and
  /// `yearFrom`: both narrow the grid (Sasha, 2026-12-01 — they did nothing).
  func testBookmarkChipsTypeAndDecadeNarrowTheGrid() {
    let movie = MediaCard(id: 1, posterURL: "", title: "Film", isSeries: false, year: 2020)
    let show = MediaCard(id: 2, posterURL: "", title: "Show", isSeries: true, year: 2021)
    let old = MediaCard(id: 3, posterURL: "", title: "Old", isSeries: false, year: 1999)
    var filter = LibraryFilter()
    filter.contentTypes = [.movie]
    XCTAssertEqual(LibrarySectionCatalog.apply(filter, to: [movie, show, old], sorted: false).map(\.id), [1, 3])
    filter.years = YearRange(from: 2020, to: 2029)
    XCTAssertEqual(LibrarySectionCatalog.apply(filter, to: [movie, show, old], sorted: false).map(\.id), [1])
    filter.contentTypes = [.serial]
    XCTAssertEqual(LibrarySectionCatalog.apply(filter, to: [movie, show, old], sorted: false).map(\.id), [2])
  }

  /// «Концерты» over All Bookmarks kept every film (Sasha, 2026-12-25): each kind of the
  /// TV's Type chip keeps its own titles only.
  func testEachTypeKeepsItsOwnTitles() {
    let types = ["movie", "serial", "concert", "documovie", "docuserial", "tvshow"]
    let cards = types.enumerated().map { MediaCard(MediaItem.mock(id: $0.offset + 1, type: $0.element)) }
    func kept(_ kinds: Set<CatalogKind>) -> [Int] {
      var filter = LibraryFilter()
      filter.kinds = kinds
      return LibrarySectionCatalog.apply(filter, to: cards, sorted: false).map(\.id)
    }
    XCTAssertEqual(kept([.movies]), [1])
    XCTAssertEqual(kept([.series]), [2])
    XCTAssertEqual(kept([.concerts]), [3])
    XCTAssertEqual(kept([.documentaries]), [4, 5])
    XCTAssertEqual(kept([.tvShows]), [6])
    XCTAssertEqual(kept([.movies, .concerts]), [1, 3])
    XCTAssertEqual(kept([.anime]), [])
  }

  func testAnimeAndShortsGoByGenre() throws {
    let anime = try XCTUnwrap(GenreVocabulary.genre(id: "anime"))
    let short = try XCTUnwrap(GenreVocabulary.genre(id: "short"))
    let cards = [MediaCard(id: 1, posterURL: "", title: "A", isSeries: true, genres: [anime]),
                 MediaCard(id: 2, posterURL: "", title: "B", genres: [short]),
                 MediaCard(id: 3, posterURL: "", title: "C")]
    var filter = LibraryFilter()
    filter.kinds = [.anime]
    XCTAssertEqual(LibrarySectionCatalog.apply(filter, to: cards, sorted: false).map(\.id), [1])
    filter.kinds = [.shorts]
    XCTAssertEqual(LibrarySectionCatalog.apply(filter, to: cards, sorted: false).map(\.id), [2])
  }

  /// Picking the checked order again turns it round; a title without the value stays last.
  func testSortFollowsItsDirection() {
    let cards = [MediaCard(id: 1, posterURL: "", title: "B", year: 2020),
                 MediaCard(id: 2, posterURL: "", title: "A"),
                 MediaCard(id: 3, posterURL: "", title: "C", year: 2024)]
    func order(_ sort: MediaSortOrder, descending: Bool) -> [Int] {
      LibrarySectionCatalog.apply(LibraryFilter(sort: sort, sortDescending: descending),
                                  to: cards, sorted: true).map(\.id)
    }
    XCTAssertEqual(order(.year, descending: true), [3, 1, 2])
    XCTAssertEqual(order(.year, descending: false), [1, 3, 2])
    XCTAssertEqual(order(.title, descending: false), [2, 1, 3])
    XCTAssertEqual(order(.title, descending: true), [3, 1, 2])
    XCTAssertEqual(order(.recentlyAdded, descending: true), [1, 2, 3])
    XCTAssertEqual(order(.recentlyAdded, descending: false), [3, 2, 1])
  }

  func testContinueCardForASeriesIsTheWideTitleAndPlays() {
    let item = WatchingItem(id: 4, type: "serial", title: "Пантеон / Pantheon",
                            posters: posters, total: 16, watched: 3)
    let card = LibrarySectionCatalog.continueCard(for: item, history: nil)
    XCTAssertEqual(card.id, 4)
    XCTAssertTrue(card.isSeries)
    XCTAssertEqual(card.primaryAction, .play)
    XCTAssertEqual(card.landscapeImageURL, "https://x/item/wide/1.jpg")
  }

  /// Without wide art it stays a wide card: a poster among them stood twice as tall as the row.
  func testCardsWithNoWideArtStayWide() {
    let bare = Posters(small: "", medium: "https://x/img/poster/by/tmdb/tv/5", big: "", wide: nil)
    let item = WatchingItem(id: ExternalTitle(tmdbID: 5, isSeries: true).itemID, type: "serial", title: "A",
                            posters: bare, total: 5, watched: 1)
    XCTAssertTrue(LibrarySectionCatalog.continueCard(for: item, history: nil).isLandscape)
    let entry = HistoryEntry(item: .init(id: 8, type: "movie", title: "B", posters: bare),
                             media: .init(id: 9, number: 1), time: 1, lastSeen: 1_700_000_000)
    XCTAssertTrue(HistoryView.card(for: entry, id: 42).isLandscape)
  }

  /// Continue is the unfinished films, then the unfinished series kino.pub lists less the
  /// followed ones — Subscriptions shows those.
  @MainActor
  func testContinueLeavesOutSubscriptions() async throws {
    // The app under test may still be asking for the same lists: its answer is not this service's.
    WatchingListCache.shared.clear()
    let service = VideoContentServiceMock(watchingSerials: { subscribedOnly in
      let posters = Posters(small: "", medium: "", big: "", wide: "https://x/item/wide/1.jpg")
      let followed = WatchingItem(id: 1, type: "serial", title: "A", posters: posters, total: 5, watched: 1)
      let other = WatchingItem(id: 2, type: "serial", title: "B", posters: posters, total: 5, watched: 0)
      return subscribedOnly ? [followed] : [followed, other]
    }, watchingMovies: {
      [WatchingItem(id: 3, type: "movie", title: "Тихая жизнь / Quiet Life",
                    posters: Posters(small: "", medium: "", big: "", wide: "https://x/item/wide/3.jpg"))]
    })
    let store = ContentStore(disk: RowSnapshotStore(directory: FileManager.default.temporaryDirectory
                               .appendingPathComponent(UUID().uuidString, isDirectory: true)),
                             viewer: ViewerStateReaderMock())
    let catalog = LibrarySectionCatalog(contentService: service, authState: Self.authorized(),
                                        errorHandler: ErrorHandler(), store: store)
    await catalog.activate(.unwatched)
    XCTAssertEqual(catalog.cards.map(\.id), [3, 2])
    XCTAssertEqual(catalog.cards.first?.primaryAction, .play)
    XCTAssertEqual(catalog.cards.first?.isLandscape, true)
  }

  /// The page a list left behind is on screen while the filters' genres are still on their way.
  @MainActor
  func testStoredCardsDoNotWaitForTheFiltersLists() async throws {
    let (answers, answer) = AsyncStream<Void>.makeStream()
    let service = VideoContentServiceMock(genres: {
      for await _ in answers { break }
      return [MediaGenre(id: 1, title: "Комедия")]
    })
    let store = ContentStore(disk: RowSnapshotStore(directory: FileManager.default.temporaryDirectory
                               .appendingPathComponent(UUID().uuidString, isDirectory: true)),
                             viewer: ViewerStateReaderMock())
    store.setItems([.card(MediaCard(id: 7, posterURL: "", title: "A"))], for: .folder(1))
    let catalog = LibrarySectionCatalog(contentService: service, authState: Self.authorized(),
                                        errorHandler: ErrorHandler(), store: store)
    let activation = Task { await catalog.activate(.folder(1)) }
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(catalog.cards.map(\.id), [7])
    answer.yield()
    await activation.value
    XCTAssertEqual(catalog.genres.map(\.id), [1])
  }

  @MainActor
  private static func authorized() -> AuthState {
    let state = AuthState(authService: AuthorizationServiceMock(), accessTokenService: AccessTokenServiceMock())
    state.userState = .authorized
    return state
  }

  func testHistoryCardPlaysUsesWideArtAndWordsTheEpisode() {
    let entry = HistoryEntry(
      item: .init(id: 8, type: "serial", title: "Пантеон / Pantheon", posters: posters),
      media: .init(id: 971, number: 6, snumber: 2, thumbnail: "thumb.jpg", duration: 2500),
      time: 400,
      lastSeen: 1_700_000_000
    )
    let card = HistoryView.card(for: entry, id: 42)
    XCTAssertEqual(card.primaryAction, .play)
    XCTAssertEqual(card.landscapeImageURL, "https://x/item/wide/1.jpg")
    XCTAssertNotEqual(card.landscapeImageURL, "thumb.jpg")
    // The half of «Пантеон / Pantheon» shown follows the system language (an English
    // simulator gets «Pantheon · S2 E6»), as the episode reference does.
    XCTAssertTrue(card.title.contains("Пантеон") || card.title.contains("Pantheon"), card.title)
    XCTAssertTrue(card.title.contains(EpisodeText(season: 2, number: 6).text(for: .historyRow)))
    XCTAssertEqual(card.subtitle, HistoryEventText(entry.lastSeenDate)?.formatted())
    XCTAssertNil(card.overlayLabel)
  }

  /// «Объединять сериалы»: episodes in a row are one card that counts them; one on its own is
  /// still that episode, and the same series further down is its own card.
  func testEpisodesInARowFoldIntoOneCard() throws {
    func play(_ id: Int, _ item: Int, season: Int = 5, episode: Int?, daysAgo: Double) -> MediaCard {
      MediaCard(id: id, posterURL: "", title: episode.map { "A \(item) · \($0)" } ?? "A \(item)",
                watchedAt: Date(timeIntervalSince1970: 1_700_000_000 - daysAgo * 86_400),
                progress: 0.5, landscapeImageURL: "https://example.com/\(item).jpg", itemID: item,
                video: episode, season: episode.map { _ in season }, isSeries: episode != nil,
                durationSeconds: 3_000, primaryAction: .play,
                originalTitle: episode.map { "B \(item) · \($0)" })
    }
    let plays = [play(1, 10, episode: 1, daysAgo: 0), play(2, 20, episode: nil, daysAgo: 1),
                 // Episode 3 was played twice.
                 play(3, 10, episode: 3, daysAgo: 2), play(4, 10, episode: 3, daysAgo: 2),
                 play(5, 10, season: 4, episode: 2, daysAgo: 41), play(6, 30, episode: 1, daysAgo: 42),
                 play(7, 20, episode: nil, daysAgo: 43), play(8, 30, episode: 1, daysAgo: 44)]
    let joined = HistoryView.joiningShows(plays)
    XCTAssertEqual(joined.map(\.id), [1, 2, 3, 6])

    XCTAssertEqual(joined[0], plays[0], "one episode on its own is that episode")
    XCTAssertEqual(joined[3], plays[5], "one episode played twice is its newest play")
    XCTAssertTrue(joined[1].opensPlayerOnSelect, "a film still plays")

    let show = joined[2]
    XCTAssertEqual(show.itemID, 10)
    XCTAssertEqual(show.catalogTitle, "A 10")
    XCTAssertEqual(show.originalTitle, "B 10")
    XCTAssertEqual(show.watchedAt, plays[2].watchedAt)
    XCTAssertEqual(show.playGroup, .init(seasons: 2, episodes: 2))
    XCTAssertEqual(show.playGroup?.caption, [SeasonCountText(2)?.formatted(), UnwatchedEpisodesCountText(2).formatted()]
      .compactMap { $0 }.joined(separator: ", "))
    XCTAssertNil(show.season)
    XCTAssertNil(show.video)
    XCTAssertNil(show.progress)
    XCTAssertNil(show.durationSeconds)
    XCTAssertFalse(show.opensPlayerOnSelect)

    // A press lists them, first to last, and each still plays.
    let run = try XCTUnwrap(HistoryRun(show, in: plays))
    XCTAssertEqual(run.episodes.map(\.id), [5, 3])
    XCTAssertEqual(run.seasons.map(\.number), [4, 5])
    XCTAssertTrue(run.episodes.allSatisfy(\.opensPlayerOnSelect))
    XCTAssertNil(HistoryRun(joined[0], in: plays), "an episode on its own opens nothing")
  }

  /// History names each play's type: that is what narrows it, and it outlives the disk.
  func testHistoryIsNarrowedByTheTypeOfEachPlay() throws {
    let types = ["movie", "3d", "serial", "documovie", "docuserial", "tvshow", "concert"]
    let plays = HistoryView.cards(from: types.enumerated().map { index, type in
      HistoryEntry(item: .init(id: index + 1, type: type, title: "A"),
                   media: .init(id: 100 + index, number: 1, snumber: type.contains("serial") || type == "tvshow" ? 1 : nil),
                   time: 60, lastSeen: 1_700_000_000 - index)
    })
    let stored = try JSONDecoder().decode([MediaCard].self, from: JSONEncoder().encode(plays))
    func ids(_ kind: CatalogKind?) -> [Int] { HistoryKindFilter.plays(stored, of: kind).map(\.itemID) }
    XCTAssertEqual(ids(nil), [1, 2, 3, 4, 5, 6, 7])
    XCTAssertEqual(ids(.movies), [1, 2])
    XCTAssertEqual(ids(.series), [3])
    XCTAssertEqual(ids(.documentaries), [4, 5])
    XCTAssertEqual(ids(.tvShows), [6])
    XCTAssertEqual(ids(.concerts), [7])
    XCTAssertTrue(plays.allSatisfy { $0.genres.isEmpty }, "a genre would be printed under the poster")
  }

  /// A concert on page 4 is found without a scroll; a type that is nowhere stops at the budget
  /// and offers to go on.
  @MainActor
  func testHistoryLooksThroughOlderPagesForAPickedType() async throws {
    final class Log: @unchecked Sendable {
      private let lock = NSLock()
      private var asked: [Int] = []
      var pages: [Int] { lock.withLock { asked } }
      func note(_ page: Int) { lock.withLock { asked.append(page) } }
    }
    let log = Log()
    let service = VideoContentServiceMock(history: { page in
      log.note(page)
      return HistoryData.mock(data: [HistoryEntry(item: .init(id: page, type: page == 4 ? "concert" : "movie", title: "A"),
                                                  media: .init(id: 100 + page, number: 1), time: 60,
                                                  lastSeen: 1_700_000_000 - page)],
                              pagination: Pagination(total: 40, current: page, perpage: 1))
    })
    let store = ContentStore(disk: RowSnapshotStore(directory: FileManager.default.temporaryDirectory
                               .appendingPathComponent(UUID().uuidString, isDirectory: true)),
                             viewer: ViewerStateReaderMock())
    let catalog = LibrarySectionCatalog(contentService: service, authState: Self.authorized(),
                                        errorHandler: ErrorHandler(), store: store)
    func settle() async throws {
      for _ in 0..<200 where catalog.isSearchingHistory { try await Task.sleep(for: .milliseconds(20)) }
    }
    await catalog.activate(.history)
    catalog.historyKind = .concerts
    try await settle()
    XCTAssertEqual(catalog.cards.map(\.itemID), [4])
    XCTAssertEqual(log.pages.count, 1 + HistoryKindFilter.pageBudget)
    XCTAssertFalse(catalog.canSearchOlderHistory)

    catalog.historyKind = .tvShows
    try await settle()
    XCTAssertTrue(catalog.cards.isEmpty)
    XCTAssertTrue(catalog.canSearchOlderHistory)
    let asked = log.pages.count
    catalog.searchOlderHistory()
    try await settle()
    XCTAssertEqual(log.pages.count, asked + HistoryKindFilter.pageBudget)
    XCTAssertEqual(Set(log.pages).count, log.pages.count, "no page twice")

    catalog.historyKind = nil
    XCTAssertEqual(catalog.cards.count, log.pages.count)
  }

#if os(tvOS)
  @MainActor
  func testHistoryHeaderHasTheOptionAndNoSort() {
    let catalog = LibrarySectionCatalog(contentService: VideoContentServiceMock(), authState: Self.authorized(),
                                        errorHandler: ErrorHandler())
    let chips = TVSearchFilters.libraryHeaderChips(catalog: catalog, section: .history)
    XCTAssertEqual(chips.map(\.id), [TVSearchFilters.viewOptions, TVSearchFilters.type])
    let dates = Set(HistorySectioning.choices.map(\.rawValue))
    XCTAssertEqual(chips[0].menu?.selectedIDs.intersection(dates), [HistorySectioning.current.rawValue])
  }
#endif

#if os(tvOS) || os(macOS)
  /// A run of episodes over five pages is one card, and the title after it is still reached:
  /// the grid asks for a page once per length, so pages that add no card must not stop it.
  /// Switching the option off and on lays out what is loaded, with no request.
  @MainActor
  func testHistoryCombinesAShowAcrossPages() async throws {
    let defaults = UserDefaults.standard
    let stored = defaults.string(forKey: HistoryGrouping.storageKey)
    defer { defaults.set(stored, forKey: HistoryGrouping.storageKey) }
    defaults.set(HistoryGrouping.byShow.rawValue, forKey: HistoryGrouping.storageKey)

    let service = VideoContentServiceMock(history: { page in
      let entries = (0..<2).map { offset -> HistoryEntry in
        let index = (page - 1) * 2 + offset
        // An episode, a film, then the run; another series on the last page.
        let isFilm = index == 1, isLast = page == 6
        return HistoryEntry(item: .init(id: isFilm ? 3 : isLast ? 2 : 1, type: isFilm ? "movie" : "serial", title: "A"),
                            media: .init(id: 100 + index, number: isFilm ? 1 : 20 - index, snumber: isFilm ? nil : 1),
                            time: 60, lastSeen: 1_700_000_000 - index * 3_600)
      }
      return HistoryData.mock(data: entries, pagination: Pagination(total: 6, current: page, perpage: 2))
    })
    let store = ContentStore(disk: RowSnapshotStore(directory: FileManager.default.temporaryDirectory
                               .appendingPathComponent(UUID().uuidString, isDirectory: true)),
                             viewer: ViewerStateReaderMock())
    let catalog = LibrarySectionCatalog(contentService: service, authState: Self.authorized(),
                                        errorHandler: ErrorHandler(), store: store)
    await catalog.activate(.history)
    XCTAssertEqual(catalog.cards.map(\.itemID), [1, 3])

    // The run starts on page 2; asked once more, the list goes on to where it ends.
    catalog.loadMoreContent(after: try XCTUnwrap(catalog.cards.last))
    for _ in 0..<100 where catalog.cards.count < 3 { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(catalog.cards.map { $0.playGroup?.episodes }, [nil, nil, 2])
    let run = try XCTUnwrap(catalog.cards.last)
    for _ in 0..<100 where catalog.cards.count < 4 {
      catalog.loadMoreContent(after: run)
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(catalog.cards.map(\.itemID), [1, 3, 1, 2])
    XCTAssertFalse(catalog.hasMorePages)
    XCTAssertEqual(catalog.cards.map { $0.playGroup?.episodes }, [nil, nil, 8, 2])

    let show = catalog.cards[2]
    XCTAssertEqual(show.id, run.id, "a run grows where it is")
    XCTAssertEqual(catalog.run(of: show)?.episodes.count, 8)
    XCTAssertEqual(catalog.cards.count, 4)

    defaults.set(HistoryGrouping.none.rawValue, forKey: HistoryGrouping.storageKey)
    catalog.groupingChanged()
    XCTAssertEqual(catalog.cards.count, 12)
  }
#endif

#if os(tvOS)
  /// Apple TV: the episode alone, the same at rest and under focus, and no time.
  func testHistoryTileSaysOnlyTheEpisode() {
    let entry = HistoryEntry(
      item: .init(id: 8, type: "serial", title: "Очень странные дела / Stranger Things", posters: posters),
      media: .init(id: 971, number: 1, snumber: 5, thumbnail: "thumb.jpg", duration: 2500),
      time: 400,
      lastSeen: 1_700_000_000
    )
    let card = HistoryView.card(for: entry, id: 42)
    let item = TVUIKitMediaItem(card: card)
    XCTAssertEqual(item.caption, EpisodeText(season: 5, number: 1).text(for: .historyRow))
    XCTAssertNil(item.focusedCaption)
    XCTAssertNil(item.captionOverTitledArt)
    XCTAssertNil(item.detail)
    XCTAssertEqual(item.focusGlyph, .play)
    XCTAssertTrue(item.spokenDetail?.contains(card.title) == true, "VoiceOver names the series")
  }

  func testHistoryTileOfAFilmSaysItsTitle() {
    let entry = HistoryEntry(item: .init(id: 9, type: "movie", title: "Дюна", posters: posters),
                             media: .init(id: 972, number: 1, duration: 9_000), time: 400, lastSeen: 1_700_000_000)
    let item = TVUIKitMediaItem(card: HistoryView.card(for: entry, id: 43))
    XCTAssertEqual(item.caption, "Дюна")
    XCTAssertNil(item.detail)
  }
#endif

  /// Notes-style headings: today, yesterday, the week, the month, this year's months,
  /// earlier years — each card's watched line saying only what its heading doesn't.
  func testHistoryGroupsByDateLikeNotes() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    func at(_ y: Int, _ m: Int, _ d: Int) -> TimeInterval {
      calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!.timeIntervalSince1970
    }
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 18))!
    let cards = [
      historyCard(id: 1, lastSeen: at(2026, 12, 6)),
      historyCard(id: 2, lastSeen: at(2026, 12, 5)),
      historyCard(id: 3, lastSeen: at(2026, 12, 2)),
      historyCard(id: 4, lastSeen: at(2026, 12, 1)),
      historyCard(id: 5, lastSeen: at(2026, 11, 20)),
      historyCard(id: 6, lastSeen: at(2026, 10, 3)),
      historyCard(id: 7, lastSeen: at(2025, 4, 1))
    ]
    let sections = HistorySectioning.byDate.sections(for: cards, now: now, calendar: calendar)
    XCTAssertEqual(sections.map(\.id),
                   ["today", "yesterday", "previous7", "previous30", "month-10", "year-2025"])
    XCTAssertEqual(sections.map { $0.cards.map(\.id) }, [[1], [2], [3, 4], [5], [6], [7]])
    XCTAssertEqual(sections.map(\.watchedStyle),
                   [.time, .time, .weekdayAndTime, .dayAndTime, .dayAndTime, .dayAndTime])
    XCTAssertEqual(sections[5].title, "2025")
  }

  /// By month: a name alone this year, with its year before that; and no headings at all.
  func testHistoryGroupsByMonthOrNotAtAll() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    func at(_ y: Int, _ m: Int, _ d: Int) -> Date {
      calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }
    let cards = [at(2026, 12, 6), at(2026, 12, 1), at(2026, 11, 20), at(2025, 12, 30), at(2025, 11, 3)]
      .enumerated().map { historyCard(id: $0.offset, lastSeen: $0.element.timeIntervalSince1970) }
    let sections = HistorySectioning.month.sections(for: cards, now: at(2026, 12, 6), calendar: calendar)
    let december = HistoryPeriod.month(12).title(calendar: calendar)
    let november = HistoryPeriod.month(11).title(calendar: calendar)
    XCTAssertEqual(sections.map(\.title), [december, november, "\(december) 2025", "\(november) 2025"])
    XCTAssertEqual(sections.map { $0.cards.map(\.id) }, [[0, 1], [2], [3], [4]])
    XCTAssertTrue(HistorySectioning.none.sections(for: cards).isEmpty)
  }

  /// A stored «day» (the old per-day headings) reads as the new dated headings.
  func testStoredDaySectioningIsByDate() {
    XCTAssertEqual(HistorySectioning(rawValue: "day"), .byDate)
  }

  private func historyCard(id: Int, lastSeen: TimeInterval) -> MediaCard {
    MediaCard(id: id, posterURL: "", title: "T\(id)",
              watchedAt: Date(timeIntervalSince1970: lastSeen),
              landscapeImageURL: "wide.jpg")
  }
}
