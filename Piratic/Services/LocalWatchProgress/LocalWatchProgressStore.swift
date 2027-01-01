//
//  LocalWatchProgressStore.swift
//  Piratic
//
//  Tracks watch progress locally so "Continue Watching", the detail page and the season
//  rail can show what the player just did, before (or without) the backend recording it.
//
//  Reads are synchronous from memory; every write is queued to `WatchLibraryWriter`
//  and persisted with SwiftData in `Caches/` (see `WatchLibrary`).
//
//  Two rules keep it race-free:
//  - A write is queued inside the same lock that changes memory, so the disk sees
//    writes in the order memory did. Queued after `unlock()`, two writers could swap
//    places: progress rolled back after a relaunch, or a cleared title came back.
//  - The background writer encodes a cached title once when progress first needs it.
//    Later ticks reuse the persisted snapshot until cacheItem replaces the title.
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticLogging
import OSLog
import SwiftData
import Synchronization
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension Notification.Name {
  /// Posted after a local resume point is written or cleared. Home and the detail page
  /// repaint from this without invalidating `ContentStore` — the row's TTL is the server
  /// snapshot, not the playhead.
  static let localWatchProgressDidChange = Notification.Name("Piratic.localWatchProgressDidChange")
  /// Posted after any resume point or removal changes, with a card payload or not: what
  /// `WatchProgressCloudSync` publishes.
  static let localWatchRecordsDidChange = Notification.Name("Piratic.localWatchRecordsDidChange")
  /// Posted after a video is recorded watched to the end, or such a mark is taken back:
  /// what `WatchProgressCloudSync` sends at once instead of on its one-minute timer.
  static let localWatchEpisodeFinished = Notification.Name("Piratic.localWatchEpisodeFinished")
}

/// A locally persisted resume point for a media item (or a specific episode of a series).
public struct LocalWatchEntry: Codable, Identifiable {
  public let item: MediaItem
  public var position: Double
  public var duration: Double
  public var season: Int?
  public var episode: Int?
  public var updatedAt: Double

  public var id: Int { item.id }

  /// Watch classification for this resume point — the single source of truth (fraction / finished).
  public var watch: WatchProgress { WatchProgress(position: position, duration: duration) }
  public var progress: Double? { watch.resumeFraction }
  public var finished: Bool { watch.isFinished }
}

protocol LocalWatchProgressProvider {
  var localProgressStore: LocalWatchProgressStore { get }
}

/// Thread-safe store of local resume points, backed by SwiftData.
final class LocalWatchProgressStore: Sendable {

  /// Minimum playback before an item is considered "started" and worth resuming — the shared
  /// `WatchProgress` floor, so the local store and the classifier never disagree.
  static let minimumSeconds: Double = WatchProgress.startedSeconds

  private enum Write: Sendable {
    case record(WatchRecordValue)
    indirect case snapshot(MediaItem)
    case deleteAll(itemID: Int)
    case delete(keys: [String])
    case flush(CheckedContinuation<Void, Never>)
  }

  private struct State {
    /// Payloads of titles the user opened this session, plus the persisted ones for titles
    /// that have a resume point (so episode playback, whose `PlayableItem` is an `Episode`,
    /// can still resolve the parent series artwork after a relaunch).
    var snapshots: [Int: MediaItem] = [:]
    /// The current snapshot is on disk or queued ahead of the next progress tick.
    var persistedSnapshotIDs: Set<Int> = []
    /// One per episode (series) or per title (film), keyed by `WatchRecord.key`.
    var records: [String: WatchRecordValue] = [:]
    /// Titles already logged as played without a payload, so the player's ~10s ticks
    /// log it once, not on every write.
    var loggedWithoutSnapshot: Set<Int> = []
    /// When a title's resume points were removed here («Убрать из Продолжить», «Отметить
    /// как новое»): iCloud must not bring an older copy back from another device.
    var cleared: [Int: Date] = [:]
    /// Signing out wipes this device's history without telling the others (`clearAll`);
    /// iCloud must not bring back anything played before it.
    var importFloor: Date = .distantPast

    func entry(for record: WatchRecordValue) -> LocalWatchEntry? {
      guard let item = snapshots[record.itemID] else { return nil }
      return LocalWatchEntry(item: item,
                             position: record.position,
                             duration: record.duration,
                             season: record.season,
                             episode: record.episode,
                             updatedAt: record.updatedAt.timeIntervalSince1970)
    }
  }

