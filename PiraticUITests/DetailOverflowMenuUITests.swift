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

  /// Кинопаб is down: the details call answers 502 after a while, the page carries on
  /// from the card with a toast and retries quietly (Sasha's film, 2026-12-13).
  @MainActor func testFilmMenuStaysOpenWhenDetailsFail() {
    checkMenu(fixture: "film", extra: ["-PIRATICFailDetails", "502"], reopenedItem: nil)
  }

  /// TMDB answers late on a series watched up to what kino.pub has: the next episode's
  /// date makes Follow the hero's lead, and the bell beside «…» leaves the bar.
  /// 12 s, not 3: on CI's iOS simulator «…» comes up after 6 s or more, and TMDB had
  /// already taken the bell out of the bar before the test first looked for it (failing on
  /// main since 2026-12-14). Still before the details' 15 s, so TMDB is what moves it.
  @MainActor func testMenuStaysOpenWhenBellLeavesBar() {
    checkMenu(fixture: "missing", extra: ["-PIRATICSlowMetadata", "12"],
              reopenedItem: nil, bellLeaves: true)
  }

  @MainActor private func checkMenu(fixture: String, extra: [String] = [],
                                    reopenedItem: String? = "Mark as Watched",
                                    bellLeaves: Bool = false) {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICDetailFixture", fixture,
                            // 15, not 6: on CI's iOS simulator «…» came up after 6 s had passed.
                            "-PIRATICSlowDetails", "15",
                            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
    app.launch()

    let more = app.buttons["piratic.title.more"].firstMatch
    XCTAssertTrue(more.waitForExistence(timeout: 20),
                  "no «…» in the bar: \(app.navigationBars.buttons.allElementsBoundByIndex.map(\.label))")
    let bell = app.buttons["piratic.title.bell"].firstMatch
    if bellLeaves {
      XCTAssertTrue(bell.exists, "the bell is not in the bar before TMDB answers")
    }
    more.tap()
    // The details are still on their way: the mark that needs them stands grey, so
    // what follows runs while they land, not after (a slow launch would skip the case).
    let early = app.buttons["Mark as Watched"].firstMatch
    XCTAssertFalse(early.exists && early.isEnabled,
                   "the details landed before «…» opened; raise -PIRATICSlowDetails")
    // Always in «…», details or not: Share. «Remove from Recently Watched» is there only
    // once something of the title was watched (Sasha, 2026-12-16), and the fixtures have
    // no history, so it no longer marks the menu as open (Sasha, 2026-12-20).
    let item = app.buttons["Share"].firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
    for tick in 1...24 {
      Thread.sleep(forTimeInterval: 0.5)
      XCTAssertTrue(item.exists, "«…» closed by itself \(Double(tick) * 0.5) s after it opened")
    }
    if bellLeaves {
      // The bar did change under the open menu (bounded, not taken on time alone).
      XCTAssertTrue(bell.waitForNonExistence(timeout: 10), "TMDB never took the bell out of the bar")
      XCTAssertTrue(item.exists, "«…» closed when the bell left the bar")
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
      XCTAssertTrue(app.buttons[reopenedItem].firstMatch.waitForExistence(timeout: 15),
                    app.debugDescription)
      XCTAssertTrue(app.buttons[reopenedItem].firstMatch.isEnabled, "the details did not enable it")
    }
  }
}
#endif
