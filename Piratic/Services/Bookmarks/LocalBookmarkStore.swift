//
//  LocalBookmarkStore.swift
//  Piratic
//
//  Bookmarks that need no account: a title kino.pub does not have (a TMDB page), and
//  everything while no source is connected (Sasha, 2026-12-06: «не скрывай»). One list,
//  «Закладки», kept on the device and carried to the viewer's other devices by the iCloud
//  key-value store, as settings and watch stats are (`SettingsCloudSync`).
//
//  Each title keeps its last change with a date, removals too, so two devices that
//  changed different titles both win, and one that removed a title is not undone by
//  another's older copy.
//

import Foundation
import Combine
import PiraticMetadata
import OSLog
import KinoPubBackend
import PiraticUI

/// One title in the local «Закладки». `title`, `year` and `posterURL` are as it was saved: what
/// a device shows before it has the title's record (`SavedTitles`).
struct LocalBookmark: Codable, Equatable, Identifiable, Sendable {
  /// The page's item id — for a TMDB page the app's stand-in (`ExternalTitle.itemID`).
  var itemID: Int
  var title: String
  var year: Int?
  var posterURL: String?
  var isSeries: Bool
  /// When it was added, or — once `removed` — taken out.
  var changedAt: Date
  var removed = false
  /// The device (`CloudDevice.id`) that kept it from a Кинопаб account it left
  /// (`KinoPubKeptLibrary`); nil for a bookmark made here. Another device still signed in
  /// to that account has the title in its folders: it neither lists it a second time nor
  /// moves it back into kino.pub, which would take it off this one's list.
  var keptBy: String?

  /// The prefix of `keptBy` for a bookmark of an earlier Кинопаб account, put into iCloud with
  /// its history (`ImportedLibrary`); that account's card id follows. Such a one is listed after
  /// Кинопаб's own and never moved into the account in use.
  static let importedPrefix = "import:"
  var isImported: Bool { keptBy?.hasPrefix(Self.importedPrefix) == true }
  var importedKinopubID: Int? { isImported ? keptBy.flatMap { Int($0.dropFirst(Self.importedPrefix.count)) } : nil }

  var id: Int { itemID }

  init(itemID: Int, title: String, year: Int?, posterURL: String?, isSeries: Bool,
       changedAt: Date = Date(), removed: Bool = false, keptBy: String? = nil) {
    self.itemID = itemID
    self.title = title
    self.year = year
    self.posterURL = posterURL
    self.isSeries = isSeries
    self.changedAt = changedAt
    self.removed = removed
    self.keptBy = keptBy
  }

  /// From a card in a guest row or search. Only a TMDB title (stand-in id) has one.
  init?(card: MediaCard) {
    guard let external = ExternalTitle(itemID: card.id) else { return nil }
    self.init(itemID: card.id, title: card.title,
              year: card.releaseDate.map { Calendar.current.component(.year, from: $0) },
              posterURL: card.posterURL.isEmpty ? nil : card.posterURL, isSeries: external.isSeries)
  }

  /// From a TMDB title's detail page.
  init?(item: MediaItem) {
    guard let external = ExternalTitle(itemID: item.id) else { return nil }
    self.init(itemID: item.id, title: item.localizedTitle, year: item.year > 0 ? item.year : nil,
              posterURL: item.posters.medium.isEmpty ? nil : item.posters.medium,
              isSeries: external.isSeries)
  }

  /// The poster this title's cards paint in the guest rows: the worker's route by TMDB id
  /// (Russian first, the pick from Change Images). Not `posterURL` as it was kept: a page
  /// opened from a person's filmography or without a card kept TMDB's own file, in whatever
  /// language TMDB fell back to — an Arabic «Эшреф Тек» in Top Shelf's «Закладки» beside
  /// the Russian one in «Популярное» (Sasha, 2026-12-17). The kept URL only without a worker.
  func posterRoute(images: TitleImageRoute) -> String? {
    guard let external = ExternalTitle(itemID: itemID),
          let route = images.url(.poster, tmdb: external.tmdbKey, width: PersonFilmography.posterPixelWidth)
    else { return posterURL }
    return route.absoluteString
  }
}

@MainActor
final class LocalBookmarkStore: ObservableObject {

