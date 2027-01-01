//
//  KinoPubKeptLibrary.swift
//  Piratic
//
//  What a Кинопаб account leaves on the device when it signs out or is banned (Sasha,
//  2026-12-18: «чтобы сохранялось между входами разлогинами история просмотра и подписки
//  и закладки… чтобы мы их не удаляли когда аккаунт банят»). Three switches in Кинопаб's
//  settings, on by default: История, Подписки, Закладки.
//
//  A ban leaves nothing to ask: the refresh token is refused and every list with it. So the
//  copy is made while the account still answers — bookmarks and history at most twice a
//  day, the followed list for free from the sidebar's own sync — and kept on the device.
//  When the account goes (a ban, or «Выйти»), what the switches keep is handed to the lists
//  a guest sees: bookmarks into the local «Закладки» (`LocalBookmarkStore`), followed series
//  into the local follows (`LocalFollowStore`), both by TMDB id from our worker; history
//  stays here and is drawn beside the device's own plays in the guest «История».
//  Signed in again, local bookmarks go back into kino.pub's «Закладки» as before
//  (`LocalBookmarkPromotion`) — into whichever account it is.
//

import Foundation
import CoreModels
import KinoPubBackend
import Observation
import OSLog
import PiraticKit
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// The three switches. Not synced: what a device keeps is that device's choice.
enum KeepAfterSignOut: String, CaseIterable, Codable, Sendable {
  case history
  case follows
  case bookmarks

  var defaultsKey: String { "kinopubKeep.\(rawValue)" }
  /// tvOS Settings' value-store key: TVSettingKit keys are key paths and cannot hold a dot.
  var settingsKey: String { "kinopubKeep_\(rawValue)" }

  /// As Settings lists them.
  static let settingsOrder: [KeepAfterSignOut] = [.history, .follows, .bookmarks]

  var titleKey: String {
    switch self {
    case .history: "Settings_KeepAfterSignOut_History"
    case .follows: "Settings_KeepAfterSignOut_Follows"
    case .bookmarks: "Settings_KeepAfterSignOut_Bookmarks"
    }
  }

  /// On unless turned off.
  func isOn(in defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: defaultsKey) as? Bool ?? true
  }

  func set(_ isOn: Bool, in defaults: UserDefaults = .standard) {
    defaults.set(isOn, forKey: defaultsKey)
    // A switch turned off forgets what it kept here (handed-over bookmarks and follows are
    // the guest lists' own now, removed there like any other).
    if !isOn { Task { @MainActor in KinoPubKeptLibrary.shared.forget(self) } }
  }
}

/// One title as kept: enough to draw a card and to find its TMDB page.
struct KeptTitle: Codable, Equatable, Sendable {
  var kinopubID: Int
  var title: String
  var year: Int?
  var posterURL: String?
  var isSeries: Bool
  /// Added (bookmark), seen (history) or when the copy was made (follows).
  var date: Date
  /// A followed series: episodes Кинопаб still counted as unwatched when the account left.
  /// Optional, as every field added later: files written before it must go on decoding.
  var left: Int?
}

/// A title of the guest «Недосмотрено» with what is known of where it was left.
struct KeptUnfinishedTitle {
  var item: WatchingItem
  var local: LocalWatchEntry?
  var progress: Double?
}

@MainActor
@Observable
final class KinoPubKeptLibrary {
  static let shared = KinoPubKeptLibrary()

  /// The file's whole content.
  struct Snapshot: Codable, Equatable {
    var bookmarks: [KeptTitle] = []
    var follows: [KeptTitle] = []
    /// `/v1/history` rows, newest first, the union of every account this device saw.
    var history: [HistoryEntry] = []
    var bookmarksAt: Date?
    /// The folders as they stood at the last bookmarks copy (`foldersSignature`): unchanged
    /// folders are not asked again.
    var foldersSignature: String?
    var historyAt: Date?
    /// Кинопаб's own «Недосмотрено», as the menu last counted it. Optional: see `KeptTitle.left`.
    var unfinished: [KeptTitle]?
    /// An account was in use when the app last knew. Another copy of the app on the same Mac can
    /// end the session, and then nobody calls `accountLeft` (2027-01-01). Optional as above.
    var hasAccount: Bool?
    /// Signed out with something still to hand over (the worker did not answer, or did
    /// not know some titles yet).
    var pending: Set<KeepAfterSignOut> = []
  }

