//
//  AmbientTrailerPolicyTests.swift
//
//  The ambient trailer's AVPlayer handoff and the Apple TV focus / sidebar / sheet
//  pause-and-blur policy — no player, no screen.
//

import XCTest
@testable import PiraticUI

final class AmbientTrailerHandoffTests: XCTestCase {

  private let home = AmbientTrailerSurface.home
  private let details = AmbientTrailerSurface.details
  private let urlA = URL(string: "https://cdn.example/a.m3u8")!
  private let urlB = URL(string: "https://cdn.example/b.m3u8")!

  private func id(_ item: Int, _ url: URL) -> AmbientTrailerIdentity {
    AmbientTrailerIdentity(itemID: item, url: url)
  }

  func testHomeStartThenDetailsAdoptsLivePlayer() {
    var handoff = AmbientTrailerHandoff()
    XCTAssertEqual(handoff.claim(home, identity: id(1, urlA), urlExpired: false), .startNew)
    XCTAssertEqual(handoff.owner, .home)
    XCTAssertEqual(handoff.release(home, reason: .pageCovered), .keepPlaying)
    XCTAssertEqual(handoff.claim(details, identity: id(1, urlA), urlExpired: false), .adoptLive)
    XCTAssertEqual(handoff.owner, .details)
  }

  func testDetailsCanAdoptByItemIDBeforeURLResolves() {
    var handoff = AmbientTrailerHandoff()
    XCTAssertEqual(handoff.claim(home, identity: id(7, urlA), urlExpired: false), .startNew)
    XCTAssertEqual(handoff.claimItem(details, itemID: 7), .adoptLive)
    XCTAssertEqual(handoff.owner, .details)
  }

  func testPopBackHandsPlayerToHomeWithoutRestart() {
    var handoff = AmbientTrailerHandoff()
    _ = handoff.claim(home, identity: id(1, urlA), urlExpired: false)
    _ = handoff.release(home, reason: .pageCovered)
    _ = handoff.claim(details, identity: id(1, urlA), urlExpired: false)
    XCTAssertEqual(handoff.reclaim(home), .adoptLive)
    XCTAssertEqual(handoff.owner, .home)
  }

  func testSameSurfaceClaimIsKeepPlaying() {
    var handoff = AmbientTrailerHandoff()
    _ = handoff.claim(home, identity: id(1, urlA), urlExpired: false)
    XCTAssertEqual(handoff.claim(home, identity: id(1, urlA), urlExpired: false), .keepPlaying)
  }

  func testDifferentTitleStartsNew() {
    var handoff = AmbientTrailerHandoff()
    _ = handoff.claim(home, identity: id(1, urlA), urlExpired: false)
    XCTAssertEqual(handoff.claim(home, identity: id(2, urlB), urlExpired: false), .startNew)
    XCTAssertEqual(handoff.identity?.itemID, 2)
  }

  func testExpiredURLSkips() {
    var handoff = AmbientTrailerHandoff()
    XCTAssertEqual(handoff.claim(home, identity: id(1, urlA), urlExpired: true), .skip)
    XCTAssertNil(handoff.owner)
  }

  func testSlideExitParksThenHoldElapsedTearsDown() {
    var handoff = AmbientTrailerHandoff()
    _ = handoff.claim(home, identity: id(1, urlA), urlExpired: false)
    let parked = handoff.release(home, reason: .slideExit)
    guard case .pauseAndHold(let generation) = parked else {
      return XCTFail("expected pauseAndHold, got \(parked)")
    }
    XCTAssertNil(handoff.owner)
    XCTAssertEqual(handoff.holdIdentity?.itemID, 1)
    XCTAssertEqual(handoff.holdElapsed(generation), .teardownHold(generation: generation))
    XCTAssertNil(handoff.holdIdentity)
  }

  func testSwitchBackDuringSlideHoldResumesInsteadOfTeardown() {
    var handoff = AmbientTrailerHandoff()
    _ = handoff.claim(home, identity: id(1, urlA), urlExpired: false)
    let parked = handoff.release(home, reason: .slideExit)
    guard case .pauseAndHold(let generation) = parked else {
      return XCTFail("expected pauseAndHold")
    }
    XCTAssertEqual(handoff.claim(home, identity: id(1, urlA), urlExpired: false), .resumeHold)
    XCTAssertEqual(handoff.owner, .home)
    XCTAssertEqual(handoff.holdElapsed(generation), .skip)
  }