  static let shared: LocalBookmarkStore = {
#if DEBUG && (os(tvOS) || os(iOS))
    if LibraryFixture.isActive { return LibraryFixture.makeLocalBookmarks() }
#endif
    return LocalBookmarkStore()
  }()

  /// What membership calls the local list, so `isBookmarked` and the hero's filled glyph
  /// work the same as for a kino.pub folder. kino.pub's folder ids start at 1.
  nonisolated static let folderID = 0

  /// Every title ever touched here, removed ones as tombstones.
  @Published private(set) var records: [Int: LocalBookmark] = [:] {
    didSet {
      let any = records.values.contains { !$0.removed }
      if any != hasBookmarks { hasBookmarks = any }
      importedKinopubIDs = Self.importedKinopubIDs(in: records)
    }
  }

  /// `containsImported` by look-up: Home's banner asks for each of its titles on every pass,
  /// and reading the whole list each time was half of the banner's own work.
  private var importedKinopubIDs: Set<Int> = []

  private static func importedKinopubIDs(in records: [Int: LocalBookmark]) -> Set<Int> {
    Set(records.values.lazy.filter { !$0.removed }.compactMap(\.importedKinopubID))
  }

  /// Whether the list has any title, for the menus' row (changes far less than `records`).
  @Published private(set) var hasBookmarks = false

  /// The list, newest first.
  var bookmarks: [LocalBookmark] {
    records.values.filter { !$0.removed }.sorted { $0.changedAt > $1.changedAt }.map(named)
  }

  /// As the title's one record calls it (`SavedTitles`); as it was saved until there is one.
  private func named(_ entry: LocalBookmark) -> LocalBookmark {
    guard let known = facts(entry.itemID) else { return entry }
    var entry = entry
    entry.title = known.title
    entry.year = known.year ?? entry.year
    return entry
  }

  /// A record names one of these otherwise now: whoever lists them draws again.
  func titlesChanged() {
    let same = records
    records = same
  }

  /// One title of the list as it is shown, removed ones included.
  func bookmark(_ itemID: Int) -> LocalBookmark? { records[itemID].map(named) }

  /// The list as a device signed in to kino.pub shows it (`LocalBookmarkHome`) and moves into
  /// kino.pub: without the titles another device kept from an account it left.
  var bookmarksWhileSignedIn: [LocalBookmark] {
    let me = deviceID
    return bookmarks.filter { $0.keptBy == nil || $0.keptBy == me }
  }

  /// The earlier accounts' bookmarks (`LocalBookmark.importedPrefix`), without those the account
  /// in use is known to have in a folder.
  func imported(isBookmarked: (Int) -> Bool = { BookmarkMembershipStore.shared.isBookmarked($0) }) -> [LocalBookmark] {
    bookmarks.filter { $0.isImported && !($0.importedKinopubID.map(isBookmarked) ?? false) }
  }

  func containsImported(kinopubID: Int) -> Bool { importedKinopubIDs.contains(kinopubID) }

  func removeImported(kinopubID: Int) {
    let ids = records.values.filter { !$0.removed && $0.importedKinopubID == kinopubID }.map(\.itemID)
    for id in ids { remove(id) }
  }

  private var deviceID: String { CloudDevice.id(in: defaults) }

  private let facts: @MainActor (Int) -> TitleFacts?
  private let defaults: UserDefaults
  /// The iCloud store, whether or not sync is on now; `cloud` is it while sync is on.
  private let cloudStore: CloudKeyValueStore?
  private var syncEnabled: Bool
  private var cloud: CloudKeyValueStore? { syncEnabled ? cloudStore : nil }
  static let storageKey = "localBookmarks.v1"
  private var cloudReader: CloudKeyValueStore.Reader?

  /// Off in tests: a change also goes to the signed-in sources' watchlists.
  private let mirrorsToSources: Bool

  init(defaults: UserDefaults = .standard, cloud: CloudKeyValueStore? = .shared,
       mirrorsToSources: Bool = true,
       facts: @escaping @MainActor (Int) -> TitleFacts? = { SavedTitles.facts(for: $0) }) {
    self.facts = facts
    self.defaults = defaults
    self.mirrorsToSources = mirrorsToSources
    self.cloudStore = cloud
    self.syncEnabled = CloudDevice.isSyncEnabled(in: defaults)
    records = Self.decode(defaults.data(forKey: Self.storageKey))
    hasBookmarks = records.values.contains { !$0.removed } // `didSet` does not run in `init`
    importedKinopubIDs = Self.importedKinopubIDs(in: records)
    guard let cloud else { return }
    let key = Self.storageKey
    cloudReader = cloud.reader(.key(key), isOn: { true }, decode: { Self.decode($0[key] as? Data) },
                               deliver: { [weak self] in self?.merge($0) })
    if syncEnabled { cloudReader?.read() }
  }

