//
//  LocalFollowStore.swift
//  Piratic
//
//  Following a series without any account (Sasha, 2026-12-18: «подписаться без входа че
//  нельзя брат? на сериал.. вдруг хочу получать инфу»). A TMDB series' page and card —
//  every series a guest sees, and the ones kino.pub lacks — follow into a list kept on the
//  device and carried to the viewer's other devices by the iCloud key-value store, the way
//  the local «Закладки» are (`LocalBookmarkStore`). An Apple TV follows, the iPhone tells.
//
//  What came out is TMDB's word (`last_episode_to_air`, the season's air days), asked
//  through the worker now and then (`LocalFollowCheck`): a series that moved past what this
//  device saw last gets the same notification a kino.pub series does, without Watch and
//  Download (nothing of kino.pub's to play), and opens the title page.
//

import Foundation
import KinoPubBackend
import OSLog
import PiraticMetadata
import PiraticUI
import Synchronization

/// One followed series. `title`, `year` and `posterURL` are as it was followed: what a device
/// shows before it has the title's record (`SavedTitles`).
struct LocalFollow: Codable, Equatable, Identifiable, Sendable {
  /// The series' stand-in item id (`ExternalTitle.itemID`, always a series).
  var itemID: Int
  var title: String
  var year: Int?
  var posterURL: String?
  /// When it was followed, or — once `removed` — unfollowed.
  var changedAt: Date
  var removed = false

  var id: Int { itemID }

  init(itemID: Int, title: String, year: Int?, posterURL: String?,
       changedAt: Date = Date(), removed: Bool = false) {
    self.itemID = itemID
    self.title = title
    self.year = year
    self.posterURL = posterURL
    self.changedAt = changedAt
    self.removed = removed
  }

  /// From a TMDB series' card. A film, or a kino.pub id, has none.
  init?(card: MediaCard) {
    guard let external = ExternalTitle(itemID: card.itemID), external.isSeries else { return nil }
    self.init(itemID: card.itemID, title: card.title,
              year: card.releaseDate.map { Calendar.current.component(.year, from: $0) },
              posterURL: card.posterURL.isEmpty ? nil : card.posterURL)
  }

  /// From a TMDB series' detail page.
  init?(item: MediaItem) {
    guard let external = ExternalTitle(itemID: item.id), external.isSeries else { return nil }
    self.init(itemID: item.id, title: item.localizedTitle, year: item.year > 0 ? item.year : nil,
              posterURL: item.posters.medium.isEmpty ? nil : item.posters.medium)
  }

  var external: ExternalTitle? { ExternalTitle(itemID: itemID) }

  /// The poster the guest rows paint for it: the worker's route by TMDB id (Russian first,
  /// the pick from Change Images), as `LocalBookmark.posterRoute`; the kept URL without one.
  func posterRoute(images: TitleImageRoute) -> String? {
    guard let external,
          let route = images.url(.poster, tmdb: external.tmdbKey, width: PersonFilmography.posterPixelWidth)
    else { return posterURL }
    return route.absoluteString
  }
}

@MainActor
final class LocalFollowStore: ObservableObject {

  static let shared = LocalFollowStore()

  /// Every series ever touched here, unfollowed ones as tombstones.
  @Published private(set) var records: [Int: LocalFollow] = [:] {
    didSet { Self.followed.withLock { $0 = Set(records.values.filter { !$0.removed }.map(\.itemID)) } }
  }

  /// The followed ids, readable off the main actor (`ViewerStateReader`).
  private nonisolated static let followed = Mutex<Set<Int>>([])

  /// Whether the series is followed here — from any thread.
  nonisolated static func isFollowed(_ itemID: Int) -> Bool {
    followed.withLock { $0.contains(itemID) }
  }

  /// The list, newest first.
  var follows: [LocalFollow] {
    records.values.filter { !$0.removed }.sorted { $0.changedAt > $1.changedAt }.map(named)
  }

