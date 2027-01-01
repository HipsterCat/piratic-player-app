#if os(tvOS)
//
//  TVPageGeometryUITests.swift
//  PiraticUITests
//
//  The complaint behind `TVPage`: switching to Movies / Series painted the posters
//  once at a guessed size and again at the real one, so the row visibly grew. This
//  test switches tabs with the remote, reads the first poster's frame the moment it
//  exists and again after the page has settled, and requires the two to agree — and
//  to be the HIG 6-column width (260 at 1920). Local-only: needs the dev session.
//
//  Screenshots land in /tmp/piratic-page-shots/.
//

import XCTest

final class TVPageGeometryUITests: XCTestCase {

  override func setUpWithError() throws {
    continueAfterFailure = false
    // The Library and shelf walks use stand-in data — no session. Everything else in
    // this class paints live pages and skips on CI without ~/.kinopub-dev-session.json.
    if name.contains("testFocusEntry") || name.contains("testShelfTitles") || name.contains("testLibrarySidebarSelection")
      || name.contains("testLibraryHistory") || name.contains("testCardPlay") || name.contains("testHistoryCards") { return }
    guard FileManager.default.fileExists(atPath: UITestDevSession.filePath) else {
      throw XCTSkip("no ~/.kinopub-dev-session.json — local page geometry only")
    }
  }

  func testFocusEntryAutomatic() {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICDetailFixture", "film", "-PIRATICFixtureInTabs", "YES", "-UIFocusLoggingEnabled", "YES"]
    app.launch()
    checkPlayFocus(app)
  }

