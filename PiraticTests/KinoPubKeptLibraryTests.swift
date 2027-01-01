//
//  KinoPubKeptLibraryTests.swift
//  PiraticTests
//
//  What a Кинопаб account leaves on the device after sign-out or a ban (Sasha, 2026-12-18).
//

import XCTest
import KinoPubBackend
import PiraticUI
@testable import Piratic

@MainActor
final class KinoPubKeptLibraryTests: XCTestCase {

  private func makeDefaults() -> UserDefaults {
    UserDefaults(suiteName: "KinoPubKeptLibraryTests-\(UUID().uuidString)")!
  }

  private func makeLibrary(_ defaults: UserDefaults) -> (KinoPubKeptLibrary, URL) {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("kept-\(UUID().uuidString).json")
    return (KinoPubKeptLibrary(defaults: defaults, fileURL: url), url)
  }

  private func history(_ id: Int, season: Int? = nil, episode: Int? = nil, seen: Int) -> HistoryEntry {
    HistoryEntry(item: .init(id: id, type: season == nil ? "movie" : "serial", title: "T\(id)"),
                 media: .init(id: id * 100 + (episode ?? 0), number: episode, snumber: season),
                 time: 10, lastSeen: seen)
  }

  func testSwitchesAreOnUntilTurnedOff() {
    let defaults = makeDefaults()
    for kind in KeepAfterSignOut.allCases { XCTAssertTrue(kind.isOn(in: defaults)) }
    defaults.set(false, forKey: KeepAfterSignOut.history.defaultsKey)
    XCTAssertFalse(KeepAfterSignOut.history.isOn(in: defaults))
  }

  func testTMDBKeyParses() {
    XCTAssertEqual(ExternalTitle(tmdbKey: "tv/1399"), ExternalTitle(tmdbID: 1399, isSeries: true))
    XCTAssertEqual(ExternalTitle(tmdbKey: "movie/603"), ExternalTitle(tmdbID: 603, isSeries: false))
    XCTAssertNil(ExternalTitle(tmdbKey: "person/1"))
    XCTAssertNil(ExternalTitle(tmdbKey: "tv/0"))
  }

  func testHistoryMergeKeepsLatestPerVideoNewestFirst() {
    let kept = [history(1, seen: 100), history(2, season: 1, episode: 1, seen: 50)]
    let fresh = [history(1, seen: 300), history(2, season: 1, episode: 2, seen: 200)]
    let merged = KinoPubKeptLibrary.mergedHistory(fresh, into: kept)
    XCTAssertEqual(merged.map(\.lastSeen), [300, 200, 50])
  }

  func testHistoryMergeIsCapped() {
    let many = (0..<(KinoPubKeptLibrary.historyLimit + 50)).map { history($0 + 1, seen: $0) }
    XCTAssertEqual(KinoPubKeptLibrary.mergedHistory(many, into: []).count, KinoPubKeptLibrary.historyLimit)
  }

  func testDueAfterInterval() {
    let now = Date()
    XCTAssertTrue(KinoPubKeptLibrary.due(nil, now: now))
    XCTAssertFalse(KinoPubKeptLibrary.due(now.addingTimeInterval(-60), now: now))
    XCTAssertTrue(KinoPubKeptLibrary.due(now.addingTimeInterval(-KinoPubKeptLibrary.interval), now: now))
  }

  func testFoldersSignatureMovesOnlyWithContents() {
    let a = Bookmark(id: 1, title: "A", views: 0, count: "3", created: 1, updated: 10)
    let b = Bookmark(id: 2, title: "B", views: 5, count: "0", created: 1, updated: 20)
    let same = KinoPubKeptLibrary.foldersSignature([b, a])
    XCTAssertEqual(same, KinoPubKeptLibrary.foldersSignature([a, b]))
    // Views and titles are not contents.
    let viewed = Bookmark(id: 2, title: "Renamed", views: 9, count: "0", created: 1, updated: 20)
    XCTAssertEqual(same, KinoPubKeptLibrary.foldersSignature([a, viewed]))
    let added = Bookmark(id: 1, title: "A", views: 0, count: "4", created: 1, updated: 30)
    XCTAssertNotEqual(same, KinoPubKeptLibrary.foldersSignature([added, b]))
  }

  func testUserSignOutWithSwitchOffForgetsAndBanKeeps() {
    let defaults = makeDefaults()
    let (library, _) = makeLibrary(defaults)
    library.noteFollows([WatchingItem(id: 7, type: "serial", title: "Сериал / Show",
                                      posters: Posters(small: "", medium: "p", big: "", wide: nil))])
    XCTAssertEqual(library.snapshot.follows.map(\.kinopubID), [7])

    // A ban keeps everything, switch or not.
    defaults.set(false, forKey: KeepAfterSignOut.follows.defaultsKey)
    library.accountLeft(userInitiated: false)
    XCTAssertEqual(library.snapshot.follows.map(\.kinopubID), [7])
    XCTAssertFalse(library.snapshot.pending.contains(.follows))

    // «Выйти» with the switch off forgets it.
    library.accountLeft(userInitiated: true)
    XCTAssertTrue(library.snapshot.follows.isEmpty)
  }

