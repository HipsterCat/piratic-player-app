import CoreModels
import Foundation
import PiraticMetadata
import XCTest
@testable import Trackers

/// What each service is sent and which ratings it takes. Nothing here talks to a service.
final class TrackerBodiesTests: XCTestCase {
  private func simklHistory(ids: [String: String], season: Int?, episode: Int?, isSeries: Bool,
                            watchedAt: Date = Date()) -> [String: Any]? {
    WatchHistoryBodies.history(SimklTracker.knownIDs(ids), season: season, episode: episode, isSeries: isSeries,
                               watchedAt: watchedAt)
  }

  private var everyTracker: [any Tracker] {
    let connection = TrackerConnection { .signedOut }
    let seasons = AnimeSeasonIDs()
    return [SimklTracker(clientID: nil, connection: connection),
            ShikimoriTracker(seasons: seasons, userID: { nil }, connection: connection),
            AniListTracker(seasons: seasons, connection: connection),
            TraktTracker(clientID: nil, connection: connection),
            WetrakrTracker(clientID: nil, connection: connection),
            MyShowsTracker(connection: connection)]
  }

  func testFilmGoesUnderMoviesWithEveryKnownID() throws {
    let body = try XCTUnwrap(simklHistory(
      ids: ["imdb": "tt0133093", "tmdb": "movie/603", "kinopoisk": "301", "kinopub": "56"],
      season: nil, episode: nil, isSeries: false, watchedAt: Date(timeIntervalSince1970: 0)))
    let movie = try XCTUnwrap((body["movies"] as? [[String: Any]])?.first)
    let ids = try XCTUnwrap(movie["ids"] as? [String: Any])
    XCTAssertEqual(ids["imdb"] as? String, "tt0133093")
    XCTAssertEqual(ids["tmdb"] as? Int, 603)
    XCTAssertEqual(ids["kinopoisk"] as? Int, 301)
    XCTAssertNil(ids["kinopub"])
    XCTAssertEqual(movie["watched_at"] as? String, "1970-01-01T00:00:00Z")
  }

  func testEpisodeGoesUnderItsShowSeasonAndNumber() throws {
    let body = try XCTUnwrap(simklHistory(
      ids: ["mal": "52991"], season: 1, episode: 3, isSeries: true))
    let show = try XCTUnwrap((body["shows"] as? [[String: Any]])?.first)
    XCTAssertEqual((show["ids"] as? [String: Any])?["mal"] as? Int, 52991)
    let season = try XCTUnwrap((show["seasons"] as? [[String: Any]])?.first)
    XCTAssertEqual(season["number"] as? Int, 1)
    XCTAssertEqual(((season["episodes"] as? [[String: Any]])?.first)?["number"] as? Int, 3)
  }

  func testNothingWithoutAnIDOrAnEpisode() {
    XCTAssertNil(simklHistory(ids: ["kinopub": "1"], season: nil, episode: nil, isSeries: false))
    XCTAssertNil(simklHistory(ids: ["imdb": "tt1"], season: 1, episode: nil, isSeries: true))
  }

  // MARK: Trakt / WeTrakr

  func testScrobbleBodyNamesTheEpisodeOfTheShow() throws {
    let item = ScrobbleItem(kinopubID: 1, season: 2, episode: 5)
    let body = try XCTUnwrap(WatchHistoryBodies.scrobble(
      ids: ["imdb": "tt0903747", "tmdb": "tv/1396", "tvdb": "81189", "mal": "1"], item: item, progress: 42.123))
    let ids = try XCTUnwrap((body["show"] as? [String: Any])?["ids"] as? [String: Any])
    XCTAssertEqual(ids["tmdb"] as? Int, 1396)
    XCTAssertEqual(ids["tvdb"] as? Int, 81189)
    XCTAssertNil(ids["mal"], "Trakt and WeTrakr take no MAL id")
    let episode = try XCTUnwrap(body["episode"] as? [String: Any])
    XCTAssertEqual(episode["season"] as? Int, 2)
    XCTAssertEqual(episode["number"] as? Int, 5)
    XCTAssertEqual(body["progress"] as? Double, 42.12)
  }

  func testScrobbleBodyOfAFilm() throws {
    let item = ScrobbleItem(kinopubID: 1, season: nil, episode: nil)
    let body = try XCTUnwrap(WatchHistoryBodies.scrobble(ids: ["imdb": "tt0133093"], item: item, progress: 100))
    XCTAssertEqual(((body["movie"] as? [String: Any])?["ids"] as? [String: Any])?["imdb"] as? String, "tt0133093")
    XCTAssertNil(WatchHistoryBodies.scrobble(ids: ["kinopub": "1"], item: item, progress: 10))
  }

