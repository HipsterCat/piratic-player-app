//
//  DownloadsLibrary.swift
//  Piratic
//
//  What the Downloads page lists, as data: every download, finished or in flight, as
//  one entry; the page's options (group by series, hide watched, sort); and the series
//  groups and seasons built from them. Kept free of views so the rules can be tested.
//

import Foundation
import KinoPubBackend
import PiraticMedia

/// One download on the page, finished or on its way.
struct DownloadEntry: Identifiable {
  enum State {
    /// In flight; the row reads its live progress from the center by this id.
    case active(activityID: String)
    case done(DownloadedTitle)
  }

  let id: String
  let meta: DownloadMeta
  /// When it finished; now for one still downloading, so it leads «Сначала новые».
  let date: Date
  let state: State

  var isEpisode: Bool { meta.metadata.season != nil || meta.episode?.isEmpty == false }
  var season: Int? { meta.metadata.season }
  var episode: Int? { meta.metadata.video }

  var isActive: Bool {
    if case .active = state { return true }
    return false
  }

  var downloadedTitle: DownloadedTitle? {
    if case .done(let title) = state { return title }
    return nil
  }
}

/// The Downloads menu's two orders (Podcasts has the same pair).
enum DownloadsSort: String, CaseIterable, Hashable {
  case downloadDate
  case releaseDate

  var titleKey: String {
    switch self {
    case .downloadDate: "Downloads_SortDownloadDate"
    case .releaseDate: "Downloads_SortReleaseDate"
    }
  }

  var descendingTitleKey: String { "Sort_LatestFirst" }
  var ascendingTitleKey: String { "Sort_EarliestFirst" }
  var prefersDescending: Bool { true }
}

/// The page's options, kept per device.
enum DownloadsOptions {
  static let groupKey = "downloads.groupBySeries"
  static let hideWatchedKey = "downloads.hideWatched"
  static let sortKey = "downloads.sort"
  static let descendingKey = "downloads.sortDescending"
  static let coverStyleKey = "downloads.coverStyle"
}

/// A series (all its downloaded episodes) or a film, as one cell of the grouped grid.
struct DownloadGroup: Identifiable {
  let id: Int
  let title: String
  let entries: [DownloadEntry]

  var isSeries: Bool { entries.contains(where: \.isEpisode) }
  var latestDate: Date { entries.map(\.date).max() ?? .distantPast }
  var year: Int { entries.compactMap(\.meta.year).max() ?? 0 }
  var isDownloading: Bool { entries.contains(where: \.isActive) }
  var poster: String? {
    entries.lazy.compactMap { $0.meta.posterUrl }.first { !$0.isEmpty }
  }
}

/// A season of one series on its page.
struct DownloadSeasonSection: Identifiable {
  let season: Int
  let entries: [DownloadEntry]
  var id: Int { season }
}

enum DownloadsLibrary {

  /// Every download, in flight first by its own order, then the finished ones.
  @MainActor
  static func entries(activities: [DownloadActivity], downloaded: [DownloadedTitle], now: Date = Date()) -> [DownloadEntry] {
    let active = activities.map {
      DownloadEntry(id: "a:" + $0.id, meta: $0.meta, date: now, state: .active(activityID: $0.id))
    }
    // A download that just finished can be in both lists for a beat: the finished one wins.
    let doneKeys = Set(downloaded.map { key($0.meta) })
    let done = downloaded.map {
      DownloadEntry(id: "d:" + $0.id, meta: $0.meta, date: $0.date, state: .done($0))
    }
    return active.filter { !doneKeys.contains(key($0.meta)) } + done
  }

  /// Leaves out finished downloads already watched; one in flight always stays.
  static func visible(_ entries: [DownloadEntry], hidingWatched: Bool, watched: Set<String>) -> [DownloadEntry] {
    guard hidingWatched else { return entries }
    return entries.filter { $0.isActive || !watched.contains(key($0.meta)) }
  }

  /// The flat list: newest download (or newest release) first, or the other way.
  static func sorted(_ entries: [DownloadEntry], by sort: DownloadsSort, descending: Bool) -> [DownloadEntry] {
    entries.sorted { lhs, rhs in
      switch sort {
      // Strict both ways: a negated `<` is true for equal keys, which breaks the
      // sort's contract.
      case .downloadDate:
        if lhs.date == rhs.date { return releaseOrder(lhs, rhs) }
        return descending ? lhs.date > rhs.date : lhs.date < rhs.date
      case .releaseDate:
        if releaseKey(lhs) == releaseKey(rhs) { return lhs.date > rhs.date }
        return descending ? releaseOrder(rhs, lhs) : releaseOrder(lhs, rhs)
      }
    }
  }