  private let state: Mutex<State>
  private let writes: AsyncStream<Write>.Continuation
  /// Where `State.cleared` is kept; nil keeps it in memory (tests, fixture runs).
  nonisolated(unsafe) private let tombstoneDefaults: UserDefaults?
  static let clearedKey = "watchLibrary.cleared.v1"
  static let importFloorKey = "watchLibrary.importFloor.v1"
  /// Removals published at most: the newest ones, ~25 bytes each.
  static let publishedRemovalLimit = 2000
  /// A removal older than this can no longer be undone by a stale device.
  static let tombstoneLifetime: TimeInterval = 180 * 24 * 3600

  init(container: ModelContainer = WatchLibrary.makeContainer(), tombstones: UserDefaults? = nil) {
    let (stream, continuation) = AsyncStream<Write>.makeStream()
    writes = continuation
    tombstoneDefaults = tombstones
    var loaded = Self.load(from: container)
    Self.importLegacyJSON(into: &loaded, writes: continuation)
    loaded.cleared = Self.loadTombstones(from: tombstones)
    loaded.importFloor = tombstones?.object(forKey: Self.importFloorKey) as? Date ?? .distantPast
    // A removal saved just before the app quit, its disk delete still queued: the rows
    // come back from disk, the removal wins over them here.
    let stale = loaded.records.values.filter { $0.updatedAt <= (loaded.cleared[$0.itemID] ?? .distantPast) }
    stale.forEach { loaded.records[$0.key] = nil }
    if !stale.isEmpty { continuation.yield(.delete(keys: stale.map(\.key))) }
    state = Mutex(loaded)

    // One consumer, so writes land in the order they were made.
    let writer = WatchLibraryWriter(modelContainer: container)
    Task.detached(priority: .utility) {
      for await write in stream {
        switch write {
        case .record(let value):
          await writer.upsert(value)
        case .snapshot(let item):
          if let payload = try? JSONEncoder().encode(item) {
            await writer.upsertSnapshot(itemID: item.id, payload: payload)
          }
        case .deleteAll(let itemID):
          await writer.deleteAll(itemID: itemID)
        case .delete(let keys):
          await writer.delete(keys: keys)
        case .flush(let continuation):
          continuation.resume()
        }
      }
    }
  }

  /// Remember the artwork/title for an item the user is browsing. In memory only; the
  /// payload reaches disk with the title's first resume point.
  ///
  /// Encode on the serial background writer when playback first needs this snapshot.
  /// A short play can otherwise finish before a detached encoder publishes its result,
  /// leaving a progress record without a title on the next launch.
  func cacheItem(_ item: MediaItem) {
    state.withLock { state in
      state.snapshots[item.id] = item
      state.persistedSnapshotIDs.remove(item.id)
    }
  }

  /// A title a page or a card's Play takes up: this device's finished episodes are laid over
  /// it, and it is kept for the player. A series' thin card never replaces its full copy of
  /// this session: the page paints the seasons from it.
  func takeUp(_ item: inout MediaItem) {
    layFinishedEpisodes(over: &item)
    let keptSeasons = snapshot(for: item.id)?.seasons?.count ?? 0
    if keptSeasons <= (item.seasons?.count ?? 0) { cacheItem(item) }
  }

  /// Changes the copy of a title the player and the next page read, without writing it to
  /// disk again: marks and positions are not what the persisted payload is for.
  func updateSnapshot(for id: Int, _ change: (inout MediaItem) -> Void) {
    guard var item = snapshot(for: id) else { return }
    change(&item)
    let changed = item
    state.withLock { $0.snapshots[id] = changed }
  }

  /// The cached payload for an item, when the user has browsed it this session or it has
  /// a resume point. An `Episode` carries no genres or countries, so track selection
  /// reads them from here.
  func snapshot(for id: Int) -> MediaItem? {
    state.withLock { $0.snapshots[id] }
  }

  /// Record a resume point. No-op for live/trailers (non-finite duration) or before the
  /// minimum threshold, or when we have no snapshot to render a card with.
  ///
  /// `position < duration` keeps the exact end-of-file tick for `recordFinished`.
  /// A position already past `WatchProgress.watchedFraction` is still written;
  /// `WatchProgress` classifies it as finished on read, so Continue Watching
  /// does not grow a resume bar from it.
  func recordProgress(mediaId: Int, position: Double, duration: Double, season: Int?, episode: Int?) {
    guard duration.isFinite, duration > 0, position < duration else { return }
    let watch = WatchProgress(position: position, duration: duration)
    guard watch.hasStarted else { return }
    if write(mediaId: mediaId, position: position, duration: duration, season: season, episode: episode)?.hasSnapshot == true {
      notify()
    }
  }

