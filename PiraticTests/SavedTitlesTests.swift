//
//  SavedTitlesTests.swift
//  PiraticTests
//
//  A title the viewer keeps is called what its one record calls it, whichever list shows it.
//

import Combine
import Observation
import XCTest
import KinoPubBackend
import PiraticMedia
import PiraticUI
@testable import PiraticMetadata
@testable import Piratic

@MainActor
final class SavedTitlesTests: XCTestCase {
  private let film = ExternalTitle(tmdbID: 99_999_902, isSeries: false)
  private let series = ExternalTitle(tmdbID: 99_999_903, isSeries: true)
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private var directory: URL!
  private var suites: [String] = []

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("SavedTitlesTests-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
    suites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
  }

  private func makeDefaults() throws -> UserDefaults {
    let name = "SavedTitlesTests-\(UUID().uuidString)"
    suites.append(name)
    return try XCTUnwrap(UserDefaults(suiteName: name))
  }

  private func makeStore(saved: Set<MediaRef> = []) -> ContentStore {
    ContentStore(disk: RowSnapshotStore(directory: directory),
                 records: MediaRecordStore(disk: MediaRecordDisk(directory: directory)),
                 savedRefs: { saved })
  }

  private func named(_ title: ExternalTitle, _ name: String, year: Int = 2026,
                     language: MediaLanguage = .ru) -> [MediaRef: MediaFragment] {
    let row = CatalogTitlesClient.ListTitle(
      tmdbID: title.tmdbID, isSeries: title.isSeries, title: name, originalTitle: nil, year: year,
      posterPath: nil, voteAverage: nil, voteCount: nil, overview: nil)
    return SavedTitles.fragments(of: [title.tmdbKey: row], language: language)
  }

  func testABookmarkAndAFollowAreCalledWhatTheRecordSays() throws {
    let store = makeStore()
    let facts: @MainActor (Int) -> TitleFacts? = { store.records.facts(for: .title($0)) }
    let bookmarks = LocalBookmarkStore(defaults: try makeDefaults(), cloud: nil, mirrorsToSources: false, facts: facts)
    bookmarks.toggle(LocalBookmark(itemID: film.itemID, title: "Jimmy", year: nil, posterURL: nil, isSeries: false))
    XCTAssertEqual(bookmarks.bookmarks.first?.title, "Jimmy", "as it was saved until there is a record")

    XCTAssertTrue(store.learn(named(film, "Джимми")))
    XCTAssertEqual(bookmarks.bookmarks.first?.title, "Джимми")
    XCTAssertEqual(bookmarks.bookmarks.first?.year, 2026)
    XCTAssertEqual(bookmarks.bookmark(film.itemID)?.title, "Джимми")
    XCTAssertFalse(store.learn(named(film, "Джимми")), "the same name is nothing to draw again")

    XCTAssertTrue(store.learn(named(series, "Сериал")))
    let followed = FollowedSeriesStore(fileURL: nil, facts: facts)
    followed.observe([WatchingItem(id: series.itemID, type: "serial", title: "Series",
                                   posters: MediaItem.mock(id: 1).posters, total: 1, watched: 0, new: 1)])
    XCTAssertEqual(followed.followed.first?.title, "Сериал")
  }

  func testANewNameDrawsTheListAgainAndIsNotWrittenIntoTheBookmark() throws {
    let bookmarks = LocalBookmarkStore(defaults: try makeDefaults(), cloud: nil, mirrorsToSources: false,
                                       facts: { _ in TitleFacts(title: "Джимми") })
    bookmarks.toggle(LocalBookmark(itemID: film.itemID, title: "Jimmy", year: 2025, posterURL: nil, isSeries: false))
    var draws = 0
    let watch = bookmarks.$records.dropFirst().sink { _ in draws += 1 }
    bookmarks.titlesChanged()
    XCTAssertEqual(draws, 1)
    XCTAssertEqual(bookmarks.records[film.itemID]?.title, "Jimmy", "iCloud's copy must not differ by device")
    XCTAssertEqual(bookmarks.bookmarks.first?.year, 2025, "a record without a year leaves the saved one")
    watch.cancel()
  }

  func testASavedTitlesRecordOutlivesTheRowsAndAnotherOneGoes() {
    let store = makeStore(saved: [.title(film.itemID)])
    _ = store.learn(named(film, "Джимми").merging(named(series, "Сериал")) { first, _ in first })
    store.flushPendingSave()

    let relaunched = makeStore()
    XCTAssertEqual(relaunched.records.facts(for: .title(film.itemID))?.title, "Джимми")
    XCTAssertNil(relaunched.records.facts(for: .title(series.itemID)))
  }

  func testTheDetailPageOfASavedTitleIsKeptWithNoRowShowingIt() {
    let store = makeStore(saved: [.title(12)])
    store.refreshRecord(with: .mock(id: 12, type: "serial"))
    XCTAssertNotNil(store.records.facts(for: .title(12)))
  }

  func testANameIsAskedForWhenMissingOldOrInAnotherLanguage() throws {
    XCTAssertTrue(SavedTitles.isDue(nil, language: .ru, now: now))

    let store = makeStore()
    _ = store.learn(named(film, "Джимми"), at: now)
    let record = try XCTUnwrap(store.records.record(for: .title(film.itemID)))
    XCTAssertFalse(SavedTitles.isDue(record, language: .ru, now: now.addingTimeInterval(60)))
    XCTAssertTrue(SavedTitles.isDue(record, language: .en, now: now.addingTimeInterval(60)))
    XCTAssertTrue(SavedTitles.isDue(record, language: .ru, now: now.addingTimeInterval(SavedTitles.maxAge + 1)))
  }

