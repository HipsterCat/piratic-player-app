//
//  SearchByLinkUITests.swift
//  PiraticUITests
//
//  A link or an IMDb id pasted into Search opens its title's page without a tap, and Back leads
//  to the results without opening it again; a number and a name stay on the results (Sasha,
//  2027-01-01). A guest on real data, as `SmokeUITests`. Screenshots go to
//  /tmp/piratic-detail-shots/, from where CI hands them over.
//

import XCTest

#if os(iOS)
final class SearchByLinkUITests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES",
                            "-featureFlag.homeHeroTrailer", "NO", "-featureFlag.heroAmbientTrailer", "NO",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
  }

  @MainActor func testAKinopoiskLinkOpensThePageOnce() throws {
    try search(for: "https://www.kinopoisk.ru/film/301/", pasted: true)
    XCTAssertTrue(back.waitForExistence(timeout: 40), "the link opened nothing")
    sleep(6)
    try shoot("link-page")
    back.tap()
    XCTAssertTrue(back.waitForNonExistence(timeout: 10), "Back never left the page")
    XCTAssertTrue(card("Матрица").waitForExistence(timeout: 10), "no card of the title under the link")
    XCTAssertFalse(back.waitForExistence(timeout: 5), "the page opened again by itself")
    try shoot("link-results")
  }

  @MainActor func testAnIMDbIDOpensThePage() throws {
    try search(for: "tt0944947", pasted: false)
    XCTAssertTrue(back.waitForExistence(timeout: 40), "the id opened nothing")
    sleep(6)
    try shoot("imdb-page")
  }

  @MainActor func testANumberStaysOnTheResults() throws {
    try search(for: "12345", pasted: false)
    XCTAssertTrue(card("Ночь страха").waitForExistence(timeout: 40), "the number's title is not among the results")
    XCTAssertFalse(back.waitForExistence(timeout: 5), "a number opened a page")
    try shoot("number-results")
  }

  @MainActor func testANameStaysOnTheResults() throws {
    try search(for: "Матрица", pasted: false)
    XCTAssertTrue(card("Матрица").waitForExistence(timeout: 40), "no results by name")
    XCTAssertFalse(back.waitForExistence(timeout: 5), "a name opened a page")
  }

  @MainActor func testADeadLinkFindsNothing() throws {
    try search(for: "https://www.imdb.com/title/tt99999999/", pasted: true)
    XCTAssertTrue(app.staticTexts["Нет результатов"].waitForExistence(timeout: 40), "nothing says that nothing was found")
    XCTAssertFalse(back.exists, "a dead link opened a page")
    try shoot("dead-link")
  }

  // MARK: -

  @MainActor private var back: XCUIElement { app.navigationBars.buttons["BackButton"] }

  @MainActor private func card(_ title: String) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
  }

  @MainActor private func search(for text: String, pasted: Bool) throws {
    app.launch()
    let tab = UIDevice.current.userInterfaceIdiom == .phone
      ? app.tabBars.buttons["Поиск"].firstMatch
      : app.buttons.matching(NSPredicate(format: "identifier == 'magnifyingglass' AND label == 'Поиск'")).firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 60), "no Search in the tab bar")
    // On a slow runner the bar is there before it has a place on screen.
    for _ in 0..<30 where !tab.isHittable { sleep(1) }
    tab.tap()
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 20), "no search field")
    sleep(2)
    field.tap()
    guard pasted else { return field.typeText(text) }
    UIPasteboard.general.string = text
    let paste = app.menuItems["Вставить"].firstMatch
    for _ in 0..<3 where !paste.exists {
      field.press(forDuration: 1.3)
      _ = paste.waitForExistence(timeout: 5)
    }
    // Without the menu the text is typed: what is checked is the answer, not the paste.
    if paste.exists { paste.tap() } else { field.typeText(text) }
  }

  @MainActor private func shoot(_ name: String) throws {
    let screenshot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    let dir = URL(fileURLWithPath: "/tmp/piratic-detail-shots", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try screenshot.pngRepresentation.write(to: dir.appendingPathComponent("search-\(name).png"))
  }
}

/// Temporary: frames from the middle of a push, with and without `pageStateScrollRoot()`.
final class PushTitleFrames: XCTestCase {
  @MainActor func testPlexBefore() throws { try frames("plex", tab: "library", bare: true, name: "before-plex") }
  @MainActor func testPlexAfter() throws { try frames("plex", tab: "library", bare: false, name: "after-plex") }
  @MainActor func testHuluBefore() throws { try frames("service", tab: nil, bare: true, name: "before-hulu") }
  @MainActor func testHuluAfter() throws { try frames("service", tab: nil, bare: false, name: "after-hulu") }

  @MainActor private func frames(_ page: String, tab: String?, bare: Bool, name: String) throws {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES",
                            "-featureFlag.homeHeroTrailer", "NO", "-featureFlag.heroAmbientTrailer", "NO",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
                            "-PIRATICSlowPush", "YES", "-PIRATICPushCycle", page,
                            "-PIRATICBareStates", bare ? "YES" : "NO"]
    if let tab { app.launchArguments += ["-PIRATICInitialTab", tab] }
    app.launch()
    let dir = URL(fileURLWithPath: "/tmp/piratic-detail-shots", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // No query of the app: one waits for the app to idle, past the whole push.
    let start = Date()
    var index = 0
    while Date().timeIntervalSince(start) < 60, index < 60 {
      let shot = XCUIScreen.main.screenshot()
      try shot.pngRepresentation.write(to: dir.appendingPathComponent(String(format: "%@-%02d.png", name, index)))
      index += 1
      Thread.sleep(forTimeInterval: 0.6)
    }
  }
}
#endif
