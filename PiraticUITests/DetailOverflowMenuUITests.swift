//
//  DetailOverflowMenuUITests.swift
//  PiraticUITests
//
//  iPhone / iPad: the title page's «…» stays open while the details arrive, and holds
//  what they brought the next time it opens. It closed by itself with every update of
//  the page (Sasha, 2026-12-13). `-PIRATICSlowDetails` holds the stand-in details back,
//  as a real connection does, so the menu is open when they land.
//

import XCTest

#if os(iOS)
final class DetailOverflowMenuUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  @MainActor func testFilmMenuStaysOpenWhileDetailsArrive() { checkMenu(fixture: "film") }
  @MainActor func testSeriesMenuStaysOpenWhileDetailsArrive() { checkMenu(fixture: "seasonStrip") }

  @MainActor private func checkMenu(fixture: String) {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICDetailFixture", fixture,
                            "-PIRATICSlowDetails", "6",
                            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()

    let more = app.buttons["piratic.title.more"].firstMatch
    XCTAssertTrue(more.waitForExistence(timeout: 20),
                  "no «…» in the bar: \(app.navigationBars.buttons.allElementsBoundByIndex.map(\.label))")
    // The details are still on their way: the marks they bring are not in «…» yet, so
    // what follows runs while they land, not after (a slow launch would skip the case).
    more.tap()
    XCTAssertFalse(app.buttons["Mark as Watched"].firstMatch.exists,
                   "the details landed before «…» opened; raise -PIRATICSlowDetails")
    // Always in «…», details or not.
    let item = app.buttons["Remove from Recently Watched"].firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
    // The details land 6 s after the page asks; every update after them used to close it.
    for tick in 1...16 {
      Thread.sleep(forTimeInterval: 0.5)
      XCTAssertTrue(item.exists, "«…» closed by itself \(Double(tick) * 0.5) s after it opened")
    }
    let open = XCTAttachment(screenshot: app.screenshot())
    open.name = "\(fixture) menu still open"
    open.lifetime = .keepAlways
    add(open)

    // Closed and opened again: built anew, with what the details brought.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
    XCTAssertTrue(item.waitForNonExistence(timeout: 5))
    more.tap()
    XCTAssertTrue(app.buttons["Mark as Watched"].firstMatch.waitForExistence(timeout: 5),
                  app.debugDescription)
    let reopened = XCTAttachment(screenshot: app.screenshot())
    reopened.name = "\(fixture) menu reopened"
    reopened.lifetime = .keepAlways
    add(reopened)
  }
}
#endif
