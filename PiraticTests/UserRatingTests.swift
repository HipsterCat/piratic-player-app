//
//  UserRatingTests.swift
//  PiraticTests
//
//  The viewer's ratings: kept, merged between devices, and what each service is sent. No
//  test here talks to a service.
//

import XCTest
@testable import Piratic

@MainActor
final class UserRatingTests: XCTestCase {
  private func makeStore() -> (UserRatingStore, UserDefaults) {
    let suite = "UserRatingTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
    return (UserRatingStore(defaults: defaults, cloud: nil), defaults)
  }

  // MARK: Store

  func testTitleSeasonAndEpisodeAreSeparateAndKept() {
    let (store, defaults) = makeStore()
    store.setScore(9, itemID: 7)
    store.setScore(8, itemID: 7, season: 1)
    store.setScore(6, itemID: 7, season: 1, episode: 3)
    let reopened = UserRatingStore(defaults: defaults, cloud: nil)
    XCTAssertEqual(reopened.score(itemID: 7), 9)
    XCTAssertEqual(reopened.score(itemID: 7, season: 1), 8)
    XCTAssertEqual(reopened.score(itemID: 7, season: 1, episode: 3), 6)
    XCTAssertNil(reopened.score(itemID: 7, season: 2))
  }

  func testARatingTakenBackBeatsTheOlderOneOfAnotherDevice() {
    let old = Date(timeIntervalSince1970: 100), new = Date(timeIntervalSince1970: 200)
    let merged = UserRatingStore.merged(["7": UserRating(score: 0, ratedAt: new)],
                                        ["7": UserRating(score: 9, ratedAt: old), "8": UserRating(score: 5, ratedAt: old)])
    XCTAssertEqual(merged["7"]?.score, 0)
    XCTAssertEqual(merged["8"]?.score, 5)
    XCTAssertEqual(UserRatingStore.decode(UserRatingStore.encode(merged)), merged)
  }

  // MARK: The sheet's first state

  func testAWholeSeasonIsNeverMarkedUnasked() {
    let film = RatingTarget(itemID: 1, isSeries: false, name: "A")
    let episode = RatingTarget(itemID: 1, isSeries: true, season: 1, episode: 1, name: "A")
    let season = RatingTarget(itemID: 1, isSeries: true, season: 1, name: "A")
    let series = RatingTarget(itemID: 1, isSeries: true, name: "A")
    XCTAssertEqual(RatingSheet.initialWatched(film, saved: nil), .now)
    XCTAssertEqual(RatingSheet.initialWatched(episode, saved: nil), .now)
    XCTAssertEqual(RatingSheet.initialWatched(season, saved: nil), .keep)
    XCTAssertEqual(RatingSheet.initialWatched(series, saved: nil), .keep)
    XCTAssertEqual(RatingSheet.initialWatched(film, saved: 7), .keep)
    var watched = film
    watched.isWatched = true
    XCTAssertEqual(RatingSheet.initialWatched(watched, saved: nil), .keep)
  }

  // MARK: Who takes what

