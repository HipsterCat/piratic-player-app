//
//  ContentStore.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticUI
import OSLog
import PiraticLogging
import Synchronization

/// Owns Home/Library rows so views stop re-fetching them on every tab switch. Views
/// read `cards(_:)` synchronously (paints instantly, even offline); callers kick
/// `refreshIfStale`/`refresh` in the background and read again once it resolves.
///
/// **A row keeps refs; a title's card is worded when the row is read.** A fetch that
/// hands kino.pub titles (`RowItem.title`) puts each into `MediaRecordStore` and keeps
/// only its ref, so a title on several rows is one record and paints the newest payload
/// everywhere. Rows still built from other payloads keep ready-made cards (`.card`).
///
/// **What the viewer has done is read at paint time, not cached.** A title's poster card
/// comes out of `cards(_:)` with watched, progress, follow and folders from `ViewerState`
/// — this device's marks over the payload's word — so a row served from disk never shows
/// yesterday's state. Episode cards (Continue Watching, history) are left to their own
/// rows, which already offer and paint the episode (`ContinueWatchingLocalOverlay`).
///
/// Local mutations (`setItems`, `removeCard`) bump a generation so a slower in-flight
/// fetch that started before them cannot write back over the newer row.
@MainActor
final class ContentStore {
  private(set) var rows: [RowKey: RowState] = [:]
  /// Last refresh failure per key, in memory only. Lets a caller with nothing cached
  /// tell "empty because the fetch failed" apart from "empty because there's genuinely
  /// nothing" — the store itself never surfaces errors, it keeps the stale row.
  private(set) var lastErrors: [RowKey: Error] = [:]
  private var inFlight: [RowKey: Task<Void, Never>] = [:]
  /// Bumped on invalidate / local mutation. An in-flight fetch captures the value
  /// at start and must not write if it changed — that is how "the app requested
  /// constantly but the row never changed": the stale decode landed after a newer
  /// invalidate and stamped `fetchedAt = now`.
  private var generation: [RowKey: Int] = [:]
  /// Rows the user has paged past their first page in this run of the app. A TTL
  /// refresh would put such a row back to page 1 under the user's thumb: the cards
  /// between page 1 and the next page vanished mid-scroll (Sasha, 2026-12-13, Home's
  /// «Горячие сериалы»). They keep what they hold until an explicit refresh
  /// (`invalidate`, pull-to-refresh) or the next launch.
  private var pagedKeys: Set<RowKey> = []
  /// Moves when the account's data is cleared. A list asked for before it is the last
  /// account's, whoever is signed in when it lands.
  private(set) var accountEpoch = 0
  /// Sign-outs alone: a fetch cut off by one has nobody to ask again as.
  private var signOuts = 0
  private let disk: RowSnapshotStore
  let records: MediaRecordStore
  /// Nil in tests and previews: the cards come out with what their payload reported.
  private let viewer: ViewerStateReading?
  /// The titles the viewer keeps: their records stay with no row showing them.
  private let savedRefs: @MainActor () -> Set<MediaRef>

  private static let kinopubWideArtworkMigrationKey = "ContentStore.kinopubWideArtwork.v1"

  init(disk: RowSnapshotStore = RowSnapshotStore(),
       records: MediaRecordStore = MediaRecordStore(),
       viewer: ViewerStateReading? = nil,
       savedRefs: @escaping @MainActor () -> Set<MediaRef> = { [] }) {
    self.savedRefs = savedRefs
    self.disk = disk
    self.records = records
    self.viewer = viewer
    self.rows = disk.loadAll()
    migrateKinopubWideArtworkIfNeeded()
    // Last session's listings, read and decoded before a card or a title page asks.
    Task.detached(priority: .utility) {
      ListedItemCache.shared.warm()
      ContinueWatchingDetailCache.shared.warm()
      EpisodeNames.shared.warm()
    }
  }

  /// Records cached before `kinopubWideSpecified` / `backdropFromSpecifiedWide` existed
  /// read as ineligible for the hero until catalogue rows refresh and re-ingest.
  private func migrateKinopubWideArtworkIfNeeded() {
    guard !UserDefaults.standard.bool(forKey: Self.kinopubWideArtworkMigrationKey) else { return }
    invalidate(family: .catalog)
    UserDefaults.standard.set(true, forKey: Self.kinopubWideArtworkMigrationKey)
  }

  // MARK: - Reading (synchronous, from memory)

  func cards(_ key: RowKey) -> [MediaCard] {
    let cards = (rows[key]?.entries ?? []).compactMap(card(for:))
    return key == .unfinishedSerials ? cards.map(withFilmPlace) : cards
  }