  func testStaleHoldElapsedIsIgnoredAfterNewerSlide() {
    var handoff = AmbientTrailerHandoff()
    _ = handoff.claim(home, identity: id(1, urlA), urlExpired: false)
    let first = handoff.release(home, reason: .slideExit)
    guard case .pauseAndHold(let gen1) = first else { return XCTFail("hold 1") }
    _ = handoff.claim(home, identity: id(2, urlB), urlExpired: false)
    let second = handoff.release(home, reason: .slideExit)
    guard case .pauseAndHold(let gen2) = second else { return XCTFail("hold 2") }
    XCTAssertNotEqual(gen1, gen2)
    XCTAssertEqual(handoff.holdElapsed(gen1), .skip)
    XCTAssertEqual(handoff.holdElapsed(gen2), .teardownHold(generation: gen2))
  }

  func testOverlayAndFocusLossPauseWithoutClearingOwner() {
    var handoff = AmbientTrailerHandoff()
    _ = handoff.claim(home, identity: id(1, urlA), urlExpired: false)
    XCTAssertEqual(handoff.release(home, reason: .overlay), .pause)
    XCTAssertEqual(handoff.owner, .home)
    XCTAssertEqual(handoff.release(home, reason: .focusLost), .pause)
    XCTAssertEqual(handoff.identity?.itemID, 1)
  }

  func testStopTearsDown() {
    var handoff = AmbientTrailerHandoff()
    _ = handoff.claim(home, identity: id(1, urlA), urlExpired: false)
    XCTAssertEqual(handoff.release(home, reason: .stop), .teardown)
    XCTAssertNil(handoff.owner)
    XCTAssertNil(handoff.identity)
  }
}

final class AmbientTrailerFocusPolicyTests: XCTestCase {

  private func input(hero: Bool = true, overlay: Bool = false, scroll: CGFloat = 0,
                     visible: Bool = true, turning: Bool = false) -> AmbientTrailerFocusInput {
    AmbientTrailerFocusInput(heroFocused: hero, overlayActive: overlay,
                             scrollOffset: scroll, pageVisible: visible, turning: turning)
  }

  func testHeroFocusedPlaysWithoutBlur() {
    let policy = AmbientTrailerFocusPolicy(input: input())
    XCTAssertTrue(policy.shouldPlay)
    XCTAssertFalse(policy.applyScrollBlur)
    XCTAssertNil(policy.release)
  }

  func testSidebarOverlayPausesWithoutScrollBlur() {
    let policy = AmbientTrailerFocusPolicy(input: input(overlay: true))
    XCTAssertFalse(policy.shouldPlay)
    XCTAssertFalse(policy.applyScrollBlur)
    XCTAssertEqual(policy.release, .overlay)
  }

  func testSheetOverlayPausesWithoutScrollBlur() {
    let policy = AmbientTrailerFocusPolicy(input: input(hero: false, overlay: true))
    XCTAssertFalse(policy.shouldPlay)
    XCTAssertFalse(policy.applyScrollBlur)
    XCTAssertEqual(policy.release, .overlay)
  }

  func testOverlayDoesNotInheritAFakeScrollOffsetAsBlur() {
    // Opening the sidebar can jitter contentOffset / insets. Overlay wins: no wash.
    let policy = AmbientTrailerFocusPolicy(input: input(hero: false, overlay: true, scroll: 80))
    XCTAssertFalse(policy.shouldPlay)
    XCTAssertFalse(policy.applyScrollBlur)
    XCTAssertEqual(policy.release, .overlay)
  }

  func testActualScrollDownBlursAndPauses() {
    let policy = AmbientTrailerFocusPolicy(input: input(hero: false, scroll: 80))
    XCTAssertFalse(policy.shouldPlay)
    XCTAssertTrue(policy.applyScrollBlur)
    XCTAssertEqual(policy.release, .scrolledDown)
  }

  func testFocusLostIntoPageWithoutScrollPausesWithoutBlur() {
    let policy = AmbientTrailerFocusPolicy(input: input(hero: false, scroll: 0))
    XCTAssertFalse(policy.shouldPlay)
    XCTAssertFalse(policy.applyScrollBlur)
    XCTAssertEqual(policy.release, .focusLost)
  }

  func testPageCoveredKeepsHandoffPathWithoutBlur() {
    let policy = AmbientTrailerFocusPolicy(input: input(visible: false))
    XCTAssertFalse(policy.shouldPlay)
    XCTAssertFalse(policy.applyScrollBlur)
    XCTAssertEqual(policy.release, .pageCovered)
  }

  func testTurningIsSlideExit() {
    let policy = AmbientTrailerFocusPolicy(input: input(turning: true))
    XCTAssertFalse(policy.shouldPlay)
    XCTAssertEqual(policy.release, .slideExit)
  }

