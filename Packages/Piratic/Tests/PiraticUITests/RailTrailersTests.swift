//
//  RailTrailersTests.swift
//  PiraticUITests
//

import XCTest
@testable import PiraticUI

final class RailTrailersTests: XCTestCase {
  func testEveryCardHasItsTurnFromTheFirstToTheLast() {
    XCTAssertEqual(RailTrailers.settledIndex(offset: 0, maxOffset: 1000, count: 10), 0)
    XCTAssertEqual(RailTrailers.settledIndex(offset: 1000, maxOffset: 1000, count: 10), 9)
    let seen = Set((0...100).map { RailTrailers.settledIndex(offset: CGFloat($0) * 10, maxOffset: 1000, count: 10) })
    XCTAssertEqual(seen, Set(0..<10))
  }

  func testRubberBandAndShortRailsStayInBounds() {
    XCTAssertEqual(RailTrailers.settledIndex(offset: -80, maxOffset: 1000, count: 10), 0)
    XCTAssertEqual(RailTrailers.settledIndex(offset: 1100, maxOffset: 1000, count: 10), 9)
    XCTAssertEqual(RailTrailers.settledIndex(offset: 0, maxOffset: -300, count: 2), 0)
    XCTAssertEqual(RailTrailers.settledIndex(offset: 0, maxOffset: 0, count: 0), 0)
  }
}
