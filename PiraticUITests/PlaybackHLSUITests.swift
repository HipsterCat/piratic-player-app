//
//  PlaybackHLSUITests.swift
//  PiraticUITests
//
//  Our player on Apple's public HLS test streams (Sasha, 2026-12-20: «хлс тест, когда есть
//  эппловые линки»): the fixture film page (`-PIRATICDetailFixture film`) with the real
//  player (`-PIRATICFixtureRealPlayer`) opens each stream through the same PlayerManager a
//  kino.pub file goes through — master playlist loader, HLS ladder cap, watch marks — and the
//  picture must move. `piratic.player.probe` (DEBUG, `-ui-testing`) says what the player does.
//

import XCTest

final class PlaybackHLSUITests: XCTestCase {

  /// developer.apple.com/streaming/examples: TS + H.264 basic, and the fMP4 advanced
  /// stream (H.264 + HEVC ladders, several audio renditions, subtitles).
  private static let streams = [
    "basic-ts": "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8",
    "advanced-fmp4": "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8",
  ]

  /// The viewer's own quality setting (`StreamQuality.sd480`). GitHub's Intel Macs decode video
  /// on the processor: at 1080p the player left the test nothing to read the screen with, and
  /// queries timed out (2026-12-24). The playlist, the player and the marks are the same.
  private static let quality = "sd480"

  /// How long a stream may take to play. A slow Intel Mac was still preparing the advanced
  /// one after 45 s (tvOS, 2026-12-24).
  private static let startLimit: TimeInterval = 120

  override func setUpWithError() throws {
    continueAfterFailure = false
#if os(macOS)
    throw XCTSkip("the fixture film has no stream on the Mac")
#endif
  }

  func testBasicTransportStreamPlays() throws {
    try play(Self.streams["basic-ts"]!)
  }

  func testAdvancedFragmentedMP4Plays() throws {
    try play(Self.streams["advanced-fmp4"]!)
  }

#if os(iOS)
  @MainActor func testSwipeDismissReturnsToTheLandscapeTitle() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
    XCUIDevice.shared.orientation = .portrait
    defer { XCUIDevice.shared.orientation = .portrait }

    let app = try play(Self.streams["basic-ts"]!,
                       arguments: ["-featureFlag.phoneLandscapeHeroPortraitStack", "YES"])
    defer { app.terminate() }
    XCUIDevice.shared.orientation = .landscapeLeft

    let window = app.windows.firstMatch
    let landscape = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in window.frame.width > window.frame.height }, object: nil)
    wait(for: [landscape], timeout: 10)
    window.swipeDown()

    XCTAssertTrue(app.staticTexts["piratic.player.probe"].waitForNonExistence(timeout: 10))
    let play = app.buttons["piratic.hero.play"]
    XCTAssertTrue(play.waitForExistence(timeout: 10), "the title page did not return")
    XCTAssertTrue(play.isHittable)
  }
#endif

  @discardableResult
  private func play(_ stream: String, arguments: [String] = []) throws -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES",
                            "-PIRATICDetailFixture", "film",
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-preferredStreamQuality", Self.quality,
                            "-PIRATICFixtureStream", stream,
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"] + arguments
    app.launch()
    let play = app.buttons["piratic.hero.play"]
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the fixture page never painted")
#if os(tvOS)
    Thread.sleep(forTimeInterval: 2)
    XCUIRemote.shared.press(.select)
#else
    play.tap()
