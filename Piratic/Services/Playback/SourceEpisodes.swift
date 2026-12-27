//
//  SourceEpisodes.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import KinoPubCards
import Observation
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// The series behind an episode another source plays (soap4.me, Filmix, a server…), for the
/// player's own lists: Episodes and Up Next on Apple TV, the Mac's sidebar. Numbered the
/// official way, as `ExternalVideo.Content` is, with Кинопаб's episode where the two line up:
/// it holds the watched mark and the resume point. A pick opens from the same source.
///
/// `PlaybackEpisodes` stays the list of Кинопаб's own stream.
@MainActor
final class SourceEpisodes {
  typealias Number = (season: Int, episode: Int)

  struct Row: Identifiable {
    /// Кинопаб's id of the episode, else a negative one of our own.
    let id: Int
    let number: Number
    let schedule: EpisodeSchedule
    /// Stamped with its season block and series.
    let kinoPub: Episode?
    let state: ViewerState
    /// The source has it, or has not said that it lacks it.
    let isPlayable: Bool
    let isPlaying: Bool

    var durationSeconds: Int? {
      if let duration = kinoPub?.duration, duration >= 60 { return duration }
      return schedule.runtime.flatMap { (1...1_000).contains($0) ? $0 * 60 : nil }
    }

    @MainActor var name: String {
      if let kinoPub { return SeasonsRailView.displayTitle(episode: kinoPub, schedule: schedule) }
      return schedule.name ?? ""
    }
  }

  let title: any PlaybackTitle
  let video: ExternalVideo
  let playing: Number
  let sourceID: String?
  private let service: MetadataService
  /// Every season's episodes, once `load` has them; the page's own until then.
  private var grid: [EpisodeSchedule] = []
  private var isWatching = false

  /// Nil for a film, a trailer, and when neither the title's page nor the card it was played
  /// from is there to open another episode.
  init?(video: ExternalVideo, service: MetadataService = AppContext.shared.metadataService) {
    guard let playing = video.officialEpisode,
          let title = PlaybackAlternatives.shared.series(of: video)?.title else { return nil }
    self.title = title
    self.video = video
    self.playing = playing
    self.service = service
    sourceID = VersionSourceMemory.id(forSourceKey: video.sourceKey)
  }

  static func ownID(_ number: Number) -> Int { -(number.season * 1_000_000 + number.episode) }

  /// Reads the seasons the page has not opened. They stay here: the page counts and matches
  /// by the ones it asked for.
  func load() async {
    let known = title.identity ?? MediaIdentity(mediaItem: title.mediaItem)
    let identity = OfficialSeasons.asking(known, metadata: title.externalMetadata)
    guard identity.imdb != nil || identity.linkedTMDB != nil else { return }
    let metadata = await service.metadata(for: identity)
    guard !Task.isCancelled else { return }
    if metadata.usesEpisodeGroupSeasons, !metadata.episodeGroupSchedule.isEmpty {
      grid = metadata.episodeGroupSchedule.values.flatMap { $0 }
      return
    }
    let seasons = Set(metadata.seasonSummaries.map(\.seasonNumber).filter { $0 > 0 }).union([playing.season])
    grid = await service.episodeGrid(for: identity, seasons: seasons.sorted())
  }

