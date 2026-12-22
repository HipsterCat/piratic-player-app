//
//  OfficialEpisodeAdvance.swift
//  Piratic
//
//  Next official (TMDB / TVmaze) episode of a series, for another source's copy.
//  kino.pub's own next episode stays `PlaybackEnd` + `EpisodeQueue`.
//

import Foundation
import KinoPubBackend
import PiraticMetadata

enum OfficialEpisodeAdvance {
  /// The next episode in official numbering. Same-season first; the next season only
  /// when Settings say so. A hole in the schedule is skipped the way a missing kino.pub
  /// file is not: the schedule is what aired, not what the CDN listed.
  static func next(afterSeason season: Int, episode: Int,
                   schedule: [EpisodeSchedule],
                   policy: PlaybackEndPolicy) -> (season: Int, episode: Int)? {
    guard policy.autoPlayNextEpisode else { return nil }
    let sorted = schedule.sorted {
      ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber)
    }
    guard let index = sorted.firstIndex(where: {
      $0.seasonNumber == season && $0.episodeNumber == episode
    }) else { return nil }
    let rest = sorted.dropFirst(index + 1)
    if let same = rest.first(where: { $0.seasonNumber == season }) {
      return (same.seasonNumber, same.episodeNumber)
    }
    guard policy.autoPlayNextSeason, let following = rest.first else { return nil }
    return (following.seasonNumber, following.episodeNumber)
  }
}
