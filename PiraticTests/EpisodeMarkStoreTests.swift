import XCTest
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

  func testTheNewerChangeWinsBetweenDevices() {
    let merged = EpisodeMarkStore.merged(["7": ["1x1": 100, "1x2": 300]], ["7": ["1x1": -200, "1x2": -200], "8": ["2x1": 5]])
    XCTAssertEqual(merged, ["7": ["1x1": -200, "1x2": 300], "8": ["2x1": 5]])
    XCTAssertEqual(EpisodeMarkStore.decode(EpisodeMarkStore.encode(merged)), merged)
  }
}
