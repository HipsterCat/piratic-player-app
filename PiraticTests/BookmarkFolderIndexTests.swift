//
//  BookmarkFolderIndexTests.swift
//  PiraticTests
//
//  A card's menu knows its title is bookmarked before anything is asked (Sasha, 2026-12-24:
//  opened from «Закладки» itself, the menu still offered «Сохранить»).
//

import XCTest
import KinoPubBackend
import PiraticUI
import Synchronization
@testable import Piratic

@MainActor
final class BookmarkFolderIndexTests: XCTestCase {

  private let folder = 77_001
  private let other = 77_002

  private func makeStore(file: URL? = nil) -> BookmarkMembershipStore {
    BookmarkMembershipStore(defaults: DefaultsSuite.suite("BookmarkFolderIndexTests-\(UUID())"),
                            fileURL: file)
  }

  private func page(_ current: Int, of total: Int) -> Pagination {
    Pagination(total: total, current: current, perpage: 2)
  }

  private func note(_ store: BookmarkMembershipStore, _ folder: Int, _ ids: [Int], _ page: Pagination,
                    at date: Date = Date()) {
    store.note(folderID: folder, itemIDs: ids, pagination: page, askedAt: date, epoch: store.epoch)
  }

  // MARK: - The menu

  /// The row of the reported screenshot: a film's card from a shelf that says nothing of
  /// bookmarks, the folder known only from its listing.
  func testTheMenuOffersRemoveForATitleAFolderListed() throws {
    let film = MediaItem.mock(id: 977_001, type: "movie")
    XCTAssertNil(film.bookmarks, "a listing carries no folders")
    let shared = BookmarkMembershipStore.shared
    defer { shared.replace(itemID: film.id, folderIDs: []) }

    XCTAssertEqual(try save(for: film).title, unsaved.title)
    note(shared, folder, [film.id], page(1, of: 2))
    let button = try save(for: film)
    XCTAssertEqual(button.title, saved.title)
    XCTAssertEqual(button.systemImage, saved.systemImage)

    // Taken out here: «Сохранить» again, even to a card its old shelf still lists.
    shared.replace(itemID: film.id, folderIDs: [])
    XCTAssertEqual(try save(for: film, listedIn: [folder]).title, unsaved.title)
  }

  func testTheFolderACardWasListedInIsEnough() throws {
    let film = MediaItem.mock(id: 977_002, type: "movie")
    XCTAssertEqual(try save(for: film, listedIn: [folder]).title, saved.title)
  }

