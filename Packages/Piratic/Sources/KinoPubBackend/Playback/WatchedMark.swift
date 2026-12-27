//
//  WatchedMark.swift
//  KinoPubBackend
//

import Foundation

/// What a series' checkmark offers to mark watched, starting from the episode Play opens.
public enum WatchedMark {
  /// That episode alone.
  case episode(Int)
  /// The season's unwatched episodes up to and including it.
  case episodes(ClosedRange<Int>)
  /// Its whole season; only where there are several.
  case season(Season)
  /// The whole series, and how many episodes it has out.
  case all(count: Int)
}

public extension MediaItem {
  /// Narrow to wide, never two that would mark the same episodes: opened on the first of
  /// three it is «1 серия», «Все серии (3)»; on the 14th, nothing marked before it, also
  /// «1–14 серии», and with more seasons «Весь 1 сезон» (Sasha, 2026-12-27).
  var watchedMarks: [WatchedMark] {
    guard let (season, episode) = primaryEpisode else { return [] }
    let seasons = seasons ?? []
    func unwatched(in episodes: [Episode]) -> Set<Int> {
      Set(episodes.filter { $0.isOnService && !$0.isWatched }.map(\.id)).union([episode.id])
    }
    let before = season.episodes.filter { $0.number <= episode.number }
    let upToHere = unwatched(in: before)
    let inSeason = unwatched(in: season.episodes)
    let everywhere = unwatched(in: seasons.flatMap(\.episodes))

    var marks: [WatchedMark] = [.episode(episode.number)]
    // As wide as the season: the season (or the series) says it better.
    if upToHere.count > 1, upToHere != inSeason,
       let first = before.filter({ upToHere.contains($0.id) }).map(\.number).min() {
      marks.append(.episodes(first...episode.number))
    }
    if seasons.count > 1, inSeason.count > 1 {
      marks.append(.season(season))
    }
    if everywhere.count > 1, seasons.count == 1 || everywhere != inSeason {
      marks.append(.all(count: seasons.flatMap(\.episodes).filter(\.isOnService).count))
    }
    return marks
  }
}
