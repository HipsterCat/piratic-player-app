//
//  LiveTVTunersTests.swift
//  FeatureLiveTVCoreTests
//

import Foundation
import KinoPubBackend
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVTunersTests: XCTestCase {
  private let channel = TVChannel(id: -1, title: "One", stream: "")
  private let source = UUID()

  func testTwoSelectsOfOneChannelShareATuner() async throws {
    let log = Log(), tuners = LiveTVTuners()
    let selects = (0..<2).map { _ in
      Task { try await tuners.playable(channel, on: source) { await log.open(pause: true) } }
    }
    var streams: [String] = []
    for select in selects { streams.append(try await select.value.stream) }
    XCTAssertEqual(streams, ["https://tv.example/1", "https://tv.example/1"])
  }

  /// The next tuner of a source opens only once the previous one is closed.
  func testATunerIsClosedBeforeTheNextOpens() async throws {
    let log = Log(), tuners = LiveTVTuners()
    _ = try await tuners.playable(channel, on: source) { await log.open() }
    tuners.end(channelID: -1)
    let other = TVChannel(id: -2, title: "Two", stream: "")
    _ = try await tuners.playable(other, on: source) { await log.open() }
    let events = await log.events
    XCTAssertEqual(events, ["open 1", "close 1", "open 2"])
  }

  /// The player reports the end of a playback late: the tuner opened since is not its own.
  func testALateEndKeepsTheNewTuner() async throws {
    let log = Log(), tuners = LiveTVTuners()
    let old = try await tuners.playable(channel, on: source) { await log.open() }
    let new = try await tuners.playable(channel, on: source) { await log.open() }
    tuners.end(channelID: -1, stream: old.stream)
    tuners.end(channelID: -1, stream: new.stream)
    _ = try await tuners.playable(channel, on: source) { await log.open() }
    let events = await log.events
    XCTAssertEqual(events, ["open 1", "close 1", "open 2", "close 2", "open 3"])
  }

  private actor Log {
    private(set) var events: [String] = []
    private var count = 0

    func open(pause: Bool = false) async -> LiveTuner {
      count += 1
      let number = count
      events.append("open \(number)")
      if pause { try? await Task.sleep(for: .milliseconds(50)) }
      return LiveTuner(url: URL(string: "https://tv.example/\(number)")!, keepAlive: {},
                       close: {
                         // Long enough for an opening that does not wait to come first.
                         try? await Task.sleep(for: .milliseconds(50))
                         await self.closed(number)
                       })
    }

    private func closed(_ number: Int) { events.append("close \(number)") }
  }
}
