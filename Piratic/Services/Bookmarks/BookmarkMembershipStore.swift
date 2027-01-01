//
//  BookmarkMembershipStore.swift
//  Piratic
//
//  Local item → bookmark-folder membership. Every folder listing the app is handed says
//  which titles are in that folder; that is remembered here, across launches, so a card
//  met anywhere (a shelf, search, the folder itself) knows it is bookmarked before its
//  menu opens. We never need `GET /v1/bookmarks/get-item-folders` just to draw a
//  checkmark. Toggles update this store immediately.
//

import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging
import PiraticUI
import Synchronization

/// Which bookmark folders contain which titles. Thread-safe.
///
/// Two layers. `map` is this launch's word on single titles (a toggle, a title page's
/// payload) and wins. `listings` is each folder's titles as kino.pub listed them, kept in
/// a small file: it holds only bookmarked titles, unlike the per-title copy of `map` once
/// kept in UserDefaults, which grew with every title opened. A listing carries no
/// `bookmarks` on its items, so without this a card in «Закладки» itself offered «Сохранить»
/// (Sasha, 2026-12-24).
final class BookmarkMembershipStore: Sendable {

  /// Unit tests keep to memory: their stand-in titles must not reach the disk.
  static let shared = BookmarkMembershipStore(
    fileURL: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
      ? WatchLibrary.storeDirectory().appendingPathComponent("bookmark-folders.json") : nil)

  /// A folder listing asked for this soon after a local change may still answer without
  /// it: the change wins.
  static let settleTime: TimeInterval = 30

  /// Where membership used to be persisted. Removed on launch.
  private let legacyMapKey = "com.soda.kinopub.bookmarkMembership"
  private let addedKey = "com.soda.kinopub.bookmarkAddedAt"

  fileprivate struct State {
    /// itemID → folderIDs. Absent key = "never touched locally, trust the card/payload hint".
    var map: [Int: Set<Int>] = [:]
    /// itemID → when this device last added it to a folder. kino.pub keeps no such date,
    /// and Continue Watching mixes bookmarks in by it.
    var addedAt: [Int: Date] = [:]
    /// itemID → when `map` last changed it, for `settleTime`.
    var changedAt: [Int: Date] = [:]
    /// folderID → its titles.
    var listings: [Int: Listing] = [:]
    /// Folders being read page by page: a whole read also says what is gone.
    var walks: [Int: Walk] = [:]
    /// Moves on `clear()`: a listing asked for the account that left is not taken.
    var epoch = 0
    var saveScheduled = false

    /// Whether a listing asked at `date` is too old to speak about this title.
    func isSettling(_ itemID: Int, at date: Date) -> Bool {
      changedAt[itemID].map { date < $0.addingTimeInterval(BookmarkMembershipStore.settleTime) } ?? false
    }

    func listedFolders(_ itemID: Int) -> Set<Int> {
      Set(listings.lazy.filter { $0.value.titles.contains(itemID) }.map(\.key))
    }

    /// This device's word on one title, in both layers.
    mutating func set(_ itemID: Int, _ folderIDs: Set<Int>, now: Date) {
      map[itemID] = folderIDs
      changedAt[itemID] = now
      for id in folderIDs { listings[id, default: Listing()].titles.insert(itemID) }
      for id in listings.keys where !folderIDs.contains(id) { listings[id]?.titles.remove(itemID) }
    }
  }

  fileprivate struct Listing: Codable, Equatable {
    var titles: Set<Int> = []
    /// The folder's `updated` and count when all of it was last read (`BookmarkFolderIndex`).
    var stamp: String?
    /// The titles as kino.pub lists them, newest bookmark first.
    var order: [Int]?
    /// A title was bookmarked no earlier than this: it was not on kino.pub before
    /// (`created_at`), or not in the folder when that was last read.
    var notBefore: [Int: Double]?
    /// When every title of the folder was last known.
    var readAt: Date?
  }

