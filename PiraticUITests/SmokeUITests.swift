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
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
                            // No muted trailers behind the banner and the title hero. On the
                            // CI runner (no GPU: video decoded in software, the audio HAL
                            // logging «skipping cycle due to overload») a playing trailer kept
                            // the main thread from ever idling after the first scroll of Home,
                            // and every query waited 60 s for it (iOS 26.5, 2026-12-20).
                            // Playback has its own test: PlaybackHLSUITests.
                            "-featureFlag.homeHeroTrailer", "NO",
                            "-featureFlag.heroAmbientTrailer", "NO"]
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
  func testCardShots() throws {
    for (name, scheme, blurred) in [("light", "light", "<false/>"), ("dark", "dark", "<false/>"), ("dark-blurred", "dark", "<true/>")] {
      let app = XCUIApplication()
      app.launchArguments = ["-ui-testing", "-PIRATICNoWhatsNew", "YES", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
                             "-featureFlag.homeHeroTrailer", "NO", "-featureFlag.heroAmbientTrailer", "NO",
                             "-PIRATICOpenTMDB", "tv/153312:2022:Tulsa King",
                             "-PIRATICForceColorScheme", scheme, "-titlePage.blurredBackdrop", blurred]
      app.launch()
      Thread.sleep(forTimeInterval: 45)
      let dir = URL(fileURLWithPath: "/tmp/piratic-card-shots")
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
      for i in 0..<14 {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.8))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.25))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .default, thenHoldForDuration: 0.3)
        Thread.sleep(forTimeInterval: 3)
        try XCUIScreen.main.screenshot().pngRepresentation
          .write(to: dir.appendingPathComponent(String(format: "%@-%@-%02d.png", device, name, i)))
      }
      app.terminate()
    }
  }
#endif