  /// «Недосмотрено» lists films from `/v1/watching/movies`, which has no play head, and its
  /// cards name a video, so `card(for:)` leaves them alone: a film showed how much is left in
  /// «Продолжить» and nothing here (Sasha, 2026-12-28). The place is this device's own (iCloud
  /// included), else the one in the title's kept payload. Nothing is asked of kino.pub.
  private func withFilmPlace(_ card: MediaCard) -> MediaCard {
    guard let viewer, !card.isSeries, !card.opensCollection, card.progress == nil else { return card }
    let reported = ContinueWatchingDetailCache.shared.anyItem(id: card.itemID)
      .map(ViewerState.init(reportedBy:)) ?? card.reportedState
    let state = viewer.state(for: .title(card.itemID), reported: reported)
    guard let place = state.progress, let fraction = state.resumeFraction else { return card }
    return card.withContinueWatching(progress: fraction, season: card.season, video: card.video,
                                     overlayLabel: card.overlayLabel, durationSeconds: Int(place.duration))
  }

  /// Every card the store holds, row by row — for searching what is already on screen.
  var allCards: [MediaCard] {
    rows.values.flatMap { $0.entries.compactMap(card(for:)) }
  }

  /// A title's card from its record and the viewer's state now. Nil only for a ref whose
  /// record is gone, which a save never leaves behind.
  private func card(for entry: RowEntry) -> MediaCard? {
    switch entry {
    case .title(let ref):
      guard let record = records.record(for: ref) else { return nil }
      let card = WorkerTitles.known(MediaCard(ref: ref,
                                              entity: record.entity,
                                              state: record.reported,
                                              kinopubWideSpecified: record.kinopubWideSpecified))
      // The same two steps a cached card took: the payload's card, then today's state
      // over it (the card's builder does not fill watched or progress).
      guard let viewer else { return Self.applyingSubscriptionChrome(card) }
      return Self.applyingSubscriptionChrome(
        card.withViewerState(viewer.state(for: ref, reported: record.reported)))
    case .card(let storedCard):
      let card = WorkerTitles.known(Self.withKnownArtworkIDs(storedCard))
      guard let viewer, !card.opensCollection, card.ref.kind == .title else {
        return Self.applyingSubscriptionChrome(card)
      }
      return Self.applyingSubscriptionChrome(
        card.withViewerState(viewer.state(for: card.ref, reported: card.reportedState)))
    }
  }

  /// Watching and history rows can omit IDs present in an already loaded title listing.
  /// Use those hints so sparse rows and the catalogue can resolve the same worker cover.
  private static func withKnownArtworkIDs(_ card: MediaCard) -> MediaCard {
    guard !card.opensCollection, card.itemID > 0,
          (card.imdbID ?? 0) <= 0 || (card.kinopoiskID ?? 0) <= 0,
          let title = ListedItemCache.shared.item(id: card.itemID) else { return card }
    return card.withArtworkIDs(imdb: title.imdb, kinopoisk: title.kinopoisk)
  }

  /// When a series is followed and `WatchingListCache` already holds its watching row,
  /// paint `unwatchedEpisodes` so Appearance chrome works on every cover — Home CW,
  /// Catalog, Search — without another `/v1/watching` hit (Sasha, 2026-11-21).
  private static func applyingSubscriptionChrome(_ card: MediaCard) -> MediaCard {
    guard card.isSeries, card.viewerState.isFollowing == true else { return card }
    guard let item = WatchingListCache.shared.cachedItem(id: card.id, subscribed: true) else {
      return card
    }
    return card.withUnwatchedEpisodes(item.unwatchedCount)
  }

  func lastError(_ key: RowKey) -> Error? {
    lastErrors[key]
  }

  /// When the row was last fetched; nil when nothing is cached. An invalidated row reads
  /// `.distantPast` until it is fetched again.
  func fetchedAt(_ key: RowKey) -> Date? {
    rows[key]?.fetchedAt
  }

  func isStale(_ key: RowKey) -> Bool {
    guard let state = rows[key] else { return true }
    return Date().timeIntervalSince(state.fetchedAt) > key.ttl
  }

  // MARK: - Refreshing

  /// Runs `fetch` only when the cached row is missing or past its TTL. Callers that
  /// need the resolved cards afterward should read `cards(_:)` again — this just
  /// waits for whichever attempt (this one or one already in flight) to finish.
  func refreshIfStale(_ key: RowKey, fetch: @escaping @Sendable () async throws -> [RowItem]) async {
    guard isStale(key) else { return }
    // Paged by the user and not invalidated: its pages stay (`pagedKeys`).
    if pagedKeys.contains(key), let fetchedAt = rows[key]?.fetchedAt, fetchedAt != .distantPast {
      return
    }
    await refresh(key, fetch: fetch)
  }

