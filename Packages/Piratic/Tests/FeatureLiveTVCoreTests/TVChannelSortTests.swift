//
//  TVChannelSortTests.swift
//  FeatureLiveTVCoreTests
//

import KinoPubBackend
import XCTest
@testable import FeatureLiveTVCore

final class TVChannelSortTests: XCTestCase {
  func testOrders() throws {
    let suite = "TVChannelSortTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let channels = [(1, "C"), (2, "B"), (3, "A"), (4, "D")].map { TVChannel(id: $0.0, title: $0.1, stream: "s") }
    TVChannelHistory.record(3, at: Date(timeIntervalSince1970: 10), in: defaults)
    TVChannelHistory.record(3, at: Date(timeIntervalSince1970: 20), in: defaults)
    TVChannelHistory.record(2, at: Date(timeIntervalSince1970: 30), in: defaults)
    let history = TVChannelHistory.ledger(in: defaults)

    func ids(_ sort: TVChannelSort) -> [Int] { sort.sorted(channels, history: history).map(\.id) }
    XCTAssertEqual(ids(.standard), [1, 2, 3, 4])
    XCTAssertEqual(ids(.recent), [2, 3, 1, 4], "never watched ones keep their places")
    XCTAssertEqual(ids(.frequent), [3, 2, 1, 4])
    XCTAssertEqual(ids(.title), [3, 2, 1, 4])
  }
}