  /// Bookmarks and history are asked again after this long; follows come with every sync.
  static let interval: TimeInterval = 12 * 60 * 60
  /// History pages asked for the first copy, 50 rows each.
  static let historyPages = 4
  /// Rows asked per page once a copy exists: only what was seen since is new (a row
  /// carries the whole title, ~6 KB; a page of 50 was 325 KB at every launch).
  static let historyTopUpPage = 20
  /// Nothing of this is on screen: it waits out the launch, where Home and its shelves
  /// are what the network is for (Sasha, 2026-12-20: «история по 50 айтемов… не было на
  /// экране нихуя»).
  static let afterLaunch: TimeInterval = 120
  /// Rows kept in all: a long history is many accounts' worth of evenings.
  static let historyLimit = 600
  /// Bookmark folder pages asked at most per folder, 50 titles each.
  static let folderPages = 10

  private(set) var snapshot: Snapshot
  /// Nobody is signed in: the device's own lists are the whole of it, and what the stores
  /// still hold of the last account (a ban leaves them) is not listed.
  private(set) var isSignedOut = false
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let fileURL: URL?
  @ObservationIgnored private var refreshing = false
  @ObservationIgnored private var handingOver = false
  /// Made by the first sidebar sync, at launch.
  @ObservationIgnored private let launchedAt: Date
  @ObservationIgnored private var waitingOutLaunch: Task<Void, Never>?
  /// Moves when the account leaves: a copy waiting out the launch is the old account's.
  @ObservationIgnored private var accountEpoch = 0