  func testRemovingAnImportedBookmarkUsesItsKinoPubIDAndKeepsTheRemovalForSync() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "ImportedBookmarks-\(UUID())"))
    let external = ExternalTitle(tmdbID: 101, isSeries: true)
    let imported = LocalBookmark(itemID: external.itemID, title: "Imported", year: nil, posterURL: nil,
                                 isSeries: true, changedAt: .distantPast,
                                 keptBy: LocalBookmark.importedPrefix + "977003")
    let unrelated = LocalBookmark(itemID: -102, title: "Other", year: nil, posterURL: nil,
                                  isSeries: false)
    defaults.set(try JSONEncoder().encode([imported, unrelated]), forKey: LocalBookmarkStore.storageKey)
    let store = LocalBookmarkStore(defaults: defaults, cloud: nil, mirrorsToSources: false, facts: { _ in nil })

    XCTAssertTrue(store.containsImported(kinopubID: 977_003))
    guard case .detailsById(let id, _, _)? = LocalBookmarkHome.route(for: imported.itemID, store: store) else {
      return XCTFail("An imported bookmark should open its KinoPub page")
    }
    XCTAssertEqual(id, 977_003)
    store.removeImported(kinopubID: 977_003)
    XCTAssertFalse(store.containsImported(kinopubID: 977_003))
    XCTAssertEqual(store.imported(), [])
    XCTAssertNil(LocalBookmarkHome.route(for: imported.itemID, store: store))
    XCTAssertTrue(store.contains(unrelated.itemID))

    let reopened = LocalBookmarkStore(defaults: defaults, cloud: nil, mirrorsToSources: false, facts: { _ in nil })
    let merged = LocalBookmarkStore.merged(reopened.records, [imported.itemID: imported])
    XCTAssertEqual(merged[imported.itemID]?.removed, true)
    XCTAssertEqual(merged[imported.itemID]?.importedKinopubID, 977_003)
  }

  private func save(for item: MediaItem, listedIn: Set<Int> = []) throws -> MediaCardContextAction {
    let entries = MediaCardContextMenus.entries(for: item, menu: MediaCardMenuCoordinator(),
                                                pushRoute: { _ in }, openURL: { _ in }, listedInFolders: listedIn)
    return try XCTUnwrap(MediaCardContextEntry.quickBookmark(in: entries))
  }

  private var saved: (title: String, systemImage: String) {
#if os(iOS) || os(visionOS)
    ("Menu_Quick_Saved".localized, "bookmark.fill")
#else
    ("Remove from Bookmarks".localized, "bookmark.slash")
#endif
  }

  private var unsaved: (title: String, systemImage: String) {
#if !os(macOS)
    ("Menu_Quick_Save".localized, "bookmark")
#else
    ("Add to Bookmarks".localized, "bookmark")
#endif
  }

  // MARK: - Listings

  func testAWholeReadDropsWhatLeftTheFolder() {
    let store = makeStore()
    note(store, folder, [1, 2], page(1, of: 2))
    note(store, folder, [3], page(2, of: 2))
    XCTAssertEqual(store.titles(inFolder: folder), [1, 2, 3])
    note(store, folder, [1, 3], page(1, of: 2))
    XCTAssertEqual(store.titles(inFolder: folder), [1, 2, 3], "one page says nothing of the rest")
    note(store, folder, [4], page(2, of: 2))
    XCTAssertEqual(store.titles(inFolder: folder), [1, 3, 4])
    XCTAssertNil(store.knownFolderIDs(for: 2))
    note(store, other, [1], page(1, of: 1))
    XCTAssertEqual(store.folderIDs(for: 1), [folder, other])
  }

  func testALocalChangeOutlivesAListingAskedAroundIt() {
    let store = makeStore()
    let now = Date()
    note(store, folder, [1], page(1, of: 1), at: now.addingTimeInterval(-60))
    store.replace(itemID: 1, folderIDs: [], now: now)
    store.replace(itemID: 2, folderIDs: [folder], now: now)
    note(store, folder, [1], page(1, of: 1), at: now.addingTimeInterval(1))
    XCTAssertEqual(store.folderIDs(for: 1), [])
    XCTAssertEqual(store.folderIDs(for: 2), [folder])
    // Later the server's word stands: another device put 1 back and took 2 out.
    note(store, folder, [1], page(1, of: 1), at: now.addingTimeInterval(120))
    XCTAssertEqual(store.folderIDs(for: 1), [folder])
    XCTAssertEqual(store.folderIDs(for: 2), [])
  }

  func testTheIndexSurvivesALaunchAndGoesAtSignOut() {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("folders-\(UUID()).json")
    let store = makeStore(file: file)
    note(store, folder, [5], page(1, of: 1))
    store.saveNow()
    XCTAssertEqual(makeStore(file: file).folderIDs(for: 5), [folder])
    let epoch = store.epoch
    store.clear()
    store.note(folderID: folder, itemIDs: [5], pagination: page(1, of: 1), askedAt: Date(), epoch: epoch)
    XCTAssertFalse(store.isBookmarked(5), "an answer for the account that left")
    XCTAssertFalse(makeStore(file: file).isBookmarked(5))
  }

  // MARK: - By date

  private func day(_ number: Int) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + Double(number) * 86_400) }

  private func merged(_ server: [Int], device: [Int: Date], dates: [Int: Date], isWhole: Bool = true) -> [Int] {
    BookmarkDateOrder.merged(server: server, device: device.sorted { $0.value > $1.value }.map { ($0.key, $0.value) },
                             dates: dates, isWhole: isWhole, id: { $0 })
  }

  /// The reported screenshot: films not out yet, bookmarked a while ago, over everything.
  func testTheDevicesBookmarksStandByDateNotFirst() {
    // Newest first: 1 today, 2 came to kino.pub on day 20, 3 is old but under it.
    let dates = BookmarkDateOrder.dates(order: [1, 2, 3], notBefore: [1: 1, 2: day(20).timeIntervalSince1970, 3: 5],
                                        known: [:], updated: day(30))
    XCTAssertEqual(dates[1], day(30))
    XCTAssertEqual(merged([1, 2, 3], device: [-1: day(25), -2: day(10)], dates: dates), [1, -1, 2, -2, 3])
  }

  func testAnOldFilmIsNoOlderThanWhatWasBookmarkedBeforeIt() {
    let dates = BookmarkDateOrder.dates(order: [1, 2, 3], notBefore: [2: 5, 3: day(20).timeIntervalSince1970],
                                        known: [:], updated: day(30))
    XCTAssertEqual(dates[2], day(20))
  }

  /// Moved here from the device, it keeps its date, and the folder keeps its own.
  func testATitleMovedToKinopubKeepsItsDate() {
    let dates = BookmarkDateOrder.dates(order: [1, 2, 3], notBefore: [2: day(20).timeIntervalSince1970],
                                        known: [1: day(3)], updated: day(30))
    XCTAssertEqual(dates, [1: day(3), 2: day(20), 3: .distantPast])
    XCTAssertEqual(merged([1, 2], device: [:], dates: dates), [2, 1])
  }

  /// A later page never puts a card above those on screen.
  func testWhatIsOlderThanTheNextPageWaitsForIt() {
    let dates = [1: day(30), 2: day(20), 3: day(15), 4: day(5)]
    let first = merged([1, 2], device: [-1: day(25), -2: day(10)], dates: dates, isWhole: false)
    XCTAssertEqual(first, [1, -1, 2])
    let all = merged([1, 2, 3, 4], device: [-1: day(25), -2: day(10)], dates: dates)
    XCTAssertEqual(all, [1, -1, 2, 3, -2, 4])
    XCTAssertEqual(Array(all.prefix(first.count)), first)
    XCTAssertEqual(merged([1, 2], device: [-1: day(25)], dates: [:]), [-1, 1, 2])
  }

  func testTheStoreDatesATitleAddedElsewhereByTheLastRead() {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("folders-\(UUID()).json")
    let store = makeStore(file: file)
    note(store, folder, [1, 2], page(1, of: 2), at: day(1))
    note(store, folder, [3], page(2, of: 2), at: day(1))
    store.setStamp("a", forFolder: folder, epoch: store.epoch, now: day(10))
    note(store, folder, [5, 4], page(1, of: 3), at: day(12))
    let updated = [folder: day(11)]
    let dates = [5: day(11), 4: day(10), 1: .distantPast, 2: .distantPast, 3: Date.distantPast]
    XCTAssertEqual(store.bookmarkDates(in: [folder], updated: updated), dates)
    XCTAssertEqual(store.bookmarkDates(in: [other], updated: updated), [:])
    store.saveNow()
    XCTAssertEqual(makeStore(file: file).bookmarkDates(in: nil, updated: updated), dates)
  }

  /// A file of the version before has titles and a stamp, no order: the folder is read again.
  func testAFolderKeptWithoutItsOrderIsReadAgain() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("folders-\(UUID()).json")
    try JSONSerialization.data(withJSONObject: ["\(folder)": ["titles": [1], "stamp": "1:1"]]).write(to: file)
    let store = makeStore(file: file)
    XCTAssertEqual(store.titles(inFolder: folder), [1])
    XCTAssertNil(store.stamp(ofFolder: folder))
  }

  // MARK: - Sync

  /// Folders are read once, then only when they move.
  func testSyncAsksOnlyForFoldersThatMoved() async {
    let shared = BookmarkMembershipStore.shared
    let asked = Mutex<[String]>([])
    let folder = folder
    let service = VideoContentServiceMock(bookmarkItems: { id, page in
      asked.withLock { $0.append("\(id)/\(page)") }
      let ids = id == "\(folder)" ? (page == 1 ? [977_011, 977_012] : [977_013]) : [977_014]
      return BookmarkFolderItemsData(items: ids.map { MediaItem.mock(id: $0) },
                                     pagination: Pagination(total: id == "\(folder)" ? 2 : 1, current: page, perpage: 2))
    })
    func folders(updated: Int) -> [Bookmark] {
      [Bookmark(id: folder, title: "A", views: 0, count: "3", created: 1, updated: updated),
       Bookmark(id: other, title: "B", views: 0, count: "1", created: 1, updated: 1)]
    }
    defer { for id in 977_011...977_014 { shared.replace(itemID: id, folderIDs: []) } }

    await BookmarkFolderIndex.sync(folders: folders(updated: 1), content: service)
    XCTAssertEqual(asked.withLock { $0 }, ["77001/1", "77001/2", "77002/1"])
    XCTAssertTrue(shared.isBookmarked(977_013))
    XCTAssertEqual(shared.folderIDs(for: 977_014), [other])

    await BookmarkFolderIndex.sync(folders: folders(updated: 1), content: service)
    XCTAssertEqual(asked.withLock { $0.count }, 3, "nothing moved, nothing asked")
    // Moved, but the first page and the number are what is known: one page is enough.
    await BookmarkFolderIndex.sync(folders: folders(updated: 2), content: service)
    XCTAssertEqual(asked.withLock { $0.last }, "77001/1")
    XCTAssertEqual(asked.withLock { $0.count }, 4)
  }

  // MARK: - The shelf

  func testATitleTakenOutLeavesItsShelf() {
    let store = ContentStore(disk: RowSnapshotStore(directory: FileManager.default.temporaryDirectory
      .appendingPathComponent("shelf-\(UUID())", isDirectory: true)))
    store.setItems([.title(.mock(id: 1, type: "movie")), .title(.mock(id: 2, type: "movie"))], for: .folder(folder))
    var folders = [Bookmark(id: folder, title: "A", views: 0, count: "2", created: 1, updated: 1)]
    var shelf = FolderShelfMembership()
    XCTAssertFalse(shelf.apply(itemID: 1, folderIDs: [], folders: &folders, store: store))
    XCTAssertEqual(store.cards(.folder(folder)).map(\.itemID), [2])
    XCTAssertEqual(folders.first?.count, "1")
    // kino.pub refused: fetched again.
    XCTAssertTrue(shelf.apply(itemID: 1, folderIDs: [folder], folders: &folders, store: store))
    XCTAssertTrue(store.isStale(.folder(folder)))
  }
}

