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
import PiraticKit
import PiraticMedia
import PiraticUI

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

  var isEpisode: Bool { meta.isEpisode }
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

/// How the page draws its downloads (Sasha, 2026-12-17: «всегда группировать по
/// сериалу… просто сделать типом вида: список или сетка»). Both group by series: the
/// grid nests a series behind its cover, the list heads each series' episodes with its
/// name.
enum DownloadsLayout: String, CaseIterable, Identifiable {
  case grid
  case list

  var id: String { rawValue }

  var titleKey: String {
    switch self {
    case .grid: "Collections_LayoutCards"
    case .list: "List"
    }
  }

  var systemImage: String {
    switch self {
    case .grid: "square.grid.2x2"
    case .list: "list.bullet"
    }
  }
}

/// The page's options, kept per device.
enum DownloadsOptions {
  /// `true` = the grid (`DownloadsLayout`); the key of the old «Группировать по сериалу»,
  /// so whichever look the page had stays.
  static let groupKey = "downloads.groupBySeries"
  static let hideWatchedKey = "downloads.hideWatched"
  /// A new key with Release Date its default (Sasha, 2026-12-17: «по умолчанию дата
  /// загрузки а надо дату выхода»); the old `downloads.sort` held Download Date.
  static let sortKey = "downloads.sortOrder"
  static let descendingKey = "downloads.sortOrderDescending"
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

/// One block of the list: a series, or the films that stand next to each other.
struct DownloadListBlock: Identifiable {
  let id: String
  let title: String
  let isSeries: Bool
  var entries: [DownloadEntry]
}

/// What is in flight of one title, for the Mac's list of downloads in progress.
struct DownloadActivityGroup: Identifiable {
  let id: Int
  let title: String
  /// Season, then episode, ascending, whatever state each is in.
  let activities: [DownloadActivity]

