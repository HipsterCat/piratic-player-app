//
//  PlaybackStartupTests.swift
//
//  Connect vs first-frame budgets, stub-clip detection (Flex-style error videos),
//  and when a stall or a source switch may keep the playhead.
//

import XCTest
@testable import KinoPubBackend

final class PlaybackStartupTests: XCTestCase {

  func testReadyTimeoutsMatchTheMeasuredBudgets() {
    XCTAssertEqual(PlaybackStartup.readyTimeout(hasBackup: true, progressive: false, lastChance: false), 8)
    XCTAssertEqual(PlaybackStartup.readyTimeout(hasBackup: true, progressive: true, lastChance: false), 20)
    XCTAssertEqual(PlaybackStartup.readyTimeout(hasBackup: true, progressive: false, lastChance: true), 25)
    XCTAssertEqual(PlaybackStartup.readyTimeout(hasBackup: false, progressive: true, lastChance: false), 25)
  }

  func testFirstFrameIsShorterThanTheLastLinkAndLongerThanAQuickHandover() {
    XCTAssertEqual(PlaybackStartup.firstFrame, 10)
    XCTAssertLessThan(PlaybackStartup.firstFrame, PlaybackStartup.lastLinkReady)
    XCTAssertGreaterThan(PlaybackStartup.firstFrame, PlaybackStartup.backupReady)
  }

  func testFallbackOnlyBeforeTheFirstFrame() {
    XCTAssertTrue(PlaybackStartup.shouldFallbackToNextCandidate(isPreparing: true, sawFirstFrame: false))
    XCTAssertFalse(PlaybackStartup.shouldFallbackToNextCandidate(isPreparing: true, sawFirstFrame: true))
    XCTAssertFalse(PlaybackStartup.shouldFallbackToNextCandidate(isPreparing: false, sawFirstFrame: false))
  }

  func testStubClipStillFallsBackAfterAFrameOfTheStub() {
    XCTAssertTrue(PlaybackStartup.shouldFallbackToNextCandidate(
      isPreparing: false, sawFirstFrame: true, isStubClip: true))
    XCTAssertTrue(PlaybackStartup.shouldFallbackToNextCandidate(
      isPreparing: true, sawFirstFrame: false, isStubClip: true))
  }

  func testNextCandidateSkipsOnesAlreadyTried() {
    XCTAssertEqual(PlaybackStartup.nextCandidate(tried: [], among: ["kinopub", "filmix", "soap4me"]), "kinopub")
    XCTAssertEqual(PlaybackStartup.nextCandidate(tried: ["kinopub"], among: ["kinopub", "filmix"]), "filmix")
    XCTAssertNil(PlaybackStartup.nextCandidate(tried: ["kinopub", "filmix"], among: ["kinopub", "filmix"]))
    XCTAssertNil(PlaybackStartup.nextCandidate(tried: [], among: [String]()))
  }

  // MARK: Stub clips (Flex-style 10 s error video vs a full movie)

  func testFlexTenSecondStubOfAFullMovieIsAFailedStart() {
    XCTAssertTrue(PlaybackStartup.isStubClip(
      loadedSeconds: 10, expectedSeconds: 2 * 3600, isTrailer: false, isLive: false))
  }

  func testTwentySecondStubOfAnEpisodeIsAFailedStart() {
    XCTAssertTrue(PlaybackStartup.isStubClip(
      loadedSeconds: 20, expectedSeconds: 42 * 60, isTrailer: false, isLive: false))
  }

  func testJustUnderTheCeilingOfALongTitleIsStillAStub() {
    XCTAssertTrue(PlaybackStartup.isStubClip(
      loadedSeconds: PlaybackStartup.stubCeiling - 1,
      expectedSeconds: PlaybackStartup.stubExpectedMinimum,
      isTrailer: false, isLive: false))
  }

  func testAFullLengthStreamIsNotAStub() {
    XCTAssertFalse(PlaybackStartup.isStubClip(
      loadedSeconds: 2 * 3600, expectedSeconds: 2 * 3600, isTrailer: false, isLive: false))
  }

  func testATrailerIsNeverAStubEvenWhenShort() {
    XCTAssertFalse(PlaybackStartup.isStubClip(
      loadedSeconds: 10, expectedSeconds: 2 * 3600, isTrailer: true, isLive: false))
  }