/// The device's bookmarks go over to Кинопаб after a sign-in: six stayed behind when the page
/// that asked was gone (Sasha's Mac, 2027-01-01).
@MainActor
final class LocalBookmarkPromotionTests: XCTestCase {

  private let folder = Bookmark(id: 77_011, title: "Закладки", views: 0, count: "0", created: 0, updated: 0)
  private let film = ExternalTitle(tmdbID: 977_011, isSeries: false)
  private let kinopubID = 977_012

  /// Кинопаб's side: which titles are in the folder, and whether it answers.
  private final class Server: Sendable {
    let held = Mutex<Set<Int>>([])
    let toggles = Mutex(0)
    let isDown = Mutex(false)
    let loses = Mutex(false)
  }

  private func services(_ server: Server) -> BookmarkQuickAdd.Services {
    let folder = folder
    var content = VideoContentServiceMock()
    content.bookmarks = { [folder] }
    content.itemFolders = { id in
      try Task.checkCancellation()
      if server.isDown.withLock({ $0 }) { throw URLError(.timedOut) }
      return server.held.withLock { $0.contains(id) } ? [folder] : []
    }
    content.bookmarkToggled = { id, _ in
      try Task.checkCancellation()
      server.toggles.withLock { $0 += 1 }
      if server.loses.withLock({ $0 }) { return }
      server.held.withLock { held in
        if held.remove(id) == nil { held.insert(id) }
      }
    }
    return .init(content: content, actions: UserActionsServiceMock(), contentStore: AppContext.shared.contentStore)
  }

