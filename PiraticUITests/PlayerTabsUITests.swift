//
//  PlayerTabsUITests.swift
//  PiraticUITests
//
//  The tvOS player's Info strip on a fixture series, no session needed:
//  `-PIRATICDetailFixture seasonStrip` with `-PIRATICFixtureRealPlayer`, so Play on the
//  hero opens the real `AVPlayerViewController` on Apple's sample stream with the series'
//  episodes behind it. Shots of every tab land in /tmp/piratic-detail-shots.
//

#if os(tvOS)
import XCTest

final class PlayerTabsUITests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  /// Play → Info opens → Right onto the season playing, Right onto Up Next, each shot as it
  /// is selected and again after Down. Then back to the season after moving one tile on: Down
  /// returns to that tile, not the opening one. AVKit's tab cells carry no labels in the
  /// accessibility tree (tvOS 27.2), so the walk is by key and the shots say which tab is
  /// which; the shots are what to look at. Every tab's content is the same height, so the
  /// strip never moves.
  func testTabsOfASeriesEpisode() throws {
    try openPlayer()
    let strip = app.collectionViews["AVInfoMenuCollection"]
    try shoot("player-tabs-0-info")
    let stripY = strip.frame.minY
    for (index, name) in ["season", "upnext"].enumerated() {
      press(.right)
      try shoot("player-tabs-\(index + 1)-\(name)")
      XCTAssertTrue(strip.exists, "\(name): the strip is gone")
      XCTAssertEqual(strip.frame.minY, stripY, accuracy: 1,
                     "\(name) moved the strip from \(stripY) to \(strip.frame.minY)")
      press(.down)
      try shoot("player-tabs-\(index + 1)-\(name)-focused")
      if name == "season" {
        // One tile on, so coming back has somewhere else to return to.
        press(.right)
      }
      press(.up)
    }
    // Back to the season: Down lands where the remote left it.
    press(.left)
    press(.down)
    try shoot("player-tabs-4-season-again")
    press(.up)
    // Up from the strip: the transport bar, its title view and its buttons — Picture in
    // Picture among them.
    press(.up)
    try shoot("player-tabs-3-transport")
  }

  /// Episode 2 of ten playing: the Episodes tab opens on it with a piece of episode 1
  /// showing before it, and Down lands on it. Shot in both styles of the tab
  /// (`FeatureFlag.playerTabsPlatter`).
  func testEpisodesOpenInTheMiddleOfASeason() throws {
    for (style, platter) in [("open", "<false/>"), ("platter", "<true/>")] {
      try openPlayer(extra: ["-PIRATICFixtureOpensAt", "2", "-featureFlag.playerTabsPlatter", platter])
      press(.right)
      try shoot("player-midseason-\(style)")
      press(.down)
      let playGlyph = app.otherElements["piratic.rail.playGlyph"].firstMatch
      XCTAssertTrue(playGlyph.waitForExistence(timeout: 5),
                    "\(style): focused episode tile has no centre Play")
      try shoot("player-midseason-\(style)-focused")
      app.terminate()
    }
  }

  /// An episode from another source (soap4.me here) has the same tabs, and the episode picked
  /// in them opens from that source in the same player (Sasha, 2026-12-25: neither Info nor
  /// Up Next nor the episodes were there).
  func testAnotherSourcesEpisodeHasTheTabs() throws {
    let stream = "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8"
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES",
                            "-PIRATICDetailFixture", "seasonStrip",
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-PIRATICFixtureStream", stream,
                            "-PIRATICFixtureSource", "soap4me",
                            "-PIRATICFixtureSourceStream", stream,
                            "-PIRATICFixtureCard", "YES",
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)",
                            "-AppleLocale", "ru_RU"]
    app.launch()
    let probe = app.staticTexts["piratic.player.probe"]
    XCTAssertTrue(probe.waitForExistence(timeout: 45), "the player never opened")
    openInfo()
    XCTAssertTrue(probe.label.contains("src:soap4me"), probe.label)
    let opened = episode(in: probe.label)
    XCTAssertNotNil(opened, probe.label)
    try shoot("player-source-0-info")
    press(.right)
    try shoot("player-source-1-season")
    press(.right)
    try shoot("player-source-2-upnext")
    press(.left)
    press(.down)
    press(.right)
    try shoot("player-source-3-next-focused")
    press(.select)
    let deadline = Date().addingTimeInterval(20)
    while Date() < deadline, episode(in: probe.label) == opened { Thread.sleep(forTimeInterval: 0.5) }
    try shoot("player-source-4-picked")
    XCTAssertNotEqual(episode(in: probe.label), opened, "the pick did not open: \(probe.label)")
    XCTAssertTrue(probe.label.contains("src:soap4me"), "left the source: \(probe.label)")
    // From its start: the last episode's place, saved under this one, opened it there.
    var place = Int.max
    XCTAssertTrue(waitFor(40) {
      let parts = probe.label.split(separator: " ")
      guard parts.count >= 3, parts[0] == "ready", parts[1] == "playing", let seconds = Int(parts[2]) else { return false }
      place = seconds
      return true
    }, "the pick never played: \(probe.label)")
    XCTAssertLessThan(place, 10, "opened at the last episode's place: \(probe.label)")
  }

  /// «e2x4» of the probe's line.
  private func episode(in label: String) -> String? {
    label.split(separator: " ").map(String.init).first { $0.range(of: #"^e\d+x\d+$"#, options: .regularExpression) != nil }
  }

  /// What a thin card does on a real connection: the title's facts reach the player seconds
  /// after the stream starts (`-PIRATICSlowInfo`). The Info tab must be there anyway, first,
  /// with no key press to wake it (Sasha, 2026-10-23: from Home's banner the strip showed
  /// only Episodes and Up Next until Down was pressed).
  func testInfoTabArrivesWithLateMetadata() throws {
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing",
                            "-PIRATICDetailFixture", "seasonStrip",
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-PIRATICSlowInfo", "6",
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)",
                            "-AppleLocale", "ru_RU"]
    app.launch()
    let play = app.buttons.matching(identifier: "piratic.hero.play").firstMatch
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the fixture page never painted")
    Thread.sleep(forTimeInterval: 2)
    XCUIRemote.shared.press(.select)
    Thread.sleep(forTimeInterval: 3)
    // One press shows the controls before the facts arrive; then nothing until after.
    XCUIRemote.shared.press(.down)
    Thread.sleep(forTimeInterval: 1.5)
    try shoot("player-lateinfo-0-before")
    Thread.sleep(forTimeInterval: 8)
    // The controls have hidden by now; the first press after the facts landed brings the
    // strip back, and Info must lead it — the shot is the check (AVKit's tab cells carry
    // no labels on tvOS 27.2).
    XCUIRemote.shared.press(.down)
    Thread.sleep(forTimeInterval: 2)
    try shoot("player-lateinfo-1-after")
    let goToShow = app.buttons["Перейти к деталям"]
    for _ in 0..<3 where !goToShow.exists {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 2)
    }
    try shoot("player-lateinfo-2-info")
    XCTAssertTrue(goToShow.exists, "Info never opened\n\(app.debugDescription)")
  }

  /// Down pressed at once, while the stream is still opening (a playlist held back by
  /// `tools/slow-hls-server.py 6`, which must be running): the
  /// strip that comes up must lead with Info, as it does once the stream plays (Sasha,
  /// 2026-10-25: from most places a quick Down showed Episodes and Up Next with no Info).
  func testInfoLeadsTheStripOnAnEarlyDown() throws {
    try XCTSkipUnless(slowHLSIsListening(),
                      "start tools/slow-hls-server.py 6; CI starts it for the tvOS test job")
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing",
                            "-PIRATICDetailFixture", "seasonStrip",
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-PIRATICFixtureStream", "http://127.0.0.1:8765/slow.m3u8",
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)",
                            "-AppleLocale", "ru_RU"]
    app.launch()
    let play = app.buttons.matching(identifier: "piratic.hero.play").firstMatch
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the fixture page never painted")
    Thread.sleep(forTimeInterval: 2)
    XCUIRemote.shared.press(.select)
    Thread.sleep(forTimeInterval: 1)
    // Down every second while the stream opens; no strip may come up without Info, and
    // Info leads it. Which way the first strip comes up depends on when the stream opens:
    // a Down while it is still opening opens Info on its own; a Down just after it opened
    // brings the transport bar with the tabs' titles closed — Info, Season 2, Up Next
    // (CI 2026-11-29, player-early-3). Either is right; then Info must open and hold its
    // Go to Show.
    let strip = app.collectionViews["AVInfoMenuCollection"]
    let tabs = strip.cells
    // Label match — AVKit sometimes exposes the action as a non-Button element while
    // the slow playlist is still opening (CI 2026-11-24).
    let goToShow = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Перейти к деталям")).firstMatch
    for step in 0..<20 {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 1)
      try shoot("player-early-\(step)")
      guard strip.exists, tabs.count > 0 else { continue }
      // A tab cell has no label of its own; its title is the text inside.
      let titles = tabs.allElementsBoundByIndex
        .sorted { $0.frame.minX < $1.frame.minX }
        .map { $0.staticTexts.firstMatch.label }
      XCTAssertEqual(titles.first, "Сведения", "a strip without Info leading came up at step \(step): \(titles)")
      if !goToShow.exists {
        // The titles are closed: Down takes focus to them, onto Info, which opens it.
        XCUIRemote.shared.press(.down)
      }
      XCTAssertTrue(goToShow.waitForExistence(timeout: 8),
                    "Info never opened its Go to Show (step \(step), tabs \(titles))\n\(app.debugDescription)")
      try shoot("player-early-info")
      return
    }
    XCTFail("the stream never opened")
  }

  /// *Go to Show* from the Info tab: the panel goes away first, then the title page comes —
  /// the Apple TV app's order. The panel must never sit over the page (Sasha, 2026-10-25).
  /// The shots after Select are the record; the test asserts the page arrived.
  func testGoToShowClosesThePanelFirst() throws {
    try openPlayer()
    let goToShow = app.buttons["Перейти к деталям"]
    for _ in 0..<4 where !goToShow.hasFocus {
      press(.down)
    }
    XCTAssertTrue(goToShow.hasFocus, "Go to Show never took focus\n\(app.debugDescription)")
    XCUIRemote.shared.press(.select)
    for frame in 0..<6 {
      try shoot("player-goto-\(frame)")
    }
    Thread.sleep(forTimeInterval: 2)
    try shoot("player-goto-page")
    XCTAssertFalse(app.collectionViews["AVInfoMenuCollection"].exists, "the player's strip is still up")
    XCTAssertTrue(app.buttons.matching(identifier: "piratic.hero.play").firstMatch.waitForExistence(timeout: 5),
                  "the title page never came")
  }

  /// Sidebar navigation (Settings › Navigation): Left while the film plays is AVKit's —
  /// back 10 s / scrubbing — never a way out into the app's sidebar over the picture
  /// (Sasha, 2026-12-21). Menu still leaves the player.
  func testLeftInThePlayerDoesNotOpenTheSidebar() throws {
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing",
                            "-PIRATICDetailFixture", "film",
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-PIRATICFixtureInTabs", "YES",
                            "-tvNavigationStyle", "sidebar",
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)",
                            "-AppleLocale", "ru_RU"]
    app.launch()
    let play = app.buttons.matching(identifier: "piratic.hero.play").firstMatch
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the fixture page never painted")
    Thread.sleep(forTimeInterval: 2)
    try shoot("sidebar-0-page")
    // The sidebar may hold focus at launch: over to the page, onto Play.
    for _ in 0..<4 where !play.hasFocus {
      XCUIRemote.shared.press(.right)
      Thread.sleep(forTimeInterval: 1)
    }
    XCTAssertTrue(play.hasFocus, "Play never took focus\n\(app.debugDescription)")
    XCUIRemote.shared.press(.select)
    Thread.sleep(forTimeInterval: 10)
    XCTAssertFalse(play.exists && play.isHittable, "the player never opened")
    try shoot("sidebar-1-player")
    let sidebarRow = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label IN %@", ["Watch Now", "Главное"])).firstMatch
    for step in 0..<3 {
      XCUIRemote.shared.press(.left)
      Thread.sleep(forTimeInterval: 1.5)
      try shoot("sidebar-2-after-left-\(step)")
      XCTAssertFalse(sidebarRow.exists && (sidebarRow.hasFocus || sidebarRow.isHittable),
                     "Left \(step + 1) opened the sidebar over the player\n\(app.debugDescription)")
    }
    // Menu: the controls away first if they are up, then the player itself.
    XCUIRemote.shared.press(.menu)
    Thread.sleep(forTimeInterval: 1.5)
    if !play.exists {
      XCUIRemote.shared.press(.menu)
    }
    XCTAssertTrue(play.waitForExistence(timeout: 8), "Menu did not leave the player")
    try shoot("sidebar-3-after-menu")
  }

  /// Closing credits on an episode with one after it (`-PIRATICFixtureCreditsAt`): Skip
  /// shows and waits — no countdown, no Up Next panel switching by itself — and a press
  /// goes to the next episode (Sasha, 2026-12-21, Dexter: Resurrection 2x07 on Apple TV).
  func testClosingCreditsShowSkipThatWaitsForAPress() throws {
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing",
                            "-PIRATICDetailFixture", "seasonStrip",
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-PIRATICFixtureCreditsAt", "15",
                            "-PIRATICMuted", "YES",
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)",
                            "-AppleLocale", "ru_RU"]
    app.launch()
    let play = app.buttons.matching(identifier: "piratic.hero.play").firstMatch
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the fixture page never painted")
    Thread.sleep(forTimeInterval: 2)
    XCUIRemote.shared.press(.select)

    // AVKit's contextual Skip is not in the app's accessibility tree: the probe says it.
    let probe = app.staticTexts["piratic.player.probe"]
    XCTAssertTrue(probe.waitForExistence(timeout: 60), "the player never opened")
    XCTAssertTrue(waitFor(90) { probe.label.contains("skip:credits") }, "no Skip on the credits: \(probe.label)")
    let episode = probe.label.split(separator: " ").first { $0.hasPrefix("e") && $0.contains("x") }
    try shoot("credits-skip-0-shown")
    // Well past any countdown: still offered, still this episode.
    Thread.sleep(forTimeInterval: 12)
    XCTAssertTrue(probe.label.contains("skip:credits"), "Skip went away by itself: \(probe.label)")
    XCTAssertTrue(episode.map { probe.label.contains($0) } ?? false, "the episode changed by itself: \(probe.label)")
    try shoot("credits-skip-1-waits")
    XCUIRemote.shared.press(.select)
    let playing = String(episode ?? "?")
    XCTAssertTrue(waitFor(30) { !probe.label.contains(playing) }, "Skip did not move on: \(probe.label)")
    try shoot("credits-skip-2-next-episode")
  }

  /// Polls once a second (an XCTest expectation on `self` trips Swift 6 sendability).
  private func waitFor(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if condition() { return true }
      Thread.sleep(forTimeInterval: 1)
    }
    return condition()
  }

  private func press(_ button: XCUIRemote.Button) {
    XCUIRemote.shared.press(button)
    Thread.sleep(forTimeInterval: 2)
  }

  /// `tools/slow-hls-server.py` answers `/ok` itself; it 302s other paths, `/slow.m3u8` after a sleep.
  /// A refused connection means the script is not running; do not hit `/slow.m3u8`.
  private func slowHLSIsListening() -> Bool {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:8765/ok")!)
    request.timeoutInterval = 1.5
    var ok = false
    let sem = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { _, response, _ in
      ok = response != nil
      sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + 2)
    return ok
  }

  // MARK: - Helpers

  private func openPlayer(extra: [String] = []) throws {
    app = XCUIApplication()
    app.launchArguments += extra
    app.launchArguments += ["-ui-testing",
                            "-PIRATICDetailFixture", "seasonStrip",
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)",
                            "-AppleLocale", "ru_RU"]
    app.launch()
    let play = app.buttons.matching(identifier: "piratic.hero.play").firstMatch
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the fixture page never painted")
    Thread.sleep(forTimeInterval: 2)
    XCUIRemote.shared.press(.select)
    openInfo()
  }

  private func openInfo() {
    // The sample stream takes a while to start, longer on a busy Mac; until it plays the
    // strip has Info alone and the walk below would be off by one.
    let probe = app.staticTexts["piratic.player.probe"]
    XCTAssertTrue(waitFor(90) {
      let parts = probe.exists ? probe.label.split(separator: " ") : []
      return parts.count >= 3 && parts[0] == "ready" && parts[1] == "playing" && (Int(parts[2]) ?? 0) >= 8
    }, "the stream never played")

    // AVKit's strip exists only once the stream is up and the controls show.
    let strip = app.collectionViews["AVInfoMenuCollection"]
    let deadline = Date().addingTimeInterval(60)
    while Date() < deadline, !strip.exists {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 2)
    }
    XCTAssertTrue(strip.exists, "the player never showed its tabs\n\(app.debugDescription)")
    // The first Down may show only the transport bar, the strip folded under it (tvOS 26.5);
    // Info is open once its own button is there — focus is then on the «Info» pill.
    let goToShow = app.buttons["Перейти к деталям"]
    for _ in 0..<4 where !goToShow.exists {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 2)
    }
    XCTAssertTrue(goToShow.exists, "Info never opened\n\(app.debugDescription)")
    Thread.sleep(forTimeInterval: 1)
  }

  private func shoot(_ name: String) throws {
    let screenshot = app.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    let dir = URL(fileURLWithPath: "/tmp/piratic-detail-shots", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try screenshot.pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
  }
}
#endif