  fileprivate struct Walk {
    var perPage: Int
    var nextPage: Int
    var startedAt: Date
    var titles: Set<Int>
    var order: [Int] = []
  }

  private let state: Mutex<State>
  private let suite: DefaultsSuite
  private let fileURL: URL?
  /// Held over a read of `state` and its write, so the file never goes back in time.
  private let disk = Mutex(())

  init(defaults suite: DefaultsSuite = .standard, fileURL: URL? = nil) {
    self.suite = suite
    self.fileURL = fileURL
    var loaded = Self.load(from: suite.defaults, addedKey: addedKey)
    loaded.listings = fileURL.flatMap { try? Data(contentsOf: $0) }
      .flatMap { try? JSONDecoder().decode([Int: Listing].self, from: $0) } ?? [:]
    state = Mutex(loaded)
    suite.defaults.removeObject(forKey: legacyMapKey)
  }

  /// Resolved membership: this launch's word on the title wins; otherwise the folders that
  /// listed it, with the server hint from the card/item.
  func folderIDs(for itemID: Int, serverHint: Set<Int> = []) -> Set<Int> {
    state.withLock { $0.map[itemID] ?? $0.listedFolders(itemID).union(serverHint) }
  }

  func isBookmarked(_ itemID: Int, serverHint: Set<Int> = []) -> Bool {
    !folderIDs(for: itemID, serverHint: serverHint).isEmpty
  }

  /// The folders this device knows the title is in, or nil when it has never been told.
  func knownFolderIDs(for itemID: Int) -> Set<Int>? {
    state.withLock { state -> Set<Int>? in
      if let known = state.map[itemID] { return known }
      let listed = state.listedFolders(itemID)
      return listed.isEmpty ? nil : listed
    }
  }

  /// Replace membership from a trusted payload (`MediaItem.bookmarks` on detail, etc.).
  func replace(itemID: Int, folderIDs: Set<Int>, now: Date = Date()) {
    state.withLock { $0.set(itemID, folderIDs, now: now) }
    scheduleSave()
  }

  /// Seed from a `MediaItem` when the payload included `bookmarks` (even if empty).
  func seed(from item: MediaItem) {
    guard let bookmarks = item.bookmarks else { return }
    replace(itemID: item.id, folderIDs: Set(bookmarks.map(\.id)))
  }

  @discardableResult
  func toggle(itemID: Int, folderID: Int, serverHint: Set<Int> = []) -> Set<Int> {
    defer { scheduleSave() }
    return state.withLock { state in
      var set = state.map[itemID] ?? state.listedFolders(itemID).union(serverHint)
      if set.contains(folderID) {
        set.remove(folderID)
        if set.isEmpty { state.addedAt[itemID] = nil }
      } else {
        set.insert(folderID)
        state.addedAt[itemID] = Date()
      }
      state.set(itemID, set, now: Date())
      persistAddedDates(state)
      return set
    }
  }

  /// When this device added each title to a bookmark folder, for the ones it did.
  func addedDates() -> [Int: Date] {
    state.withLock { $0.addedAt }
  }

  /// Record the date only after kino.pub accepts the optimistic change.
  func confirmToggle(itemID: Int, folderID: Int, addedAt: Date?) {
    state.withLock { state in
      guard let folders = state.map[itemID] else { return }
      if let addedAt, folders.contains(folderID) {
        state.addedAt[itemID] = max(state.addedAt[itemID] ?? .distantPast, addedAt)
      } else if folders.isEmpty {
        state.addedAt[itemID] = nil
      }
      persistAddedDates(state)
    }
  }

  func clear() {
    state.withLock { state in
      let epoch = state.epoch + 1
      state = State()
      state.epoch = epoch
      let defaults = suite.defaults
      defaults.removeObject(forKey: legacyMapKey)
      defaults.removeObject(forKey: addedKey)
    }
    // At once: an account's bookmarks must not outlive its sign-out on disk.
    saveNow()
  }

  // MARK: - Folder listings

  /// Taken before a listing is asked for, and given back with its answer.
  var epoch: Int { state.withLock { $0.epoch } }

