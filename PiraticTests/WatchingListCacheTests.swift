//
//  WatchingListCacheTests.swift
//  PiraticTests
//

import XCTest
import Observation
import Synchronization
@testable import KinoPubBackend
import PiraticMedia
import PiraticUI
@testable import Piratic

@MainActor
final class WatchingListCacheTests: XCTestCase {

  override func setUp() async throws {
    try await super.setUp()
    WatchingListCache.shared.clear()
  }

  override func tearDown() async throws {
    WatchingListCache.shared.clear()
    try await super.tearDown()
  }

  func testAutomaticCheckSharesRecentBadgeReadButRespectsExpiryAndForce() async throws {
    let box = WatchingFetchBox()
    let service = box.service()
    let cache = WatchingListCache.shared
    let list = WatchingListCache.List.serials(subscribed: true)
    _ = try await cache.items(list, using: service)
    _ = try await cache.automaticCheck(list, using: service)
    XCTAssertEqual(box.serialFetchesSubscribed, 1)
    _ = try await cache.automaticCheck(list, using: service, now: Date().addingTimeInterval(16))
    XCTAssertEqual(box.serialFetchesSubscribed, 2)
    _ = try await cache.items(list, using: service, force: true)
    XCTAssertEqual(box.serialFetchesSubscribed, 3)
  }

  func testCacheHitSkipsSecondNetworkCall() async throws {
    let box = WatchingFetchBox()
    let service = box.service()
    let cache = WatchingListCache.shared
    cache.clear()

    let first = try await cache.movies(using: service)
    let second = try await cache.movies(using: service)
    XCTAssertEqual(first.map(\.id), [1])
    XCTAssertEqual(second.map(\.id), [1])
    XCTAssertEqual(box.movieFetches, 1)
  }

  /// The menu's «Недосмотрено» counts what its page lists: films and unfollowed series, once each.
  func testUnfinishedTotalLeavesFollowedSeriesOut() async throws {
    func item(_ id: Int, _ type: String, watched: Int = 0) -> WatchingItem {
      WatchingItem(id: id, type: type, title: "T\(id)", posters: WatchingFetchBox.emptyPosters,
                   total: 10, watched: watched, new: 10 - watched)
    }
    let box = WatchingFetchBox()
    box.movies = [item(1, "movie"), item(2, "movie")]
    box.serialsSubscribed = [item(3, "serial", watched: 4), item(4, "serial", watched: 10)]
    box.serialsUnsubscribed = [item(3, "serial"), item(5, "serial"), item(5, "serial")]
    let service = box.service()
    let cache = WatchingListCache.shared

    _ = try await cache.movies(using: service)
    XCTAssertNil(cache.unfinishedTotal, "not counted from half of the lists")
    await cache.refreshCounts(using: service)
    XCTAssertEqual(cache.unfinishedTotal, 3)
    XCTAssertEqual(box.movieFetches, 1, "a warm list is not asked for again")
    XCTAssertEqual(cache.followedEpisodeTotal, 6)
    XCTAssertEqual(cache.followedShowsWithNew, 1)

    cache.invalidate()
    XCTAssertEqual(cache.unfinishedTotal, 3, "the number stays while the lists are fetched again")
    cache.clear()
    XCTAssertNil(cache.unfinishedTotal)
  }

  /// The player closed on a watched episode: the followed list is asked again once Кинопаб was
  /// told, and only for a series that is in it.
  func testAWatchedEpisodeLeavesTheCountAtOnce() async throws {
    let box = WatchingFetchBox()
    let service = box.service()
    let cache = WatchingListCache.shared
    let store = AppContext.shared.contentStore
    await cache.refreshFollowed(using: service)
    let before = try XCTUnwrap(cache.followedEpisodeTotal)
    let revision = cache.followedListRevision

    await cache.episodeWatched(of: 999_999, store: store, using: service, after: nil)
    XCTAssertEqual(box.serialFetchesSubscribed, 1, "not followed: nothing to ask")

    let sent = Task { @MainActor in
      box.serialsSubscribed = [WatchingItem(id: 2, type: "serial", title: "S", posters: WatchingFetchBox.emptyPosters,
                                            total: 10, watched: 2, new: 1)]
    }
    await cache.episodeWatched(of: 2, store: store, using: service, after: sent)
    XCTAssertEqual(box.serialFetchesSubscribed, 2)
    XCTAssertEqual(cache.followedEpisodeTotal, before - 1)
    XCTAssertGreaterThan(cache.followedListRevision, revision)
  }

  /// One number on the app icon and inside, whichever of the two the setting picks.
  func testNewEpisodesCountFollowsTheIconSetting() async throws {
    let key = AppIconBadgePreferences.modeKey
    let saved = UserDefaults.standard.string(forKey: key)
    defer {
      UserDefaults.standard.set(saved, forKey: key)
      NewEpisodesCount.shared.readSetting()
    }
    let box = WatchingFetchBox()
    box.serialsSubscribed = [3, 4].map {
      WatchingItem(id: $0, type: "serial", title: "T", posters: WatchingFetchBox.emptyPosters,
                   total: 12, watched: 2, new: 10)
    }
    XCTAssertNil(NewEpisodesCount.shared.count(isSignedOut: false))
    _ = try await WatchingListCache.shared.serials(subscribedOnly: true, using: box.service())
    let calendar = SubscriptionCalendar.shared

    UserDefaults.standard.set(AppIconBadgePreferences.Mode.unwatchedEpisodes.rawValue, forKey: key)
    NewEpisodesCount.shared.readSetting()
    XCTAssertEqual(NewEpisodesCount.shared.count(isSignedOut: false), 20 + calendar.localUnwatchedTotal)

    UserDefaults.standard.set(AppIconBadgePreferences.Mode.showsWithNewEpisodes.rawValue, forKey: key)
    NewEpisodesCount.shared.readSetting()
    XCTAssertEqual(NewEpisodesCount.shared.count(isSignedOut: false), 2 + calendar.localUnwatched.count)

    // What the last account's list said is not the guest's: theirs are the device's own follows.
    let kept = KinoPubKeptLibrary.shared.unplacedFollows.compactMap(\.unwatchedEpisodes)
    XCTAssertEqual(NewEpisodesCount.shared.count(isSignedOut: true), kept.count + calendar.localUnwatched.count)
  }

