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

private extension XCTestCase {
  /// To the result, and to the folder CI publishes on `refs/ci-shots`.
  @MainActor func shootBookmarks(_ app: XCUIApplication, _ name: String) throws {
    let screenshot = app.screenshot()
    let shot = XCTAttachment(screenshot: screenshot)
    shot.name = "bookmarks-\(name)"
    shot.lifetime = .keepAlways
    add(shot)
    let dir = URL(fileURLWithPath: "/tmp/piratic-detail-shots", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try screenshot.pngRepresentation.write(to: dir.appendingPathComponent("bookmarks-\(name).png"))
  }
}

#if os(iOS)
final class LibraryBookmarksZoomUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  /// Titles Кинопаб lacks are among the bookmarks, not in a place of their own: iPhone's
  /// «Моё», iPad's «Закладки».
  @MainActor func testTitlesKinopubLacksAreAmongTheBookmarks() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES", "-PIRATICLibraryFixture", "YES",
                            "-PIRATICLibraryFixtureFolders", "1", "-PIRATICLibraryFixtureLocalBookmarks", "3",
                            "-PIRATICInitialTab", UIDevice.current.userInterfaceIdiom == .pad ? "bookmarks" : "library",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    let waiting = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Мстители'")).firstMatch
    XCTAssertTrue(waiting.waitForExistence(timeout: 20), "the device's bookmark is not in the grid")
    let listed = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Guardians' OR label CONTAINS 'Стражи'")).firstMatch
    XCTAssertTrue(listed.waitForExistence(timeout: 10), "Кинопаб's own titles are not with it")
    // By date: the folder's newest title was added today, the device's yesterday.
    XCTAssertTrue(listed.frame.minY < waiting.frame.minY
                  || (listed.frame.minY == waiting.frame.minY && listed.frame.minX < waiting.frame.minX),
                  "the device's bookmark stands above a newer one")
    XCTAssertFalse(app.staticTexts["Не на Кинопабе"].exists)
    Thread.sleep(forTimeInterval: 3)
    try shootBookmarks(app, "ios")
  }

  @MainActor func testBookmarkPosterOpensTitleAndBackReturns() {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES", "-PIRATICLibraryFixture", "YES",
                            "-PIRATICInitialTab", "library",
                            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()

    let heading = app.staticTexts["All Bookmarks"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 20), "no All Bookmarks on the Library page")
    let poster = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Guardians'")).firstMatch
    XCTAssertTrue(poster.waitForExistence(timeout: 10), "no poster in the bookmarks grid")
    app.swipeUp(velocity: .slow)
    // Send a touch to the artwork itself, which is the zoom source.
    poster.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()

    XCTAssertTrue(app.buttons["piratic.hero.play"].waitForExistence(timeout: 10), "the title page did not open")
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

#if os(tvOS)
/// Apple TV: the same bookmarks in «Моё», in the folder's own row of the list on the left.
/// Same names as iOS, so one `-only-testing` runs both.
final class LibraryBookmarksZoomUITests: XCTestCase {
  @MainActor func testTitlesKinopubLacksAreAmongTheBookmarks() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICLibraryFixture", "YES", "-PIRATICForceColorScheme", "dark",
                            "-PIRATICLibraryFixtureFolders", "1", "-PIRATICLibraryFixtureLocalBookmarks", "3",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    XCTAssertTrue(app.collectionViews["piratic.page.library"].waitForExistence(timeout: 30))
    Thread.sleep(forTimeInterval: 2)
    let rows = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'piratic.library.section.' AND hasFocus == true"))
    let folder = app.descendants(matching: .any)["piratic.library.section.folder:9906001"].firstMatch
    XCTAssertTrue(folder.waitForExistence(timeout: 10), "no row for the folder")
    for _ in 0..<5 where !rows.firstMatch.exists { press(.left) }
    for _ in 0..<8 where !folder.hasFocus { press(.down) }
    XCTAssertTrue(folder.hasFocus, "never reached the folder's row")

    let waiting = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Мстители'")).firstMatch
    XCTAssertTrue(waiting.waitForExistence(timeout: 20), "the device's bookmark is not in the grid")
    XCTAssertFalse(app.staticTexts["Не на Кинопабе"].exists)
    Thread.sleep(forTimeInterval: 3)
    try shootBookmarks(app, "tv")
    press(.right)
    try shootBookmarks(app, "tv-focused")
  }

  @MainActor private func press(_ button: XCUIRemote.Button) {
    XCUIRemote.shared.press(button)
    Thread.sleep(forTimeInterval: 1.2)
  }
}
#endif