  /// As the title's one record calls it (`SavedTitles`); as it was saved until there is one.
  private func named(_ entry: LocalFollow) -> LocalFollow {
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

  private let facts: @MainActor (Int) -> TitleFacts?
  private let defaults: UserDefaults
  private let cloudStore: CloudKeyValueStore?
  private var syncEnabled: Bool
  private var cloud: CloudKeyValueStore? { syncEnabled ? cloudStore : nil }
  static let storageKey = "localFollows.v1"
  private var cloudReader: CloudKeyValueStore.Reader?

  init(defaults: UserDefaults = .standard, cloud: CloudKeyValueStore? = .shared,
       facts: @escaping @MainActor (Int) -> TitleFacts? = { SavedTitles.facts(for: $0) }) {
    self.facts = facts
    self.defaults = defaults
    self.cloudStore = cloud
    self.syncEnabled = CloudDevice.isSyncEnabled(in: defaults)
    let decoded = Self.decode(defaults.data(forKey: Self.storageKey))
    records = decoded
    Self.followed.withLock { $0 = Set(decoded.values.filter { !$0.removed }.map(\.itemID)) }
    guard let cloud else { return }
    let key = Self.storageKey
    cloudReader = cloud.reader(.key(key), isOn: { true }, decode: { Self.decode($0[key] as? Data) },
                               deliver: { [weak self] in self?.merge($0) })
    if syncEnabled { cloudReader?.read() }
  }

  /// The Settings switch (`SettingsCloudSync.setEnabled`).
  func setCloudSyncEnabled(_ enabled: Bool) {
    guard enabled != syncEnabled else { return }
    syncEnabled = enabled
    if enabled { cloudReader?.read() }
  }

  func contains(_ itemID: Int) -> Bool {
    records[itemID].map { !$0.removed } ?? false
  }

  /// Followed if it was not, unfollowed if it was. Returns whether it is followed now.
  @discardableResult
  func toggle(_ entry: LocalFollow) -> Bool {
    if contains(entry.itemID) {
      remove(entry.itemID)
      return false
    }
    add(entry)
    Task { await LocalFollowCheck.seed(entry) }
    return true
  }

  /// Follows the series; one already followed keeps its date. What came out before this
  /// is not news: the next check only sets where the series stands.
  func add(_ entry: LocalFollow) { add([entry]) }

  /// Several at once, the first the newest: one write, and no request for each.
  func add(_ entries: [LocalFollow], now: Date = Date()) {
    var next = records
    var added: [Int] = []
    for entry in entries where ExternalTitle(itemID: entry.itemID)?.isSeries == true {
      guard next[entry.itemID].map(\.removed) ?? true else { continue }
      var entry = entry
      entry.changedAt = now.addingTimeInterval(-0.001 * Double(added.count))
      entry.removed = false
      next[entry.itemID] = entry
      added.append(entry.itemID)
    }
    guard !added.isEmpty else { return }
    records = next
    persist()
    added.forEach(announce)
  }

  func remove(_ itemID: Int) {
    guard var record = records[itemID], !record.removed else { return }
    record.removed = true
    record.changedAt = Date()
    records[itemID] = record
    persist()
    announce(itemID)
  }

  /// Open pages and card menus follow a change made elsewhere (another device too).
  private func announce(_ itemID: Int) {
    NotificationCenter.default.post(name: .localFollowDidChange, object: nil,
                                    userInfo: [Self.itemIDKey: itemID, Self.isFollowedKey: contains(itemID)])
  }

  static let itemIDKey = "itemID"
  static let isFollowedKey = "isFollowed"

  // MARK: - Storage

  /// The newer change per series wins.
  static func merged(_ mine: [Int: LocalFollow], _ theirs: [Int: LocalFollow]) -> [Int: LocalFollow] {
    mine.merging(theirs) { a, b in a.changedAt >= b.changedAt ? a : b }
  }

  /// `theirs` was read a moment ago: what the viewer changed here since is in `records` and
  /// goes out with the rest.
  private func merge(_ theirs: [Int: LocalFollow]) {
    guard let cloud else { return }
    let next = Self.merged(records, theirs)
    if next != records {
      let before = records
      records = next
      defaults.set(Self.encode(records), forKey: Self.storageKey)
      for (itemID, record) in next where (before[itemID].map { !$0.removed } ?? false) != !record.removed {
        announce(itemID)
        // Followed on another device: this one learns where the series stands first.
        if !record.removed { Task { await LocalFollowCheck.seed(record) } }
      }
    }
    if next != theirs { cloud.set(Self.encode(next), forKey: Self.storageKey) }
  }

  private func persist() {
    let data = Self.encode(records)
    defaults.set(data, forKey: Self.storageKey)
    cloud?.set(data, forKey: Self.storageKey)
  }

  nonisolated private static func decode(_ data: Data?) -> [Int: LocalFollow] {
    guard let data, let list = try? JSONDecoder().decode([LocalFollow].self, from: data) else { return [:] }
    return Dictionary(list.map { ($0.itemID, $0) }, uniquingKeysWith: { a, b in a.changedAt >= b.changedAt ? a : b })
  }

  private static func encode(_ records: [Int: LocalFollow]) -> Data? {
    try? JSONEncoder().encode(records.values.sorted { $0.itemID < $1.itemID })
  }
}

extension Notification.Name {
  /// A series followed or unfollowed in `LocalFollowStore`.
  static let localFollowDidChange = Notification.Name("piratic.localFollowDidChange")
}

// MARK: - New episodes

/// Where each followed series stood the last time this device looked (TMDB's last aired
/// episode), and the look itself: on launch, on coming back to the app (two hours apart at
/// least) and in the background refresh. Kept on the device, not in iCloud: each device
/// that tells about new episodes needs its own baseline, as kino.pub's totals are.
@MainActor
enum LocalFollowCheck {
  /// The least time between two looks while the app is in use.
  static let interval: TimeInterval = 2 * 60 * 60
  private static let lastRunKey = "localFollows.check.lastRun"
  private static let baselineKey = "localFollows.lastAired"
  private static var running = false
#if DEBUG
  /// `-PIRATICSimulateNewEpisode YES`: each followed series' last aired episode counts as
  /// new on the first look of the launch, and that look skips `interval` — for seeing the
  /// notification without waiting for a real episode (as kino.pub follows have it).
  private static var simulate: Bool { UserDefaults.standard.bool(forKey: "PIRATICSimulateNewEpisode") }
  private static var simulated: Set<Int> = []
#endif

