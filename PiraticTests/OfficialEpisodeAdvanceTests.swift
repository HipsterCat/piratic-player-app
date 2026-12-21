//
//  OfficialEpisodeAdvanceTests.swift
//  PiraticTests
//

import XCTest
import KinoPubBackend
import PiraticMetadata
@testable import Piratic

final class OfficialEpisodeAdvanceTests: XCTestCase {

  private let defaultPolicy = PlaybackEndPolicy.default
  private let binge = PlaybackEndPolicy(autoPlayNextEpisode: true, autoPlayNextSeason: true)
  private let off = PlaybackEndPolicy(autoPlayNextEpisode: false, autoPlayNextSeason: false)

  private var schedule: [EpisodeSchedule] {
    (1...3).map { EpisodeSchedule(episodeNumber: $0, seasonNumber: 1) }
      + (1...2).map { EpisodeSchedule(episodeNumber: $0, seasonNumber: 2) }
  }

  func testDefaultPlaysTheNextEpisodeInTheSeason() {
    let next = OfficialEpisodeAdvance.next(afterSeason: 1, episode: 1, schedule: schedule, policy: defaultPolicy)
    XCTAssertEqual(next?.season, 1)
    XCTAssertEqual(next?.episode, 2)
  }

  func testDefaultDismissesAtTheEndOfTheSeason() {
    XCTAssertNil(OfficialEpisodeAdvance.next(afterSeason: 1, episode: 3, schedule: schedule, policy: defaultPolicy))
  }

  func testBingePlaysTheFirstOfTheNextSeason() {
    let next = OfficialEpisodeAdvance.next(afterSeason: 1, episode: 3, schedule: schedule, policy: binge)
    XCTAssertEqual(next?.season, 2)
    XCTAssertEqual(next?.episode, 1)
  }

  func testSeriesFinaleDismisses() {
    XCTAssertNil(OfficialEpisodeAdvance.next(afterSeason: 2, episode: 2, schedule: schedule, policy: binge))
  }

  func testAutoPlayOffDismisses() {
    XCTAssertNil(OfficialEpisodeAdvance.next(afterSeason: 1, episode: 1, schedule: schedule, policy: off))
  }

  func testUnknownEpisodeDismisses() {
    XCTAssertNil(OfficialEpisodeAdvance.next(afterSeason: 9, episode: 9, schedule: schedule, policy: binge))
  }
}
