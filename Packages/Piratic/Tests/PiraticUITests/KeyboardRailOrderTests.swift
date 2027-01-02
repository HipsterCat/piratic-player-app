#if os(macOS)
import XCTest
@testable import PiraticUI

final class KeyboardRailOrderTests: XCTestCase {
  func testStepsByWhereTheCardsStandNotByWhenTheyCame() {
    let order = KeyboardRailOrder()
    let tokens = (0..<3).map { _ in UUID() }
    var shift: CGFloat = 0
    for (place, name) in [(2, "c"), (0, "a"), (1, "b")] {
      order.file(name, as: tokens[place]) { CGRect(x: CGFloat(place) * 100 - shift, y: 0, width: 90, height: 50) }
    }
    XCTAssertEqual(order.card(1, from: "a"), "b")
    shift = 150
    XCTAssertEqual(order.card(-1, from: "c"), "b")
    XCTAssertNil(order.card(1, from: "c"))
    XCTAssertNil(order.card(-1, from: "a"))

    order.remove(tokens[1])
    XCTAssertEqual(order.card(1, from: "a"), "c")
  }

  func testLinesOfCapsulesGoOneAfterAnother() {
    let order = KeyboardRailOrder()
    let frames: [(String, CGRect)] = [
      ("1", CGRect(x: 260, y: 99, width: 90, height: 36)), ("2", CGRect(x: 358, y: 99, width: 70, height: 36)),
      ("3", CGRect(x: 260, y: 145, width: 80, height: 36)), ("4", CGRect(x: 351, y: 145, width: 40, height: 36)),
      ("5", CGRect(x: 260, y: 191, width: 130, height: 36)),
    ]
    for (name, frame) in frames.shuffled() { order.file(name, as: UUID()) { frame } }
    for (card, next) in zip(frames, frames.dropFirst()) {
      XCTAssertEqual(order.card(1, from: card.0), AnyHashable(next.0))
    }
  }

  func testCardsOfDifferentHeightsAreOneLine() {
    let order = KeyboardRailOrder()
    order.file("episode", as: UUID()) { CGRect(x: 0, y: 0, width: 300, height: 220) }
    order.file("season", as: UUID()) { CGRect(x: 310, y: 20, width: 100, height: 130) }
    order.file("next", as: UUID()) { CGRect(x: 420, y: 0, width: 300, height: 220) }
    XCTAssertEqual(order.card(1, from: "episode"), "season")
    XCTAssertEqual(order.card(1, from: "season"), "next")
  }
}
#endif
