import XCTest
import KinoPubBackend
@testable import Piratic

@MainActor
final class EpisodeMarkStoreTests: XCTestCase {

  func testAMarkIsKeptAndTakenBack() throws {
    let suite = "EpisodeMarkStoreTests"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = EpisodeMarkStore(defaults: defaults, cloud: nil)
    let (special, first) = (EpisodeNumber(season: 0, episode: 2), EpisodeNumber(season: 1, episode: 1))
    store.setWatched(true, itemID: -1396, episodes: [special, first])
    store.setWatched(false, itemID: -1396, episodes: [first])
    XCTAssertEqual(EpisodeMarkStore(defaults: defaults, cloud: nil).watched(itemID: -1396), [special])
    XCTAssertTrue(store.watched(itemID: 7).isEmpty)
  }

  /// Played to the end from another source on TMDB's page: watched, so «Подписки» counts one
  /// less, until the mark is taken back.
  func testAnEpisodePlayedFromAnotherSourceIsWatched() throws {
    let suite = "EpisodeMarkStorePlayedTests"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    func play(_ episode: Int, to position: TimeInterval) {
      let video = ExternalVideo(titleID: -1396, titleName: "Show", name: nil, streamURL: URL(fileURLWithPath: "/tmp/e.mp4"),
                                userAgent: nil, sourceKey: "filmix-1", isHLS: false,
                                content: .title(season: 2, episode: episode))
      ExternalTitleProgress.record(video, position: position, duration: 2_400, defaults: defaults)
    }
    play(9, to: 600)
    play(10, to: 2_300)
    let played = ExternalTitleProgress.finished(defaults: defaults)
    XCTAssertEqual(played.mapValues { $0.map(\.episode) }, [-1396: [10]])
    XCTAssertTrue(ExternalTitleProgress.finished(titleID: 7, defaults: defaults).isEmpty)

    let marks = EpisodeMarkStore(defaults: defaults, cloud: nil)
    let last = EpisodeNumber(season: 2, episode: 10)
    marks.takeUp(played)
    let follows = LocalFollowCopies(defaults: defaults)
    let progress = LocalWatchProgressStore(container: WatchLibrary.makeInMemoryContainer())
    XCTAssertEqual(follows.watched(itemID: -1396, marks: marks, progress: progress), [last])

    marks.setWatched(false, itemID: -1396, episodes: [last], at: Date(timeIntervalSinceNow: 5))
    marks.takeUp(played)
    XCTAssertTrue(marks.watched(itemID: -1396).isEmpty, "taken back after that play")
  }

  func testTheNewerChangeWinsBetweenDevices() {
    let merged = EpisodeMarkStore.merged(["7": ["1x1": 100, "1x2": 300]], ["7": ["1x1": -200, "1x2": -200], "8": ["2x1": 5]])
    XCTAssertEqual(merged, ["7": ["1x1": -200, "1x2": 300], "8": ["2x1": 5]])
    XCTAssertEqual(EpisodeMarkStore.decode(EpisodeMarkStore.encode(merged)), merged)
  }

  /// A season Кинопаб lacks: a press marks what is left of it, and the next one takes all off.
  func testASeasonIsMarkedByItsEpisodes() {
    let (first, second) = (EpisodeNumber(season: 1, episode: 1), EpisodeNumber(season: 1, episode: 2))
    let partly = SeasonsRailView.missingSeasonMark(out: [first, second], marked: [first])
    XCTAssertEqual(partly?.isWatched, false)
    XCTAssertEqual(partly?.numbers, [second])
    let whole = SeasonsRailView.missingSeasonMark(out: [first, second], marked: [first, second])
    XCTAssertEqual(whole?.isWatched, true)
    XCTAssertEqual(whole?.numbers, [first, second])
    XCTAssertNil(SeasonsRailView.missingSeasonMark(out: [], marked: [first]))
  }
}
