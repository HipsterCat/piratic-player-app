//
//  ContentStoreRecordTests.swift
//  PiraticTests
//
//  Rows keep refs, titles live in one record store, and a card is worded when the row
//  is read (docs/media-model.md, step 4).
//

import XCTest
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticUI
@testable import Piratic

@MainActor
final class ContentStoreRecordTests: XCTestCase {

  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ContentStoreRecordTests-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func makeStore(viewer: ViewerStateReading? = nil) -> ContentStore {
    ContentStore(disk: RowSnapshotStore(directory: directory),
                 records: MediaRecordStore(disk: MediaRecordDisk(directory: directory)),
                 viewer: viewer)
  }

  func testATitleRowPaintsTheSameCardTheCatalogueBuilds() {
    let store = makeStore()
    let film = MediaItem.mock(id: 10, type: "movie")
    store.setItems([.title(film)], for: .folder(1))

    XCTAssertEqual(store.cards(.folder(1)), [MediaCard(film)])
    XCTAssertEqual(store.rows[.folder(1)]?.entries, [.title(.title(10))], "the row keeps the ref only")
  }

  func testATitleOnTwoRowsIsOneRecordAndPaintsTheNewestPayload() throws {
    let store = makeStore()
    store.setItems([.title(.mock(id: 10, type: "movie"))], for: .folder(1))
    let newer = try XCTUnwrap(Self.mock(id: 10, year: 1999))
    store.setItems([.title(newer)], for: .folder(2))

    XCTAssertEqual(store.records.records.count, 1)
    XCTAssertEqual(store.cards(.folder(1)).first?.year, 1999, "the older row reads the newer record")
    XCTAssertEqual(store.cards(.folder(2)).first?.year, 1999)
  }

  /// «Недосмотрено»: a film shows how much is left before its page was ever opened.
  func testAnUnfinishedFilmShowsItsPlace() throws {
    let viewer = ViewerStateReaderMock()
    let store = makeStore(viewer: viewer)
    let film = MediaCard(id: 910_001, posterURL: "", title: "Film", video: 1, primaryAction: .play)
    let series = MediaCard(id: 910_002, posterURL: "", title: "Series", isSeries: true, primaryAction: .play)
    store.setItems([.card(film), .card(series)], for: .unfinishedSerials)
    XCTAssertNil(store.cards(.unfinishedSerials).first?.progress, "no place known")

    viewer.overlays[.title(910_001)] = ViewerOverlay(progress: WatchProgress(position: 3430, duration: 6814))
    let card = try XCTUnwrap(store.cards(.unfinishedSerials).first)
    XCTAssertEqual(try XCTUnwrap(card.progress), 3430.0 / 6814, accuracy: 0.001)
    XCTAssertEqual(card.durationSeconds, 6814)
    XCTAssertEqual(card.video, 1)
    XCTAssertEqual(card.primaryAction, .play)
    XCTAssertNil(store.cards(.unfinishedSerials).last?.progress)
  }

  func testTheViewersStateIsLaidOverAtReadTime() {
    let viewer = ViewerStateReaderMock()
    let store = makeStore(viewer: viewer)
    store.setItems([.title(.mock(id: 10, type: "movie"))], for: .folder(1))
    XCTAssertEqual(store.cards(.folder(1)).first?.isWatched, false)

    viewer.overlays[.title(10)] = ViewerOverlay(isWatched: true)
    XCTAssertEqual(store.cards(.folder(1)).first?.isWatched, true, "no refetch needed")
  }

  func testRowsAndRecordsSurviveARelaunchAndOrphansAreDropped() {
    let store = makeStore()
    store.setItems([.title(.mock(id: 10, type: "movie")), .title(.mock(id: 11, type: "movie"))],
                   for: .folder(1))
    store.removeCard(id: 11, from: .folder(1))
    store.flushPendingSave()

    let relaunched = makeStore()
    XCTAssertEqual(relaunched.cards(.folder(1)).map(\.id), [10])
    XCTAssertEqual(Set(relaunched.records.records.keys), [.title(10)], "no row refers to 11 any more")
  }

