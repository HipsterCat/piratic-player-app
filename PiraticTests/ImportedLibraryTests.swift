//
//  ImportedLibraryTests.swift
//  PiraticTests
//

import XCTest
import KinoPubBackend
import PiraticUI
@testable import Piratic

final class ImportedLibraryTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_790_000_000)

  private func play(_ id: Int, season: Int? = nil, episode: Int? = nil, day: Double) -> WatchRecordValue {
    WatchRecordValue(itemID: id, season: season, episode: episode, position: 600, duration: 2400,
                     updatedAt: start.addingTimeInterval(day * 86_400))
  }

  private func card(_ id: Int, itemID: Int, season: Int? = nil, video: Int? = nil, day: Double) -> MediaCard {
    MediaCard(id: id, posterURL: "", title: "", watchedAt: start.addingTimeInterval(day * 86_400),
              itemID: itemID, video: video, season: season)
  }

  private var library: ImportedLibrary {
    ImportedLibrary(titles: [.init(id: 1, title: "Сериал / Series", type: "serial", isUnfinished: true),
                             .init(id: 2, title: "Фильм / Film", type: "movie", isUnfinished: true),
                             .init(id: 3, title: "Начатый / Started", type: "serial", isUnfinished: true),
                             .init(id: 4, title: "Просмотренный", type: "movie")],
                    plays: [play(1, season: 1, episode: 1, day: 1), play(1, season: 1, episode: 2, day: 5),
                            play(2, day: 3), play(4, day: 2)])
  }

  func testPlaysStandByDateAndWaitForTheirPage() {
    let page = [card(100, itemID: 50, day: 6), card(101, itemID: 51, day: 4)]
    let loaded = library.joined(to: page, isComplete: false, clearedAt: { _ in nil })
    XCTAssertEqual(loaded.map(\.itemID), [50, 1, 51], "older plays wait for the last page")
    let whole = library.joined(to: page, isComplete: true, clearedAt: { _ in nil })
    XCTAssertEqual(whole.map(\.itemID), [50, 1, 51, 2, 4, 1])
    XCTAssertEqual(Set(whole.map(\.id)).count, whole.count)
    XCTAssertTrue(whole.allSatisfy { $0.id > 0 })
    XCTAssertEqual(whole[1].video, 2)
    XCTAssertEqual(whole[3].title, "Фильм")
  }

  func testAPlayTheAccountHasTooIsNotRepeated() {
    // Кинопаб numbers a film's one video.
    let page = [card(100, itemID: 2, video: 1, day: 6), card(101, itemID: 1, season: 1, video: 2, day: 5.5)]
    let whole = library.joined(to: page, isComplete: true, clearedAt: { _ in nil })
    XCTAssertEqual(whole.map(\.itemID), [2, 1, 4, 1])
    XCTAssertEqual(whole.last?.video, 1)
  }

  func testARemovedTitleStaysRemoved() {
    let cleared: (Int) -> Date? = { $0 == 1 ? self.start.addingTimeInterval(30 * 86_400) : nil }
    XCTAssertEqual(library.joined(to: [], isComplete: true, clearedAt: cleared).map(\.itemID), [2, 4])
    XCTAssertEqual(library.unfinished(clearedAt: cleared, lastPlayed: { _ in nil }).map(\.id), [2, 3])
  }

  func testAGuestSeesOneCardATitle() {
    let own = card(4, itemID: 4, day: 9)
    let cards = library.joinedByTitle(to: [own], clearedAt: { _ in nil })
    XCTAssertEqual(cards.map(\.itemID), [4, 1, 2])
    XCTAssertEqual(cards[1].video, 2, "the newest play of the title")
  }

  func testUnfinishedLeavesOutWhatWasPlayedSince() {
    XCTAssertEqual(library.unfinished(clearedAt: { _ in nil }, lastPlayed: { self.play($0, day: 0) }).map(\.id), [1, 2, 3],
                   "no known place goes last")
    let since = ImportedLibrary.importedAt.addingTimeInterval(60)
    XCTAssertEqual(library.unfinished(clearedAt: { _ in nil }, lastPlayed: { id in
      id == 2 ? WatchRecordValue(itemID: 2, season: nil, episode: nil, position: 600, duration: 2400, updatedAt: since) : nil
    }).map(\.id), [1, 3])
  }

  /// «Динк» was finished before the import was put together, and marking it changed nothing.
  func testAWatchedFilmIsNotUnfinishedHoweverLongAgo() {
    func finished(_ id: Int) -> WatchRecordValue {
      WatchRecordValue(itemID: id, season: id == 2 ? nil : 1, episode: id == 2 ? nil : 1,
                       position: 2400, duration: 2400, updatedAt: start)
    }
    XCTAssertEqual(library.unfinished(clearedAt: { _ in nil }, lastPlayed: finished).map(\.id), [1, 3],
                   "a finished episode leaves its series")
    XCTAssertEqual(library.unfinished(clearedAt: { _ in nil }, lastPlayed: { _ in nil },
                                      isWatched: { _ in true }).map(\.id), [1, 3])
  }

  @MainActor
  func testOlderTitlesFollowTheAccountsOwn() {
    let older = library.unfinished(clearedAt: { _ in nil }, lastPlayed: { _ in nil })
    let titles = WatchingListCache.unfinished(movies: [.mock(id: 9)], serials: [.mock(id: 1)],
                                              followed: [.mock(id: 3)], older: older)
    XCTAssertEqual(titles.serials.map(\.id), [1])
    XCTAssertEqual(titles.movies.map(\.id), [9, 2])
  }

  func testReadsWhatICloudHolds() throws {
    let library = library
    let titles = try JSONEncoder().encode(Array(library.titles.values))
    let plays = try JSONEncoder().encode(WatchProgressCloudSync.Payload(records: library.plays, cleared: [:]))
    XCTAssertEqual(ImportedLibrary(titlesData: titles, playsData: plays), library)
    XCTAssertEqual(ImportedLibrary(titlesData: nil, playsData: Data("x".utf8)), ImportedLibrary())
  }

  /// An earlier account's bookmark is listed apart from the ones that move into Кинопаб.
  @MainActor
  func testImportedBookmarksAreNeverMovedIntoTheAccount() throws {
    let suite = "imported-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let entries = [(603, 10), (604, 11)].map { tmdb, kinopub in
      LocalBookmark(itemID: ExternalTitle(tmdbID: tmdb, isSeries: false).itemID, title: "A", year: nil, posterURL: nil,
                    isSeries: false, keptBy: LocalBookmark.importedPrefix + "\(kinopub)")
    }
    defaults.set(try JSONEncoder().encode(entries), forKey: LocalBookmarkStore.storageKey)
    let store = LocalBookmarkStore(defaults: defaults, cloud: nil, mirrorsToSources: false)
    XCTAssertEqual(store.bookmarks.count, 2)
    XCTAssertTrue(store.bookmarksWhileSignedIn.isEmpty)
    XCTAssertEqual(store.imported(isBookmarked: { $0 == 10 }).map(\.importedKinopubID), [11],
                   "one the account has is its own")
  }
}
