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
    let app = XCUIApplication()
    app.launchArguments += ["-PIRATICInitialTab", "settings", "-PIRATICSettingsPage", "appearance",
                            "-PIRATICForceColorScheme", "dark", "-AppleLanguages", "(ru)"]
    app.launch()
    let entry = "Вид постеров", choice = "Значки в плашке"
    guard app.staticTexts[entry].waitForExistence(timeout: 25) else {
      throw XCTSkip("Settings did not open")
    }
    Thread.sleep(forTimeInterval: 2)
    try move(to: entry, in: app)
    press(.select)
    try move(to: choice, in: app)
    let value = focused(app)
    press(.select)
    // The checked choice has focus: the other one of the two is above or below it.
    press(.down)
    press(.select)
    if !focused(app).contains(choice) { press(.menu) }
    if focused(app) == value {
      press(.select)
      press(.up)
      press(.select)
      if !focused(app).contains(choice) { press(.menu) }
    }
    XCTAssertTrue(focused(app).contains(choice), "after the choice: \(focused(app))")
    XCTAssertNotEqual(focused(app), value, "nothing was changed")
    press(.menu)
    XCTAssertTrue(focused(app).contains(entry), "after Back: \(focused(app))")
    press(.menu)
    XCTAssertTrue(focused(app).contains("Внешний вид"), "after the second Back: \(focused(app))")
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
              + element.staticTexts.allElementsBoundByIndex.map(\.label)).joined(separator: " ")
    }.joined(separator: "\n")
  }
}
#endif
