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
    let from = row(lower, app).coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
    let to = row(upper, app).coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.1))
    from.press(forDuration: 1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 1)
    sleep(1)
    shot("edit-after")
    XCTAssertLessThan(row(lower, app).frame.minY, row(upper, app).frame.minY, "the row did not move")

    app.terminate()
    app = launch()
    openSidebar(app)
    shot("relaunched")
    XCTAssertLessThan(row(lower, app).frame.minY, row(upper, app).frame.minY, "the order was lost")
  }

  @MainActor private func launch() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICLibraryFixture", "YES",
                            "-PIRATICFixtureInTabs", "YES", "-PIRATICNoWhatsNew", "YES",
                            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()
    return app
  }

  @MainActor private func openSidebar(_ app: XCUIApplication) {
    guard !row("Series", app).waitForExistence(timeout: 10) else { return }
    app.buttons["Toggle Sidebar"].firstMatch.tap()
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