  func testSignedBackInHandsNothingOver() {
    let defaults = makeDefaults()
    let (library, _) = makeLibrary(defaults)
    library.accountLeft(userInitiated: false)
    XCTAssertEqual(library.snapshot.pending, [.bookmarks, .follows])
    library.accountActive()
    XCTAssertTrue(library.snapshot.pending.isEmpty)
  }

  func testBookmarksHandOverByTMDBAndRetryTheUnplaced() async {
    let defaults = makeDefaults()
    defaults.set(false, forKey: KeepAfterSignOut.follows.defaultsKey)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("kept-\(UUID().uuidString).json")
    let store = LocalBookmarkStore(defaults: defaults, cloud: nil, mirrorsToSources: false)
    let film = ExternalTitle(tmdbID: 603, isSeries: false)
    // Seeded as the file a signed-in copy left.
    var snapshot = KinoPubKeptLibrary.Snapshot()
    snapshot.bookmarks = [
      KeptTitle(kinopubID: 10, title: "Матрица", year: 1999, posterURL: nil, isSeries: false, date: Date()),
      KeptTitle(kinopubID: 11, title: "Неизвестный", year: nil, posterURL: nil, isSeries: false, date: Date()),
    ]
    try? JSONEncoder().encode(snapshot).write(to: url)
    let seeded = KinoPubKeptLibrary(defaults: defaults, fileURL: url)
    seeded.accountLeft(userInitiated: false)

    // The worker unreachable: nothing moves, still pending.
    await seeded.handOverIfPending(catalog: KeptTitleCatalog { _ in nil }, bookmarkStore: store)
    XCTAssertTrue(store.bookmarks.isEmpty)
    XCTAssertTrue(seeded.snapshot.pending.contains(.bookmarks))

    // It knows one of the two.
    await seeded.handOverIfPending(catalog: KeptTitleCatalog { _ in [10: film] }, bookmarkStore: store)
    XCTAssertEqual(store.bookmarks.map(\.itemID), [film.itemID])
    XCTAssertEqual(store.bookmarks.first?.keptBy, CloudDevice.id(in: defaults))
    XCTAssertEqual(seeded.snapshot.bookmarks.map(\.kinopubID), [11])
    XCTAssertTrue(seeded.snapshot.pending.contains(.bookmarks))
  }

  func testKeptByAnotherDeviceStaysOutOfSignedInList() {
    let defaults = makeDefaults()
    let store = LocalBookmarkStore(defaults: defaults, cloud: nil, mirrorsToSources: false)
    let mine = ExternalTitle(tmdbID: 1, isSeries: false).itemID
    store.keep(LocalBookmark(itemID: mine, title: "A", year: nil, posterURL: nil, isSeries: false))
    XCTAssertEqual(store.bookmarksWhileSignedIn.map(\.itemID), [mine])
    XCTAssertEqual(store.bookmarks.map(\.itemID), [mine])
    // Kept again: already in, unchanged.
    let first = store.bookmarks.first?.changedAt
    store.keep(LocalBookmark(itemID: mine, title: "A", year: nil, posterURL: nil, isSeries: false))
    XCTAssertEqual(store.bookmarks.first?.changedAt, first)
  }

  func testGuestHistoryPutsKeptUnderOwnPlaysByDate() {
    let defaults = makeDefaults()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("kept-\(UUID().uuidString).json")
    var snapshot = KinoPubKeptLibrary.Snapshot()
    snapshot.history = [history(5, seen: 2_000), history(6, seen: 1_000)]
    try? JSONEncoder().encode(snapshot).write(to: url)
    let library = KinoPubKeptLibrary(defaults: defaults, fileURL: url)
    let own = MediaCard(id: 6, posterURL: "", title: "Own", watchedAt: Date(timeIntervalSince1970: 1_500), itemID: 6)
    let cards = library.guestHistory(local: [own])
    XCTAssertEqual(cards.map(\.itemID), [5, 6])
    XCTAssertEqual(cards.first?.primaryAction, .openDetail)

    defaults.set(false, forKey: KeepAfterSignOut.history.defaultsKey)
    XCTAssertEqual(library.guestHistory(local: [own]).map(\.itemID), [6])
  }

  // MARK: - Подписки and Недосмотрено without the account (Sasha, 2027-01-01)

  private func watching(_ id: Int, type: String = "serial") -> WatchingItem {
    WatchingItem(id: id, type: type, title: "T\(id)", posters: Posters(small: "", medium: "p", big: "", wide: nil))
  }