  func testInFlightCallsCoalesce() async throws {
    let box = WatchingFetchBox(delayNanoseconds: 120_000_000)
    let service = box.service()
    let cache = WatchingListCache.shared
    cache.clear()

    async let a = cache.serials(subscribedOnly: true, using: service)
    async let b = cache.serials(subscribedOnly: true, using: service)
    let (left, right) = try await (a, b)
    XCTAssertEqual(left.map(\.id), [2])
    XCTAssertEqual(right.map(\.id), [2])
    XCTAssertEqual(box.serialFetchesSubscribed, 1)
  }

  func testInvalidateForcesRefetch() async throws {
    let box = WatchingFetchBox()
    let service = box.service()
    let cache = WatchingListCache.shared
    cache.clear()

    _ = try await cache.movies(using: service)
    cache.invalidate()
    box.movies = [WatchingItem(id: 9, type: "movie", title: "B", posters: WatchingFetchBox.emptyPosters)]
    let again = try await cache.movies(using: service)
    XCTAssertEqual(again.map(\.id), [9])
    XCTAssertEqual(box.movieFetches, 2)
  }

  func testForceBypassesWarmCache() async throws {
    let box = WatchingFetchBox()
    let service = box.service()
    let cache = WatchingListCache.shared
    cache.clear()

    _ = try await cache.serials(subscribedOnly: false, using: service)
    box.serialsUnsubscribed = [
      WatchingItem(id: 7, type: "serial", title: "C", posters: WatchingFetchBox.emptyPosters)
    ]
    let forced = try await cache.serials(subscribedOnly: false, using: service, force: true)
    XCTAssertEqual(forced.map(\.id), [7])
    XCTAssertEqual(box.serialFetchesUnsubscribed, 2)
  }

  func testCachedItemReadsWarmSubscribedSerialWithoutFetch() async throws {
    let box = WatchingFetchBox()
    let service = box.service()
    let cache = WatchingListCache.shared
    cache.clear()

    XCTAssertNil(cache.cachedItem(id: 2, subscribed: true))
    _ = try await cache.serials(subscribedOnly: true, using: service)
    let item = cache.cachedItem(id: 2, subscribed: true)
    XCTAssertEqual(item?.id, 2)
    XCTAssertEqual(item?.unwatchedCount, 9)
    XCTAssertEqual(box.serialFetchesSubscribed, 1,
                   "lookup must not hit the network again")
  }

  func testContentStorePaintsUnwatchedCountFromWarmWatchingCache() async throws {
    let box = WatchingFetchBox()
    let service = box.service()
    let cache = WatchingListCache.shared
    cache.clear()
    _ = try await cache.serials(subscribedOnly: true, using: service)

    let viewer = ViewerStateReaderMock()
    viewer.overlays[.title(2)] = ViewerOverlay(isFollowing: true)
    let disk = FileManager.default.temporaryDirectory
      .appendingPathComponent("WatchingListCacheChrome-\(UUID().uuidString)", isDirectory: true)
    let store = ContentStore(disk: RowSnapshotStore(directory: disk), viewer: viewer)
    // Catalog-shaped card: following, but no unwatchedEpisodes of its own.
    store.setItems([.card(MediaCard(id: 2, posterURL: "", title: "S", isSeries: true,
                                    viewerState: ViewerState(isFollowing: true)))],
                   for: .homeSection("chrome-test"))
    XCTAssertEqual(store.cards(.homeSection("chrome-test")).first?.unwatchedEpisodes, 9)
  }

  func testContentStoreWatchInvalidateClearsWatchingCache() async throws {
    let box = WatchingFetchBox()
    let service = box.service()
    let cache = WatchingListCache.shared
    cache.clear()
    _ = try await cache.movies(using: service)
    XCTAssertEqual(box.movieFetches, 1)

    let disk = FileManager.default.temporaryDirectory
      .appendingPathComponent("WatchingListCacheTests-\(UUID().uuidString)", isDirectory: true)
    let store = ContentStore(disk: RowSnapshotStore(directory: disk),
                             viewer: ViewerStateReaderMock())
    store.setItems([.card(MediaCard(id: 1, posterURL: "", title: "x"))], for: .continueWatching)
    store.invalidate(family: .watch)

    box.movies = [WatchingItem(id: 3, type: "movie", title: "D", posters: WatchingFetchBox.emptyPosters)]
    let after = try await cache.movies(using: service)
    XCTAssertEqual(after.map(\.id), [3])
    XCTAssertEqual(box.movieFetches, 2)
  }

  // MARK: - «Новые серии»: one count everywhere

