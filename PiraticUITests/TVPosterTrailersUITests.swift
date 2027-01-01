//
//  TVPosterTrailersUITests.swift
//  PiraticUITests
//
//  A poster of a Home row that rests under focus opens out to 16:9 and plays its trailer
//  (`FeatureFlag.tvPosterTrailers`, off by default). The real app as a guest on real data, as
//  `SmokeUITests`: the walk proves that focus goes where the row at rest says, whatever is
//  drawn open. The look is read off the shots in /tmp/piratic-poster-shots/; `walk.log` beside
//  them has the time of every press, to find it in a recording of the simulator.
//

import XCTest

#if os(tvOS)
final class TVPosterTrailersUITests: XCTestCase {
  @MainActor private var app: XCUIApplication!
  /// The settle (0.8 s), the picture's load and the motion (0.5 s), with room for a slow network.
  private let opening: TimeInterval = 3
  private let trailer: TimeInterval = 7

  @MainActor func testARestingPosterOpensAndTheNextOneTakesOver() throws {
    try launch(opens: true)
    let first = try downToAPoster()
    try shoot("1-closed")
    rest(opening)
    try shoot("2-open-picture")
    rest(trailer)
    try shoot("3-open-trailer")
    XCTAssertEqual(try focused(), first, "opening moved the focus")

    let second = try press(.right, "4-right")
    XCTAssertNotEqual(second, first, "Right from an open poster stayed on it")
    rest(opening + trailer)
    try shoot("5-second-open")
    XCTAssertEqual(try press(.left, "6-left"), first, "Left from an open poster is not the one before it")
    rest(opening)
    XCTAssertEqual(try press(.right, "7-right-again"), second, "Right from an open poster is not the next one")
  }

  @MainActor func testAQuickPassOpensNothingAndTheRightEdgeStaysOnScreen() throws {
    try launch(opens: true)
    _ = try downToAPoster()
    for _ in 0..<4 {
      XCUIRemote.shared.press(.right)
      Thread.sleep(forTimeInterval: 0.25)
    }
    note("quick pass done")
    try shoot("quick-0-passed")
    rest(opening)
    try shoot("quick-1-rested")
    for step in 0..<3 {
      let before = try focused()
      let after = try press(.right, "edge-\(step)-pressed")
      XCTAssertNotEqual(after, before, "Right from an open poster stayed on it")
      rest(opening)
      try shoot("edge-\(step)-open")
    }
  }

  @MainActor func testDownAndUpFromAnOpenPoster() throws {
    try launch(opens: true)
    _ = try downToAPoster()
    let start = try press(.right, "down-0-second")
    rest(opening)
    XCUIRemote.shared.press(.down)
    note("down")
    Thread.sleep(forTimeInterval: 1.5)
    try shoot("down-1-below")
    XCTAssertNotEqual(focusedCard.identifier, start, "Down from an open poster stayed on it")
    rest(opening)
    try shoot("down-2-below-rested")
    XCTAssertEqual(try press(.up, "down-3-up"), start, "Up did not come back to the poster focus left")
  }

  @MainActor func testMenuAndTitlePageFromAnOpenPoster() throws {
    try launch(opens: true)
    let first = try downToAPoster()
    rest(opening + trailer)
    try shoot("menu-0-open")
    XCUIRemote.shared.press(.select, forDuration: 1.2)
    note("long press")
    Thread.sleep(forTimeInterval: 1.5)
    try shoot("menu-1-context-menu")
    XCUIRemote.shared.press(.menu)
    note("menu: the context menu closes")
    Thread.sleep(forTimeInterval: 1.5)
    try shoot("menu-2-closed")
    XCTAssertEqual(try focused(), first, "the context menu did not give the focus back")
    rest(opening)
    try shoot("menu-3-rested")

    XCUIRemote.shared.press(.select)
    note("select")
    XCTAssertTrue(app.buttons["piratic.hero.play"].waitForExistence(timeout: 30)
                  || app.descendants(matching: .any)["piratic.hero.play"].exists, "Select opened no title page")
    rest(3)
    try shoot("page-0-title")
    XCUIRemote.shared.press(.menu)
    note("menu: back to Home")
    Thread.sleep(forTimeInterval: 2)
    try shoot("page-1-back")
    XCTAssertEqual(try focused(), first, "Menu did not come back to the poster")
    rest(opening)
    try shoot("page-2-back-rested")
  }

  @MainActor func testWithTheFlagOffAPosterStaysAPoster() throws {
    try launch(opens: false)
    let first = try downToAPoster()
    try shoot("off-0-focused")
    rest(opening + trailer)
    try shoot("off-1-rested")
    XCTAssertEqual(try focused(), first)
  }

  // MARK: - Helpers

  private struct Missing: Error {}

  @MainActor private func launch(opens: Bool) throws {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments = ["-ui-testing", "-PIRATICNoWhatsNew", "YES", "-PIRATICMuted", "YES",
                           "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
                           "-featureFlag.homeHeroTrailer", "NO", "-featureFlag.heroAmbientTrailer", "NO",
                           "-featureFlag.tvPosterTrailers", opens ? "YES" : "NO"]
    app.launch()
    note("launched \(name)")
    // The rows and their covers come in over the network.
    Thread.sleep(forTimeInterval: 12)
  }

  @MainActor private var focusedCard: XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
  }

  @MainActor private func downToAPoster() throws -> String {
    for _ in 0..<8 {
      if focusedCard.exists, focusedCard.identifier.hasPrefix("piratic.poster.") { return try focused() }
      XCUIRemote.shared.press(.down)
      note("down to the rows")
      Thread.sleep(forTimeInterval: 0.6)
    }
    try shoot("no-poster")
    XCTFail("no row of posters on Home")
    throw Missing()
  }

  @MainActor private func focused() throws -> String {
    let card = focusedCard
    guard card.waitForExistence(timeout: 5), card.identifier.hasPrefix("piratic.poster.") else {
      try shoot("focus-lost")
      XCTFail("no poster has the focus")
      throw Missing()
    }
    note("focus \(card.identifier) «\(card.label)» \(card.frame)")
    return card.identifier
  }

  @MainActor private func rest(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

  @MainActor private func press(_ button: XCUIRemote.Button, _ name: String) throws -> String {
    XCUIRemote.shared.press(button)
    note("press \(name)")
    Thread.sleep(forTimeInterval: 0.5)
    try shoot(name)
    return try focused()
  }

  private static let shots = URL(fileURLWithPath: "/tmp/piratic-poster-shots", isDirectory: true)

  @MainActor private func note(_ event: String) {
    let line = "\(String(format: "%.2f", Date().timeIntervalSince1970)) \(event)\n"
    let log = Self.shots.appendingPathComponent("walk.log")
    try? FileManager.default.createDirectory(at: Self.shots, withIntermediateDirectories: true)
    let old = (try? Data(contentsOf: log)) ?? Data()
    try? (old + Data(line.utf8)).write(to: log)
  }

  @MainActor private func shoot(_ name: String) throws {
    let screenshot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = "poster-\(name)"
    attachment.lifetime = .keepAlways
    add(attachment)
    try FileManager.default.createDirectory(at: Self.shots, withIntermediateDirectories: true)
    try screenshot.pngRepresentation.write(to: Self.shots.appendingPathComponent("\(name).png"))
    note("shot \(name)")
  }
}
#endif
