//
//  PlaybackEpisodes.swift
//  Piratic
//
//  The tvOS player's **Season N** / **Сезон N** Info tab: the season playing, in the same
//  episode cells the series detail page draws. Movies have none.
//

import Foundation
import KinoPubBackend
import KinoPubCards
import PiraticMetadata
#if os(tvOS)
import SwiftUI
import PiraticMedia
import PiraticUI
#endif

/// The series episode list the player Info strip can show. Nil for a film, a trailer,
/// or a series payload with no seasons yet.
struct PlaybackEpisodes {

  struct SeasonGroup: Equatable {
    let id: Int
    let number: Int
    let displayNumber: Int
    let episodeIDs: [Int]
  }

  let seriesID: Int
  let seasons: [SeasonGroup]
  let openingEpisodeID: Int
  /// The episode on screen — its tile wears the now-playing look.
  let playingEpisodeID: Int
  let selectedSeasonID: Int
  /// Stamped playable episodes, keyed by id — Select on a tile plays this one.
  let episodeByID: [Int: Episode]
  let seasonByID: [Int: Season]

  /// - Parameters:
  ///   - playing: what is on screen. Only an `Episode` produces a list.
  ///   - series: the title payload with seasons. Empty or missing seasons → nil.
  init?(playing: any PlayableItem, series: MediaItem?) {
    guard let episode = playing as? Episode,
          var series,
          series.seasons?.isEmpty == false else { return nil }
    series.stampSeasons()
    let seasons = (series.seasons ?? []).sorted { $0.number < $1.number }
    var episodeByID: [Int: Episode] = [:]
    var seasonByID: [Int: Season] = [:]
    var groups: [SeasonGroup] = []
    for season in seasons {
      seasonByID[season.id] = season
      let ordered = season.episodes.sorted { $0.number < $1.number }
      for item in ordered {
        episodeByID[item.id] = item.stamped(season: season.number, mediaId: series.id,
                                            seriesTitle: series.localizedTitle)
      }
      groups.append(SeasonGroup(id: season.id,
                                number: season.number,
                                displayNumber: KinoPubMediaMapping.seasonNumber(season),
                                episodeIDs: ordered.map(\.id)))
    }
    guard !episodeByID.isEmpty else { return nil }
    let selected = groups.first { $0.episodeIDs.contains(episode.id) }
      ?? groups.first { $0.number == episode.seasonNumber }
      ?? groups.first
    guard let selected else { return nil }
    let openingID = selected.episodeIDs.contains(episode.id)
      ? episode.id
      : (selected.episodeIDs.first ?? episode.id)
    self.seriesID = series.id
    self.seasons = groups
    self.openingEpisodeID = openingID
    self.playingEpisodeID = episode.id
    self.selectedSeasonID = selected.id
    self.episodeByID = episodeByID
    self.seasonByID = seasonByID
  }

  /// Tab / rail identity so a rebuild with the same episodes does not replace a tab
  /// the viewer may be standing in.
  var signature: [String] {
    [String(openingEpisodeID), String(selectedSeasonID)]
      + seasons.flatMap { ["s\($0.id)"] + $0.episodeIDs.map(String.init) }
  }
}

#if os(tvOS)

extension PlaybackEpisodes {

  /// Worker / TMDB stills for the player's Episodes tab — the same
  /// `TitleImageRoute.episodeStill` the title page's season rail asks.
  struct StillSource {
    var images: TitleImageRoute
    var kinopubID: Int
    var imdb: Int?
    var seasonNumber: Int
    var pixelWidth: Int
    var backdrop: URL?
  }

  /// The tab's name, the same for every series: «Серии» / «Episodes» (Sasha, 2026-10-21).
  var seasonTitle: String { "Episodes".localized(.of(seriesID)) }

  /// The kino.pub season number of the season playing — what a TMDB schedule is asked by.
  var selectedSeasonNumber: Int? {
    seasons.first { $0.id == selectedSeasonID }?.number
  }

  /// The season playing, as the tiles of one rail — the same cells the title page's
  /// episode rail draws. Other seasons are on the title page; the player's strip keeps
  /// one season so the tab is one row, as tall as Up Next (Sasha, 2026-10-20).
  ///
  /// Watched and part-watched come from `viewer`, not the payload: the series snapshot is
  /// the one cached when the player opened, so after auto-play has gone through episodes
  /// 2–4 its flags still say only episode 1 was seen. This device's progress records each
  /// of them as it plays, and the tab is built afresh for every episode the player swaps
  /// in — so it is read once per episode, with nothing recounted while one plays.
  ///
  /// `schedule` is TMDB's holes: the episodes it has that kino.pub has not uploaded stand
  /// in their place, with their date while ahead, as on the title page — shown, not playable
  /// (Sasha, 2026-10-21: the row looked empty without them). `matched` is the official
  /// row for each kino.pub episode number, so names, stills and finale match the page.
  @MainActor
  func seasonItems(viewer: ViewerStateReading,
                   schedule: [EpisodeSchedule] = [],
                   matched: [Int: EpisodeSchedule] = [:],
                   stills: StillSource? = nil) -> [TVUIKitMediaItem] {
    guard let group = seasons.first(where: { $0.id == selectedSeasonID }) else { return [] }
    let season = seasonByID[group.id]
    var numbered: [(number: Int, item: TVUIKitMediaItem)] = group.episodeIDs.compactMap { id in
      guard let episode = episodeByID[id] else { return nil }
      let state = viewer.state(for: .episode(seriesID, season: group.number, number: episode.number),
                               reported: ViewerState(reportedBy: episode))
      return (episode.number, Self.railItem(episode: episode, in: season, state: state,
                                            isNowPlaying: id == playingEpisodeID,
                                            schedule: matched[episode.number],
                                            stills: stills))
    }
    let onKinoPub = Set(numbered.map(\.number))
    for announced in schedule where !onKinoPub.contains(announced.episodeNumber) {
      numbered.append((announced.episodeNumber,
                       Self.announcedItem(announced, season: group.number, noun: .of(seriesID), stills: stills)))
    }
    return numbered.sorted { $0.number < $1.number }.map(\.item)
  }

