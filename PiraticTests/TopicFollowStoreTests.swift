//
//  TopicFollowStoreTests.swift
//  PiraticTests
//

import XCTest
import KinoPubBackend
@testable import Piratic

@MainActor
final class TopicFollowStoreTests: XCTestCase {
  private let suite = "TopicFollowStoreTests"
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let studio = TopicFollow(kind: .company, tmdbID: 11461, name: "Bad Robot")

  private func defaults() throws -> UserDefaults {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  func testAFollowSurvivesARelaunch() throws {
    let defaults = try defaults()
    XCTAssertTrue(TopicFollowStore(defaults: defaults, cloud: nil).toggle(studio, now: now))
    let relaunched = TopicFollowStore(defaults: defaults, cloud: nil)
    XCTAssertEqual(relaunched.follows.map(\.id), ["company/11461"])
    XCTAssertFalse(relaunched.toggle(studio, now: now))
    XCTAssertTrue(relaunched.follows.isEmpty)
  }

  func testANetworkThatIsAStudioIsOneFollow() throws {
    let store = TopicFollowStore(defaults: try defaults(), cloud: nil)
    let asStudio = TopicFollow(kind: .company, tmdbID: 3268, name: "HBO")
    let asNetwork = TopicFollow(kind: .network, tmdbID: 49, name: "HBO")
    let hbo = TopicFollow(kind: .network, tmdbID: 49, name: "HBO", studioID: 3268)
    // Followed in both roles before they were one.
    store.toggle(asStudio, now: now)
    store.toggle(asNetwork, now: now)
    XCTAssertTrue(store.contains(hbo))
    XCTAssertFalse(store.toggle(hbo, now: now))
    XCTAssertTrue(store.follows.isEmpty)
    XCTAssertTrue(store.toggle(hbo, now: now))
    XCTAssertTrue(store.contains(asStudio))
    XCTAssertFalse(store.contains(studio))
    XCTAssertEqual(store.follows.first?.hub?.studioKey, "3268")
  }

  func testTheLaterChangeOfTwoDevicesWins() {
    var followed = studio, unfollowed = studio
    followed.changedAt = now
    unfollowed.changedAt = now.addingTimeInterval(60)
    unfollowed.removed = true
    XCTAssertEqual(TopicFollowStore.merged([studio.id: followed], [studio.id: unfollowed])[studio.id]?.removed, true)
    XCTAssertEqual(TopicFollowStore.merged([studio.id: unfollowed], [studio.id: followed])[studio.id]?.removed, true)
  }

  func testAPersonWithoutATMDBPageIsNotFollowed() {
    XCTAssertNil(TopicFollow(person: MediaPerson(name: "A", role: .actor)))
    XCTAssertNil(TopicFollow(hub: CatalogHub(kind: .genre, key: "drama", name: "Драма")))
  }

  // The check itself is not built for tvOS: no notifications there.
#if !os(tvOS)
  func testTheFirstLookOnlyLearns() {
    let old = TopicFollowCheck.Release(key: "movie/1", title: "A", day: now)
    let first = TopicFollowCheck.news(in: [old], seen: nil)
    XCTAssertTrue(first.fresh.isEmpty)
    let new = TopicFollowCheck.Release(key: "tv/2", title: "B", day: now)
    let second = TopicFollowCheck.news(in: [old, new], seen: first.seen)
    XCTAssertEqual(second.fresh, [new])
    XCTAssertTrue(TopicFollowCheck.news(in: [old, new], seen: second.seen).fresh.isEmpty)
  }
#endif
}
