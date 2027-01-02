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

  /// «Моё»'s own list: under the sidebar its rows are lower and its first one stands clear of the
  /// menu's button; under the top bar it is the system's list as before (Sasha, 2026-12-27).
  func testLibraryListIsSmallerUnderTheSidebar() throws {
    var heights: [String: CGFloat] = [:]
    for style in ["tabBar", "sidebar"] {
      launch(["-PIRATICLibraryFixture", "YES", "-PIRATICFixtureInTabs", "YES"], style: style)
      let page = app.collectionViews["piratic.page.library"]
      XCTAssertTrue(page.waitForExistence(timeout: 30), "\(style): no Library")
      pause(3)
      let rows = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "piratic.library.section."))
      XCTAssertGreaterThan(rows.count, 2, "\(style): no list")
      shoot("\(style)-library-0-open")
      // The menu open at launch closes by itself (see `walk`).
      if style == "sidebar" {
        for _ in 0..<12 where focusedID(in: app) == nil { pause(1) }
      }
      for _ in 0..<4 where focusedID(in: app) == nil { press(style == "sidebar" ? .select : .down, 1.5) }
      if focusedID(in: app)?.hasPrefix("piratic.library.section.") != true { press(.right, 1.5) }
      shoot("\(style)-library-1-page")
      for _ in 0..<8 where focusedID(in: app)?.hasPrefix("piratic.library.section.") != true { press(.left, 1) }
      XCTAssertTrue(focusedID(in: app)?.hasPrefix("piratic.library.section.") == true, "\(style): focus on \(focused)")
      shoot("\(style)-library-2-list")
      press(.down, 1.5)
      shoot("\(style)-library-3-second")
      for row in rows.allElementsBoundByIndex { print("LIBRARY-ROW \(style) «\(row.label)» \(row.frame)") }
      for text in app.staticTexts.allElementsBoundByIndex.prefix(24) { print("LIBRARY-TEXT \(style) «\(text.label)» \(text.frame)") }
      for chip in page.buttons.allElementsBoundByIndex { print("LIBRARY-CHIP \(style) \(chip.identifier) \(chip.frame)") }
      let resting = rows.allElementsBoundByIndex.filter { !$0.hasFocus }
      heights[style] = resting.first?.frame.height
      let type = page.buttons["piratic.chip.type"]
      XCTAssertTrue(type.exists, "\(style): no Type button")
      XCTAssertEqual(rows.firstMatch.frame.midY, type.frame.midY, accuracy: 6, "\(style): the list is not level with the header")
      if style == "sidebar" {
        XCTAssertGreaterThanOrEqual(rows.firstMatch.frame.minY, menuBottom + 20, "the first row touches the menu")
      }
      app.terminate()
    }
    XCTAssertLessThan(try XCTUnwrap(heights["sidebar"]), try XCTUnwrap(heights["tabBar"]))
  }

  /// A page found by name tells what was searched behind its ⓘ; Menu closes only the card.
  func testTitleFindCardOpensAndCloses() throws {
    launch(["-PIRATICImagePickerFixture", "YES", "-PIRATICImagePickerSection", "ids"], style: "sidebar")
    // The IDs are a form, not one of the editor's grids: its own buttons say that it is there.
    let info = app.buttons.matching(identifier: "piratic.title-ids.find-info")
    XCTAssertTrue(info.firstMatch.waitForExistence(timeout: 30), "no finds")
    pause(3)
    press(.right, 1.5)
    for find in 0..<2 {
      let button = info.element(boundBy: find)
      for _ in 0..<8 where !button.hasFocus {
        press(.down, 0.8)
        // The row's first button: Down lands on whichever is under the one above.
        for _ in 0..<2 where !button.hasFocus && app.buttons.matching(NSPredicate(format: "hasFocus == YES")).count > 0 { press(.left, 0.6) }
      }
      shoot("title-find-tv-\(find)-row")
      XCTAssertTrue(button.hasFocus, "no way to the ⓘ of find \(find): \(focused)")
      press(.select, 3)
      shoot("title-find-tv-\(find)-card")
      let asked = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Запрос'")).firstMatch
      XCTAssertTrue(asked.exists, "the query is not named")
      press(.menu, 1.5)
      XCTAssertFalse(asked.exists, "Menu left the card open")
      XCTAssertTrue(button.exists, "Menu closed the editor")
      XCTAssertTrue(button.hasFocus, "Menu out of the card: \(focused)")
    }
  }

  /// The admin's title editor is a page of «Моё»'s parts in a cover: Menu goes from a grid to its
  /// top row, from there to the list, and only from the list out of the editor.
  func testTitleEditorMenuGoesBackToItsList() throws {
    launch(["-PIRATICImagePickerFixture", "YES", "-PIRATICImagePickerSection", "poster"], style: "sidebar")
    let page = app.collectionViews["piratic.page.title-editor"]
    XCTAssertTrue(page.waitForExistence(timeout: 30), "no editor")
    pause(3)
    let list = "piratic.library.section."
    func onList() -> Bool { focusedID(in: app)?.hasPrefix(list) == true }
    shoot("title-editor-1-open")
    XCTAssertTrue(onList(), "the editor opened on \(focused)")
    press(.right, 1.5)
    XCTAssertTrue(focusedID(in: page)?.hasPrefix("piratic.tile.") == true, "Right from the list: \(focused)")
    press(.menu, 1.5)
    XCTAssertTrue(page.exists, "Menu on a poster closed the editor")
    XCTAssertTrue(onList(), "Menu on a poster: \(focused)")
    press(.right, 1.5)
    press(.up, 1.5)
    XCTAssertTrue(focusedID(in: page)?.hasPrefix("piratic.chip.") == true, "Up from a poster: \(focused)")
    shoot("title-editor-2-buttons")
    press(.menu, 1.5)
    XCTAssertTrue(page.exists, "Menu on a button closed the editor")
    XCTAssertTrue(onList(), "Menu on a button: \(focused)")
    // A press asks before it changes anything.
    press(.right, 1.5)
    press(.down, 1.5)
    press(.right, 1)
    shoot("title-editor-2-grid")
    press(.select, 2)
    shoot("title-editor-2-question")
    XCTAssertTrue(app.alerts.firstMatch.exists, "no question after Select: \(focused)")
    press(.menu, 1.5)
    XCTAssertTrue(page.exists, "Menu on the question closed the editor")
    // The long press: what can be done to a picture.
    XCUIRemote.shared.press(.select, forDuration: 1.5)
    pause(2)
    shoot("title-editor-2-menu")
    press(.menu, 1.5)
    XCTAssertTrue(page.exists, "Menu on the long press's menu closed the editor")
    // «Make main» takes, and the page stays.
    press(.select, 2)
    press(.select, 0.4)
    shoot("title-editor-2-saving")
    pause(3)
    shoot("title-editor-2-made-main")
    XCTAssertFalse(app.alerts.firstMatch.exists, "the question stayed after Make Main")
    XCTAssertTrue(focusedID(in: page)?.hasPrefix("piratic.tile.") == true, "after Make Main: \(focused)")
    for _ in 0..<4 where !onList() { press(.menu, 1.5) }
    XCTAssertTrue(onList(), "after the question: \(focused)")
    for id in ["overview", "logo", "cover", "ids", "info"] {
      let order = ["info", "ids", "overview", "logo", "poster", "cover"]
      let wanted = order.firstIndex(of: id) ?? 0
      for _ in 0..<6 {
        guard let now = focusedID(in: app), now != list + id else { break }
        let at = order.firstIndex(of: String(now.dropFirst(list.count))) ?? 0
        press(at < wanted ? .down : .up, 1)
      }
      XCTAssertEqual(focusedID(in: app), list + id, "the list: \(focused)")
      press(.select, 1.5)
      press(.right, 1.5)
      shoot("title-editor-3-\(id)")
      if id == "ids" {
        // «Type» opens its choice.
        press(.select, 1.5)
        shoot("title-editor-3-ids-type")
        press(.menu, 1.5)
        XCTAssertTrue(app.cells[list + id].exists, "Menu on the choice closed the editor")
        XCTAssertFalse(onList(), "Menu on the choice went to the list")
      }
      if id == "info" {
        for _ in 0..<9 { press(.down, 0.6) }
        shoot("title-editor-3-info-texts")
      }
      if id == "overview" {
        for _ in 0..<3 { press(.down, 1.2) }
        shoot("title-editor-3-overview-end")
        for _ in 0..<3 { press(.up, 1) }
      }
      XCTAssertFalse(onList(), "\(id): Right stayed on the list")
      press(.menu, 1.5)
      XCTAssertEqual(focusedID(in: app), list + id, "\(id): Menu went to \(focused)")
    }
    press(.menu, 2)
    XCTAssertFalse(app.cells[list + "ids"].exists, "Menu on the list left the editor open")
  }

  /// «Select» over the editor's pictures: presses mark them, and the language is for all of them.
  func testTitleEditorMarksSeveralPictures() throws {
    launch(["-PIRATICImagePickerFixture", "YES", "-PIRATICImagePickerSection", "poster"], style: "sidebar")
    let page = app.collectionViews["piratic.page.title-editor"]
    XCTAssertTrue(page.waitForExistence(timeout: 30), "no editor")
    pause(3)
    press(.right, 1.5)
    press(.up, 1.5)
    let select = "piratic.chip.title-editor.select"
    for _ in 0..<4 where focusedID(in: page) != select { press(.left, 1) }
    XCTAssertEqual(focusedID(in: page), select, focused)
    shoot("title-editor-4-filters")
    press(.select, 1.5)
    XCTAssertEqual(focusedID(in: page), select, "after Select: \(focused)")
    // Past the title's own places, into what the sources have.
    press(.down, 1.5)
    press(.down, 1.5)
    press(.select, 1)
    press(.right, 1)
    press(.select, 1)
    shoot("title-editor-4-marked")
    XCTAssertFalse(app.alerts.firstMatch.exists, "a marked picture asked to be the main one")
    XCUIRemote.shared.press(.select, forDuration: 1.5)
    pause(2)
    shoot("title-editor-4-menu")
    press(.menu, 1.5)
    press(.up, 1.2)
    press(.up, 1.5)
    let language = "piratic.chip.title-editor.apply"
    for _ in 0..<4 where focusedID(in: page) != select { press(.left, 1) }
    XCTAssertTrue(page.buttons[select].label.contains("(2)"), page.buttons[select].label)
    press(.right, 1)
    XCTAssertEqual(focusedID(in: page), language, focused)
    press(.select, 1.5)
    shoot("title-editor-4-languages")
    press(.select, 4)
    shoot("title-editor-4-saved")
    XCTAssertFalse(page.buttons[language].exists, "the selection stayed after the save")
    XCTAssertTrue(focusedID(in: app) != nil, "focus was lost: \(focused)")
  }

  /// Home, Series and Movies stand as far from the screen's sides under the sidebar as under
  /// the top bar: once 80 pt, not twice (Sasha, 2026-12-27). A guest on real data.
  func testHomeSeriesAndMoviesKeepOneSideMargin() throws {
    for place in ["home", "series", "movies"] {
      var measured: [String: (words: CGFloat, card: CGRect)] = [:]
      for style in ["tabBar", "sidebar"] {
        launch(["-PIRATICInitialTab", place,
                "-featureFlag.homeHeroTrailer", "NO", "-featureFlag.heroAmbientTrailer", "NO"], style: style)
        let page = app.collectionViews["piratic.page.\(place)"]
        XCTAssertTrue(page.waitForExistence(timeout: 60), "\(style): no \(place)")
        let play = page.buttons["piratic.hero.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 90), "\(style) \(place): no banner")
        // The menu open at launch closes by itself about 8 s in.
        pause(12)
        shoot("sides-\(place)-\(style)-1-banner")
        let words = play.frame.minX
        let poster = page.descendants(matching: .any)
          .matching(NSPredicate(format: "identifier BEGINSWITH %@", "piratic.poster."))
        for _ in 0..<8 where !focusedIsPoster(in: page) { press(.down, 1.2) }
        XCTAssertTrue(focusedIsPoster(in: page), "\(style) \(place): Down never reached a poster: \(focused)")
        // The row's first card; at rest once the remote is on the row under it.
        for _ in 0..<6 where (focusedFrame(in: page)?.minX ?? 0) > 300 { press(.left, 0.8) }
        shoot("sides-\(place)-\(style)-2-rows")
        let card = try XCTUnwrap(poster.allElementsBoundByIndex.map { $0.frame }
          .filter { $0.minX >= 0 && $0.width > 100 }.min { $0.minX < $1.minX }, "\(style) \(place): no card")
        print("SIDEBAR-SIDES \(place) \(style) words=\(words) card=\(card)")
        measured[style] = (words, card)
        app.terminate()
      }
      guard let bar = measured["tabBar"], let sidebar = measured["sidebar"] else { continue }
      XCTAssertEqual(sidebar.words, bar.words, accuracy: 2, "\(place): the banner's words")
      XCTAssertEqual(sidebar.card.midX, bar.card.midX, accuracy: 2, "\(place): the first card")
      XCTAssertEqual(sidebar.card.width, bar.card.width, accuracy: 2, "\(place): the cards' width")
    }
  }

  private func focusedFrame(in page: XCUIElement) -> CGRect? {
    let hit = page.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
    return hit.exists ? hit.frame : nil
  }

  private func focusedIsPoster(in page: XCUIElement) -> Bool {
    focusedID(in: page)?.hasPrefix("piratic.poster.") == true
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
