//
//  PlaybackStartupTests.swift
//
//  Connect vs first-frame budgets, and when a stall may auto-try the next source.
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

  func testNextCandidateSkipsOnesAlreadyTried() {
    XCTAssertEqual(PlaybackStartup.nextCandidate(tried: [], among: ["kinopub", "filmix", "soap4me"]), "kinopub")
    XCTAssertEqual(PlaybackStartup.nextCandidate(tried: ["kinopub"], among: ["kinopub", "filmix"]), "filmix")
    XCTAssertNil(PlaybackStartup.nextCandidate(tried: ["kinopub", "filmix"], among: ["kinopub", "filmix"]))
    XCTAssertNil(PlaybackStartup.nextCandidate(tried: [], among: [String]()))
  }
}
