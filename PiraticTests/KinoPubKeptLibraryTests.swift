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
}
