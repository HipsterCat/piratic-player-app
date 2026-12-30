//
//  CardPreviewTapUITests.swift
//  PiraticUITests
//
//  iPhone and iPad: a tap on the enlarged preview over a card's menu opens the card, as in the
//  Apple TV app (Sasha, 2026-12-30); a tap beside it only closes the menu.
//  `ContextMenuPreviewTap` stands on a private class of SwiftUI's: this is what tells when a
//  new system no longer has it. `-PIRATICLibraryFixture` signs in on a stand-in token and API.
//

import XCTest

#if os(iOS)
final class CardPreviewTapUITests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES",
                            "-featureFlag.homeHeroTrailer", "NO", "-featureFlag.heroAmbientTrailer", "NO",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
  }

  /// The first menu after launch, then the same card again after Back.
  @MainActor func testPreviewTapOpensTheTitleAndATapBesideItDoesNot() {
    app.launchArguments += ["-PIRATICLibraryFixture", "YES", "-PIRATICInitialTab",
                            UIDevice.current.userInterfaceIdiom == .pad ? "bookmarks" : "library"]
    app.launch()
    let poster = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Стражи'")).firstMatch
    XCTAssertTrue(poster.waitForExistence(timeout: 20), "no poster among the bookmarks")
    sleep(2)
    let play = app.buttons["piratic.hero.play"]
    for round in 1...2 {
      _ = openMenu(of: poster, row: "Перейти к деталям")
      preview.tap()
      XCTAssertTrue(play.waitForExistence(timeout: 10), "round \(round): the preview opened nothing")
      sleep(1)
      app.navigationBars.buttons["BackButton"].tap()
      XCTAssertTrue(play.waitForNonExistence(timeout: 10), "round \(round): Back never left the title")
      sleep(1)
      XCTAssertTrue(poster.isHittable, "round \(round): the card did not come back")
    }

    let row = openMenu(of: poster, row: "Перейти к деталям")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.97)).tap()
    XCTAssertTrue(row.waitForNonExistence(timeout: 5), "the menu stayed open")
    XCTAssertFalse(play.waitForExistence(timeout: 2), "a tap beside the preview opened the title")

    openMenu(of: poster, row: "Перейти к деталям").tap()
    XCTAssertTrue(play.waitForExistence(timeout: 10), "the menu's own row opened nothing")
  }

  @MainActor private func openMenu(of card: XCUIElement, row label: String) -> XCUIElement {
    let row = app.buttons[label].firstMatch
    card.press(forDuration: 1.2)
    // A loaded machine can lose the long press itself.
    if !row.waitForExistence(timeout: 5) { card.press(forDuration: 2) }
    XCTAssertTrue(row.waitForExistence(timeout: 10), "the card's menu did not open")
    sleep(1)
    return row
  }

  /// UIKit's own name for it; the preview's texts report frames off screen.
  @MainActor private var preview: XCUIElement { app.otherElements["Просмотреть"].firstMatch }
}
#endif
