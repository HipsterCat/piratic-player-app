import CoreModels
import Foundation
import PiraticMetadata

/// What Shikimori and AniList share: a list with an entry per anime season, where an episode
/// count is raised to the last one watched.
enum AnimeList {
  /// The season's own entry, found along AniList's sequels.
  static func entry(mal: Int, season: Int?, in seasons: AnimeSeasonIDs) async -> (mal: Int, anilist: Int?)? {
    guard (season ?? 1) > 1 else { return (mal, nil) }
    guard let found = await seasons.ids(mal: mal, season: season) else { return nil }
    return (found.mal, found.anilist)
  }

  /// A dated mark: raised to the last episode marked, season by season.
  static func marks(_ job: TrackerJob, of subject: TrackerSubject, plays: [EpisodeNumber]) -> [TrackerJob] {
    guard subject.isSeries else {
      var film = job
      film.plays = []
      return [film]
    }
    return Dictionary(grouping: plays, by: \.season).sorted { $0.key < $1.key }.compactMap { season, marked in
      guard let last = marked.map(\.episode).max() else { return nil }
      var one = job
      one.id = UUID()
      one.season = season
      one.episode = last
      one.plays = [EpisodeNumber(season: season, episode: last)]
      return one
    }
  }

  /// The episode a job raises the count to; a film is episode 1 of 1.
  static func episode(of job: TrackerJob) -> Int? {
    guard let episode = job.season != nil ? job.episode : 1, episode > 0 else { return nil }
    return episode
  }
}
