import XCTest
@testable import PiraticMetadata

/// Worker `/v1/episodes/scores` laid over the schedule (Sasha 2026-12-20).
final class EpisodeServiceScoresTests: XCTestCase {

  /// Breaking Bad 1x01–1x02 and an anime-shaped MAL row, as the worker answers (trimmed).
  private let json = #"""
  {"kinopub":7,"sources":[{"id":"imdb","label":"IMDb","logo":"imdb","scale":10},
   {"id":"trakt","label":"Trakt","logo":"trakt","scale":10},
   {"id":"mal","label":"MyAnimeList","logo":"myAnimeList","scale":5},
   {"id":"kitsu","label":"Kitsu","logo":null,"scale":100},
   {"id":"future","label":"Future","logo":"notAMark","scale":10}],
   "episodes":{"1":{"1":{"imdb":{"id":"tt0959621","value":9,"votes":50000,"score":9,"url":"https://www.imdb.com/title/tt0959621/"},
                         "trakt":{"id":"62085","value":8.21,"votes":23011,"score":8.21,"url":null},
                         "kitsu":{"id":"100","value":null,"votes":null,"score":null,"url":null},
                         "future":{"id":"f1","value":7,"votes":3,"score":7,"url":"http://insecure.example"}},
                    "2":{"trakt":"broken","mal":{"id":"16498/2","value":4.45,"votes":null,"score":8.9,"url":null}}},
                "x":{"1":{"trakt":{"id":"1","score":5}}}}}
  """#

  private func scores() throws -> [EpisodeServiceScores.Key: [EpisodeServiceScore]] {
    let dto = try JSONDecoder().decode(EpisodeServiceScores.DTO.self, from: Data(json.utf8))
    return EpisodeServiceScores.scores(from: dto)
  }

  func testDecodesEveryServiceInTheWorkersOrder() throws {
    let all = try scores()
    let first = try XCTUnwrap(all[.init(season: 1, episode: 1)])
    XCTAssertEqual(first.map(\.source), ["imdb", "trakt", "kitsu", "future"])
    XCTAssertEqual(first[1].score, 8.21)
    XCTAssertEqual(first[1].votes, 23011)
    XCTAssertEqual(first[1].label, "Trakt")
    XCTAssertEqual(first[2].id, "100", "Kitsu keeps no score, its id is still there")
    XCTAssertNil(first[2].score)
    XCTAssertNil(first[3].url, "only https pages")
  }

  func testAnOddEntryDropsOnlyItself() throws {
    let second = try XCTUnwrap(try scores()[.init(season: 1, episode: 2)])
    XCTAssertEqual(second.map(\.source), ["mal"])
    XCTAssertEqual(second[0].score, 8.9)
  }

  func testOverlayPutsThemOnTheSameNumbers() throws {
    let rows = (1...3).map { EpisodeSchedule(episodeNumber: $0, seasonNumber: 1, isSeasonFinale: false) }
    let out = EpisodeServiceScores.overlay(rows, with: try scores())
    XCTAssertEqual(out[0].serviceScores.count, 4)
    XCTAssertEqual(out[1].serviceScores.first?.source, "mal")
    XCTAssertTrue(out[2].serviceScores.isEmpty)
  }

  /// The whole series from two answers: what is known keeps its name, the rest are numbers
  /// with scores, and IMDb adds only a season nobody else numbers.
  func testSeriesOfKnownAndScoredEpisodes() throws {
    let known = [EpisodeSchedule(episodeNumber: 1, seasonNumber: 1, name: "Pilot")]
    let imdb: [EpisodeServiceScores.Key: IMDbEpisodeScores.Score] = [
      .init(season: 1, episode: 1): .init(rating: 9, votes: 10),
      .init(season: 1, episode: 3): .init(rating: 8, votes: 10),
      .init(season: 2, episode: 1): .init(rating: 7, votes: 10),
    ]
    let all = EpisodeServiceScores.series(known: known, imdb: imdb, services: try scores()).episodes
    XCTAssertEqual(all.map { "\($0.seasonNumber)x\($0.episodeNumber)" }, ["1x1", "1x2", "2x1"])
    XCTAssertEqual(all[0].name, "Pilot")
    XCTAssertEqual(all[0].imdbRating, 9)
    XCTAssertEqual(all[1].serviceScores.map(\.source), ["mal"])
    XCTAssertEqual(all[2].imdbRating, 7)
  }

  /// One Piece: one season on IMDb, many on TMDB, two of them opened. All of IMDb's, not two seasons.
  func testASeriesIMDbNumbersAnotherWayKeepsEveryEpisode() {
    let known = (1...2).flatMap { season in
      (1...10).map { EpisodeSchedule(episodeNumber: $0, seasonNumber: season, voteAverage: 8, voteCount: 20) }
    }
    let imdb = Dictionary(uniqueKeysWithValues: (1...100).map {
      (EpisodeServiceScores.Key(season: 1, episode: $0), IMDbEpisodeScores.Score(rating: 8.5, votes: 1000))
    })
    let all = EpisodeServiceScores.series(known: known, imdb: imdb, services: [:])
    XCTAssertTrue(all.isIMDbNumbered)
    XCTAssertEqual(all.episodes.count, 100)
    XCTAssertTrue(all.episodes.allSatisfy { $0.seasonNumber == 1 && $0.imdbRating == 8.5 })
  }

  /// A service that rated six of ten episodes does not make the season six long.
  func testAPartlyScoredSeasonKeepsIMDbsEpisodes() {
    let imdb = Dictionary(uniqueKeysWithValues: (1...10).map {
      (EpisodeServiceScores.Key(season: 1, episode: $0), IMDbEpisodeScores.Score(rating: 8, votes: 100))
    })
    let services = Dictionary(uniqueKeysWithValues: (1...6).map {
      (EpisodeServiceScores.Key(season: 1, episode: $0),
       [EpisodeServiceScore(source: "trakt", label: "Trakt", logo: nil, score: 7, votes: 10, id: nil, url: nil)])
    })
    let all = EpisodeServiceScores.series(known: [], imdb: imdb, services: services)
    XCTAssertFalse(all.isIMDbNumbered)
    XCTAssertEqual(all.episodes.count, 10)
    XCTAssertTrue(all.episodes.allSatisfy { $0.imdbRating == 8 })
    XCTAssertEqual(all.episodes.filter { !$0.serviceScores.isEmpty }.count, 6)
  }

  func testAnAnswerSaysWhenAServiceIsStillMissing() {
    XCTAssertTrue(EpisodeServiceScores.isPartial(Data(#"{"kinopub":1,"partial":true,"sources":[],"episodes":{}}"#.utf8)))
    XCTAssertFalse(EpisodeServiceScores.isPartial(Data(#"{"kinopub":1,"sources":[],"episodes":{}}"#.utf8)))
    XCTAssertFalse(EpisodeServiceScores.isPartial(Data()))
  }
}
