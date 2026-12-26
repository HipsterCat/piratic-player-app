//
//  LibraryBookmarksZoomUITests.swift
//  PiraticUITests
//
//  iPhone: a poster in «Моё» › All Bookmarks opens its title page and Back returns to
//  the grid — the walk the zoom transition is recorded on (`xcrun simctl io recordVideo`
//  beside this test), so the page is seen growing from the tapped poster and shrinking
//  back into it. `-PIRATICLibraryFixture` signs in on a stand-in token and API.
//

import XCTest

#if os(iOS)
final class LibraryBookmarksZoomUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  /// Titles Кинопаб lacks are among the bookmarks, not in a place of their own: iPhone's
  /// «Моё», iPad's «Закладки».
  @MainActor func testTitlesKinopubLacksAreAmongTheBookmarks() {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICLibraryFixture", "YES",
                            "-PIRATICLibraryFixtureFolders", "1", "-PIRATICLibraryFixtureLocalBookmarks", "3",
                            "-PIRATICInitialTab", UIDevice.current.userInterfaceIdiom == .pad ? "bookmarks" : "library",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    let waiting = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Мстители'")).firstMatch
    XCTAssertTrue(waiting.waitForExistence(timeout: 20), "the device's bookmark is not in the grid")
    let listed = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Guardians' OR label CONTAINS 'Стражи'")).firstMatch
    XCTAssertTrue(listed.waitForExistence(timeout: 10), "Кинопаб's own titles are not after it")
    XCTAssertFalse(app.staticTexts["Не на Кинопабе"].exists)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "bookmarks"
    shot.lifetime = .keepAlways
    add(shot)
  }

  @MainActor func testBookmarkPosterOpensTitleAndBackReturns() {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICLibraryFixture", "YES",
                            "-PIRATICInitialTab", "library",
                            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()

    let heading = app.staticTexts["All Bookmarks"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 20), "no All Bookmarks on the Library page")
    let poster = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Guardians'")).firstMatch
    XCTAssertTrue(poster.waitForExistence(timeout: 10), "no poster in the bookmarks grid")
    sleep(2)
    poster.tap()

    XCTAssertTrue(heading.waitForNonExistence(timeout: 5), "the title page did not open")
    sleep(3)
    let back = app.navigationBars.buttons.element(boundBy: 0)
    if back.exists && back.isHittable {
      back.tap()
    } else {
      // The title page's bar may be hidden over the hero: the system edge swipe instead.
      let window = app.windows.firstMatch
      window.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5))
        .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
    }
    XCTAssertTrue(heading.waitForExistence(timeout: 5), "Back did not return to the grid")
    sleep(2)
  }
}
#endif
