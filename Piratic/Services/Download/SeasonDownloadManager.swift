//
//  SeasonDownloadManager.swift
//  Piratic
//
//  Downloads an entire season in one action, each episode through `DownloadsCenter`
//  (HLS where available). Tracks per-season group progress and posts a single "season downloaded"
//  notification when the last episode of a group finishes.
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticKit
import PiraticMetadata
import PiraticUI
import OSLog
import PiraticLogging

@MainActor
final class SeasonDownloadManager: ObservableObject {

  /// In-progress (or just-finished) bulk season download.
  struct Group: Identifiable {
    let id: String
    let seriesTitle: String
    let seasonNumber: Int
    let total: Int
    var completed: Int
    /// `HLSDownloadKey`s of the episodes still downloading — the same key for either
    /// engine, so a season finishes whichever one fetched its episodes.
    var pendingKeys: Set<String>
    /// The viewer asked for the whole season: only then does the end say «Сезон
    /// загружен». Automatic Downloads fetching two new episodes is not a season (Sasha
    /// 2026-12-13: «Купертино — 1 сезон» for one episode, «12 12 12» for two).
    let isWholeSeason: Bool
    /// Episodes that finished, in the order they did.
    var finished: [DownloadMeta] = []

    var progress: Double { total > 0 ? Double(completed) / Double(total) : 0 }
    var isComplete: Bool { completed >= total }
  }

  @Published private(set) var groups: [String: Group] = [:]

  private let notifications: DownloadNotificationManager
  /// Set once `AppContext` has built the center (it needs the library store, built later).
  var center: DownloadsCenter?

  init(notifications: DownloadNotificationManager) {
    self.notifications = notifications
  }

  /// Distinct quality labels available across a season's episodes, best (highest height) first.
  /// A `nolinks=1` payload still lists the ladder, so this reads without resolving links.
  static func availableQualities(in season: Season) -> [String] {
    availableQualities(in: season.episodes)
  }

  /// The same across several seasons' episodes.
  static func availableQualities(in episodes: [Episode]) -> [String] {
    var seen = Set<String>()
    var result: [(label: String, resolution: Int)] = []
    for episode in episodes {
      for file in episode.files {
        let label = file.honestQualityLabel
        guard !label.isEmpty, seen.insert(label).inserted else { continue }
        result.append((label, file.downloadRank))
      }
    }
    return result.sorted { $0.resolution > $1.resolution }.map { $0.label }
  }

  /// What asking for seasons came to.
  enum Outcome {
    /// This many episodes were handed over (0: nothing new, or no links).
    case queued(Int)
    /// Not all of them fit; nothing has started. The shortage starts the ones that do.
    case notEnoughSpace(DownloadSpaceShortage)
  }

  /// One episode ready to go: its link, its meta and the space it will take.
  private struct Prepared: Sendable {
    let season: Season
    let episode: Episode
    let file: FileInfo
    let meta: DownloadMeta
    let bytes: Int64
  }

  /// Downloads every episode of `season` at `quality` (or each episode's best file).
  @discardableResult
  func downloadSeason(mediaId: Int,
                      seriesTitle: String,
                      season: Season,
                      quality: String?,
                      using service: VideoContentService,
                      title: MediaItem? = nil) async -> Outcome {
    await downloadSeasons(mediaId: mediaId, seriesTitle: seriesTitle, seasons: [season],
                          quality: quality, using: service, title: title)
  }

