//
//  EpisodeSpoilers+Episode.swift
//  KinoPubCards
//
//  Settings › Details › Spoilers, asked of a kino.pub episode.
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticUI

public extension EpisodeSpoilers {

  /// Not watched and not started: what is in it is still ahead of the viewer.
  static func isAhead(_ episode: Episode) -> Bool {
    !episode.isWatched && episode.watchProgress.resumeFraction == nil
  }

  static func hidesTitle(of episode: Episode) -> Bool { hidesTitles && isAhead(episode) }
  static func hidesDescription(of episode: Episode) -> Bool { hidesDescriptions && isAhead(episode) }
  static func blursStill(of episode: Episode) -> Bool { blursPreviews && isAhead(episode) }

  /// The name a caption may show. Nil when titles are hidden — `EpisodeText` then
  /// reads «S2 E4» / «2 сезон, 4 серия».
  static func shownTitle(_ name: String?, of episode: Episode) -> String? {
    hidesTitle(of: episode) ? nil : EpisodeTitle.meaningful(name, number: episode.number)
  }

  /// Unique still plus the kino.pub 404 rung, both marked when Settings › Spoilers
  /// blurs previews of an episode not started yet. The title-page season rail and the
  /// player's Episodes tab share this so one switch cannot leave a raw still on one
  /// surface.
  static func markedStills(of episode: Episode,
                                  unique: URL?,
                                  kinopub: URL?) -> (primary: URL?, fallback: URL?) {
    let mark: (URL) -> URL = { blursStill(of: episode) ? blurred($0) : $0 }
    let primary = unique.map(mark) ?? kinopub.map(mark)
    let fallback = kinopub.map(mark).flatMap { $0 == primary ? nil : $0 }
    return (primary, fallback)
  }

  /// Up Next for a live episode, reading Settings › Spoilers.
  static func upNext(
    episode: Episode,
    name: String?,
    episodeStill: String?,
    seriesArtwork: String? = nil,
    seasonCount: Int?,
    seriesTitle: String? = nil,
    language: MediaLanguage = .current
  ) -> UpNextCopy {
    upNext(
      season: episode.seasonNumber,
      number: episode.number,
      name: name,
      episodeStill: episodeStill,
      seriesArtwork: seriesArtwork,
      seasonCount: seasonCount,
      seriesTitle: seriesTitle ?? episode.seriesTitle,
      noun: .of(episode.mediaId),
      hideTitle: hidesTitle(of: episode),
      hideStill: blursStill(of: episode),
      fallbackTitle: episode.fixedTitle,
      language: language
    )
  }
}
