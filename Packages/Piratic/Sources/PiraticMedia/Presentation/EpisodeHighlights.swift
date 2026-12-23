import Foundation

/// One score for an episode out of every service that rates it (Sasha, 2026-12-23: «общая
/// оценка включая другие источники… звёздочкой»): the large card's and the list row's star.
public struct EpisodeScore: Hashable, Sendable {
  /// 0…10.
  public let value: Double
  public let votes: Int

  /// Nil without a real score: zero, or off the scale.
  public init?(_ value: Double?, votes: Int? = nil) {
    guard let value, value > 0, value <= 10 else { return nil }
    self.value = value
    self.votes = max(0, votes ?? 0)
  }

  /// The average of every vote cast, wherever it was cast: a service weighs as many people as
  /// it asked. A service that tells no count can't be weighed, so it speaks only where nobody
  /// tells one, the first given first.
  public static func combined(_ scores: [EpisodeScore]) -> EpisodeScore? {
    let votes = scores.reduce(0) { $0 + $1.votes }
    guard votes > 0 else { return scores.first }
    let sum = scores.reduce(0) { $0 + $1.value * Double($1.votes) }
    return EpisodeScore(sum / Double(votes), votes: votes)
  }

  /// The average of a season's or a whole series' episodes, by votes as `combined`; the plain
  /// one where nobody tells a count.
  public static func average(_ episodes: [EpisodeScore]) -> EpisodeScore? {
    guard !episodes.isEmpty else { return nil }
    guard episodes.allSatisfy({ $0.votes == 0 }) else { return combined(episodes) }
    return EpisodeScore(episodes.reduce(0) { $0 + $1.value } / Double(episodes.count))
  }

  /// As the star shows it: 8.43 and 8.41 are both «8.4».
  var tenths: Int { Int((value * 10).rounded()) }
}

/// Which episodes of a series stand out by their score: its one best and one worst (the
/// badges over the name in the episode list) and the best of a long show («Лучшие серии»),
/// Sasha, 2026-12-23.
public enum EpisodeHighlights {

  public struct Episode: Hashable, Sendable {
    public let id: String
    public let score: EpisodeScore

    /// Nil where too few people rated it to say anything.
    public init?(id: String, score: EpisodeScore?) {
      guard let score, score.votes >= EpisodeHighlights.minimumVotes else { return nil }
      self.id = id
      self.score = score
    }
  }

  /// Fewer votes say nothing about an episode.
  public static let minimumVotes = 5
  /// A best and a worst of a handful of episodes are not worth a badge.
  public static let minimumRatedForExtremes = 6
  /// How far from the series' average a badge needs, in points: a show even throughout has
  /// neither a best nor a worst.
  public static let minimumDistance = 0.3
  /// More episodes with one score are no longer the best or the worst.
  public static let leaderLimit = 5
  /// How many rated episodes make a show long enough for its own list of the best.
  public static let minimumRatedForBest = 30
  public static let bestLimit = 10

  /// The series' highest and lowest rated episode, each only when it stands alone: beside
  /// another with the same score it is neither («почему худшая оценка у 8.2, когда рядом
  /// такой же 8.2»).
  ///
  /// - Parameter episodeCount: episodes out so far. With many of them unrated (or not loaded
  ///   yet) nobody knows the worst.
  public static func extremes(of episodes: [Episode], episodeCount: Int) -> (highest: String?, lowest: String?) {
    let leaders = leaders(of: episodes, episodeCount: episodeCount)
    return (leaders.highest.count == 1 ? leaders.highest[0] : nil, leaders.lowest.count == 1 ? leaders.lowest[0] : nil)
  }

  /// Every episode at the top score and every one at the bottom, the most voted first: the
  /// same rules as `extremes`, for a page with room to name them all («Игра престолов» has
  /// three at 9.9). Empty where more than `leaderLimit` share it: that is no distinction.
  public static func leaders(of episodes: [Episode], episodeCount: Int) -> (highest: [String], lowest: [String]) {
    let ranked = ranked(episodes)
    guard ranked.count >= minimumRatedForExtremes, episodes.count * 5 >= episodeCount * 4 else { return ([], []) }
    let average = ranked.reduce(0) { $0 + $1.score.value } / Double(ranked.count)
    func sharing(_ leader: Episode) -> [String] {
      guard abs(leader.score.value - average) >= minimumDistance else { return [] }
      let same = ranked.filter { $0.score.tenths == leader.score.tenths }
      return same.count <= leaderLimit ? same.map(\.id) : []
    }
    return (sharing(ranked[0]), sharing(ranked[ranked.count - 1]))
  }

  /// The best episodes of a long show, best first; empty for a short one.
  public static func best(of episodes: [Episode], limit: Int = bestLimit) -> [String] {
    guard episodes.count >= minimumRatedForBest else { return [] }
    return ranked(episodes).prefix(limit).map(\.id)
  }

  /// The best first; ties go to the bigger audience, then the order given. Without the
  /// barely rated: a new episode's first hundred fans, beside episodes with thousands of
  /// votes, make no best and no worst.
  private static func ranked(_ episodes: [Episode]) -> [Episode] {
    guard !episodes.isEmpty else { return [] }
    let votes = episodes.map(\.score.votes).sorted()
    let floor = votes[votes.count / 2] / 10
    return episodes.filter { $0.score.votes >= floor }.enumerated().sorted { lhs, rhs in
      let (a, b) = (lhs.element.score, rhs.element.score)
      if a.tenths != b.tenths { return a.tenths > b.tenths }
      if a.votes != b.votes { return a.votes > b.votes }
      return lhs.offset < rhs.offset
    }.map(\.element)
  }
}