  /// The tab's badge, the page's subtitle, the Watching covers and Library Following all
  /// count from the followed list: a caught-up series (its `new` not yet cleared) counts
  /// nothing anywhere. The badge summed `new` while the covers counted `total − watched`.
  func testNewEpisodesBadgeSubtitleAndCoversAgree() {
    let posters = WatchingFetchBox.emptyPosters
    let followed = [
      WatchingItem(id: 128431, type: "serial", title: "Яга / Yaga", posters: posters,
                   total: 6, watched: 4, new: 2),
      WatchingItem(id: 128597, type: "serial", title: "Ноктюрн / Nocturne", posters: posters,
                   total: 5, watched: 4, new: 1),
      WatchingItem(id: 7, type: "serial", title: "Досмотрен / Caught up", posters: posters,
                   total: 28, watched: 28, new: 1)
    ]
    let viewer = ViewerStateReaderMock()
    for item in followed { viewer.overlays[.title(item.id)] = ViewerOverlay(isFollowing: true) }
    let disk = FileManager.default.temporaryDirectory
      .appendingPathComponent("NewEpisodesCount-\(UUID().uuidString)", isDirectory: true)
    let store = ContentStore(disk: RowSnapshotStore(directory: disk), viewer: viewer)
    store.setItems(followed.map { .card(WatchlistView.card(for: $0)) }, for: .watchlist)

    let painted = store.cards(.watchlist).map(\.followedUnwatchedEpisodes)
    XCTAssertEqual(painted, [2, 1, nil], "covers")
    XCTAssertEqual(followed.unwatchedEpisodeTotal, 3, "badge")
    XCTAssertEqual(painted.compactMap { $0 }.reduce(0, +), followed.unwatchedEpisodeTotal, "subtitle")
    XCTAssertEqual(followed.map { LibrarySectionCatalog.followingCard(for: $0).followedUnwatchedEpisodes },
                   painted, "Library Following")
  }

  /// A local «not following» on a title the server lists as followed hides its count;
  /// the server's answer replaces it unless the user toggled after the request left.
  func testServerFollowReplacesAStaleLocalMark() {
    let asked = Date()
    XCTAssertEqual(MediaLibraryStore.reconciledFollow(local: false, toggledAt: nil,
                                                      server: true, requestedAt: asked), true,
                   "a mark from an earlier launch or another device")
    XCTAssertEqual(MediaLibraryStore.reconciledFollow(local: false, toggledAt: asked.addingTimeInterval(-60),
                                                      server: true, requestedAt: asked), true,
                   "a toggle the request already carries")
    XCTAssertEqual(MediaLibraryStore.reconciledFollow(local: false, toggledAt: asked.addingTimeInterval(1),
                                                      server: true, requestedAt: asked), false,
                   "a toggle made while the request was out")

    let viewer = ViewerStateReaderMock()
    viewer.overlays[.title(128431)] = ViewerOverlay(isFollowing: false)
    let disk = FileManager.default.temporaryDirectory
      .appendingPathComponent("NewEpisodesStale-\(UUID().uuidString)", isDirectory: true)
    let store = ContentStore(disk: RowSnapshotStore(directory: disk), viewer: viewer)
    let yaga = WatchingItem(id: 128431, type: "serial", title: "Яга / Yaga",
                            posters: WatchingFetchBox.emptyPosters, total: 6, watched: 4, new: 2)
    store.setItems([.card(WatchlistView.card(for: yaga))], for: .watchlist)
    XCTAssertNil(store.cards(.watchlist).first?.followedUnwatchedEpisodes,
                 "what the stale mark did — why it has to be reconciled")
  }

  /// Each followed list fetched from the network reports its ids and when it was asked —
  /// what the app reconciles follow marks with. A cache hit or another list does not.
  func testFollowedListFetchReportsItsIDs() async throws {
    let box = WatchingFetchBox()
    let service = box.service()
    let cache = WatchingListCache.shared
    var reports: [([Int], Date)] = []
    cache.onFollowedSerialsFetched = { reports.append(($0, $1)) }
    defer { cache.onFollowedSerialsFetched = nil }

    let before = Date()
    _ = try await cache.serials(subscribedOnly: false, using: service)
    XCTAssertTrue(reports.isEmpty)
    _ = try await cache.serials(subscribedOnly: true, using: service)
    _ = try await cache.serials(subscribedOnly: true, using: service)
    XCTAssertEqual(reports.map(\.0), [[2]])
    XCTAssertGreaterThanOrEqual(reports.first?.1 ?? .distantPast, before)
  }

  // MARK: - «Новые серии» badge follows the list (2026-11-24)

  /// Sasha's case: Dexter (2 new) followed at launch, then «12 12 12» and «Reggie Dinkins»
  /// (1 each). The badge stayed at 2 while the page said 4 — the badge was the root
  /// view's own number, fetched at sign-in and on a tab switch at most every two minutes.
  /// The arithmetic test above passed: nothing checked that the badge *changes* with the
  /// list. Here the follow path (invalidate + `refreshFollowed`) must move the one number
  /// both read, at once, and it counts episodes (4), not serials (3).
  func testFollowingASeriesMovesTheBadgeAndTheSubtitleAtOnce() async throws {
    let box = WatchingFetchBox()
    let service = box.service()
    let cache = WatchingListCache.shared
    let posters = WatchingFetchBox.emptyPosters
    let dexter = WatchingItem(id: 1, type: "serial", title: "Декстер / Dexter", posters: posters,
                              total: 10, watched: 8, new: 2)
    box.serialsSubscribed = [dexter]
    _ = try await cache.serials(subscribedOnly: true, using: service)
    XCTAssertEqual(cache.followedEpisodeTotal, 2)
    let revision = cache.followedListRevision

    // Follow two more, the way the title page and the card menu do.
    box.serialsSubscribed = [
      dexter,
      WatchingItem(id: 2, type: "serial", title: "12 12 12", posters: posters,
                   total: 3, watched: 2, new: 1),
      WatchingItem(id: 3, type: "serial", title: "Падение и взлёт / Reggie Dinkins", posters: posters,
                   total: 1, watched: 0, new: 1)
    ]
    let disk = FileManager.default.temporaryDirectory
      .appendingPathComponent("FollowMovesBadge-\(UUID().uuidString)", isDirectory: true)
    let store = ContentStore(disk: RowSnapshotStore(directory: disk), viewer: ViewerStateReaderMock())
    store.setItems([.card(WatchlistView.card(for: dexter))], for: .watchlist)

    let badgeRepainted = RepaintFlag()
    withObservationTracking { _ = cache.followedEpisodeTotal } onChange: { badgeRepainted.set() }
    store.invalidate(family: .watch)
    XCTAssertEqual(cache.followedEpisodeTotal, 2, "the badge does not blink to nothing while the list refetches")
    await cache.refreshFollowed(using: service)

    XCTAssertTrue(badgeRepainted.value, "the tab badge reads this number in its body")
    XCTAssertEqual(cache.followedEpisodeTotal, 4, "episodes, not the 3 serials")
    XCTAssertGreaterThan(cache.followedListRevision, revision, "«Новые серии» reloads its covers")
    XCTAssertEqual(box.serialFetchesSubscribed, 2)

    let staleCards = store.cards(.watchlist)
    XCTAssertEqual(WatchlistView.newEpisodesTotal(cached: cache.followedEpisodeTotal, cards: staleCards), 4,
                   "the subtitle says what the badge says, even before the covers reload")
  }

