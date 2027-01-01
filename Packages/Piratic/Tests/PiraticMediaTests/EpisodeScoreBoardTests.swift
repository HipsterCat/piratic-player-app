import XCTest
@testable import PiraticMedia

final class EpisodeScoreBoardTests: XCTestCase {
  private typealias Board = EpisodeScoreBoard

  private func cells(_ season: Int, _ scores: [Double], votes: Int = 100) -> [Board.Cell] {
    scores.enumerated().compactMap { offset, score in
      EpisodeScore(score, votes: votes).map { Board.Cell(season: season, episode: offset + 1, score: $0) }
    }
  }

  private func board(_ cells: [Board.Cell]) -> Board? { Board(cells: cells, episodeCount: cells.count) }

  func testSeasonsStandInOrderWithoutSpecials() {
    let board = self.board(cells(2, [8, 9]) + cells(0, [3, 3]) + cells(1, [7, 7.5]))
    XCTAssertEqual(board?.seasons.map(\.number), [1, 2])
    XCTAssertEqual(board?.cells.count, 4)
  }

  func testTooFewEpisodesMakeNoBoard() {
    XCTAssertNil(board(cells(1, [8, 9, 7])))
    XCTAssertNil(board(cells(0, [8, 9, 7, 6, 5])))
  }

  func testAveragesAreWeightedByVotes() {
    let board = self.board(cells(1, [8, 8, 8], votes: 100)
                             + [Board.Cell(season: 1, episode: 4, score: EpisodeScore(10, votes: 300)!)])
    XCTAssertEqual(board?.average.value ?? 0, 9, accuracy: 0.001)
    XCTAssertEqual(board?.average.votes, 600)
  }

  /// TVmaze gives no count: the plain average then, not a division by nothing.
  func testAveragesWithoutVotes() {
    XCTAssertEqual(board(cells(1, [6, 8, 6, 8], votes: 0))?.average.value ?? 0, 7, accuracy: 0.001)
  }

  func testBestAndWorstSeason() {
    let board = self.board(cells(1, [8, 8]) + cells(2, [9, 9]) + cells(3, [5, 6]) + cells(4, [1]))
    XCTAssertEqual(board?.seasonExtremes?.best.number, 2)
    XCTAssertEqual(board?.seasonExtremes?.worst.number, 3)
    XCTAssertNil(self.board(cells(1, [8, 9, 7, 6]))?.seasonExtremes)
    XCTAssertNil(self.board(cells(1, [8.41, 8.41]) + cells(2, [8.43, 8.43]))?.seasonExtremes)
  }

  func testAxisFloorKeepsASteadyShowFlat() {
    XCTAssertEqual(board(cells(1, [8, 9, 8, 9]))?.axisFloor, 6)
    XCTAssertEqual(board(cells(1, [8, 9, 4.1, 9]))?.axisFloor, 4)
  }

  func testOneEpisodeListedTwiceCountsOnce() {
    let board = self.board(cells(1, [8, 9, 7, 6]) + cells(1, [8, 9]))
    XCTAssertEqual(board?.cells.count, 4)
  }

  /// Those the episode list marks (`EpisodeHighlights`): one each, whoever else has the score.
  func testTheHighestAndTheLowestAreTheListsOwn() {
    let voted = Board.Cell(season: 2, episode: 1, score: EpisodeScore(9.9, votes: 300)!)
    let board = self.board(cells(1, [8, 9.9, 8, 8]) + [voted] + cells(3, [8, 8, 4]))
    XCTAssertEqual(board?.highest, .init(season: 2, episode: 1))
    XCTAssertEqual(board?.lowest, .init(season: 3, episode: 3))
  }

  func testAnEvenShowHasNoBestOrWorst() {
    let board = self.board(cells(1, [8, 8.1, 8, 8.1, 8, 8.1, 8]))
    XCTAssertNotNil(board)
    XCTAssertNil(board?.highest)
    XCTAssertNil(board?.lowest)
  }

  // MARK: The small chart's line

  func testAShortSeriesIsDrawnEpisodeByEpisode() {
    let scores = (0..<Board.overviewLimit).map { 7 + Double($0 % 3) }
    // A single vote counts there as before.
    let overview = board(cells(1, scores, votes: 1))?.overview
    XCTAssertEqual(overview?.isAveraged, false)
    XCTAssertEqual(overview?.points.map(\.score), scores)
    XCTAssertEqual(overview?.points.map(\.middle), scores.indices.map(Double.init))
  }

  func testALongSeriesNeverHasMorePointsThanTheCardShows() {
    for count in [61, 165, 1000, 4000] {
      let overview = board(cells(1, (0..<count).map { 7 + Double($0 % 3) }))?.overview
      XCTAssertEqual(overview?.isAveraged, true)
      XCTAssertLessThanOrEqual(overview?.points.count ?? .max, Board.overviewGroups)
      XCTAssertGreaterThan(overview?.points.count ?? 0, Board.overviewGroups / 2)
      XCTAssertLessThan(overview?.points.last?.middle ?? .infinity, Double(count))
    }
  }

  func testNeighboursAreAveragedByVotes() {
    let cells = cells(1, Array(repeating: 8, count: 79), votes: 10)
      + [Board.Cell(season: 2, episode: 1, score: EpisodeScore(5, votes: 20)!)]
    let overview = board(cells)?.overview
    XCTAssertEqual(overview?.groupSize, 2)
    XCTAssertEqual(overview?.points.first, .init(middle: 0.5, score: 8))
    XCTAssertEqual(overview?.points.last?.score ?? 0, 6, accuracy: 0.001)
  }

  /// One Trakt viewer's tens in a row stood as a tower over episodes with dozens of votes.
  func testBarelyRatedEpisodesMakeNoTower() {
    let overview = board(cells(1, Array(repeating: 7.8, count: 110), votes: 20)
                           + cells(2, Array(repeating: 10, count: 10), votes: 1)
                           + cells(3, Array(repeating: 2, count: 1), votes: 1)
                           + cells(4, Array(repeating: 7.8, count: 30), votes: 20))?.overview
    XCTAssertEqual(overview?.points.map(\.score).max() ?? 0, 7.8, accuracy: 0.001)
    XCTAssertEqual(overview?.axisFloor, 6)
  }

  func testASeriesWithHardlyAnyVotesStillHasItsLine() {
    XCTAssertEqual(board(cells(1, Array(repeating: 8, count: 200), votes: 0))?.overview.points.count, 40)
    XCTAssertEqual(board(cells(1, Array(repeating: 8, count: 200), votes: 2))?.overview.points.count, 40)
  }
}
