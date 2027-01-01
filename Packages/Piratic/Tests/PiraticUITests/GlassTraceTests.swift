#if DEBUG
import XCTest
@testable import PiraticUI

@MainActor
final class GlassTraceTests: XCTestCase {
  func testListsTheChangesOfOneTurnWithTheirPlaces() {
    let log = GlassTraceLog()
    let bar = GlassSurfaceTrace(log: log)
    let button = GlassSurfaceTrace(log: log)

    bar.note("light", at: "Bar.swift:1")
    button.note("light", at: "Button.swift:2")
    XCTAssertEqual(log.changes, [], "the first look is no change")

    bar.note("dark", at: "Bar.swift:1")
    button.note("light", at: "Button.swift:2")
    bar.note("light", at: "Bar.swift:1")
    XCTAssertEqual(log.changes, ["Bar.swift:1 light → dark", "Bar.swift:1 dark → light"])

    log.flush()
    XCTAssertEqual(log.changes, [], "a new turn")
  }
}
#endif
