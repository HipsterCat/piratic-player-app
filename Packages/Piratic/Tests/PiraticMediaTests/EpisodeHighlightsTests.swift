import XCTest
@testable import PiraticMedia

final class EpisodeHighlightsTests: XCTestCase {

  private func episodes(_ scores: [Double], votes: Int = 1_000) -> [EpisodeHighlights.Episode] {
    scores.enumerated().compactMap { .init(id: "\($0.offset + 1)", score: EpisodeScore($0.element, votes: votes)) }
  }

  private func extremes(_ scores: [Double]) -> [String?] {
    let found = EpisodeHighlights.extremes(of: episodes(scores), episodeCount: scores.count)
    return [found.highest, found.lowest]
  }

  // MARK: The one score

  func testTheOneScoreCountsEveryVote() {
    let scores = [EpisodeScore(9, votes: 300), EpisodeScore(7, votes: 100)].compactMap(\.self)
    XCTAssertEqual(EpisodeScore.combined(scores), EpisodeScore(8.5, votes: 400))
  }

  func testAServiceWithoutACountSpeaksOnlyWhereNobodyTellsOne() {
    let counted = [EpisodeScore(5), EpisodeScore(8, votes: 10)].compactMap(\.self)
    XCTAssertEqual(EpisodeScore.combined(counted)?.value, 8)
    XCTAssertEqual(EpisodeScore.combined([EpisodeScore(8.1), EpisodeScore(7.5)].compactMap(\.self))?.value, 8.1)
    XCTAssertNil(EpisodeScore.combined([]))
  }

  // MARK: The badges

  func testASeriesHasOneBestAndOneWorst() {
    XCTAssertEqual(extremes([8.1, 9.2, 7, 8, 8.2, 8.3]), ["2", "3"])
  }

  /// Breaking Bad: «Фелина» and «Без лица» at 9.8, «Муха» and «Открытый дом» at 7.9.
  func testOfASharedScoreTheMoreVotedTakesTheBadge() {
    let shared: [(String, Double, Int)] = [
      ("4x3", 7.9, 59_564), ("3x10", 7.9, 101_022), ("3x4", 8.1, 50_880), ("4x2", 8.2, 49_249),
      ("4x13", 9.8, 163_617), ("5x16", 9.8, 301_035), ("3x13", 9.7, 80_308), ("5x14", 9.5, 512_904),
    ]
    let episodes = shared.compactMap { EpisodeHighlights.Episode(id: $0.0, score: EpisodeScore($0.1, votes: $0.2)) }
    let found = EpisodeHighlights.extremes(of: episodes, episodeCount: episodes.count)
    XCTAssertEqual(found.highest, "5x16")
    XCTAssertEqual(found.lowest, "3x10")
  }

  /// Votes settle a shared score only: never a lower one over a higher.
  func testMoreVotesDoNotOutweighAHigherScore() {
    let few = EpisodeHighlights.Episode(id: "few", score: EpisodeScore(9.8, votes: 500))
    let many = EpisodeHighlights.Episode(id: "many", score: EpisodeScore(9.5, votes: 90_000))
    let found = EpisodeHighlights.extremes(of: self.episodes([8.1, 8, 7, 8, 8.2, 8.3]) + [few, many].compactMap(\.self),
                                           episodeCount: 8)
    XCTAssertEqual(found.highest, "few")
  }

  func testAnEvenOrAShortSeriesHasNoBadges() {
    XCTAssertEqual(extremes([8.5, 8.6, 8.6, 8.6, 8.6, 8.7]), [nil, nil])
    XCTAssertEqual(extremes([7, 8, 9]), [nil, nil])
  }

  func testNoBadgesWhileManyEpisodesHaveNoScore() {
    let found = EpisodeHighlights.extremes(of: episodes([8.1, 9.2, 7, 8, 8.2, 8.3]), episodeCount: 20)
    XCTAssertNil(found.highest)
    XCTAssertNil(found.lowest)
  }

  func testABarelyRatedEpisodeIsNotTheWorst() {
    let fresh = EpisodeHighlights.Episode(id: "new", score: EpisodeScore(3, votes: 20))
    let found = EpisodeHighlights.extremes(of: episodes([8.1, 9.2, 7, 8, 8.2, 8.3]) + [fresh].compactMap(\.self),
                                           episodeCount: 7)
    XCTAssertEqual(found.lowest, "3")
    XCTAssertNil(EpisodeHighlights.Episode(id: "x", score: EpisodeScore(9.9, votes: 4)))
  }

  // MARK: The best

  func testTheBestAreOnlyForALongShowAndSkipTheBarelyRated() {
    let long = episodes((1...40).map { 5 + Double($0) / 10 })
    let fresh = [EpisodeHighlights.Episode(id: "new", score: EpisodeScore(9.9, votes: 20))].compactMap(\.self)
    XCTAssertEqual(Array(EpisodeHighlights.best(of: long).prefix(3)), ["40", "39", "38"])
    XCTAssertEqual(EpisodeHighlights.best(of: long).count, 10)
    XCTAssertEqual(EpisodeHighlights.best(of: long + fresh).first, "40")
    XCTAssertTrue(EpisodeHighlights.best(of: Array(long.prefix(12))).isEmpty)
  }
}