  // MARK: MyShows

  func testMyShowsBodyOfAnEpisode() throws {
    let body = try XCTUnwrap(MyShowsTracker.watchBody(
      ids: ["imdb": "tt0903747", "tmdb": "tv/1396", "tvdb": "81189", "kinopoisk": "404900", "kinopub": "1"],
      season: 2, episode: 5, progress: 42.123))
    let ids = try XCTUnwrap((body["show"] as? [String: Any])?["ids"] as? [String: Any])
    XCTAssertEqual(ids["tmdb"] as? String, "1396", "MyShows takes TMDB and TVDB ids as strings")
    XCTAssertEqual(ids["tvdb"] as? String, "81189")
    XCTAssertEqual(ids["kinopoisk"] as? Int, 404900)
    XCTAssertNil(ids["kinopub"])
    XCTAssertEqual((body["episode"] as? [String: Any])?["number"] as? Int, 5)
    XCTAssertEqual(body["progress"] as? Double, 42.12)
    XCTAssertNil(body["movie"])
  }

  func testMyShowsBodyOfAFilmKnownOnlyToKinopoisk() throws {
    let body = try XCTUnwrap(MyShowsTracker.watchBody(ids: ["kinopoisk": "301"], season: nil, episode: nil, progress: 100))
    XCTAssertEqual(((body["movie"] as? [String: Any])?["ids"] as? [String: Any])?["kinopoisk"] as? Int, 301)
    XCTAssertNil(MyShowsTracker.watchBody(ids: ["kinopub": "1"], season: nil, episode: nil, progress: 100))
    XCTAssertNil(MyShowsTracker.watchBody(ids: ["kinopoisk": "301"], season: 1, episode: nil, progress: 100))
  }

  func testOutcomeOfAnAnswer() {
    XCTAssertEqual(TrackerConnection.outcome(status: 201), .done)
    XCTAssertEqual(TrackerConnection.outcome(status: 409), .done, "Trakt: already scrobbled")
    XCTAssertEqual(TrackerConnection.outcome(status: 401), .drop)
    XCTAssertEqual(TrackerConnection.outcome(status: 429), .retry)
    XCTAssertEqual(TrackerConnection.outcome(status: 503), .retry)
    XCTAssertEqual(TrackerConnection.outcome(status: nil), .retry, "no network")
  }

  // MARK: Who takes what

  func testServicesTakeOnlyWhatTheyHaveARatingFor() {
    let film = TrackerSubject(itemID: 1, isSeries: false)
    let series = TrackerSubject(itemID: 1, isSeries: true)
    let short = TrackerSubject(itemID: 1, isSeries: true, isSingleSeason: true)
    let season = TrackerSubject(itemID: 1, isSeries: true, season: 2)
    let episode = TrackerSubject(itemID: 1, isSeries: true, season: 2, episode: 3)
    func takers(_ subject: TrackerSubject) -> [ProviderID] {
      everyTracker.filter { $0.rates(subject) }.map(\.id)
    }
    XCTAssertEqual(takers(film), [.simkl, .shikimori, .anilist, .trakt, .wetrakr])
    XCTAssertEqual(takers(series), [.simkl, .trakt, .wetrakr])
    XCTAssertEqual(takers(short), [.simkl, .shikimori, .anilist, .trakt, .wetrakr])
    XCTAssertEqual(takers(season), [.shikimori, .anilist, .trakt, .wetrakr])
    XCTAssertEqual(takers(episode), [.trakt, .wetrakr])
  }

  // MARK: Bodies

  private let known: [String: Any] = ["tmdb": 1396]
  private let day = Date(timeIntervalSince1970: 0)