  /// Calls back when the source or the page learns more of the series.
  func watch(_ changed: @escaping @MainActor () -> Void) {
    guard !isWatching else { return }
    isWatching = true
    withObservationTracking {
      _ = title.officialEpisodes.count
      if let sourceID {
        _ = title.resolver.has(playing, on: sourceID)
        _ = title.resolver.listed(on: sourceID)
      }
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.isWatching = false
        self.watch(changed)
        changed()
      }
    }
  }

  /// In order, specials only while one plays.
  var seasons: [Int] {
    Set(official.map(\.seasonNumber)).filter { $0 > 0 || $0 == playing.season }.sorted()
  }

  func rows(season: Int) -> [Row] {
    let official = official
    let numbered = Dictionary(grouping: official.filter { $0.seasonNumber == season }, by: \.episodeNumber)
    return numbered.sorted { $0.key < $1.key }.compactMap { number, listed in
      // One episode may be listed under the names of several sources.
      guard var episode = listed.first else { return nil }
      episode.name = KinoEpisodeGrid.preferredName(listed.compactMap(\.name), number: number)
      return row(episode, official: official)
    }
  }

  /// What follows the episode playing: the first one the source has that is not watched.
  func next() -> Row? {
    seasons.filter { $0 >= playing.season }.lazy.flatMap { self.rows(season: $0) }.first {
      ($0.number.season, $0.number.episode) > self.playing && $0.isPlayable && !$0.state.isWatched
    }
  }

  /// The seasons' episodes, and what only the source lists: a show the guides do not know is
  /// still episodes there (Rutube's nine, Sasha 2026-12-25).
  private var official: [EpisodeSchedule] {
    var known = OfficialSeasons.merging(title.officialEpisodes, grid)
    if known.isEmpty { known = kinoPubNumbered }
    var numbers = Set(known.map { Self.ownID(($0.seasonNumber, $0.episodeNumber)) })
    let listed = (sourceID.map { title.resolver.listed(on: $0) } ?? [])
      + [EpisodeSchedule(episodeNumber: playing.episode, seasonNumber: playing.season)]
    return known + listed.filter { numbers.insert(Self.ownID(($0.seasonNumber, $0.episodeNumber))).inserted }
  }

  /// Кинопаб's own numbers, for a show no guide has: most of Lampac's sources say how many
  /// episodes they hold, not which.
  private var kinoPubNumbered: [EpisodeSchedule] {
    guard !title.isExternal else { return [] }
    return (title.mediaItem.seasons ?? []).flatMap { season in
      season.episodes.map {
        EpisodeSchedule(episodeNumber: $0.number, seasonNumber: season.number,
                        name: EpisodeTitle.preferred(kinopub: $0.displayName, metadata: nil, number: $0.number),
                        runtime: $0.duration >= 60 ? $0.duration / 60 : nil,
                        still: $0.thumbnail.isEmpty ? nil : URL(string: $0.thumbnail))
      }
    }
  }

  private func row(_ schedule: EpisodeSchedule, official: [EpisodeSchedule]) -> Row {
    let number = (season: schedule.seasonNumber, episode: schedule.episodeNumber)
    let own = title.isExternal ? nil
      : PlaybackResolver.kinoPubEpisode(season: number.season, episode: number.episode, in: title.mediaItem, official: official)
    let isPlaying = number == playing
    let listed = sourceID.flatMap { title.resolver.has(number, on: $0) }
    return Row(id: own?.id ?? Self.ownID(number), number: number, schedule: schedule, kinoPub: own,
               state: state(number, kinoPub: own), isPlayable: isPlaying || (listed ?? !schedule.isUpcoming),
               isPlaying: isPlaying)
  }

  private func state(_ number: Number, kinoPub: Episode?) -> ViewerState {
    if let kinoPub, let season = kinoPub.metadata.season {
      return AppContext.shared.viewerState.state(for: .episode(kinoPub.metadata.id, season: season, number: kinoPub.number),
                                                 reported: ViewerState(reportedBy: kinoPub))
    }
    guard let place = ExternalTitleProgress.place(titleID: video.titleID, season: number.season, episode: number.episode)
    else { return .unknown }
    return ViewerState(progress: place, isWatched: place.isFinished)
  }
}

extension PlaybackResolver {
  /// Whether the source has the episode; nil when only asking for it would tell (Lampac's
  /// sources, or one whose list has not come).
  func has(_ number: SourceEpisodes.Number, on sourceID: String) -> Bool? {
#if DEBUG
    if DebugLaunch.fixtureSourceStream != nil { return nil }
#endif
    let (season, episode) = number
    switch sourceID {
    case "soap4me":
      return soap4meFiles.isEmpty ? nil : soap4meDefaultFile(season: season, episode: episode) != nil
    case "filmix":
      return filmixPost == nil ? nil : !filmixFiles(season: season, episode: episode).isEmpty
    case "vkvideo":
      return onlineEpisodes.map { $0.vk(season: season, episode: episode) != nil }
    case "rutube":
      return onlineEpisodes.map { $0.rutube(season: season, episode: episode) != nil }
    case _ where MediaServers.sourceIDs.contains(sourceID):
      return serverTitles.isEmpty ? nil : serverHas(sourceID, season: season, episode: episode)
    default:
      return nil
    }
  }

  /// The episodes the source itself lists, where it gives numbers.
  func listed(on sourceID: String) -> [EpisodeSchedule] {
    switch sourceID {
    case "soap4me":
      return soap4meFiles.filter { !$0.value.isEmpty }.keys.compactMap { key in
        let numbers = key.split(separator: "x").compactMap { Int($0) }
        return numbers.count == 2 ? EpisodeSchedule(episodeNumber: numbers[1], seasonNumber: numbers[0]) : nil
      }
    case "filmix":
      return (filmixPost?.episodes ?? [:]).flatMap { season, episodes in
        episodes.keys.map { EpisodeSchedule(episodeNumber: $0, seasonNumber: season) }
      }
    case "vkvideo":
      return (onlineEpisodes?.vk ?? []).map {
        EpisodeSchedule(episodeNumber: $0.episode, seasonNumber: $0.season, runtime: $0.duration.map { $0 / 60 })
      }
    case "rutube":
      return (onlineEpisodes?.rutube ?? []).map {
        EpisodeSchedule(episodeNumber: $0.episode, seasonNumber: $0.season, runtime: $0.duration.map { $0 / 60 })
      }
    case _ where MediaServers.sourceIDs.contains(sourceID):
      return serverTitles.filter { $0.source.kind.rawValue == sourceID }.flatMap(\.episodes).flatMap { file in
        (file.episode...max(file.episode, file.lastEpisode ?? file.episode)).map {
          EpisodeSchedule(episodeNumber: $0, seasonNumber: file.season)
        }
      }
    default:
      return []
    }
  }
}

