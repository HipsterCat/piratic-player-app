#if os(tvOS)
//
//  TSKFocusedRowTests.swift
//  PiraticTests
//
//  The row Back returns to in Settings, found again after the page re-read its rows.
//

import XCTest
@testable import Piratic

final class TSKFocusedRowTests: XCTestCase {
  private let page: [[String?]] = [["Theme", "Language"], ["Look", "When"], ["Badge", "When"]]

  func testTheSameRowsKeepThePlace() {
    XCTAssertEqual(find(1, 0, "Look", in: page), IndexPath(row: 0, section: 1))
  }

  func testARowAddedAboveMovesThePlaceDown() {
    XCTAssertEqual(find(0, 1, "Language", in: [["Theme", "New", "Language"]]), IndexPath(row: 2, section: 0))
    XCTAssertEqual(find(1, 0, "Look", in: [["New"]] + page), IndexPath(row: 0, section: 2))
  }

  func testOfTwoRowsWithOneTitleTheNearestIsTaken() {
    XCTAssertEqual(find(1, 1, "When", in: page), IndexPath(row: 1, section: 1))
    XCTAssertEqual(find(2, 1, "When", in: page), IndexPath(row: 1, section: 2))
  }

  func testARenamedOrRemovedRowKeepsThePlace() {
    XCTAssertEqual(find(1, 0, "Look", in: [["Тема", "Язык"], ["Вид", "Когда"]]), IndexPath(row: 0, section: 1))
    XCTAssertEqual(find(1, 1, "Gone", in: [["Theme"], ["Look"]]), IndexPath(row: 0, section: 1))
    XCTAssertEqual(find(0, 1, nil, in: page), IndexPath(row: 1, section: 0))
  }

  func testNothingToReturnTo() {
    XCTAssertNil(find(3, 0, "Gone", in: page))
    XCTAssertNil(find(0, 0, "Gone", in: [[]]))
  }

  private func find(_ section: Int, _ row: Int, _ title: String?, in titles: [[String?]]) -> IndexPath? {
    TSKFocusedRow.find(IndexPath(row: row, section: section), title: title, in: titles)
  }
}
#endif