  func testFocusEntryByLink() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICDetailFixture", "film", "-PIRATICFixtureInTabs", "YES",
                            "-PIRATICHomeShelves", "YES", "-UIFocusLoggingEnabled", "YES"]
    app.open(try XCTUnwrap(URL(string: "piratic://title/9900006")))
    checkPlayFocus(app)
  }

  private func checkPlayFocus(_ app: XCUIApplication) {
    let play = app.buttons["piratic.hero.play"]
    XCTAssertTrue(play.waitForExistence(timeout: 8))
    let focused = app.buttons.matching(NSPredicate(format: "identifier == %@ AND hasFocus == true", "piratic.hero.play")).firstMatch
    XCTAssertTrue(focused.waitForExistence(timeout: 3), focusDescription(app))
  }

  func testShelfTitlesEdges() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICLibraryFixture", "YES", "-PIRATICHomeShelves", "YES"]
    app.launch()
    XCTAssertTrue(app.collectionViews["piratic.page.home"].waitForExistence(timeout: 20))
    press(.down)
    // Six full columns, two more off screen. Track a stationary neighbour
    // while focus crosses each edge, then verify scrolling still works.
    let neighbour = app.cells["piratic.poster.312"]
    for _ in 0..<3 where focusedPoster(in: app)?.identifier != "piratic.poster.308" { press(.left) }
    XCTAssertEqual(focusedPoster(in: app)?.identifier, "piratic.poster.308")
    let start = neighbour.frame.minX
    press(.right, 5)
    XCTAssertEqual(focusedPoster(in: app)?.identifier, "piratic.poster.313")
    XCTAssertEqual(neighbour.frame.minX, start, accuracy: 1)
    press(.right, 2)
    XCTAssertEqual(focusedPoster(in: app)?.identifier, "piratic.poster.315")
    XCTAssertLessThan(neighbour.frame.minX, start)
    press(.left, 4)
    let end = neighbour.frame.minX
    press(.left)
    XCTAssertEqual(focusedPoster(in: app)?.identifier, "piratic.poster.310")
    XCTAssertEqual(neighbour.frame.minX, end, accuracy: 1)
  }

  func testShelfTitlesReturn() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark", "-PIRATICDetailFixture", "film",
                            "-PIRATICHomeShelves", "YES", "-PIRATICFixtureInTabs", "YES", "-UIFocusLoggingEnabled", "YES"]
    app.launch()
    let home = app.collectionViews["piratic.page.home"]
    XCTAssertTrue(home.waitForExistence(timeout: 20))
    press(.down, 2)
    press(.right, 3)
    let id = try XCTUnwrap(focusedPoster(in: app)?.identifier)
    press(.select, wait: 2)
    XCTAssertFalse(home.exists)
    press(.menu, wait: 1.4)
    XCTAssertEqual(focusedPoster(in: app)?.identifier, id)
    press(.up)
    let title = app.descendants(matching: .any)["piratic.rowTitle.shelf-1"]
    XCTAssertTrue(title.hasFocus)
    press(.select, wait: 2)
    XCTAssertFalse(home.exists)
    press(.menu, wait: 1.4)
    XCTAssertTrue(title.hasFocus)
    press(.down)
    XCTAssertEqual(focusedPoster(in: app)?.identifier, id)
  }

  func testFocusEntryFromCatalogTab() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICDetailFixture", "film", "-PIRATICHomeShelves", "YES",
                            "-PIRATICFixtureInTabs", "YES", "-UIFocusLoggingEnabled", "YES"]
    app.launch()
    press(.right)
    XCTAssertTrue(app.collectionViews["piratic.page.catalog"].waitForExistence(timeout: 10))
    press(.down)
    XCTAssertNotNil(focusedPoster(in: app))
    press(.up)
    XCTAssertTrue(app.descendants(matching: .any)["piratic.chip.sort"].hasFocus)
  }

  func testFocusEntryAfterLibrarySwitch() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICLibraryFixture", "YES", "-PIRATICFixtureInTabs", "YES",
                            "-UIFocusLoggingEnabled", "YES"]
    app.launch()
    XCTAssertTrue(app.collectionViews["piratic.page.library"].waitForExistence(timeout: 20))
    press(.down)
    XCTAssertNotNil(focusedPoster(in: app))
    press(.left)
    let subscriptions = app.descendants(matching: .any)["piratic.library.section.watchlist"]
    for _ in 0..<6 where !subscriptions.hasFocus { press(.up) }
    XCTAssertTrue(subscriptions.hasFocus)
    press(.down)
    press(.up)
    XCTAssertTrue(subscriptions.hasFocus)
    press(.up)
    press(.down)
    XCTAssertNotNil(focusedPoster(in: app), focusDescription(app))
  }

  func testShelfTitles() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark", "-PIRATICLibraryFixture", "YES",
                            "-PIRATICHomeShelves", "YES", "-UIFocusLoggingEnabled", "YES"]
    app.launch()
    XCTAssertTrue(app.collectionViews["piratic.page.home"].waitForExistence(timeout: 15))
    let remote = XCUIRemote.shared
    let steps: [XCUIRemote.Button] = [.right, .right, .left, .left, .down, .right, .left, .down,
                                       .right, .right, .left, .left, .down, .right, .right, .left]
    var positions: [CGFloat] = []
    for index in 0...steps.count {
      if index > 0 { remote.press(steps[index - 1]) }
      Thread.sleep(forTimeInterval: 0.85)
      let title = index < 5 ? "Продолжить" : index < 8 ? "Новинки"
        : index < 13 ? "Недавно добавленные" : "Недавно обновлённые"
      positions.append(app.staticTexts[title].firstMatch.frame.minY)
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = "shelf-\(index)"
      shot.lifetime = .keepAlways
      add(shot)
    }
    XCTAssertLessThan(positions[0], positions[1])
    XCTAssertEqual(positions[0], positions[4], accuracy: 1)
    XCTAssertLessThan(positions[5], positions[6])
    for first in [8, 13] {
      XCTAssertEqual(positions[first], positions[first + 1], accuracy: 1)
      XCTAssertLessThan(positions[first + 1], positions[first + 2])
      XCTAssertEqual(positions[first], positions[first + 3], accuracy: 1)
    }
  }

  /// The focused still has one Play, on any cover, and quick presses leave none behind. The
  /// look itself (glass, the bar's empty part) is for the eye: card-play-*.png.
  func testCardPlayOnHardCovers() throws {
    try walkCardPlay(scheme: "dark")
    try walkCardPlay(scheme: "light")
  }

  private func walkCardPlay(scheme: String, extra: [String] = [], environment: [String: String] = [:],
                            tag: String = "") throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", scheme, "-PIRATICLibraryFixture", "YES",
                            "-PIRATICHomeShelves", "YES", "-PIRATICFixturePlainCovers", "YES"] + extra
    app.launchEnvironment.merge(environment) { $1 }
    app.launch()
    XCTAssertTrue(app.collectionViews["piratic.page.home"].waitForExistence(timeout: 30))
    let play = app.descendants(matching: .any).matching(identifier: "piratic.rail.playGlyph")
    XCTAssertTrue(play.firstMatch.waitForExistence(timeout: 10), "no Play on the focused card")
    for (index, cover) in ["black", "white", "grey", "busy", "gradient"].enumerated() {
      if index > 0 { XCUIRemote.shared.press(.right) }
      Thread.sleep(forTimeInterval: 1.5)
      XCTAssertEqual(play.count, 1, "\(cover) cover")
      try shootCardPlay("\(tag)\(scheme)-\(cover)")
    }
    for step in 0..<18 { XCUIRemote.shared.press(step / 3 % 2 == 0 ? .left : .right) }
    Thread.sleep(forTimeInterval: 1.5)
    XCTAssertEqual(play.count, 1, "after quick presses")
    try shootCardPlay("\(tag)\(scheme)-quick")
    app.terminate()
  }

  /// «История»: an episode reads the same before, under and after focus.
  func testHistoryCardsKeepTheirWords() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark", "-PIRATICLibraryFixture", "YES",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    let page = app.collectionViews["piratic.page.library"]
    XCTAssertTrue(page.waitForExistence(timeout: 30))
    Thread.sleep(forTimeInterval: 2)
    for _ in 0..<6 where !sidebarRowHasFocus(in: app) { press(.left, wait: 0.6) }
    let row = app.descendants(matching: .any)["piratic.library.section.history"]
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    for _ in 0..<20 where !row.hasFocus { press(.down, wait: 0.5) }
    for _ in 0..<20 where !row.hasFocus { press(.up, wait: 0.5) }
    XCTAssertTrue(row.hasFocus, focusDescription(app))
    Thread.sleep(forTimeInterval: 2)
    try shootCardPlay("history-rest")
    press(.right, wait: 1.5)
    let focused = page.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
    XCTAssertTrue(focused.exists, focusDescription(app))
    XCTAssertTrue(focused.label.hasPrefix("1 сезон, "), focused.label)
    try shootCardPlay("history-focus")
    press(.right, wait: 1.5)
    press(.down, wait: 1.5)
    try shootCardPlay("history-after")
  }

  /// Into the folder whose shots CI publishes.
  private func shootCardPlay(_ name: String) throws {
    let dir = URL(fileURLWithPath: "/tmp/piratic-detail-shots", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("card-play-\(name).png"))
  }

  func testMoviesTabPaintsPostersAtFinalSizeOnFirstFrame() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark"]
    if let session = UITestDevSession.json {
      app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    app.launch()
    XCTAssertEqual(app.state, .runningForeground)

    // Watch Now first, so the Movies switch is a real tab switch with a warm app.
    XCTAssertTrue(app.collectionViews["piratic.page.home"].waitForExistence(timeout: 90),
                  "Watch Now page never appeared")
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 60),
                  "Watch Now never showed a poster")

    // Focus starts on the Watch Now pill; Right lands on Movies and selects it.
    XCUIRemote.shared.press(.right)

    let moviesPage = app.collectionViews["piratic.page.movies"]
    XCTAssertTrue(moviesPage.waitForExistence(timeout: 30), "Movies page never appeared")
    let poster = firstPoster(in: app, page: "movies")
    XCTAssertTrue(poster.waitForExistence(timeout: 60), "Movies never showed a poster")

    let first = poster.frame
    try shoot(app, name: "movies-first-frame")
    Thread.sleep(forTimeInterval: 2.5)
    let settled = poster.frame
    try shoot(app, name: "movies-settled")

    XCTAssertEqual(first.width, settled.width, accuracy: 1,
                   "poster width changed after first paint: \(first) → \(settled)")
    XCTAssertEqual(first.origin.x, settled.origin.x, accuracy: 1,
                   "poster x moved after first paint: \(first) → \(settled)")
    // The cell is the lockup's focus envelope (unfocused art inset by its own
    // `focusSizeIncrease`), so its edges are not the art's — but its centre is. HIG
    // 6-column at 1920 with the 44 pt gutter: art (1760 − 5·44)/6 = 256 wide from 80.
    XCTAssertEqual(settled.midX, 80 + 256 / 2, accuracy: 2,
                   "first poster is not centred on the HIG 6-column slot: \(settled)")
    XCTAssertGreaterThanOrEqual(settled.width, 256, "envelope narrower than the HIG art width")
    XCTAssertLessThanOrEqual(settled.width, 260 * 1.15, "envelope far wider than the art plus focus growth")
  }

  /// Select on a poster pushes the detail page; Menu pops it. Focus has to come back to
  /// the poster it left from — not to the tab bar, where the next Menu quits the app.
  func testFocusReturnsToThePosterAfterDetail() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark"]
    if let session = UITestDevSession.json {
      app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    app.launch()
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))

    for _ in 0..<6 where focusedPoster(in: app) == nil {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 0.6)
    }
    guard let poster = focusedPoster(in: app) else {
      try shoot(app, name: "pop-focus-never-focused")
      return XCTFail("never focused a poster")
    }
    let posterID = poster.identifier
    try shoot(app, name: "pop-focus-before-select")

    XCUIRemote.shared.press(.select)
    Thread.sleep(forTimeInterval: 0.8)
    try shoot(app, name: "pop-focus-detail-0.8s")
    Thread.sleep(forTimeInterval: 3.2)
    try shoot(app, name: "pop-focus-detail")

    XCUIRemote.shared.press(.menu)
    Thread.sleep(forTimeInterval: 1)
    try shoot(app, name: "pop-focus-after-menu-1s")
    Thread.sleep(forTimeInterval: 2)
    try shoot(app, name: "pop-focus-after-menu")

    let back = focusedPoster(in: app)
    XCTAssertNotNil(back, "after Menu nothing in the page is focused — focus went to the tab bar?\n\(focusDescription(app))")
    XCTAssertEqual(back?.identifier, posterID, "focus came back to a different poster")
  }

  /// Three rows down: the observed collection has scrolled past the bar's own
  /// threshold, so the bar should be hidden; Up from the first row brings it back.
  /// Screenshots only — the bar's visibility is judged by eye until a stable
  /// accessibility signal for "hidden" is found.
  func testTabBarHidesOnScrollDown() throws {
    let app = launchSignedIn()
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))
    for _ in 0..<3 {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 0.7)
    }
    try shoot(app, name: "tabbar-three-down")
    for _ in 0..<3 {
      XCUIRemote.shared.press(.up)
      Thread.sleep(forTimeInterval: 0.7)
    }
    try shoot(app, name: "tabbar-back-up")
  }

  /// Flicking Movies ↔ Series with a focused row behind each switch used to leave every
  /// poster of that row lifted at once (the system's unfocus animation never ran).
  /// A lifted lockup reports a bigger accessibility frame, so count them.
  func testRapidTabSwitchingStrandsNoPosters() throws {
    let app = launchSignedIn()
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))
    XCUIRemote.shared.press(.right)
    XCTAssertTrue(firstPoster(in: app, page: "movies").waitForExistence(timeout: 60))
    // Into the page, so the row has a remembered focus, then back to the bar.
    XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.6)
    XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.6)
    XCUIRemote.shared.press(.up); Thread.sleep(forTimeInterval: 0.6)
    for _ in 0..<4 {
      XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.15)
      XCUIRemote.shared.press(.left); Thread.sleep(forTimeInterval: 0.15)
    }
    Thread.sleep(forTimeInterval: 2.5)
    try shoot(app, name: "rapid-switch-settled")

    let posters = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "piratic.poster.")
    )
    let widths = (0..<min(posters.count, 14)).map { posters.element(boundBy: $0).frame.width }
    let lifted = widths.filter { $0 > 260 * 1.15 }
    XCTAssertLessThanOrEqual(lifted.count, 1, "stranded lifted posters: \(widths)")
  }

  /// Every section template in one walk: Down through the gallery, a shot per step.
  /// No session needed — the gallery is the app root under `-PIRATICTemplatesGallery`.
  func testTemplatesGalleryWalk() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICTemplatesGallery", "-PIRATICForceColorScheme", "dark"]
    app.launch()
    Thread.sleep(forTimeInterval: 4)
    try shoot(app, name: "gallery-0")
    for step in 1...9 {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 0.9)
      try shoot(app, name: "gallery-\(step)")
    }
    XCUIRemote.shared.press(.right)
    Thread.sleep(forTimeInterval: 0.9)
    try shoot(app, name: "gallery-right")
  }

  /// Down from the Search tab while the tab bar still holds focus must enter the
  /// search chrome (field / keyboard), not stay on the magnifying-glass tab. Shots
  /// only — XCUI does not expose focus inside `UISearchContainerViewController`.
  func testSearchTabDownFromTabBar() throws {
    let app = launchSignedIn()
    XCTAssertTrue(app.collectionViews["piratic.page.home"].waitForExistence(timeout: 90),
                  "Watch Now never appeared")
    XCUIRemote.shared.press(.left)
    Thread.sleep(forTimeInterval: 3)
    try shoot(app, name: "tabbar-search-focused")
    XCUIRemote.shared.press(.down)
    Thread.sleep(forTimeInterval: 1.2)
    try shoot(app, name: "tabbar-down-into-search")
    XCUIRemote.shared.press(.down)
    Thread.sleep(forTimeInterval: 1)
    try shoot(app, name: "tabbar-down-into-search-2")
  }

  /// Search (the tab left of Watch Now) and Library (three right): shots of each
  /// landing, then one step into the content.
  func testSearchAndLibraryShots() throws {
    let app = launchSignedIn()
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))

    XCUIRemote.shared.press(.left)
    Thread.sleep(forTimeInterval: 4)
    try shoot(app, name: "search-landing")
    XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 1)
    try shoot(app, name: "search-keyboard")
    for _ in 0..<4 { XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.8) }
    try shoot(app, name: "search-results")
    for _ in 0..<8 { XCUIRemote.shared.press(.up); Thread.sleep(forTimeInterval: 0.3) }

    for _ in 0..<4 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.6) }
    Thread.sleep(forTimeInterval: 4)
    try shoot(app, name: "library-landing")
    XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.8)
    XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 1.2)
    try shoot(app, name: "library-grid")
  }

  /// Search end to end on whatever the device holds: type a query the Home rows are
  /// likely to contain, shoot the suggestion row and the results, move to the scope
  /// bar, then scroll into the results (the keyboard should scroll away).
  func testSearchTypingScopeAndScroll() throws {
    // The inline tvOS keyboard takes no `typeText`; the field starts filled instead.
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark", "-PIRATICSearchQuery", "ма"]
    if let session = UITestDevSession.json {
      app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    app.launch()
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))
    XCUIRemote.shared.press(.left)
    Thread.sleep(forTimeInterval: 3.5)
    try shoot(app, name: "search2-typed")
    XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 1)
    try shoot(app, name: "search2-down1")
    XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 1)
    try shoot(app, name: "search2-down2")
    XCUIRemote.shared.press(.up); Thread.sleep(forTimeInterval: 1)
    XCUIRemote.shared.press(.up); Thread.sleep(forTimeInterval: 1)
    try shoot(app, name: "search2-up")
    XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.6)
    try shoot(app, name: "search2-right")
    XCUIRemote.shared.press(.select); Thread.sleep(forTimeInterval: 1.5)
    try shoot(app, name: "search2-scope-movies")
    for _ in 0..<2 { XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.8) }
    try shoot(app, name: "search2-scrolled")
  }

  /// The search round trip the focus engine has to allow: tab bar → keyboard →
  /// results → back up to the keyboard → back up to the tab bar. Runs with `-UIFocusLoggingEnabled YES`
  /// (Apple, "Debugging focus issues in your app") so the console carries the focus
  /// engine's own account of every move; stream it with
  /// `log stream --predicate 'process == "Piratic"'` while the test runs.
  func testSearchFocusRoundTrip() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark",
                            "-PIRATICSearchQuery", "ма", "-UIFocusLoggingEnabled", "YES"]
    if let session = UITestDevSession.json {
      app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    app.launch()
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))
    XCUIRemote.shared.press(.left)
    Thread.sleep(forTimeInterval: 3)

    func hop(_ button: XCUIRemote.Button, _ name: String) throws {
      XCUIRemote.shared.press(button)
      Thread.sleep(forTimeInterval: 1)
      try shoot(app, name: "focus-\(name)")
    }

    // XCUI reports no focused element inside the presented search controller, so the
    // walk is fixed and the verdict is read from the focus log ("Moving focus from … to
    // …" per hop): tab bar → keyboard → suggestions → scope → sort → top results →
    // Movies, then back up.
    for step in 0..<6 { try hop(.down, "1-down-\(step)") }
    for step in 0..<7 { try hop(.up, "2-up-\(step)") }
  }

  /// Deep into the cards, back up to the keyboard, then Down: focus must go to what is
  /// under the keyboard (suggestions, then the filter row), not jump back to the card it
  /// left. Read from the focus log — the last "Moving focus" lines of the run.
  func testSearchFocusDownAfterReturning() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark",
                            "-PIRATICSearchQuery", "ма", "-UIFocusLoggingEnabled", "YES"]
    if let session = UITestDevSession.json {
      app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    app.launch()
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))
    XCUIRemote.shared.press(.left)
    Thread.sleep(forTimeInterval: 3)
    for _ in 0..<4 { XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.7) }
    for _ in 0..<4 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.5) }
    try shoot(app, name: "return-0-deep")
    // First card row → filter row → suggestions → keyboard.
    for _ in 0..<3 { XCUIRemote.shared.press(.up); Thread.sleep(forTimeInterval: 0.7) }
    try shoot(app, name: "return-1-keyboard")
    for step in 2...4 {
      XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.8)
      try shoot(app, name: "return-\(step)-down")
    }
  }

  /// Down through the whole results page with the containers painted: a shot per
  /// step, to see where cells appear and vanish at the top and bottom edges.
  func testSearchScrollEdges() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark",
                            "-PIRATICSearchQuery", "ма"]
    if let session = UITestDevSession.json {
      app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    app.launch()
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))
    XCUIRemote.shared.press(.left)
    Thread.sleep(forTimeInterval: 3)
    for step in 0..<7 {
      XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.35)
      try shoot(app, name: "edge-down-\(step)")
    }
    for step in 0..<7 {
      XCUIRemote.shared.press(.up); Thread.sleep(forTimeInterval: 0.35)
      try shoot(app, name: "edge-up-\(step)")
    }
  }

  /// The same page at a large Dynamic Type size: captions, card text and the rows'
  /// heights have to grow together, with the gaps kept.
  func testSearchLargeText() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark", "-PIRATICSearchQuery", "ма",
                            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"]
    if let session = UITestDevSession.json {
      app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    app.launch()
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))
    XCUIRemote.shared.press(.left)
    Thread.sleep(forTimeInterval: 3)
    for _ in 0..<3 { XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.6) }
    try shoot(app, name: "large-0-cards")
    for _ in 0..<3 { XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.6) }
    try shoot(app, name: "large-1-posters")
  }

  /// The two queries from the 2026-09-26 report: "Тарантино" (two matches — a row, not
  /// a column) and "rob" (people: initials, and a person card under focus).
  func testSearchQueryShots() throws {
    for (tag, query) in [("tarantino", "Тарантино"), ("rob", "rob")] {
      let app = XCUIApplication()
      app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark", "-PIRATICSearchQuery", query]
      if let session = UITestDevSession.json {
        app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
      }
      app.launch()
      XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))
      XCUIRemote.shared.press(.left)
      Thread.sleep(forTimeInterval: 4)
      // The Russian keyboard is two rows deep: keyboard ×2, suggestions, filters, cards.
      for _ in 0..<5 { XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.6) }
      try shoot(app, name: "query-\(tag)-0")
      XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.8)
      try shoot(app, name: "query-\(tag)-1")
      app.terminate()
    }
  }

  private func launchSearch(_ extra: [String]) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "light"] + extra
    if let session = UITestDevSession.json {
      app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    app.launch()
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))
    return app
  }

  private func press(_ button: XCUIRemote.Button, _ times: Int = 1, wait: TimeInterval = 0.7) {
    for _ in 0..<times { XCUIRemote.shared.press(button); Thread.sleep(forTimeInterval: wait) }
  }

  /// The browse row: Sort, Filters (round icon until set, then what is set), then
  /// Тип, Жанр, Рейтинг, Год, Страна with the ones in play first; a horizontal rail.
  func testSearchFilterRow() throws {
    let app = launchSearch([])
    press(.left, wait: 3)
    press(.down, 4); press(.left, 8, wait: 0.4)                    // Sort
    try shoot(app, name: "row-0")
    press(.right, 2); press(.select, wait: 1.2)                    // Тип
    press(.down); press(.select, wait: 1); press(.down); press(.select, wait: 1)
    try shoot(app, name: "row-1-type-menu")
    press(.menu, wait: 3)
    press(.right); press(.select, wait: 1.2)                       // Жанр
    press(.down); press(.select, wait: 1); press(.menu, wait: 3)
    try shoot(app, name: "row-2-genre")
    press(.left, 8, wait: 0.4); press(.right)                      // Filters
    press(.select, wait: 1.2); press(.select, wait: 1.2)           // ▸ Качество
    try shoot(app, name: "row-3-quality")
    press(.down); press(.select, wait: 3)                          // Только 4K
    try shoot(app, name: "row-4-4k")
    press(.right, 3); press(.select, wait: 1.2); press(.select, wait: 1.2)  // Рейтинг ▸ Кинопоиск
    try shoot(app, name: "row-5-rating-menu")
    press(.down, 5, wait: 0.35); press(.select, wait: 3)           // от 5
    try shoot(app, name: "row-6-rating")
    press(.right, 6, wait: 0.5)
    try shoot(app, name: "row-7-end")
  }

  /// A query from the 3rd letter: [where to look ▾] [Тип ▾]; the first two letters
  /// narrow what is loaded, by word start.
  func testSearchQueryMode() throws {
    var app = launchSearch(["-PIRATICSearchQuery", "таба"])
    press(.left, wait: 4)
    try shoot(app, name: "query-0")
    press(.down, 4); press(.left, 6, wait: 0.4); press(.right); press(.select, wait: 1.2)
    try shoot(app, name: "query-1-scope-menu")
    press(.down, 2); press(.select, wait: 4)                       // В именах актёров
    try shoot(app, name: "query-2-actors")
    app.terminate()
    app = launchSearch(["-PIRATICSearchQuery", "та"])
    press(.left, wait: 4)
    try shoot(app, name: "query-3-letters")
    app.terminate()
  }

  /// Two letters over a filtered listing (Аниме): the listing's matches only, and the
  /// device's other matches apart, under "Другие результаты".
  func testSearchLettersKeepFilters() throws {
    let app = launchSearch(["-PIRATICSearchQuery", "та"])
    press(.left, wait: 3)
    try shoot(app, name: "letters-0-all")
    press(.down, 4); press(.left, 8, wait: 0.4)
    press(.right, 2); press(.select, wait: 1.2)                    // Тип
    press(.down, 7, wait: 0.35); press(.select, wait: 1)           // Аниме (under Все + 5 types + divider)
    try shoot(app, name: "letters-1-type-menu")
    press(.menu, wait: 5)
    try shoot(app, name: "letters-2-anime")
    for step in 3...5 {
      press(.down, wait: 1.2)
      try shoot(app, name: "letters-\(step)")
    }
    app.terminate()
  }

  /// The filter row's picks survive a relaunch; the query does not.
  func testSearchFiltersPersist() throws {
    var app = launchSearch([])
    press(.left, wait: 3)
    press(.down, 4); press(.left, 8, wait: 0.4)
    press(.right, 2); press(.select, wait: 1.2)                    // Тип ▸ Фильмы
    press(.down); press(.select, wait: 1); press(.menu, wait: 3)
    press(.left); press(.select, wait: 1.2); press(.select, wait: 1.2)  // Filters ▸ Качество
    press(.down); press(.select, wait: 3)                          // Только 4K
    try shoot(app, name: "persist-0")
    app.terminate()
    app = launchSearch(["-PIRATICKeepSearchFilter"])
    press(.left, wait: 4)
    try shoot(app, name: "persist-1-relaunched")
    app.terminate()
  }

  /// Library: the section list and the grid side by side — the grid starts past the
  /// list, never under it; posters carry their titles with the captioned row gap.
  func testLibraryLayout() throws {
    for scheme in ["dark", "light"] {
      let app = XCUIApplication()
      app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", scheme]
      if let session = UITestDevSession.json {
        app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
      }
      app.launch()
      XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))
      press(.right, 3, wait: 0.6)                                  // Библиотека
      Thread.sleep(forTimeInterval: 5)
      try shoot(app, name: "lib-\(scheme)-0")
      press(.down, wait: 1.2)
      try shoot(app, name: "lib-\(scheme)-1-focus")
      press(.left, 2, wait: 0.8)                                   // into the list
      press(.down, 6, wait: 0.5); press(.select, wait: 5)          // a bookmark folder
      try shoot(app, name: "lib-\(scheme)-2-folder")
      press(.right, wait: 1.2)
      try shoot(app, name: "lib-\(scheme)-3-grid")
      press(.down, 2, wait: 1.2)
      try shoot(app, name: "lib-\(scheme)-4-scrolled")
      app.terminate()
    }
  }

  /// Library sidebar on the stand-in API (`-PIRATICLibraryFixture`): no session, no
  /// tab bar (the fixture is the Library itself). Focus over a row switches the grid;
  /// Right into the grid and Left returns to that same selected row.
  func testLibrarySidebarSelection() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark",
                            "-PIRATICLibraryFixture", "YES"]
    app.launch()
    XCTAssertTrue(app.collectionViews["piratic.page.library"].waitForExistence(timeout: 30))
    Thread.sleep(forTimeInterval: 2)
    try shoot(app, name: "lib-sidebar-0-launch")

    let following = app.descendants(matching: .any)["piratic.library.section.watchlist"]
    XCTAssertTrue(following.waitForExistence(timeout: 10), "Following row never appeared")
    // The grid often takes first focus (TVPage claims it). Left lands in the list.
    // Stay on Following: Continue / History are empty on this fixture, and Right
    // from an empty pane has nowhere to go.
    for _ in 0..<6 where !following.hasFocus {
      press(.left, wait: 0.5)
      if sidebarRowHasFocus(in: app), !following.hasFocus {
        press(.up, wait: 0.5)
      }
    }
    try shoot(app, name: "lib-sidebar-1-list")
    XCTAssertTrue(following.hasFocus, "focus never reached Following: \(focusDescription(app))")

    press(.right, wait: 1.2)
    try shoot(app, name: "lib-sidebar-2-grid")
    XCTAssertFalse(sidebarRowHasFocus(in: app),
                   "Right did not leave the sidebar: \(focusDescription(app))")
    XCTAssertTrue(app.collectionViews["piratic.page.library"].descendants(matching: .any)
      .matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists,
                  "Right left nothing focused in the grid")

    press(.left, 2, wait: 0.8)
    try shoot(app, name: "lib-sidebar-3-left")
    XCTAssertTrue(following.hasFocus,
                  "Left did not return to Following: \(focusDescription(app))")
    app.terminate()
  }

  /// One folder is one row of bookmarks. A second folder made and deleted while the remote
  /// stands on that row, then the last one deleted, leave it there.
  func testLibraryBookmarkRowsFollowTheFolders() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark",
                            "-PIRATICLibraryFixture", "YES", "-PIRATICLibraryFixtureFolders", "1,2,1,0"]
    app.launch()
    func row(_ id: String) -> XCUIElement { app.descendants(matching: .any)["piratic.library.section.\(id)"] }
    let first = row("folder:9906001"), second = row("folder:9906002"), all = row("allBookmarks")
    XCTAssertTrue(first.waitForExistence(timeout: 30), "no row for the folder")
    XCTAssertFalse(all.exists, "«Закладки» is still listed beside its only folder")
    for _ in 0..<4 where !sidebarRowHasFocus(in: app) { press(.left, wait: 0.6) }
    for _ in 0..<4 where !first.hasFocus { press(.down, wait: 0.6) }
    XCTAssertTrue(first.hasFocus, "never reached the folder: \(focusDescription(app))")
    try shoot(app, name: "lib-folders-1")

    XCTAssertTrue(second.waitForExistence(timeout: 30), "the second folder never came")
    Thread.sleep(forTimeInterval: 1)
    try shoot(app, name: "lib-folders-2")
    XCTAssertTrue(first.hasFocus, "a new folder moved focus: \(focusDescription(app))")

    XCTAssertTrue(second.waitForNonExistence(timeout: 30), "the second folder never left")
    Thread.sleep(forTimeInterval: 1)
    XCTAssertTrue(first.hasFocus, "a deleted folder moved focus: \(focusDescription(app))")

    XCTAssertTrue(all.waitForExistence(timeout: 30), "no «Закладки» without folders")
    Thread.sleep(forTimeInterval: 1)
    try shoot(app, name: "lib-folders-0")
    XCTAssertTrue(all.hasFocus, "focus left the row of bookmarks: \(focusDescription(app))")
    app.terminate()
  }

  /// A folder just made goes above the one the remote is on: focus stays with the folder. That
  /// new one deleted under the remote: focus is on the folder that takes its place.
  func testLibraryFocusWithAFolderComingAbove() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark",
                            "-PIRATICLibraryFixture", "YES", "-PIRATICLibraryFixtureFolders", "1,2,1",
                            "-PIRATICLibraryFixtureNewFolderFirst", "YES"]
    app.launch()
    func row(_ id: String) -> XCUIElement { app.descendants(matching: .any)["piratic.library.section.\(id)"] }
    let old = row("folder:9906001"), new = row("folder:9906002")
    XCTAssertTrue(old.waitForExistence(timeout: 30), "no row for the folder")
    for _ in 0..<4 where !sidebarRowHasFocus(in: app) { press(.left, wait: 0.6) }
    for _ in 0..<4 where !old.hasFocus { press(.down, wait: 0.6) }
    XCTAssertTrue(old.hasFocus, "never reached the folder: \(focusDescription(app))")

    XCTAssertTrue(new.waitForExistence(timeout: 30), "the second folder never came")
    Thread.sleep(forTimeInterval: 1)
    XCTAssertLessThan(new.frame.minY, old.frame.minY, "the new folder is not above")
    XCTAssertTrue(old.hasFocus, "a folder above moved focus: \(focusDescription(app))")
    press(.up, wait: 1)
    XCTAssertTrue(new.hasFocus, "Up missed the new folder: \(focusDescription(app))")

    XCTAssertTrue(new.waitForNonExistence(timeout: 30), "the second folder never left")
    Thread.sleep(forTimeInterval: 1)
    XCTAssertTrue(old.hasFocus, "the deleted folder's place lost focus: \(focusDescription(app))")
    app.terminate()
  }

  /// A folder of a film, a concert, a documentary and a series: Type narrows it to the kind
  /// picked, the header counts what is left, and a kind the folder has none of leaves the
  /// chip in reach.
  func testLibraryTypeChipNarrowsAFolder() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark",
                            "-PIRATICLibraryFixture", "YES", "-AppleLanguages", "(en)"]
    app.launch()
    XCTAssertTrue(app.collectionViews["piratic.page.library"].waitForExistence(timeout: 30))
    Thread.sleep(forTimeInterval: 2)
    let folder = app.descendants(matching: .any)["piratic.library.section.folder:9906001"]
    for _ in 0..<4 where !sidebarRowHasFocus(in: app) { press(.left, wait: 0.6) }
    for _ in 0..<8 where !folder.hasFocus { press(.down, wait: 0.8) }
    XCTAssertTrue(folder.hasFocus, "never reached the folder: \(focusDescription(app))")
    press(.right, wait: 1.5)
    let posters = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@", "piratic.poster."))
    // A cell and its content both answer to the id: count titles, not elements.
    func posterCount() -> Int { Set(posters.allElementsBoundByIndex.map { $0.identifier }).count }
    XCTAssertEqual(posterCount(), 4)
    try shoot(app, name: "lib-type-0-all")

    let chip = app.descendants(matching: .any)["piratic.chip.type"]
    let menu = ["All", "Movies", "Series", "Documentaries", "TV Shows", "Concerts"]
    func pick(_ names: [String]) throws {
      if !chip.hasFocus { press(.right, 4, wait: 0.6); press(.up, wait: 1) }
      for _ in 0..<4 where !chip.hasFocus { press(.right, wait: 0.6) }
      XCTAssertTrue(chip.hasFocus, "Type is out of reach: \(focusDescription(app))")
      press(.select, wait: 1.5)
      for name in names {
        // The system menu does not put focus and label on one element: go by place, from the top.
        press(.up, menu.count, wait: 0.3)
        press(.down, try XCTUnwrap(menu.firstIndex(of: name)), wait: 0.4)
        press(.select, wait: 0.8)
      }
      try? shoot(app, name: "lib-type-menu-\(names.joined(separator: "-"))")
      press(.menu, wait: 2)
    }
    try pick(["Concerts"])
    try shoot(app, name: "lib-type-1-concerts")
    XCTAssertEqual(posterCount(), 1)
    XCTAssertTrue(app.staticTexts["Total 1"].exists, "the header still counts the whole folder")

    // Concerts off, TV shows on: the folder has none.
    try pick(["Concerts", "TV Shows"])
    try shoot(app, name: "lib-type-2-none")
    XCTAssertEqual(posterCount(), 0)
    try pick(["All"])
    try shoot(app, name: "lib-type-3-all-again")
    XCTAssertEqual(posterCount(), 4)
    app.terminate()
  }

  /// History has no Sort. «Объединять сериалы» in its View Options folds episodes of a
  /// series in a row into one card; Select opens the page of those episodes, and Menu comes back to the card.
  func testLibraryHistoryCombinesShows() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark",
                            "-PIRATICLibraryFixture", "YES", "-AppleLanguages", "(ru)"]
    app.launch()
    XCTAssertTrue(app.collectionViews["piratic.page.library"].waitForExistence(timeout: 30))
    Thread.sleep(forTimeInterval: 2)
    let history = app.descendants(matching: .any)["piratic.library.section.history"]
    for _ in 0..<4 where !sidebarRowHasFocus(in: app) { press(.left, wait: 0.6) }
    for _ in 0..<10 where !history.hasFocus { press(.down, wait: 0.8) }
    XCTAssertTrue(history.hasFocus, "never reached History: \(focusDescription(app))")
    press(.right, wait: 2)
    XCTAssertFalse(sidebarRowHasFocus(in: app), "Right left focus in the sidebar: \(focusDescription(app))")
    try shoot(app, name: "lib-history-0-plays")
    XCTAssertFalse(app.descendants(matching: .any)["piratic.chip.sort"].exists, "Sort is still over History")

    let options = app.descendants(matching: .any)["piratic.chip.viewOptions"]
    func switchCombining(_ name: String) throws {
      press(.up, wait: 1)
      for _ in 0..<3 where !options.hasFocus { press(.left, wait: 0.6) }
      XCTAssertTrue(options.hasFocus, "never reached View Options: \(focusDescription(app))")
      press(.select, wait: 1.5)
      try shoot(app, name: name)
      press(.select, wait: 2)
      press(.down, wait: 1)
      XCTAssertFalse(options.hasFocus, "Down never entered the cards")
    }
    // A folded run's «1 сезон, 6 серий»; an episode's own line says «серия».
    let totals = app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", ".*\\d+ (серий|серии).*"))
    XCTAssertEqual(totals.count, 0)
    try switchCombining("lib-history-1-menu")
    for _ in 0..<6 { press(.left, wait: 0.4); if sidebarRowHasFocus(in: app) { press(.right, wait: 1); break } }
    try shoot(app, name: "lib-history-2-combined")
    let combined = totals.count
    XCTAssertGreaterThan(combined, 0, "no card counts its episodes")

    press(.select, wait: 2)
    try shoot(app, name: "lib-history-3-opened")
    XCTAssertTrue(app.collectionViews["piratic.page.historyRun"].waitForExistence(timeout: 5), "Select opened no list")
    press(.menu, wait: 2)
    try shoot(app, name: "lib-history-4-closed")
    XCTAssertTrue(app.collectionViews["piratic.page.library"].exists, "Menu left History")
    XCTAssertFalse(sidebarRowHasFocus(in: app), "coming back lost focus: \(focusDescription(app))")
    XCTAssertEqual(totals.count, combined)

    try switchCombining("lib-history-5-menu-on")
    XCTAssertEqual(totals.count, 0, "off, every play is its own card again")
    app.terminate()
  }

  /// The other choice in History's View Options: by day, by month or one list. A pick changes
  /// the headings at once and leaves focus on the button.
  func testLibraryHistoryGroupsByDate() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark",
                            "-PIRATICLibraryFixture", "YES", "-AppleLanguages", "(ru)"]
    app.launch()
    XCTAssertTrue(app.collectionViews["piratic.page.library"].waitForExistence(timeout: 30))
    Thread.sleep(forTimeInterval: 2)
    let history = app.descendants(matching: .any)["piratic.library.section.history"]
    for _ in 0..<4 where !sidebarRowHasFocus(in: app) { press(.left, wait: 0.6) }
    for _ in 0..<10 where !history.hasFocus { press(.down, wait: 0.8) }
    XCTAssertTrue(history.hasFocus, "never reached History: \(focusDescription(app))")
    press(.right, wait: 2)

    let options = app.descendants(matching: .any)["piratic.chip.viewOptions"]
    func labelled(_ label: String) -> XCUIElementQuery {
      app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
    }
    // The menu's focused row is a cell with no label of its own; the words are inside it.
    func rowHasFocus(_ title: String) -> Bool {
      app.cells.matching(NSPredicate(format: "hasFocus == true"))
        .containing(NSPredicate(format: "label == %@", title)).count > 0
    }
    func pick(_ title: String, shot: String) throws {
      press(.up, wait: 1)
      for _ in 0..<3 where !options.hasFocus { press(.left, wait: 0.6) }
      XCTAssertTrue(options.hasFocus, "never reached View Options: \(focusDescription(app))")
      press(.select, wait: 1.5)
      try shoot(app, name: "lib-dates-\(shot)-menu")
      for _ in 0..<4 { press(.up, wait: 0.4) }
      for _ in 0..<4 where !rowHasFocus(title) { press(.down, wait: 0.6) }
      XCTAssertTrue(rowHasFocus(title), "never reached \(title): \(focusDescription(app))")
      press(.select, wait: 2)
      XCTAssertTrue(options.hasFocus, "\(title) took focus off the button: \(focusDescription(app))")
      press(.down, wait: 1)
      XCTAssertFalse(sidebarRowHasFocus(in: app), "Down never entered the cards")
      try shoot(app, name: "lib-dates-\(shot)")
    }
    try pick("По дням", shot: "1-day")
    XCTAssertGreaterThan(labelled("Сегодня").count, 0)
    try pick("По месяцам", shot: "2-month")
    XCTAssertEqual(labelled("Сегодня").count, 0, "still grouped by day")
    // The fixture's newest play is now, so this month's heading is the first.
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ru_RU")
    formatter.dateFormat = "LLLL"
    let month = formatter.string(from: Date()).capitalized
    XCTAssertGreaterThan(labelled(month).count, 0, "no heading «\(month)»")
    try pick("Не группировать", shot: "3-none")
    XCTAssertEqual(labelled("Сегодня").count, 0)
    XCTAssertEqual(labelled(month).count, 0, "still grouped by month")
    try pick("По дням", shot: "4-day")
    XCTAssertGreaterThan(labelled("Сегодня").count, 0)
    app.terminate()
  }

  private func sidebarRowHasFocus(in app: XCUIApplication) -> Bool {
    focusedSidebarRow(in: app) != nil
  }

  private func focusedSidebarRow(in app: XCUIApplication) -> XCUIElement? {
    let hit = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "piratic.library.section.")
    ).firstMatch
    return hit.exists ? hit : nil
  }

  /// `-PIRATICLayoutDebug` paints every container (search container pink, page view
  /// red, collection blue, sections in rotating colours, cells yellow): shots of the
  /// typed search, the filter row, the cards and a rail scrolled right, to see which
  /// box owns an inset or clips.
  func testSearchLayoutDebug() throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark",
                            "-PIRATICSearchQuery", "ма", "-PIRATICLayoutDebug"]
    if let session = UITestDevSession.json {
      app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    app.launch()
    XCTAssertTrue(firstPoster(in: app, page: "home").waitForExistence(timeout: 90))
    XCUIRemote.shared.press(.left)
    Thread.sleep(forTimeInterval: 3)
    try shoot(app, name: "layout-0-typed")
    for step in 1...4 {
      XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.9)
      try shoot(app, name: "layout-\(step)")
    }
    for _ in 0..<3 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.6) }
    try shoot(app, name: "layout-5-right")
  }

  /// The collections row is Watch Now's last row: Select on a collection card opens
  /// the collection — the search catalog, pull-down chips over the poster grid.
  func testCollectionPageFromHomeRow() throws {
    let app = launchSignedIn()
    // A cold install on a loaded machine loads Home slowly; the disk snapshot from a
    // previous run paints it fast.
    // Banners and Continue Watching are on screen first. Poster cells are not in
    // the tree until focus scrolls a poster row on, so waiting without moving
    // times out on a loaded home.
    if !revealHomePoster(app) {
      try shoot(app, name: "collection-launch-failed")
      XCTFail("Home never showed a poster")
      return
    }

    // Walk to the bottom until focus stops moving — the collections row is last.
    var lastFocusedID: String?
    for _ in 0..<30 {
      let focused = app.descendants(matching: .any)
        .matching(NSPredicate(format: "hasFocus == true")).firstMatch
      let id = focused.exists ? focused.identifier : nil
      if let id, id == lastFocusedID { break }
      lastFocusedID = id
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 0.7)
    }
    try shoot(app, name: "collection-0-home-bottom")
    XCUIRemote.shared.press(.select)
    Thread.sleep(forTimeInterval: 4)
    try shoot(app, name: "collection-1-inside")

    // Inside: the collection's poster grid, with the sort pill and not the search
    // filter row. Focus starts on a poster.
    let page = app.collectionViews["piratic.page.collection"]
    XCTAssertTrue(page.waitForExistence(timeout: 15), "collection page never appeared")
    XCTAssertTrue(app.descendants(matching: .any)["piratic.chip.sort"].waitForExistence(timeout: 5),
                  "no sort control inside the collection")
    XCTAssertFalse(app.descendants(matching: .any)["piratic.chip.type"].exists,
                   "collection page invented a type filter")
    let posters = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@", "piratic.poster."))
    XCTAssertGreaterThan(posters.count, 0, "no poster grid inside the collection")
    let focused = app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasFocus == true")).firstMatch
    if focused.exists {
      XCTAssertTrue(focused.identifier.hasPrefix("piratic.poster."),
                    "focus landed on \(focused.identifier) instead of a poster")
    }
    // The short last row is where a fractional cell used to swallow its title.
    for _ in 0..<12 {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 0.45)
    }
    try shoot(app, name: "collection-2-last-row")
    app.terminate()
  }

  /// A person page scrolls its header with the credits grid: sort and the type
  /// pull-down, reached by Enter on a face in a title's cast rail. Focus starts on
  /// a poster, not the sort control. Sort defaults to Year.
  func testPersonPageFromCastRail() throws {
    let app = launchSignedIn()
    XCTAssertTrue(revealHomePoster(app), "Home never showed a poster")

    // Open the first poster on Home — a Hot title with a cast.
    for _ in 0..<6 where focusedPoster(in: app) == nil {
      press(.down)
    }
    guard focusedPoster(in: app) != nil else {
      return XCTFail("never focused a poster")
    }
    press(.select, wait: 5)
    Thread.sleep(forTimeInterval: 6)
    try shoot(app, name: "person-0-detail")

    // The cast rail is the circles row on the detail page; walk until a face holds
    // focus, then Enter opens the person's page.
    let castRail = app.collectionViews["cast-rail"]
    let focusedFace = castRail.cells
      .matching(NSPredicate(format: "hasFocus == true")).firstMatch
    for _ in 0..<24 where !focusedFace.exists {
      press(.down, wait: 0.8)
    }
    XCTAssertTrue(focusedFace.waitForExistence(timeout: 5),
                  "focus never reached the cast rail on the detail page")
    try shoot(app, name: "person-1-cast-rail")
    press(.select, wait: 4)
    try shoot(app, name: "person-2-page")
    XCTAssertTrue(app.collectionViews["piratic.page.person"].waitForExistence(timeout: 15),
                  "person page never appeared")
    XCTAssertTrue(app.descendants(matching: .any)["piratic.chip.sort"].waitForExistence(timeout: 5),
                  "no sort control on the person page")
    XCTAssertTrue(app.descendants(matching: .any)["piratic.chip.type"].waitForExistence(timeout: 5),
                  "no type filter on the person page")
    app.terminate()
  }

  private func launchSignedIn() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", "dark"]
    if let session = UITestDevSession.json {
      app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    app.launch()
    return app
  }

  private func focusedPoster(in app: XCUIApplication) -> XCUIElement? {
    let hit = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "piratic.poster.")
    ).firstMatch
    return hit.exists ? hit : nil
  }

  private func focusDescription(_ app: XCUIApplication) -> String {
    let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true"))
    return (0..<min(focused.count, 5)).map { focused.element(boundBy: $0).debugDescription.prefix(200).description }.joined(separator: "\n")
  }

  /// Move down until a poster cell exists. Watch Now's first rows are banners
  /// and Continue Watching; those cells are not `piratic.poster.*`.
  private func revealHomePoster(_ app: XCUIApplication) -> Bool {
    guard app.collectionViews["piratic.page.home"].waitForExistence(timeout: 90) else { return false }
    if firstPoster(in: app, page: "home").exists { return true }
    for _ in 0..<24 {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 0.7)
      if firstPoster(in: app, page: "home").exists { return true }
    }
    return firstPoster(in: app, page: "home").waitForExistence(timeout: 5)
  }

  private func firstPoster(in app: XCUIApplication, page: String) -> XCUIElement {
    app.collectionViews["piratic.page.\(page)"].descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "piratic.poster.")
    ).firstMatch
  }

  private func shoot(_ app: XCUIApplication, name: String) throws {
    let screenshot = app.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    let dir = URL(fileURLWithPath: "/tmp/piratic-page-shots", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try screenshot.pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
  }
}
#endif