  /// Downloads every episode of `seasons`, in order, as one request: a series page is
  /// fetched with `nolinks=1`, so each episode's links come from `MediaLinksResolver`
  /// first — without that this quietly did nothing. Episodes already downloaded or on
  /// their way are left out. Before anything starts, the episodes are measured against
  /// free space; when they do not all fit, nothing starts and the outcome says how many
  /// from the first would.
  func downloadSeasons(mediaId: Int,
                       seriesTitle: String,
                       seasons: [Season],
                       quality: String?,
                       using service: VideoContentService,
                       title: MediaItem? = nil,
                       origin: DownloadOrigin = .manual,
                       confirmCellular: (@MainActor (Int64) async -> Bool)? = nil) async -> Outcome {
    guard let center else { return .queued(0) }
    // Settings › Downloads › Quality for the network the device is on, unless asked.
    let cap = quality == nil ? await DownloadQuality.current().maxHeight : nil
    var ready: [(season: Season, episode: Episode, file: FileInfo, meta: DownloadMeta)] = []
    // Every episode's links at once, not one request after another (the resolver joins
    // a request already in flight for the same episode).
    let excluded = AutomaticDownloadExclusions.shared.keys
    let listed = seasons.flatMap { season in
      season.episodes
        .filter {
          origin.allows(id: mediaId, season: season.number, episode: $0, excluded: excluded)
            && center.activity(itemID: mediaId, season: season.number, video: $0.number).map { $0.phase == .failed } ?? true
            && center.downloadedTitle(itemID: mediaId, season: season.number, video: $0.number) == nil
        }
        .map { (season: season, episode: $0) }
    }
    let filled: [Episode] = await withTaskGroup(of: (Int, Episode).self) { group in
      for (index, entry) in listed.enumerated() {
        let episode = entry.episode
        // Not a main-actor closure: the region checker rejects that pattern (Xcode 27.3);
        // the resolver hops to the main actor itself.
        group.addTask {
          (index, await MediaLinksResolver.shared.filled(episode, using: service))
        }
      }
      var episodes = listed.map(\.episode)
      for await (index, episode) in group { episodes[index] = episode }
      return episodes
    }
    for (index, entry) in listed.enumerated() {
      let season = entry.season
      let episode = filled[index]
      guard let file = pickFile(from: episode.files, quality: quality, cap: cap), file.hasPlayableURL else {
        Logger.app.error("[SEASON DL] no links for S\(season.number)E\(episode.number) of \(mediaId)")
        continue
      }
      let label = file.honestQualityLabel
      let meta = downloadMeta(mediaId: mediaId, seriesTitle: seriesTitle, season: season,
                              episode: episode, quality: label,
                              posterUrl: title?.posters.small,
                              year: title?.year)
      guard !center.isDownloadedOrActive(meta) else { continue }
      ready.append((season, episode, file, meta))
    }
    guard !ready.isEmpty else { return .queued(0) }
    let sizes = await DownloadSpace.estimatedBytes(of: ready.map { ($0.file, $0.episode.duration) })
    let prepared = zip(ready, sizes).map {
      Prepared(season: $0.season, episode: $0.episode, file: $0.file, meta: $0.meta, bytes: $1)
    }
    let free = await DownloadStorageLimit.makeRoom(for: sizes.reduce(0, +), center: center)
    let fitting = DownloadSpace.fittingCount(of: sizes, in: free)
    Logger.app.info("[SEASON DL] \(prepared.count) episodes need \(sizes.reduce(0, +)) bytes, \(free) free: \(fitting) fit")
    guard fitting == prepared.count else {
      let first = Array(prepared.prefix(fitting))
      let shortage = DownloadSpaceShortage(
        neededBytes: sizes.reduce(0, +), freeBytes: free, total: prepared.count, fitting: fitting,
        startFitting: { [weak self] in
          // Only the first few: not the whole season any more.
          Task { @MainActor in await self?.start(first, title: title, origin: origin, wholeSeasons: []) }
        })
      return .notEnoughSpace(shortage)
    }
    if origin == .manual {
      switch await CellularDownloadPolicy.decision(bytes: sizes.reduce(0, +)) {
      case .start: break
      case .ask:
        if let confirmCellular {
          guard await confirmCellular(sizes.reduce(0, +)) else { return .queued(0) }
          CellularDownloadPolicy.confirm(prepared.map { HLSDownloadKey.make(for: $0.meta) })
        }
      }
    }
    // A whole season: asked by hand, and every episode of it is now downloaded or on its
    // way — not a few of its episodes (unwatched ones, a notification's new ones).
    let wholeSeasons = Set(seasons.filter { season in
      guard origin == .manual else { return false }
      let all = (title?.seasons?.first { $0.number == season.number } ?? season).episodes
      let asked = Set(season.episodes.map(\.number))
      return !all.isEmpty && all.allSatisfy { asked.contains($0.number) }
    }.map(\.number))
    return .queued(await start(prepared, title: title, origin: origin, wholeSeasons: wholeSeasons))
  }