  /// End of playback: keep a finished tombstone so Continue Watching can hide a film
  /// or step a series to the next episode without waiting out Home's TTL, and without
  /// `ContentStore.invalidate(.watch)`.
  /// Returns the finish it wrote and the record it replaced, both read under the write's
  /// lock, for a mark that may be taken back (`revertFinished`).
  @discardableResult
  func recordFinished(mediaId: Int, duration: Double, season: Int?, episode: Int?) -> Written? {
    guard duration.isFinite, duration > 0 else { return nil }
    let written = write(mediaId: mediaId, position: duration, duration: duration, season: season, episode: episode)
    if written?.hasSnapshot == true {
      notify()
    }
    // The other devices hear of a finished episode now, not on the next minute's push:
    // the phone is picked up right after the TV's credits.
    NotificationCenter.default.post(name: .localWatchEpisodeFinished, object: nil)
    return written
  }

  /// A finish written ahead of kino.pub (a mark from a menu), taken back when kino.pub
  /// refused it: the point that stood before, dated now, so the finish already sent to
  /// iCloud is replaced on the other devices too and no copy opens past the episode.
  /// Only while `finish` is still the video's record: a play head written since, or a newer
  /// point merged from another device, stays.
  func revertFinished(_ finish: WatchRecordValue, to previous: WatchRecordValue?) {
    guard finish.duration.isFinite, finish.duration > 0,
          let written = write(mediaId: finish.itemID,
                              position: previous?.position ?? 0,
                              duration: previous?.duration ?? finish.duration,
                              season: finish.season, episode: finish.episode,
                              replacing: .some(finish)) else { return }
    if written.hasSnapshot { notify() }
    NotificationCenter.default.post(name: .localWatchEpisodeFinished, object: nil)
  }

  /// «Отметить как новое»: this device's resume point for the video goes back to the
  /// start. A finished tombstone left in place painted the episode watched again (a play
  /// head past 85% *is* watched, `Episode.isWatched`) and kept Play on the next one.
  func recordUnwatched(mediaId: Int, duration: Double, season: Int?, episode: Int?) {
    guard duration.isFinite, duration > 0,
          record(itemID: mediaId, season: season, episode: episode) != nil else { return }
    if write(mediaId: mediaId, position: 0, duration: duration, season: season, episode: episode)?.hasSnapshot == true {
      notify()
    }
  }

  /// The resume entry for an item, if any (and past the minimum threshold).
  /// A movie (`season == nil`) matches by id alone — there's a single resume point per movie, and
  /// keying it by `episode` (derived from a flaky `videos.first.number`) doesn't round-trip reliably.
  /// A series episode requires an exact `(season, episode)` match.
  func entry(forId id: Int, season: Int?, episode: Int?) -> LocalWatchEntry? {
    state.withLock { state in
      let key = WatchRecord.key(itemID: id, season: season, episode: episode)
      guard let record = state.records[key], record.watch.isResumable else { return nil }
      return state.entry(for: record)
    }
  }

  /// The last play head this device saved for one video, finished or not — `entry` keeps
  /// only what is still resumable. The «Продолжить с … / Смотреть сначала» question needs
  /// the place a watched one was left at, credits included.
  func savedWatch(forId id: Int, season: Int?, episode: Int?) -> WatchProgress? {
    state.withLock { state in
      state.records[WatchRecord.key(itemID: id, season: season, episode: episode)]?.watch
    }
  }

  /// Where the player opens one video, in seconds. Unlike `entry`, it needs no payload: a
  /// place that came from another device has none until the title's page is opened here, and
  /// the player started that episode from zero (Sasha, 2027-01-01).
  func resumePosition(forId id: Int, season: Int?, episode: Int?) -> TimeInterval? {
    savedWatch(forId: id, season: season, episode: episode).flatMap { $0.isResumable ? $0.position : nil }
  }

  /// The newest resume point per title, most-recently-watched first. Includes finished
  /// tombstones — Home's overlay needs them to hide a film / advance a series before the
  /// server row refreshes.
  func allEntries() -> [LocalWatchEntry] {
    state.withLock { state in
      var newest: [Int: WatchRecordValue] = [:]
      for record in state.records.values where record.watch.state != .unwatched {
        if let existing = newest[record.itemID], existing.updatedAt >= record.updatedAt { continue }
        newest[record.itemID] = record
      }
      return newest.values
        .sorted { $0.updatedAt > $1.updatedAt }
        .compactMap { state.entry(for: $0) }
    }
  }

  /// This device's newest play per title, straight from the resume points — finished
  /// ones included, payload or not. Continue Watching dates its titles from this: a
  /// play counts for the row's order even when the title's payload is not on disk, and
  /// it cannot draw a card without one (that is `allEntries`).
  func lastPlayedByItemID() -> [Int: WatchRecordValue] {
    state.withLock { state in
      var newest: [Int: WatchRecordValue] = [:]
      for record in state.records.values where record.watch.state != .unwatched {
        if let existing = newest[record.itemID], existing.updatedAt >= record.updatedAt { continue }
        newest[record.itemID] = record
      }
      return newest
    }
  }