  /// Unconditional refresh (pull-to-refresh). Two callers asking for the same key at
  /// once share one network request instead of firing two — unless that request was
  /// superseded by an invalidate, in which case we start another.
  ///
  /// A sign-out ends the attempt; an account switch asks again, as the new account.
  func refresh(_ key: RowKey, fetch: @escaping @Sendable () async throws -> [RowItem]) async {
    let signOutsAtStart = signOuts
    while signOuts == signOutsAtStart {
      if let existing = inFlight[key] {
        let gen = generation[key] ?? 0
        await existing.value
        if (generation[key] ?? 0) != gen { continue }
        return
      }
      let gen = generation[key] ?? 0
      let task = Task { [weak self] in
        guard let self else { return }
        await self.performFetch(key, fetch: fetch)
      }
      inFlight[key] = task
      await task.value
      // After an account change the slot may hold the next account's fetch.
      if inFlight[key] == task { inFlight[key] = nil }
      // Discarded write (invalidate while we were in flight): the row is still stale.
      // A coalesced waiter already retries; a single caller must too, or Home paints
      // the snapshot it just asked the network to replace.
      if (generation[key] ?? 0) != gen { continue }
      return
    }
  }

  private func performFetch(_ key: RowKey, fetch: @Sendable () async throws -> [RowItem]) async {
    let gen = generation[key] ?? 0
    do {
      let items = try await fetch()
      guard (generation[key] ?? 0) == gen else { return }
      rows[key] = RowState(entries: entries(items), fetchedAt: Date())
      pagedKeys.remove(key)
      lastErrors[key] = nil
      save()
      if key == .continueWatching {
        NotificationCenter.default.post(name: .continueWatchingFetched, object: nil)
      }
    } catch {
      // Leave whatever's cached alone: a stale row beats a blank one. Cancellations
      // (superseded by a newer request) don't count as failures.
      if !error.isCancellation {
        lastErrors[key] = error
      }
      Logger.app.debug("ContentStore: refresh failed for \(String(describing: key)), keeping cached value: \(error)")
    }
  }

  // MARK: - Local mutation

  /// Overwrite a row with a value we already know is current — e.g. after composing
  /// it from several endpoints. Counts as freshly fetched.
  func setItems(_ items: [RowItem], for key: RowKey) {
    bump(key)
    pagedKeys.remove(key)
    rows[key] = RowState(entries: entries(items), fetchedAt: Date())
    save()
  }

  /// Append the next page of a paginated row.
  ///
  /// **`fetchedAt` is deliberately left alone.** Appending is not a refresh: if every
  /// loaded page pushed the timestamp forward, a row the user keeps scrolling would
  /// never go stale and would stop refreshing entirely. The TTL still measures from
  /// when page 1 landed, and a refresh legitimately returns the row to page 1.
  ///
  /// Deduplicates by id — kino.pub can repeat an item across page boundaries when the
  /// catalog shifts under the cursor, and a duplicate id in a `ForEach` is a silent
  /// SwiftUI defect, not a cosmetic one.
  ///
  /// `byViewer`: scrolled to, so the row keeps its pages past the TTL (`pagedKeys`). A page
  /// asked for by the screen itself leaves the row to go stale as usual.
  func appendItems(_ items: [RowItem], for key: RowKey, byViewer: Bool = true) {
    guard var state = rows[key] else {
      setItems(items, for: key)
      return
    }
    let known = Set(state.entries.map(\.id))
    let fresh = entries(items).filter { !known.contains($0.id) }
    guard !fresh.isEmpty else { return }
    state.entries.append(contentsOf: fresh)
    rows[key] = state
    if byViewer { pagedKeys.insert(key) }
    save()
  }

  /// Optimistic removal: the card disappears immediately, before the network call
  /// that caused it (hide/mark watched/...) even returns.
  func removeCard(id: Int, from key: RowKey) {
    if key == .continueWatching { ServerContinue.shared.dismiss(itemID: id) }
    // Every Continue Watching on screen drops the card now — Home's row and the
    // «Продолжить» page, whose longer list may hold cards this row does not — not
    // when the next fetch lands.
    defer {
      if key == .continueWatching {
        NotificationCenter.default.post(name: .continueWatchingCardRemoved, object: nil,
                                        userInfo: [Self.removedCardIDKey: id])
      } else if key == .unfinishedSerials {
        NotificationCenter.default.post(name: .unfinishedCardRemoved, object: nil)
      }
    }
    guard var state = rows[key] else { return }
    bump(key)
    state.entries.removeAll { $0.id == id }
    state.fetchedAt = Date()
    rows[key] = state
    save()
  }

  /// `continueWatchingCardRemoved`'s card id (`MediaCard.id`).
  static let removedCardIDKey = "cardID"

  // MARK: - Records

