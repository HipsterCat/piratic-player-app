//
//  TrailerHandoffTests.swift
//  PiraticTests
//
//  The one trailer player moves from the Home banner to a title page only for the same
//  title (`TrailerPreviewModel`); another title gets its own trailer.
//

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
}
