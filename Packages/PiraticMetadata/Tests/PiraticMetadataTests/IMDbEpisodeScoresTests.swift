import XCTest
@testable import PiraticMetadata

/// Worker `/v1/imdb/{tt}/episodes` laid over the TMDB schedule (Sasha 2026-12-07).
final class IMDbEpisodeScoresTests: XCTestCase {

  /// Breaking Bad season 1 as D1 held it on 2026-12-07 (votes rounded).
  private func breakingBad() throws -> [IMDbEpisodeScores.Key: IMDbEpisodeScores.Score] {
    let json = #"{"id":"tt0903747","episodes":[{"id":"tt0959621","season":1,"episode":1,"rating":9.1,"votes":88403},{"id":"tt1054724","season":1,"episode":2,"rating":8.6,"votes":65700},{"id":"tt1054725","season":1,"episode":3,"rating":8.7,"votes":63299},{"id":"tt1054726","season":1,"episode":4,"rating":8.2,"votes":60837},{"id":"tt1054727","season":1,"episode":5,"rating":8.2,"votes":59879},{"id":"tt1054728","season":1,"episode":6,"rating":9.3,"votes":69502},{"id":"tt1054729","season":1,"episode":7,"rating":8.8,"votes":60751},{"id":"tt0","season":null,"episode":null,"rating":7,"votes":3}]}"#
    let dto = try JSONDecoder().decode(IMDbEpisodeScores.DTO.self, from: Data(json.utf8))
    return IMDbEpisodeScores.scores(from: dto)
  }

  func testOverlayFillsMatchingEpisodes() throws {
    let scores = try breakingBad()
    XCTAssertEqual(scores.count, 7)
    let tmdb = (1...7).map { EpisodeSchedule(episodeNumber: $0, seasonNumber: 1, voteAverage: 8.4, voteCount: 283, isSeasonFinale: false) }
    let out = IMDbEpisodeScores.overlay(tmdb, with: scores)
    XCTAssertEqual(out[2].imdbRating, 8.7)
    XCTAssertEqual(out[2].imdbVotes, 63299)
    XCTAssertEqual(out[2].voteAverage, 8.4, "TMDB's own score stays")
    XCTAssertEqual(out[2].imdbID, "tt1054725", "the episode's own IMDb page, for the Info's «…»")
  }

  func testCardScoreIsKept() throws {
    var row = EpisodeSchedule(episodeNumber: 3, seasonNumber: 1, isSeasonFinale: false)
    row.imdbRating = 8.8
    row.imdbVotes = 70000
    let rows = (1...7).map { $0 == 3 ? row : EpisodeSchedule(episodeNumber: $0, seasonNumber: 1, isSeasonFinale: false) }
    let out = IMDbEpisodeScores.overlay(rows, with: try breakingBad())
    XCTAssertEqual(out[2].imdbRating, 8.8)
    XCTAssertEqual(out[2].imdbID, "tt1054725", "the id joins a card score too")
  }

  /// A season IMDb counts far more episodes in than the list (merged seasons) is left alone.
  func testDisagreeingSeasonIsSkipped() throws {
    let rows = (1...3).map { EpisodeSchedule(episodeNumber: $0, seasonNumber: 1, isSeasonFinale: false) }
    let out = IMDbEpisodeScores.overlay(rows, with: try breakingBad())
    XCTAssertTrue(out.allSatisfy { $0.imdbRating == nil })
  }

  /// A season still airing: TMDB lists 10, IMDb has rated the 7 aired; those 7 get scores.
  func testAiringSeasonKeepsRatedEpisodes() throws {
    let rows = (1...10).map { EpisodeSchedule(episodeNumber: $0, seasonNumber: 1, isSeasonFinale: false) }
    let out = IMDbEpisodeScores.overlay(rows, with: try breakingBad())
    XCTAssertEqual(out.compactMap(\.imdbRating).count, 7)
    XCTAssertNil(out[9].imdbRating)
  }

  /// IMDb's plot fills only an episode no source wrote a synopsis for (Dexter: Resurrection 2x09).
  func testPlotIsTheLastSynopsisRung() throws {
    let json = #"{"id":"tt14471446","episodes":[{"id":"tt1","season":2,"episode":8,"rating":8.9,"votes":900,"plot":"IMDb eight."},{"id":"tt2","season":2,"episode":9,"rating":null,"votes":null,"plot":"Dexter races to stay ahead of both the NYPD."}]}"#
    let dto = try JSONDecoder().decode(IMDbEpisodeScores.DTO.self, from: Data(json.utf8))
    var eight = EpisodeSchedule(episodeNumber: 8, seasonNumber: 2, isSeasonFinale: false)
    eight.overview = "Есть описание."
    let nine = EpisodeSchedule(episodeNumber: 9, seasonNumber: 2, isSeasonFinale: false)
    let out = IMDbEpisodeScores.overlay([eight, nine], with: IMDbEpisodeScores.scores(from: dto),
                                        plots: IMDbEpisodeScores.plots(from: dto))
    XCTAssertEqual(out[0].overview, "Есть описание.")
    XCTAssertNil(out[0].overviewSource)
    XCTAssertEqual(out[0].imdbRating, 8.9)
    XCTAssertEqual(out[1].overview, "Dexter races to stay ahead of both the NYPD.")
    XCTAssertEqual(out[1].overviewSource, "IMDb")
  }

  /// `/v1/ratings/episode` for The Last of Us 1x03 shape, Metacritic like Breaking Bad 1x03.
  func testEpisodeSiteRatingsDecode() throws {
    let json = #"{"imdb":"tt0903747","season":1,"episode":3,"rotten_tomatoes":{"url":"u","critics":{"score":98,"votes":50,"average":9.9}},"metacritic_user":{"url":"m","score":9,"votes":37}}"#
    let dto = try JSONDecoder().decode(EpisodeSiteRatings.DTO.self, from: Data(json.utf8))
    let ratings = EpisodeSiteRatings(dto)
    XCTAssertEqual(ratings.rottenTomatoes, 98)
    XCTAssertEqual(ratings.rottenTomatoesVotes, 50)
    XCTAssertEqual(ratings.metacriticUser, 9)
    XCTAssertEqual(ratings.metacriticUserVotes, 37)
    let none = try JSONDecoder().decode(EpisodeSiteRatings.DTO.self,
                                        from: Data(#"{"rotten_tomatoes":null,"metacritic_user":{"score":"x"}}"#.utf8))
    XCTAssertTrue(EpisodeSiteRatings(none).isEmpty)
  }
}
