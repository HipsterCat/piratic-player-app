//
//  LocalFollowCopiesTests.swift
//  PiraticTests
//

import XCTest
@testable import KinoPubBackend
@testable import Piratic

@MainActor
final class LocalFollowCopiesTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let follow = -296244
  private let kinopub = 130231
  private var defaults: UserDefaults!

  override func setUp() async throws {
    defaults = try XCTUnwrap(UserDefaults(suiteName: "LocalFollowCopiesTests"))
    defaults.removePersistentDomain(forName: "LocalFollowCopiesTests")
  }

  private func progress() -> LocalWatchProgressStore {
    LocalWatchProgressStore(container: WatchLibrary.makeInMemoryContainer())
  }

  private func number(_ episode: Int) -> EpisodeNumber { EpisodeNumber(season: 1, episode: episode) }

  /// «Король Фриско»: followed on TMDB's page, two episodes watched on Кинопаб's, the third,
  /// which Кинопаб lacks, marked on Кинопаб's page.
  func testEpisodesWatchedOnKinoPubsPageCount() {
    let marks = EpisodeMarkStore(defaults: defaults, cloud: nil)
    let copies = LocalFollowCopies(defaults: defaults)
    let progress = progress()
    progress.recordFinished(mediaId: kinopub, duration: 2400, season: 1, episode: 1)
    progress.recordFinished(mediaId: kinopub, duration: 2400, season: 1, episode: 2)
    marks.setWatched(true, itemID: kinopub, episodes: [number(3)])
    XCTAssertEqual(copies.watched(itemID: follow, marks: marks, progress: progress), [])
    copies.place([follow: kinopub])
    XCTAssertEqual(copies.watched(itemID: follow, marks: marks, progress: progress),
                   [number(1), number(2), number(3)])
  }

  func testKinoPubsOwnWordCountsUntilTheMarkIsTakenBack() {
    let marks = EpisodeMarkStore(defaults: defaults, cloud: nil)
    let copies = LocalFollowCopies(defaults: defaults)
    let progress = progress()
    copies.place([follow: kinopub])
    var item = MediaItem.mock(id: kinopub)
    let season = Season(id: 1, title: "", number: 1, watching: SeasonWatching(status: 0), episodes: (1...2).map {
      Episode(id: 10 + $0, title: "", thumbnail: "", duration: 2_400, tracks: 1, number: $0, ac3: 0,
              audios: [], watched: $0 == 1 ? 1 : 0, watching: EpisodeWatching(status: 0, time: 0),
              subtitles: [], files: [])
    })
    item.seasons = [season]
    copies.note(item, for: follow, at: Date(timeIntervalSinceNow: -60))
    XCTAssertEqual(copies.watched(itemID: follow, marks: marks, progress: progress), [number(1)])

    progress.recordFinished(mediaId: kinopub, duration: 2400, season: 1, episode: 1)
    progress.recordUnwatched(mediaId: kinopub, duration: 2400, season: 1, episode: 1)
    XCTAssertEqual(copies.watched(itemID: follow, marks: marks, progress: progress), [])
  }

  /// «Футурама»: nine seasons marked on Кинопаб's page took nine episodes off the count, for
  /// the one finished record each season's mark leaves here.
  func testASeasonsMarkOnKinoPubsPageCountsEveryEpisodeAtOnce() {
    let marks = EpisodeMarkStore(defaults: defaults, cloud: nil)
    let copies = LocalFollowCopies(defaults: defaults)
    let progress = progress()
    copies.place([follow: kinopub])
    var item = MediaItem.mock(id: kinopub)
    item.seasons = nil
    copies.take(item)
    XCTAssertNil(copies.copies[follow]?.askedAt, "no episodes in it: nothing was said")

    func season(watched: Int) -> Season {
      Season(id: 1, title: "", number: 1, watching: SeasonWatching(status: 0), episodes: (1...9).map {
        Episode(id: 10 + $0, title: "", thumbnail: "", duration: 2_400, tracks: 1, number: $0, ac3: 0,
                audios: [], watched: watched, watching: EpisodeWatching(status: 0, time: 0),
                subtitles: [], files: [])
      })
    }
    progress.recordFinished(mediaId: kinopub, duration: 2400, season: 1, episode: 9)
    XCTAssertEqual(copies.watched(itemID: follow, marks: marks, progress: progress), [number(9)])
    item.seasons = [season(watched: 1)]
    copies.take(item)
    XCTAssertEqual(copies.watched(itemID: follow, marks: marks, progress: progress), Set((1...9).map(number)))
    XCTAssertEqual(LocalFollowCopies(defaults: defaults).copies, copies.copies, "kept for the next launch")

    progress.recordUnwatched(mediaId: kinopub, duration: 2400, season: 1, episode: 9)
    item.seasons = [season(watched: 0)]
    copies.take(item)
    XCTAssertEqual(copies.watched(itemID: follow, marks: marks, progress: progress), [])

    item = MediaItem.mock(id: 5)
    item.seasons = [season(watched: 1)]
    copies.take(item)
    XCTAssertEqual(copies.watched(itemID: follow, marks: marks, progress: progress), [], "another series")
  }

  func testAskedAFewAtATimeTheLongestAgoFirst() {
    let copies = LocalFollowCopies(defaults: defaults)
    copies.place(Dictionary(uniqueKeysWithValues: (1...7).map { (-$0, $0) }))
    XCTAssertEqual(copies.due(among: [-1, -2], now: now), [-2, -1])
    XCTAssertEqual(copies.due(among: Set((1...7).map { -$0 }), now: now).count, LocalFollowCopies.askedAtOnce)
    copies.note(MediaItem.mock(id: 2), for: -2, at: now)
    XCTAssertEqual(copies.due(among: [-1, -2], now: now), [-1])
    XCTAssertEqual(copies.due(among: [-1, -2], force: true, now: now), [-1, -2])
    XCTAssertEqual(copies.due(among: [-2], now: now.addingTimeInterval(LocalFollowCopies.answerTTL)), [-2])
  }

  func testAnotherCardForgetsWhatTheOldOneSaid() {
    let copies = LocalFollowCopies(defaults: defaults)
    copies.place([follow: kinopub])
    copies.note(MediaItem.mock(id: kinopub), for: follow, at: now)
    copies.place([follow: kinopub])
    XCTAssertEqual(copies.copies[follow]?.askedAt, now)
    copies.place([follow: 5])
    XCTAssertNil(copies.copies[follow]?.askedAt)
  }

  /// An account that left said only how many episodes it still had: the ones out before are watched.
  func testHandedOverCountLeavesOnlyTheEpisodesLeft() {
    let marks = EpisodeMarkStore(defaults: defaults, cloud: nil)
    let copies = LocalFollowCopies(defaults: defaults)
    copies.handOver(follow, kinopubID: kinopub, left: 2, at: now)
    copies.settle(follow, released: [2: 3, 1: 2])
    let watched = copies.watched(itemID: follow, marks: marks, progress: progress())
    XCTAssertEqual(watched, [number(1), number(2), EpisodeNumber(season: 2, episode: 1)])
    // Settled once: what comes out later is new.
    copies.settle(follow, released: [1: 2, 2: 4])
    XCTAssertEqual(copies.watched(itemID: follow, marks: marks, progress: progress()), watched)
    XCTAssertEqual(LocalFollowCopies(defaults: defaults).copies[follow]?.watched, watched)
  }

  func testHandedOverWatchedToTheEndHasNothingNew() {
    let copies = LocalFollowCopies(defaults: defaults)
    copies.handOver(follow, kinopubID: kinopub, left: 0, at: now)
    copies.settle(follow, released: [1: 8])
    XCTAssertEqual(copies.copies[follow]?.watched.count, 8)
  }

  func testACountIsHeldUntilTheCalendarSettlesIt() {
    let copies = LocalFollowCopies(defaults: defaults)
    copies.handOver(follow, kinopubID: kinopub, left: 2, at: now)
    XCTAssertEqual(copies.unsettled(follow)?.left, 2)
    XCTAssertEqual(copies.unsettled(follow)?.at, now)
    copies.settle(follow, released: [1: 12])
    XCTAssertNil(copies.unsettled(follow))
    XCTAssertEqual(copies.copies[follow]?.watched.count, 10)
  }
}
