import Foundation

/// A series' episode scores laid out for the chart and the season × episode grid (Sasha,
/// 2026-12-23). Built from scores already combined by `EpisodeHighlights`, and marks the
/// highest and lowest episode it names, so the page and the episode list agree.
public struct EpisodeScoreBoard: Hashable, Sendable {

  public struct Position: Hashable, Sendable, Comparable {
    public let season: Int
    public let episode: Int

    public init(season: Int, episode: Int) {
      self.season = season
      self.episode = episode
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
      (lhs.season, lhs.episode) < (rhs.season, rhs.episode)
    }
  }

  public struct Cell: Hashable, Sendable, Identifiable {
    public let position: Position
    public let score: EpisodeScore
    public var id: Position { position }

    public init(season: Int, episode: Int, score: EpisodeScore) {
      position = Position(season: season, episode: episode)
      self.score = score
    }
  }

  public struct Season: Hashable, Sendable, Identifiable {
    public let number: Int
    /// In episode order.
    public let cells: [Cell]
    public let average: EpisodeScore
    public var id: Int { number }

    public func cell(_ episode: Int) -> Cell? {
      cells.first { $0.position.episode == episode }
    }
  }

  /// One point of the small chart's line.
  public struct OverviewPoint: Hashable, Sendable {
    /// Where it stands among `cells`: an episode's index, or the middle of a group's.
    public let middle: Double
    public let score: Double
  }

  /// The small chart's line: every episode, or averages of neighbours in a long series.
  public struct Overview: Hashable, Sendable {
    public let points: [OverviewPoint]
    /// How many episodes in a row make a point; 1 is every episode by itself.
    public let groupSize: Int
    public var isAveraged: Bool { groupSize > 1 }
    /// As `EpisodeScoreBoard.axisFloor`, for this line alone: an episode left out of it must
    /// not squeeze it.
    public var axisFloor: Double { EpisodeScoreBoard.axisFloor(points.map(\.score)) }
  }

  /// The most episodes the small chart draws one by one: about 5 pt each in a card of the rail.
  public static let overviewLimit = 60
  /// The most averages a longer series is drawn with: with 60 One Piece's 1180 were a zigzag.
  public static let overviewGroups = 40
  /// Fewer rated episodes draw no line worth a card.
  public static let minimumEpisodes = 4
  /// A longer season (daily shows, long anime) reads in rows of ten, not in one column.
  public static let longestColumn = 40

  public let seasons: [Season]
  public let average: EpisodeScore
  public let highest: Position?
  public let lowest: Position?
  /// Worked out once: the card draws it again with every pass over the page.
  public let overview: Overview

  /// - Parameter episodeCount: episodes out so far (`EpisodeHighlights.extremes`).
  /// Nil with too few rated episodes. Specials (season 0) are left out.
  public init?(cells: [Cell], episodeCount: Int) {
    var seen: Set<Position> = []
    let cells = cells.filter { $0.position.season > 0 }
      .sorted { $0.position < $1.position }
      .filter { seen.insert($0.position).inserted }
    guard cells.count >= Self.minimumEpisodes, let average = EpisodeScore.average(cells.map(\.score)) else { return nil }
    self.average = average
    seasons = Dictionary(grouping: cells, by: \.position.season)
      .compactMap { number, cells in
        EpisodeScore.average(cells.map(\.score)).map { Season(number: number, cells: cells, average: $0) }
      }
      .sorted { $0.number < $1.number }
    let ids = Dictionary(uniqueKeysWithValues: cells.map { (Self.id($0.position), $0.position) })
    let extremes = EpisodeHighlights.extremes(
      of: cells.compactMap { EpisodeHighlights.Episode(id: Self.id($0.position), score: $0.score) },
      episodeCount: episodeCount)
    highest = extremes.highest.flatMap { ids[$0] }
    lowest = extremes.lowest.flatMap { ids[$0] }
    overview = Self.overview(of: cells.map(\.score))
  }

  /// A short series as it is. A longer one in even groups of neighbours, each the average by
  /// votes: 165 episodes, let alone 1000, drew a comb (Sasha, 2027-01-02). The barely rated
  /// are left out there (`EpisodeHighlights.minimumVotes`): a single vote of ten drew a tower
  /// beside episodes with dozens. A group of none but those has no point, the line passes it.
  static func overview(of scores: [EpisodeScore]) -> Overview {
    guard scores.count > overviewLimit else {
      return Overview(points: scores.enumerated().map { OverviewPoint(middle: Double($0.offset), score: $0.element.value) },
                      groupSize: 1)
    }
    let size = (scores.count + overviewGroups - 1) / overviewGroups
    // Where most episodes have hardly a vote (or nobody counts them), all speak.
    let rated = scores.filter { $0.votes >= EpisodeHighlights.minimumVotes }.count
    let minimum = rated * 2 >= scores.count ? EpisodeHighlights.minimumVotes : 0
    let points = stride(from: 0, to: scores.count, by: size).compactMap { start -> OverviewPoint? in
      let end = min(start + size, scores.count)
      return EpisodeScore.average(scores[start..<end].filter { $0.votes >= minimum }).map {
        OverviewPoint(middle: Double(start + end - 1) / 2, score: $0.value)
      }
    }
    return Overview(points: points, groupSize: size)
  }

  private static func id(_ position: Position) -> String { "\(position.season)x\(position.episode)" }

  public var cells: [Cell] { seasons.flatMap(\.cells) }

  public func cell(_ position: Position?) -> Cell? {
    guard let position else { return nil }
    return seasons.first { $0.number == position.season }?.cell(position.episode)
  }

  /// The best and the worst season; nil with one season, or when they read the same.
  public var seasonExtremes: (best: Season, worst: Season)? {
    // A season just begun is not judged by its first episode.
    let judged = seasons.filter { $0.cells.count > 1 }
    guard judged.count > 1,
          let best = judged.max(by: { ($0.average.value, $0.average.votes) < ($1.average.value, $1.average.votes) }),
          let worst = judged.min(by: { ($0.average.value, -$0.average.votes) < ($1.average.value, -$1.average.votes) }),
          best.average.tenths > worst.average.tenths else { return nil }
    return (best, worst)
  }

  public var longestSeason: Int { cells.map(\.position.episode).max() ?? 0 }

  /// The least the chart's axis shows: a whole number under the lowest score, and never
  /// above 6, or a steady show's line would read as a mountain range.
  public var axisFloor: Double { Self.axisFloor(cells.map(\.score.value)) }

  private static func axisFloor(_ scores: [Double]) -> Double {
    min(max((scores.min() ?? 0).rounded(.down), 0), 6)
  }
}