  /// Series id → [season, episode] of the last episode seen out.
  private static var baselines: [Int: [Int]] {
    get {
      let stored = UserDefaults.standard.dictionary(forKey: baselineKey) as? [String: [Int]] ?? [:]
      return Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in
        Int(key).map { ($0, value) }
      })
    }
    set {
      UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: newValue.map { (String($0.key), $0.value) }),
                                forKey: baselineKey)
    }
  }

  /// Looks at every followed series — not more often than `interval` unless `force`.
  static func run(force: Bool = false) async {
    let follows = LocalFollowStore.shared.follows
    guard !follows.isEmpty, !running else { return }
    let defaults = UserDefaults.standard
    var force = force
#if DEBUG
    if simulate { force = true }
#endif
    if !force, let last = defaults.object(forKey: lastRunKey) as? Date,
       Date().timeIntervalSince(last) < interval { return }
    running = true
    defer { running = false }
    await SubscriptionCalendar.shared.prepare(client: AppContext.shared.metadataService.catalogTitles)
    defaults.set(Date(), forKey: lastRunKey)
    var grown = 0
    for follow in follows {
      if await check(follow) { grown += 1 }
    }
    Logger.app.info("[NEW EPISODES] local follows: \(follows.count) series, \(grown) grew")
  }

  /// A series just followed: where it stands now, so its next episode is the first news.
  static func seed(_ follow: LocalFollow) async {
    guard baselines[follow.itemID] == nil, let aired = await latest(follow)?.metadata.lastEpisode else { return }
    baselines[follow.itemID] = [aired.seasonNumber, aired.episodeNumber]
  }

  /// Compares TMDB's last aired episode with the baseline; tells about what is beyond it.
  /// Returns whether the series grew.
  private static func check(_ follow: LocalFollow) async -> Bool {
    guard let latest = await latest(follow) else { return false }
    let aired = latest.episode
    guard var before = baselines[follow.itemID], before.count == 2 else {
      let last = latest.metadata.lastEpisode
      baselines[follow.itemID] = [last?.seasonNumber ?? 0, last?.episodeNumber ?? 0]
      return false
    }
#if DEBUG
    if simulate, aired.episodeNumber > 1, simulated.insert(follow.itemID).inserted {
      before = [aired.seasonNumber, aired.episodeNumber - 1]
    }
#endif
    guard (aired.seasonNumber, aired.episodeNumber) > (before[0], before[1]) else { return false }
    guard NewEpisodesNotifier.isEnabled,
          await NotificationPermission.shared.allowsDelivery() else {
      if let last = latest.metadata.lastEpisode {
        baselines[follow.itemID] = [last.seasonNumber, last.episodeNumber]
      }
      return false
    }
    guard let confirmed = await NewEpisodesNotifier.shared.announceLocal(
      follow, after: (before[0], before[1]), through: aired, metadata: latest.metadata
    ) else { return false }
    baselines[follow.itemID] = [confirmed.seasonNumber, confirmed.episodeNumber]
    return true
  }

  /// The TVmaze instant can confirm TMDB's next episode before TMDB moves its last
  /// episode forward. A date alone is never enough to promote the next episode.
  private static func latest(_ follow: LocalFollow) async -> (episode: EpisodeRef, metadata: TitleMetadata)? {
    guard let identity = identity(of: follow) else { return nil }
    let meta = await AppContext.shared.metadataService
      .metadata(for: identity, only: [.tmdb], excluding: [], base: nil)
    guard meta.tmdbId != nil else { return nil }
    if let next = meta.nextEpisode {
      let calendar = SubscriptionCalendar.shared.answer(for: follow.itemID)
      let known = calendar?.episodes.first {
        $0.season == next.seasonNumber && $0.episode == next.episodeNumber
      }
      if let stamp = known?.airStamp, let date = try? Date(stamp, strategy: .iso8601), date <= Date() {
        return (EpisodeRef(seasonNumber: next.seasonNumber, episodeNumber: next.episodeNumber,
                           name: next.name, airDate: date, hasAirTime: true), meta)
      }
    }
    return (meta.lastEpisode ?? EpisodeRef(seasonNumber: 0, episodeNumber: 0), meta)
  }

  static func identity(of follow: LocalFollow) -> MediaIdentity? {
    guard let external = follow.external else { return nil }
    return MediaIdentity(kinopubId: follow.itemID, imdb: nil, kinopoisk: nil,
                         title: follow.title, originalTitle: "", year: follow.year ?? 0,
                         isSeries: true, linkedTMDB: external.tmdbKey)
  }
}
