import Foundation

/// A series' episode scores laid out for the chart and the season × episode grid (Sasha,
/// 2026-12-23). Built from scores already combined by `EpisodeHighlights`, and marks the
/// highest and lowest episodes it names, so the page and the episode list agree.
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

  /// Fewer rated episodes draw no line worth a card.
  public static let minimumEpisodes = 4
  /// A longer season (daily shows, long anime) reads in rows of ten, not in one column.
  public static let longestColumn = 40

  public let seasons: [Season]
  public let average: EpisodeScore
  /// The highest rated, the most voted first: several when they share the score.
  public let highest: [Position]
  public let lowest: [Position]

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
    let leaders = EpisodeHighlights.leaders(
      of: cells.compactMap { EpisodeHighlights.Episode(id: Self.id($0.position), score: $0.score) },
      episodeCount: episodeCount)
    highest = leaders.highest.compactMap { ids[$0] }
    lowest = leaders.lowest.compactMap { ids[$0] }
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
  public var axisFloor: Double {
    min(max((cells.map(\.score.value).min() ?? 0).rounded(.down), 0), 6)
  }
}