  /// One page of a folder, as kino.pub just listed it: its titles are in the folder. Once
  /// every page has been read in order, titles the folder no longer lists leave it. A title
  /// changed on this device around `askedAt` keeps that change. `createdAt`: when each title
  /// came to kino.pub.
  func note(folderID: Int, itemIDs: [Int], createdAt: [Int: Int] = [:], pagination: Pagination?,
            askedAt: Date, epoch: Int) {
    let changed = state.withLock { state -> Bool in
      guard state.epoch == epoch else { return false }
      let before = state.listings[folderID]
      state.listings[folderID, default: Listing()].place(itemIDs, createdAt: createdAt,
                                                         isFirstPage: (pagination?.current ?? 1) <= 1)
      for id in itemIDs where !state.isSettling(id, at: askedAt) {
        state.listings[folderID, default: Listing()].titles.insert(id)
        state.map[id]?.insert(folderID)
      }
      if let whole = state.advanceWalk(folderID, itemIDs: itemIDs, pagination: pagination, askedAt: askedAt) {
        for id in state.listings[folderID]?.titles ?? []
        where !whole.titles.contains(id) && !state.isSettling(id, at: whole.startedAt) {
          state.listings[folderID]?.titles.remove(id)
          state.map[id]?.remove(folderID)
        }
        state.listings[folderID]?.order = whole.order
        state.listings[folderID]?.notBefore?.keep(only: Set(whole.order))
      }
      return state.listings[folderID] != before
    }
    if changed { scheduleSave() }
  }

  func titles(inFolder id: Int) -> Set<Int> {
    state.withLock { $0.listings[id]?.titles ?? [] }
  }

  /// Nil for a folder never read whole, and for one read before the order was kept.
  func stamp(ofFolder id: Int) -> String? {
    state.withLock { state in
      state.listings[id].flatMap { $0.readAt == nil ? nil : $0.stamp }
    }
  }

  func setStamp(_ stamp: String, forFolder id: Int, epoch: Int, now: Date = Date()) {
    state.withLock { state in
      guard state.epoch == epoch else { return }
      state.listings[id, default: Listing()].stamp = stamp
      state.listings[id]?.readAt = now
    }
    scheduleSave()
  }

  /// When each title of these folders was bookmarked, as far as it can be told
  /// (`BookmarkDateOrder.dates`). In several folders: the newest. `folders` nil: all of them.
  func bookmarkDates(in folders: Set<Int>?, updated: [Int: Date]) -> [Int: Date] {
    let (listings, known) = state.withLock { ($0.listings, $0.addedAt) }
    var folderCount: [Int: Int] = [:]
    for listing in listings.values { for id in listing.titles { folderCount[id, default: 0] += 1 } }
    var result: [Int: Date] = [:]
    for (folderID, listing) in listings where folders?.contains(folderID) ?? true {
      let dates = BookmarkDateOrder.dates(
        order: (listing.order ?? []).filter(listing.titles.contains),
        notBefore: listing.notBefore ?? [:], known: known,
        // The date of a title in two folders is that of the last one: it says nothing of the
        // titles around it in the other.
        isAnchor: { folderCount[$0] == 1 }, updated: updated[folderID])
      result.merge(dates, uniquingKeysWith: max)
    }
    return result
  }

  /// Folders deleted since (on any device) hold nothing any more.
  func keepOnly(folders ids: Set<Int>, epoch: Int) {
    let dropped = state.withLock { state -> Bool in
      guard state.epoch == epoch else { return false }
      let gone = Set(state.listings.keys).subtracting(ids)
      for folder in gone {
        for title in state.listings[folder]?.titles ?? [] { state.map[title]?.remove(folder) }
        state.listings[folder] = nil
        state.walks[folder] = nil
      }
      return !gone.isEmpty
    }
    if dropped { scheduleSave() }
  }