  /// Hands `prepared` to the center (skip timings fetched first, while online) and
  /// tracks one group per season.
  @discardableResult
  private func start(_ prepared: [Prepared], title: MediaItem?, origin: DownloadOrigin,
                     wholeSeasons: Set<Int>) async -> Int {
    guard let center, !prepared.isEmpty else { return 0 }
    // Each episode starts the moment its own skip timings are in, all asked at once:
    // one after another they held the whole season back for seconds (a metadata pass
    // per episode, 2026-12-07).
    let metas: [DownloadMeta] = await withTaskGroup(of: (Int, DownloadMeta).self) { group in
      for (index, item) in prepared.enumerated() {
        group.addTask {
          var meta = item.meta
          if let title {
            let (segments, resolved) = await Self.fetchSkipSegments(
              title: title, season: item.season, episode: item.episode)
            meta.skipSegments = segments
            meta.skipSegmentsResolved = resolved
          }
          let ready = meta
          // Until the engine holds it: callers (Automatic Downloads) look for it right after.
          await center.start(meta: ready, file: item.file, estimatedBytes: item.bytes, origin: origin).value
          return (index, ready)
        }
      }
      var metas = prepared.map(\.meta)
      for await (index, meta) in group { metas[index] = meta }
      return metas
    }
    return track(metas.filter { center.isDownloadedOrActive($0) }, wholeSeasons: wholeSeasons)
  }

  /// One group per season of the episodes on their way. Returns how many they are.
  @discardableResult
  func track(_ metas: [DownloadMeta], wholeSeasons: Set<Int>) -> Int {
    var keysBySeason: [Int: (title: String, mediaId: Int, keys: Set<String>)] = [:]
    for meta in metas {
      guard let number = meta.metadata.season else { continue }
      var entry = keysBySeason[number] ?? (title: meta.localizedTitle, mediaId: meta.id, keys: Set<String>())
      entry.keys.insert(HLSDownloadKey.make(for: meta))
      keysBySeason[number] = entry
    }
    for (number, entry) in keysBySeason {
      let id = groupID(mediaId: entry.mediaId, seasonNumber: number)
      groups[id] = Group(id: id,
                         seriesTitle: entry.title,
                         seasonNumber: number,
                         total: entry.keys.count,
                         completed: 0,
                         pendingKeys: entry.keys,
                         isWholeSeason: wholeSeasons.contains(number))
      Logger.app.info("[SEASON DL] Queued \(entry.keys.count) episodes for \(id)")
    }
    return keysBySeason.values.reduce(0) { $0 + $1.keys.count }
  }

  /// Advances the season group a finished download belongs to. Returns `true` when it was
  /// part of a group, so the caller can suppress the per-episode "download complete" notification.
  @discardableResult
  func handleFinished(meta: DownloadMeta) -> Bool {
    let key = HLSDownloadKey.make(for: meta)
    guard let id = groups.first(where: { $0.value.pendingKeys.contains(key) })?.key else { return false }
    groups[id]?.pendingKeys.remove(key)
    groups[id]?.completed += 1
    groups[id]?.finished.append(meta)
    finishIfDone(id)
    return true
  }

