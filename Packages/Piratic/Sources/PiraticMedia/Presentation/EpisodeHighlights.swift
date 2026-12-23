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
    let ranked = ranked(episodes)
    guard ranked.count >= minimumRatedForExtremes, episodes.count * 5 >= episodeCount * 4 else { return (nil, nil) }
    let average = ranked.reduce(0) { $0 + $1.score.value } / Double(ranked.count)
    let (first, second) = (ranked[0], ranked[1])
    let (last, beforeLast) = (ranked[ranked.count - 1], ranked[ranked.count - 2])
    let highest = first.score.tenths > second.score.tenths && first.score.value - average >= minimumDistance
    let lowest = last.score.tenths < beforeLast.score.tenths && average - last.score.value >= minimumDistance
    return (highest ? first.id : nil, lowest ? last.id : nil)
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