  /// Everything known of who is where, to tell whether a sync changed any of it.
  var listedTitles: [Int: Set<Int>] {
    state.withLock { $0.listings.mapValues(\.titles) }
  }

  // MARK: - Persistence

  private static func load(from defaults: UserDefaults, addedKey: String) -> State {
    var state = State()
    if let rawAdded = defaults.dictionary(forKey: addedKey) as? [String: Double] {
      for (key, value) in rawAdded {
        guard let id = Int(key) else { continue }
        state.addedAt[id] = Date(timeIntervalSince1970: value)
      }
    }
    return state
  }

  /// Pages and toggles come in bursts: one write, a second after the first of them.
  private func scheduleSave() {
    guard fileURL != nil else { return }
    let first = state.withLock { state -> Bool in
      defer { state.saveScheduled = true }
      return !state.saveScheduled
    }
    guard first else { return }
    Task.detached(priority: .utility) { [self] in
      try? await Task.sleep(for: .seconds(1))
      saveNow()
    }
  }

  func saveNow() {
    guard let fileURL else { return }
    disk.withLock { _ in
      let listings = state.withLock { state in
        state.saveScheduled = false
        return state.listings
      }
      guard !listings.isEmpty else {
        try? FileManager.default.removeItem(at: fileURL)
        return
      }
      try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                               withIntermediateDirectories: true)
      try? JSONEncoder().encode(listings).write(to: fileURL, options: .atomic)
    }
  }

  /// Holding `state`, so the disk sees writes in the order memory did.
  private func persistAddedDates(_ state: State) {
    suite.defaults.set(Dictionary(uniqueKeysWithValues: state.addedAt.map { ("\($0.key)", $0.value.timeIntervalSince1970) }),
                          forKey: addedKey)
  }
}

private extension BookmarkMembershipStore.Listing {
  /// A page's titles into the folder's order, before they join `titles`.
  mutating func place(_ itemIDs: [Int], createdAt: [Int: Int], isFirstPage: Bool) {
    let old = order ?? []
    if isFirstPage {
      let page = Set(itemIDs)
      order = itemIDs + old.filter { !page.contains($0) }
    } else {
      let placed = Set(old)
      order = old + itemIDs.filter { !placed.contains($0) }
    }
    var bounds = notBefore ?? [:]
    for id in itemIDs {
      let isNew = !titles.contains(id)
      let bound = [bounds[id], createdAt[id].map(Double.init), isNew ? readAt?.timeIntervalSince1970 : nil]
        .compactMap { $0 }.max()
      if let bound, bound > 0 { bounds[id] = bound }
    }
    notBefore = bounds
  }
}

private extension Dictionary where Key == Int {
  mutating func keep(only ids: Set<Int>) { self = filter { ids.contains($0.key) } }
}

private extension BookmarkMembershipStore.State {
  /// The folder read whole, once `pagination` says this was the last page of a read that
  /// started at the first and missed none.
  mutating func advanceWalk(_ folderID: Int, itemIDs: [Int], pagination: Pagination?,
                            askedAt: Date) -> BookmarkMembershipStore.Walk? {
    guard let pagination else { return nil }
    if pagination.current <= 1 {
      walks[folderID] = .init(perPage: pagination.perpage, nextPage: 1, startedAt: askedAt, titles: [])
    }
    guard var walk = walks[folderID], walk.nextPage == max(1, pagination.current),
          walk.perPage == pagination.perpage else { return nil }
    walk.order += itemIDs.filter { !walk.titles.contains($0) }
    walk.titles.formUnion(itemIDs)
    walk.nextPage += 1
    walks[folderID] = walk
    guard pagination.current >= pagination.total else { return nil }
    walks[folderID] = nil
    return walk
  }
}

// MARK: - Order by date

