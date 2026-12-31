//
//  HomeFeedShelfWidthTests.swift
//  PiraticTests
//
//  Home's rows of services are built ahead of sight at the page's width, not at a guess: a
//  guess is laid out again in the frame that shows the row (docs/engineering/performance.md,
//  2026-12-31).
//

#if os(iOS)
import PiraticUI
import SwiftUI
import XCTest
@testable import Piratic
@testable import PiraticUI

@MainActor
final class HomeFeedShelfWidthTests: XCTestCase {
  /// The height asked for before the row was ever shown, as a lazy stack asks for it.
  private func heightAhead(pageWidth: CGFloat?, in width: CGFloat) -> CGFloat {
    let row = MediaRow(id: "services", title: "Services", cards: [], places: .drawnByPage)
    let shelf = HomeFeedShelf(row: row, places: .streaming(StreamingService.all))
      .environment(\.pageWidth, pageWidth)
      .environment(NavigationState())
    return UIHostingController(rootView: shelf).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
  }

  /// 2000 pt: at 1000 the cards happen to be as wide as at the guess.
  func testRowIsBuiltForThePagesWidth() {
    let guessed = heightAhead(pageWidth: nil, in: 2000), given = heightAhead(pageWidth: 2000, in: 2000)
    XCTAssertGreaterThan(guessed, 0)
    XCTAssertNotEqual(given, guessed, accuracy: 1, "the page's width changed nothing: the row guesses it")
  }
}
#endif
