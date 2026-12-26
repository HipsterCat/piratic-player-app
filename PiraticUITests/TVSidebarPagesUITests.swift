//
//  TVSidebarPagesUITests.swift
//  PiraticUITests
//
//  Places with no hero under the Apple TV sidebar (Settings › Navigation): the first row
//  stands clear of the collapsed menu's button, the remote starts on the first card, the
//  filters are one Up away (Sasha, 2026-12-26: the catalogue's filters and a channel were
//  under the button, and the TV page had lost its own two). Fixtures, no session.
//

#if os(tvOS)
import XCTest

final class TVSidebarPagesUITests: XCTestCase {
  private var app: XCUIApplication!

  /// The collapsed menu's button ends here (measured on tvOS 27.3).
  private let menuBottom: CGFloat = 110

  override func setUpWithError() throws {
    continueAfterFailure = true
  }

  override func tearDownWithError() throws {
    app?.terminate()
  }

  func testCatalogueStandsClearOfTheMenuAndStartsOnItsFirstTitle() throws {
    for style in ["sidebar", "tabBar"] {
      launch(["-PIRATICLibraryFixture", "YES", "-PIRATICFixtureInTabs", "YES", "-PIRATICFixturePage", "catalog"],
             style: style)
      let page = app.collectionViews["piratic.page.catalog"]
      XCTAssertTrue(page.waitForExistence(timeout: 30), "\(style): no catalogue")
      try walk(page, style: style, name: "catalog", card: "piratic.poster.")
      app.terminate()
    }
  }

  func testCollectionsStandClearOfTheMenu() throws {
    launch(["-PIRATICLibraryFixture", "YES", "-PIRATICFixtureInTabs", "YES", "-PIRATICFixturePage", "collections"],
           style: "sidebar")
    let page = app.collectionViews["piratic.page.collections"]
    XCTAssertTrue(page.waitForExistence(timeout: 30), "no collections")
    try walk(page, style: "sidebar", name: "collections", card: "piratic.tile.", rows: 1)
  }

  func testChannelsStandClearOfTheMenuWithTheirButtons() throws {
    launch(["-PIRATICTVChannelsFixture", "<true/>", "-PIRATICInitialTab", "tv"], style: "sidebar")
    let page = app.collectionViews["piratic.page.tv"]
    XCTAssertTrue(page.waitForExistence(timeout: 30), "no channels")
    try walk(page, style: "sidebar", name: "tv", card: "piratic.tile.")

    enter(page)
    let sort = page.buttons["piratic.chip.piratic.tv.sort"], add = page.buttons["piratic.chip.piratic.tv.add"]
    XCTAssertTrue(sort.exists && add.exists, "the page's buttons are missing")
    for _ in 0..<4 where !sort.hasFocus { press(.up, 1); if add.hasFocus { press(.left, 1) } }
    XCTAssertTrue(sort.hasFocus, "Up never reached the order: \(focused)")
    press(.select, 1.5)
    shoot("sidebar-tv-sort-menu")
    // Another order: the remote stays on the button that asked for it.
    press(.down, 0.6)
    press(.select, 2)
    shoot("sidebar-tv-sorted")
    XCTAssertTrue(sort.hasFocus, "the order's menu gave the focus to \(focused)")
    press(.right, 1)
    XCTAssertTrue(add.hasFocus, "Right from the order: \(focused)")
    press(.select, 1.5)
    shoot("sidebar-tv-add-menu")
    press(.menu, 1.5)
    XCTAssertTrue(add.hasFocus, "Menu out of the kinds: \(focused)")
  }

