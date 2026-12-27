import CoreModels
import Foundation

/// The bodies Trakt, WeTrakr and Simkl share: a film under `movies`, an episode under its
/// show and season (docs/providers/viewer-ratings.md).
public enum WatchHistoryBodies {
  /// Trakt's and WeTrakr's id block: IMDb, TMDB (the number of our `movie/603`, `tv/1399`), TVDB
  /// for a series.
  public static func commonIDs(_ ids: [String: String], isSeries: Bool) -> [String: Any] {
    var known: [String: Any] = [:]
    if let imdb = ids["imdb"], imdb.hasPrefix("tt") { known["imdb"] = imdb }
    if let tmdb = ids["tmdb"], let number = tmdb.split(separator: "/").last.flatMap({ Int($0) }) { known["tmdb"] = number }
    if isSeries, let tvdb = ids["tvdb"].flatMap(Int.init) { known["tvdb"] = tvdb }
    return known
  }

  /// One film or episode watched at a known time.
  public static func history(_ known: [String: Any], season: Int?, episode: Int?, isSeries: Bool,
                             watchedAt: Date) -> [String: Any]? {
    guard !known.isEmpty else { return nil }
    let when = iso(watchedAt)
    guard isSeries else { return ["movies": [["ids": known, "watched_at": when]]] }
    guard let episode else { return nil }
    return ["shows": [["ids": known,
                       "seasons": [["number": season ?? 1,
                                    "episodes": [["number": episode, "watched_at": when]]]]]]]
  }

  /// `movies: [{ids, rating}]`, `shows: [{ids, rating}]`, or the rating down on the season or
  /// the episode of its show. A score of 0 is a removal: the same body with no rating.
  public static func rating(_ known: [String: Any], isSeries: Bool, season: Int?, episode: Int?, score: Int,
                            ratedAt: Date?) -> [String: Any]? {
    guard !known.isEmpty else { return nil }
    var rating: [String: Any] = [:]
    if score > 0 {
      rating["rating"] = score
      if let ratedAt { rating["rated_at"] = iso(ratedAt) }
    }
    func with(_ fields: [String: Any]) -> [String: Any] { fields.merging(rating) { $1 } }
    guard isSeries else { return ["movies": [with(["ids": known])]] }
    guard let season else { return ["shows": [with(["ids": known])]] }
    guard let episode else { return ["shows": [["ids": known, "seasons": [with(["number": season])]]]] }
    return ["shows": [["ids": known, "seasons": [["number": season, "episodes": [with(["number": episode])]]]]]]
  }

  /// The history body: every episode by name, so a season's mark never covers one not out yet.
  public static func plays(_ known: [String: Any], isSeries: Bool, plays: [EpisodeNumber],
                           stamp: [String: Any]) -> [String: Any]? {
    guard !known.isEmpty else { return nil }
    guard isSeries else { return ["movies": [["ids": known].merging(stamp) { $1 }]] }
    guard !plays.isEmpty else { return nil }
    let seasons = Dictionary(grouping: plays, by: \.season).sorted { $0.key < $1.key }.map { season, episodes in
      ["number": season,
       "episodes": Set(episodes.map(\.episode)).sorted().map { ["number": $0].merging(stamp) { $1 } }] as [String: Any]
    }
    return ["shows": [["ids": known, "seasons": seasons]]]
  }

  /// `{ movie: { ids } , progress }` or `{ show: { ids }, episode: { season, number }, progress }`.
  public static func scrobble(ids: [String: String], item: ScrobbleItem, progress: Double) -> [String: Any]? {
    let known = commonIDs(ids, isSeries: item.isSeries)
    guard !known.isEmpty else { return nil }
    let rounded = (progress * 100).rounded() / 100
    guard item.isSeries else { return ["movie": ["ids": known], "progress": rounded, "app_version": AppVersion.current] }
    guard let episode = item.episode else { return nil }
    return ["show": ["ids": known], "episode": ["season": item.season ?? 1, "number": episode],
            "progress": rounded, "app_version": AppVersion.current]
  }

  static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}

extension TrackerJob {
  /// A film has no season; a job with its own word on it says so itself.
  var isOfSeries: Bool { isSeries ?? (season != nil) }
  var scrobbleItem: ScrobbleItem { ScrobbleItem(kinopubID: kinopubID, season: season, episode: episode) }
}

extension TrackerSubject {
  /// Shikimori and AniList keep an entry per anime season, so a series there is its season
  /// when it has only one, and there are no episode ratings.
  var isAnimeEntry: Bool { episode == nil && (!isSeries || animeSeason != nil) }
}