  func testALiveOrIndefiniteStreamIsNeverAStub() {
    XCTAssertFalse(PlaybackStartup.isStubClip(
      loadedSeconds: 10, expectedSeconds: 2 * 3600, isTrailer: false, isLive: true))
    XCTAssertFalse(PlaybackStartup.isStubClip(
      loadedSeconds: .infinity, expectedSeconds: 2 * 3600, isTrailer: false, isLive: false))
    XCTAssertFalse(PlaybackStartup.isStubClip(
      loadedSeconds: .nan, expectedSeconds: 2 * 3600, isTrailer: false, isLive: false))
  }

  func testUnknownExpectedRuntimeIsNeverAStub() {
    XCTAssertFalse(PlaybackStartup.isStubClip(
      loadedSeconds: 10, expectedSeconds: nil, isTrailer: false, isLive: false))
    XCTAssertFalse(PlaybackStartup.isStubClip(
      loadedSeconds: 10, expectedSeconds: 0, isTrailer: false, isLive: false))
  }

  func testAGenuinelyShortTitleIsNotAStub() {
    // Expected runtime under 10 min: a clip, a short, a recap — leave it.
    XCTAssertFalse(PlaybackStartup.isStubClip(
      loadedSeconds: 10, expectedSeconds: 8 * 60, isTrailer: false, isLive: false))
  }

  func testDurationNotYetKnownIsNotAStub() {
    XCTAssertFalse(PlaybackStartup.isStubClip(
      loadedSeconds: nil, expectedSeconds: 2 * 3600, isTrailer: false, isLive: false))
    XCTAssertFalse(PlaybackStartup.isStubClip(
      loadedSeconds: 0, expectedSeconds: 2 * 3600, isTrailer: false, isLive: false))
  }

  func testExpectedRuntimeReadsTheEpisodeAndTheFilm() {
    XCTAssertEqual(PlaybackStartup.expectedRuntime(of: listedEpisode(duration: 2_520)), 2_520)
    XCTAssertEqual(PlaybackStartup.expectedRuntime(of: film(duration: 7_200)), 7_200)
    XCTAssertNil(PlaybackStartup.expectedRuntime(of: listedEpisode(duration: 0)))
  }

  func testExpectedRuntimeReadsAnExternalFilmFromTheTitle() {
    let video = ExternalVideo(
      titleID: 1, titleName: "Film", name: nil,
      streamURL: URL(string: "https://flex.example/stub.mp4")!,
      userAgent: nil, sourceKey: "kinoflex", isHLS: false,
      content: .title(season: nil, episode: nil), title: film(duration: 7_200))
    XCTAssertEqual(PlaybackStartup.expectedRuntime(of: video), 7_200)
    XCTAssertTrue(PlaybackStartup.isStubClip(
      loadedSeconds: 10,
      expectedSeconds: PlaybackStartup.expectedRuntime(of: video),
      isTrailer: false, isLive: false))
  }

  func testExpectedRuntimeReadsAnExternalEpisodeFromTheTitle() {
    var series = MediaItem.mock(id: 88)
    series.seasons = [Season(id: 1, title: "S1", number: 1,
                             watching: SeasonWatching(status: 0),
                             episodes: [listedEpisode(duration: 2_400)])]
    let video = ExternalVideo(
      titleID: 88, titleName: "Show", name: nil,
      streamURL: URL(string: "https://flex.example/stub.mp4")!,
      userAgent: nil, sourceKey: "kinoflex", isHLS: false,
      content: .title(season: 1, episode: 1), title: series)
    XCTAssertEqual(PlaybackStartup.expectedRuntime(of: video), 2_400)
  }

  func testFallbackWalksPastAStubToTheNextSource() {
    XCTAssertEqual(
      PlaybackStartup.nextCandidate(tried: ["kinoflex"], among: ["kinoflex", "filmix", "kinopub"]),
      "filmix")
    XCTAssertTrue(PlaybackStartup.shouldFallbackToNextCandidate(
      isPreparing: true, sawFirstFrame: true, isStubClip: true))
  }

  // MARK: Mid-play source switch — keep the place, clamp if the copy is shorter

  func testClampedPositionKeepsThePlayheadWhenDurationIsUnknown() {
    XCTAssertEqual(PlaybackStartup.clampedPosition(1_234, durationSeconds: nil), 1_234)
    XCTAssertEqual(PlaybackStartup.clampedPosition(1_234, durationSeconds: 0), 1_234)
  }

