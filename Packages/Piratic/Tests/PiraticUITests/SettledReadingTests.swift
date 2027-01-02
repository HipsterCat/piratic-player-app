import XCTest
@testable import PiraticUI

@MainActor
final class SettledReadingTests: XCTestCase {
  func testOnlyTheLastPassOfATurnIsTold() {
    let reading = SettledReading<Bool>()
    var told: [Bool] = []
    reading.action = { told.append($0) }

    [true, false, true, false].forEach(reading.note)
    XCTAssertEqual(told, [], "not inside the layout")
    reading.settle()
    XCTAssertEqual(told, [false])

    [true, false].forEach(reading.note)
    reading.settle()
    XCTAssertEqual(told, [false], "there and back is no change")

    reading.note(true)
    reading.settle()
    XCTAssertEqual(told, [false, true])
  }
}
