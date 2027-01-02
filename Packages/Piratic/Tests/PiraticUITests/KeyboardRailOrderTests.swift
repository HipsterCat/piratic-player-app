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
}
#endif