  /// One resume point by its key — what `ViewerStateReader` asks for every card it paints,
  /// so a lookup, not a scan. Finished ones included.
  func record(itemID: Int, season: Int?, episode: Int?) -> WatchRecordValue? {
    state.withLock { $0.records[WatchRecord.key(itemID: itemID, season: season, episode: episode)] }
  }

  /// Every resume point written for one title — each episode the player touched, not just
  /// the newest. The detail page lays these over its payload.
  /// Lays the player's local positions over a details payload. Only what was written
  /// after the payload was requested counts: anything older the server has already seen
  /// through `marktime` and answered with, and the payload is the better source for it.
  /// The detail page and the Home hero both read Play's state through this, so their
  /// Play buttons say the same thing. A position on a title kino.pub had as never
  /// started (`watched == -1`) makes it started (`0`): the resume rule reads only
  /// started ones, and the hero stayed on «Смотреть» after a minute of playback
  /// (round 14, 2026-10-25). Returns whether anything changed.
  @discardableResult
  func layPositions(over item: inout MediaItem, writtenAfter requestedAt: Date) -> Bool {
    let records = records(forItem: item.id).filter { $0.updatedAt > requestedAt }
    var changed = false
    for record in records {
      let time = Int(record.position)
      if let season = record.season {
        guard let episode = item.seasons?
          .first(where: { $0.number == season })?.episodes
          .first(where: { $0.number == record.episode }),
          episode.watching.time != time else { continue }
        item.updateEpisode(id: episode.id) {
          $0.watching = EpisodeWatching(status: $0.watching.status, time: time)
          if $0.watched < 0, time > 0 { $0.watched = 0 }
        }
        changed = true
      } else if var videos = item.videos, !videos.isEmpty {
        let index = videos.firstIndex { $0.number == record.episode } ?? videos.startIndex
        guard videos[index].watching.time != time else { continue }
        videos[index].watching = EpisodeWatching(status: videos[index].watching.status, time: time)
        if videos[index].watched < 0, time > 0 { videos[index].watched = 0 }
        item.videos = videos
        changed = true
      }
    }
    return changed
  }

  /// A copy of a series painted before kino.pub answers (a card, a kept copy, «Подписки»)
  /// gets every episode this device or another one (`WatchProgressCloudSync`) finished
  /// since that copy was made. The rail stands on the first unwatched episode before its
  /// first frame and never moves after it, so a copy one episode behind opened the rail one
  /// episode behind (Sasha, 2026-12-20). Finished points only, and never a step back: an
  /// unfinished point older than the copy may be one the server already moved past.
  /// Returns whether anything changed.
  ///
  /// `since`: only finishes written after it. The details kino.pub just sent take the last
  /// day's: another device's finish can reach iCloud before kino.pub has it (a download
  /// watched offline), and the hero offered that episode again over a rail standing on the
  /// next one.
  @discardableResult
  func layFinishedEpisodes(over item: inout MediaItem, since: Date = .distantPast) -> Bool {
    guard item.seasons?.isEmpty == false else { return false }
    var changed = false
    for record in records(forItem: item.id)
    where record.season != nil && record.watch.isFinished && record.updatedAt > since {
      guard let episode = item.seasons?
        .first(where: { $0.number == record.season })?.episodes
        .first(where: { $0.number == record.episode }),
        !episode.isWatched, episode.duration > 0 else { continue }
      let time = max(Int(record.position.rounded(.up)), episode.duration)
      item.updateEpisode(id: episode.id) {
        $0.watching = EpisodeWatching(status: $0.watching.status, time: time)
        if $0.watched < 0 { $0.watched = 0 }
      }
      changed = true
    }
    return changed
  }

  func records(forItem itemID: Int) -> [WatchRecordValue] {
    state.withLock { $0.records.values.filter { $0.itemID == itemID } }
  }

  /// When the title's points were last removed, here or on another device.
  func clearedAt(_ itemID: Int) -> Date? {
    state.withLock { $0.cleared[itemID] }
  }

  /// `publish: false` removes the rows here only (fixture leftovers): no removal goes to
  /// the other devices. Otherwise the removal is published even with no row here — a
  /// card removed before iCloud delivered its point must not come back with it.
  func clear(id: Int, publish: Bool = true) {
    let (hadRecords, tombstones) = state.withLock { state -> (Bool, [Int: Date]?) in
      let keys = state.records.values.filter { $0.itemID == id }.map(\.key)
      keys.forEach { state.records[$0] = nil }
      state.persistedSnapshotIDs.remove(id)
      if !keys.isEmpty { writes.yield(.deleteAll(itemID: id)) }
      guard publish else { return (!keys.isEmpty, nil) }
      state.cleared[id] = Date()
      return (!keys.isEmpty, state.cleared)
    }
    if let tombstones {
      saveTombstones(tombstones)
      notifyRecords()
    }
    if hadRecords { notify() }
  }