  /// The Settings switch (`SettingsCloudSync.setEnabled`): off stops reading and writing
  /// iCloud at once; on merges what the other devices kept meanwhile.
  func setCloudSyncEnabled(_ enabled: Bool) {
    guard enabled != syncEnabled else { return }
    syncEnabled = enabled
    if enabled { cloudReader?.read() }
  }

  func contains(_ itemID: Int) -> Bool {
    records[itemID].map { !$0.removed } ?? false
  }

  /// In if it was out, out if it was in. Returns whether it is in now.
  @discardableResult
  func toggle(_ entry: LocalBookmark) -> Bool {
    if contains(entry.itemID) {
      remove(entry.itemID)
      return false
    }
    var next = entry
    next.changedAt = Date()
    next.removed = false
    records[entry.itemID] = next
    persist()
    announce(entry.itemID)
    if mirrorsToSources { BookmarkSourceMirror.mirror(next) }
    return true
  }

  func remove(_ itemID: Int) {
    guard var record = records[itemID], !record.removed else { return }
    record.removed = true
    record.changedAt = Date()
    records[itemID] = record
    persist()
    announce(itemID)
    if mirrorsToSources, !record.isImported { BookmarkSourceMirror.mirror(record) }
  }

  /// A title a Кинопаб account left behind on this device (`KinoPubKeptLibrary`). Already
  /// in the list: left as it is. Not mirrored to Trakt/Plex/Jellyfin — it was not a new
  /// bookmark, and a whole account's worth would be a burst of requests.
  func keep(_ entry: LocalBookmark) {
    guard !contains(entry.itemID) else { return }
    var next = entry
    next.changedAt = Date()
    next.removed = false
    next.keptBy = deviceID
    records[entry.itemID] = next
    persist()
    announce(entry.itemID)
  }

  /// Out of the list because kino.pub now holds the title in a folder of its own
  /// (`LocalBookmarkPromotion`). The title is still bookmarked, so the watchlists the add
  /// went to (Trakt, Plex, Jellyfin) keep it: nothing is mirrored.
  func promote(_ itemID: Int) {
    guard var record = records[itemID], !record.removed else { return }
    record.removed = true
    record.changedAt = Date()
    records[itemID] = record
    persist()
    announce(itemID)
  }

  /// The same note a kino.pub folder change sends, so an open detail page's glyph and the
  /// card menus follow a change made elsewhere. kino.pub lists never hold these ids.
  private func announce(_ itemID: Int) {
    let folders: Set<Int> = contains(itemID) ? [Self.folderID] : []
    NotificationCenter.default.post(name: .bookmarkMembershipDidChange, object: nil,
                                    userInfo: [BookmarkFolderToggle.itemIDKey: itemID,
                                               BookmarkFolderToggle.folderIDsKey: folders])
  }

  // MARK: - Storage

  /// Newer change per title wins.
  static func merged(_ mine: [Int: LocalBookmark], _ theirs: [Int: LocalBookmark]) -> [Int: LocalBookmark] {
    mine.merging(theirs) { a, b in a.changedAt >= b.changedAt ? a : b }
  }

  /// `theirs` was read a moment ago: what the viewer changed here since is in `records` and
  /// goes out with the rest.
  private func merge(_ theirs: [Int: LocalBookmark]) {
    guard let cloud else { return }
    let next = Self.merged(records, theirs)
    if next != records {
      let before = records
      records = next
      defaults.set(Self.encode(records), forKey: Self.storageKey)
      // An open TMDB page follows a change made on another device.
      for (itemID, record) in next where (before[itemID].map { !$0.removed } ?? false) != !record.removed {
        announce(itemID)
      }
    }
    if next != theirs { cloud.set(Self.encode(next), forKey: Self.storageKey) }
  }