  /// Entry, the row above, deep in the grid, a page over it, Menu.
  private func walk(_ page: XCUIElement, style: String, name: String, card: String, rows: Int = 4) throws {
    pause(3)
    shoot("\(style)-\(name)-0-open")
    // The menu open at launch closes by itself about 8 s in (focus log, tvOS 26.5), the focus
    // going to the page. A Select pressed at that moment would open the card it landed on.
    if style == "sidebar" {
      for _ in 0..<12 where focusedID(in: page) == nil { pause(1) }
    }
    enter(page)
    shoot("\(style)-\(name)-1-entered")
    let first = focusedID(in: page)
    XCTAssertTrue(first?.hasPrefix(card) == true, "\(style) \(name): entry focus on \(focused)")
    guard let first, first.hasPrefix(card) else { return }
    let firstCard = page.descendants(matching: .any)[first].firstMatch
    let chips = page.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "piratic.chip."))
    XCTAssertGreaterThan(chips.count, 0, "\(style) \(name): no filters")
    if style == "sidebar" {
      XCTAssertGreaterThanOrEqual(chips.firstMatch.frame.minY, menuBottom, "\(name): filters under the menu")
    }
    let firstInPage = page.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@", card)).firstMatch
    XCTAssertEqual(first, firstInPage.identifier, "\(style) \(name): entry focus is not the first card")
    XCTAssertGreaterThan(firstCard.frame.minY, chips.firstMatch.frame.maxY, "\(style) \(name)")

    press(.up, 1.2)
    shoot("\(style)-\(name)-2-filters")
    XCTAssertTrue(focusedID(in: page)?.hasPrefix("piratic.chip.") == true, "\(style) \(name): Up went to \(focused)")
    press(.down, 1.2)
    XCTAssertTrue(focusedID(in: page)?.hasPrefix(card) == true, "\(style) \(name): Down went to \(focused)")

    for _ in 1..<rows { press(.down, 1) }
    press(.right, 1)
    shoot("\(style)-\(name)-3-deep")
    let deep = focusedID(in: page)
    press(.select, 4)
    shoot("\(style)-\(name)-4-opened")
    XCTAssertNotEqual(focusedID(in: page), deep, "\(style) \(name): Select opened nothing")
    for _ in 0..<3 where focusedID(in: page) == nil { press(.menu, 3) }
    shoot("\(style)-\(name)-5-back")
    XCTAssertEqual(focusedID(in: page), deep, "\(style) \(name): back on \(focused)")

    if rows > 1 {
      press(.menu, 2)
      shoot("\(style)-\(name)-6-menu")
      XCTAssertEqual(focusedID(in: page), first, "\(style) \(name): Menu went to \(focused)")
      if style == "sidebar" {
        XCTAssertGreaterThanOrEqual(chips.firstMatch.frame.minY, menuBottom, "\(name): not back at its top")
      }
      // The same by hand.
      for _ in 0..<2 { press(.down, 1) }
      for _ in 0..<2 { press(.up, 1) }
      XCTAssertEqual(focusedID(in: page), first, "\(style) \(name): Up went to \(focused)")
      if style == "sidebar" {
        XCTAssertGreaterThanOrEqual(chips.firstMatch.frame.minY, menuBottom, "\(name): Up stopped short of its top")
      }
    }
    let left = focusedID(in: page)
    press(.menu, 2)
    shoot("\(style)-\(name)-7-menu-again")
    XCTAssertNil(focusedID(in: page), "\(style) \(name): the second Menu stayed on \(focused)")
    XCTAssertEqual(app.state, .runningForeground)
    if style == "sidebar" {
      enter(page)
      XCTAssertEqual(focusedID(in: page), left, "\(name): out of the menu to \(focused)")
    }
  }

  /// Out of the open sidebar or the top bar, into the page. Select, not Right: the system
  /// hands the page its focus and then moves it by the same Right (focus log, tvOS 26.5).
  private func enter(_ page: XCUIElement) {
    for _ in 0..<4 where focusedID(in: page) == nil {
      press(app.launchArguments.contains("sidebar") ? .select : .down, 1.5)
    }
  }

  private func launch(_ fixture: [String], style: String) {
    app = XCUIApplication()
    app.launchArguments = ["-ui-testing", "-UIFocusLoggingEnabled", "YES", "-PIRATICNoWhatsNew", "YES", "-PIRATICForceColorScheme", "dark",
                           "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU", "-selectedLanguage", "ru",
                           "-tvNavigationStyle", style, "-tvChannelSort", "standard"] + fixture
    app.launch()
  }

  private func focusedID(in page: XCUIElement) -> String? {
    let hit = page.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "piratic.")).firstMatch
    return hit.exists ? hit.identifier : nil
  }

  private var focused: String {
    app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).allElementsBoundByIndex
      .map { "«\($0.label)» \($0.identifier) \($0.frame)" }.joined(separator: " | ")
  }

  private func press(_ button: XCUIRemote.Button, _ seconds: TimeInterval) {
    XCUIRemote.shared.press(button)
    pause(seconds)
  }

  private func pause(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
  }

  private func shoot(_ name: String) {
    print("SIDEBAR-PAGE \(name) focus=\(focused)")
    let screen = XCUIScreen.main.screenshot()
    let shot = XCTAttachment(screenshot: screen)
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
    // The folder CI publishes.
    let dir = URL(fileURLWithPath: "/tmp/piratic-detail-shots", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? screen.pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
  }
}
#endif