  func testTheDetailPagesPayloadRefreshesATitleARowShows() throws {
    let store = makeStore()
    store.setItems([.title(.mock(id: 10, type: "movie"))], for: .folder(1))
    store.refreshRecord(with: try XCTUnwrap(Self.mock(id: 10, year: 1999)))
    XCTAssertEqual(store.cards(.folder(1)).first?.year, 1999)

    store.refreshRecord(with: .mock(id: 12, type: "movie"))
    XCTAssertNil(store.records.record(for: .title(12)), "a title no row shows is not kept")
    store.flushPendingSave()
    XCTAssertEqual(makeStore().cards(.folder(1)).first?.year, 1999, "and the refresh is on disk")
  }

  /// Following cards are stored as `.card`, then painted with today's viewer state.
  /// The unwatched count must survive that overlay.
  func testAFollowingCardKeepsItsUnwatchedCountWhenTheViewerStateIsLaidOver() {
    let viewer = ViewerStateReaderMock()
    viewer.overlays[.title(1)] = ViewerOverlay(isFollowing: true)
    let store = makeStore(viewer: viewer)
    let item = WatchingItem(
      id: 1, type: "serial", title: "Дом Дракона / House of the Dragon",
      posters: Posters(small: "", medium: "https://x/m.jpg", big: "", wide: nil),
      total: 18, watched: 16, new: 2)
    let card = LibrarySectionCatalog.followingCard(for: item)
    store.setItems([.card(card)], for: .watchlist)
    let painted = store.cards(.watchlist).first
    XCTAssertEqual(painted?.unwatchedEpisodes, 2)
    XCTAssertEqual(painted?.subtitle, item.originalTitle)
  }

  func testCardsThatAreNotOnTheModelStayCards() {
    let store = makeStore()
    let card = MediaCard(id: 5, posterURL: "", title: "Collection", opensCollection: true)
    store.setItems([.card(card)], for: .collections)

    XCTAssertEqual(store.cards(.collections), [card])
    XCTAssertTrue(store.records.records.isEmpty)
  }

  /// The same title as another payload would send it — a different year.
  // MARK: - A shelf the user has paged

  /// Sasha, 2026-12-13: Home's «Горячие сериалы» went back to page 1 mid-scroll after a
  /// TTL refresh, and the next page landed after it with every page between gone.
  func testAPagedShelfKeepsItsPagesOverATTLRefresh() async {
    let key = RowKey.homeSection("hot")
    let page1 = (1...12).map { RowEntry.card(MediaCard(MediaItem.mock(id: $0, type: "serial"))) }
    RowSnapshotStore(directory: directory)
      .saveAll([key: RowState(entries: page1, fetchedAt: Date(timeIntervalSinceNow: -3600))])
    // The one-time artwork migration invalidates every catalogue row on a first launch.
    UserDefaults.standard.set(true, forKey: "ContentStore.kinopubWideArtwork.v1")
    let store = makeStore()
    XCTAssertTrue(store.isStale(key))

    store.appendItems((13...24).map { .title(.mock(id: $0, type: "serial")) }, for: key)
    let calls = FetchCounter()
    await store.refreshIfStale(key) {
      _ = await calls.next()
      return [.title(.mock(id: 99, type: "serial"))]
    }

    let fetches = await calls.value
    XCTAssertEqual(fetches, 0, "a paged shelf is not put back to page 1 by its TTL")
    XCTAssertEqual(store.cards(key).count, 24)
  }

  func testAPagedShelfStillRefreshesWhenAskedTo() async {
    let key = RowKey.homeSection("hot")
    let store = makeStore()
    store.setItems((1...12).map { .title(.mock(id: $0, type: "serial")) }, for: key)
    store.appendItems((13...24).map { .title(.mock(id: $0, type: "serial")) }, for: key)

    store.invalidate(family: .catalog)
    await store.refreshIfStale(key) { [.title(.mock(id: 99, type: "serial"))] }

    XCTAssertEqual(store.cards(key).map(\.id), [99], "pull-to-refresh returns it to page 1")
  }