  /// A fuller payload for a title a row already shows, or the viewer keeps — the detail
  /// page's, once it has loaded. The rows paint it the next time they are read. Any other
  /// title is not kept: the store holds what the rows and the viewer's lists refer to.
  func refreshRecord(with item: MediaItem) {
    guard records.record(for: item.titleRef) != nil || savedRefs().contains(item.titleRef) else { return }
    let before = records.facts(for: item.titleRef)?.title
    records.ingest(item)
    if records.facts(for: item.titleRef)?.title != before { SavedTitles.renamed() }
    save()
  }

  /// What a source says of titles the viewer keeps (`SavedTitles`). True when one of them is
  /// called something else now.
  func learn(_ fragments: [MediaRef: MediaFragment], at date: Date = Date()) -> Bool {
    guard !fragments.isEmpty else { return false }
    var renamed = false
    for (ref, fragment) in fragments {
      let before = records.facts(for: ref)
      records.ingest(fragment, for: ref, at: date)
      if records.facts(for: ref) != before { renamed = true }
    }
    save()
    return renamed
  }

  /// Titles go into the record store, rows keep their refs.
  private func entries(_ items: [RowItem]) -> [RowEntry] {
    items.map { item in
      switch item {
      case .title(let title):
        ListedItemCache.shared.remember([title])
        return .title(records.ingest(title))
      case .card(let card): return .card(card)
      }
    }
  }

  /// A save is asked for after every row fetch, page and record refresh — ten shelves
  /// landing together at launch were ten full passes over every row, record and listing
  /// (and ten encodes of each file). They are folded into one, a moment after the last.
  private var saveTask: Task<Void, Never>?

  private func save() {
    guard saveTask == nil else { return }
    saveTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(400))
      guard let self else { return }
      self.saveTask = nil
      self.saveNow()
    }
  }

  /// Writes a save that is still waiting out its moment now. Tests read the files back
  /// with a second store right away.
  func flushPendingSave() {
    guard let saveTask else { return }
    saveTask.cancel()
    self.saveTask = nil
    saveNow()
  }

  /// Rows and the records they refer to are written together, and a record neither a row
  /// nor the viewer's lists refer to any more goes with them.
  private func saveNow() {
    disk.saveAll(rows)
    let refs = rows.values.flatMap(\.entries).compactMap { entry -> MediaRef? in
      if case .title(let ref) = entry { return ref }
      return nil
    }
    records.keepOnly(Set(refs).union(savedRefs()))
    ListedItemCache.shared.persist(keeping: Set(refs))
    // Spotlight indexes the personal rows; it coalesces and skips an unchanged set.
    TitleSpotlightIndex.shared.scheduleRefresh()
  }

  // MARK: - Invalidation

  /// After an action taken elsewhere (toggle bookmark on the detail page, mark
  /// watched, ...) that this store can't see directly: force every row in the family
  /// to refetch next time it's asked for, instead of waiting out its TTL.
  func invalidate(family: RowKey.Family) {
    if family == .bookmarks { SharedContentRequests.shared.invalidateBookmarks() }
    var didWatch = false
    for key in Set(rows.keys).union(inFlight.keys) where key.family == family {
      bump(key)
      rows[key]?.fetchedAt = .distantPast
      if family == .watch { didWatch = true }
    }
    if didWatch {
      WatchingListCache.shared.invalidate()
      NotificationCenter.default.post(name: .contentStoreDidInvalidateWatch, object: nil)
    }
  }

  /// A bookmark change needs fresh folder pages and a new ranking. The cached
  /// watching lists are still current.
  func invalidateBookmarkMembership() {
    invalidate(family: .bookmarks)
    guard ContinueWatchingPreferences.rules.includesBookmarks else { return }
    bump(.continueWatching)
    rows[.continueWatching]?.fetchedAt = .distantPast
    NotificationCenter.default.post(name: .contentStoreDidInvalidateWatch, object: nil)
  }

  /// The same, for named rows only — when one family member must refetch and the rest
  /// (Home's Continue Watching, which overlays local progress itself) must not.
  ///
  /// Only `.continueWatching` posts `contentStoreDidInvalidateWatch`. Marking Library
  /// watchlist / unfinished / history stale (e.g. on a progress tick) must not force
  /// Home to re-hit `/v1/watching/*`, `/v1/history`, and bookmarks — that spam can ban
  /// the account. Family-wide `invalidate(family: .watch)` still notifies.
  ///
  /// Named watchlist / unfinished / continue-watching keys also clear
  /// `WatchingListCache` once (playback-end flush, mark paths) so the next Library /
  /// badge read does not reuse pre-playback lists — without notifying Home unless
  /// `.continueWatching` is in the keys.
  func invalidate(_ keys: [RowKey]) {
    var notifyContinueWatching = false
    var clearWatchingLists = false
    for key in keys {
      bump(key)
      rows[key]?.fetchedAt = .distantPast
      if key == .continueWatching { notifyContinueWatching = true }
      if key == .continueWatching || key == .watchlist || key == .unfinishedSerials {
        clearWatchingLists = true
      }
    }
    if clearWatchingLists {
      WatchingListCache.shared.invalidate()
    }
    if notifyContinueWatching {
      NotificationCenter.default.post(name: .contentStoreDidInvalidateWatch, object: nil)
    }
  }

  /// Drops the account's own rows (`RowKey.isPersonal`) on a sign-out or an account
  /// switch. Catalogue shelves stay, without what they said of the viewer. A fetch still
  /// out, personal or not, no longer writes: its answer is the last account's.
  /// `signedOut`: nobody is signed in now, so nothing is asked again.
  func clearPersonalAccountData(signedOut: Bool = false) {
    accountEpoch += 1
    if signedOut { signOuts += 1 }
    WatchingListCache.shared.clear()
    if signedOut { AppIconBadgeController.signedOut() }
    ContinueWatchingDetailCache.shared.clear()
    NewEpisodesNotifier.shared.reset()
    for key in inFlight.keys { bump(key) }
    inFlight.removeAll()
    for key in Set(rows.keys).union(lastErrors.keys) where key.isPersonal {
      bump(key)
      rows[key] = nil
      lastErrors[key] = nil
      pagedKeys.remove(key)
    }
    records.forgetViewer()
    ListedItemCache.shared.forgetViewer()
    // At once: an account's rows must not outlive its sign-out on disk.
    saveTask?.cancel()
    saveTask = nil
    saveNow()
    NotificationCenter.default.post(name: .contentStoreDidInvalidateWatch, object: nil)
  }

  private func bump(_ key: RowKey) {
    generation[key, default: 0] += 1
  }
}

