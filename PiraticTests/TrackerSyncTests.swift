//
//  TrackerSyncTests.swift
//  PiraticTests
//
//  What a finished film or episode sends to Simkl's /sync/history.
//

import XCTest
@testable import Piratic

@MainActor
final class TrackerSyncTests: XCTestCase {
  func testFilmGoesUnderMoviesWithEveryKnownID() throws {
    let body = try XCTUnwrap(TrackerSync.simklHistory(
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
    let body = try XCTUnwrap(TrackerSync.simklHistory(
      ids: ["mal": "52991"], season: 1, episode: 3, isSeries: true))
    let show = try XCTUnwrap((body["shows"] as? [[String: Any]])?.first)
    XCTAssertEqual((show["ids"] as? [String: Any])?["mal"] as? Int, 52991)
    let season = try XCTUnwrap((show["seasons"] as? [[String: Any]])?.first)
    XCTAssertEqual(season["number"] as? Int, 1)
    XCTAssertEqual(((season["episodes"] as? [[String: Any]])?.first)?["number"] as? Int, 3)
  }

  func testNothingWithoutAnIDOrAnEpisode() {
    XCTAssertNil(TrackerSync.simklHistory(ids: ["kinopub": "1"], season: nil, episode: nil, isSeries: false))
    XCTAssertNil(TrackerSync.simklHistory(ids: ["imdb": "tt1"], season: 1, episode: nil, isSeries: true))
  }

  // MARK: Trakt / WeTrakr

  func testScrobbleBodyNamesTheEpisodeOfTheShow() throws {
    let item = TrackerScrobbler.Item(kinopubID: 1, season: 2, episode: 5)
    let body = try XCTUnwrap(TrackerScrobbler.scrobbleBody(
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
    let item = TrackerScrobbler.Item(kinopubID: 1, season: nil, episode: nil)
    let body = try XCTUnwrap(TrackerScrobbler.scrobbleBody(ids: ["imdb": "tt0133093"], item: item, progress: 100))
    XCTAssertEqual(((body["movie"] as? [String: Any])?["ids"] as? [String: Any])?["imdb"] as? String, "tt0133093")
    XCTAssertNil(TrackerScrobbler.scrobbleBody(ids: ["kinopub": "1"], item: item, progress: 10))
  }

  // MARK: MyShows

  func testMyShowsBodyOfAnEpisode() throws {
    let body = try XCTUnwrap(MyShowsAccount.watchBody(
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
    let body = try XCTUnwrap(MyShowsAccount.watchBody(ids: ["kinopoisk": "301"], season: nil, episode: nil, progress: 100))
    XCTAssertEqual(((body["movie"] as? [String: Any])?["ids"] as? [String: Any])?["kinopoisk"] as? Int, 301)
    XCTAssertNil(MyShowsAccount.watchBody(ids: ["kinopub": "1"], season: nil, episode: nil, progress: 100))
    XCTAssertNil(MyShowsAccount.watchBody(ids: ["kinopoisk": "301"], season: 1, episode: nil, progress: 100))
  }

  func testMyShowsTokenAsPasted() {
    XCTAssertEqual(MyShowsAccount.normalized("  Bearer abc.def\n"), "abc.def")
    XCTAssertNil(MyShowsAccount.normalized("  \n"))
    XCTAssertNil(MyShowsAccount.normalized("токен"), "a header takes ASCII only")
  }

  // MARK: Settings › Watch Tracking

  func testEveryTrackerHasItsOwnHistorySwitch() {
    let keys = Integration.trackers.compactMap { $0.trackingKey(.watched) }
    XCTAssertEqual(keys.count, Integration.trackers.count)
    XCTAssertEqual(Set(keys).count, keys.count)
    XCTAssertFalse(keys.contains { $0.contains(".") }, "TVSettingKit reads a dot as a path")
  }

  func testWhatGoesWhere() {
    XCTAssertEqual(Integration.Tracked.watchingNow.trackers, [.trakt, .wetrakr])
    XCTAssertEqual(Integration.Tracked.watched.trackers, Integration.trackers)
    XCTAssertEqual(Integration.Tracked.bookmarks.trackers, [.trakt])
    XCTAssertNil(Integration.plex.trackingKey(.watched))
    XCTAssertEqual(Integration.Tracked.ratings.trackers, Integration.trackers.filter { $0 != .myShows })
    XCTAssertEqual(Integration.trakt.trackingSwitches.count, 3)
    XCTAssertEqual(Integration.simkl.trackingSwitches.count, 2)
    XCTAssertEqual(Integration.myShows.trackingSwitches.count, 1)
  }

  func testOutcomeOfAnAnswer() {
    XCTAssertEqual(TrackerSync.outcome(status: 201), .done)
    XCTAssertEqual(TrackerSync.outcome(status: 409), .done, "Trakt: already scrobbled")
    XCTAssertEqual(TrackerSync.outcome(status: 401), .drop)
    XCTAssertEqual(TrackerSync.outcome(status: 429), .retry)
    XCTAssertEqual(TrackerSync.outcome(status: 503), .retry)
    XCTAssertEqual(TrackerSync.outcome(status: nil), .retry, "no network")
  }
}