  private func makeStore() -> LocalBookmarkStore {
    let store = LocalBookmarkStore(defaults: DefaultsSuite.suite("LocalBookmarkPromotionTests-\(UUID())").defaults,
                                   cloud: nil, mirrorsToSources: false, facts: { _ in nil })
    store.toggle(LocalBookmark(itemID: film.itemID, title: "T", year: 2026, posterURL: nil, isSeries: false))
    return store
  }

  private func run(_ store: LocalBookmarkStore, _ server: Server, force: Bool = true) async {
    let placed = [film.itemID: kinopubID]
    await LocalBookmarkPromotion.run(force: force, store: store, services: services(server)) { _ in placed }
  }

  override func tearDown() async throws {
    BookmarkMembershipStore.shared.replace(itemID: kinopubID, folderIDs: [])
  }

  func testAPageThatIsGoneDoesNotStopTheMove() async {
    let store = makeStore(), server = Server()
    let page = Task { await run(store, server) }
    page.cancel()
    await page.value
    XCTAssertEqual(server.held.withLock { $0 }, [kinopubID])
    XCTAssertFalse(store.contains(film.itemID))
  }

  func testAFailedMoveKeepsTheCopyAndIsRepeatedAtTheNextSync() async {
    let store = makeStore(), server = Server()
    server.isDown.withLock { $0 = true }
    await run(store, server)
    XCTAssertTrue(store.contains(film.itemID))
    server.isDown.withLock { $0 = false }
    await run(store, server, force: false)
    XCTAssertFalse(store.contains(film.itemID), "no ten minutes' pause after a failure")
  }