  /// One title, one name: a shelf, Continue Watching and history all take our server's.
  func testEveryKinopubListTakesTheServersName() {
    let id = 987_654_321
    WorkerTitles.remember([CatalogTitle(query: "kinopub:\(id)", title: .init(ru: "Новое", original: "Test"),
                                        ratings: ["imdb": .init(value: 7, votes: 10)], kinopubIDs: [id])])
    let watching = WorkerTitles.known(WatchingItem.mock(id: id, title: "Старое / Test"))
    let history = WorkerTitles.known(HistoryEntry(item: .init(id: id, title: "Старое / Test"), lastSeen: 1))
    let item = WorkerTitles.known(MediaItem.mock(id: id))
    XCTAssertEqual(watching.title, "Новое / Test")
    XCTAssertEqual(history.item.title, watching.title)
    XCTAssertEqual(item.localizedTitle, "Новое")
    XCTAssertEqual(item.imdbRating, 7)
  }

  /// «Продолжить» keeps its details for hours, maybe from before our server named the title.
  func testAContinueCardFromKeptDetailsTakesTheServersName() throws {
    let id = 987_654_324
    let kept = MediaItem.mock(id: id, type: "movie")
    WorkerTitles.remember([CatalogTitle(query: "kinopub:\(id)", title: .init(ru: "Новое", original: "Test"),
                                        ratings: ["imdb": .init(value: 7, votes: 10)], kinopubIDs: [id])])
    let listed = WatchingItem(id: id, type: "movie", title: "Старое / Test", posters: kept.posters,
                              total: nil, watched: nil, new: nil)
    let card = try XCTUnwrap(HomeCatalog.card(for: listed, detail: kept,
                                              history: nil, finishedEpisodes: [:], local: nil,
                                              isInHistory: false, isInWatchlist: false, cached: nil))
    XCTAssertEqual(card.catalogTitle, "Новое", "an English interface draws the original name")
  }

  /// Our server was slow: the cards were drawn with kino.pub's name, then named.
  func testACardDrawnBeforeTheServersAnswerIsNamedAfterIt() throws {
    let id = 987_654_326
    let store = makeStore()
    let listed = WorkerTitles.known(WatchingItem.mock(id: id, title: "Старое / Test"))
    XCTAssertEqual(listed.title, "Старое / Test")
    store.setItems([.card(MediaCard(id: id, posterURL: "", title: "Старое", itemID: id, isSeries: true)),
                    .card(MediaCard(id: 1, posterURL: "", title: "Старое · Часть", itemID: id, isSeries: true)),
                    .card(MediaCard(id: 2, posterURL: "", title: "Другое", itemID: id, isSeries: true))],
                   for: .continueWatching)
    XCTAssertEqual(store.cards(.continueWatching).first?.title, "Старое")

    WorkerTitles.remember([CatalogTitle(query: "kinopub:\(id)", title: .init(ru: "Новое", original: "Test"),
                                        ratings: ["imdb": .init(value: 7, votes: 10)], kinopubIDs: [id])])
    let repainted = expectation(forNotification: .titlesNamedLate, object: nil)
    WorkerTitles.namedLate([id])
    wait(for: [repainted], timeout: 1)
    XCTAssertEqual(store.cards(.continueWatching).map(\.title), ["Новое", "Новое · Часть", "Другое"],
                   "what is not kino.pub's name of the title stays")
  }

  func testARenamedRecordDrawsWhatReadItAgain() {
    let id = 987_654_325
    let store = AppContext.shared.contentStore
    store.records.ingest(.mock(id: id))
    let drawn = expectation(description: "drawn again")
    withObservationTracking { _ = SavedTitles.facts(for: id) } onChange: { drawn.fulfill() }
    store.refreshRecord(with: MediaItem.mock(id: id).named(russian: "Новое"))
    wait(for: [drawn], timeout: 1)
    XCTAssertEqual(SavedTitles.facts(for: id)?.title, "Новое")
  }

  /// The downloads list sorts by name while `AppContext.shared` is being built.
  func testANameIsReadWithoutTheAppsContext() {
    let id = 987_654_323
    let store = AppContext.shared.contentStore
    store.records.ingest(.mock(id: id))
    XCTAssertNotNil(SavedTitles.facts(for: id))
    SavedTitles.use(nil)
    defer { SavedTitles.use(store) }
    XCTAssertNil(SavedTitles.facts(for: id), "read from the context, not from what it handed over")
  }

  func testADownloadIsListedUnderItsRecordsName() {
    let id = 987_654_322
    let meta = DownloadMeta(id: id, files: [], originalTitle: "Test", localizedTitle: "Старое", imageUrl: "",
                            metadata: WatchingMetadata(id: id, video: 1, season: nil))
    XCTAssertEqual(meta.recordedTitle, "Старое")
    let records = AppContext.shared.contentStore.records
    records.ingest(WorkerTitles.known(MediaItem.mock(id: id)))
    XCTAssertEqual(meta.recordedTitle, MediaItem.mock(id: id).localizedTitle)
    XCTAssertEqual(meta.localizedTitle, "Старое", "the file's own name stays")
  }
}
