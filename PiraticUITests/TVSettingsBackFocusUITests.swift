#if os(tvOS)
//
//  TVSettingsBackFocusUITests.swift
//  PiraticUITests
//
//  Settings: Back lands on the row the page was opened from, also after a value was changed
//  on the way (`TSKPageController.addFocusMemory`).
//

import XCTest

final class TVSettingsBackFocusUITests: XCTestCase {

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  /// Appearance › the posters' page › a choice, changed; then Back twice.
  func testBackAfterAChangeLandsOnTheRowItLeftFrom() throws {
    let app = try openSettings()
    try changePosterBadgeSide(in: app)
    try expectBack(to: ["Вид постеров", "Внешний вид"], in: app)
  }

  /// The same once iCloud sync answers: it reports each change a second later, and that
  /// report reloads every open page. A new simulator waits a minute for the first answer.
  func testBackAfterASyncedChangeLandsOnTheRowItLeftFrom() throws {
    let app = try openSettings()
    Thread.sleep(forTimeInterval: 62)
    try changePosterBadgeSide(in: app)
    Thread.sleep(forTimeInterval: 2)
    try expectBack(to: ["Вид постеров", "Внешний вид"], in: app)
  }

  /// A flag reloads every open page at once: its own row keeps focus, and so does the way back.
  func testBackAfterAFlagLandsOnTheRowItLeftFrom() throws {
    let app = try openSettings()
    try move(to: "Дополнительно", in: app)
    press(.select)
    try move(to: "Эксперименты", in: app)
    press(.select)
    for _ in 0..<3 { press(.down) }
    let flag = focused(app)
    press(.select)
    let switched = focused(app)
    press(.select)
    XCTAssertNotEqual(switched, flag, "the flag did not change")
    XCTAssertEqual(focused(app), flag, "focus left the flag")
    try expectBack(to: ["Эксперименты", "Дополнительно"], in: app)
  }

  /// Settings at its first level: every page is opened with the remote, so each has had focus.
  private func openSettings() throws -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-PIRATICInitialTab", "settings", "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)"]
    app.launch()
    guard app.staticTexts["Внешний вид"].waitForExistence(timeout: 25) else {
      throw XCTSkip("Settings did not open")
    }
    Thread.sleep(forTimeInterval: 2)
    return app
  }

  private func changePosterBadgeSide(in app: XCUIApplication) throws {
    let choice = "Значки в плашке"
    try move(to: "Внешний вид", in: app)
    press(.select)
    try move(to: "Вид постеров", in: app)
    press(.select)
    try move(to: choice, in: app)
    let value = focused(app)
    // The checked choice has focus: the other one of the two is above or below it.
    for direction in [XCUIRemote.Button.down, .up] where focused(app) == value {
      press(.select)
      press(direction)
      press(.select)
      if !focused(app).contains(choice) { press(.menu) }
    }
    XCTAssertTrue(focused(app).contains(choice), "after the choice: \(focused(app))")
    XCTAssertNotEqual(focused(app), value, "nothing was changed")
  }

  private func expectBack(to rows: [String], in app: XCUIApplication) throws {
    for row in rows {
      press(.menu)
      XCTAssertTrue(focused(app).contains(row), "Back to \(row): \(focused(app))")
    }
  }

  private func move(to label: String, in app: XCUIApplication) throws {
    for _ in 0..<16 where !focused(app).contains(label) { press(.down) }
    XCTAssertTrue(focused(app).contains(label), "never reached \(label): \(focused(app))")
  }

  private func press(_ button: XCUIRemote.Button) {
    XCUIRemote.shared.press(button)
    Thread.sleep(forTimeInterval: 1.5)
  }

  /// Labels and values of what has focus.
  private func focused(_ app: XCUIApplication) -> String {
    let found = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true"))
    return (0..<min(found.count, 4)).map {
      let element = found.element(boundBy: $0)
      return ([element.label, element.value as? String ?? ""]
              + element.staticTexts.allElementsBoundByIndex.map { $0.label }).joined(separator: " ")
    }.joined(separator: "\n")
  }
}
#endif