  func testClampedPositionFitsASlightlyShorterCopy() {
    XCTAssertEqual(PlaybackStartup.clampedPosition(7_190, durationSeconds: 7_180), 7_179)
    XCTAssertEqual(PlaybackStartup.clampedPosition(100, durationSeconds: 7_200), 100)
  }

  func testClampedPositionDropsNonFiniteOrNegativeTime() {
    XCTAssertEqual(PlaybackStartup.clampedPosition(.nan, durationSeconds: 7_200), 0)
    XCTAssertEqual(PlaybackStartup.clampedPosition(-12, durationSeconds: 7_200), 0)
    XCTAssertEqual(PlaybackStartup.clampedPosition(0, durationSeconds: 7_200), 0)
  }

  func testSameFilmKeepsThePlaceAcrossSourcesAndEditions() {
    let film = PlaybackStartup.titleIdentity(of: film(duration: 7_200), playsTitle: true)
    let flex = PlaybackStartup.titleIdentity(
      of: ExternalVideo(
        titleID: 1, titleName: "Film", name: nil,
        streamURL: URL(string: "https://flex.example/a.mp4")!,
        userAgent: nil, sourceKey: "kinoflex", isHLS: false,
        content: .title(season: nil, episode: nil),
        kinoPubMark: WatchingMetadata(id: 1, video: 1)),
      playsTitle: true)
    let edition = PlaybackStartup.titleIdentity(
      of: PlaybackVariant(video: video(duration: 7_100, number: 2), mediaId: 1, movieTitle: "Film"),
      playsTitle: true)
    XCTAssertTrue(PlaybackStartup.shouldPreservePosition(from: film, to: flex))
    XCTAssertTrue(PlaybackStartup.shouldPreservePosition(from: flex, to: edition))
    XCTAssertEqual(PlaybackStartup.clampedPosition(3_600, durationSeconds: 7_100), 3_600)
  }

  func testATrailerOrTheNextEpisodeDoesNotKeepThePlayhead() {
    let episode = PlaybackStartup.titleIdentity(of: listedEpisode(duration: 2_400), playsTitle: true)
    var next = listedEpisode(duration: 2_400)
    next = Episode(id: next.id, title: next.title, thumbnail: "", duration: 2_400, tracks: 1,
                   number: 2, ac3: 0, audios: [], watched: 0,
                   watching: EpisodeWatching(status: 0, time: 0),
                   subtitles: [], files: [])
    next.mediaId = 10
    next.seasonNumber = 1
    let nextID = PlaybackStartup.titleIdentity(of: next, playsTitle: true)
    XCTAssertFalse(PlaybackStartup.shouldPreservePosition(from: episode, to: nextID))
    XCTAssertNil(PlaybackStartup.titleIdentity(of: listedEpisode(duration: 2_400), playsTitle: false))
    let trailer = ExternalVideo(
      titleID: 1, titleName: "Film", name: "Trailer",
      streamURL: URL(string: "https://youtu.be/x")!,
      userAgent: nil, sourceKey: "youtube", content: .trailer)
    XCTAssertNil(PlaybackStartup.titleIdentity(of: trailer, playsTitle: false))
  }

  // MARK: Fixtures

  private func listedEpisode(duration: Int) -> Episode {
    var episode = Episode(id: 101, title: "Pilot", thumbnail: "", duration: duration, tracks: 1,
                          number: 1, ac3: 0, audios: [], watched: 0,
                          watching: EpisodeWatching(status: 0, time: 0),
                          subtitles: [], files: [])
    episode.mediaId = 10
    episode.seasonNumber = 1
    return episode
  }

  private func video(duration: Int, number: Int = 1) -> Video {
    Video(id: number, title: "", thumbnail: "", duration: duration, tracks: 1,
          number: number, ac3: 0, audios: [], watched: 0,
          watching: EpisodeWatching(status: 0, time: 0),
          subtitles: [], files: [])
  }