  /// The series' name stands over its episodes. A film, or one episode alone, is a row that
  /// says its own title.
  var hasHeading: Bool { activities.count > 1 && activities.allSatisfy(\.meta.isEpisode) }
  /// The one season all of them are from: said in the heading, not in every row.
  var soleSeason: Int? {
    let seasons = Set(activities.map(\.meta.metadata.season))
    return seasons.count == 1 ? seasons.first ?? nil : nil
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

  /// «12 серий · 3 фильма» under the page's title: what the menu's number counts
  /// (`DownloadsBadge`), so the watched ones too while the page hides them, and no failed ones.
  @MainActor
  static func countText(activities: [DownloadActivity], downloaded: [DownloadedTitle]) -> String {
    let all = entries(activities: activities.filter { $0.phase != .failed }, downloaded: downloaded)
    let episodes = all.filter(\.isEpisode).count
    return TitleCountText.downloads(episodes: episodes, films: all.count - episodes)
  }

  /// Downloads in flight by title (Sasha, 2027-01-01: «почему не объединять»). `order`: the
  /// titles as they stand on screen, which keep their places while downloads start, pause
  /// and finish; a new one goes to the end.
  @MainActor
  static func activityGroups(_ activities: [DownloadActivity], keeping order: [Int] = []) -> [DownloadActivityGroup] {
    let byTitle = Dictionary(grouping: activities, by: \.meta.id)
    var seen = Set<Int>()
    return (order + activities.map(\.meta.id)).filter { seen.insert($0).inserted }.compactMap { id in
      guard let own = byTitle[id], let first = own.first else { return nil }
      let sorted = own.sorted {
        ($0.meta.metadata.season ?? 0, $0.meta.metadata.video ?? 0, $0.id)
          < ($1.meta.metadata.season ?? 0, $1.meta.metadata.video ?? 0, $1.id)
      }
      return DownloadActivityGroup(id: id, title: first.meta.recordedTitle, activities: sorted)
    }
  }

  /// Leaves out finished downloads already watched; one in flight always stays.
  static func visible(_ entries: [DownloadEntry], hidingWatched: Bool, watched: Set<String>) -> [DownloadEntry] {
    guard hidingWatched else { return entries }
    return entries.filter { $0.isActive || !watched.contains(key($0.meta)) }
  }

  /// One cell per series or film, ordered by its newest download or its year.
  @MainActor
  static func groups(_ entries: [DownloadEntry], by sort: DownloadsSort, descending: Bool) -> [DownloadGroup] {
    var order: [Int] = []
    var byID: [Int: [DownloadEntry]] = [:]
    for entry in entries {
      if byID[entry.meta.id] == nil { order.append(entry.meta.id) }
      byID[entry.meta.id, default: []].append(entry)
    }
    let groups = order.compactMap { id -> DownloadGroup? in
      guard let entries = byID[id], let first = entries.first else { return nil }
      // A series' episodes in the order they came out, whatever orders the series: the
      // 8th was listed before the 7th and played first (Sasha, 2026-12-17).
      return DownloadGroup(id: id, title: first.meta.recordedTitle, entries: inEpisodeOrder(entries))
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

  /// The groups as the list's blocks, in their order: a series on its own, films in a row
  /// together, so ten films are one block and not ten.
  static func blocks(_ groups: [DownloadGroup]) -> [DownloadListBlock] {
    var blocks: [DownloadListBlock] = []
    for group in groups {
      if !group.isSeries, let last = blocks.indices.last, !blocks[last].isSeries {
        blocks[last].entries += group.entries
      } else {
        blocks.append(DownloadListBlock(id: "title-\(group.id)", title: group.title,
                                        isSeries: group.isSeries, entries: group.entries))
      }
    }
    return blocks
  }

  /// Season, then episode, ascending; a tie (two copies) the newest download first.
  static func inEpisodeOrder(_ entries: [DownloadEntry]) -> [DownloadEntry] {
    entries.sorted { lhs, rhs in
      let left = [lhs.season ?? 0, lhs.episode ?? 0], right = [rhs.season ?? 0, rhs.episode ?? 0]
      if left == right { return lhs.date > rhs.date }
      return left.lexicographicallyPrecedes(right)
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

  /// What a card plays from the device when its title can't be asked for (a plane): the
  /// episode the card names, else the one the title would play next as last seen, else
  /// the first unwatched download in episode order, else the first. Nil with no download
  /// of the title (Sasha, 2026-12-17: a downloaded series' card said it couldn't load in
  /// airplane mode while «Загружено» played it).
  static func offlinePick(from metas: [DownloadMeta], itemID: Int,
                          season: Int?, video: Int?,
                          next: (season: Int?, video: Int?)?,
                          watched: Set<String>) -> DownloadMeta? {
    let own = metas.filter { $0.id == itemID }.sorted {
      [$0.metadata.season ?? 0, $0.metadata.video ?? 0]
        .lexicographicallyPrecedes([$1.metadata.season ?? 0, $1.metadata.video ?? 0])
    }
    func match(_ season: Int?, _ video: Int?) -> DownloadMeta? {
      guard let video else { return nil }
      return own.first { $0.metadata.season == season && $0.metadata.video == video }
    }
    if let named = match(season, video) { return named }
    if let next, let upcoming = match(next.season, next.video) { return upcoming }
    return own.first { !watched.contains(key($0)) } ?? own.first
  }

  /// One playable, whichever list it is in.
  static func key(_ meta: DownloadMeta) -> String {
    "\(meta.id)|\(meta.metadata.season.map(String.init) ?? "-")|\(meta.metadata.video.map(String.init) ?? "-")"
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
      let number = meta.metadata.video
      let item = snapshot(meta.id)
      let (episode, film) = video(of: meta, in: item)
      let local = context.localProgressStore.savedWatch(forId: meta.id, season: season, episode: number)
      if let place = local?.resumeFraction ?? episode?.watchProgress.resumeFraction ?? film?.watchProgress.resumeFraction {
        result.progress[key] = place
      }
      if let mark = localMark(id: meta.id, season: season, video: number, context: context) {
        if mark { result.watched.insert(key) }
        continue
      }
      if episode?.isWatched == true || film?.isWatched == true { result.watched.insert(key) }
    }
    return result
  }

  /// The download's episode or film in its title's payload.
  private static func video(of meta: DownloadMeta, in item: MediaItem?) -> (episode: Episode?, film: Video?) {
    let number = meta.metadata.video
    guard let season = meta.metadata.season else {
      return (nil, item?.videos?.first(where: { $0.number == number }) ?? item?.videos?.first)
    }
    return (item?.seasons?.first(where: { $0.number == season })?.episodes.first(where: { $0.number == number }), nil)
  }

  /// Where the player opens a download: the place its row shows. This device's own play head
  /// first, else the account's from the title's last known payload, which stands offline too,
  /// when the player cannot ask Кинопаб. Nil starts from the beginning.
  static func resumePosition(of meta: DownloadMeta, context: AppContext = .shared) -> TimeInterval? {
    let store = context.localProgressStore
    if let local = store.savedWatch(forId: meta.id, season: meta.metadata.season, episode: meta.metadata.video) {
      // Watched to the end or marked as new here: from the beginning.
      return local.isResumable ? local.position : nil
    }
    let (episode, film) = video(of: meta, in: accountItems[meta.id] ?? store.snapshot(for: meta.id))
    guard let watch = episode?.watchProgress ?? film?.watchProgress, watch.isResumable else { return nil }
    return watch.position
  }

  /// The payloads `freshItems` brought this session, for the player; signing out clears
  /// them. Not put into
  /// `LocalWatchProgressStore`: a payload there draws a Continue Watching card.
  static var accountItems: [Int: MediaItem] = [:]

  /// The titles' payloads as the account has them now, as the title page asks for them
  /// (shared requests, no links): the device's last snapshot can predate a play on
  /// another device. Offline, none — the snapshot stands.
  static func freshItems(for metas: [DownloadMeta], context: AppContext = .shared) async -> [Int: MediaItem] {
    var items: [Int: MediaItem] = [:]
    var seen = Set<Int>()
    // What our server calls them goes into their records with the payloads.
    await WorkerTitles.ask(metas.map(\.id), client: context.metadataService.catalogTitles)
    // One after another: a handful of titles, each answered from the shared cache once
    // the title page or Home has asked.
    for id in metas.map(\.id) where seen.insert(id).inserted && seen.count <= 24 {
      guard !Task.isCancelled else { break }
      if let item = try? await context.contentService.fetchDetails(for: String(id), excludeLinks: true).item {
        items[id] = item
        accountItems[id] = item
        context.contentStore.refreshRecord(with: item)
      }
    }
    return items
  }
}

/// «6 серий».
func episodeCount(_ count: Int, _ noun: EpisodeNoun) -> String {
  String.localizedStringWithFormat("NewEpisodesCount".localized(noun), count)
}

/// The pictures a download keeps on the device for a plane (`OfflineArtwork`): the
/// title's poster, wide cover, logo and backdrop, and each episode's still — what the
/// Downloads page, the title page and the player paint. Kept when the download is listed
/// (online), let go with the title's last download (Sasha, 2026-12-17: «превьюшки серий
/// не скачал и не сохранил даже в кеше»).
@MainActor
enum DownloadArtworkKeeper {
  /// Pictures already asked for this launch (kept, or the worker had none).
  private static var asked: Set<String> = []
  private static var queue: [URL] = []
  private static var worker: Task<Void, Never>?

  static func urls(for metas: [DownloadMeta]) -> [URL] {
    let images = AppContext.shared.metadataService.images
    var urls: [URL] = []
    var titles = Set<Int>()
    for meta in metas {
      if titles.insert(meta.id).inserted {
        let title: [String?] = [
          CoverArtwork.workerPosterURL(kinopubID: meta.id),
          CoverArtwork.workerWideURL(kinopubID: meta.id),
          images.logo(kinopubID: meta.id, imdb: nil, width: 720)?.absoluteString,
          images.backdrop(kinopubID: meta.id, imdb: nil, width: 1280)?.absoluteString,
        ]
        urls += title.compactMap { $0.flatMap(URL.init(string:)) }
      }
      if let season = meta.metadata.season, let number = meta.metadata.video,
         let still = images.episodeStill(kinopubID: meta.id, imdb: nil, season: season, episode: number,
                                         pixelWidth: 720, kinopubThumb: meta.stillUrl ?? meta.imageUrl) {
        urls.append(still)
      }
    }
    return urls
  }

  /// Keeps the pictures of every download listed, lets go of those no download needs.
  static func sync(_ metas: [DownloadMeta]) {
    guard !DownloadsReadOnly.isOn else { return }
    let urls = urls(for: metas)
    let wanted = Set(urls.map(OfflineArtwork.key(for:)))
    OfflineArtwork.remove(keys: OfflineArtwork.keptKeys().subtracting(wanted))
    keep(urls)
  }

  /// Keeps one download's pictures now (it has just started).
  static func keep(_ meta: DownloadMeta) {
    keep(urls(for: [meta]))
  }

  private static func keep(_ urls: [URL]) {
    for url in urls where !OfflineArtwork.contains(url) && asked.insert(OfflineArtwork.key(for: url)).inserted {
      queue.append(url)
    }
    guard worker == nil, !queue.isEmpty else { return }
    // One after another, behind whatever the page is loading.
    worker = Task(priority: .utility) { @MainActor in
      while !queue.isEmpty {
        let url = queue.removeFirst()
        if !(await OfflineArtwork.keep(url)) {
          // Offline now: asked again on the next listing.
          asked.remove(OfflineArtwork.key(for: url))
        }
      }
      worker = nil
    }
  }
}