  func testTheCopyStaysUntilKinopubListsTheTitle() async {
    let store = makeStore(), server = Server()
    server.loses.withLock { $0 = true }
    await run(store, server)
    XCTAssertEqual(server.toggles.withLock { $0 }, 1)
    XCTAssertTrue(store.contains(film.itemID))
  }

  func testATitleKinopubHasIsNotToggledOut() async {
    let store = makeStore(), server = Server()
    server.held.withLock { $0 = [kinopubID] }
    await run(store, server)
    XCTAssertEqual(server.toggles.withLock { $0 }, 0)
    XCTAssertFalse(store.contains(film.itemID))
    XCTAssertEqual(BookmarkMembershipStore.shared.folderIDs(for: kinopubID), [folder.id])
  }

  func testAnAccountChangeMidRequestWritesNothing() async {
    let store = makeStore(), server = Server()
    var changing = services(server)
    changing.contentStore = ContentStore(disk: RowSnapshotStore(directory: FileManager.default.temporaryDirectory
      .appendingPathComponent("LocalBookmarkPromotionTests-\(UUID())")))
    let contentStore = changing.contentStore
    var content = VideoContentServiceMock()
    let folder = folder
    content.bookmarks = { [folder] }
    content.itemFolders = { _ in
      await contentStore.clearPersonalAccountData()
      return []
    }
    content.bookmarkToggled = { _, _ in server.toggles.withLock { $0 += 1 } }
    changing.content = content
    let placed = [film.itemID: kinopubID]
    await LocalBookmarkPromotion.run(force: true, store: store, services: changing) { _ in placed }
    XCTAssertEqual(server.toggles.withLock { $0 }, 0)
    XCTAssertTrue(store.contains(film.itemID))
  }
}