  init(defaults: UserDefaults = .standard, fileURL: URL? = KinoPubKeptLibrary.defaultFileURL,
       launchedAt: Date = Date(), isHeld: Bool = BackgroundCopy.isOn) {
    self.defaults = defaults
    // A test copy is always signed out: what the viewer's account left is not its to hand over.
    let fileURL = isHeld ? nil : fileURL
    self.fileURL = fileURL
    self.launchedAt = launchedAt
    snapshot = fileURL.flatMap { try? Data(contentsOf: $0) }
      .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) } ?? Snapshot()
  }

  static var defaultFileURL: URL? {
    WatchLibrary.storeDirectory().appendingPathComponent("kinopub-kept.json")
  }

  // MARK: - While signed in

  /// The followed series, as the sidebar's sync just fetched them (no request of its own).
  /// An empty list is a failed fetch as often as an empty account: the last copy stays.
  func noteFollows(_ serials: [WatchingItem], now: Date = Date()) {
    guard KeepAfterSignOut.follows.isOn(in: defaults), !serials.isEmpty else { return }
    let next = serials.map {
      KeptTitle(kinopubID: $0.id, title: $0.localizedTitle, year: nil,
                posterURL: $0.posters.medium.isEmpty ? nil : $0.posters.medium, isSeries: true, date: now)
    }
    guard next.map(\.kinopubID) != snapshot.follows.map(\.kinopubID) else { return }
    snapshot.follows = next
    save()
  }

  /// Кинопаб's unfinished lists, as the menu just counted them (no request of its own).
  func noteUnfinished(_ items: [WatchingItem], now: Date = Date()) {
    guard KeepAfterSignOut.history.isOn(in: defaults),
          items.map(\.id) != snapshot.unfinished?.map(\.kinopubID) else { return }
    snapshot.unfinished = items.map {
      KeptTitle(kinopubID: $0.id, title: $0.title, year: nil,
                posterURL: $0.posters.medium.isEmpty ? nil : $0.posters.medium,
                isSeries: $0.isEpisodicType, date: now)
    }
    save()
  }

  /// `noteLeaving` with what the app's own stores hold.
  func noteLeaving() {
    let store = AppContext.shared.contentStore
    // The menu's own fetch is there even when «Подписки» was never opened.
    let listed = WatchingListCache.shared.lastFollowed.map { $0.map(WatchlistView.card(for:)) }
      ?? (store.fetchedAt(.watchlist) == nil ? nil : store.cards(.watchlist))
    noteLeaving(followed: FollowedSeriesStore.shared.followed, listed: listed,
                isUnfollowed: FollowedSeriesStore.shared.isUnfollowed)
  }

  /// Just before the account's own data goes: how many episodes each followed series had
  /// left, and the followed ones watched to the end, which Кинопаб's list does not have
  /// (`FollowedSeriesStore`). `listed` is that list as last drawn, nil when it never came.
  func noteLeaving(followed: [FollowedSeriesStore.Series], listed: [MediaCard]?,
                   isUnfollowed: (Int) -> Bool = { _ in false }, now: Date = Date()) {
    guard KeepAfterSignOut.follows.isOn(in: defaults) else { return }
    let left = Dictionary((listed ?? []).map { ($0.itemID, $0.unwatchedEpisodes ?? 0) },
                          uniquingKeysWith: { first, _ in first })
    var kept = snapshot.follows.filter { !isUnfollowed($0.kinopubID) }
    let known = Set(kept.map(\.kinopubID))
    kept += followed.filter { !known.contains($0.itemID) }.map {
      KeptTitle(kinopubID: $0.itemID, title: $0.title, year: nil,
                posterURL: $0.posterURL.isEmpty ? nil : $0.posterURL, isSeries: true, date: now)
    }
    for index in kept.indices {
      // Not in a list that did come: nothing of it is left to watch.
      kept[index].left = left[kept[index].kinopubID] ?? (listed == nil ? nil : 0)
      kept[index].date = now
    }
    snapshot.follows = kept
    save()
  }

  /// Bookmarks and history, at most every `interval`, never in the launch's first
  /// `afterLaunch`. Signed in to kino.pub only.
  func refreshIfDue(folders: [Bookmark], content: VideoContentService, now: Date = Date()) async {
    let wait = Self.afterLaunch - now.timeIntervalSince(launchedAt)
    guard wait <= 0 else {
      guard waitingOutLaunch == nil, isDue(folders: folders, now: now) else { return }
      let epoch = accountEpoch
      waitingOutLaunch = Task { [weak self] in
        try? await Task.sleep(for: .seconds(wait))
        guard let self else { return }
        self.waitingOutLaunch = nil
        guard self.accountEpoch == epoch else { return }
        await self.refreshIfDue(folders: folders, content: content)
      }
      return
    }
    guard !refreshing else { return }
    refreshing = true
    defer { refreshing = false }
    if bookmarksDue(folders: folders, now: now) {
      let signature = Self.foldersSignature(folders)
      if signature == snapshot.foldersSignature {
        // Not a title added or taken away since the last copy: the copy stands.
        snapshot.bookmarksAt = now
        save()
      } else if let kept = await Self.fetchBookmarks(folders: folders, content: content, now: now) {
        snapshot.bookmarks = kept
        snapshot.bookmarksAt = now
        snapshot.foldersSignature = signature
        save()
        log.info("kept \(kept.count, privacy: .public) kino.pub bookmarks")
      }
    }
    if historyDue(now: now) {
      let since = snapshot.history.first?.lastSeen
      if let rows = await Self.fetchHistory(content: content, since: since) {
        snapshot.history = Self.mergedHistory(rows, into: snapshot.history)
        snapshot.historyAt = now
        save()
        log.info("kept \(rows.count, privacy: .public) kino.pub history rows (\(self.snapshot.history.count, privacy: .public) in all)")
      }
    }
  }

  private func bookmarksDue(folders: [Bookmark], now: Date) -> Bool {
    // No folders is as often a failed fetch: the last copy stays.
    KeepAfterSignOut.bookmarks.isOn(in: defaults) && !folders.isEmpty && Self.due(snapshot.bookmarksAt, now: now)
  }

  private func historyDue(now: Date) -> Bool {
    KeepAfterSignOut.history.isOn(in: defaults) && Self.due(snapshot.historyAt, now: now)
  }

  private func isDue(folders: [Bookmark], now: Date) -> Bool {
    bookmarksDue(folders: folders, now: now) || historyDue(now: now)
  }

  /// Each folder's id, contents stamp and count: kino.pub moves `updated` when a title
  /// goes in, the count when one goes out.
  static func foldersSignature(_ folders: [Bookmark]) -> String {
    folders.sorted { $0.id < $1.id }.map { "\($0.id):\($0.updated):\($0.count)" }.joined(separator: ",")
  }

  static func due(_ last: Date?, now: Date) -> Bool {
    guard let last else { return true }
    return now.timeIntervalSince(last) >= interval || last > now
  }

  /// Every folder's titles, one entry a title (its earliest folder's). Nil when any
  /// request failed: a half copy must not replace a whole one.
  private static func fetchBookmarks(folders: [Bookmark], content: VideoContentService,
                                     now: Date) async -> [KeptTitle]? {
    var seen = Set<Int>()
    var kept: [KeptTitle] = []
    do {
      for folder in folders {
        var page = 1
        while page <= folderPages {
          let data = try await content.fetchBookmarkItems(id: "\(folder.id)", page: page, perPage: 50)
          for item in data.items where seen.insert(item.id).inserted {
            kept.append(KeptTitle(kinopubID: item.id, title: item.localizedTitle,
                                  year: item.year > 0 ? item.year : nil,
                                  posterURL: item.posters.medium.isEmpty ? nil : item.posters.medium,
                                  isSeries: item.isSeries, date: now))
          }
          guard let pagination = data.pagination, pagination.current < pagination.total else { break }
          page += 1
        }
      }
    } catch {
      log.error("keeping kino.pub bookmarks failed: \(String(describing: error), privacy: .public)")
      return nil
    }
    return kept
  }

  /// The first copy: `historyPages` pages of 50. After it, small pages from the newest
  /// down to the first row seen by `since` (the newest kept), so a copy with nothing
  /// watched meanwhile is one small page.
  private static func fetchHistory(content: VideoContentService, since: Int?) async -> [HistoryEntry]? {
    var rows: [HistoryEntry] = []
    let perPage = since == nil ? 50 : historyTopUpPage
    do {
      for page in 1...historyPages {
        let data = try await content.fetchHistory(page: page, perPage: perPage)
        rows += data.history
        if let since, data.history.contains(where: { ($0.lastSeen ?? 0) <= since }) { break }
        guard let pagination = data.pagination, pagination.current < pagination.total else { break }
      }
    } catch {
      log.error("keeping kino.pub history failed: \(String(describing: error), privacy: .public)")
      return rows.isEmpty ? nil : rows
    }
    return rows
  }

  /// Fresh rows over kept ones: one row a video (title + episode), the latest seen wins,
  /// newest first, `historyLimit` at most.
  static func mergedHistory(_ fresh: [HistoryEntry], into kept: [HistoryEntry]) -> [HistoryEntry] {
    func key(_ entry: HistoryEntry) -> String {
      "\(entry.item.id):\(entry.media?.snumber ?? 0):\(entry.media?.number ?? 0)"
    }
    var byKey: [String: HistoryEntry] = [:]
    for entry in kept + fresh {
      let k = key(entry)
      if let held = byKey[k], (held.lastSeen ?? 0) > (entry.lastSeen ?? 0) { continue }
      byKey[k] = entry
    }
    return Array(byKey.values.sorted { ($0.lastSeen ?? 0) > ($1.lastSeen ?? 0) }.prefix(historyLimit))
  }

  // MARK: - Signed out

  /// From `AuthorizationServiceImpl.logout`: what the switches keep is handed over, the
  /// rest forgotten. `userInitiated` false is a ban or a refused token.
  func accountLeft(userInitiated: Bool) {
    accountEpoch += 1
    isSignedOut = true
    snapshot.hasAccount = false
    waitingOutLaunch?.cancel()
    waitingOutLaunch = nil
    var pending: Set<KeepAfterSignOut> = []
    for kind in KeepAfterSignOut.allCases {
      if kind.isOn(in: defaults) {
        if kind != .history { pending.insert(kind) }
      } else if userInitiated {
        clear(kind)
      }
    }
    snapshot.pending = pending
    save()
    log.info("kino.pub account left (userInitiated=\(userInitiated, privacy: .public)): to hand over \(pending.map(\.rawValue).sorted(), privacy: .public)")
  }

  /// Signed in (again): nothing is handed over. A refused refresh that found another
  /// device's newer token signs straight back in, and must not leave a copy of the whole
  /// account in the guest lists.
  func accountActive() {
    isSignedOut = false
    guard !snapshot.pending.isEmpty || snapshot.hasAccount != true else { return }
    snapshot.pending = []
    snapshot.hasAccount = true
    save()
  }

  /// Bookmarks and follows into the guest lists, by TMDB id. Run by the guest shell
  /// (signed out), on every launch until the worker has placed every title.
  func handOverIfPending(catalog: KeptTitleCatalog = .worker,
                         bookmarkStore: LocalBookmarkStore = .shared,
                         followStore: LocalFollowStore = .shared,
                         copies: LocalFollowCopies = .shared) async {
    isSignedOut = true
    if snapshot.hasAccount == true {
      noteLeaving()
      accountLeft(userInitiated: false)
    }
    guard !handingOver, !snapshot.pending.isEmpty else { return }
    handingOver = true
    defer { handingOver = false }
    let wanted = (snapshot.pending.contains(.bookmarks) ? snapshot.bookmarks : [])
      + (snapshot.pending.contains(.follows) ? snapshot.follows : [])
    guard let keys = await catalog.tmdbKeys(Array(Set(wanted.map(\.kinopubID)))) else {
      log.info("kept titles: worker did not answer, handing over later")
      return
    }
    // Signed in again while the worker was asked: the account has them itself.
    guard isSignedOut else { return }
    if snapshot.pending.contains(.bookmarks) {
      let missed = handOverBookmarks(keys: keys, store: bookmarkStore)
      if missed.isEmpty { snapshot.pending.remove(.bookmarks) } else { snapshot.bookmarks = missed }
    }
    if snapshot.pending.contains(.follows) {
      let missed = handOverFollows(keys: keys, store: followStore, copies: copies)
      if missed.isEmpty { snapshot.pending.remove(.follows) } else { snapshot.follows = missed }
    }
    save()
  }

  /// Returns the titles the worker could not place yet.
  private func handOverBookmarks(keys: [Int: ExternalTitle], store: LocalBookmarkStore) -> [KeptTitle] {
    var missed: [KeptTitle] = []
    // Oldest first, so the list's newest-first order follows kino.pub's.
    for kept in snapshot.bookmarks.reversed() {
      guard let external = keys[kept.kinopubID] else { missed.insert(kept, at: 0); continue }
      store.keep(LocalBookmark(itemID: external.itemID, title: kept.title, year: kept.year,
                               posterURL: kept.posterURL, isSeries: external.isSeries))
    }
    log.info("handed over \(self.snapshot.bookmarks.count - missed.count, privacy: .public) bookmarks, \(missed.count, privacy: .public) not placed")
    return missed
  }

  private func handOverFollows(keys: [Int: ExternalTitle], store: LocalFollowStore,
                               copies: LocalFollowCopies) -> [KeptTitle] {
    var missed: [KeptTitle] = []
    var handed: [LocalFollow] = []
    for kept in snapshot.follows {
      guard let external = keys[kept.kinopubID], external.isSeries else { missed.append(kept); continue }
      handed.append(LocalFollow(itemID: external.itemID, title: kept.title, year: kept.year,
                                posterURL: kept.posterURL))
      // First, so that the follow is never counted with all of its episodes as new.
      copies.handOver(external.itemID, kinopubID: kept.kinopubID, left: kept.left, at: kept.date)
    }
    store.add(handed)
    log.info("handed over \(handed.count, privacy: .public) follows, \(missed.count, privacy: .public) not placed")
    return missed
  }

  /// The followed series still on their way into the device's list: the worker has not
  /// answered yet, or does not know them. Кинопаб's own cards meanwhile.
  var unplacedFollows: [MediaCard] {
    guard snapshot.pending.contains(.follows) else { return [] }
    return snapshot.follows.map { kept in
      MediaCard(id: kept.kinopubID, posterURL: kept.posterURL ?? "", title: kept.title, isSeries: true,
                viewerState: ViewerState(isFollowing: true),
                unwatchedEpisodes: kept.left.flatMap { $0 > 0 ? $0 : nil })
    }
  }

  // MARK: - Недосмотрено

  /// The guest «Недосмотрено»: what was left unfinished on this device (newest first), then
  /// Кинопаб's own list as the account left it, then the earlier accounts' (`ImportedLibrary`).
  /// Followed series are in «Подписки», as they are signed in.
  static var guestUnfinished: [KeptUnfinishedTitle] {
    let store = AppContext.shared.localProgressStore
    let played = store.lastPlayedByItemID()
    let follows = LocalFollowStore.shared.follows.map(\.itemID)
    let copies = LocalFollowCopies.shared.copies
    return shared.unfinished(
      local: store.allEntries(),
      older: ImportedLibrary.currentUnfinished,
      followed: Set(follows + follows.compactMap { copies[$0]?.kinopubID }
        + shared.unplacedFollows.map(\.itemID)),
      lastPlayed: { played[$0] }, clearedAt: store.clearedAt,
      isMarkedWatched: { AppContext.shared.libraryState.watched(.title($0)) == true })
  }

  func unfinished(local: [LocalWatchEntry], older: [WatchingItem], followed: Set<Int>,
                  lastPlayed: (Int) -> WatchRecordValue?, clearedAt: (Int) -> Date?,
                  isMarkedWatched: (Int) -> Bool) -> [KeptUnfinishedTitle] {
    var seen = followed
    var titles: [KeptUnfinishedTitle] = []
    for entry in local where Self.isUnfinished(entry) && !isMarkedWatched(entry.id) {
      guard seen.insert(entry.id).inserted else { continue }
      titles.append(KeptUnfinishedTitle(item: WatchingItem(mediaItem: entry.item), local: entry,
                                        progress: entry.progress))
    }
    if KeepAfterSignOut.history.isOn(in: defaults) {
      // Watched to the last episode here after Кинопаб's list was kept.
      let finished = Dictionary(local.filter { entry in
        entry.watch.isFinished && entry.item.seasons?.isEmpty == false && Self.nextEpisode(after: entry) == nil
      }.map { ($0.id, Date(timeIntervalSince1970: $0.updatedAt)) }, uniquingKeysWith: max)
      var places: [Int: HistoryEntry] = [:]
      for entry in snapshot.history where places[entry.item.id] == nil { places[entry.item.id] = entry }
      for kept in snapshot.unfinished ?? [] where !isMarkedWatched(kept.kinopubID) {
        let id = kept.kinopubID
        // Taken off, or a film watched to the end, since.
        if let cleared = clearedAt(id), cleared > kept.date { continue }
        if !kept.isSeries, lastPlayed(id)?.watch.isFinished == true { continue }
        if let date = finished[id], date > kept.date { continue }
        guard seen.insert(id).inserted else { continue }
        let poster = kept.posterURL ?? ""
        titles.append(KeptUnfinishedTitle(
          item: WatchingItem(id: id, type: kept.isSeries ? "serial" : "movie", title: kept.title,
                             posters: Posters(small: poster, medium: poster, big: poster, wide: nil)),
          progress: places[id]?.progress))
      }
    }
    return titles + older.filter { seen.insert($0.id).inserted }.map { KeptUnfinishedTitle(item: $0) }
  }

  /// In the middle of a video, or past an episode with another one known after it.
  static func isUnfinished(_ entry: LocalWatchEntry) -> Bool {
    entry.watch.isResumable || (entry.watch.isFinished && nextEpisode(after: entry) != nil)
  }

  /// The episode after the one played, in the next season too, as far as the title kept with
  /// the play knows.
  static func nextEpisode(after entry: LocalWatchEntry) -> EpisodeNumber? {
    guard let season = entry.season, let episode = entry.episode else { return nil }
    return (entry.item.seasons ?? []).flatMap { other in
      other.episodes.filter(\.isOnService).map { EpisodeNumber(season: other.number, episode: $0.number) }
    }
    .filter { ($0.season, $0.episode) > (season, episode) }
    .min { ($0.season, $0.episode) < ($1.season, $1.episode) }
  }

  /// The guest «История»: the device's own plays (one card a title, `HistoryView.localCards`)
  /// with the kept kino.pub history under them by date, one card a title too; a title
  /// played here keeps its own card. Then the older accounts' plays (`ImportedLibrary`).
  func guestHistory(local: [MediaCard]) -> [MediaCard] {
    ImportedLibrary.current.joinedByTitle(to: withKeptHistory(local),
                                          clearedAt: AppContext.shared.localProgressStore.clearedAt)
  }

  private func withKeptHistory(_ local: [MediaCard]) -> [MediaCard] {
    guard KeepAfterSignOut.history.isOn(in: defaults), !snapshot.history.isEmpty else { return local }
    let played = Set(local.map(\.itemID))
    // Their page, not Play: nothing here plays a Кинопаб title without the account.
    let kept = HistoryView.cards(from: snapshot.history, grouping: .byShow, primaryAction: .openDetail).filter { !played.contains($0.itemID) }
    return (local + kept).sorted { ($0.watchedAt ?? .distantPast) > ($1.watchedAt ?? .distantPast) }
  }

  // MARK: - Storage

  func forget(_ kind: KeepAfterSignOut) {
    clear(kind)
    save()
  }

  private func clear(_ kind: KeepAfterSignOut) {
    switch kind {
    case .bookmarks: snapshot.bookmarks = []; snapshot.bookmarksAt = nil; snapshot.foldersSignature = nil
    case .follows: snapshot.follows = []
    case .history: snapshot.history = []; snapshot.historyAt = nil; snapshot.unfinished = nil
    }
    snapshot.pending.remove(kind)
  }

  private func save() {
    guard let fileURL else { return }
    do {
      try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                              withIntermediateDirectories: true)
      try JSONEncoder().encode(snapshot).write(to: fileURL, options: .atomic)
    } catch {
      log.error("kept library not saved: \(String(describing: error), privacy: .public)")
    }
  }

  private static let log = Logger(subsystem: "com.soda.kinopub", category: "kept-library")
  private var log: Logger { Self.log }
}

/// kino.pub card → its TMDB title. The worker's catalogue in the app; a table in tests.
struct KeptTitleCatalog {
  /// Nil when nobody could be asked; cards with no TMDB id are absent.
  var tmdbKeys: @MainActor ([Int]) async -> [Int: ExternalTitle]?

  @MainActor static var worker: KeptTitleCatalog {
    KeptTitleCatalog { ids in
      guard !ids.isEmpty else { return [:] }
      guard let client = AppContext.shared.metadataService.catalogTitles,
            let titles = await client.byKinopub(ids) else { return nil }
      var out: [Int: ExternalTitle] = [:]
      for (id, title) in titles {
        if let external = title.ids["tmdb"].flatMap(ExternalTitle.init(tmdbKey:)) { out[id] = external }
      }
      return out
    }
  }
}

extension ExternalTitle {
  /// `tv/1399`, `movie/603` — the worker's way of writing a TMDB id.
  init?(tmdbKey: String) {
    let parts = tmdbKey.split(separator: "/")
    guard parts.count == 2, let id = Int(parts[1]), id > 0, parts[0] == "tv" || parts[0] == "movie" else { return nil }
    self.init(tmdbID: id, isSeries: parts[0] == "tv")
  }
}
