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
  @MainActor func testMenuStaysOpenWhenBellLeavesBar() {
    checkMenu(fixture: "missing", extra: ["-PIRATICSlowMetadata", "3"],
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
    }
  }
}
#endif

#if os(iOS)
/// Probe (runs only with `TEST_RUNNER_PIRATIC_SPOTLIGHT_PROBE=1`): what the system's Spotlight
/// draws for the app's results and their long-press preview. The app indexes «Pirotest…»
/// stand-ins (`-PIRATICSpotlightProbe`); the test searches from the Home Screen and saves
/// screenshots to /tmp/piratic-spotlight-shots.
final class SpotlightProbeUITests: XCTestCase {
  private let dir = URL(fileURLWithPath: "/tmp/piratic-spotlight-shots", isDirectory: true)

  @MainActor func testSpotlightPreview() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["PIRATIC_SPOTLIGHT_PROBE"] == "1")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let app = XCUIApplication()
    app.launchArguments += ["-PIRATICSpotlightProbe", "YES",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    sleep(10)
    XCUIDevice.shared.press(.home)
    sleep(2)

    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let names = ["Pirotest Entity", "Pirotest Bigposter", "Pirotest Plain", "Pirotest Rich", "Pirotest Wide"]
    // A fresh simulator takes minutes before Spotlight shows an app's content.
    var found = false
    for attempt in 0..<40 {
      openSearch(springboard)
      let field = springboard.searchFields.firstMatch
      guard field.waitForExistence(timeout: 10) else {
        shot("no-field-\(attempt)")
        XCUIDevice.shared.press(.home)
        continue
      }
      field.typeText("Pirotest")
      sleep(4)
      if springboard.staticTexts["Pirotest Entity"].exists || springboard.staticTexts["Pirotest Plain"].exists {
        found = true
        break
      }
      if attempt % 5 == 0 { shot("waiting-\(attempt)") }
      XCUIDevice.shared.press(.home)
      sleep(15)
    }
    shot("results")
    XCTAssertTrue(found, "no Pirotest results in Spotlight")
    guard found else { return }

    for name in names {
      let label = springboard.staticTexts[name].firstMatch
      guard label.exists else { print("probe: \(name) not in results"); continue }
      if !label.isHittable { springboard.swipeUp() }
      label.press(forDuration: 1.2)
      sleep(3)
      shot("preview-\(name.replacingOccurrences(of: " ", with: "-"))")
      // Scroll the preview, in case it holds more below the fold.
      let start = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
      start.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
      sleep(1)
      shot("preview-\(name.replacingOccurrences(of: " ", with: "-"))-scrolled")
      // Dismiss the preview: tap above it.
      springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap()
      sleep(2)
      if !springboard.searchFields.firstMatch.exists {
        openSearch(springboard)
        springboard.searchFields.firstMatch.typeText("Pirotest")
        sleep(3)
      }
    }
    shot("end")
  }

  @MainActor private func openSearch(_ springboard: XCUIApplication) {
    let from = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
    from.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
    sleep(2)
  }

  @MainActor private func shot(_ name: String) {
    let data = XCUIScreen.main.screenshot().pngRepresentation
    try? data.write(to: dir.appending(path: "\(name).png"))
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
#endif