  private func persist() {
    let data = Self.encode(records)
    defaults.set(data, forKey: Self.storageKey)
    cloud?.set(data, forKey: Self.storageKey)
  }

  nonisolated private static func decode(_ data: Data?) -> [Int: LocalBookmark] {
    guard let data, let list = try? JSONDecoder().decode([LocalBookmark].self, from: data) else { return [:] }
    return Dictionary(list.map { ($0.itemID, $0) }, uniquingKeysWith: { a, b in a.changedAt >= b.changedAt ? a : b })
  }

  private static func encode(_ records: [Int: LocalBookmark]) -> Data? {
    try? JSONEncoder().encode(records.values.sorted { $0.itemID < $1.itemID })
  }
}

/// Where the device's own bookmarks are listed while kino.pub is connected: in the viewer's
/// «Закладки», among kino.pub's titles by date. To the viewer it is one folder, whichever base a
/// title is from; «Не на Кинопабе» was a place of its own (Sasha, 2026-12-26: «это одна
/// папка», the films there wait for their release).
@MainActor
enum LocalBookmarkHome {
  /// The folder a press of Bookmarks files into, or the account's only one. Nil when there is
  /// neither: the device's list is then a «Закладки» of its own (`LocalBookmarkStore.folderID`).
  static func folder(in folders: [Bookmark]) -> Bookmark? {
    BookmarkQuickAdd.defaultFolder(in: folders) ?? (folders.count == 1 ? folders.first : nil)
  }

  /// Whether «Закладки» is a sidebar row of its own beside these folders: always when none is
  /// known (before the account's first answer, or an account without any), otherwise only for
  /// the device's bookmarks that no folder takes in.
  static func needsOwnRow(beside folders: [Bookmark], hasLocalBookmarks: Bool) -> Bool {
    folders.isEmpty || (hasLocalBookmarks && folder(in: folders) == nil)
  }

  static func holds(_ folderID: Int) -> Bool {
    folder(in: BookmarkFoldersStore.shared.folders)?.id == folderID
  }

  /// What the folder with the device's bookmarks is called.
  static var title: String {
    folder(in: BookmarkFoldersStore.shared.folders)?.title ?? BookmarkQuickAdd.defaultFolderTitle
  }

  /// The device's bookmarks as the items their pages open with.
  static var items: [MediaItem] {
    LocalBookmarkStore.shared.bookmarksWhileSignedIn.compactMap { LocalBookmarksView.item(for: $0) }
  }

  /// kino.pub's titles of a folder (nil: of every folder) in the order they were bookmarked,
  /// the device's own in their places when this is a list that has them.
  static func byDateAdded<T>(_ server: [T], folder: Int?, isWhole: Bool, id: (T) -> Int,
                             device: (MediaItem) -> T) -> [T] {
    let own = (folder.map { holds($0) } ?? true)
      ? LocalBookmarkStore.shared.bookmarksWhileSignedIn.compactMap { bookmark in
          LocalBookmarksView.item(for: bookmark).map { (element: device($0), date: bookmark.changedAt) }
        } : []
    let updated = Dictionary(BookmarkFoldersStore.shared.folders.map {
      ($0.id, Date(timeIntervalSince1970: TimeInterval($0.updated)))
    }, uniquingKeysWith: max)
    let dates = BookmarkMembershipStore.shared.bookmarkDates(in: folder.map { [$0] }, updated: updated)
    return BookmarkDateOrder.merged(server: server, device: own, dates: dates, isWhole: isWhole, id: id)
  }

  /// The earlier accounts' bookmarks, listed after kino.pub's titles.
  static var importedItems: [MediaItem] {
    LocalBookmarkStore.shared.imported().compactMap { LocalBookmarksView.item(for: $0) }
  }

  /// The page of a device's bookmark: TMDB's, or kino.pub's when it came from there; nil for a
  /// title of kino.pub's.
  static func route(for itemID: Int, store: LocalBookmarkStore = .shared,
                    canOpenKinoPub: Bool = true) -> Route? {
    guard ExternalTitle(itemID: itemID) != nil,
          let bookmark = store.bookmark(itemID), !bookmark.removed else { return nil }
    if canOpenKinoPub, let kinopubID = bookmark.importedKinopubID { return .detailsById(kinopubID) }
    guard let item = LocalBookmarksView.item(for: bookmark) else { return nil }
    return .details(item)
  }