  func testAnUnpagedShelfRefreshesOnItsTTL() async {
    let key = RowKey.homeSection("hot")
    let page1 = (1...12).map { RowEntry.card(MediaCard(MediaItem.mock(id: $0, type: "serial"))) }
    RowSnapshotStore(directory: directory)
      .saveAll([key: RowState(entries: page1, fetchedAt: Date(timeIntervalSinceNow: -3600))])
    let store = makeStore()

    await store.refreshIfStale(key) { [.title(.mock(id: 99, type: "serial"))] }

    XCTAssertEqual(store.cards(key).map(\.id), [99])
  }

  /// The «›» page goes on from a 12-card shelf by position: kino.pub pages by number,
  /// so each page size divides where the grid has read to.
  func testAShelfsPageGoesOnWhereTheShelfStopped() {
    XCTAssertTrue(FilteredShelfCatalog.page(forOffset: 0, maxPerPage: 50) == (1, 50))
    XCTAssertTrue(FilteredShelfCatalog.page(forOffset: 12, maxPerPage: 50) == (2, 12))
    XCTAssertTrue(FilteredShelfCatalog.page(forOffset: 24, maxPerPage: 50) == (2, 24))
    XCTAssertTrue(FilteredShelfCatalog.page(forOffset: 48, maxPerPage: 50) == (2, 48))
    XCTAssertTrue(FilteredShelfCatalog.page(forOffset: 96, maxPerPage: 50) == (3, 48))
    XCTAssertTrue(FilteredShelfCatalog.page(forOffset: 36, maxPerPage: 50) == (2, 36))
    XCTAssertTrue(FilteredShelfCatalog.page(forOffset: 100, maxPerPage: 50) == (3, 50))
  }

  private static func mock(id: Int, year: Int, extra: [String: Any] = [:]) -> MediaItem? {
    guard let data = try? JSONEncoder().encode(MediaItem.mock(id: id, type: "movie")),
          var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    json["year"] = year
    json.merge(extra) { _, new in new }
    guard let edited = try? JSONSerialization.data(withJSONObject: json) else { return nil }
    return try? JSONDecoder().decode(MediaItem.self, from: edited)
  }

  /// Invalidate while a fetch is in flight used to stamp `fetchedAt = now` on the
  /// discarded decode — Home then trusted the old row for the whole TTL, which is
  /// why the network log filled with requests and Continue Watching never moved.
  func testAnInvalidateDuringFetchDiscardsTheStaleWriteAndRetries() async {
    let store = makeStore()
    store.setItems([.card(MediaCard(id: 1, posterURL: "https://x/o.jpg", title: "Old"))],
                   for: .continueWatching)
    let hold = FetchHold()
    let calls = FetchCounter()

    let refresh = Task {
      await store.refresh(.continueWatching) {
        let n = await calls.next()
        if n == 1 {
          await hold.signalEnteredAndWait()
          return [.card(MediaCard(id: 1, posterURL: "https://x/s.jpg", title: "Stale"))]
        }
        return [.card(MediaCard(id: 1, posterURL: "https://x/n.jpg", title: "New"))]
      }
    }

    await hold.waitUntilEntered()
    store.invalidate(family: .watch)
    XCTAssertEqual(store.cards(.continueWatching).first?.title, "Old",
                   "the in-flight decode must not land")
    XCTAssertTrue(store.isStale(.continueWatching))
    await hold.release()
    await refresh.value

    XCTAssertEqual(store.cards(.continueWatching).first?.title, "New")
    XCTAssertFalse(store.isStale(.continueWatching))
    let total = await calls.value
    XCTAssertEqual(total, 2, "the discarded fetch must be followed by a retry")
  }

  // MARK: - Another account

  func testSignOutDropsTopBookmarksAndKeepsCatalogueShelves() {
    let store = makeStore()
    let bookmarks = RowKey.homeSection(HomeCatalog.topBookmarksRowID)
    store.setItems([.card(MediaCard(id: 1, posterURL: "", title: "Mine"))], for: bookmarks)
    store.setItems([.title(.mock(id: 2, type: "movie"))], for: .homeSection("hot"))

    store.clearPersonalAccountData(signedOut: true)

    XCTAssertTrue(store.cards(bookmarks).isEmpty, "it is made of the account's own folders")
    XCTAssertEqual(store.cards(.homeSection("hot")).map(\.id), [2])
    let relaunched = makeStore()
    XCTAssertTrue(relaunched.cards(bookmarks).isEmpty, "nor is it left on disk")
    XCTAssertEqual(relaunched.cards(.homeSection("hot")).map(\.id), [2])
  }