  private func json(_ body: [String: Any]?) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: XCTUnwrap(body), options: .sortedKeys), as: UTF8.self)
  }

  func testRatingSitsOnWhatWasRated() throws {
    func body(_ isSeries: Bool, _ season: Int?, _ episode: Int?, _ score: Int = 8) throws -> String {
      try json(WatchHistoryBodies.rating(known, isSeries: isSeries, season: season, episode: episode, score: score, ratedAt: nil))
    }
    XCTAssertEqual(try body(false, nil, nil), #"{"movies":[{"ids":{"tmdb":1396},"rating":8}]}"#)
    XCTAssertEqual(try body(true, nil, nil), #"{"shows":[{"ids":{"tmdb":1396},"rating":8}]}"#)
    XCTAssertEqual(try body(true, 2, nil), #"{"shows":[{"ids":{"tmdb":1396},"seasons":[{"number":2,"rating":8}]}]}"#)
    XCTAssertEqual(try body(true, 2, 5),
                   #"{"shows":[{"ids":{"tmdb":1396},"seasons":[{"episodes":[{"number":5,"rating":8}],"number":2}]}]}"#)
    XCTAssertEqual(try body(true, 2, nil, 0), #"{"shows":[{"ids":{"tmdb":1396},"seasons":[{"number":2}]}]}"#, "a removal")
    XCTAssertNil(WatchHistoryBodies.rating([:], isSeries: false, season: nil, episode: nil, score: 8, ratedAt: day))
  }

  func testRatingCarriesItsDate() throws {
    let body = try json(WatchHistoryBodies.rating(known, isSeries: false, season: nil, episode: nil, score: 8, ratedAt: day))
    XCTAssertTrue(body.contains(#""rated_at":"1970-01-01T00:00:00Z""#), body)
  }

  func testASeasonsMarkNamesItsEpisodes() throws {
    let plays = [EpisodeNumber(season: 1, episode: 2), EpisodeNumber(season: 1, episode: 1), EpisodeNumber(season: 2, episode: 1)]
    XCTAssertEqual(try json(WatchHistoryBodies.plays(known, isSeries: true, plays: plays, stamp: ["watched_at": "unknown"])),
                   #"{"shows":[{"ids":{"tmdb":1396},"seasons":[{"episodes":[{"number":1,"watched_at":"unknown"},{"number":2,"watched_at":"unknown"}],"number":1},{"episodes":[{"number":1,"watched_at":"unknown"}],"number":2}]}]}"#)
    XCTAssertNil(WatchHistoryBodies.plays(known, isSeries: true, plays: [], stamp: [:]), "a show alone would mark all of it")
  }

  // MARK: Queue

  func testAQueueOfAnEarlierVersionStillReads() throws {
    let old = #"[{"id":"4B0C1C0E-0B0A-4B55-9E0D-0D6C5B2B7A11","service":"trakt","kinopubID":5,"season":1,"episode":2,"watchedAt":0,"attempts":1,"notBefore":0}]"#
    let job = try XCTUnwrap(JSONDecoder().decode([TrackerJob].self, from: Data(old.utf8)).first)
    XCTAssertNil(job.score)
    XCTAssertNil(job.plays)
  }

  func testARatingDoesNotStandInForAWatchedMark() {
    let mark = TrackerJob(service: .trakt, kinopubID: 5, season: 1, episode: 2, watchedAt: day)
    var rating = mark
    rating.score = 8
    var newer = rating
    newer.score = 3
    XCTAssertFalse(mark.repeats(rating))
    XCTAssertTrue(newer.repeats(rating))
  }

  /// Episodes 1–3 still wait when 4 is marked: both have to arrive.
  func testAWaitingMarkIsReplacedOnlyByOneThatCoversIt() {
    func mark(_ episodes: ClosedRange<Int>) -> TrackerJob {
      var job = TrackerJob(service: .trakt, kinopubID: 5, season: 1, watchedAt: day)
      job.plays = episodes.map { EpisodeNumber(season: 1, episode: $0) }
      return job
    }
    XCTAssertFalse(mark(1...3).repeats(mark(4...4)))
    XCTAssertTrue(mark(1...3).repeats(mark(1...4)))
    XCTAssertTrue(mark(1...3).repeats(mark(1...3)))
  }

  func testAniListRefusingInsideA200IsNotTakenForSaved() {
    func outcome(_ body: String, _ status: Int = 200) -> TrackerOutcome {
      AniListTracker.outcome(Data(body.utf8), status: status)
    }
    XCTAssertEqual(outcome(#"{"data":{"SaveMediaListEntry":{"id":1}}}"#), .done)
    XCTAssertEqual(outcome(#"{"errors":[{"message":"validation","status":400}]}"#), .drop)
    XCTAssertEqual(outcome(#"{"errors":[{"message":"Too Many Requests.","status":429}]}"#), .retry)
    XCTAssertEqual(outcome(#"{"errors":[{"message":"?"}]}"#), .retry)
    XCTAssertEqual(outcome("", 500), .retry)
  }
}