  /// The card menu of a device's bookmark; nil for a title of kino.pub's.
  static func menuEntries(for card: MediaCard, menu: MediaCardMenuCoordinator,
                          pushRoute: @escaping (Route) -> Void,
                          openURL: @escaping (URL) -> Void) -> [MediaCardContextEntry]? {
    guard let route = route(for: card.itemID) else { return nil }
    return MediaCardContextMenus.externalEntries(for: card, menu: menu, onGoToTitle: { pushRoute(route) },
                                                 openURL: openURL, pushRoute: pushRoute)
  }

  /// Whether the folder has anything to list, kino.pub's or the device's.
  static func isFilled(_ folder: Bookmark) -> Bool {
    folder.count != "0" || count(of: folder) > 0
  }

  /// How many titles the device adds to Кинопаб's.
  static var deviceCount: Int {
    LocalBookmarkStore.shared.bookmarksWhileSignedIn.count + LocalBookmarkStore.shared.imported().count
  }

  /// How many titles the folder lists: kino.pub's own number and the device's bookmarks in it.
  static func count(of folder: Bookmark) -> Int {
    (Int(folder.count) ?? 0) + (holds(folder.id) ? deviceCount : 0)
  }
}

/// The local bookmarks kino.pub has after all, moved into its «Закладки». A TMDB title
/// bookmarked before kino.pub carried it (or before the worker matched it) stayed on the
/// device for good, and its card opened the TMDB page with «Где смотреть»
/// instead of kino.pub's (Sasha, 2026-12-09: «Купертино», «Trust Me, I'm a Doctor»).
/// The worker's catalogue (`/v1/title?tmdb=`) says which; a title kino.pub already keeps
/// in any folder just leaves the local list, the rest go into the default folder first.
@MainActor
enum LocalBookmarkPromotion {
  private static var running: Task<Void, Never>?
  /// The last pass that got through every title; one that failed is repeated at the next sync.
  private static var lastRun: Date?
  /// Titles went over to kino.pub: a list on screen fetches them, or they would be missing
  /// from it until it is opened again.
  static let didMove = PassthroughSubject<Void, Never>()
  /// A sidebar sync can come every two minutes; the worker's answers are kept six hours.
  static let interval: TimeInterval = 10 * 60

  /// kino.pub's card for each local bookmark the worker places there, by local id.
  static func kinoPubIDs(for bookmarks: [LocalBookmark]) async -> [Int: Int] {
    await placed(bookmarks) ?? [:]
  }

  /// Nil when the worker did not answer.
  static func placed(_ bookmarks: [LocalBookmark]) async -> [Int: Int]? {
    let titles = bookmarks.compactMap { b in ExternalTitle(itemID: b.itemID).map { (b.itemID, $0.tmdbKey) } }
    guard !titles.isEmpty else { return [:] }
    guard let found = await AppContext.shared.metadataService.catalogTitles?.byTMDB(titles.map(\.1)) else { return nil }
    var out: [Int: Int] = [:]
    for (itemID, key) in titles {
      if let id = found[key]?.kinopubIDs.first { out[itemID] = id }
    }
    return out
  }

  private struct NotConfirmed: Error {}

  /// Signed in to kino.pub only: moves what it can, leaves the rest. Errors keep the local copy.
  ///
  /// A task of its own: the callers are pages' `.task`s, cancelled when the page goes or the
  /// sign-in moves on, and the requests with them: six bookmarks failed with
  /// `CancellationError` right after a sign-in, and the ten minutes' pause began all the same
  /// (Sasha's Mac, 2027-01-01). A second caller waits for the pass under way.
  static func run(force: Bool = false, store: LocalBookmarkStore = .shared,
                  services: BookmarkQuickAdd.Services = .app,
                  placing: @escaping @MainActor ([LocalBookmark]) async -> [Int: Int]? = { await placed($0) }) async {
    if let running { return await running.value }
#if DEBUG && (os(tvOS) || os(iOS))
    if LibraryFixture.isActive { return }
#endif
    if !force, let lastRun, Date().timeIntervalSince(lastRun) < interval { return }
    let bookmarks = store.bookmarksWhileSignedIn
    guard !bookmarks.isEmpty else { return }
    // Read with the bookmarks: the task starts later, perhaps under another account.
    let account = services.contentStore.accountEpoch
    let task = Task {
      let isComplete = await move(bookmarks, account: account, store: store, services: services, placing: placing)
      lastRun = isComplete ? Date() : nil
      running = nil
    }
    running = task
    await task.value
  }