  /// A row's first fetch is only in flight, not yet a row: the clear used to miss it.
  func testAFirstFetchCutOffBySignOutNeitherLandsNorAsksAgain() async {
    let store = makeStore()
    let hold = FetchHold()
    let calls = FetchCounter()
    let refresh = Task {
      await store.refresh(.history) {
        _ = await calls.next()
        await hold.signalEnteredAndWait()
        return [.card(MediaCard(id: 1, posterURL: "", title: "Account A"))]
      }
    }
    await hold.waitUntilEntered()
    store.clearPersonalAccountData(signedOut: true)
    await hold.release()
    await refresh.value

    XCTAssertTrue(store.cards(.history).isEmpty)
    let total = await calls.value
    XCTAssertEqual(total, 1, "nobody is signed in to ask again as")
  }

  func testTheNextAccountDoesNotJoinTheLastOnesFetch() async {
    let store = makeStore()
    let hold = FetchHold()
    let old = Task {
      await store.refresh(.history) {
        await hold.signalEnteredAndWait()
        return [.card(MediaCard(id: 1, posterURL: "", title: "Account A"))]
      }
    }
    await hold.waitUntilEntered()
    store.clearPersonalAccountData(signedOut: true)
    await store.refresh(.history) { [.card(MediaCard(id: 2, posterURL: "", title: "Account B"))] }
    await hold.release()
    await old.value

    XCTAssertEqual(store.cards(.history).map(\.title), ["Account B"])
  }

  /// A switch clears after the new account is in: its Home may already be loading.
  func testAnAccountSwitchAsksAgainForWhatWasInFlight() async {
    let store = makeStore()
    let hold = FetchHold()
    let calls = FetchCounter()
    let refresh = Task {
      await store.refresh(.homeSection("hot")) {
        let call = await calls.next()
        if call == 1 { await hold.signalEnteredAndWait() }
        return [.card(MediaCard(id: call, posterURL: "", title: "\(call)"))]
      }
    }
    await hold.waitUntilEntered()
    store.clearPersonalAccountData()
    await hold.release()
    await refresh.value

    XCTAssertEqual(store.cards(.homeSection("hot")).map(\.id), [2])
  }

  func testACatalogueTitleForgetsWhatTheLastViewerDidWithIt() throws {
    let store = makeStore()
    let key = RowKey.homeSection("hot")
    let id = 987_654_321
    let seen = try XCTUnwrap(Self.mock(id: id, year: 2020, extra: [
      "type": "serial", "in_watchlist": true, "subscribed": true,
      "bookmarks": [["id": 7, "title": "Mine"]]
    ]))
    store.setItems([.title(seen)], for: key)
    XCTAssertEqual(store.records.record(for: .title(id))?.reported.isFollowing, true)
    let asked = ListedItemCache.shared.generation

    store.clearPersonalAccountData(signedOut: true)

    XCTAssertEqual(store.cards(key).first?.year, 2020, "the title itself stays")
    XCTAssertEqual(store.records.record(for: .title(id))?.reported, .unknown)
    XCTAssertEqual(makeStore().records.record(for: .title(id))?.reported, .unknown, "on disk too")
    let listed = try XCTUnwrap(ListedItemCache.shared.item(id: id))
    XCTAssertNil(listed.bookmarks)
    XCTAssertNil(listed.inWatchlist)

    ListedItemCache.shared.remember([seen], generation: asked)
    XCTAssertNil(ListedItemCache.shared.item(id: id)?.bookmarks, "a late answer is not kept")
  }

