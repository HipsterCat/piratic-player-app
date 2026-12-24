//
//  CardMenuBookmarkUITests.swift
//  PiraticUITests
//
//  iPad: a card held in «Закладки» offers «Убрать» at once, and one press takes it out
//  (Sasha, 2026-12-24: it offered «Сохранить»). `-PIRATICLibraryFixture` signs in on a
//  stand-in token and API. The open menu's screenshot is kept: the peek beside it must show
//  its last line, the scores.
//

import XCTest

#if os(iOS)
final class CardMenuBookmarkUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  @MainActor func testACardInBookmarksIsRemovedInOnePress() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the shelves of «Закладки» are the iPad's")
    XCUIDevice.shared.orientation = .landscapeLeft
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICLibraryFixture", "YES",
                            "-PIRATICInitialTab", "bookmarks",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()

    let poster = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Стражи'")).firstMatch
    XCTAssertTrue(poster.waitForExistence(timeout: 20), "no poster on the bookmarks page")
    sleep(2)
    poster.press(forDuration: 1.2)
    let remove = app.buttons["Убрать"].firstMatch
    XCTAssertTrue(remove.waitForExistence(timeout: 5), "the menu does not know the title is bookmarked")
    XCTAssertFalse(app.buttons["Сохранить"].exists)
    sleep(2)
    keep("menu")
    remove.tap()
    XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
    sleep(1)
    keep("removed")
  }

  @MainActor private func keep(_ name: String) {
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }
}
#endif
