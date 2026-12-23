import XCTest
@testable import PiraticMedia

final class EpisodeHighlightsTests: XCTestCase {

  private func episode(_ id: String, imdb: Double? = nil, votes: Int = 1_000,
                       tmdb: Double? = nil, tmdbVotes: Int = 50) -> EpisodeHighlights.Episode {
    EpisodeHighlights.Episode(id: id, imdb: .init(imdb, votes: votes), tmdb: .init(tmdb, votes: tmdbVotes))
  }

  func testASeasonNamesItsBestAndItsWorst() {
    let extremes = EpisodeHighlights.extremes(of: [
      episode("1", imdb: 8.1), episode("2", imdb: 9.2), episode("3", imdb: 7.0), episode("4", imdb: 8.0),
    ])
    XCTAssertEqual(extremes?.highest, "2")
    XCTAssertEqual(extremes?.lowest, "3")
  }

  func testTiesGoToTheBiggerAudienceAtBothEnds() {
    let extremes = EpisodeHighlights.extremes(of: [
      episode("1", imdb: 9.0, votes: 100), episode("2", imdb: 9.0, votes: 900),
      episode("3", imdb: 7.0, votes: 100), episode("4", imdb: 7.0, votes: 900),
    ])
    XCTAssertEqual(extremes?.highest, "2")
    XCTAssertEqual(extremes?.lowest, "4")
  }

  func testAShortOrAnEvenSeasonHasNoBadges() {
    XCTAssertNil(EpisodeHighlights.extremes(of: [
      episode("1", imdb: 8), episode("2", imdb: 9), episode("3", imdb: 7),
    ]))
    XCTAssertNil(EpisodeHighlights.extremes(of: (1...8).map { episode("\($0)", imdb: 8) }))
  }

  func testAHandfulOfVotesIsNoScore() {
    XCTAssertNil(EpisodeHighlights.Score(9.9, votes: 4))
    XCTAssertNil(EpisodeHighlights.Score(0, votes: 400))
    XCTAssertNil(EpisodeHighlights.Score(8, votes: nil))
  }

  /// IMDb's and TMDB's scores never meet in one ranking.
  func testOneSourceRanksASeason() {
    let extremes = EpisodeHighlights.extremes(of: [
      episode("1", imdb: 8.1, tmdb: 9.9), episode("2", imdb: 8.4, tmdb: 7), episode("3", imdb: 8.2, tmdb: 7),
      episode("4", imdb: 8.0, tmdb: 8), episode("5", tmdb: 10),
    ])
    XCTAssertEqual(extremes?.highest, "2")
    XCTAssertEqual(extremes?.lowest, "4")
  }

  func testTheBestAreOnlyForALongShowAndSkipTheBarelyRated() {
    let long = (1...40).map { episode("\($0)", imdb: 5 + Double($0) / 10) }
    XCTAssertEqual(EpisodeHighlights.best(of: long).prefix(3), ["40", "39", "38"])
    XCTAssertEqual(EpisodeHighlights.best(of: long).count, 10)
    XCTAssertEqual(EpisodeHighlights.best(of: long + [episode("new", imdb: 9.9, votes: 20)]).first, "40")
    XCTAssertTrue(EpisodeHighlights.best(of: Array(long.prefix(12))).isEmpty)
  }
}