  private func series(_ id: Int) -> FollowedSeriesStore.Series {
    FollowedSeriesStore.Series(itemID: id, title: "T\(id)", posterURL: "p", isFollowed: true, seenAt: Date())
  }

  func testAFileWrittenBeforeTheNewFieldsStillDecodes() throws {
    let old = #"{"bookmarks":[],"follows":[{"kinopubID":7,"title":"T","isSeries":true,"date":0}],"history":[],"pending":["follows"]}"#
    let snapshot = try JSONDecoder().decode(KinoPubKeptLibrary.Snapshot.self, from: Data(old.utf8))
    XCTAssertEqual(snapshot.follows.map(\.kinopubID), [7])
    XCTAssertNil(snapshot.follows.first?.left)
    XCTAssertNil(snapshot.hasAccount)
  }

  func testSeriesWatchedToTheEndAreHandedOverToo() async {
    let defaults = makeDefaults()
    defaults.set(false, forKey: KeepAfterSignOut.bookmarks.defaultsKey)
    let (library, _) = makeLibrary(defaults)
    let follows = LocalFollowStore(defaults: defaults, cloud: nil, facts: { _ in nil })
    let copies = LocalFollowCopies(defaults: defaults)
    library.noteFollows([watching(1), watching(2)])
    let listed = MediaCard(id: 1, posterURL: "", title: "T1", isSeries: true, unwatchedEpisodes: 3)
    library.noteLeaving(followed: [series(1), series(3)], listed: [listed], isUnfollowed: { $0 == 2 })
    library.accountLeft(userInitiated: true)
    XCTAssertEqual(library.snapshot.follows.map(\.kinopubID), [1, 3])
    XCTAssertEqual(library.snapshot.follows.map(\.left), [3, 0])

    // On the page before the worker answers, and still there after it did not.
    await library.handOverIfPending(catalog: KeptTitleCatalog { _ in nil }, followStore: follows, copies: copies)
    XCTAssertEqual(library.unplacedFollows.map(\.itemID), [1, 3])
    XCTAssertEqual(library.unplacedFollows.map(\.unwatchedEpisodes), [3, nil])

    let keys = [1: ExternalTitle(tmdbID: 101, isSeries: true), 3: ExternalTitle(tmdbID: 103, isSeries: true)]
    await library.handOverIfPending(catalog: KeptTitleCatalog { _ in keys }, followStore: follows, copies: copies)
    XCTAssertEqual(follows.follows.map(\.itemID), [keys[1]!.itemID, keys[3]!.itemID])
    XCTAssertEqual(copies.copies[keys[1]!.itemID]?.left, 3)
    XCTAssertTrue(library.unplacedFollows.isEmpty)
  }

  /// Another copy of the app on the Mac ended the session: nobody called `accountLeft`.
  func testASessionEndedElsewhereIsHandedOver() async {
    let defaults = makeDefaults()
    let (library, url) = makeLibrary(defaults)
    library.accountActive()
    library.noteFollows([watching(7)])
    let relaunched = KinoPubKeptLibrary(defaults: defaults, fileURL: url)
    await relaunched.handOverIfPending(catalog: KeptTitleCatalog { _ in nil })
    XCTAssertTrue(relaunched.isSignedOut)
    XCTAssertEqual(relaunched.unplacedFollows.map(\.itemID).first, 7)
    // Once: a follow taken off here afterwards must not come back.
    XCTAssertEqual(relaunched.snapshot.hasAccount, false)
  }

  func testUnfinishedWithoutTheAccount() {
    let defaults = makeDefaults()
    let (library, _) = makeLibrary(defaults)
    library.noteUnfinished([watching(1), watching(2, type: "movie"), watching(3, type: "movie"), watching(4)])
    func entry(_ id: Int, at position: Double) -> LocalWatchEntry {
      LocalWatchEntry(item: MediaItem.mock(id: id), position: position, duration: 1_000,
                      season: nil, episode: nil, updatedAt: 1)
    }
    let titles = library.unfinished(
      local: [entry(-9, at: 500), entry(2, at: 300), entry(-8, at: 990)], older: [watching(1), watching(6)],
      followed: [4], lastPlayed: { _ in nil },
      clearedAt: { $0 == 3 ? Date().addingTimeInterval(60) : nil }, isMarkedWatched: { _ in false })
    // Played here first, then Кинопаб's, then the earlier accounts'; each once.
    XCTAssertEqual(titles.map(\.item.id), [-9, 2, 1, 6])
    XCTAssertEqual(titles.first?.progress ?? 0, 0.5, accuracy: 0.001)

    defaults.set(false, forKey: KeepAfterSignOut.history.defaultsKey)
    XCTAssertEqual(library.unfinished(local: [], older: [], followed: [], lastPlayed: { _ in nil },
                                      clearedAt: { _ in nil }, isMarkedWatched: { _ in false }).count, 0)
  }
}