#if os(iOS)
  func testTabsScrollAndATitlePage() throws {
    app.launch()
    let tabs = app.tabBars.buttons
    XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 30), "no tab bar after launch")
    let count = tabs.count
    XCTAssertGreaterThan(count, 1)
    for index in 0..<count {
      tabs.element(boundBy: index).tap()
      settle()
      for _ in 0..<2 { app.swipeUp() }
      app.swipeDown()
      assertAlive("tab \(index), scrolled")
    }

    // Home by its name: on iOS 26 the bar is folded after Search, and its first button is
    // the tab open before it («Моё»), which unfolds the bar.
    let home = tabs["Главная"]
    if !home.waitForExistence(timeout: 3) { tabs.element(boundBy: 0).tap() }
    XCTAssertTrue(home.waitForExistence(timeout: 10), "no Home in the tab bar")
    home.tap()
    let card = try XCTUnwrap(firstCard(), "Home never painted a card")
    card.tap()
    // Home's banner has a Play too, so «the title page is up» is its Play *and* the
    // system's Back (UIKit's own identifier); the tab bar stays on both.
    let back = app.navigationBars.buttons["BackButton"]
    let play = app.buttons["piratic.hero.play"]
    XCTAssertTrue(back.waitForExistence(timeout: 30), "the card opened nothing")
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the title page never painted its hero")
    settle()
    assertAlive("title page opened")

    // Its buttons that stay on the page: «…» opens and closes, the bookmark toggles twice.
    // «…» is the bar's last button on a guest's page and on a kino.pub one.
    let barButtons = app.navigationBars.buttons
    XCTAssertGreaterThan(barButtons.count, 1, "no «…» on the title page")
    let more = barButtons.element(boundBy: barButtons.count - 1)
    more.tap()
    settle()
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.95)).tap()
    settle()
    assertAlive("«…» menu")
    // A circle beside Play, or, on a title not out yet, the big button itself in Play's
    // place (`MediaActionContext.bookmarkLeads`): Home's first card is whichever film
    // leads today, and on 2026-12-23 it was one opening the next day.
    let bookmark = app.buttons.matching(NSPredicate(
      format: "identifier == %@ OR (identifier == %@ AND label IN %@)",
      "piratic.hero.bookmark", "piratic.hero.play", ["Добавить в закладки", "В закладках"]
    )).firstMatch
    XCTAssertTrue(bookmark.waitForExistence(timeout: 10), "no bookmark on the title page")
    for _ in 0..<2 { bookmark.tap(); settle() }
    assertAlive("bookmark")

    for _ in 0..<4 { app.swipeUp() }
    assertAlive("title page scrolled down")
    back.tap()
    XCTAssertTrue(back.waitForNonExistence(timeout: 10), "Back never left the title page")
    settle()
    assertAlive("back from the title page")
  }

  /// The Search tab tapped again puts the cursor in the field; over an open title the first
  /// tap only goes back to the results (Sasha, 2026-12-25).
  func testSearchTabTappedAgainOpensTheKeyboard() throws {
    app.launch()
    XCTAssertTrue(searchTab.waitForExistence(timeout: 30), "no Search in the tab bar")
    searchTab.tap()
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10), "no search field")
    settle()
    XCTAssertFalse(hasKeyboardFocus(field), "one tap only opens Search")
    attachShot("search opened")

    tapSearchAgain(field)
    XCTAssertTrue(waitForKeyboardFocus(field), "the second tap left the field alone")
    settle()
    attachShot("search tapped again")

    // The keyboard's own Search key puts it away; the tab brings it back.
    field.typeText("Матрица")
    settle(4)
    submitSearch(field)
    app.swipeUp()
    settle()
    XCTAssertFalse(hasKeyboardFocus(field), "the keyboard stayed over the results")
    attachShot("results scrolled")
    tapSearchAgain(field)
    XCTAssertTrue(waitForKeyboardFocus(field), "no focus over scrolled results")
    settle()
    attachShot("results, tapped again")

    submitSearch(field)
    settle()
    let card = try XCTUnwrap(firstCard(), "no results to open")
    card.tap()
    let back = app.navigationBars.buttons["BackButton"]
    XCTAssertTrue(back.waitForExistence(timeout: 30), "the card opened nothing")
    settle()
    attachShot("title over the results")
    searchTab.tap()
    XCTAssertTrue(field.waitForExistence(timeout: 10), "the tab never left the title page")
    settle()
    XCTAssertFalse(hasKeyboardFocus(field), "going back to the results is not a call for the keyboard")
    attachShot("back from the title")
    tapSearchAgain(field)
    XCTAssertTrue(waitForKeyboardFocus(field), "no focus after coming back from a title")
    assertAlive("Search tapped again")
  }

  /// The iPad's bar at the top is no `tabBars` element; its tab is told from the keyboard's
  /// Search key by the symbol, which the iPhone's tab does not always carry.
  private var searchTab: XCUIElement {
    UIDevice.current.userInterfaceIdiom == .phone
      ? app.tabBars.buttons["Поиск"].firstMatch
      : app.buttons.matching(NSPredicate(
          format: "identifier == 'magnifyingglass' AND label == 'Поиск'")).firstMatch
  }

  /// A second tap where the Search tab was. The system may have put the field itself there:
  /// the iPhone's bottom bar on iOS 26 once Search is open, the iPad's top bar while a search
  /// is on. The iPhone's tab stays on iOS 27, so there it has to be the tab.
  private func tapSearchAgain(_ field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    if #available(iOS 27, *), UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertTrue(searchTab.exists, "the Search tab is gone", file: file, line: line)
    }
    (searchTab.exists ? searchTab : field).tap()
  }

  /// The on-screen Search key, not `typeText("\n")`: that is a hardware keyboard to the
  /// simulator, and when it leaves just after Return, UIKit shows the on-screen keyboard over
  /// the tabs with no field in focus (`detachHardwareKeyboard`, iOS 27.3, 2026-12-25).
  private func submitSearch(_ field: XCUIElement) {
    let key = app.keyboards.buttons["Return"].firstMatch
    if key.exists { key.tap() } else { field.typeText("\n") }
  }

  private func hasKeyboardFocus(_ element: XCUIElement) -> Bool {
    element.value(forKey: "hasKeyboardFocus") as? Bool ?? false
  }

  private func waitForKeyboardFocus(_ element: XCUIElement) -> Bool {
    for _ in 0..<10 {
      if hasKeyboardFocus(element) { return true }
      settle(0.5)
    }
    return false
  }

  private func attachShot(_ name: String) {
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  /// A poster on Home: a button of a poster's size on screen, whatever it is called.
  private func firstCard() -> XCUIElement? {
    let bar = app.tabBars.firstMatch
    let bottom = bar.exists ? bar.frame.minY : app.frame.maxY // the iPad's bar is at the top
    for _ in 0..<15 {
      settle(1)
      let buttons = app.scrollViews.buttons.allElementsBoundByIndex.prefix(30)
      if let card = buttons.first(where: {
        let frame = $0.frame
        return frame.height > 120 && frame.width > 80 && frame.width < 300
          && frame.midY > 120 && frame.midY < bottom && frame.minX >= 0 && $0.isHittable
      }) { return card }
      app.swipeUp(velocity: .slow)
    }
    return nil
  }
#endif

#if os(tvOS)
  private var remote: XCUIRemote { XCUIRemote.shared }

  /// A tab, not a page's own button in the bar (`TVTabBarAccessory`: «piratic.tv.sort»).
  private var focusedTab: XCUIElement {
    app.tabBars.buttons.matching(NSPredicate(
      format: "hasFocus == true AND NOT (identifier BEGINSWITH %@)", "piratic.")).firstMatch
  }

  private func press(_ button: XCUIRemote.Button, _ pause: TimeInterval = 0.5) {
    remote.press(button)
    settle(pause)
  }

  /// Up until the tab bar has focus: a page that keeps it is a dead end.
  private func climbToTabBar(_ step: String) {
    // Up from the ТВ grid's first channel lands on the order button left of the tabs;
    // Right goes from there to the page's own tab.
    let sort = app.buttons["piratic.tv.sort"]
    for _ in 0..<12 where !focusedTab.exists {
      press(sort.exists && sort.hasFocus ? .right : .up)
    }
    XCTAssertTrue(focusedTab.exists, "Up never reached the tab bar: \(step)")
  }

  func testTabsScrollAndATitlePage() throws {
    app.launch()
    let tabs = app.tabBars.buttons
    XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 30), "no tab bar after launch")
    settle(2)
    climbToTabBar("launch")
    // The app opens on Home; every tab from the left end, into the page and back up.
    let home = focusedTab.label
    let count = tabs.count
    for _ in 0..<count { press(.left, 0.3) }
    for index in 0..<count {
      settle()
      for _ in 0..<3 { press(.down) }
      assertAlive("tab \(index), scrolled")
      climbToTabBar("tab \(index)")
      if index < count - 1 { press(.right) }
    }

    // Home again: banner, then the first card under it.
    for _ in 0..<count where focusedTab.label != home { press(.left) }
    settle(2)
    press(.down, 1)
    press(.down, 1)
    press(.select, 2)
    // Home's banner has a Play too: the title page is the Play with no tab bar over it.
    let play = app.buttons["piratic.hero.play"]
    XCTAssertTrue(app.tabBars.firstMatch.waitForNonExistence(timeout: 15), "the card opened nothing")
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the title page never painted its hero")
    settle()
    assertAlive("title page opened")
    for _ in 0..<3 { press(.right) }
    for _ in 0..<5 { press(.down) }
    assertAlive("title page scrolled")
    // From deep in the page the first Menu goes to its top, the next one leaves.
    for _ in 0..<3 where !app.tabBars.firstMatch.exists { press(.menu, 1.5) }
    XCTAssertTrue(app.tabBars.firstMatch.exists, "Menu never left the title page")
    assertAlive("back from the title page")
  }

  /// Rows come by themselves while Down is pressed, on Home and on a page of shelves: no
  /// button under them, and what comes in moves neither the focus nor the page (Sasha,
  /// 2026-12-26).
  func testShelvesGoOnWithoutAButton() throws {
    app.launch()
    XCTAssertTrue(app.tabBars.buttons.firstMatch.waitForExistence(timeout: 30), "no tab bar after launch")
    settle(4)
    try walkDown("Home", rows: 30)
    app.terminate()

    app.launch()
    XCTAssertTrue(app.tabBars.buttons.firstMatch.waitForExistence(timeout: 30), "no tab bar after launch")
    settle(2)
    climbToTabBar("second launch")
    for _ in 0..<app.tabBars.buttons.count { press(.left, 0.3) }
    for _ in 0..<app.tabBars.buttons.count where focusedTab.label != "Сериалы" { press(.right, 0.6) }
    XCTAssertEqual(focusedTab.label, "Сериалы")
    settle(4)
    // Past its own twenty shelves, into the feed.
    try walkDown("Series", rows: 35)
  }

  private func walkDown(_ page: String, rows: Int) throws {
    let focused = app.collectionViews.descendants(matching: .any)
      .matching(NSPredicate(format: "hasFocus == true")).firstMatch
    var last = ""
    for row in 0..<rows {
      press(.down, 0.7)
      XCTAssertTrue(focused.waitForExistence(timeout: 5), "\(page): focus left the page at row \(row)")
      // The remote got to the last row before the next ones did: they come without a press.
      for _ in 0..<10 where focused.identifier == last { press(.down, 1.5) }
      XCTAssertNotEqual(focused.identifier, last, "\(page): Down stopped at row \(row)")
      last = focused.identifier
      XCTAssertFalse(app.descendants(matching: .any)
        .matching(NSPredicate(format: "label CONTAINS %@", "Показать ещё")).firstMatch.exists, "\(page): a button for more rows")
      guard row % 5 == 4 else { continue }
      settle()
      let place = focused.frame.minY
      settle(4)
      XCTAssertEqual(focused.identifier, last, "\(page): focus moved by itself at row \(row)")
      XCTAssertEqual(focused.frame.minY, place, accuracy: 2, "\(page): the page moved under the focus at row \(row)")
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = "walk-\(page)-\(row)"
      shot.lifetime = .keepAlways
      add(shot)
    }
    assertAlive("\(page), \(rows) rows down")
  }

  /// The ТВ tab with channels and a guide, left and entered again and again. A guest's ТВ
  /// is an empty page, so this one test runs on the channels fixture. Its guide answers a
  /// second after each visit and moves the LIVE badges between the tiles on screen, which
  /// is what crashed TestFlight 186 and 187 on every switch to the tab (2026-12-20).
  func testTVTabWithAGuideSurvivesSwitching() throws {
    app.launchArguments += ["-PIRATICTVChannelsFixture", "<true/>"]
    app.launch()
    let page = app.collectionViews["piratic.page.tv"]
    XCTAssertTrue(page.waitForExistence(timeout: 30), "the TV page never appeared")
    // The first channel is live in the first guide.
    settle(2.5)
    assertAlive("the first guide")
    for _ in 0..<3 where focusedTab.exists { press(.down, 1) }
    let live = page.cells.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@",
                                               "Live Broadcast", "Прямой эфир")).firstMatch
    XCTAssertTrue(live.waitForExistence(timeout: 5), "no live badge: the guide never reached the tiles")
    climbToTabBar("TV")
    for visit in 1...4 {
      press(.left, 1)
      XCTAssertFalse(page.exists && page.isHittable, "Left never left the TV tab")
      press(.right, 2.5)
      assertAlive("TV tab, visit \(visit)")
      XCTAssertTrue(page.waitForExistence(timeout: 5), "the TV page did not come back")
      if visit.isMultiple(of: 2) {
        for _ in 0..<2 { press(.down) }
        press(.right)
        assertAlive("TV grid, visit \(visit)")
        climbToTabBar("TV grid, visit \(visit)")
      }
    }
  }
#endif

#if os(macOS)
  func testLaunchesAndStays() throws {
    app.launch()
    XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 30))
    settle(5)
    assertAlive("launch")
  }
#endif
}