  /// Whether every title was dealt with.
  private static func move(_ bookmarks: [LocalBookmark], account: Int, store: LocalBookmarkStore,
                           services: BookmarkQuickAdd.Services,
                           placing: @MainActor ([LocalBookmark]) async -> [Int: Int]?) async -> Bool {
    guard let matched = await placing(bookmarks) else { return false }
    var moved = false
    var isComplete = true
    for bookmark in bookmarks {
      // Another account, or none, since: these are not its bookmarks to take.
      guard services.contentStore.accountEpoch == account else {
        isComplete = false
        break
      }
      guard let kinopubID = matched[bookmark.itemID], store.contains(bookmark.itemID) else { continue }
      do {
        let held = Set(try await services.content.fetchItemFolders(itemId: kinopubID).items.map(\.id))
        var folders = held
        if held.isEmpty {
          let folderID = try await defaultFolderID(account: account, services: services)
          try checkAccount(account, services)
          try await services.content.toggleBookmark(itemId: kinopubID, folderId: folderID)
          // The device's copy goes only once kino.pub itself lists the title.
          folders = Set(try await services.content.fetchItemFolders(itemId: kinopubID).items.map(\.id))
          guard folders.contains(folderID) else { throw NotConfirmed() }
        }
        try checkAccount(account, services)
        // Also for a title found there: an earlier pass may have put it in and lost the answer.
        noteMembership(kinopubID, folders: folders, addedAt: bookmark.changedAt, services: services)
        store.promote(bookmark.itemID)
        moved = true
        log.info("local bookmark \(bookmark.itemID, privacy: .public) → kino.pub \(kinopubID, privacy: .public) held=\(held.count, privacy: .public)")
      } catch {
        isComplete = false
        log.error("local bookmark \(bookmark.itemID, privacy: .public) → kino.pub \(kinopubID, privacy: .public) failed: \(String(describing: error), privacy: .public)")
      }
    }
    if moved { didMove.send() }
    return isComplete
  }

  /// Another account, or none, since the pass began: nothing more is written for it.
  private static func checkAccount(_ account: Int, _ services: BookmarkQuickAdd.Services) throws {
    guard services.contentStore.accountEpoch == account else { throw CancellationError() }
  }

  /// What kino.pub itself said about the title's folders, for the cards and lists on screen.
  private static func noteMembership(_ itemID: Int, folders: Set<Int>, addedAt: Date, services: BookmarkQuickAdd.Services) {
    let membership = BookmarkMembershipStore.shared
    membership.replace(itemID: itemID, folderIDs: folders)
    if let folderID = folders.first { membership.confirmToggle(itemID: itemID, folderID: folderID, addedAt: addedAt) }
    NotificationCenter.default.post(name: .bookmarkMembershipDidChange, object: nil,
                                    userInfo: [BookmarkFolderToggle.itemIDKey: itemID,
                                               BookmarkFolderToggle.folderIDsKey: folders])
    BookmarkFoldersStore.shared.invalidate()
    services.contentStore.invalidateBookmarkMembership()
  }

  /// The viewer's «Закладки», made in the system language when the account has none
  /// (as the hero's one-press add does).
  private static func defaultFolderID(account: Int, services: BookmarkQuickAdd.Services) async throws -> Int {
    let known = await BookmarkFoldersStore.shared.ensureLoaded(using: services.content)
    if let folder = BookmarkQuickAdd.defaultFolder(in: known) { return folder.id }
    // A list that failed to load looks the same as one without «Закладки»: a second folder of
    // that name is made only when kino.pub says there is none.
    let folders = try await services.content.fetchBookmarks().items
    if let folder = BookmarkQuickAdd.defaultFolder(in: folders) { return folder.id }
    try checkAccount(account, services)
    let id = try await services.actions.createBookmarkFolder(title: BookmarkQuickAdd.defaultFolderTitle)
    _ = await BookmarkFoldersStore.shared.reload(using: services.content)
    return id
  }

  private static let log = Logger(subsystem: "com.soda.kinopub", category: "bookmarks")
}