  func testWatchInvalidatePostsANotification() async {
    let store = makeStore()
    store.setItems([.card(MediaCard(id: 1, posterURL: "", title: "A"))],
                   for: .continueWatching)
    let posted = expectation(description: "watch invalidate")
    let observer = NotificationCenter.default.addObserver(
      forName: .contentStoreDidInvalidateWatch, object: nil, queue: .main
    ) { _ in posted.fulfill() }
    store.invalidate(family: .watch)
    await fulfillment(of: [posted], timeout: 1)
    NotificationCenter.default.removeObserver(observer)
  }

  func testLibraryWatchRowInvalidateDoesNotPostAWatchNotification() async {
    let store = makeStore()
    store.setItems([.card(MediaCard(id: 1, posterURL: "", title: "A"))],
                   for: .watchlist)
    store.setItems([.card(MediaCard(id: 2, posterURL: "", title: "B"))],
                   for: .continueWatching)
    let posted = expectation(description: "must not fire for library-only invalidate")
    posted.isInverted = true
    let observer = NotificationCenter.default.addObserver(
      forName: .contentStoreDidInvalidateWatch, object: nil, queue: .main
    ) { _ in posted.fulfill() }
    store.invalidate([.watchlist, .unfinishedSerials, .history])
    await fulfillment(of: [posted], timeout: 0.2)
    NotificationCenter.default.removeObserver(observer)
    XCTAssertTrue(store.isStale(.watchlist))
    XCTAssertFalse(store.isStale(.continueWatching),
                   "Continue Watching must stay warm when only Library rows go stale")
  }

  func testContinueWatchingKeyInvalidatePostsAWatchNotification() async {
    let store = makeStore()
    store.setItems([.card(MediaCard(id: 1, posterURL: "", title: "A"))],
                   for: .continueWatching)
    let posted = expectation(description: "continue watching invalidate")
    let observer = NotificationCenter.default.addObserver(
      forName: .contentStoreDidInvalidateWatch, object: nil, queue: .main
    ) { _ in posted.fulfill() }
    store.invalidate([.continueWatching])
    await fulfillment(of: [posted], timeout: 1)
    NotificationCenter.default.removeObserver(observer)
  }

  func testCatalogInvalidateDoesNotPostAWatchNotification() async {
    let store = makeStore()
    store.setItems([.card(MediaCard(id: 1, posterURL: "", title: "A"))],
                   for: .collections)
    let posted = expectation(description: "must not fire")
    posted.isInverted = true
    let observer = NotificationCenter.default.addObserver(
      forName: .contentStoreDidInvalidateWatch, object: nil, queue: .main
    ) { _ in posted.fulfill() }
    store.invalidate(family: .catalog)
    await fulfillment(of: [posted], timeout: 0.2)
    NotificationCenter.default.removeObserver(observer)
  }

  func testRowsWrittenBeforeRefsStillPaint() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let card = MediaCard(id: 7, posterURL: "", title: "Yesterday")
    struct LegacyState: Encodable { let cards: [MediaCard]; let fetchedAt: Date }
    struct LegacyRow: Encodable { let key: RowKey; let state: LegacyState }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode([LegacyRow(key: .folder(1), state: LegacyState(cards: [card], fetchedAt: Date()))])
      .write(to: directory.appendingPathComponent("rows-v2.json"))

    XCTAssertEqual(makeStore().cards(.folder(1)), [card])
  }
}

/// Gates a fetch so the test can invalidate while it is in flight.
private actor FetchHold {
  private var entered: CheckedContinuation<Void, Never>?
  private var go: CheckedContinuation<Void, Never>?
  private var released = false

  func waitUntilEntered() async {
    await withCheckedContinuation { continuation in
      if released {
        continuation.resume()
      } else {
        entered = continuation
      }
    }
  }

  func signalEnteredAndWait() async {
    entered?.resume()
    entered = nil
    await withCheckedContinuation { continuation in
      if released {
        continuation.resume()
      } else {
        go = continuation
      }
    }
  }

  func release() {
    released = true
    entered?.resume()
    entered = nil
    go?.resume()
    go = nil
  }
}

private actor FetchCounter {
  private(set) var value = 0
  func next() -> Int {
    value += 1
    return value
  }
}