  /// Every resume point and cached title payload — previous account's watch history.
  /// Signing out: this device only. Nothing is published as removed (the viewer's other
  /// devices keep their history), and nothing played before now is taken back from iCloud.
  func clearAll() {
    let floor = Date()
    state.withLock { state in
      let itemIDs = Set(state.records.values.map(\.itemID)).union(state.snapshots.keys)
      let cleared = state.cleared
      state = State()
      state.cleared = cleared
      state.importFloor = floor
      // Inside the lock, as every other write (the rule above): queued after it, a record
      // made in between was deleted on disk and kept in memory.
      for id in itemIDs {
        writes.yield(.deleteAll(itemID: id))
      }
    }
    tombstoneDefaults?.set(floor, forKey: Self.importFloorKey)
    notify()
    notifyRecords()
  }

  // MARK: - iCloud

  /// What this device publishes to iCloud: its newest `limit` resume points and its
  /// removals (`WatchProgressCloudSync`).
  func cloudExport(limit: Int) -> (records: [WatchRecordValue], cleared: [Int: Date]) {
    state.withLock { state in
      let records = state.records.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(limit)
      var cleared = state.cleared
      if cleared.count > Self.publishedRemovalLimit {
        cleared = Dictionary(uniqueKeysWithValues: cleared.sorted { $0.value > $1.value }
          .prefix(Self.publishedRemovalLimit).map { ($0.key, $0.value) })
      }
      return (Array(records), cleared)
    }
  }

  /// Takes what other devices published: a resume point newer than this device's copy
  /// (and than any removal of its title) replaces it; a removal newer than a title's
  /// points removes them. Payloads are not synced, so a title first played elsewhere
  /// marks cards and the detail page here but draws no Continue Watching card until it is
  /// opened once. Returns whether anything changed.
  @discardableResult
  func mergeFromCloud(records remote: [WatchRecordValue], cleared remoteCleared: [Int: Date]) -> Bool {
    let tombstones = state.withLock { state -> [Int: Date]? in
      var changed = false
      var tombstonesChanged = false
      for (id, date) in remoteCleared where date > (state.cleared[id] ?? .distantPast) {
        state.cleared[id] = date
        tombstonesChanged = true
        let records = state.records.values.filter { $0.itemID == id }
        let removed = records.filter { $0.updatedAt <= date }
        guard !removed.isEmpty else { continue }
        removed.forEach { state.records[$0.key] = nil }
        if removed.count == records.count {
          // Nothing of the title left: its payload goes too.
          writes.yield(.deleteAll(itemID: id))
          state.persistedSnapshotIDs.remove(id)
        } else {
          writes.yield(.delete(keys: removed.map(\.key)))
        }
        changed = true
      }
      for value in remote {
        guard value.updatedAt > state.importFloor,
              value.updatedAt > (state.cleared[value.itemID] ?? .distantPast),
              value.updatedAt > (state.records[value.key]?.updatedAt ?? .distantPast) else { continue }
        state.records[value.key] = value
        writes.yield(.record(value))
        changed = true
      }
      guard changed || tombstonesChanged else { return nil }
      return tombstonesChanged ? state.cleared : [:]
    }
    guard let tombstones else { return false }
    if !tombstones.isEmpty { saveTombstones(tombstones) }
    if Thread.isMainThread {
      notify()
      notifyRecords()
    } else {
      // An observer with `queue: .main` holds the poster until the main thread is free, and
      // the main thread may be waiting for this very queue (`CloudKeyValueStore.flush`).
      DispatchQueue.main.async { [self] in
        notify()
        notifyRecords()
      }
    }
    return true
  }

  private static func loadTombstones(from defaults: UserDefaults?) -> [Int: Date] {
    guard let stored = defaults?.dictionary(forKey: clearedKey) as? [String: Double] else { return [:] }
    let oldest = Date().addingTimeInterval(-tombstoneLifetime)
    return stored.reduce(into: [:]) { result, pair in
      let date = Date(timeIntervalSince1970: pair.value)
      if let id = Int(pair.key), date > oldest { result[id] = date }
    }
  }

  /// Two threads may save at once (a card's removal, iCloud's), and the older list may land
  /// last: written again until what was written is what is held. No lock around the write:
  /// it runs observers.
  private func saveTombstones(_ tombstones: [Int: Date]) {
    var written = tombstones
    while true {
      writeTombstones(written)
      let current = state.withLock { $0.cleared }
      guard current != written else { return }
      written = current
    }
  }

