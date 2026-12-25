#if os(tvOS)
//
//  TVLanguageListEditingUITests.swift
//  PiraticUITests
//
//  Settings › Video & audio › Prefer subtitles in, edited with the remote the way
//  Settings › Apple TV Languages is: Edit, then the row's ≡ to carry it, the trash to
//  remove it, Done or Cancel. Needs a signed-in session (Settings is behind it); skips
//  without one.
//

import XCTest

final class TVLanguageListEditingUITests: XCTestCase {

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  private enum Navigation: String { case tabBar, sidebar }

  private func launch(_ navigation: Navigation) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-PIRATICInitialTab", "settings",
                            "-PIRATICSettingsPage", "videoAudio",
                            "-PIRATICSettingsLanguages", "subtitles",
                            "-PIRATICSettingsLanguagesSeed", "en,ru,uk",
                            "-tvNavigationStyle", navigation.rawValue,
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(en)"]
    app.launch()
    return app
  }

  /// Down from Done is the first row's ≡, never its trash; the trash is one Left away.
  func testDownFromDoneLandsOnTheHandle() throws {
    let app = try openEditing()
    press(.down)
    try shoot(app, name: "down-from-done")
    try expectFocus(app, "Reorder English")
    press(.left)
    try expectFocus(app, "Remove English")
    press(.right)
    try expectFocus(app, "Reorder English")
  }

  /// Edit, the English row's ≡, Down, Select, Done: English is second, and the list
  /// is the page again (Add Language… back under it).
  func testReorderWithTheHandleAndDone() throws {
    let app = try openEditing()
    XCTAssertFalse(app.staticTexts["Add Language…"].exists, "editing shows the list alone")
    press(.down)                    // English's ≡
    try expectFocus(app, "Reorder English")
    // The simulator's remote carries a lifted row one row per *two* Down presses — the
    // first leaves it halfway, its neighbour hidden, and a drop there puts it back. Apple's
    // own Settings › Apple TV Languages does exactly the same on the 27.2 simulator (probed
    // 2026-11-01), so this is the remote, not the page. On a device: one press, one row.
    press(.select, wait: 3)         // lift
    press(.down, wait: 3)
    press(.down, wait: 3)           // carried one row down
    press(.select, wait: 3)         // drop
    try shoot(app, name: "reordered")
    try expectFocus(app, "Reorder English")
    XCTAssertEqual(languages(in: app), ["Russian", "English", "Ukrainian"])

    press(.up)
    press(.up)                      // the bar: Cancel or Done
    try finish(app)
    XCTAssertEqual(languages(in: app), ["Russian", "English", "Ukrainian"])
  }

  func testCarryingARowUpWithTheTabBar() throws {
    try carrySecondRowUp(.tabBar)
  }

  /// A lifted row keeps focus, so Up is a failed focus move, and the sidebar opens on those:
  /// with the sidebar the list is edited full screen (`TSKSplitHost.presentEditing`).
  func testCarryingARowUpWithTheSidebar() throws {
    try carrySecondRowUp(.sidebar)
  }

  private func carrySecondRowUp(_ navigation: Navigation) throws {
    let app = try openEditing(navigation)
    press(.down)
    press(.down)
    try expectFocus(app, "Reorder Russian")
    press(.select, wait: 3)         // lift
    press(.up, wait: 3)
    XCTAssertFalse(sidebarIsOpen(app), "Up with a lifted row opened the sidebar")
    try shoot(app, name: "carried-up-\(navigation.rawValue)")
    press(.up, wait: 3)             // two presses a row on the simulator, see above
    XCTAssertFalse(sidebarIsOpen(app), "Up with a lifted row opened the sidebar")
    press(.select, wait: 3)         // drop
    try shoot(app, name: "dropped-up-\(navigation.rawValue)")
    XCTAssertEqual(languages(in: app), ["Russian", "English", "Ukrainian"])
    try expectFocus(app, "Reorder Russian")

    press(.up)                      // the bar
    try finish(app)
    XCTAssertEqual(languages(in: app), ["Russian", "English", "Ukrainian"])
  }

  /// Menu while editing goes back to the page, not into the sidebar, and leaves focus on it.
  func testMenuLeavesEditingWithTheSidebar() throws {
    let app = try openEditing(.sidebar)
    press(.down)
    press(.menu, wait: 3)
    XCTAssertFalse(app.buttons["Done"].exists, "still editing")
    XCTAssertFalse(sidebarIsOpen(app))
    XCTAssertFalse(focusDescription(app).isEmpty, "nothing has focus")
    XCTAssertTrue(app.staticTexts["Add Language…"].exists, "not back on the list's page")
    press(.menu, wait: 3)           // Video & audio
    press(.menu, wait: 3)           // Settings' first level
    press(.menu, wait: 3)           // the sidebar
    XCTAssertTrue(sidebarIsOpen(app))
  }

  /// The trash removes a row at once; Cancel puts the list back as it was.
  func testDeleteThenCancelRestoresTheList() throws {
    try deleteThenCancel(.tabBar)
  }

  func testDeleteThenCancelWithTheSidebar() throws {
    try deleteThenCancel(.sidebar)
  }

  private func deleteThenCancel(_ navigation: Navigation) throws {
    let app = try openEditing(navigation)
    press(.down)                    // English's ≡
    press(.left)                    // its trash
    try expectFocus(app, "Remove English")
    press(.select, wait: 2)
    try shoot(app, name: "deleted")
    XCTAssertEqual(languages(in: app), ["Russian", "Ukrainian"])
    XCTAssertTrue(["Russian", "Ukrainian"].contains { isFocused(app, "Reorder \($0)") || isFocused(app, "Remove \($0)") },
                  "focus left the list\n\(focusDescription(app))")

    for _ in 0..<3 where !isFocused(app, "Cancel") && !isFocused(app, "Done") { press(.up) }
    for _ in 0..<2 where !isFocused(app, "Cancel") { press(.left) }
    try expectFocus(app, "Cancel")
    press(.select, wait: 2)
    XCTAssertTrue(app.staticTexts["Add Language…"].waitForExistence(timeout: 5))
    XCTAssertEqual(languages(in: app), ["English", "Russian", "Ukrainian"])
  }

  /// The list, in editing, with focus on Done.
  private func openEditing(_ navigation: Navigation = .tabBar) throws -> XCUIApplication {
    let app = launch(navigation)
    guard app.staticTexts["Ukrainian"].waitForExistence(timeout: 25) else {
      throw XCTSkip("Settings did not open — no session on this simulator?")
    }
    Thread.sleep(forTimeInterval: 2)
    for _ in 0..<6 where !isFocused(app, "Edit") {
      if ["English", "Russian", "Ukrainian"].contains(where: { isFocused(app, $0) }) {
        press(.up)
      } else {
        // Nothing has focus yet, or the sidebar has.
        press(navigation == .sidebar ? .right : .down)
      }
    }
    try expectFocus(app, "Edit")
    press(.select, wait: 2)
    if navigation == .sidebar {
      // A page of its own there, which opens on the first ≡; in place, Edit becomes Done.
      try expectFocus(app, "Reorder English")
      press(.up)
      if isFocused(app, "Cancel") { press(.right) }
    }
    try expectFocus(app, "Done")
    return app
  }

  /// From the bar: Done, and the page is itself again.
  private func finish(_ app: XCUIApplication) throws {
    for _ in 0..<2 where !isFocused(app, "Done") { press(.right) }
    try expectFocus(app, "Done")
    press(.select, wait: 2)
    XCTAssertTrue(app.staticTexts["Add Language…"].waitForExistence(timeout: 5))
    XCTAssertFalse(sidebarIsOpen(app))
    XCTAssertFalse(focusDescription(app).isEmpty, "nothing has focus")
  }

  /// Closed, its rows have no size.
  private func sidebarIsOpen(_ app: XCUIApplication) -> Bool {
    app.cells.allElementsBoundByIndex.contains { $0.frame.minX < 100 && $0.frame.width > 200 }
  }

  private func press(_ button: XCUIRemote.Button, wait: TimeInterval = 1.2) {
    XCUIRemote.shared.press(button)
    Thread.sleep(forTimeInterval: wait)
  }

  /// The list's rows, top to bottom.
  private func languages(in app: XCUIApplication) -> [String] {
    let names: Set = ["English", "Russian", "Ukrainian"]
    return app.cells.allElementsBoundByIndex
      .filter { names.contains($0.label) }
      .sorted { $0.frame.minY < $1.frame.minY }
      .map { $0.label }
  }

  private func isFocused(_ app: XCUIApplication, _ label: String) -> Bool {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasFocus == true AND label == %@", label)).count > 0
  }

  private func expectFocus(_ app: XCUIApplication, _ label: String,
                           file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertTrue(isFocused(app, label), "focus is not on \(label)\n\(focusDescription(app))",
                  file: file, line: line)
  }

  private func focusDescription(_ app: XCUIApplication) -> String {
    let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true"))
    return (0..<min(focused.count, 4)).map {
      focused.element(boundBy: $0).debugDescription.prefix(300).description
    }.joined(separator: "\n")
  }

  private func shoot(_ app: XCUIApplication, name: String) throws {
    let screenshot = app.screenshot()
    let dir = URL(fileURLWithPath: "/tmp/piratic-page-shots", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try screenshot.pngRepresentation.write(to: dir.appendingPathComponent("lang-edit-\(name).png"))
  }
}
#endif