  /// The same list fetched again (a tab switch, Home) changes nothing: no reload of the
  /// page, no repaint. An account switch drops the number.
  func testAnUnchangedListKeepsTheRevisionAndClearDropsTheBadge() async throws {
    let box = WatchingFetchBox()
    let service = box.service()
    let cache = WatchingListCache.shared
    _ = try await cache.serials(subscribedOnly: true, using: service)
    let revision = cache.followedListRevision
    XCTAssertEqual(cache.followedEpisodeTotal, 9, "total 10, watched 1")
    await cache.refreshFollowed(using: service)
    XCTAssertEqual(cache.followedListRevision, revision)
    cache.clear()
    XCTAssertNil(cache.followedEpisodeTotal)
  }
}

/// Set from `withObservationTracking`'s `@Sendable` onChange.
private final class RepaintFlag: Sendable {
  private let flag = Mutex(false)
  func set() { flag.withLock { $0 = true } }
  var value: Bool { flag.withLock { $0 } }
}

/// Counting mock that can `await Task.sleep` so two callers overlap on MainActor.
@MainActor
private final class WatchingFetchBox {
  static let emptyPosters = Posters(small: "", medium: "", big: "")
  var movieFetches = 0
  var serialFetchesSubscribed = 0
  var serialFetchesUnsubscribed = 0
  var delayNanoseconds: UInt64 = 0
  var movies: [WatchingItem] = [
    WatchingItem(id: 1, type: "movie", title: "A", posters: emptyPosters)
  ]
  var serialsSubscribed: [WatchingItem] = [
    WatchingItem(id: 2, type: "serial", title: "S", posters: emptyPosters, total: 10, watched: 1, new: 2)
  ]
  var serialsUnsubscribed: [WatchingItem] = [
    WatchingItem(id: 4, type: "serial", title: "U", posters: emptyPosters, total: 8, watched: 2)
  ]

  init(delayNanoseconds: UInt64 = 0) {
    self.delayNanoseconds = delayNanoseconds
  }

  func service() -> any VideoContentService {
    DelayingWatchingService(box: self)
  }
}

/// Forwards the stock mock, but sleeps before watching GETs so in-flight coalesce is observable.
private struct DelayingWatchingService: VideoContentService {
  let box: WatchingFetchBox
  private let base = VideoContentServiceMock()

  func fetch(shortcut: MediaShortcut, contentType: MediaType, page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    try await base.fetch(shortcut: shortcut, contentType: contentType, page: page, perPage: perPage)
  }
  func search(query: String?, filter: LibraryFilter?, sort: MediaSortOrder?,
              field: SearchItemsRequest.Field?,
              page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    try await base.search(query: query, filter: filter, sort: sort, field: field, page: page, perPage: perPage)
  }
  func autocomplete(query: String) async throws -> [SearchAutocompleteEntry] {
    try await base.autocomplete(query: query)
  }
  func fetchDetails(for id: String, excludeLinks: Bool) async throws -> SingleItemData<MediaItem> {
    try await base.fetchDetails(for: id, excludeLinks: excludeLinks)
  }
  func fetchMediaLinks(mediaId: Int) async throws -> MediaLinks {
    try await base.fetchMediaLinks(mediaId: mediaId)
  }
  func fetchSimilar(for id: String) async throws -> ArrayData<MediaItem> {
    try await base.fetchSimilar(for: id)
  }
  func fetchBookmarks() async throws -> ArrayData<Bookmark> {
    try await base.fetchBookmarks()
  }
  func fetchBookmarkItems(id: String, page: Int?, perPage: Int?) async throws -> BookmarkFolderItemsData {
    try await base.fetchBookmarkItems(id: id, page: page, perPage: perPage)
  }
  func fetchWatchingMovies() async throws -> ArrayData<WatchingItem> {
    await MainActor.run { box.movieFetches += 1 }
    let delay = await MainActor.run { box.delayNanoseconds }
    if delay > 0 { try await Task.sleep(nanoseconds: delay) }
    let items = await MainActor.run { box.movies }
    return ArrayData.mock(data: items)
  }
  func fetchWatchingSerials(subscribedOnly: Bool) async throws -> ArrayData<WatchingItem> {
    let delay = await MainActor.run { () -> UInt64 in
      if subscribedOnly { box.serialFetchesSubscribed += 1 }
      else { box.serialFetchesUnsubscribed += 1 }
      return box.delayNanoseconds
    }
    if delay > 0 { try await Task.sleep(nanoseconds: delay) }
    let items = await MainActor.run {
      subscribedOnly ? box.serialsSubscribed : box.serialsUnsubscribed
    }
    return ArrayData.mock(data: items)
  }
  func fetchHistory(page: Int?, perPage: Int) async throws -> HistoryData {
    try await base.fetchHistory(page: page, perPage: perPage)
  }
  func fetchItems(filter: LibraryFilter, page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    try await base.fetchItems(filter: filter, page: page, perPage: perPage)
  }
  func fetchGenres(for type: MediaType?) async throws -> ArrayData<MediaGenre> {
    try await base.fetchGenres(for: type)
  }
  func fetchCountries() async throws -> ArrayData<Country> {
    try await base.fetchCountries()
  }
  func fetchItemFolders(itemId: Int) async throws -> ArrayData<Bookmark> {
    try await base.fetchItemFolders(itemId: itemId)
  }
  func toggleBookmark(itemId: Int, folderId: Int) async throws {
    try await base.toggleBookmark(itemId: itemId, folderId: folderId)
  }
  func fetchTVChannels() async throws -> [TVChannel] {
    try await base.fetchTVChannels()
  }
}

