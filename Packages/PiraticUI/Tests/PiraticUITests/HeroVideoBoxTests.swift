//
//  HeroVideoBoxTests.swift
//
//  The hero video beside the iPad's open sidebar: centred on the visible part, no larger
//  than it takes to fill it.
//

import XCTest
@testable import PiraticUI

final class HeroVideoBoxTests: XCTestCase {
  /// An 11" iPad's hero with its 280 pt sidebar open.
  private let hero = CGSize(width: 1194, height: 514)
  private let sidebar: CGFloat = 280
  private var visibleCentre: CGFloat { sidebar + (hero.width - sidebar) / 2 }

  func testNoSidebarFillsTheHero() {
    XCTAssertEqual(HeroVideoBox.frame(in: hero, coveredLeading: 0, picture: CGSize(width: 1920, height: 1080)),
                   CGRect(origin: .zero, size: hero))
  }

  func testUnknownPictureTakesTheVisiblePart() {
    XCTAssertEqual(HeroVideoBox.frame(in: hero, coveredLeading: sidebar, picture: .zero),
                   CGRect(x: 280, y: 0, width: 914, height: 514))
  }

  func testWidePictureIsCentredAndRunsUnderTheSidebar() {
    let tall = CGSize(width: 1194, height: 615)
    let box = HeroVideoBox.frame(in: tall, coveredLeading: sidebar, picture: CGSize(width: 1920, height: 1080))
    XCTAssertEqual(box.midX, visibleCentre, accuracy: 0.01)
    // Exactly the picture at the height's scale: nothing is scaled up for the sidebar.
    XCTAssertEqual(box.width, 615 * 16 / 9, accuracy: 0.01)
    XCTAssertLessThan(box.minX, sidebar)
  }

  func testVeryWidePictureStopsAtTheHerosEdge() {
    let box = HeroVideoBox.frame(in: hero, coveredLeading: sidebar, picture: CGSize(width: 4000, height: 1000))
    XCTAssertEqual(box.minX, 0, accuracy: 0.01)
    XCTAssertEqual(box.midX, visibleCentre, accuracy: 0.01)
  }

  func testEdgeFadesOnlyUnderTheSidebar() throws {
    let video = CGRect(x: 180, y: 0, width: 1114, height: 615)
    let fade = try XCTUnwrap(HeroVideoBox.edgeFade(video: video, width: 1194, coveredLeading: sidebar))
    XCTAssertEqual(fade.clear, 180.0 / 1194, accuracy: 0.0001)
    XCTAssertEqual(fade.opaque, 280.0 / 1194, accuracy: 0.0001)
    // The whole hero, a video past the hero's edge, one starting where the sidebar ends.
    XCTAssertNil(HeroVideoBox.edgeFade(video: CGRect(origin: .zero, size: hero), width: 1194, coveredLeading: 0))
    XCTAssertNil(HeroVideoBox.edgeFade(video: video.offsetBy(dx: -180, dy: 0), width: 1194, coveredLeading: sidebar))
    XCTAssertNil(HeroVideoBox.edgeFade(video: video.offsetBy(dx: 100, dy: 0), width: 1194, coveredLeading: sidebar))
  }

  func testOverlayIsTheSidebarNotTheNotch() {
    XCTAssertEqual(PageMargins(leading: 320, trailing: 40, contentWidth: 634, base: 40).leadingOverlay, 280)
    XCTAssertEqual(PageMargins(leading: 102, trailing: 102, contentWidth: 750, base: 40).leadingOverlay, 0)
  }
}