  /// Ids of tiles that are not kino.pub episodes — negative, so they never meet one.
  static func announcedID(season: Int, number: Int) -> Int { -(season * 1_000_000 + number) }

  /// An episode TMDB lists and kino.pub does not have, as `SeasonsRailView` draws it: its
  /// date in the corner while it is ahead. The player's tab can't play one that has aired:
  /// no Play under focus, and no lock either (Sasha, 2026-12-26).
  @MainActor
  private static func announcedItem(_ schedule: EpisodeSchedule, season: Int, noun: EpisodeNoun,
                                    stills: StillSource?) -> TVUIKitMediaItem {
    let status: TVUIKitMediaItemStatus = MissingEpisodeAirState(airDate: schedule.airDate)
      .badgeText.map { .upcoming($0) } ?? .unavailable
    return .episodeRail(
      id: announcedID(season: season, number: schedule.episodeNumber),
      uniqueStill: schedule.still,
      kinopubStill: nil,
      backdrop: stills?.backdrop,
      caption: [EpisodeText(season: nil, number: schedule.episodeNumber, name: schedule.name, noun: noun)
                  .text(for: .episodeTile),
                schedule.isSeasonFinale ? "MediaItem_SeasonFinale".localized : nil]
        .compactMap { $0 }.joined(separator: " · "),
      status: status,
      timeLabel: schedule.runtime.flatMap {
        (1...1_000).contains($0) ? RuntimeText(seconds: $0 * 60).text(for: .timeBadge) : nil
      },
      focusGlyph: nil)
  }

  /// Same mapping as `SeasonsRailView.railItem` for a playable kino.pub episode, its
  /// watched state from `state`, its still from the worker (`TitleImageRoute.episodeStill`)
  /// with kino.pub's frame as the 404 rung.
  @MainActor
  private static func railItem(episode: Episode, in season: Season?, state: ViewerState,
                               isNowPlaying: Bool,
                               schedule: EpisodeSchedule?,
                               stills: StillSource?) -> TVUIKitMediaItem {
    let name = EpisodeSpoilers.hidesTitle(of: episode)
      ? "" : SeasonsRailView.displayTitle(episode: episode, schedule: schedule)
    let kinopub = episode.thumbnail.isEmpty ? nil : URL(string: episode.thumbnail)
    let unique: URL? = {
      guard let stills else { return schedule?.still ?? kinopub }
      let thumb = episode.thumbnail.isEmpty ? nil : episode.thumbnail
      return stills.images.episodeStill(
        kinopubID: stills.kinopubID, imdb: stills.imdb,
        season: stills.seasonNumber, episode: episode.number,
        pixelWidth: stills.pixelWidth, kinopubThumb: thumb, tmdbStill: schedule?.still)
        ?? schedule?.still
    }()
    let marked = EpisodeSpoilers.markedStills(of: episode, unique: unique, kinopub: kinopub)
    let card = MediaCard(episode: episode, in: season, title: name,
                         dateLabel: SeasonsRailView.dateLabel(
                          episode: episode, schedule: schedule,
                          isSeasonFinale: schedule?.isSeasonFinale == true),
                         stillURL: marked.primary?.absoluteString)
    let base = TVUIKitMediaItem(card: card)
    // A place mid-way shows over the watched flag, as on the episode cards (`showsWatched`).
    var status: TVUIKitMediaItemStatus = state.progress?.resumeFraction.map { .inProgress($0) }
      ?? (state.isWatched ? .watched : .ready)
    status = SeasonsRailView.tileStatus(base: status, episode: episode, schedule: schedule)
    let playable = !SeasonsRailView.clocksOut(episode, schedule)
    let isFinale = schedule?.isSeasonFinale == true
    var caption = EpisodeText(season: nil, number: episode.number,
                              name: name.isEmpty ? nil : name, noun: .of(episode.mediaId))
      .text(for: .episodeTile)
    if isFinale {
      caption = "\(caption) · \("MediaItem_SeasonFinale".localized)"
    }
    let statusOwnsBadge: Bool = {
      switch status {
      case .premiere, .upcoming, .unavailable: true
      case .ready, .inProgress, .watched: false
      }
    }()
    let finaleBadge = isFinale && !statusOwnsBadge
      ? "MediaItem_SeasonFinale".localized : nil
    return .episodeRail(
      id: episode.id,
      uniqueStill: marked.primary,
      kinopubStill: marked.fallback,
      backdrop: stills?.backdrop,
      caption: caption,
      status: status,
      timeLabel: TVUIKitMediaItem.timeLabel(for: card,
                                            status: isNowPlaying ? .ready : status),
      badgeText: base.badgeText ?? finaleBadge,
      focusGlyph: playable ? .play : nil,
      isNowPlaying: isNowPlaying)
  }
}

#endif