/// Exercise the actual service and query builder without touching an account.
private actor DetailSession: URLSessionProtocol {
  private(set) var paths: [String] = []
  private var failNext: Bool

  private let resetDuringFirstRead: Bool

  init(failNext: Bool = false, resetDuringFirstRead: Bool = false) {
    self.failNext = failNext
    self.resetDuringFirstRead = resetDuringFirstRead
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let url = try XCTUnwrap(request.url)
    let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    guard request.httpMethod == "GET" else { return (Data("{}".utf8), response) }
    paths.append(url.lastPathComponent + (url.query.map { "?" + $0 } ?? ""))
    if failNext {
      failNext = false
      throw URLError(.timedOut)
    }
    if resetDuringFirstRead, paths.count == 1 {
      // A successful response already on the wire may arrive after sign-out.
      await WatchingListCache.shared.clear()
    } else {
      try await Task.sleep(for: .milliseconds(20))
    }
    switch url.path {
    case "/v1/items", "/v1/items/search", "/v1/items/hot":
      return (try JSONEncoder().encode(PaginatedData<MediaItem>.mock(data: [])), response)
    case "/v1/bookmarks", "/v1/bookmarks/7", "/v1/items/similar", "/v1/collections", "/v1/collections/view":
      return (Data(#"{"items":[]}"#.utf8), response)
    case "/v1/history":
      return (Data(#"{"history":[]}"#.utf8), response)
    default: break
    }
    let item = MediaItem.mock(id: try XCTUnwrap(Int(url.lastPathComponent)))
    return (try JSONEncoder().encode(SingleItemData.mock(data: item)), response)
  }
}

@MainActor
final class TitleDetailRequestTests: XCTestCase {
  func testCatalogueSharesExactReadsAndRefreshBypassesCompletedResults() async throws {
    let session = DetailSession()
    let service = VideoContentServiceImpl(apiClient: APIClient(baseUrl: "https://example.invalid", session: session))
    let filter = LibraryFilter(contentType: .movie)
    async let a = service.fetchItems(filter: filter, page: 1, perPage: 12)
    async let b = service.fetchItems(filter: filter, page: 1, perPage: 12)
    _ = try await (a, b)
    _ = try await service.fetchItems(filter: filter, page: 1, perPage: 12)
    _ = try await service.fetchItems(filter: filter, page: 2, perPage: 12)
    _ = try await service.fetchItems(filter: filter, page: 1, perPage: 24)
    var narrowed = filter
    narrowed.yearFrom = 2024
    narrowed.yearTo = 2026
    _ = try await service.fetchItems(filter: narrowed, page: 1, perPage: 12)
    _ = try await SharedContentRefresh.$active.withValue(true) {
      try await service.fetchItems(filter: filter, page: 1, perPage: 12)
    }
    let paths = await session.paths
    XCTAssertEqual(paths.count, 5)
    XCTAssertEqual(Set(paths).count, 4)
  }

  func testCollectionPagesAndContentsShareOnlyMatchingIDs() async throws {
    let session = DetailSession()
    let service = CollectionsServiceImpl(apiClient: APIClient(baseUrl: "https://example.invalid", session: session))
    for _ in 0..<2 {
      _ = try await service.fetchCollections(page: 1, sort: nil, perpage: 12)
      _ = try await service.fetchCollection(id: 1)
      _ = try await service.fetchCollection(id: 2)
    }
    let paths = await session.paths
    XCTAssertEqual(paths.count, 3)
  }

  func testPersonalAndSearchReadsShareUntilChanged() async throws {
    let session = DetailSession()
    let service = VideoContentServiceImpl(apiClient: APIClient(baseUrl: "https://example.invalid", session: session))
    for _ in 0..<2 {
      _ = try await service.fetchBookmarks()
      _ = try await service.fetchBookmarkItems(id: "7", page: nil, perPage: nil)
      _ = try await service.fetchHistory(page: nil)
      _ = try await service.fetchSimilar(for: "42")
      _ = try await service.search(query: "a+b", filter: nil, sort: nil, field: .title, page: nil, perPage: nil)
      _ = try await service.search(query: "a+b", filter: nil, sort: nil, field: .cast, page: nil, perPage: nil)
    }
    let before = await session.paths
    XCTAssertEqual(before.count, 6)
    try await service.toggleBookmark(itemId: 42, folderId: 7)
    _ = try await service.fetchBookmarks()
    _ = try await service.fetchBookmarkItems(id: "7", page: nil, perPage: nil)
    let after = await session.paths
    XCTAssertEqual(after.count, 8)
  }

  func testAllReadersShareOnlyMatchingQueries() async throws {
    let session = DetailSession()
    let client = APIClient(baseUrl: "https://example.invalid", session: session)
    let home = VideoContentServiceImpl(apiClient: client)
    let detail = VideoContentServiceImpl(apiClient: client)
    async let a = home.fetchDetails(for: "42", excludeLinks: true)
    async let b = detail.fetchDetails(for: "42", excludeLinks: true)
    _ = try await (a, b)
    XCTAssertEqual(detail.detailRead(for: "42", excludeLinks: true)?.item?.id, 42)
    XCTAssertNil(detail.detailRead(for: "42", excludeLinks: false))
    _ = try await detail.fetchDetails(for: "42", excludeLinks: true)
    _ = try await detail.fetchDetails(for: "42")
    _ = try await home.fetchDetails(for: "42")
    _ = try await home.fetchDetails(for: "43", excludeLinks: true)
    let paths = await session.paths
    XCTAssertEqual(paths, ["42?nolinks=1", "42", "43?nolinks=1"])
  }

  func testMutationAndSessionResetDropPersonalResponses() async throws {
    let session = DetailSession()
    let service = VideoContentServiceImpl(apiClient: APIClient(baseUrl: "https://example.invalid", session: session))
    _ = try await service.fetchDetails(for: "42")
    _ = try await service.fetchDetails(for: "42", excludeLinks: true)
    try await service.toggleBookmark(itemId: 42, folderId: 2)
    XCTAssertNil(service.detailRead(for: "42", excludeLinks: false))
    _ = try await service.fetchDetails(for: "42")
    _ = try await service.fetchDetails(for: "42", excludeLinks: true)
    WatchingListCache.shared.clear()
    XCTAssertNil(service.detailRead(for: "42", excludeLinks: true))
    _ = try await service.fetchDetails(for: "42")
    let paths = await session.paths
    XCTAssertEqual(paths, ["42", "42?nolinks=1", "42", "42?nolinks=1", "42"])
  }

  func testLateResponseFromPreviousAccountIsRejected() async throws {
    let session = DetailSession(resetDuringFirstRead: true)
    let service = VideoContentServiceImpl(apiClient: APIClient(baseUrl: "https://example.invalid", session: session))
    do {
      _ = try await service.fetchDetails(for: "42")
      XCTFail("A response from the previous session reached the caller")
    } catch is CancellationError {}
    _ = try await service.fetchDetails(for: "42")
    let paths = await session.paths
    XCTAssertEqual(paths, ["42", "42"])
  }

  func testFailuresRetryAndClientsStaySeparate() async throws {
    let session = DetailSession(failNext: true)
    let first = VideoContentServiceImpl(apiClient: APIClient(baseUrl: "https://example.invalid", session: session))
    let second = VideoContentServiceImpl(apiClient: APIClient(baseUrl: "https://example.invalid", session: session))
    let failed = try? await first.fetchDetails(for: "42")
    XCTAssertNil(failed)
    _ = try await first.fetchDetails(for: "42")
    _ = try await second.fetchDetails(for: "42")
    let paths = await session.paths
    XCTAssertEqual(paths, ["42", "42", "42"])
  }
}

/// Fewer kino.pub requests without staler screens (2026-12-13): which reads are kept for
/// ten minutes, the Continue Watching payloads kept across launches, and the glance at
/// another app that no longer re-asks the watching lists.
@MainActor
final class KinopubRequestBudgetTests: XCTestCase {

  func testCatalogueReadsLastLongerThanPersonalOnes() throws {
    func lifetime(_ string: String) -> TimeInterval {
      SharedContentRequests.lifetime(for: URL(string: string)!)
    }
    let short = SharedContentRequests.lifetime
    let long = SharedContentRequests.catalogueLifetime
    XCTAssertEqual(lifetime("https://api.srvkp.com/v1/items/129352?nolinks=1"), short)
    XCTAssertEqual(lifetime("https://api.srvkp.com/api/v1/items/129352"), short)
    XCTAssertEqual(lifetime("https://api.srvkp.com/v1/bookmarks/2915659"), short)
    XCTAssertEqual(lifetime("https://api.srvkp.com/v1/history?perpage=50"), short)
    XCTAssertEqual(lifetime("https://api.srvkp.com/v1/watching/serials?subscribed=1"), short)
    XCTAssertEqual(lifetime("https://api.srvkp.com/v1/items/similar?id=129352"), long)
    XCTAssertEqual(lifetime("https://api.srvkp.com/v1/items?director=X&perpage=16&sort=-year"), long)
    XCTAssertEqual(lifetime("https://api.srvkp.com/v1/items?genre=30&perpage=50&sort=-created"), long)
    XCTAssertEqual(lifetime("https://api.srvkp.com/api2/v1.1/items/collections/129352"), long)
    XCTAssertEqual(lifetime("https://api.srvkp.com/v1/collections/view?id=919"), long)
    XCTAssertEqual(lifetime("https://api.srvkp.com/v1/items/search?q=drop&perpage=20"), long)
  }

  func testDetailCacheKeepsAPayloadAcrossLaunchesWhileItsVersionHolds() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()
    let first = ContinueWatchingDetailCache(directory: dir, usesDisk: true)
    first.store(item(id: 7), id: 7, version: "1/10/9/-", now: now)
    // The write waits a moment for the rest of the batch, then runs at low priority: a busy CI Mac
    // took over 5 s. The wait ends as soon as the file is there.
    let file = dir.appendingPathComponent("continue-watching-details-v1.json")
    let deadline = Date().addingTimeInterval(30)
    while !FileManager.default.fileExists(atPath: file.path), Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    let relaunched = ContinueWatchingDetailCache(directory: dir, usesDisk: true)
    XCTAssertEqual(relaunched.item(id: 7, version: "1/10/9/-", now: now)?.id, 7)
    XCTAssertNil(relaunched.item(id: 7, version: "2/10/8/-", now: now), "the title moved")
    XCTAssertNil(relaunched.item(id: 7, version: "1/10/9/-",
                                 now: now.addingTimeInterval(ContinueWatchingDetailCache.maxAge + 1)))
    relaunched.forget(7)
    XCTAssertNil(relaunched.item(id: 7, version: "1/10/9/-", now: now))
  }

  /// Past `maxAge` only the marks are asked for again, over the payload of up to a week.
  func testAWholePayloadStandsUnderNewMarksForAWeek() throws {
    let cache = ContinueWatchingDetailCache(directory: nil, usesDisk: false)
    let day: TimeInterval = 24 * 60 * 60
    let read = Date()
    cache.store(item(id: 7, runtimes: [2400, 2400]), id: 7, version: "1/2/1", now: read)
    let nextDay = read.addingTimeInterval(day)
    XCTAssertNil(cache.item(id: 7, version: "1/2/1", now: nextDay), "the marks are a day old")
    XCTAssertNil(cache.anyItem(id: 7, now: nextDay))
    let kept = try XCTUnwrap(cache.kept(id: 7, now: nextDay))
    XCTAssertEqual(kept.payloadAt, read)

    // New marks over it: shown with no request again, and the payload's own week goes on.
    cache.store(kept.item, id: 7, version: "1/2/1", payloadAt: kept.payloadAt, now: nextDay)
    XCTAssertNotNil(cache.item(id: 7, version: "1/2/1", now: nextDay.addingTimeInterval(60)))
    XCTAssertNil(cache.kept(id: 7, now: read.addingTimeInterval(ContinueWatchingDetailCache.payloadMaxAge + 1)))

    // An episode not out yet: its file comes with the count unchanged, so the whole title is asked.
    cache.store(item(id: 8, runtimes: [2400, 0]), id: 8, version: "1/2/1", now: read)
    XCTAssertNotNil(cache.kept(id: 8, now: read.addingTimeInterval(60)))
    XCTAssertNil(cache.kept(id: 8, now: nextDay))
  }

  func testDetailCacheInMemoryForTests() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let cache = ContinueWatchingDetailCache(directory: dir, usesDisk: false)
    cache.store(item(id: 3), id: 3, version: "v")
    XCTAssertEqual(cache.item(id: 3, version: "v")?.id, 3)
    XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
  }

  func testGlanceAtAnotherAppDoesNotRecheck() {
    let start = Date()
    _ = AppAbsence.returnedAfterLongAbsence(now: start.addingTimeInterval(-100))
    AppAbsence.left(at: start)
    XCTAssertFalse(AppAbsence.returnedAfterLongAbsence(now: start.addingTimeInterval(20)))
    AppAbsence.left(at: start.addingTimeInterval(30))
    XCTAssertTrue(AppAbsence.returnedAfterLongAbsence(now: start.addingTimeInterval(30 + AppAbsence.recheckAfter + 1)))
    // No mark (first activation, or the iPhone's Control Center): as before.
    XCTAssertTrue(AppAbsence.returnedAfterLongAbsence(now: start.addingTimeInterval(400)))
  }

  func testQuickReturnRightAfterAnAnswerStillCounts() {
    let start = Date().addingTimeInterval(1_000)
    AppAbsence.left(at: start)
    XCTAssertTrue(AppAbsence.returnedAfterLongAbsence(now: start.addingTimeInterval(AppAbsence.recheckAfter + 1)))
    // Away again a second later and back at once: a new departure, not the last answer.
    let second = start.addingTimeInterval(AppAbsence.recheckAfter + 1.5)
    AppAbsence.left(at: second)
    XCTAssertFalse(AppAbsence.returnedAfterLongAbsence(now: second.addingTimeInterval(0.2)))
  }

  func testClearBeforeAPendingSaveLeavesNoOldAccountOnDisk() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let cache = ContinueWatchingDetailCache(directory: dir, usesDisk: true)
    cache.store(item(id: 9), id: 9, version: "v")
    cache.clear()
    RunLoop.current.run(until: Date().addingTimeInterval(3))
    let relaunched = ContinueWatchingDetailCache(directory: dir, usesDisk: true)
    XCTAssertNil(relaunched.item(id: 9, version: "v"))
  }

  func testReplyFromBeforeAnAccountSwitchIsNotKept() {
    let cache = ContinueWatchingDetailCache(directory: nil, usesDisk: false)
    let before = cache.generation
    cache.clear()
    cache.store(item(id: 4), id: 4, version: "v", generation: before)
    XCTAssertNil(cache.item(id: 4, version: "v"))
    cache.store(item(id: 4), id: 4, version: "v", generation: cache.generation)
    XCTAssertEqual(cache.item(id: 4, version: "v")?.id, 4)
  }

  func testCountsMovedOnlyByThisDevicesFinishedEpisodes() {
    let moved = ContinueWatchingDetailCache.countsMovedOnlyBy
    XCTAssertTrue(moved(1, "3/10/2", "4/10/1"), "one episode finished here")
    XCTAssertTrue(moved(1, "3/10/2", "3/10/2"))
    XCTAssertFalse(moved(1, "3/10/2", "5/10/0"), "a second mark came from elsewhere")
    XCTAssertFalse(moved(0, "3/10/2", "4/10/1"), "nothing finished here")
    XCTAssertFalse(moved(1, "3/10/2", "4/11/2"), "a new episode came out")
  }

  func testLocalFinishKeepsThePayloadUnderTheNewCounts() {
    let cache = ContinueWatchingDetailCache(directory: nil, usesDisk: false)
    let fetched = Date()
    cache.store(item(id: 5), id: 5, version: "3/10/2", now: fetched)
    let finished = WatchRecordValue(itemID: 5, season: 1, episode: 4, position: 2_400, duration: 2_400,
                                    updatedAt: fetched.addingTimeInterval(60))
    XCTAssertNil(cache.itemExplainedLocally(id: 5, version: "4/10/1", plays: [], now: fetched))
    XCTAssertEqual(cache.itemExplainedLocally(id: 5, version: "4/10/1", plays: [finished],
                                              now: fetched.addingTimeInterval(120))?.id, 5)
    XCTAssertEqual(cache.item(id: 5, version: "4/10/1", now: fetched.addingTimeInterval(120))?.id, 5)
    XCTAssertEqual(cache.fetchedAt(id: 5), fetched, "later local plays still lay over it")
  }

  func testOneLocalFinishExplainsOneChangeOnly() {
    let cache = ContinueWatchingDetailCache(directory: nil, usesDisk: false)
    let fetched = Date()
    cache.store(item(id: 6), id: 6, version: "3/10/7", now: fetched)
    let e4 = WatchRecordValue(itemID: 6, season: 1, episode: 4, position: 2_400, duration: 2_400,
                              updatedAt: fetched.addingTimeInterval(60))
    let later = fetched.addingTimeInterval(120)
    XCTAssertNotNil(cache.itemExplainedLocally(id: 6, version: "4/10/6", plays: [e4], now: later))
    XCTAssertNil(cache.itemExplainedLocally(id: 6, version: "5/10/5", plays: [e4], now: later),
                 "the second mark came from another device")
  }

  func testMarksOnlyRefreshKeepsThePayloadAge() {
    let cache = ContinueWatchingDetailCache(directory: nil, usesDisk: false)
    let start = Date()
    cache.store(item(id: 7), id: 7, version: "3/10/7", now: start)
    let fiveHours = start.addingTimeInterval(5 * 60 * 60)
    cache.store(item(id: 7), id: 7, version: "4/10/6", payloadAt: start, now: fiveHours)
    XCTAssertNotNil(cache.item(id: 7, version: "4/10/6", now: fiveHours))
    let limit = start.addingTimeInterval(ContinueWatchingDetailCache.payloadMaxAge)
    XCTAssertEqual(cache.kept(id: 7, now: limit)?.payloadAt, start)
    XCTAssertNil(cache.kept(id: 7, now: limit.addingTimeInterval(1)), "the new marks don't make the payload younger")
  }

  func testMarksOnlyWhileTheEpisodesStand() {
    XCTAssertTrue(ContinueWatchingDetailCache.sameEpisodes(from: "3/10/2", to: "5/10/0"))
    XCTAssertFalse(ContinueWatchingDetailCache.sameEpisodes(from: "3/10/2", to: "3/11/3"), "new episode")
    XCTAssertFalse(ContinueWatchingDetailCache.sameEpisodes(from: "-/-/-", to: "-/-/-"), "a film")
  }

  func testWatchingMarksLayOverTheKeptPayload() throws {
    let watching = try JSONDecoder().decode(SeasonWatching.self, from: Data(#"{"status":0}"#.utf8))
    func episode(_ number: Int) -> Episode {
      Episode(id: 100 + number, title: "E\(number)", thumbnail: "", duration: 2_000, tracks: 1, number: number,
              ac3: 0, audios: [], watched: -1, watching: EpisodeWatching(status: -1, time: 0),
              subtitles: [], files: [])
    }
    var base = item(id: 8)
    base.seasons = [Season(id: 1, title: "", number: 1, watching: watching, episodes: [episode(1), episode(2)])]
    let reply = #"{"item":{"seasons":[{"id":1,"number":1,"status":0,"episodes":[{"id":101,"number":1,"title":"E1","time":2000,"status":1},{"id":102,"number":2,"title":"E2","time":610,"status":0}]}]}}"#
    let marks = try JSONDecoder().decode(WatchData.self, from: Data(reply.utf8))
    let updated = try XCTUnwrap(ContinueWatchingDetailCache.overlaying(marks, on: base))
    XCTAssertEqual(updated.seasons?[0].episodes[0].watched, 1)
    XCTAssertEqual(updated.seasons?[0].episodes[1].watching.time, 610)

    let unknown = #"{"item":{"seasons":[{"id":1,"number":1,"status":0,"episodes":[{"id":103,"number":3,"title":"E3","time":0,"status":-1}]}]}}"#
    XCTAssertNil(ContinueWatchingDetailCache.overlaying(
      try JSONDecoder().decode(WatchData.self, from: Data(unknown.utf8)), on: base), "the title changed: whole payload")
    let uploadedAnew = reply.replacingOccurrences(of: #""id":102"#, with: #""id":202"#)
    XCTAssertNil(ContinueWatchingDetailCache.overlaying(
      try JSONDecoder().decode(WatchData.self, from: Data(uploadedAnew.utf8)), on: base), "the file kept is the old one")
  }

  private func item(id: Int, runtimes: [Int]) -> MediaItem {
    var item = item(id: id)
    item.seasons = [Season(id: 1, title: "", number: 1, watching: SeasonWatching(status: 0), episodes: runtimes.enumerated().map {
      Episode(id: $0 + 1, title: "", thumbnail: "", duration: $1, tracks: 0, number: $0 + 1, ac3: 0, audios: [],
              watched: 0, watching: EpisodeWatching(status: 0, time: 0), subtitles: [], files: [])
    })]
    return item
  }

  private func item(id: Int) -> MediaItem {
    MediaItem(id: id, type: "serial", subtype: "", title: "T", year: 2026, cast: "", director: "",
              genres: [], countries: [], voice: nil, duration: KinoPubBackend.Duration(average: 0, total: 0),
              langs: 0, quality: 0, plot: "", imdb: nil, imdbRating: nil, imdbVotes: nil,
              kinopoisk: nil, kinopoiskRating: nil, kinopoiskVotes: nil, rating: 0, ratingVotes: 0,
              ratingPercentage: 0, views: 0, comments: 0,
              posters: Posters(small: "", medium: "", big: "", wide: ""), trailer: nil,
              finished: false, advert: false, poorQuality: false, createdAt: 0, updatedAt: 0,
              inWatchlist: false, subscribed: false, ac3: nil, bookmarks: nil, seasons: nil, videos: nil)
  }

  /// «Подписки»: the newest episode out first, undated ones after in their own order.
  func testFollowedSeriesStandByTheirNewestEpisodeOut() {
    let day = Date(timeIntervalSince1970: 1_800_000_000)
    let order = SubscriptionCalendar.newestFirst([
      ("kinopub-old", day), ("kinopub-undated", nil), ("local-new", day.addingTimeInterval(86_400)),
      ("local-undated", nil), ("local-same-day", day)
    ])
    XCTAssertEqual(order, ["local-new", "kinopub-old", "local-same-day", "kinopub-undated", "local-undated"])
  }
}