extension Notification.Name {
  /// Posted when Continue Watching must refetch (family `.watch` invalidate, or named
  /// `.continueWatching`). Library-only named invalidates do not post this — Home
  /// overlays local progress until the next foreground / TTL refresh.
  static let contentStoreDidInvalidateWatch = Notification.Name("Piratic.contentStoreDidInvalidateWatch")
  /// A card left Continue Watching by hand (mark watched, hide). Local only: no fetch.
  static let continueWatchingCardRemoved = Notification.Name("Piratic.continueWatchingCardRemoved")
  /// `ContentStore.removeCard` took a title off «Недосмотрено»: a page showing that row reads it again.
  static let unfinishedCardRemoved = Notification.Name("Piratic.unfinishedCardRemoved")
  /// The «Продолжить» page fetched the list afresh and wrote its head over the row
  /// (`HomeCatalog.expandedContinueWatching`); Home repaints from the store.
  static let continueWatchingReplaced = Notification.Name("Piratic.continueWatchingReplaced")
}

/// The listing copy of every title the app has been handed — catalogue shelves, search,
/// Similar, bookmarks — by id, so a title opened from a card that only carries its id
/// (`Route.detailsById`) still paints its page at once from what the card showed
/// (`RouteDestination.detailsView`). In memory and bounded (the oldest half goes when it
/// fills). The titles `ContentStore`'s rows show are also kept on disk beside them: a warm
/// launch paints Home from those rows without asking the API, so nothing else would
/// bring their listing back.
final class ListedItemCache: Sendable {
  static let shared = ListedItemCache()

  private struct State {
    var items: [Int: MediaItem] = [:]
    var order: [Int] = []
    var restored = false
    /// Moves on `forgetViewer()`: a listing asked for before it carries the last account's marks.
    var generation = 0
  }

  private let state = Mutex(State())
  private let capacity = 2_000
  private let fileURL: URL = {
    let dir = RowSnapshotStore.defaultDirectory
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("listed-items-v1.json")
  }()

  /// Taken before a request; `remember` drops an answer that lands after the account changed.
  var generation: Int { state.withLock { $0.generation } }

  func remember(_ listed: [MediaItem], generation: Int? = nil) {
    guard !listed.isEmpty else { return }
    state.withLock { state in
      if let generation, generation != state.generation { return }
      for item in listed {
        if state.items.updateValue(item, forKey: item.id) == nil {
          state.order.append(item.id)
        }
      }
      if state.order.count > capacity {
        let dropped = state.order.prefix(state.order.count - capacity / 2)
        dropped.forEach { state.items[$0] = nil }
        state.order.removeFirst(dropped.count)
      }
    }
  }

  /// Another account: the titles stay, the last viewer's marks, follows and folders go.
  func forgetViewer() {
    // Last session's file first: read later, it would bring the marks back.
    restoreIfNeeded()
    state.withLock { state in
      state.generation += 1
      state.items = state.items.mapValues { $0.withoutViewerState() }
    }
  }

