#if DEBUG
import XCTest
@testable import PiraticUI

@MainActor
final class ScrollReadingTraceTests: XCTestCase {
  func testCountsOnlyRepeatedChangesOfOneFrame() {
    let trace = ScrollReadingTrace()
    trace.note(0, at: "Rail:1")
    trace.note(0, at: "Rail:1")
    XCTAssertEqual(trace.changes, 0, "the first value is no change")
    trace.note(900, at: "Rail:1")
    XCTAssertEqual(trace.changes, 1)
    trace.note(990, at: "Rail:1")
    XCTAssertEqual(trace.changes, 2)
    XCTAssertEqual(trace.values, ["0", "900", "990"])
    trace.endFrame()
    trace.note(1500, at: "Rail:1")
    XCTAssertEqual(trace.changes, 1, "a new frame")
  }
}
#endif