  /// A download of a group that failed for good (gone, not kept paused): the group no
  /// longer waits for it, and ends with what did arrive. Checked a beat later — the
  /// engine reports a failure before it lets the download go.
  func handleFailed(meta: DownloadMeta) {
    let key = HLSDownloadKey.make(for: meta)
    Task { @MainActor [weak self] in
      guard let self, let center = self.center,
            let id = self.groups.first(where: { $0.value.pendingKeys.contains(key) })?.key,
            !center.isLiveOrStarting(key: key) else { return }
      self.groups[id]?.pendingKeys.remove(key)
      self.finishIfDone(id)
    }
  }

  /// Once nothing of a group is left on its way, says what came of it: «Сезон загружен»
  /// only for a whole season asked for; otherwise «Загрузка завершена» with the episode,
  /// or with how many episodes, of which series and season.
  private func finishIfDone(_ id: String) {
    guard let group = groups[id], group.pendingKeys.isEmpty else { return }
    groups[id] = nil
    Logger.app.info("[SEASON DL] Completed group \(group.id): \(group.completed) of \(group.total)")
    guard let first = group.finished.first else { return }
    let season = seasonLabel(group.seasonNumber)
    if group.isWholeSeason, group.completed == group.total {
      notifications.notifySeasonFinished(title: "\(group.seriesTitle) — \(season)", identifier: group.id)
    } else if group.finished.count == 1 {
      notifications.notifyFinished(title: first.notificationTitle, identifier: "\(first.id)")
    } else {
      let count = UnwatchedEpisodesCountText(group.finished.count, noun: .of(first.id)).formatted()
      notifications.notifyFinished(title: "\(group.seriesTitle) — \(season), \(count)", identifier: group.id)
    }
  }

  // MARK: - Helpers

  private func groupID(mediaId: Int, seasonNumber: Int) -> String {
    "season_\(mediaId)_\(seasonNumber)"
  }

  private func seasonLabel(_ number: Int) -> String {
    SeasonText(number).formatted(.long)
  }

  /// Picks the file matching `quality` (honest label or API string); otherwise the
  /// sharpest within `cap` (Settings › Downloads › Quality).
  private func pickFile(from files: [FileInfo], quality: String?, cap: Int?) -> FileInfo? {
    if let quality {
      if let exact = files.first(where: { $0.honestQualityLabel == quality || $0.quality == quality }) {
        return exact
      }
    }
    return DownloadQuality.pick(from: files, maxHeight: cap)
  }

  /// The same shape the title page's own Download gives an episode (`DownloadMeta.make`):
  /// the series' id and title, the episode in `metadata` and the marker — so the hero's
  /// circle, the player's offline lookup and the Downloads list all find it.
  private func downloadMeta(mediaId: Int, seriesTitle: String, season: Season, episode: Episode,
                            quality: String, posterUrl: String?, year: Int?) -> DownloadMeta {
    let name = "S\(season.number)E\(episode.number)"
    return DownloadMeta(id: mediaId,
                        files: episode.files,
                        originalTitle: episode.fixedTitle,
                        localizedTitle: seriesTitle,
                        imageUrl: episode.thumbnail,
                        metadata: WatchingMetadata(id: mediaId, video: episode.number, season: season.number),
                        subtitles: episode.subtitles,
                        quality: quality,
                        episode: name)
      .described(posterUrl: posterUrl, stillUrl: episode.thumbnail, episodeTitle: episode.fixedTitle,
                 durationSeconds: episode.duration, year: year)
  }

  /// Skip timings while online — stored on the episode's download for offline play.
  private static func fetchSkipSegments(title: MediaItem, season: Season,
                                        episode: Episode) async -> (SkipSegments?, Bool) {
    guard SkipSegmentsPreview.isAvailable(for: title) else { return (nil, false) }
    let playing = episode.stamped(season: season.number, mediaId: title.id,
                                  seriesTitle: title.localizedTitle)
    guard let enrichment = PlaybackMediaContext.enrichment(
      playing: playing, title: title, isTrailer: false
    ) else { return (nil, true) }
    let segments = await PlaybackMediaContext.skipSegments(
      for: enrichment,
      durationSeconds: Double(episode.duration),
      service: AppContext.shared.metadataService)
    return (segments, true)
  }
}