  /// One cell per series or film, ordered by its newest download or its year.
  static func groups(_ entries: [DownloadEntry], by sort: DownloadsSort, descending: Bool) -> [DownloadGroup] {
    var order: [Int] = []
    var byID: [Int: [DownloadEntry]] = [:]
    for entry in entries {
      if byID[entry.meta.id] == nil { order.append(entry.meta.id) }
      byID[entry.meta.id, default: []].append(entry)
    }
    let groups = order.compactMap { id -> DownloadGroup? in
      guard let entries = byID[id], let first = entries.first else { return nil }
      return DownloadGroup(id: id, title: first.meta.localizedTitle, entries: entries)
    }
    return groups.sorted { lhs, rhs in
      switch sort {
      case .downloadDate:
        if lhs.latestDate == rhs.latestDate {
          return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        return descending ? lhs.latestDate > rhs.latestDate : lhs.latestDate < rhs.latestDate
      case .releaseDate:
        if lhs.year == rhs.year {
          return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        return descending ? lhs.year > rhs.year : lhs.year < rhs.year
      }
    }
  }

  /// A series' page: seasons in order, episodes in order inside each.
  static func seasons(of entries: [DownloadEntry]) -> [DownloadSeasonSection] {
    let bySeason = Dictionary(grouping: entries) { $0.season ?? 0 }
    return bySeason.keys.sorted().map { season in
      DownloadSeasonSection(
        season: season,
        entries: (bySeason[season] ?? []).sorted { ($0.episode ?? 0) < ($1.episode ?? 0) })
    }
  }

  /// One playable, whichever list it is in.
  static func key(_ meta: DownloadMeta) -> String {
    "\(meta.id)|\(meta.metadata.season.map(String.init) ?? "-")|\(meta.metadata.video.map(String.init) ?? "-")"
  }

  // MARK: - Release order

  /// Year, then season, then episode: the order things came out in, as far as a
  /// download knows it.
  private static func releaseKey(_ entry: DownloadEntry) -> [Int] {
    [entry.meta.year ?? 0, entry.season ?? 0, entry.episode ?? 0]
  }

  private static func releaseOrder(_ lhs: DownloadEntry, _ rhs: DownloadEntry) -> Bool {
    releaseKey(lhs).lexicographicallyPrecedes(releaseKey(rhs))
  }
}

/// Whether a download has been watched — on this device (local progress, the optimistic
/// mark) or by the account (the title's last known payload). For «Скрыть просмотренные»
/// and «Удаление старых загрузок».
@MainActor
enum DownloadWatched {
  static func localMark(id: Int, season: Int?, video: Int?, context: AppContext) -> Bool? {
    let ref = MediaRef(itemID: id, season: season, number: video)
    if let mark = context.libraryState.watched(ref) { return mark }
    // Finished records are absent from the resume-only entry lookup.
    return context.localProgressStore.savedWatch(forId: id, season: season, episode: video)?.isFinished == true ? true : nil
  }

  /// What a row's still shows of the viewing: the bar of a place mid-way, else the tick of
  /// a watched one — the episode cards' rule (`MediaCard(episode:)`): a place wins over
  /// the watched mark, so a watched episode played again shows where it stopped.
  struct State: Equatable {
    var progress: Double?
    var isWatched: Bool
  }

  /// The row's viewing from what `viewing(of:)` worked out for the page.
  static func state(of meta: DownloadMeta, in viewing: Viewing) -> State {
#if DEBUG
    if let fixture = DownloadsFixture.watchState(of: meta) { return fixture }
#endif
    let key = DownloadsLibrary.key(meta)
    let progress = viewing.progress[key]
    return State(progress: progress, isWatched: progress == nil && viewing.watched.contains(key))
  }

  /// Watched downloads and the places mid-way, by `DownloadsLibrary.key`.
  struct Viewing: Equatable {
    var watched: Set<String> = []
    var progress: [String: Double] = [:]
  }

  static func keys(of metas: [DownloadMeta], context: AppContext = .shared) -> Set<String> {
    viewing(of: metas, context: context).watched
  }

  /// This device's resume point first, else the account's from the title's last known
  /// payload — the bar the title page's episode card shows (Sasha, 2026-12-13: «не видно
  /// что серия просмотрена уже в загрузках как в странице сериала»).
  static func viewing(of metas: [DownloadMeta], context: AppContext = .shared,
                      fresh: [Int: MediaItem] = [:]) -> Viewing {
    var snapshots: [Int: MediaItem?] = [:]
    var result = Viewing()
    func snapshot(_ id: Int) -> MediaItem? {
      if let item = fresh[id] { return item }
      if snapshots[id] == nil {
        snapshots[id] = .some(context.localProgressStore.snapshot(for: id))
      }
      return snapshots[id] ?? nil
    }
    for meta in metas {
      let key = DownloadsLibrary.key(meta)
      let season = meta.metadata.season
      let video = meta.metadata.video
      let item = snapshot(meta.id)
      let episode = season.flatMap { season in
        item?.seasons?.first(where: { $0.number == season })?.episodes.first(where: { $0.number == video })
      }
      let film = season == nil ? (item?.videos?.first(where: { $0.number == video }) ?? item?.videos?.first) : nil
      let local = context.localProgressStore.savedWatch(forId: meta.id, season: season, episode: video)
      if let place = local?.resumeFraction ?? episode?.watchProgress.resumeFraction ?? film?.watchProgress.resumeFraction {
        result.progress[key] = place
      }
      if let mark = localMark(id: meta.id, season: season, video: video, context: context) {
        if mark { result.watched.insert(key) }
        continue
      }
      if episode?.isWatched == true || film?.isWatched == true { result.watched.insert(key) }
    }
    return result
  }

  /// The titles' payloads as the account has them now, as the title page asks for them
  /// (shared requests, no links): the device's last snapshot can predate a play on
  /// another device. Offline, none — the snapshot stands.
  static func freshItems(for metas: [DownloadMeta], context: AppContext = .shared) async -> [Int: MediaItem] {
    var items: [Int: MediaItem] = [:]
    var seen = Set<Int>()
    // One after another: a handful of titles, each answered from the shared cache once
    // the title page or Home has asked.
    for id in metas.map(\.id) where seen.insert(id).inserted && seen.count <= 24 {
      guard !Task.isCancelled else { break }
      if let item = try? await context.contentService.fetchDetails(for: String(id), excludeLinks: true).item {
        items[id] = item
      }
    }
    return items
  }
}

/// «6 серий».
func episodeCount(_ count: Int) -> String {
  String.localizedStringWithFormat("NewEpisodesCount".localized, count)
}