  /// The latest titles handed over, newest first (`-PIRATICPerfWalk auto`).
  func recentIDs(limit: Int) -> [Int] {
    state.withLock { Array($0.order.suffix(limit).reversed()) }
  }

  func item(id: Int) -> MediaItem? {
    restoreIfNeeded()
    return state.withLock { $0.items[id] }
  }

  /// Writes the listings of the titles the rows show (`ContentStore.save`), off the main
  /// thread.
  func persist(keeping refs: Set<MediaRef>) {
    // Without this the first save of a warm session wrote only what it had fetched so
    // far over the whole file.
    restoreIfNeeded()
    let kept = state.withLock { $0.items.values.filter { refs.contains($0.titleRef) } }
    let url = fileURL
    // In order: an older save landing last would put a signed-out account's marks back.
    CacheFileQueue.write {
      guard let data = try? JSONEncoder().encode(kept) else { return }
      try? data.write(to: url, options: [.atomic])
    }
  }

  /// The rows' listings from the last session, read the first time one is asked for. A
  /// listing fetched since then wins.
  ///
  /// A caller that arrives while another is decoding waits for it: the restored flag used
  /// to go up before the decode, so a title page opened meanwhile found nothing.
  private func restoreIfNeeded() {
    guard !state.withLock({ $0.restored }) else { return }
    restoreLock.lock()
    defer { restoreLock.unlock() }
    guard !state.withLock({ $0.restored }) else { return }
    let saved = (try? Data(contentsOf: fileURL))
      .flatMap { try? JSONDecoder().decode([MediaItem].self, from: $0) } ?? []
    state.withLock { state in
      state.restored = true
      for item in saved where state.items[item.id] == nil {
        state.items[item.id] = item
        state.order.insert(item.id, at: 0)
      }
    }
  }

  /// Reads last session's listings now, off the main thread (`ContentStore.init`).
  func warm() {
    restoreIfNeeded()
  }

  private let restoreLock = NSLock()

  func clear() {
    state.withLock {
      $0.items = [:]
      $0.order = []
    }
    try? FileManager.default.removeItem(at: fileURL)
  }
}

/// Continue Watching's title payloads (`HomeCatalog.titleDetails`), each with the version
/// of its title it was fetched at (the watching list's counts and this device's last play)
/// and when. Kept on disk too: every launch used to ask kino.pub again for every card's
/// payload — 13–15 `/v1/items/{id}` per launch, half of everything the Mac app sent
/// (Pulse log, 2026-11-30…12-13) — though nothing about those titles had moved.
///
/// A payload answers by itself only while its version holds and its marks are younger than
/// `maxAge`: the version does not see a play head moved on another device inside the same
/// episode, so the age bounds that, across launches and within one. After that only the marks
/// are asked for and laid over it (`kept`), for `payloadMaxAge`.
final class ContinueWatchingDetailCache: Sendable {
  static let shared = ContinueWatchingDetailCache()

  /// How long the marks stand while their title's version holds.
  static let maxAge: TimeInterval = 6 * 60 * 60
  /// How long the payload under them does: names, pictures and runtimes hardly change, and the
  /// whole of a long series is hundreds of times its marks (356 KB and under 1 KB for one
  /// episode's, Pulse log 2027-01-01).
  static let payloadMaxAge: TimeInterval = 7 * 24 * 60 * 60

  private struct Entry: Codable {
    /// The counts the entry answers for now — moved on by a locally explained change.
    let version: String
    /// When the marks in `item` were last read from kino.pub (local plays after it are laid over).
    let fetchedAt: Date
    let item: MediaItem
    /// The counts kino.pub last confirmed (nil: `version`). A local finish is credited
    /// against these, so one finished episode explains one change, not every later one.
    var confirmed: String? = nil
    /// When the whole payload was read (nil: `fetchedAt`). A marks-only refresh keeps it,
    /// so episode names and runtimes still go after `payloadMaxAge`.
    var payloadAt: Date? = nil

    var payloadAge: Date { payloadAt ?? fetchedAt }

    /// Good enough to show with no request.
    func isFresh(at now: Date) -> Bool {
      now.timeIntervalSince(fetchedAt) <= ContinueWatchingDetailCache.maxAge && standsUnderMarks(at: now)
    }

    /// New marks may be laid over the payload.
    func standsUnderMarks(at now: Date) -> Bool {
      let age = now.timeIntervalSince(payloadAge)
      if age <= ContinueWatchingDetailCache.maxAge { return true }
      // A listed episode that is not out yet gets its file with the count unchanged, and only
      // the whole payload says so.
      return age <= ContinueWatchingDetailCache.payloadMaxAge && !awaitsEpisodes
    }