  func testChromeNeverTouchesDisplayCriteriaAndCapsABR() {
    XCTAssertFalse(AmbientTrailerChrome.appliesPreferredDisplayCriteria)
    XCTAssertEqual(AmbientTrailerChrome.maximumResolution, CGSize(width: 1920, height: 1080))
    XCTAssertEqual(AmbientTrailerChrome.peakBitRate, 12_000_000)
    XCTAssertEqual(AmbientTrailerChrome.fadeInDuration, 1.2, accuracy: 0.01)
    XCTAssertEqual(AmbientTrailerChrome.slideHoldDuration, 1.0, accuracy: 0.01)
  }
}

final class AmbientTrailerSlideExitTests: XCTestCase {

  func testLeaveParksThenElapsedReleases() {
    var exit = AmbientTrailerSlideExit()
    let (gen, command) = exit.leave(itemID: 3)
    XCTAssertEqual(command, .pauseAndHold(generation: gen))
    XCTAssertEqual(exit.elapsed(gen, itemID: 3), .teardownHold(generation: gen))
  }

  func testEnterSameItemCancelsHold() {
    var exit = AmbientTrailerSlideExit()
    let (gen, _) = exit.leave(itemID: 3)
    XCTAssertEqual(exit.enter(itemID: 3), .resumeHold)
    XCTAssertEqual(exit.elapsed(gen, itemID: 3), .skip)
  }

  func testStaleElapsedAfterSwitchingAwayIsIgnored() {
    var exit = AmbientTrailerSlideExit()
    let (gen1, _) = exit.leave(itemID: 3)
    XCTAssertEqual(exit.enter(itemID: 4), .skip)
    let (gen2, _) = exit.leave(itemID: 4)
    XCTAssertEqual(exit.elapsed(gen1, itemID: 3), .skip)
    XCTAssertEqual(exit.elapsed(gen2, itemID: 4), .teardownHold(generation: gen2))
  }
}

final class AmbientTrailerURLTests: XCTestCase {

  func testUnixEQueryIsExpiry() {
    let url = URL(string: "https://cdn.example/a.m3u8?e=1893456000&sig=abc")!
    XCTAssertEqual(AmbientTrailerURL.expiryDate(of: url)?.timeIntervalSince1970, 1_893_456_000)
    XCTAssertFalse(AmbientTrailerURL.isExpired(url, now: Date(timeIntervalSince1970: 1_800_000_000)))
    XCTAssertTrue(AmbientTrailerURL.isExpired(url, now: Date(timeIntervalSince1970: 1_893_456_001)))
  }

  func testMissingOrNonUnixEIsNotExpiry() {
    XCTAssertNil(AmbientTrailerURL.expiryDate(of: URL(string: "https://cdn.example/a.m3u8")!))
    XCTAssertNil(AmbientTrailerURL.expiryDate(of: URL(string: "https://cdn.example/a.m3u8?e=1")!))
    XCTAssertNil(AmbientTrailerURL.expiryDate(of: URL(string: "https://cdn.example/a.m3u8?e=deadbeef")!))
    XCTAssertFalse(AmbientTrailerURL.isExpired(URL(string: "https://cdn.example/a.m3u8")!))
  }
}

final class AmbientTrailerReserveTests: XCTestCase {

  private func enough(_ ahead: Double, of remaining: Double, in seconds: Double) -> Bool {
    AmbientTrailerReserve.isEnough(ahead: ahead, remaining: remaining, loadingFor: seconds)
  }

  func testNothingLoadedIsNeverEnough() {
    XCTAssertFalse(enough(0, of: 120, in: 0))
    XCTAssertFalse(enough(0, of: 0, in: 5))
  }

  func testSlowLinkWaitsForTheFullReserve() {
    XCTAssertFalse(enough(10, of: 120, in: 10))
    XCTAssertFalse(enough(19, of: 120, in: 25))
    XCTAssertTrue(enough(20, of: 120, in: 25))
  }

  func testFastLinkStartsSooner() {
    XCTAssertFalse(enough(5, of: 120, in: 1))
    XCTAssertTrue(enough(8, of: 120, in: 2))
  }

  func testShortTrailerNeedsHalf() {
    XCTAssertFalse(enough(14, of: 30, in: 20))
    XCTAssertTrue(enough(15, of: 30, in: 20))
  }

  func testUnknownLengthNeedsTheFullReserve() {
    XCTAssertFalse(enough(12, of: .nan, in: 20))
    XCTAssertTrue(enough(20, of: .nan, in: 20))
  }
}