#if os(tvOS)
extension SourceEpisodes {
  /// What a rebuilt tab is compared by, so the one the viewer stands in is not replaced.
  func signature(_ rows: [Row]) -> [String] {
    ["\(video.sourceKey)|\(playing)"] + rows.map { "\($0.id)|\($0.name)|\($0.isPlayable)|\($0.schedule.still?.absoluteString ?? "")" }
  }

  /// The episode's tile in the player's Episodes tab, as `PlaybackEpisodes.railItem` draws
  /// Кинопаб's; without Play when this source lacks it.
  func tile(_ row: Row, pixelWidth: Int) -> TVUIKitMediaItem {
    let resume = row.state.resumeFraction
    let hidesName = EpisodeSpoilers.hidesTitle(progress: resume, isWatched: row.state.isWatched)
    let status: TVUIKitMediaItemStatus
    if row.isPlayable {
      status = resume.map { .inProgress($0) } ?? (row.state.isWatched ? .watched : .ready)
    } else {
      status = MissingEpisodeAirState(airDate: row.schedule.airDate).badgeText.map { .upcoming($0) } ?? .unavailable
    }
    let finale = row.schedule.isSeasonFinale ? "MediaItem_SeasonFinale".localized : nil
    let caption = EpisodeText(season: nil, number: row.number.episode, name: hidesName || row.name.isEmpty ? nil : row.name)
      .text(for: .episodeTile)
    let stills = stills(row, pixelWidth: pixelWidth)
    return .episodeRail(
      id: row.id,
      uniqueStill: stills.unique,
      kinopubStill: stills.kinoPub,
      backdrop: backdrop,
      caption: [caption, finale].compactMap { $0 }.joined(separator: " · "),
      status: status,
      timeLabel: resume != nil && !row.isPlaying ? nil : timeLabel(row),
      badgeText: row.isPlayable ? finale : nil,
      focusGlyph: row.isPlayable ? .play : nil,
      isNowPlaying: row.isPlaying)
  }

  /// The same episode as Up Next's first tile, «Следующая серия».
  func upNextTile(_ row: Row, pixelWidth: Int) -> TVUIKitMediaItem {
    let resume = row.state.resumeFraction
    let stills = stills(row, pixelWidth: pixelWidth)
    let copy = EpisodeSpoilers.upNext(
      season: row.number.season, number: row.number.episode, name: row.name,
      episodeStill: (stills.unique ?? stills.kinoPub)?.absoluteString,
      seriesArtwork: title.mediaItem.posters.wideURL,
      seasonCount: seasons.count,
      hideTitle: EpisodeSpoilers.hidesTitle(progress: resume, isWatched: row.state.isWatched),
      hideStill: EpisodeSpoilers.blursStill(progress: resume, isWatched: row.state.isWatched))
    return TVUIKitMediaItem(id: row.id, imageURL: copy.imageURL ?? backdrop, caption: copy.caption,
                            status: resume.map { .inProgress($0) } ?? .ready,
                            timeLabel: resume == nil ? timeLabel(row) : nil,
                            badgeText: "MediaItem_NextEpisode".localized)
  }

  private var backdrop: URL? { title.mediaItem.posters.wide.flatMap(URL.init(string:)) }

  private func timeLabel(_ row: Row) -> String? {
    row.durationSeconds.flatMap { RuntimeText(seconds: $0).text(for: .timeBadge) }
  }

  private func stills(_ row: Row, pixelWidth: Int) -> (unique: URL?, kinoPub: URL?) {
    let (unique, own) = plainStills(row, pixelWidth: pixelWidth)
    guard EpisodeSpoilers.blursStill(progress: row.state.resumeFraction, isWatched: row.state.isWatched) else { return (unique, own) }
    return (unique.map(EpisodeSpoilers.blurred), own.map(EpisodeSpoilers.blurred))
  }
}
#endif

extension SourceEpisodes {
  /// The frames of the episode on screen, best first, for the player's Info.
  func playingStills(pixelWidth: Int) -> [URL] {
    guard let row = rows(season: playing.season).first(where: \.isPlaying) else { return [] }
    let stills = plainStills(row, pixelWidth: pixelWidth)
    return [stills.unique, stills.kinoPub].compactMap { $0 }
  }

  private func plainStills(_ row: Row, pixelWidth: Int) -> (unique: URL?, kinoPub: URL?) {
    var unique = row.schedule.still
    var own: URL?
    if let episode = row.kinoPub, let season = episode.metadata.season {
      let thumbnail = episode.thumbnail.isEmpty ? nil : episode.thumbnail
      own = thumbnail.flatMap(URL.init(string:))
      unique = service.images.episodeStill(kinopubID: episode.metadata.id, imdb: title.mediaItem.imdb, season: season,
                                           episode: episode.number, pixelWidth: pixelWidth, kinopubThumb: thumbnail,
                                           tmdbStill: unique) ?? unique
    }
    // The tile draws its fallback only after a first picture failed, never in place of none.
    return (unique ?? own, own)
  }
}