  private func film(duration: Int) -> MediaItem {
    let item = MediaItem.mock(id: 1)
    return MediaItem(id: item.id, type: item.type, subtype: item.subtype, title: item.title,
                     year: item.year, cast: item.cast, director: item.director, genres: item.genres,
                     countries: item.countries, voice: item.voice,
                     duration: Duration(average: TimeInterval(duration), total: TimeInterval(duration)),
                     langs: item.langs, quality: item.quality, plot: item.plot, imdb: item.imdb,
                     imdbRating: item.imdbRating, imdbVotes: item.imdbVotes, kinopoisk: item.kinopoisk,
                     kinopoiskRating: item.kinopoiskRating, kinopoiskVotes: item.kinopoiskVotes,
                     rating: item.rating, ratingVotes: item.ratingVotes,
                     ratingPercentage: item.ratingPercentage, views: item.views,
                     comments: item.comments, posters: item.posters, trailer: item.trailer,
                     finished: item.finished, advert: item.advert, poorQuality: item.poorQuality,
                     createdAt: item.createdAt, updatedAt: item.updatedAt,
                     inWatchlist: item.inWatchlist, subscribed: item.subscribed, ac3: item.ac3,
                     bookmarks: item.bookmarks, seasons: nil, videos: [video(duration: duration)])
  }

  // MARK: - StreamRecoveryBudget

  func testAStreamThatKeepsDyingIsReloadedOnce() {
    var budget = StreamRecoveryBudget()
    let start = Date(timeIntervalSince1970: 0)
    budget.notePlaying(now: start)
    XCTAssertFalse(budget.noteFailureWhilePlaying(now: start.addingTimeInterval(20)))
    XCTAssertTrue(budget.takeSilentReload())
    // Slow reloads used to outlive the two-minute window and earn another one, for ever.
    budget.notePlaying(now: start.addingTimeInterval(200))
    XCTAssertFalse(budget.noteFailureWhilePlaying(now: start.addingTimeInterval(210)))
    XCTAssertFalse(budget.takeSilentReload())
  }

  func testHealthyPlayEarnsTheRecoveriesBack() {
    var budget = StreamRecoveryBudget()
    let start = Date(timeIntervalSince1970: 0)
    XCTAssertTrue(budget.takeSilentReload())
    budget.notePlaying(now: start)
    XCTAssertTrue(budget.noteFailureWhilePlaying(now: start.addingTimeInterval(StreamRecoveryBudget.healthyPlay)))
    XCTAssertTrue(budget.takeSilentReload())
  }

  func testAllLinksOfAStartShareOneClock() {
    var budget = StreamRecoveryBudget()
    let start = Date(timeIntervalSince1970: 0)
    let limit = StreamRecoveryBudget.startLimit
    XCTAssertFalse(budget.isStartSpent(now: start))
    budget.beginStart(now: start)
    budget.beginStart(now: start.addingTimeInterval(limit - 1))
    XCTAssertFalse(budget.isStartSpent(now: start.addingTimeInterval(limit - 1)))
    XCTAssertTrue(budget.isStartSpent(now: start.addingTimeInterval(limit)))
    budget.notePlaying(now: start.addingTimeInterval(limit))
    XCTAssertFalse(budget.isStartSpent(now: start.addingTimeInterval(limit * 3)))
  }

  // MARK: - StreamStall

  func testARefusedWaitIsStuckSoonerThanASilentOne() {
    let start = Date(timeIntervalSince1970: 0)
    var refused = StreamStall()
    XCTAssertFalse(refused.isStuck(waiting: true, buffered: 60, refusals: 1, now: start))
    XCTAssertFalse(refused.isStuck(waiting: true, buffered: 60, refusals: 2, now: start.addingTimeInterval(5)))
    XCTAssertTrue(refused.isStuck(waiting: true, buffered: 60, refusals: 2, now: start.addingTimeInterval(10)))

    // A refusal from before the wait is old news.
    var silent = StreamStall()
    XCTAssertFalse(silent.isStuck(waiting: true, buffered: 60, refusals: 1, now: start))
    XCTAssertFalse(silent.isStuck(waiting: true, buffered: 60, refusals: 1, now: start.addingTimeInterval(40)))
    XCTAssertTrue(silent.isStuck(waiting: true, buffered: 60, refusals: 1, now: start.addingTimeInterval(45)))
  }

  func testASlowStreamThatStillArrivesIsNotStuck() {
    let start = Date(timeIntervalSince1970: 0)
    var stall = StreamStall()
    for tick in 0..<30 {
      XCTAssertFalse(stall.isStuck(waiting: true, buffered: 60 + Double(tick), refusals: 0,
                                   now: start.addingTimeInterval(Double(tick) * 5)))
    }
    XCTAssertFalse(stall.isStuck(waiting: false, buffered: 89, refusals: 0, now: start.addingTimeInterval(200)))
    XCTAssertFalse(stall.isStuck(waiting: true, buffered: 89, refusals: 0, now: start.addingTimeInterval(205)))
  }
}
