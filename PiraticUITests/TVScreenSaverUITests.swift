#if os(tvOS)
//
//  TVScreenSaverUITests.swift
//  PiraticUITests
//
//  The screen saver (`TVScreenSaver`) over the guest's Home on real data, with its waits cut
//  short: it comes by itself and turns its titles; Menu, an arrow and Play/Pause give back the
//  same screen and the same focus; Select opens the title on screen and Menu then comes back;
//  a sheet and the Search and Settings tabs keep it away.
//

import XCTest

final class TVScreenSaverUITests: XCTestCase {
  private var app: XCUIApplication!
  private var remote: XCUIRemote { .shared }

  override func setUpWithError() throws {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments = ["-ui-testing", "-PIRATICNoWhatsNew", "YES", "-PIRATICMuted", "YES",
                           "-featureFlag.tvScreenSaver", "YES",
                           "-PIRATICScreenSaverDelay", "8", "-PIRATICScreenSaverSlide", "5",
                           "-featureFlag.homeHeroTrailer", "NO", "-featureFlag.heroAmbientTrailer", "NO",
                           "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
  }

  /// The wait before it, and then its first full-screen picture over a slow network: it never
  /// comes without one.
  private let arrival: TimeInterval = 90

  private var saver: XCUIElement {
    app.descendants(matching: .any).matching(identifier: "piratic.screensaver").firstMatch
  }

  private var focused: String {
    let item = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
    return item.exists ? "\(item.identifier)|\(item.label)" : ""
  }

  private func shoot(_ name: String) {
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  /// On a card of a shelf, a few steps in: where focus comes back to must be a place of its own.
  private func restOnACard() -> String {
    XCTAssertTrue(app.buttons["piratic.hero.play"].waitForExistence(timeout: 40), "no Home banner")
    // The shelves come after the banner: until then Down stays on the banner's buttons.
    for _ in 0..<40 where !isOnACard {
      remote.press(.down)
      Thread.sleep(forTimeInterval: 1)
    }
    for _ in 0..<2 {
      remote.press(.right)
      Thread.sleep(forTimeInterval: 1)
    }
    XCTAssertTrue(isOnACard, "not on a shelf's card: \(focused)")
    return focused
  }

  private var isOnACard: Bool {
    let place = focused
    return ["piratic.poster.", "piratic.card.", "piratic.rail.item."].contains { place.hasPrefix($0) }
  }

  func testComesTurnsAndGivesTheSamePlaceBack() {
    app.launch()
    let place = restOnACard()
    XCTAssertFalse(place.isEmpty, "nothing has focus on Home")
    shoot("0-home")
    for (name, button) in [("menu", XCUIRemote.Button.menu), ("left", .left), ("playPause", .playPause)] {
      XCTAssertTrue(saver.waitForExistence(timeout: arrival), "no screen saver before \(name)")
      Thread.sleep(forTimeInterval: 2)
      shoot("1-\(name)")
      if name == "menu" {
        let first = saver.label
        Thread.sleep(forTimeInterval: 8)
        XCTAssertNotEqual(saver.label, first, "the title did not turn")
        shoot("2-next")
      }
      remote.press(button)
      XCTAssertTrue(saver.waitForNonExistence(timeout: 4), "\(name) did not close it")
      XCTAssertEqual(app.state, .runningForeground, "\(name) left the app")
      XCTAssertEqual(focused, place, "focus moved after \(name)")
    }
    shoot("3-home-again")
  }

  func testSelectOpensTheTitle() {
    app.launch()
    let place = restOnACard()
    XCTAssertTrue(saver.waitForExistence(timeout: arrival), "no screen saver")
    Thread.sleep(forTimeInterval: 1.5)
    shoot("4-before-select")
    remote.press(.select)
    XCTAssertTrue(saver.waitForNonExistence(timeout: 4), "Select did not close it")
    Thread.sleep(forTimeInterval: 4)
    shoot("5-title-page")
    XCTAssertNotEqual(focused, place, "no page opened")
    XCTAssertFalse(focused.isEmpty, "nothing has focus on the title's page")
    remote.press(.menu)
    Thread.sleep(forTimeInterval: 2)
    shoot("6-back")
    XCTAssertEqual(focused, place, "Menu from the page did not come back to the card")
  }

  func testStaysAwayFromSearchAndSettings() {
    for tab in ["search", "settings"] {
      app.terminate()
      app.launchArguments += ["-PIRATICInitialTab", tab]
      app.launch()
      XCTAssertFalse(saver.waitForExistence(timeout: 20), "the screen saver came over \(tab)")
      shoot("7-\(tab)")
    }
  }

  /// A menu over a card keeps it away, and closing the menu starts the whole wait again.
  func testStaysAwayFromAMenu() {
    app.launch()
    let place = restOnACard()
    remote.press(.select, forDuration: 1.5)
    Thread.sleep(forTimeInterval: 1.5)
    XCTAssertNotEqual(focused, place, "the card's menu did not open")
    XCTAssertFalse(saver.waitForExistence(timeout: 14), "the screen saver came over a menu")
    shoot("8-menu")
    remote.press(.menu)
    XCTAssertFalse(saver.waitForExistence(timeout: 4), "it came right after the menu closed")
    XCTAssertTrue(saver.waitForExistence(timeout: arrival), "it never came after the menu closed")
  }
}
#endif
