//
//  PlayingDevicesTests.swift
//  PiraticTests
//
//  Which other device holds downloads back, and that a mark left behind lets go.
//

import XCTest
@testable import Piratic

final class PlayingDevicesTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_000_000)

  private func mark(_ device: String, _ age: TimeInterval) -> PlayingDevices.Mark {
    .init(device: device, date: now.addingTimeInterval(-age))
  }

  func testLatestOtherDeviceWins() {
    let marks = ["own": mark("Mac", 0), "a": mark("iPad", 200), "b": mark("Apple TV", 60)]
    XCTAssertEqual(PlayingDevices.current(among: marks, except: "own", now: now)?.device, "Apple TV")
    XCTAssertNil(PlayingDevices.current(among: ["own": mark("Mac", 0)], except: "own", now: now))
  }

  func testAMarkLeftBehindExpires() {
    let limit = PlayingDevices.lifetime
    XCTAssertNotNil(PlayingDevices.current(among: ["a": mark("iPad", limit - 1)], except: "own", now: now))
    XCTAssertNil(PlayingDevices.current(among: ["a": mark("iPad", limit)], except: "own", now: now))
    XCTAssertNil(PlayingDevices.current(among: ["a": mark("iPad", -limit)], except: "own", now: now))
    // One missed beat is not the end of the episode.
    XCTAssertGreaterThan(limit, 2 * PlayingDevices.beatInterval)
  }
}
