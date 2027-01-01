//
//  DescriptionNotesUITests.swift
//  PiraticUITests
//
//  A Кинопаб description with markup in it: no tags on the page or in Info, the editors' note
//  and the linked titles on lines of their own, a link opens its page (Sasha, 2027-01-01).
//  Screenshots go to /tmp/piratic-detail-shots/, from where CI hands them over.
//

import XCTest

#if os(iOS) || os(tvOS)
final class DescriptionNotesUITests: XCTestCase {
  private var app: XCUIApplication!

  private static let plot = """
  Следите за парами, которые &quot;поддерживают&quot; отношения [b]в сети[/b], но ещё <b>не встречались</b> &amp; не знакомы <...>.
  <code>3 сезон - перевод субтитрами!</code>

  Виза невесты. Виза жениха - https://kino.pub/item/view/81949
  Что было дальше? - https://kino.pub/item/view/82420
  """
  private static let clean = "Следите за парами, которые \"поддерживают\" отношения в сети, но ещё не встречались & не знакомы <...>."

  @MainActor func testMarkupStaysOffTheScreen() throws {
    continueAfterFailure = true
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES", "-PIRATICDetailFixture", "film",
                            "-PIRATICFixtureInTabs", "YES", "-PIRATICOpenInfo", "YES", "-PIRATICFixturePlot", Self.plot.replacingOccurrences(of: "\n", with: "\\n"),
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
#if os(tvOS)
    // A plain text until Play has taken focus, then a button of the same id.
    let plot = app.descendants(matching: .any).matching(identifier: "hero.plot").firstMatch
    let focused = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == %@ AND hasFocus == true", "hero.plot")).firstMatch
    XCTAssertTrue(plot.waitForExistence(timeout: 60), "no description on the page")
    sleep(3)
    try shoot("plot-page")
    for _ in 0..<3 where !focused.exists {
      XCUIRemote.shared.press(.up)
      sleep(1)
    }
    XCTAssertTrue(focused.exists, "the description never took focus")
    XCUIRemote.shared.press(.select)
#endif
#if os(iOS)
    XCTAssertTrue(text("Следите за парами").waitForExistence(timeout: 60), "no description on the page")
    sleep(2)
    try shoot("plot-page")
    // The launch argument opens Info after six seconds; if it has not, the description is a button.
    if !text("3 сезон - перевод субтитрами!").waitForExistence(timeout: 40) {
      let plot = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Следите за парами'")).firstMatch
      if plot.isHittable { plot.tap() }
    }
#endif
    let note = text("3 сезон - перевод субтитрами!").waitForExistence(timeout: 20)
    try shoot("plot-info")
    if !note { print("PLOT-HIERARCHY\n\(app.debugDescription)\nPLOT-HIERARCHY-END") }
    XCTAssertTrue(note, "no note in Info")
    XCTAssertTrue(text(Self.clean).exists, "the description is not the clean one")
    for markup in ["<code>", "&quot;", "[b]", "item/view"] {
      XCTAssertFalse(text(markup).exists, "\(markup) on screen")
    }
#if os(iOS)
    app.buttons["Виза невесты. Виза жениха"].firstMatch.tap()
    XCTAssertTrue(text("3 сезон - перевод субтитрами!").waitForNonExistence(timeout: 10), "Info stayed over the page")
    sleep(4)
    try shoot("plot-link")
#endif
  }

  /// A text view says its text as its value, a label as its label; the TV may read a whole
  /// block as one.
  @MainActor private func text(_ words: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", words, words)).firstMatch
  }

  @MainActor private func shoot(_ name: String) throws {
    let folder = URL(fileURLWithPath: "/tmp/piratic-detail-shots")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
#if os(tvOS)
    let device = "tv"
#else
    let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
#endif
    try XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(name)-\(device).png"))
  }
}
#endif