  private func writeTombstones(_ tombstones: [Int: Date]) {
    guard let tombstoneDefaults else { return }
    let oldest = Date().addingTimeInterval(-Self.tombstoneLifetime)
    let stored = tombstones.reduce(into: [String: Double]()) { result, pair in
      if pair.value > oldest { result[String(pair.key)] = pair.value.timeIntervalSince1970 }
    }
    tombstoneDefaults.set(stored, forKey: Self.clearedKey)
  }

  /// Returns once every write queued before it is on disk. Tests only.
  func flush() async {
    await withCheckedContinuation { writes.yield(.flush($0)) }
  }

  // MARK: - Writing

  /// Returns false when there is no payload to draw a card from — the same rule as before.
  /// The resume point is kept either way: its date and position order Continue Watching
  /// (`lastPlayedByItemID`), and dropping it lost a title's place on the row.
  /// What one write did: the record it replaced, the one it wrote, and whether the title
  /// had a payload to draw a card with.
  struct Written: Sendable {
    let previous: WatchRecordValue?
    let value: WatchRecordValue
    let hasSnapshot: Bool
  }

  /// `replacing`: write only while the record for the video is still this one, checked
  /// under the same lock as the write (`revertFinished`). Returns `nil` when it was not.
  @discardableResult
  private func write(mediaId: Int, position: Double, duration: Double, season: Int?, episode: Int?,
                     replacing expected: WatchRecordValue?? = .none) -> Written? {
    let outcome = state.withLock { state -> (Written, Bool)? in
      let value = WatchRecordValue(itemID: mediaId,
                                   season: season,
                                   episode: episode,
                                   position: position,
                                   duration: duration,
                                   updatedAt: Date())
      let previous = state.records[value.key]
      if case .some(let wanted) = expected, previous != wanted { return nil }
      state.records[value.key] = value
      writes.yield(.record(value))
      guard let item = state.snapshots[mediaId] else {
        return (Written(previous: previous, value: value, hasSnapshot: false),
                state.loggedWithoutSnapshot.insert(mediaId).inserted)
      }
      if state.persistedSnapshotIDs.insert(mediaId).inserted {
        writes.yield(.snapshot(item))
      }
      return (Written(previous: previous, value: value, hasSnapshot: true), false)
    }
    guard let outcome else { return nil }
    let (written, firstWithoutSnapshot) = outcome
    notifyRecords()
    if firstWithoutSnapshot {
      Logger.app.info(
        "LocalWatchProgressStore: played \(mediaId, privacy: .public) without a cached payload; kept the date, no card"
      )
    }
    return written
  }

  // MARK: - Loading

  /// Synchronous on purpose: Home paints Continue Watching from this on its first frame.
  /// A throwaway context on this thread; the writer owns its own.
  private static func load(from container: ModelContainer) -> State {
    var state = State()
    let context = ModelContext(container)
    let decoder = JSONDecoder()
    var undecodable: [Int] = []
    do {
      for snapshot in try context.fetch(FetchDescriptor<TitleSnapshot>()) {
        do {
          let item = try decoder.decode(MediaItem.self, from: snapshot.payload)
          state.snapshots[snapshot.itemID] = item
          state.persistedSnapshotIDs.insert(snapshot.itemID)
        } catch {
          undecodable.append(snapshot.itemID)
        }
      }
      for record in try context.fetch(FetchDescriptor<WatchRecord>()) {
        let value = WatchRecordValue(itemID: record.itemID,
                                     season: record.season,
                                     episode: record.episode,
                                     position: record.position,
                                     duration: record.duration,
                                     updatedAt: record.updatedAt)
        state.records[value.key] = value
      }
      let titles = Set(state.records.values.map(\.itemID))
      let withoutPayload = titles.subtracting(state.snapshots.keys).count
      Logger.app.info(
        "LocalWatchProgressStore: loaded \(state.records.count, privacy: .public) resume points for \(titles.count, privacy: .public) titles, \(state.snapshots.count, privacy: .public) payloads, \(withoutPayload, privacy: .public) titles without one, undecodable payloads: \(undecodable, privacy: .public)"
      )
    } catch {
      Logger.app.error("LocalWatchProgressStore: load failed: \(error.localizedDescription)")
    }
    return state
  }