    private var awaitsEpisodes: Bool {
      item.seasons?.contains { $0.episodes.contains { !$0.isOnService } } ?? false
    }
  }

  private struct State {
    var entries: [Int: Entry] = [:]
    var restored = false
    var saveScheduled = false
    /// Moves on `clear()`: a read or write begun before it must not bring the old account back.
    var generation = 0
  }

  private let state = Mutex(State())
  /// The row, its spares and the «Недосмотрено» lists, with room to spare.
  private let capacity = 120
  /// Unit tests and fixture runs keep to memory: stand-in titles must not reach the disk.
  private let usesDisk: Bool
  private let fileURL: URL

  init(directory: URL? = nil, usesDisk: Bool = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil) {
    let dir = directory ?? RowSnapshotStore.defaultDirectory
    fileURL = dir.appendingPathComponent("continue-watching-details-v1.json")
    self.usesDisk = usesDisk
    if usesDisk {
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
  }

  /// Fixture runs turn the disk off before Home asks (`AppContext`).
  private static let fixtureRun = Mutex(false)
  static func keepToMemoryForFixture() {
    fixtureRun.withLock { $0 = true }
    EpisodeNames.shared.keepToMemory()
  }

  func item(id: Int, version: String, now: Date = Date()) -> MediaItem? {
    restoreIfNeeded()
    return state.withLock { state in
      guard let entry = state.entries[id], entry.version == version,
            entry.isFresh(at: now) else { return nil }
      return entry.item
    }
  }

  /// The kept payload whatever its version, within `maxAge`: what a title page paints
  /// while Кинопаб's answer is out (marks may be behind; the answer replaces them).
  func anyItem(id: Int, now: Date = Date()) -> MediaItem? {
    restoreIfNeeded()
    return state.withLock { state in
      guard let entry = state.entries[id], entry.isFresh(at: now) else { return nil }
      return entry.item
    }
  }

  /// Taken before a fetch; `store` drops a reply that comes back after `clear()`.
  var generation: Int { state.withLock { $0.generation } }

  /// `payloadAt`: for a marks-only refresh, when the payload under the marks was read.
  func store(_ item: MediaItem, id: Int, version: String, generation: Int? = nil,
             payloadAt: Date? = nil, now: Date = Date()) {
    restoreIfNeeded()
    let kept = state.withLock { state -> Bool in
      if let generation, generation != state.generation { return false }
      state.entries[id] = Entry(version: version, fetchedAt: now, item: item, payloadAt: payloadAt)
      if state.entries.count > capacity {
        let oldest = state.entries.sorted { $0.value.fetchedAt < $1.value.fetchedAt }
          .prefix(state.entries.count - capacity).map(\.key)
        oldest.forEach { state.entries[$0] = nil }
      }
      return true
    }
    if kept { scheduleSave() }
  }

  /// The server's counts for a title in its watching list: the payload stands while they hold.
  /// This device's plays are not part of it: they are laid over the kept payload instead.
  static func version(of item: WatchingItem) -> String {
    [item.watched, item.total, item.new].map { $0.map(String.init) ?? "-" }.joined(separator: "/")
  }

  /// When the kept payload was fetched, to lay later local plays over it.
  func fetchedAt(id: Int) -> Date? {
    state.withLock { $0.entries[id]?.fetchedAt }
  }

  /// A payload whose counts moved only because of this device: an episode finished here
  /// raised `watched` (and lowered `new`) by one. Nothing else may differ — no new episode
  /// (`total`), and no more marks than this device's finished plays since the fetch. The
  /// entry takes the new version so the next launch hits it directly.
  func itemExplainedLocally(id: Int, version: String, plays: [WatchRecordValue],
                            now: Date = Date()) -> MediaItem? {
    restoreIfNeeded()
    let kept: MediaItem? = state.withLock { state in
      guard let entry = state.entries[id], entry.isFresh(at: now) else { return nil }
      let later = plays.filter { $0.updatedAt > entry.fetchedAt }
      let confirmed = entry.confirmed ?? entry.version
      guard !later.isEmpty,
            Self.countsMovedOnlyBy(finished: later.filter { $0.watch.isFinished }.count,
                                   from: confirmed, to: version) else { return nil }
      state.entries[id] = Entry(version: version, fetchedAt: entry.fetchedAt, item: entry.item,
                                confirmed: confirmed, payloadAt: entry.payloadAt)
      return entry.item
    }
    if kept != nil { scheduleSave() }
    return kept
  }

  /// The kept payload whatever its version, while new marks may be laid over it.
  func kept(id: Int, now: Date = Date()) -> (version: String, item: MediaItem, payloadAt: Date)? {
    restoreIfNeeded()
    return state.withLock { state in
      guard let entry = state.entries[id], entry.standsUnderMarks(at: now) else { return nil }
      return (entry.version, entry.item, entry.payloadAge)
    }
  }

  /// Same episodes on kino.pub: `total` known and unchanged (a new episode raises it).
  static func sameEpisodes(from old: String, to new: String) -> Bool {
    let before = old.split(separator: "/", omittingEmptySubsequences: false)
    let after = new.split(separator: "/", omittingEmptySubsequences: false)
    guard before.count == 3, after.count == 3, Int(before[1]) != nil else { return false }
    return before[1] == after[1]
  }

  /// `/v1/watching?id=` laid over a kept payload: each episode's mark and place. Nil when
  /// the reply names an episode the payload lacks, or has under another id — the title changed, fetch it whole.
  static func overlaying(_ marks: WatchData, on item: MediaItem) -> MediaItem? {
    guard let markSeasons = marks.item.seasons, !markSeasons.isEmpty, let seasons = item.seasons else { return nil }
    var updated = item
    for markSeason in markSeasons {
      guard let season = seasons.first(where: { $0.number == markSeason.number }) else { return nil }
      for mark in markSeason.episodes {
        // Another id under the same number: the episode was uploaded anew, its old file may be gone.
        guard let episode = season.episodes.first(where: { $0.number == mark.number }),
              episode.id == mark.id else { return nil }
        updated.updateEpisode(id: episode.id) {
          $0.watched = mark.status
          $0.watching = EpisodeWatching(status: mark.status, time: Int(mark.time))
        }
      }
    }
    return updated
  }

  static func countsMovedOnlyBy(finished: Int, from old: String, to new: String) -> Bool {
    let before = old.split(separator: "/", omittingEmptySubsequences: false).map { Int($0) }
    let after = new.split(separator: "/", omittingEmptySubsequences: false).map { Int($0) }
    guard before.count == 3, after.count == 3,
          let watchedBefore = before[0], let watchedAfter = after[0],
          before[1] == after[1] else { return false }
    let marked = watchedAfter - watchedBefore
    guard (0...finished).contains(marked) else { return false }
    if let newBefore = before[2], let newAfter = after[2] {
      return (0...finished).contains(newBefore - newAfter)
    }
    return before[2] == after[2]
  }

  /// A watch mark on this title: its kept payload says what was watched before it.
  func forget(_ id: Int) {
    restoreIfNeeded()
    let removed = state.withLock { $0.entries.removeValue(forKey: id) != nil }
    if removed { scheduleSave() }
  }

  /// Account switch: the next account's marks are its own.
  func clear() {
    // Under both locks: a restore reading the old file, or a save that already took its
    // snapshot, finishes before memory and the file go.
    restoreLock.lock()
    defer { restoreLock.unlock() }
    saveLock.lock()
    defer { saveLock.unlock() }
    state.withLock {
      $0.entries = [:]
      $0.restored = true
      $0.generation += 1
    }
    if usesDisk { try? FileManager.default.removeItem(at: fileURL) }
  }

  private var writesDisk: Bool { usesDisk && !Self.fixtureRun.withLock { $0 } }

  private func restoreIfNeeded() {
    guard !state.withLock({ $0.restored }) else { return }
    restoreLock.lock()
    defer { restoreLock.unlock() }
    guard !state.withLock({ $0.restored }) else { return }
    let now = Date()
    let generation = state.withLock { $0.generation }
    let saved: [Int: Entry] = writesDisk
      ? (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([Int: Entry].self, from: $0) } ?? [:]
      : [:]
    state.withLock { state in
      guard state.generation == generation else { return }
      state.restored = true
      for (id, entry) in saved where state.entries[id] == nil
        && entry.standsUnderMarks(at: now) {
        state.entries[id] = entry
      }
    }
  }

  private let restoreLock = NSLock()
  private let saveLock = NSLock()

  /// Reads last launch's payloads now, off the main thread (`ContentStore.init`).
  func warm() {
    restoreIfNeeded()
  }

  /// One write a moment after a batch of payloads lands, off the main thread.
  private func scheduleSave() {
    guard writesDisk else { return }
    let scheduled = state.withLock { state -> Bool in
      if state.saveScheduled { return false }
      state.saveScheduled = true
      return true
    }
    guard scheduled else { return }
    let url = fileURL
    Task.detached(priority: .utility) { [self] in
      try? await Task.sleep(for: .seconds(2))
      self.write(to: url)
    }
  }

  private func write(to url: URL) {
    saveLock.lock()
    defer { saveLock.unlock() }
    let entries = state.withLock { state -> [Int: Entry] in
      state.saveScheduled = false
      return state.entries
    }
    guard let data = try? JSONEncoder().encode(entries) else { return }
    try? data.write(to: url, options: [.atomic])
  }
}
