import Foundation

/// Which episodes of a series stand out by their score: a season's best and worst (the
/// badges over the name in the episode list) and the best of a long show («Лучшие серии»),
/// Sasha, 2026-12-23. Out of one source at a time — IMDb's 8.1 and TMDB's 7.9 are not the
/// same scale — IMDb where most of the episodes have it.
public enum EpisodeHighlights {

  public struct Score: Hashable, Sendable {
    public let value: Double
    public let votes: Int

    /// Nil without a real score: zero, off the scale, or a handful of votes.
    public init?(_ value: Double?, votes: Int?) {
      guard let value, value > 0, value <= 10, let votes, votes >= EpisodeHighlights.minimumVotes else { return nil }
      self.value = value
      self.votes = votes
    }
  }

  public struct Episode: Hashable, Sendable {
    public let id: String
    public let imdb: Score?
    public let tmdb: Score?

    public init(id: String, imdb: Score?, tmdb: Score?) {
      self.id = id
      self.imdb = imdb
      self.tmdb = tmdb
    }
  }

  /// Fewer votes say nothing about an episode.
  public static let minimumVotes = 5
  /// A best and a worst of three episodes are not worth a badge.
  public static let minimumRatedInSeason = 4
  /// How many rated episodes make a show long enough for its own list of the best.
  public static let minimumRatedForBest = 30
  public static let bestLimit = 10

  /// A season's highest and lowest rated episode. Neither when all score the same.
  public static func extremes(of episodes: [Episode]) -> (highest: String, lowest: String)? {
    let ranked = ranked(episodes)
    guard ranked.count >= minimumRatedInSeason, let first = ranked.first, let last = ranked.last,
          rounded(first.score) > rounded(last.score) else { return nil }
    // Among equals the one more people agree on, at both ends.
    let lowest = ranked.filter { rounded($0.score) == rounded(last.score) }
      .max { $0.score.votes < $1.score.votes } ?? last
    return (first.id, lowest.id)
  }

  /// The best episodes of a long show, best first; empty for a short one.
  public static func best(of episodes: [Episode], limit: Int = bestLimit) -> [String] {
    let ranked = ranked(episodes)
    guard ranked.count >= minimumRatedForBest else { return [] }
    // A new episode's first hundred fans, beside episodes with thousands, is no top ten.
    let votes = ranked.map(\.score.votes).sorted()
    let floor = votes[votes.count / 2] / 10
    return ranked.filter { $0.score.votes >= floor }.prefix(limit).map(\.id)
  }

  /// One source's scores, the best first; ties go to the bigger audience, then the order given.
  private static func ranked(_ episodes: [Episode]) -> [(id: String, score: Score)] {
    let imdb = episodes.compactMap { episode in episode.imdb.map { (id: episode.id, score: $0) } }
    let tmdb = episodes.compactMap { episode in episode.tmdb.map { (id: episode.id, score: $0) } }
    let scored = imdb.count * 2 >= tmdb.count ? imdb : tmdb
    return scored.enumerated().sorted { lhs, rhs in
      let (a, b) = (lhs.element.score, rhs.element.score)
      if rounded(a) != rounded(b) { return rounded(a) > rounded(b) }
      if a.votes != b.votes { return a.votes > b.votes }
      return lhs.offset < rhs.offset
    }.map(\.element)
  }

  /// As the row shows it: 8.43 and 8.41 are both «8.4».
  private static func rounded(_ score: Score) -> Int { Int((score.value * 10).rounded()) }
}