/// «Дата добавления» for a list that is kino.pub's bookmarks and the device's together. The
/// device's have dates; kino.pub sends none, only the order within a folder. The device's used
/// to stand above all of kino.pub's, films years from release over what was bookmarked
/// yesterday (Sasha, 2027-01-01).
enum BookmarkDateOrder {
  /// A date for each title of a folder listed newest first. Exact for what was added on this
  /// device (`known`) and for the folder's first title, added when the folder was last
  /// `updated`. For the rest the latest date it cannot be older than: its own `notBefore` and
  /// those of everything bookmarked before it.
  static func dates(order: [Int], notBefore: [Int: Double], known: [Int: Date],
                    isAnchor: (Int) -> Bool = { _ in true }, updated: Date?) -> [Int: Date] {
    var result: [Int: Date] = [:]
    var bound: Date?
    func raise(_ date: Date?) {
      if let date { bound = bound.map { max($0, date) } ?? date }
    }
    for (index, id) in order.enumerated().reversed() {
      raise(notBefore[id].map(Date.init(timeIntervalSince1970:)))
      if let date = known[id] {
        if isAnchor(id) { raise(date) }
        result[id] = date
        continue
      }
      if index == 0 { raise(updated) }
      result[id] = bound ?? .distantPast
    }
    return result
  }

  /// Both lists as one, newest first. `server` may be the first pages only: what is older than
  /// a title still to come waits for it, so a page loaded later never lands above the viewer.
  static func merged<T>(server: [T], device: [(element: T, date: Date)], dates: [Int: Date],
                        isWhole: Bool, id: (T) -> Int) -> [T] {
    // No dates yet (the folder was last read by an older version): the old order.
    guard var date = server.lazy.compactMap({ dates[id($0)] }).first else {
      return device.map(\.element) + server
    }
    // An undated title stays by the one above it.
    let dated = server.map { element in
      date = dates[id(element)] ?? date
      return (element: element, date: date)
    }
    // On one date kino.pub's goes first: its own is «no earlier than».
    let all = (dated + device).enumerated().sorted { a, b in
      a.element.date == b.element.date ? a.offset < b.offset : a.element.date > b.element.date
    }.map(\.element)
    guard !isWhole else { return all.map(\.element) }
    let loaded = Set(server.map(id))
    guard let next = dates.filter({ !loaded.contains($0.key) }).values.max() else { return all.map(\.element) }
    let ready = all.filter { $0.date >= next }
    return (ready.isEmpty ? all : ready).map(\.element)
  }
}

// MARK: - Folder index

/// Keeps `BookmarkMembershipStore` level with the account: which titles each folder holds,
/// so any card anywhere knows it is bookmarked. A folder is read only when kino.pub says it
/// moved (`updated`, count), one page when the change was this device's own; with nothing
/// changed there is no request at all.
@MainActor
enum BookmarkFolderIndex {
  private static var running = false
  private static let perPage = 50
  /// 2,000 titles a folder.
  private static let pageLimit = 40

  static func sync(folders: [Bookmark], content: VideoContentService,
                   membership: BookmarkMembershipStore = .shared) async {
    // No folders is a failed fetch as often as an empty account: what is known stays.
    guard !running, !folders.isEmpty else { return }
    running = true
    defer { running = false }
    let epoch = membership.epoch
    let before = membership.listedTitles
    membership.keepOnly(folders: Set(folders.map(\.id)), epoch: epoch)
    for folder in folders {
      let stamp = "\(folder.updated):\(folder.count)"
      guard membership.stamp(ofFolder: folder.id) != stamp else { continue }
      do {
        try await read(folder, content: content, membership: membership)
      } catch {
        // The rest at the next sync: kino.pub is down or the account has left.
        Logger.app.debug("bookmark index: folder \(folder.id) failed: \(error)")
        break
      }
      guard membership.epoch == epoch else { return }
      membership.setStamp(stamp, forFolder: folder.id, epoch: epoch)
    }
    // No title named: every bookmark glyph on screen looks again.
    if membership.epoch == epoch, membership.listedTitles != before {
      NotificationCenter.default.post(name: .bookmarkMembershipDidChange, object: nil)
    }
  }

