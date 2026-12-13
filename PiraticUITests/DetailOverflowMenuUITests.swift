//
//  DetailOverflowMenuUITests.swift
//  PiraticUITests
//
//  iPhone / iPad: the title page's «…» stays open while the page fills in, and holds
//  what the details brought the next time it opens. It closed by itself with every new
//  thing on the page (Sasha, 2026-12-13). `-PIRATICSlowDetails` holds the stand-in details
//  back, as a real connection does, so the menu is open when they land — and with them
//  the trailer (its bar buttons) and, with real art, the picture over the bar.
//

import XCTest

#if os(iOS)
final class DetailOverflowMenuUITests: XCTestCase {
  private static let trailer =
    "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8"

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  @MainActor func testFilmMenuStaysOpenWhileDetailsArrive() { checkMenu(fixture: "film") }
  @MainActor func testSeriesMenuStaysOpenWhileDetailsArrive() { checkMenu(fixture: "seasonStrip") }
  /// The trailer comes with the details and puts Full Screen (and on iPad the speaker)
  /// into the bar beside «…».
  @MainActor func testMenuStaysOpenWhenTrailerStarts() {
    checkMenu(fixture: "film", extra: ["-PIRATICFixtureTrailer", Self.trailer])
  }
  /// The picture arrives over the network and turns the bar dark over it.
  @MainActor func testMenuStaysOpenWhenPictureArrives() {
    checkMenu(fixture: "film", extra: ["-PIRATICFixtureRealArt", "YES"])
  }

  /// TMDB answers late: the next episode's date makes Follow the hero's lead, and the
  /// bell beside «…» goes; Follow's state and the dates land with it.
  @MainActor func testMenuStaysOpenWhenBellLeavesBar() {
    checkMenu(fixture: "awaiting", extra: ["-PIRATICSlowMetadata", "8"], reopenedItem: nil)
  }
  @MainActor func testMenuStaysOpenWhenTMDBArrives() {
    checkMenu(fixture: "seasonStrip", extra: ["-PIRATICSlowMetadata", "8"])
  }

  @MainActor private func checkMenu(fixture: String, extra: [String] = [],
                                    reopenedItem: String? = "Mark as Watched") {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICDetailFixture", fixture,
                            "-PIRATICSlowDetails", "6",
                            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
    app.launch()

    let more = app.buttons["piratic.title.more"].firstMatch
    XCTAssertTrue(more.waitForExistence(timeout: 20),
                  "no «…» in the bar: \(app.navigationBars.buttons.allElementsBoundByIndex.map(\.label))")
    more.tap()
    // The details are still on their way: the marks they bring are not in «…» yet, so
    // what follows runs while they land, not after (a slow launch would skip the case).
    XCTAssertFalse(app.buttons["Mark as Watched"].firstMatch.exists,
                   "the details landed before «…» opened; raise -PIRATICSlowDetails")
    // Always in «…», details or not.
    let item = app.buttons["Remove from History"].firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
    for tick in 1...24 {
      Thread.sleep(forTimeInterval: 0.5)
      XCTAssertTrue(item.exists, "«…» closed by itself \(Double(tick) * 0.5) s after it opened")
    }
    let open = XCTAttachment(screenshot: app.screenshot())
    open.name = "\(fixture) menu still open"
    open.lifetime = .keepAlways
    add(open)

    // Closed and opened again: with what the details brought.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
    XCTAssertTrue(item.waitForNonExistence(timeout: 5))
    more.tap()
    if let reopenedItem {
      XCTAssertTrue(app.buttons[reopenedItem].firstMatch.waitForExistence(timeout: 5),
                    app.debugDescription)
    }
  }
}
#endif