#endif
    let probe = app.staticTexts["piratic.player.probe"]
    XCTAssertTrue(probe.waitForExistence(timeout: 20), "the player screen never opened")
    // The picture moves: ready, rate > 0, and the clock past 3 s within `startLimit`.
    let deadline = Date().addingTimeInterval(Self.startLimit)
    var last = ""
    while Date() < deadline {
      last = probe.label
      XCTAssertFalse(last.hasPrefix("failed"), "\(stream): \(last)")
      let parts = last.split(separator: " ")
      // The probe may say more after the seconds: the episode, a Skip, the source.
      if parts.count >= 3, parts[0] == "ready", parts[1] == "playing",
         let seconds = Int(parts[2]), seconds >= 3 {
        XCTAssertEqual(app.state, .runningForeground)
        return app
      }
      Thread.sleep(forTimeInterval: 1)
    }
    XCTFail("\(stream) did not play within \(Int(Self.startLimit)) s; player said «\(last)»")
    return app
  }

  // MARK: - A card's Play (`RememberedSourcePlayback`)

  /// The film goes on in the source it was last watched from, on the next launch too.
  func testCardGoesOnInTheRememberedSource() throws {
    try playCard("film", remembering: "soap4me", sourceAnswers: true, expecting: "soap4me")
    try playCard("film", remembering: nil, sourceAnswers: true, expecting: "soap4me")
  }

  func testEpisodeCardGoesOnInTheRememberedSource() throws {
    try playCard("awaiting", remembering: "soap4me", sourceAnswers: true, expecting: "soap4me")
  }

  /// A source with nothing here (signed out): nothing plays by itself, the alert offers
  /// Кинопаб and the viewer picks it.
  func testCardOffersKinoPubWhenTheSourceHasNothing() throws {
    let app = launchCard("film", remembering: "soap4me", sourceAnswers: false)
    defer { app.terminate() }
    let kinoPub = try waitForOffer(app)
#if os(tvOS)
    // The first of the alert's buttons.
    for _ in 0..<4 where !kinoPub.hasFocus {
      XCUIRemote.shared.press(.up)
      Thread.sleep(forTimeInterval: 0.5)
    }
    XCTAssertTrue(kinoPub.hasFocus, "the remote never reached «Смотреть на Кинопабе»")
    XCUIRemote.shared.press(.select)
#else
    kinoPub.tap()
#endif
    try expectPlaying(app, source: nil)
  }

  /// An alert left without a pick does not change where the title goes on.
  func testSourceWithNothingStaysThePick() throws {
    let app = launchCard("film", remembering: "soap4me", sourceAnswers: false)
    _ = try waitForOffer(app)
    app.terminate()
    try playCard("film", remembering: nil, sourceAnswers: true, expecting: "soap4me")
  }

  private func waitForOffer(_ app: XCUIApplication) throws -> XCUIElement {
    let kinoPub = app.alerts.buttons["Смотреть на Кинопабе"].firstMatch
    XCTAssertTrue(kinoPub.waitForExistence(timeout: 45), "the alert never offered Кинопаб")
    XCTAssertFalse(app.staticTexts["piratic.player.probe"].exists, "something played by itself")
    return kinoPub
  }

  func testCardStaysOnKinoPubWhenItWasLast() throws {
    try playCard("film", remembering: "kinopub", sourceAnswers: true, expecting: nil)
  }

  private func playCard(_ fixture: String, remembering source: String?, sourceAnswers: Bool,
                        expecting expected: String?) throws {
    let app = launchCard(fixture, remembering: source, sourceAnswers: sourceAnswers)
    defer { app.terminate() }
    try expectPlaying(app, source: expected)
  }

  private func launchCard(_ fixture: String, remembering source: String?, sourceAnswers: Bool) -> XCUIApplication {
    let stream = Self.streams["basic-ts"]!
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES",
                            "-PIRATICDetailFixture", fixture,
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-preferredStreamQuality", Self.quality,
                            "-PIRATICFixtureStream", stream,
                            "-PIRATICFixtureCard", "YES",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    if let source { app.launchArguments += ["-PIRATICFixtureSource", source] }
    if sourceAnswers { app.launchArguments += ["-PIRATICFixtureSourceStream", stream] }
    app.launch()
    return app
  }

#if os(iOS)
  // MARK: - An episode's Info › «Где смотреть»

  func testEpisodeInfoPlaysAnotherSource() throws {
    try playFromEpisodeInfo("soap4me", expecting: "soap4me")
  }

  func testEpisodeInfoPlaysKinoPub() throws {
    try playFromEpisodeInfo("kinopub", expecting: nil)
  }

  private func playFromEpisodeInfo(_ row: String, expecting expected: String?) throws {
    let stream = Self.streams["basic-ts"]!
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES",
                            "-PIRATICDetailFixture", "awaiting",
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-preferredStreamQuality", Self.quality,
                            "-PIRATICFixtureStream", stream,
                            "-PIRATICFixtureSource", "soap4me",
                            "-PIRATICFixtureSourceStream", stream,
                            "-PIRATICOpenEpisodeInfo", "1",
                            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    defer { app.terminate() }
    let whereToWatch = app.buttons["piratic.episodeInfo.whereToWatch"]
    XCTAssertTrue(whereToWatch.waitForExistence(timeout: 45), "the episode's Info has no «Где смотреть»")
    whereToWatch.tap()
    let source = app.buttons["piratic.source.\(row)"]
    XCTAssertTrue(source.waitForExistence(timeout: 15), "«Где смотреть» does not list \(row)")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "episode-sources-\(row)"
    shot.lifetime = .keepAlways
    add(shot)
    source.tap()
    try expectPlaying(app, source: expected)
  }
#endif

  /// The player opened and its clock is past 3 s, on `expected` (nil: Кинопаб's own file).
  private func expectPlaying(_ app: XCUIApplication, source expected: String?) throws {
    let probe = app.staticTexts["piratic.player.probe"]
    XCTAssertTrue(probe.waitForExistence(timeout: 45), "the player never opened")
    let deadline = Date().addingTimeInterval(Self.startLimit)
    var last = ""
    while Date() < deadline {
      last = probe.label
      XCTAssertFalse(last.hasPrefix("failed"), last)
      let parts = last.split(separator: " ").map(String.init)
      if parts.count >= 3, parts[0] == "ready", parts[1] == "playing", (Int(parts[2]) ?? 0) >= 3 {
        let played = parts.first { $0.hasPrefix("src:") }.map { String($0.dropFirst(4)) }
        XCTAssertEqual(played, expected, last)
        return
      }
      Thread.sleep(forTimeInterval: 1)
    }
    XCTFail("the video did not play within \(Int(Self.startLimit)) s; player said «\(last)»")
  }
}