  /// `fetchBookmarkItems` itself tells the store what each page holds.
  private static func read(_ folder: Bookmark, content: VideoContentService,
                           membership: BookmarkMembershipStore) async throws {
    let known = membership.titles(inFolder: folder.id)
    let wasReadWhole = membership.stamp(ofFolder: folder.id) != nil
    for page in 1...pageLimit {
      let data = try await content.fetchBookmarkItems(id: "\(folder.id)", page: page, perPage: perPage)
      guard let pagination = data.pagination, pagination.current < pagination.total else { return }
      // Newest first: a first page we knew, and the right number in all, is our own change.
      if page == 1, wasReadWhole, Int(folder.count) == known.count, known.isSuperset(of: data.items.map(\.id)) { return }
    }
  }
}

// MARK: - Toggle

/// The one way a title goes into or out of a bookmark folder, wherever the control is:
/// the detail page's Bookmark menu, the Home hero's, a card's context menu. Membership
/// flips here at once, the HUD says what happened, kino.pub is told, and a failure puts
/// the old membership back. Two copies of this (detail and cards) had drifted: one
/// showed the HUD, the other did not (Sasha, 2026-10-25).
@MainActor
enum BookmarkFolderToggle {
  /// Flips `folderID` for `itemID`, starting from `current`. Returns the new membership
  /// and the HUD to show; `onFailure` gets the membership put back and the error.
  static func toggle(itemID: Int,
                     folderID: Int,
                     current: Set<Int>,
                     service: VideoContentService,
                     contentStore: ContentStore,
                     membership: BookmarkMembershipStore = .shared,
                     onSuccess: (@MainActor () -> Void)? = nil,
                     onFailure: @escaping @MainActor (Set<Int>, Error) -> Void) -> (folderIDs: Set<Int>, hud: HudToast) {
    var next = current
    let added = next.insert(folderID).inserted
    if !added { next.remove(folderID) }
    let addedAt = added ? Date() : nil
    membership.replace(itemID: itemID, folderIDs: next)
    postChange(itemID: itemID, folderIDs: next)
    Task {
      do {
        try await service.toggleBookmark(itemId: itemID, folderId: folderID)
        membership.confirmToggle(itemID: itemID, folderID: folderID, addedAt: addedAt)
        if added, current.isEmpty { DownloadWhenSaving.saved(itemID: itemID) }
        BookmarkFoldersStore.shared.invalidate()
        contentStore.invalidateBookmarkMembership()
        onSuccess?()
      } catch {
        membership.replace(itemID: itemID, folderIDs: current)
        postChange(itemID: itemID, folderIDs: current)
        onFailure(current, error)
      }
    }
    let hud = added
      ? HudToast(systemImage: "bookmark.fill", title: "Bookmarked".localized)
      : HudToast(systemImage: "bookmark", title: "Removed".localized)
    return (next, hud)
  }

  /// Bookmark lists drop a title the moment it leaves them, not on their next fetch.
  private static func postChange(itemID: Int, folderIDs: Set<Int>) {
    NotificationCenter.default.post(name: .bookmarkMembershipDidChange, object: nil,
                                    userInfo: [itemIDKey: itemID, folderIDsKey: folderIDs])
  }

  nonisolated static let itemIDKey = "itemID"
  nonisolated static let folderIDsKey = "folderIDs"

  /// The title and its folders now, from a `bookmarkMembershipDidChange` note.
  nonisolated static func change(from note: Notification) -> (itemID: Int, folderIDs: Set<Int>)? {
    guard let itemID = note.userInfo?[itemIDKey] as? Int,
          let folderIDs = note.userInfo?[folderIDsKey] as? Set<Int> else { return nil }
    return (itemID, folderIDs)
  }
}

extension Notification.Name {
  /// A title went into or out of a bookmark folder on this device (optimistic, and again
  /// when kino.pub refused and the old membership came back). With no title in it:
  /// `BookmarkFolderIndex` learned of changes made elsewhere.
  static let bookmarkMembershipDidChange = Notification.Name("Piratic.bookmarkMembershipDidChange")
}
