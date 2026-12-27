#if os(tvOS)
//
//  TVDetailPageUITests.swift
//  PiraticUITests
//
//  The detail page walked with the remote against the DEBUG fixtures
//  (`-PIRATICDetailFixture`, see `DetailFixture` in the app): no session, a stand-in
//  player that marks what it opens as watched.
//
//  Sasha's list of 2026-10-03:
//  - after watching the last episode from the hero's Play and coming back, *something*
//    has focus — the main button, which is now labelled Follow («Подписаться»);
//  - a series caught up on kino.pub with the next episode dated opens on Follow;
//  - Replay, when it leads, has the focus on opening and after the player too;
//  - episodes TMDB lists and kino.pub does not have: a lock, «Сегодня» … «3 дня назад»,
//    «Позже» (the screenshots are the check; the badge is drawn, not an element);
//  - a multi-version film has one Play («Смотреть»); Select opens Choose a
//    Version with the first row focused. Concerts still use version pills.
//
//  Runs in Russian so the labels are the ones Sasha reads. Screenshots go to the result
//  and to /tmp/piratic-detail-shots/, which CI prints into the job log.
//

import XCTest

final class TVDetailPageUITests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  // MARK: - Focus

  func testFollowHasFocusAfterWatchingTheLastEpisode() throws {
    launch("awaiting")
    try waitForFocus(on: "play", timeout: 20, "open")
    try shoot("awaiting-0-open")
    if control("follow").exists {
      XCTAssertGreaterThan(control("follow").frame.minX, control("play").frame.minX,
                           "Follow should not lead while S2E4 is still unwatched")
    }

    // Play opens S2E4; the stand-in player marks it watched to the end.
    XCUIRemote.shared.press(.select)
    let player = app.descendants(matching: .any).matching(identifier: "piratic.fixture.player").firstMatch
    XCTAssertTrue(player.waitForExistence(timeout: 10), "Play did not open the player")
    Thread.sleep(forTimeInterval: 1.0)
    try shoot("awaiting-1-player")

    // Back: everything is watched and S2E5 has a date, so Follow leads the row.
    // The player is a cover, so UIKit restores Play (Sasha, 2026-12-01: no
    // reclaim loop). Left from restored Play is Follow.
    XCUIRemote.shared.press(.menu)
    try waitForFocus(on: "play", timeout: 10, "back from the player")
    if control("follow").exists, !focused("follow").exists {
      XCUIRemote.shared.press(.left)
      Thread.sleep(forTimeInterval: 0.6)
    }
    try waitForFocus(on: "follow", timeout: 8, "Follow after catching up")
    try shoot("awaiting-2-back")
    XCTAssertTrue(control("follow").label.contains("Подписаться"), control("follow").label)
    XCTAssertLessThan(control("follow").frame.minX, control("play").frame.minX,
                      "Follow should lead the row")

    // And it stays there: nothing takes it back a moment later.
    Thread.sleep(forTimeInterval: 2.0)
    XCTAssertTrue(focused("follow").exists, "focus left Follow: \(focusedDescription)")
    try shoot("awaiting-3-settled")
  }

  func testCaughtUpSeriesOpensOnFollow() throws {
    launch("missing")
    try waitForFocus(on: "follow", timeout: 20, "open")
    XCTAssertTrue(control("follow").label.contains("Подписаться"), control("follow").label)
    try shoot("missing-0-open")
  }

  /// Replay leading is still the main button: focus on opening, and again after the player.
  func testReplayHasFocusOnOpeningAndAfterThePlayer() throws {
    launch("rewatch")
    try waitForFocus(on: "play", timeout: 20, "open")
    try shoot("rewatch-0-open")

    XCUIRemote.shared.press(.select)
    let player = app.descendants(matching: .any).matching(identifier: "piratic.fixture.player").firstMatch
    XCTAssertTrue(player.waitForExistence(timeout: 10), "Replay did not open the player")
    Thread.sleep(forTimeInterval: 1.0)

    XCUIRemote.shared.press(.menu)
    try waitForFocus(on: "play", timeout: 10, "back from the player")
    Thread.sleep(forTimeInterval: 2.0)
    XCTAssertTrue(focused("play").exists, "focus left Replay: \(focusedDescription)")
    try shoot("rewatch-1-back")
  }

  /// The checkmark (Sasha, 2026-12-27): watched, it is in «…» as «Убрать просмотр»; back in
  /// the row, its long press asks «Отметить просмотр?» with short answers, no season named
  /// where there is one; all marked, it leaves for «…» and focus goes with it.
  func testCheckmarkMenuAndItsWayIntoMore() throws {
    launch("rewatch")
    try waitForFocus(on: "play", timeout: 20, "open")
    XCTAssertFalse(control("markWatched").exists, "a watched series keeps no checkmark in the row")

    try move(.right, to: "more")
    XCUIRemote.shared.press(.select)
    try press(row: "Убрать просмотр")
    XCTAssertTrue(control("markWatched").waitForExistence(timeout: 5), "the checkmark did not come back")
    Thread.sleep(forTimeInterval: 1.0)
    XCTAssertTrue(control("markWatched").exists, "the refetch brought the marks back")

    try move(.left, to: "markWatched")
    XCUIRemote.shared.press(.select, forDuration: 1.2)
    XCTAssertTrue(row("1 серия").waitForExistence(timeout: 5))
    XCTAssertTrue(row("Все серии (3)").exists)
    XCTAssertFalse(app.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH 'Весь'")).firstMatch.exists, "one season is not named")
    try shoot("checkmark-0-menu")
    try press(row: "Все серии (3)")
    try waitForFocus(on: "more", timeout: 5, "the checkmark left")
    XCTAssertFalse(control("markWatched").exists)
    Thread.sleep(forTimeInterval: 1.5)
    XCTAssertTrue(focused("more").exists, "focus left More: \(focusedDescription)")
    try shoot("checkmark-1-more")
  }

  /// A film's checkmark is one press, no menu; focus goes into «…» with it.
  func testFilmCheckmarkTakesFocusIntoMore() throws {
    launch("film")
    try waitForFocus(on: "play", timeout: 20, "open")
    try move(.right, to: "markWatched")
    XCUIRemote.shared.press(.select)
    try waitForFocus(on: "more", timeout: 5, "the film's checkmark left")
    Thread.sleep(forTimeInterval: 1.5)
    XCTAssertTrue(focused("more").exists, "focus left More: \(focusedDescription)")
    try shoot("checkmark-3-film-more")

    // The device keeps the mark after the app is closed: left on, the next run would open
    // the film with no checkmark.
    XCUIRemote.shared.press(.select)
    try press(row: "Убрать просмотр")
    XCTAssertTrue(control("markWatched").waitForExistence(timeout: 5), "the checkmark did not come back")
  }

  /// Opened in the middle of a season of several: this one, up to it, the season, all.
  func testCheckmarkMenuInTheMiddleOfASeason() throws {
    launch("seasonStrip")
    try waitForFocus(on: "play", timeout: 20, "open")
    try move(.right, to: "markWatched")
    XCUIRemote.shared.press(.select, forDuration: 1.2)
    XCTAssertTrue(row("Весь", prefix: true).waitForExistence(timeout: 5))
    try shoot("checkmark-2-seasons")
  }

  private func row(_ label: String, prefix: Bool = false) -> XCUIElement {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: prefix ? "label BEGINSWITH %@" : "label == %@", label)).firstMatch
  }

  private func move(_ way: XCUIRemote.Button, to id: String) throws {
    for _ in 0..<8 where !focused(id).exists {
      XCUIRemote.shared.press(way)
      Thread.sleep(forTimeInterval: 0.4)
    }
    try waitForFocus(on: id, timeout: 3, "walk to \(id)")
  }

  /// Walks the open menu down to the row and presses it.
  private func press(row label: String) throws {
    XCTAssertTrue(row(label).waitForExistence(timeout: 5), "no «\(label)» in the menu")
    // The menu's focus is on the cell, which has no label; the text is inside it.
    let picked = app.cells.matching(NSPredicate(format: "hasFocus == true"))
      .containing(NSPredicate(format: "label == %@", label)).firstMatch
    for _ in 0..<8 where !picked.exists {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 0.4)
    }
    XCTAssertTrue(picked.exists, "«\(label)» cannot be reached: \(focusedDescription)")
    XCUIRemote.shared.press(.select)
  }

  /// Menu from the trailer brings focus back to Trailer, not to the first button of the
  /// row (Sasha, 2026-11-22). The main player still hands focus back to Play.
  func testTrailerKeepsFocusAfterThePlayer() throws {
    launch("concert")
    try waitForFocus(on: "play", timeout: 20, "open")
    for _ in 0..<3 where !focused("trailer").exists {
      XCUIRemote.shared.press(.right)
      Thread.sleep(forTimeInterval: 0.8)
    }
    try waitForFocus(on: "trailer", timeout: 5, "right to the trailer")

    XCUIRemote.shared.press(.select)
    let player = app.descendants(matching: .any).matching(identifier: "piratic.fixture.player").firstMatch
    XCTAssertTrue(player.waitForExistence(timeout: 10), "Trailer did not open the player")
    Thread.sleep(forTimeInterval: 1.0)

    XCUIRemote.shared.press(.menu)
    try waitForFocus(on: "trailer", timeout: 10, "back from the trailer")
    Thread.sleep(forTimeInterval: 2.0)
    XCTAssertTrue(focused("trailer").exists, "focus left Trailer: \(focusedDescription)")
    try shoot("trailer-1-back")
  }

  // MARK: - Episodes kino.pub does not have

  func testMissingEpisodesInTheRail() throws {
    launch("missing")
    try waitForFocus(on: "follow", timeout: 20, "open")

    // Down into the episodes; the rail opens on the last one kino.pub has (E2).
    XCUIRemote.shared.press(.down)
    Thread.sleep(forTimeInterval: 1.5)
    XCTAssertFalse(anyHeroControlHasFocus, "Down did not leave the hero: \(focusedDescription)")
    try shoot("missing-1-rail")

    // E3 (aired long ago: nothing in the corner), E4–E7 (3 days ago … today), E8 (in two days),
    // E9 (in twenty), E10 (undated: «Позже»).
    for step in 1...8 {
      XCUIRemote.shared.press(.right)
      Thread.sleep(forTimeInterval: 0.9)
      try shoot("missing-2-right-\(step)")
    }

    // Select: E9 is ahead (a clock, the date), E5 aired two days
    // ago and Кинопаб does not have it: «Где смотреть» opens, and Menu returns to the card.
    XCUIRemote.shared.press(.left)
    Thread.sleep(forTimeInterval: 0.9)
    XCUIRemote.shared.press(.select)
    Thread.sleep(forTimeInterval: 0.4)
    try shoot("missing-3-toast-ahead")
    Thread.sleep(forTimeInterval: 2.5)
    for _ in 1...4 {
      XCUIRemote.shared.press(.left)
      Thread.sleep(forTimeInterval: 0.7)
    }
    XCUIRemote.shared.press(.select)
    XCTAssertTrue(app.staticTexts["Где смотреть"].firstMatch.waitForExistence(timeout: 5),
                  "Select on an aired episode did not open «Где смотреть»: \(focusedDescription)")
    Thread.sleep(forTimeInterval: 1.5)
    try shoot("missing-4-where-to-watch")
    XCUIRemote.shared.press(.menu)
    Thread.sleep(forTimeInterval: 1.5)
    XCTAssertFalse(anyHeroControlHasFocus, "Menu did not return to the episode: \(focusedDescription)")
    try shoot("missing-5-back")
  }

  // MARK: - Versions of one film

  func testMultiVersionFilmOpensChooserFromSinglePlay() throws {
    launch("versions")
    try waitForFocus(on: "play", timeout: 20, "open")
    XCTAssertTrue(control("play").label.contains("Смотреть"), control("play").label)
    XCTAssertFalse(control("playAlternate").exists, "multi-version film: one Play, not pills")
    try shoot("versions-0-open")

    XCUIRemote.shared.press(.select)
    let first = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@", "piratic.versionPicker."))
      .firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 5), "Choose a Version sheet did not appear")
    try shoot("versions-1-sheet")
  }

  /// Select on the synopsis opens the info card over the hero, headed by the film's name alone:
  /// no «Информация» over it (the section of that name further down stays).
  func testFilmSynopsisOpensInfoCard() throws {
    launch("film")
    try waitForFocus(on: "play", timeout: 20, "info-open")
    XCUIRemote.shared.press(.up)
    let plot = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == %@ AND hasFocus == true", "hero.plot"))
      .firstMatch
    XCTAssertTrue(plot.waitForExistence(timeout: 3), "Up from Play did not land on the synopsis: \(focusedDescription)")
    XCUIRemote.shared.press(.select)
    let information = app.staticTexts.matching(NSPredicate(format: "label == %@", "Информация"))
    XCTAssertTrue(information.firstMatch.waitForExistence(timeout: 5), "info card did not appear")
    XCTAssertEqual(information.count, 1, "«Информация» heads the card as well as its section")
    Thread.sleep(forTimeInterval: 0.6)
    try shoot("info-1-sheet")
  }

  /// An episode's Info (Sasha, 2026-12-27): no switches over it, the frames take focus, open
  /// full screen, and Menu comes back to the same frame. A guest's page from TMDB: the
  /// fixtures have no episode frames.
  func testEpisodeInfoFramesOpenFullScreen() throws {
    try launchEpisodeInfo()
    let frame = app.descendants(matching: .any).matching(identifier: "piratic.info.frame.0").firstMatch
    guard frame.waitForExistence(timeout: 60) else { throw XCTSkip("TMDB sent no frames") }
    XCTAssertFalse(app.segmentedControls.firstMatch.exists, "a switch over the Info")
    Thread.sleep(forTimeInterval: 2)
    try shoot("episode-info-0-open")

    XCUIRemote.shared.press(.down)
    XCTAssertTrue(waitForInfoFrame(0), "Down did not reach the frames: \(focusedDescription)")
    XCUIRemote.shared.press(.right)
    XCTAssertTrue(waitForInfoFrame(1), "Right did not reach the second frame: \(focusedDescription)")
    try shoot("episode-info-1-frame")

    XCUIRemote.shared.press(.select)
    let page = app.descendants(matching: .any).matching(identifier: "piratic.viewer.page").firstMatch
    XCTAssertTrue(page.waitForExistence(timeout: 5), "the frame did not open")
    Thread.sleep(forTimeInterval: 1.5)
    try shoot("episode-info-2-gallery")
    let opened = page.label
    XCUIRemote.shared.press(.right)
    Thread.sleep(forTimeInterval: 1)
    XCTAssertNotEqual(page.label, opened, "Right did not turn the page")

    XCUIRemote.shared.press(.menu)
    XCTAssertTrue(waitForInfoFrame(1), "Menu did not come back to the frame: \(focusedDescription)")
    try shoot("episode-info-3-back")

    // The series' plot is a few presses down, not under every comment.
    let series = app.staticTexts["Сериал"].firstMatch
    let screen = app.frame.insetBy(dx: 0, dy: 60)
    for _ in 0..<6 where !(series.exists && screen.contains(series.frame)) {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 0.6)
    }
    XCTAssertTrue(series.exists && screen.contains(series.frame), "the series' plot is out of reach")
    try shoot("episode-info-4-series")

    // Into the comments and back up: nothing in between holds the focus.
    for _ in 0..<6 { XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.4) }
    try shoot("episode-info-4-comments")
    for _ in 0..<14 { XCUIRemote.shared.press(.up); Thread.sleep(forTimeInterval: 0.4) }
    try shoot("episode-info-5-top")
    XCUIRemote.shared.press(.menu)
    XCTAssertTrue(frame.waitForNonExistence(timeout: 5), "Menu did not close the Info")
  }

  /// A season's Info: no switches either, the last block pages to its end.
  func testSeasonInfoHasNoSwitches() throws {
    try launchEpisodeInfo(extra: ["-PIRATICOpenInfoTab", "season"])
    let frame = app.descendants(matching: .any).matching(identifier: "piratic.info.frame.0").firstMatch
    guard frame.waitForExistence(timeout: 90) else { throw XCTSkip("TMDB sent no posters") }
    XCTAssertFalse(app.segmentedControls.firstMatch.exists, "a switch over the Info")
    Thread.sleep(forTimeInterval: 2)
    try shoot("season-info-0-open")
    XCUIRemote.shared.press(.down)
    XCTAssertTrue(waitForInfoFrame(0), "Down did not reach the posters: \(focusedDescription)")
    try shoot("season-info-1-poster")
    for _ in 0..<8 { XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.4) }
    try shoot("season-info-2-end")
  }

  private func launchEpisodeInfo(extra: [String] = []) throws {
    app = XCUIApplication()
    app.launchArguments += extra
    app.launchArguments += ["-ui-testing",
                            "-PIRATICOpenTMDB", "tv/108545:2024:3 Body Problem",
                            "-PIRATICOpenEpisodeInfo", "1",
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)",
                            "-AppleLocale", "ru_RU"]
    app.launch()
  }

  /// Focused and whole on the screen: the popup once scrolled the focused frame out of itself.
  private func waitForInfoFrame(_ index: Int) -> Bool {
    let frame = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == %@ AND hasFocus == true", "piratic.info.frame.\(index)"))
      .firstMatch
    guard frame.waitForExistence(timeout: 5) else { return false }
    Thread.sleep(forTimeInterval: 0.6)
    // The panel's 60 pt margin, less what the lift adds.
    return app.frame.insetBy(dx: 40, dy: 40).contains(frame.frame)
  }

  /// Unnamed multi-version film: still one Play; the sheet lists Version 1…N.
  func testUnnamedMultiVersionFilmUsesSinglePlay() throws {
    launch("versionsUnnamed")
    try waitForFocus(on: "play", timeout: 20, "open")
    XCTAssertTrue(control("play").label.contains("Смотреть"), control("play").label)
    XCTAssertFalse(control("playAlternate").exists)
    XCTAssertFalse(control("playThird").exists)
    XCTAssertFalse(control("moreVersions").exists)
    try shoot("versions-unnamed-0-open")
  }

  /// A concert with a trailer: the show, a 33-minute set and three songs, the first song
  /// watched. The main video leads, then Trailer, then the extras: Концерт · Трейлер ·
  /// Don't Look Down · «+ ещё 2». The watched song has no pill. «+ ещё 2» takes focus down to
  /// the «Видео» rail, onto the first extra without a pill. The runtime in the metadata row is
  /// the focused video's (the screenshots are the check: 1ч 26м on opening, 33м on the set).
  func testConcertMoreVideosTakesFocusToTheRail() throws {
    launch("concert")
    try waitForFocus(on: "play", timeout: 20, "open")
    XCTAssertTrue(control("play").label.contains("Концерт"), control("play").label)
    XCTAssertTrue(control("playAlternate").label.contains("Don't Look Down"), control("playAlternate").label)
    XCTAssertTrue(control("moreVersions").label.localizedCaseInsensitiveContains("ещё 2"),
                  control("moreVersions").label)
    XCTAssertLessThan(control("trailer").frame.minX, control("playAlternate").frame.minX,
                      "Trailer follows the main video, before the extras")
    XCTAssertGreaterThan(control("trailer").frame.minX, control("play").frame.minX)
    XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Wherever")).firstMatch.exists,
                   "a watched song keeps no pill")
    try shoot("concert-0-open")

    XCUIRemote.shared.press(.right)
    XCUIRemote.shared.press(.right)
    try waitForFocus(on: "playAlternate", timeout: 5, "Right ×2")
    try shoot("concert-1-set-runtime")

    XCUIRemote.shared.press(.right)
    try waitForFocus(on: "moreVersions", timeout: 5, "Right")
    XCUIRemote.shared.press(.select)
    Thread.sleep(forTimeInterval: 1.5)
    XCTAssertFalse(focused("moreVersions").exists, "focus stayed on «+ ещё»: \(focusedDescription)")
    // «Counting Stars», the first choice with no pill of its own.
    XCTAssertTrue(focusedDescription.contains("piratic.rail.item.99000094"), focusedDescription)
    try shoot("concert-2-rail")

    // Under the videos, the setlist: a card per song. One Down is not always enough when
    // another rail sits between «Видео» and the setlist — keep walking until a track.
    var onTrack = focusedDescription.contains("piratic.track.")
    for _ in 0..<6 where !onTrack {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 0.8)
      onTrack = focusedDescription.contains("piratic.track.")
    }
    XCTAssertTrue(onTrack, "Down from the videos never reached the setlist: \(focusedDescription)")
    try shoot("concert-3-setlist")
  }

  /// Down from the hero lands on the episode Play stands for, on screen, including
  /// the second time, after Menu has returned to the hero.
  ///
  /// The numbered season rail is the one on screen.
  /// This fixture's Play is S2E4.
  func testSeasonRailDownKeepsFocusOnScreen() throws {
    launch("seasonStrip")
    try waitForFocus(on: "play", timeout: 20, "open")
    try shoot("rail-0-hero")
    let entry = "piratic.rail.item.\(9_900_008 * 1000 + 204)"
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: entry)
                    .firstMatch.waitForExistence(timeout: 15),
                  "S2E4 never appeared on the rail: \(focusedDescription)")

    XCUIRemote.shared.press(.down)
    Thread.sleep(forTimeInterval: 1.4)
    try shoot("rail-1-down")
    let first = try requireOnScreenFocus("first down")
    XCTAssertEqual(first.identifier, entry, "first down: \(focusedDescription)")

    XCUIRemote.shared.press(.menu)
    Thread.sleep(forTimeInterval: 1.2)
    try shoot("rail-2-menu")
    XCTAssertTrue(anyHeroControlHasFocus, "menu did not return to the hero: \(focusedDescription)")
    let play = control("play")
    XCTAssertGreaterThan(play.frame.maxY, 80, "hero is above the screen: \(play.frame)")
    XCTAssertLessThan(play.frame.minY, app.frame.height - 80, "hero is below the screen: \(play.frame)")

    XCUIRemote.shared.press(.down)
    Thread.sleep(forTimeInterval: 1.4)
    try shoot("rail-3-down-again")
    let second = try requireOnScreenFocus("second down")
    XCTAssertEqual(second.identifier, entry, "second down: \(focusedDescription)")
  }

  /// Down from the episodes reaches the shelves under them and keeps going to the
  /// bottom of the page, every stop on screen, and Up comes all the way back. The dead
  /// end of 2026-11-05: past the episodes the page stopped scrolling at Similar, and
  /// focus walked on below the screen. Shots carry the focus overlay
  /// (`-PIRATICFocusDebug`).
  func testSeasonRailDownReachesTheBottomOfThePage() throws {
    try walkToTheBottomAndBack("awaiting", leavesRail: true)
  }

  /// The same walk with no season rail on the page — the control for the one above.
  func testFilmDownReachesTheBottomOfThePage() throws {
    try walkToTheBottomAndBack("film", leavesRail: false)
  }

  private func walkToTheBottomAndBack(_ fixture: String, leavesRail: Bool) throws {
    launch(fixture, extra: ["-PIRATICFocusDebug", "YES"])
    try waitForFocus(on: "play", timeout: 20, "open")

    var previous = ""
    var stops = 0
    for step in 1...14 {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 1.2)
      try shoot("\(fixture)-down-\(step)")
      let item = try requireOnScreenFocus("\(fixture) down \(step)")
      if item.identifier == previous { break }
      previous = item.identifier
      stops += 1
    }
    if leavesRail {
      let stillOnRail = previous.hasPrefix("piratic.rail.item.")
        || previous.hasPrefix("piratic.season.")
      XCTAssertFalse(stillOnRail, "Down never left the season rail")
    }
    XCTAssertGreaterThan(stops, 2, "Down stopped after \(stops) moves: \(focusedDescription)")

    let hero = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier CONTAINS 'hero.' AND hasFocus == true"))
      .firstMatch
    // Up also stops on the titles that open their row, at most one a row; Down passes them.
    for step in 1...(stops * 2 + 2) {
      XCUIRemote.shared.press(.up)
      Thread.sleep(forTimeInterval: 1.0)
      _ = try requireOnScreenFocus("\(fixture) up \(step)")
      if hero.exists { break }
    }
    try shoot("\(fixture)-back-up")
    XCTAssertTrue(hero.exists, "Up never got back to the hero: \(focusedDescription)")
  }

  /// Focus must be a view the screen actually shows. An off-screen platter still
  /// reports hasFocus, which is the dead end.
  private func requireOnScreenFocus(_ moment: String) throws -> XCUIElement {
    let focused = app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasFocus == true"))
      .allElementsBoundByIndex
    guard let item = focused.first else {
      try shoot("no-focus-\(moment.replacingOccurrences(of: " ", with: "-"))")
      XCTFail("\(moment): nothing focused")
      throw NoFocus()
    }
    let screen = app.frame
    let onScreen = item.frame.minY >= -8 && item.frame.minY < screen.height - 48
      && item.frame.maxY > 48
    if !onScreen {
      try shoot("offscreen-\(moment.replacingOccurrences(of: " ", with: "-"))")
    }
    XCTAssertTrue(onScreen, "\(moment): focus at \(item.frame) on \(screen) — \(focusedDescription)")
    return item
  }

  // MARK: - Helpers

  private func launch(_ fixture: String, extra: [String] = []) {
    app = XCUIApplication()
    app.launchArguments += extra
    app.launchArguments += ["-ui-testing",
                            "-PIRATICDetailFixture", fixture,
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)",
                            "-AppleLocale", "ru_RU",
                            "-UIFocusLoggingEnabled", "YES"]
    app.launch()
  }

  /// The hero control by id — the button itself, in case SwiftUI also hands the
  /// identifier to a wrapper around it.
  private func control(_ id: String) -> XCUIElement {
    let identifier = "piratic.hero.\(id)"
    let button = app.buttons.matching(identifier: identifier).firstMatch
    return button.exists ? button : app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  /// That control, only while it has focus.
  private func focused(_ id: String) -> XCUIElement {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == %@ AND hasFocus == true", "piratic.hero.\(id)"))
      .firstMatch
  }

  private var anyHeroControlHasFocus: Bool {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "piratic.hero."))
      .firstMatch.exists
  }

  /// What has focus right now, for failure messages.
  private var focusedDescription: String {
    let focused = app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasFocus == true"))
      .allElementsBoundByIndex
    guard !focused.isEmpty else { return "nothing" }
    return focused.map { "\($0.elementType.rawValue) '\($0.identifier)' '\($0.label)'" }
      .joined(separator: ", ")
  }

  private struct NoFocus: Error {}

  private func waitForFocus(on id: String, timeout: TimeInterval, _ moment: String) throws {
    let landed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"),
                                           object: focused(id))
    guard XCTWaiter().wait(for: [landed], timeout: timeout) == .completed else {
      try shoot("no-focus-\(moment.replacingOccurrences(of: " ", with: "-"))")
      XCTFail("\(moment): \(id) does not have focus — focused: \(focusedDescription)")
      throw NoFocus()
    }
    // Let the focus animation settle before a screenshot.
    Thread.sleep(forTimeInterval: 0.6)
  }

  private func shoot(_ name: String) throws {
    let screenshot = app.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = "detail-\(name)"
    attachment.lifetime = .keepAlways
    add(attachment)
    let dir = URL(fileURLWithPath: "/tmp/piratic-detail-shots", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try screenshot.pngRepresentation.write(to: dir.appendingPathComponent("detail-\(name).png"))
  }
}
#endif
