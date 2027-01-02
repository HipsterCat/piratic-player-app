//
//  WideHeroStageTests.swift
//
//  When a hero stands its whole picture beside the words, and at what size.
//

#if !os(tvOS)
import XCTest
@testable import PiraticUI

final class WideHeroStageTests: XCTestCase {
  func testOrdinaryScreensKeepTheirHero() {
    // A MacBook window, a full-screen window on a 16:9 display, an iPad, an iPhone upright.
    for (width, screen) in [(1440.0, 900.0), (2560, 1415), (1194, 834), (402, 874), (0, 0)] {
      XCTAssertNil(WideHeroStage(width: width, screen: screen, isPhone: false))
    }
  }

  func testPhoneOnItsSideFillsTheScreenWithTheWholePicture() throws {
    let stage = try XCTUnwrap(WideHeroStage(width: 956, screen: 440, isPhone: true))
    XCTAssertEqual(stage.band, CGSize(width: 956, height: 440))
    XCTAssertEqual(stage.picture, CGSize(width: 782, height: 440))
  }

  func testWideWindowLeavesTheNextRowInView() throws {
    let stage = try XCTUnwrap(WideHeroStage(width: 2400, screen: 1000, isPhone: false))
    XCTAssertEqual(stage.band.height, 800)
    XCTAssertEqual(stage.picture.width, 1422)
    XCTAssertLessThan(stage.poster.width + stage.picture.width, stage.band.width)
  }

  func testPictureIsNeverWiderThanTheHero() throws {
    for aspect in stride(from: WideHeroStage.minimumAspect, through: 4, by: 0.1) {
      let stage = try XCTUnwrap(WideHeroStage(width: aspect * 900 + 1, screen: 900, isPhone: false))
      XCTAssertLessThanOrEqual(stage.picture.width, stage.band.width)
    }
  }
}
#endif