  /// The JSON file the store used before SwiftData, in `Documents/` (iOS/macOS only —
  /// tvOS could never write it). Imported once, then deleted.
  private static func importLegacyJSON(into state: inout State, writes: AsyncStream<Write>.Continuation) {
    guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    else { return }
    let url = documents.appendingPathComponent("local_watch_progress.json")
    guard let data = try? Data(contentsOf: url) else { return }
    defer { try? FileManager.default.removeItem(at: url) }
    guard let legacy = try? JSONDecoder().decode([LocalWatchEntry].self, from: data) else { return }

    for entry in legacy {
      let value = WatchRecordValue(itemID: entry.id,
                                   season: entry.season,
                                   episode: entry.episode,
                                   position: entry.position,
                                   duration: entry.duration,
                                   updatedAt: Date(timeIntervalSince1970: entry.updatedAt))
      if let existing = state.records[value.key], existing.updatedAt >= value.updatedAt { continue }
      state.records[value.key] = value
      state.snapshots[entry.id] = entry.item
      writes.yield(.record(value))
      state.persistedSnapshotIDs.insert(entry.id)
      writes.yield(.snapshot(entry.item))
    }
    Logger.app.info("LocalWatchProgressStore: imported \(legacy.count) legacy resume points")
  }

  private func notify() {
    NotificationCenter.default.post(name: .localWatchProgressDidChange, object: nil)
  }

  private func notifyRecords() {
    NotificationCenter.default.post(name: .localWatchRecordsDidChange, object: nil)
  }
}

// MARK: - iCloud

/// What was last sent, kept where the queue of `CloudKeyValueStore` reaches it.
private final class PushedPayload: Sendable {
  private let payload = Mutex<WatchProgressCloudSync.Payload?>(nil)
  func withLock<R: Sendable>(_ body: (inout sending WatchProgressCloudSync.Payload?) -> sending R) -> R { payload.withLock(body) }
}

/// **Local resume points on every device signed in to the same Apple Account.**
///
/// What kino.pub does not keep for us — plays from Lampac, soap4.me, Filmix, downloads
/// watched offline, a guest without an account — lived on one device only, and a new Mac
/// (Migration Assistant, 2026-12-15) came up with none of it. Each device now publishes its
/// newest resume points and its removals under its own key of the iCloud key-value store
/// (`watchProgress.v1.<device id>`, the pattern of `WatchStatsStore` and
/// `TrackPreferenceStore`) and merges everyone else's: newest wins per episode, a removal
/// beats anything older than it.
///
/// Positions only, no title payloads: those are tens of KB a series and the store is 1 MB
/// for everything. Settings › Синхронизация switches it with the rest (`iCloudSync.enabled`).
@MainActor
final class WatchProgressCloudSync {
  static let shared = WatchProgressCloudSync()

  nonisolated static let cloudKeyPrefix = "watchProgress.v1."
  /// ~90 bytes a point: 1 500 points ≈ 135 KB, under the per-device budget below (fewer
  /// are sent if not).
  nonisolated static let recordLimit = 1500
  nonisolated static let byteBudget = 160 * 1024
  /// The player writes every ~10 s; iCloud gets the newest state at most this often,
  /// and when the app leaves the foreground.
  static let pushDelay: Swift.Duration = .seconds(60)

  /// What one device sends. Arrays, not objects, keep each point small.
  struct Payload: Codable, Equatable, Sendable {
    /// `[itemID, season or -1, episode or -1, position, duration, updatedAt]`
    var points: [[Double]]
    /// Item id → when its points were removed.
    var cleared: [String: Double]

    init(records: [WatchRecordValue], cleared: [Int: Date]) {
      points = records.map {
        [Double($0.itemID), Double($0.season ?? -1), Double($0.episode ?? -1),
         // Exact: any rounding can move a point across the 85 % watched line.
         $0.position, $0.duration, $0.updatedAt.timeIntervalSince1970]
      }
      self.cleared = cleared.reduce(into: [:]) { $0[String($1.key)] = $1.value.timeIntervalSince1970 }
    }

    var records: [WatchRecordValue] {
      points.compactMap { point in
        guard point.count >= 6, point.allSatisfy(\.isFinite) else { return nil }
        return WatchRecordValue(itemID: Int(point[0]),
                                season: point[1] < 0 ? nil : Int(point[1]),
                                episode: point[2] < 0 ? nil : Int(point[2]),
                                position: point[3],
                                duration: point[4],
                                updatedAt: Date(timeIntervalSince1970: point[5]))
      }
    }

    var clearedDates: [Int: Date] {
      cleared.reduce(into: [:]) { result, pair in
        if let id = Int(pair.key) { result[id] = Date(timeIntervalSince1970: pair.value) }
      }
    }
  }

  private var store: LocalWatchProgressStore?
  private let cloud: CloudKeyValueStore
  private var reader: CloudKeyValueStore.Reader?
  private let defaults: UserDefaults
  private var pushTask: Task<Void, Never>?
  private let lastPushed = PushedPayload()
  private var observers: [NSObjectProtocol] = []

