//
//  PadSidebarOrderUITests.swift
//  PiraticUITests
//
//  iPad: a catalogue row dragged in the sidebar's Edit keeps its new place after a
//  relaunch. `-PIRATICLibraryFixture` signs in on a stand-in token and API.
//

import XCTest

#if os(iOS)
final class PadSidebarOrderUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the sidebar is iPad's")
  }

  @MainActor func testDraggedCatalogueRowKeepsItsPlace() {
    var app = launch()
    openSidebar(app)
    XCTAssertTrue(row("Series", app).exists, "no Series row in the sidebar")
    app.buttons["Edit"].firstMatch.tap()
    shot("edit-before")

    let moviesFirst = row("Movies", app).frame.minY < row("Series", app).frame.minY
    let (upper, lower) = moviesFirst ? ("Movies", "Series") : ("Series", "Movies")
    let handle = app.buttons["Reorder \(lower)"].firstMatch
    XCTAssertTrue(handle.waitForExistence(timeout: 5), "no reorder handle on \(lower)")
    let from = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let to = app.buttons["Reorder \(upper)"].firstMatch
      .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
    from.press(forDuration: 1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 1)
    sleep(1)
    shot("edit-after")
    XCTAssertLessThan(row(lower, app).frame.minY, row(upper, app).frame.minY, "the row did not move")
    // The system hands the new layout over when Edit is closed, not on the drop.
    app.buttons["Done"].firstMatch.tap()
    sleep(1)
    shot("done")

    app.terminate()
    app = launch()
    openSidebar(app)
    shot("relaunched")
    XCTAssertLessThan(row(lower, app).frame.minY, row(upper, app).frame.minY, "the order was lost")
  }

  /// The compact bar's order, as Settings saves it, is the sidebar's when it comes back.
  @MainActor func testTabOrderFromSettingsReachesTheSidebar() {
    for order in [["movies", "catalog", "series"], ["series", "movies", "catalog"]] {
      let app = launch(["-orderedBrowseTabIDs",
                        "(home,watching,library,\(order.joined(separator: ",")),collections)"])
      openSidebar(app)
      sleep(1)
      shot("settings-\(order[0])-first")
      let titles = ["series": "Series", "movies": "Movies", "catalog": "All Titles"]
      let tops = order.map { row(titles[$0]!, app).frame.minY }
      XCTAssertEqual(tops, tops.sorted(), "the sidebar ignored \(order)")
      XCTAssertEqual(Set(tops).count, tops.count)
      app.terminate()
    }
  }

  @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICLibraryFixture", "YES",
                            "-PIRATICFixtureInTabs", "YES", "-PIRATICNoWhatsNew", "YES",
                            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
    app.launch()
    return app
  }

  @MainActor private func openSidebar(_ app: XCUIApplication) {
    guard !row("Series", app).waitForExistence(timeout: 10) else { return }
    app.buttons["ToggleSideBar"].firstMatch.tap()
    _ = row("Series", app).waitForExistence(timeout: 5)
  }

  @MainActor private func row(_ title: String, _ app: XCUIApplication) -> XCUIElement {
    app.cells.containing(NSPredicate(format: "label == %@", title)).firstMatch
  }

  @MainActor private func shot(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
#endif
