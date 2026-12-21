//
//  TVListFocusTests.swift
//  PiraticTests
//
//  «Где смотреть» / version rows keep the focused id while more providers arrive.
//

import XCTest
@testable import Piratic

final class TVListFocusTests: XCTestCase {

  func testKeepsTheCurrentRowWhenItIsStillThere() {
    XCTAssertEqual(TVListFocus.anchored("soap4me", in: ["kinopub", "soap4me", "filmix"]), "soap4me")
  }

  func testFallsToTheFirstRowWhenTheCurrentOneLeft() {
    XCTAssertEqual(TVListFocus.anchored("gone", in: ["kinopub", "filmix"]), "kinopub")
  }

  func testSeedsTheFirstRowWhenNothingIsFocusedYet() {
    XCTAssertEqual(TVListFocus.anchored(nil, in: ["kinopub", "filmix"]), "kinopub")
  }

  func testEmptyListHasNoFocus() {
    XCTAssertNil(TVListFocus.anchored("kinopub", in: []))
    XCTAssertNil(TVListFocus.anchored(nil, in: []))
  }
}