  func testServicesTakeOnlyWhatTheyHaveARatingFor() {
    let film = TrackerSync.Subject(itemID: 1, isSeries: false)
    let series = TrackerSync.Subject(itemID: 1, isSeries: true)
    let short = TrackerSync.Subject(itemID: 1, isSeries: true, isSingleSeason: true)
    let season = TrackerSync.Subject(itemID: 1, isSeries: true, season: 2)
    let episode = TrackerSync.Subject(itemID: 1, isSeries: true, season: 2, episode: 3)
    func takers(_ subject: TrackerSync.Subject) -> [TrackerOutbox.Service] {
      TrackerOutbox.Service.allCases.filter { $0.rates(subject) }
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
      try json(TrackerSync.ratingBody(known, isSeries: isSeries, season: season, episode: episode, score: score, ratedAt: nil))
    }
    XCTAssertEqual(try body(false, nil, nil), #"{"movies":[{"ids":{"tmdb":1396},"rating":8}]}"#)
    XCTAssertEqual(try body(true, nil, nil), #"{"shows":[{"ids":{"tmdb":1396},"rating":8}]}"#)
    XCTAssertEqual(try body(true, 2, nil), #"{"shows":[{"ids":{"tmdb":1396},"seasons":[{"number":2,"rating":8}]}]}"#)
    XCTAssertEqual(try body(true, 2, 5),
                   #"{"shows":[{"ids":{"tmdb":1396},"seasons":[{"episodes":[{"number":5,"rating":8}],"number":2}]}]}"#)
    XCTAssertEqual(try body(true, 2, nil, 0), #"{"shows":[{"ids":{"tmdb":1396},"seasons":[{"number":2}]}]}"#, "a removal")
    XCTAssertNil(TrackerSync.ratingBody([:], isSeries: false, season: nil, episode: nil, score: 8, ratedAt: day))
  }

  func testRatingCarriesItsDate() throws {
    let body = try json(TrackerSync.ratingBody(known, isSeries: false, season: nil, episode: nil, score: 8, ratedAt: day))
    XCTAssertTrue(body.contains(#""rated_at":"1970-01-01T00:00:00Z""#), body)
  }

  func testASeasonsMarkNamesItsEpisodes() throws {
    let plays = [EpisodeNumber(season: 1, episode: 2), EpisodeNumber(season: 1, episode: 1), EpisodeNumber(season: 2, episode: 1)]
    XCTAssertEqual(try json(TrackerSync.playsBody(known, isSeries: true, plays: plays, stamp: ["watched_at": "unknown"])),
                   #"{"shows":[{"ids":{"tmdb":1396},"seasons":[{"episodes":[{"number":1,"watched_at":"unknown"},{"number":2,"watched_at":"unknown"}],"number":1},{"episodes":[{"number":1,"watched_at":"unknown"}],"number":2}]}]}"#)
    XCTAssertNil(TrackerSync.playsBody(known, isSeries: true, plays: [], stamp: [:]), "a show alone would mark all of it")
  }

  // MARK: Queue

  func testAQueueOfAnEarlierVersionStillReads() throws {
    let old = #"[{"id":"4B0C1C0E-0B0A-4B55-9E0D-0D6C5B2B7A11","service":"trakt","kinopubID":5,"season":1,"episode":2,"watchedAt":0,"attempts":1,"notBefore":0}]"#
    let job = try XCTUnwrap(JSONDecoder().decode([TrackerOutbox.Job].self, from: Data(old.utf8)).first)
    XCTAssertNil(job.score)
    XCTAssertNil(job.plays)
  }

  func testARatingDoesNotStandInForAWatchedMark() {
    let mark = TrackerOutbox.Job(service: .trakt, kinopubID: 5, season: 1, episode: 2, watchedAt: day)
    var rating = mark
    rating.score = 8
    var newer = rating
    newer.score = 3
    XCTAssertFalse(mark.repeats(rating))
    XCTAssertTrue(newer.repeats(rating))
  }

  /// Episodes 1–3 still wait when 4 is marked: both have to arrive.
  func testAWaitingMarkIsReplacedOnlyByOneThatCoversIt() {
    func mark(_ episodes: ClosedRange<Int>) -> TrackerOutbox.Job {
      var job = TrackerOutbox.Job(service: .trakt, kinopubID: 5, season: 1, watchedAt: day)
      job.plays = episodes.map { EpisodeNumber(season: 1, episode: $0) }
      return job
    }
    XCTAssertFalse(mark(1...3).repeats(mark(4...4)))
    XCTAssertTrue(mark(1...3).repeats(mark(1...4)))
    XCTAssertTrue(mark(1...3).repeats(mark(1...3)))
  }

  func testAniListRefusingInsideA200IsNotTakenForSaved() {
    func outcome(_ body: String, _ status: Int = 200) -> TrackerOutbox.Outcome {
      TrackerSync.graphQLOutcome(Data(body.utf8), status: status)
    }
    XCTAssertEqual(outcome(#"{"data":{"SaveMediaListEntry":{"id":1}}}"#), .done)
    XCTAssertEqual(outcome(#"{"errors":[{"message":"validation","status":400}]}"#), .drop)
    XCTAssertEqual(outcome(#"{"errors":[{"message":"Too Many Requests.","status":429}]}"#), .retry)
    XCTAssertEqual(outcome(#"{"errors":[{"message":"?"}]}"#), .retry)
    XCTAssertEqual(outcome("", 500), .retry)
  }

  func testARatingIsDatedInWholeSecondsAsItIsStored() {
    let (store, defaults) = makeStore()
    store.setScore(9, itemID: 7, at: Date(timeIntervalSince1970: 100.9))
    XCTAssertEqual(store.records, UserRatingStore(defaults: defaults, cloud: nil).records)
  }
}
