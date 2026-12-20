//
//  SmokeUITests.swift
//  PiraticUITests
//
//  The quick check every push gets (Sasha, 2026-12-20: «тык тык тык, табы пролистал,
//  кнопки протыкал, все работает, ничего не падает на реальных данных»): the real app as a
//  guest on real data, no fixture, no session. Every tab, a scroll down and back, one
//  title page with its buttons. What it asserts is only that nothing died or hung —
//  layout and wording stay with the full UI suite (nightly, or `ci:ui-full` on a PR).
//
//  CI: `-only-testing:PiraticUITests/SmokeUITests` + `PlaybackHLSUITests` + unit tests.
//

import XCTest

final class SmokeUITests: XCTestCase {

  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
  }

  /// Still running, still in front: a crash, a hang the watchdog killed, or a jump out of
  /// the app all end here.
  private func assertAlive(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(app.state, .runningForeground, "the app is gone after: \(step)",
                   file: file, line: line)
  }

  private func settle(_ seconds: TimeInterval = 1.5) {
    Thread.sleep(forTimeInterval: seconds)
  }

#if os(iOS)
  func testTabsScrollAndATitlePage() throws {
    let tabs = app.tabBars.buttons
    XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 30), "no tab bar after launch")
    let count = tabs.count
    XCTAssertGreaterThan(count, 1)
    for index in 0..<count {
      let tab = tabs.element(boundBy: index)
      let name = tab.label
      tab.tap()
      settle()
      for _ in 0..<3 { app.swipeUp() }
      app.swipeDown()
      assertAlive("tab «\(name)», scrolled")
    }

    // Back to Home, the first card that opens a title page.
    tabs.element(boundBy: 0).tap()
    settle(3)
    let card = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'piratic.poster.' OR identifier BEGINSWITH 'piratic.card.'"))
      .firstMatch
    if card.waitForExistence(timeout: 20), card.isHittable {
      card.tap()
    } else {
      app.scrollViews.firstMatch.buttons.element(boundBy: 1).tap()
    }
    let play = app.buttons["piratic.hero.play"]
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the title page never painted its hero")
    assertAlive("title page opened")

    // Its buttons that stay on the page: «…» opens and closes, the bookmark toggles twice.
    let more = app.buttons["piratic.title.more"]
    if more.exists && more.isHittable {
      more.tap()
      settle()
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
      assertAlive("«…» menu")
    }
    let bookmark = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'piratic.bookmark'")).firstMatch
    if bookmark.exists && bookmark.isHittable {
      bookmark.tap(); settle()
      if bookmark.exists && bookmark.isHittable { bookmark.tap(); settle() }
      assertAlive("bookmark")
    }
    for _ in 0..<5 { app.swipeUp() }
    assertAlive("title page scrolled to the end")
    for _ in 0..<5 { app.swipeDown() }
    app.navigationBars.buttons.firstMatch.tap()
    settle()
    assertAlive("back from the title page")
  }
#endif

#if os(tvOS)
  func testTabsScrollAndATitlePage() throws {
    let remote = XCUIRemote.shared
    let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
    XCTAssertTrue(focused.waitForExistence(timeout: 30), "nothing took focus after launch")
    settle(3)
    // Every tab: across the tab bar, into the page and back up.
    for index in 0..<7 {
      for _ in 0..<4 { remote.press(.down); settle(0.6) }
      for _ in 0..<8 { remote.press(.up); settle(0.3) }
      assertAlive("tab \(index), scrolled")
      remote.press(.right)
      settle()
    }
    // Home again, then the first card down from the tab bar opens a title page.
    for _ in 0..<8 { remote.press(.left); settle(0.3) }
    settle(2)
    remote.press(.down); settle()
    remote.press(.down); settle()
    remote.press(.select)
    let play = app.buttons["piratic.hero.play"]
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the title page never painted its hero")
    assertAlive("title page opened")
    for _ in 0..<3 { remote.press(.right); settle(0.6) }
    for _ in 0..<5 { remote.press(.down); settle(0.8) }
    assertAlive("title page scrolled")
    remote.press(.menu); settle()
    assertAlive("back from the title page")
  }
#endif

#if os(macOS)
  func testLaunchesAndStays() throws {
    XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 30))
    settle(5)
    assertAlive("launch")
  }
#endif
}
