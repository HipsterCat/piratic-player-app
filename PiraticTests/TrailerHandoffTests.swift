//
//  TrailerHandoffTests.swift
//  PiraticTests
//
//  The one trailer player moves from the Home banner to a title page only for the same
//  title (`TrailerPreviewModel`); another title gets its own trailer.
//

import AVFoundation
import XCTest
@testable import Piratic

@MainActor
final class TrailerHandoffTests: XCTestCase {

  private let film = URL(string: "https://trailers.invalid/film.m3u8")!
  private let series = URL(string: "https://trailers.invalid/series.m3u8")!
  private var home: TrailerPreviewModel!
  private var details: TrailerPreviewModel!

  override func setUp() async throws {
    home = TrailerPreviewModel()
    home.surface = .home
    details = TrailerPreviewModel()
    home.start(url: film, itemID: 1)
    try XCTSkipIf(home.player == nil, "Autoplay is held on this machine")
  }

  override func tearDown() async throws {
    details?.stop()
    home?.stop()
    details = nil
    home = nil
  }

  func testSameTitleTakesTheLivePlayer() {
    let live = home.player
    XCTAssertTrue(details.adoptLiveIfPossible(itemID: 1))
    XCTAssertTrue(details.player === live)
    XCTAssertEqual(details.currentURL, film)
  }

  /// «Король гольфа» opened after the Spider-Man banner played Spider-Man's trailer.
  func testAnotherTitlePlaysItsOwnTrailer() {
    let live = home.player
    XCTAssertFalse(details.adoptLiveIfPossible(itemID: 2))
    XCTAssertFalse(details.adoptLiveIfPossible(itemID: 2, url: series))
    details.start(url: series, itemID: 2)
    XCTAssertNotNil(details.player)
    XCTAssertFalse(details.player === live)
    XCTAssertEqual(details.currentURL, series)
    XCTAssertNil(home.player)
  }

  func testBannerTakesItsOwnTrailerBack() {
    details.start(url: series, itemID: 2)
    let other = details.player
    home.cancelHoldAndResume()
    XCTAssertNotNil(home.player)
    XCTAssertFalse(home.player === other)
    XCTAssertEqual(home.currentURL, film)
    XCTAssertNil(details.player)
  }

  /// The banner turning to its next title while the last one's frame is still held.
  func testNextTitleOnTheSameSurfaceReplacesTheTrailer() {
    let first = home.player
    home.pauseAndHold()
    home.start(url: series, itemID: 2)
    XCTAssertFalse(home.player === first)
    XCTAssertEqual(home.currentURL, series)
  }

  /// The bar's speaker and expand stood over a plain still (Sasha, 2026-12-25): a trailer
  /// counts as showing only with a frame on screen.
  func testReadyWithoutAFrameIsNotShowing() throws {
    let player = try XCTUnwrap(home.player)
    XCTAssertFalse(home.isShowing)
    home.noteFrameShown(true, of: AVPlayer())
    XCTAssertFalse(home.isFrameShown, "Another player's frame")
    home.noteFrameShown(true, of: player)
    XCTAssertTrue(home.isFrameShown)
    XCTAssertFalse(home.isShowing, "The item is not ready yet")
    home.stop()
    XCTAssertFalse(home.isFrameShown)
  }

  /// Opened from the banner and watched to its end on the title page: neither page keeps it.
  func testEndedTrailerLeavesBothSurfaces() async throws {
    XCTAssertTrue(details.adoptLiveIfPossible(itemID: 1))
    XCTAssertNotNil(home.player)
    let item = try XCTUnwrap(details.player?.currentItem)
    NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: item)
    for _ in 0..<50 where details.player != nil { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertNil(details.player)
    XCTAssertNil(home.player)
  }
}