  init(cloud: CloudKeyValueStore = .shared, defaults: UserDefaults = .standard) {
    self.cloud = cloud
    self.defaults = defaults
  }

  private var isEnabled: Bool { CloudDevice.isSyncEnabled(in: defaults) }
  private var deviceID: String { CloudDevice.id(in: defaults) }

  /// Once, at launch, with the app's store.
  func start(store: LocalWatchProgressStore) {
    // Unit tests own the shared store; nothing of theirs goes to the viewer's iCloud.
    guard self.store == nil,
          ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
    self.store = store
    let center = NotificationCenter.default
    // No `queue:`: a post from the player's writer must never wait for the main thread.
    let defaults = CloudDefaults(defaults)
    // Merged where it is read: the store takes any thread.
    reader = cloud.reader(.prefix(Self.cloudKeyPrefix), isOn: { CloudDevice.isSyncEnabled(in: defaults.value) },
                          decode: { Self.merge($0, into: store) }, deliver: { _ in })
    observers.append(center.addObserver(forName: .localWatchRecordsDidChange, object: nil,
                                        queue: nil) { [weak self] _ in
      Task { @MainActor in self?.schedulePush() }
    })
    observers.append(center.addObserver(forName: .localWatchEpisodeFinished, object: nil,
                                        queue: nil) { [weak self] _ in
      Task { @MainActor in self?.pushNow() }
    })
#if canImport(UIKit)
    let leaving = UIApplication.didEnterBackgroundNotification
    let returning = UIApplication.willEnterForegroundNotification
#elseif canImport(AppKit)
    let leaving = NSApplication.willResignActiveNotification
    let returning = NSApplication.didBecomeActiveNotification
#endif
    observers.append(center.addObserver(forName: leaving, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.pushNow()
#if canImport(UIKit)
        // Suspended a moment later.
        self?.cloud.flush()
#endif
      }
    })
    // Back in front: what the other devices watched meanwhile, before a title is opened.
    observers.append(center.addObserver(forName: returning, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshFromCloud() }
    })
    guard isEnabled else { return }
    // Asks iCloud for what changed while the app was closed; the notification brings it.
    cloud.synchronize()
    pull()
    schedulePush()
  }

  /// The switch in Settings › Синхронизация.
  func setEnabled(_ enabled: Bool) {
    guard enabled, store != nil else {
      pushTask?.cancel()
      return
    }
    pull()
    pushNow()
  }

  private func refreshFromCloud() {
    guard isEnabled, store != nil else { return }
    cloud.synchronize()
    pull()
  }

  func pull() { reader?.read() }

  /// Every device's payload, merged into this device's store. This device's own too: an
  /// Apple TV whose `Caches/` the system emptied gets its points back from it.
  nonisolated private static func merge(_ values: [String: Any], into store: LocalWatchProgressStore) {
    var records: [WatchRecordValue] = []
    var cleared: [Int: Date] = [:]
    for value in values.values {
      guard let data = value as? Data, let payload = try? JSONDecoder().decode(Payload.self, from: data) else { continue }
      records += payload.records
      cleared.merge(payload.clearedDates) { max($0, $1) }
    }
    guard !records.isEmpty || !cleared.isEmpty else { return }
    if store.mergeFromCloud(records: records, cleared: cleared) {
      Logger.app.info("WatchProgressCloudSync: merged \(records.count, privacy: .public) points from other devices")
    }
  }

  private func schedulePush() {
    guard isEnabled, pushTask == nil else { return }
    pushTask = Task { [weak self] in
      try? await Task.sleep(for: Self.pushDelay)
      guard !Task.isCancelled else { return }
      self?.pushNow()
    }
  }

  func pushNow() {
    pushTask?.cancel()
    pushTask = nil
    guard isEnabled, let store else { return }
    let key = Self.cloudKeyPrefix + deviceID
    let defaults = CloudDefaults(defaults)
    cloud.perform { [lastPushed] cloud in
      // Turned off while this waited its turn.
      guard CloudDevice.isSyncEnabled(in: defaults.value) else { return }
      var limit = Self.recordLimit
      while limit > 0 {
        let export = store.cloudExport(limit: limit)
        let payload = Payload(records: export.records, cleared: export.cleared)
        guard payload != lastPushed.withLock({ $0 }) else { return }
        guard let data = try? JSONEncoder().encode(payload) else { return }
        if data.count <= Self.byteBudget {
          cloud.set(data, forKey: key)
          // Over the shared quota the store refuses the value: not remembered, so the
          // next change tries again.
          let kept = cloud.object(forKey: key) as? Data == data
          lastPushed.withLock { $0 = kept ? payload : nil }
          return
        }
        limit /= 2
      }
    }
  }
}
