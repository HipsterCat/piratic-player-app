//
//  LaunchUITests.swift
//  PiraticUITests
//
//  What a UI test can honestly assert on a runner that is not signed in.
//
//  A CI simulator has no kino.pub session — `DevSessionMirror` only seeds one from a
//  developer's own machine — so anything past the auth screen is out of reach here. What
//  is reachable is the most valuable regression there is on tvOS: **the app launches, and
//  it does not sit on a black screen.** Both of those have broken before.
//
//  Focus behaviour is deliberately not asserted in CI. It needs content, and a
//  screenshot cannot show whether a landing felt right; that stays a device check.
//
//  Local hig Watch Now shots (DEBUG scheme arguments — `simctl ui appearance` is
//  unsupported on this tvOS runtime):
//    -PIRATICForceColorScheme light
//    -PIRATICForceColorScheme dark
//    -PIRATICFocusFirstPoster          // unproven steal; hig frames use WatchNowHigShotsUITests
//  Poster cells: accessibilityIdentifier `piratic.poster.{id}` (cell + TVPosterView).
//  Local hig capture (skips without ~/.kinopub-dev-session.json):
//    WatchNowHigShotsUITests — XCUIRemote .down until a poster hasFocus.
//

import Network
import XCTest

/// UI tests run *inside* the simulator. `NSHomeDirectory()` is the sandbox, not
/// `/Users/sasha`. `SIMULATOR_HOST_HOME` is the Mac home (the same var
/// `DevSessionMirror` uses in the app). The *app* under test still needs
/// `KINOPUB_DEV_SESSION` — testmanagerd strips `SIMULATOR_HOST_HOME` from it.
enum UITestDevSession {
  static var filePath: String {
    let hostHome = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"]
      ?? NSHomeDirectory()
    return hostHome + "/.kinopub-dev-session.json"
  }

  static var json: String? {
    try? String(contentsOfFile: filePath, encoding: .utf8)
  }
}

final class LaunchUITests: XCTestCase {

  /// Settings › Integrations: every service is listed, and a service's own page turns it
  /// off and on. The switch is put back, since the simulator keeps it.
  @MainActor
  func testIntegrationsListAndSwitch() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-PIRATICDetailFixture", "integrations", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    #if os(tvOS)
    app.launchArguments[1] = "developer"
    app.launchArguments += ["-PIRATICSettingsPage", "dataSources", "-featureFlag.addonsByLink", "YES"]
    #endif
    app.launch()
    #if os(tvOS)
    let remote = XCUIRemote.shared
    func isFocused(_ text: String) -> Bool {
      app.descendants(matching: .any)
        .matching(NSPredicate(format: "hasFocus == YES AND label CONTAINS %@", text)).firstMatch.exists
    }
    func walkDown(to text: String, limit: Int) -> Bool {
      for _ in 0..<limit {
        if isFocused(text) { return true }
        remote.press(.down)
      }
      return isFocused(text)
    }
    let first = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS 'Trakt'")).firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 20))
    Thread.sleep(forTimeInterval: 2)
    try shoot(app, "integrations-tv-list")
    XCTAssertTrue(walkDown(to: "Яндекс", limit: 45), "no Yandex row in the list")
    remote.press(.select)
    Thread.sleep(forTimeInterval: 2)
    XCTAssertTrue(walkDown(to: "Оценки и отзывы", limit: 8), "no switch on Yandex's page")
    try shoot(app, "integrations-tv-yandex-on")
    let off = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS 'Выкл.' OR value CONTAINS 'Выкл.'")).firstMatch
    XCTAssertFalse(off.exists)
    remote.press(.select)
    let turnedOff = off.waitForExistence(timeout: 5)
    try shoot(app, "integrations-tv-yandex-off")
    XCTAssertTrue(turnedOff, "the switch did not turn Yandex off")
    remote.press(.select)
    XCTAssertTrue(off.waitForNonExistence(timeout: 5))
    remote.press(.menu)
    Thread.sleep(forTimeInterval: 1)
    XCTAssertTrue(walkDown(to: "Добавить по ссылке", limit: 45), "no way to add a plugin")
    try shoot(app, "plugins-tv-1-list")
    remote.press(.select)
    Thread.sleep(forTimeInterval: 2)
    try shoot(app, "plugins-tv-2-link")
    #else
    let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Яндекс'")).firstMatch
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Trakt'")).firstMatch
      .waitForExistence(timeout: 20))
    try shoot(app, "integrations-ios-list")
    for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp() }
    XCTAssertTrue(row.isHittable, "no Yandex row in the list")
    try shoot(app, "integrations-ios-list-end")
    row.tap()
    let toggle = app.switches["Оценки и отзывы"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "1")
    let knob = toggle.switches.firstMatch
    (knob.exists ? knob : toggle).tap()
    try shoot(app, "integrations-ios-yandex-off")
    XCTAssertEqual(toggle.value as? String, "0")
    (knob.exists ? knob : toggle).tap()
    XCTAssertEqual(toggle.value as? String, "1")
    #endif
  }

  /// Settings › Network › «Тест соединения»: a guest's run on the real network, then a made-up
  /// account on the slower server, where one press chooses the other and nothing is sent.
  @MainActor
  func testConnectionTest() throws {
    for (servers, name) in [("NO", "guest"), ("YES", "choose")] {
      let app = XCUIApplication()
      app.launchArguments = ["-PIRATICConnectionTestServers", servers, "-PIRATICNoWhatsNew", "YES",
                             "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
      #if os(tvOS)
      app.launchArguments += ["-PIRATICInitialTab", "settings", "-PIRATICSettingsPage", "server"]
      #else
      app.launchArguments += ["-PIRATICDetailFixture", "networkSettings"]
      #endif
      app.launch()
      func element(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
      }
      func press(_ text: String) {
        #if os(tvOS)
        for _ in 0..<12 where !hasFocus(text) {
          XCUIRemote.shared.press(.down)
          Thread.sleep(forTimeInterval: 0.7)
        }
        XCTAssertTrue(hasFocus(text), "never reached \(text)")
        XCUIRemote.shared.press(.select)
        #else
        app.buttons[text].firstMatch.tap()
        #endif
      }
      #if os(tvOS)
      func hasFocus(_ text: String) -> Bool {
        app.descendants(matching: .any)
          .matching(NSPredicate(format: "hasFocus == YES AND label CONTAINS %@", text)).firstMatch.exists
      }
      #endif
      XCTAssertTrue(element("Проверить соединение").waitForExistence(timeout: 30))
      Thread.sleep(forTimeInterval: 3)
      press("Проверить соединение")
      let hint = app.descendants(matching: .any).matching(NSPredicate(
        format: "label CONTAINS 'для вас быстрее' OR label CONTAINS 'подходят оба' OR label CONTAINS 'серверами видео' OR label CONTAINS 'Ни один сервер'")).firstMatch
      XCTAssertTrue(hint.waitForExistence(timeout: 150), "no word on the servers")
      Thread.sleep(forTimeInterval: 1)
      try shoot(app, "connection-\(name)")
      #if os(tvOS)
      XCTAssertTrue(hasFocus("Проверить соединение"), "focus left the button while rows filled")
      #endif
      if servers == "YES" {
        press("Выбрать «Нидерланды»")
        XCTAssertTrue(element("вам подходит, менять").waitForExistence(timeout: 5))
        XCTAssertFalse(element("Выбрать «Нидерланды»").exists)
        Thread.sleep(forTimeInterval: 1)
        try shoot(app, "connection-chosen")
        #if os(tvOS)
        XCTAssertTrue(hasFocus("Сервер видео, Россия"), "focus was lost with the button")
        #endif
      }
      app.terminate()
    }
  }

  #if os(iOS)
  /// Settings › Downloads: one best dub, or all of them in the chosen languages.
  @MainActor
  func testDownloadsTakeOneDubOrAll() throws {
    for (best, name) in [("YES", "best"), ("NO", "all")] {
      let app = XCUIApplication()
      app.launchArguments = ["-PIRATICDetailFixture", "downloadsSettings", "-downloads.onlyBestTrack", best,
                             "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
      app.launch()
      let row = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label CONTAINS 'Озвучки и субтитры'")).firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 20))
      let languages = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Языки'")).firstMatch
      XCTAssertEqual(languages.exists, best == "NO")
      try shoot(app, "downloads-settings-\(name)")
      app.terminate()
    }
  }

  /// Settings › Integrations › «Добавить по ссылке»: the whole way, from a link to a plugin
  /// connected and disconnected, against a plugin this test serves itself.
  @MainActor
  func testPluginByLink() throws {
    let server = try PluginServer(manifest: """
      {"id": "org.example.shelf", "version": "1.0.0", "name": "Моя полка",
       "description": "Фильмы и сериалы с домашнего сервера", "types": ["movie", "series"],
       "idPrefixes": ["tt"], "resources": ["stream", "player"], "catalogs": []}
      """)
    defer { withExtendedLifetime(server) {} }
    let app = XCUIApplication()
    app.launchArguments = ["-PIRATICDetailFixture", "integrations", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
                           "-featureFlag.addonsByLink", "YES"]
    app.launch()
    let add = app.buttons["Добавить по ссылке…"].firstMatch
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Trakt'")).firstMatch
      .waitForExistence(timeout: 20))
    for _ in 0..<12 where !(add.exists && add.isHittable) { app.swipeUp() }
    XCTAssertTrue(add.isHittable, "no way to add a plugin")
    try shoot(app, "plugins-1-list")
    add.tap()

    let field = app.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("http://localhost:\(server.port)/nothing")
    app.buttons["Проверить"].firstMatch.tap()
    let refusal = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'не ссылка на плагин'")).firstMatch
    XCTAssertTrue(refusal.waitForExistence(timeout: 5))
    try shoot(app, "plugins-2-refused")
    // At the end of the link, not in its middle.
    field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "nothing".count) + "manifest.json")
    app.buttons["Проверить"].firstMatch.tap()
    let connect = app.buttons["Подключить"].firstMatch
    XCTAssertTrue(connect.waitForExistence(timeout: 10))
    try shoot(app, "plugins-3-found")
    connect.tap()
    let unsaved = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'не смогло сохранить'")).firstMatch
    if unsaved.waitForExistence(timeout: 2) {
      throw XCTSkip("an unsigned build (CI) has no Keychain to keep the link in")
    }

    let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Моя полка'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5), "the plugin is not in the list")
    try shoot(app, "plugins-4-connected")
    row.tap()
    let disconnect = app.buttons["Отключить…"].firstMatch
    XCTAssertTrue(disconnect.waitForExistence(timeout: 5))
    try shoot(app, "plugins-5-page")
    disconnect.tap()
    app.buttons["Отключить"].firstMatch.tap()
    XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    XCTAssertTrue(add.waitForExistence(timeout: 5), "the page of a plugin that left is still there")
  }

  /// Answers every request with one plugin's `manifest.json`.
  private final class PluginServer {
    private let listener: NWListener
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init(manifest: String) throws {
      listener = try NWListener(using: .tcp, on: .any)
      let body = Data(manifest.utf8)
      let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
      listener.newConnectionHandler = { connection in
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
          connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
      }
      let ready = DispatchSemaphore(value: 0)
      listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
      listener.start(queue: .global())
      _ = ready.wait(timeout: .now() + 5)
    }

    deinit { listener.cancel() }
  }
  #endif

  /// To the result, and to the folder CI publishes on `refs/ci-shots`.
  @MainActor
  private func shoot(_ app: XCUIApplication, _ name: String) throws {
    let screenshot = app.screenshot()
    let shot = XCTAttachment(screenshot: screenshot)
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
    let dir = URL(fileURLWithPath: "/tmp/piratic-detail-shots", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try screenshot.pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
  }

  #if os(iOS)
  /// The admin's title editor on made-up answers: the overview keeps an empty place, and a press
  /// on a found picture asks before it changes anything. Apple TV's is in TVSidebarPagesUITests.
  @MainActor
  func testTitleEditorPictures() throws {
    func open(_ section: String) -> XCUIApplication {
      let app = XCUIApplication()
      app.launchArguments = ["-PIRATICImagePickerFixture", "YES", "-PIRATICImagePickerSection", section,
                             "-PIRATICNoWhatsNew", "YES",
                             "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
      app.launch()
      return app
    }
    var app = open("overview")
    let place = app.buttons["piratic.title-editor.slot.logo-ru"]
    XCTAssertTrue(place.waitForExistence(timeout: 60), "no overview")
    XCTAssertTrue(place.label.contains("Нет картинки"), place.label)
    XCTAssertTrue(app.buttons["piratic.title-editor.slot.poster-en"].exists)
    sleep(8)
    try shoot(app, "title-editor-ios-overview")
    place.tap()
    // The same menu as the «Add» button's, for this place alone.
    let link = app.buttons["Ссылка на картинку"]
    XCTAssertTrue(link.waitForExistence(timeout: 5), "an empty place opens no menu")
    XCTAssertTrue(app.buttons["Медиатека"].exists)
    XCTAssertTrue(app.buttons["Выбрать файл…"].exists)
    try shoot(app, "title-editor-ios-empty-menu")
    link.tap()
    XCTAssertTrue(app.alerts["Русский логотип"].waitForExistence(timeout: 5), "the link is asked for another place")
    try shoot(app, "title-editor-ios-link")
    app.terminate()
    app = open("poster")
    let english = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Английский'")).firstMatch
    XCTAssertTrue(english.waitForExistence(timeout: 60), "no posters")
    sleep(8)
    try shoot(app, "title-editor-ios-poster")
    // Several pictures, one language.
    app.buttons["piratic.title-editor.language-filter"].tap()
    try shoot(app, "title-editor-ios-language-filter")
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Английский ('")).firstMatch.tap()
    app.buttons["piratic.title-editor.select"].tap()
    let language = app.buttons["piratic.title-editor.selection-language"]
    XCTAssertTrue(language.waitForExistence(timeout: 5), "no selection bar")
    XCTAssertFalse(language.isEnabled, "a language with nothing marked")
    let found = app.scrollViews.buttons.matching(NSPredicate(format: "label CONTAINS '×'"))
    var marked = 0
    for tile in found.allElementsBoundByIndex where marked < 2 && tile.isEnabled && tile.isHittable {
      tile.tap()
      marked += 1
    }
    XCTAssertEqual(marked, 2)
    XCTAssertTrue(app.staticTexts["Выбрано: 2"].exists, "the title does not count")
    try shoot(app, "title-editor-ios-selected")
    language.tap()
    let russian = app.buttons["Русский"].firstMatch
    XCTAssertTrue(russian.waitForExistence(timeout: 5), "no languages")
    try shoot(app, "title-editor-ios-selected-language")
    russian.tap()
    // An open menu hides the bar from the test, so the bar's absence proves nothing.
    let said = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Язык изменён у 2'")).firstMatch
    XCTAssertTrue(said.waitForExistence(timeout: 10), "«Русский» did nothing")
    XCTAssertTrue(app.buttons["piratic.title-editor.select"].waitForExistence(timeout: 5), "the selection stayed after the save")
    try shoot(app, "title-editor-ios-language-saved")
    for section in ["list", "info", "ids"] {
      app.terminate()
      app = open(section)
      sleep(8)
      try shoot(app, "title-editor-ios-\(section)")
    }
  }

  /// The ⓘ of a page found by name says what was searched and what speaks against the page.
  @MainActor
  func testTitleFindCard() throws {
    for scheme in ["light", "dark"] {
      let app = XCUIApplication()
      app.launchArguments = ["-PIRATICImagePickerFixture", "YES", "-PIRATICImagePickerSection", "ids",
                             "-PIRATICNoWhatsNew", "YES", "-PIRATICForceColorScheme", scheme,
                             "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
      app.launch()
      for (index, fact) in ["Великобритания", "Зарубежные сериалы"].enumerated() {
        let info = app.buttons.matching(identifier: "piratic.title-ids.find-info").element(boundBy: index)
        XCTAssertTrue(info.waitForExistence(timeout: 60), "no find \(index)")
        // Until the card before is gone, XCTest has no point to tap and taps nowhere.
        let reachable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == YES"), object: info)
        XCTAssertEqual(XCTWaiter().wait(for: [reachable], timeout: 10), .completed, "the ⓘ of find \(index) is out of reach")
        info.tap()
        let asked = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", fact)).firstMatch
        XCTAssertTrue(asked.waitForExistence(timeout: 5), "the card of find \(index) did not open")
        sleep(3)
        try shoot(app, "title-find-ios-\(scheme)-\(index)")
        // On the editor's own bar: a tap on the status bar does not reach the sheet's dimming.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.09)).tap()
        XCTAssertTrue(asked.waitForNonExistence(timeout: 5), "the card did not close")
      }
      app.terminate()
    }
  }
  #endif

  @MainActor
  func testDeveloperSetup() {
    let app = XCUIApplication()
    app.launchArguments = ["-PIRATICDetailFixture", "developer", "-PIRATICSettingsPage", "developer",
                           "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
                           "-PIRATICForceColorScheme", "light"]
    app.launch()
    let integrations = app.buttons["setup.integrations"]
    #if os(tvOS)
    let remote = XCUIRemote.shared
    let row = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS 'Онбординг'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    XCTAssertFalse(integrations.exists)
    remote.press(.down)
    remote.press(.select)
    XCTAssertTrue(integrations.waitForExistence(timeout: 5))
    remote.press(.menu)
    XCTAssertTrue(integrations.waitForNonExistence(timeout: 5))
    #else
    for variant in ["sheet", "glass"] {
      let row = app.buttons["setup.preview.\(variant)"]
      for _ in 0..<3 {
        if row.exists && row.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(row.isHittable)
      XCTAssertFalse(integrations.exists)
      row.tap()
      XCTAssertTrue(integrations.waitForExistence(timeout: 5))
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = variant
      shot.lifetime = .keepAlways
      add(shot)
      let skip = app.buttons["setup.dismiss"]
      XCTAssertTrue(skip.isEnabled && skip.isHittable)
      skip.tap()
      XCTAssertTrue(integrations.waitForNonExistence(timeout: 5))
    }
    #endif
  }

  #if os(iOS)
  @MainActor
  func testConnectedSetupDismissal() {
    let app = XCUIApplication()
    app.launchArguments = ["-PIRATICDetailFixture", "film", "-PIRATICOnboarding", "YES",
                           "-PIRATICOnboardingConnected", "YES", "-AppleLanguages", "(ru)"]
    app.launch()
    let done = app.buttons["setup.dismiss"]
    XCTAssertTrue(done.waitForExistence(timeout: 10))
    XCTAssertEqual(done.label, "Готово")
    XCTAssertTrue(done.isEnabled && done.isHittable)
    done.tap()
    XCTAssertTrue(done.waitForNonExistence(timeout: 5))
  }
  #endif

  @MainActor
  func testOnboardingSources() throws {
    try checkSetup(fullScreen: false)
  }

  #if os(tvOS)
  @MainActor
  func testFullScreenSetup() throws {
    try checkSetup(fullScreen: true)
  }
  #endif

  @MainActor
  private func checkSetup(fullScreen: Bool) throws {
    let app = XCUIApplication()
    app.launchArguments = ["-PIRATICDetailFixture", "film", "-PIRATICOnboarding", "YES",
                           "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    if fullScreen { app.launchArguments += ["-PIRATICOnboardingFullScreen", "YES"] }
    app.launch()
    let integrations = app.buttons["setup.integrations"]
    XCTAssertTrue(integrations.waitForExistence(timeout: 10))
    #if os(tvOS)
    let remote = XCUIRemote.shared
    func focused(_ label: String) -> Bool {
      app.descendants(matching: .any)
        .matching(NSPredicate(format: "hasFocus == true AND label == %@", label)).count > 0
    }
    for _ in 0..<12 {
      if focused(integrations.label) { break }
      remote.press(.down)
    }
    XCTAssertTrue(focused(integrations.label))
    remote.press(.select)
    XCTAssertTrue(integrations.waitForNonExistence(timeout: 5))
    XCTAssertTrue(focused("Trakt"))
    if fullScreen {
      let later = app.buttons["setup.later"]
      for _ in 0..<7 {
        if later.hasFocus || focused("Пропустить") { break }
        remote.press(.down)
      }
      if !later.hasFocus { remote.press(.right) }
      XCTAssertTrue(later.hasFocus)
      remote.press(.select)
    } else {
      remote.press(.menu)
    }
    #else
    integrations.tap()
    XCTAssertTrue(integrations.waitForNonExistence(timeout: 5))
    let trakt = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Trakt'")).firstMatch
    XCTAssertTrue(trakt.wait(for: \.isHittable, toEqual: true, timeout: 5))
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.lifetime = .keepAlways
    add(shot)
    app.buttons["setup.dismiss"].tap()
    #endif
    XCTAssertTrue(app.buttons["Trakt"].waitForNonExistence(timeout: 5))
  }

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  private func launchedApp(arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing"] + arguments
    // The app under a UI test cannot reach the dev-session mirror (testmanagerd strips
    // SIMULATOR_HOST_HOME), so the session is handed over directly when it exists.
    // CI runners have no such file and get the auth screen, as before.
    if let session = UITestDevSession.json {
      app.launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    app.launch()
    return app
  }

  func testTheAppLaunches() {
    let app = launchedApp()
    XCTAssertEqual(app.state, .runningForeground)
  }

  /// A launch that paints nothing is the failure this catches: the splash names what it is
  /// waiting for (`LaunchStatusLabel`), and past it there is a session screen or a shell.
  /// Any of them means the first frame arrived; none of them means a black screen.
  func testSomethingIsOnScreenAfterLaunch() {
    let app = launchedApp()
    let anyContent = app.descendants(matching: .any).firstMatch
    XCTAssertTrue(anyContent.waitForExistence(timeout: 30),
                  "the first frame never painted anything")
  }

  /// The app must survive being backgrounded and brought back — the session and the player
  /// both hold state across it.
  ///
  /// iOS only: `XCUIDevice.Button.home` does not exist on tvOS, where the equivalent is a
  /// remote press through `XCUIRemote`, and there is no Home on the Mac at all.
#if os(iOS)
  func testTheAppSurvivesABackgroundRoundTrip() {
    let app = launchedApp()
    XCUIDevice.shared.press(.home)
    app.activate()
    // `activate()` can return while the app is still `.runningBackground` (seen on the
    // iOS 27 simulator), so wait for the state rather than reading it once.
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10),
                  "app did not return to the foreground, state: \(app.state.rawValue)")
  }

  /// **Local diagnostic, not a CI test** — it needs the mirrored developer session
  /// (`~/.kinopub-dev-session.json`), so it skips itself when the auth screen is what
  /// launched. Opens the first title from Home into the system player and writes what it
  /// finds to /tmp/player-chrome-dump.txt: every label AVKit draws (is the title there at
  /// all?) and whether the overflow menu summons the soft keyboard (the iOS 26 type-ahead
  /// field grabbing first responder).
  func testPlayerChromeDiagnostic() throws {
    let app = launchedApp()
    var dump = ""

    // Whatever came up — home content or the auth screen — is evidence.
    _ = app.buttons.firstMatch.waitForExistence(timeout: 45)
    dump += Self.snapshot(app, title: "after launch")

    // A card can live in a scroll view, a table or a collection depending on the
    // platform's renderer — take the first tappable that isn't chrome. Cards are the
    // buttons whose label is the bilingual title pair ("Мятеж, Mutiny") — section
    // headers and chips never carry a comma.
    // Only one on screen: a card a shelf has scrolled past the edge has no hit point.
    let cards = app.scrollViews.buttons
      .matching(NSPredicate(format: "label CONTAINS ', '"))
    guard let card = cards.allElementsBoundByIndex.prefix(12).first(where: { $0.isHittable }) else {
      try? dump.write(toFile: "/tmp/player-chrome-dump.txt", atomically: true, encoding: .utf8)
      throw XCTSkip("no home content — no dev session on this machine")
    }
    // The player should greet us with the same title the card carried ("Лайфхак,
    // LifeHack" → "Лайфхак") — that is the whole question this diagnostic answers.
    let expectedTitle = card.label.components(separatedBy: ",").first?
      .trimmingCharacters(in: .whitespaces) ?? ""
    card.tap()
    dump += Self.snapshot(app, title: "detail")

    let play = app.buttons
      .matching(NSPredicate(format: "label BEGINSWITH 'Play' OR label BEGINSWITH 'Resume' OR label BEGINSWITH 'Смотреть' OR label BEGINSWITH 'Продолжить'"))
      .firstMatch
    guard play.waitForExistence(timeout: 20) else {
      try? dump.write(toFile: "/tmp/player-chrome-dump.txt", atomically: true, encoding: .utf8)
      throw XCTSkip("the card opened something without a play button\n\(dump)")
    }
    play.tap()

    // Let the stream actually start, then reveal the chrome (a center tap is also
    // play/pause in the system player, which is fine — it shows the controls).
    sleep(8)
    app.tap()
    sleep(1)
    // Targeted reads instead of a tree dump: Live Text floods the hierarchy with
    // visionkit elements off the video frame itself.
    let titleHit = app.staticTexts[expectedTitle]
    dump += "== player ==\n"
    dump += "expected title: '\(expectedTitle)' — visible: \(titleHit.exists)\n"
    dump += "chrome buttons: "
    for label in ["Ещё", "More Controls", "More", "Закрыть", "Close", "AirPlay"] {
      if app.buttons[label].exists { dump += "[\(label)] " }
    }
    dump += "\n"

    let more = app.buttons
      .matching(NSPredicate(format: "label BEGINSWITH 'More' OR label BEGINSWITH 'Ещё'"))
      .firstMatch
    if more.waitForExistence(timeout: 5) {
      more.tap()
      sleep(2)
      dump += "== after More ==\nkeyboards on screen: \(app.keyboards.count)\n"
      dump += "menu items: "
      for label in ["Скорость", "Playback Speed", "Аудиодорожка", "Audio Track", "Субтитры", "Subtitles"] {
        if app.buttons[label].exists { dump += "[\(label)] " }
      }
      dump += "\n"
    } else {
      dump += "== no More button found ==\n"
    }
    try? dump.write(toFile: "/tmp/player-chrome-dump.txt", atomically: true, encoding: .utf8)
    // A device run cannot reach the Mac's /tmp, and print() from the test process does
    // not reach the host log — the dump travels in the skip/failure message instead.
    if app.keyboards.count > 0 {
      XCTFail("the overflow menu summoned the keyboard\n\(dump)")
    } else {
      throw XCTSkip("diagnostic complete, no keyboard\n\(dump)")
    }
  }

  private static func snapshot(_ app: XCUIApplication, title: String) -> String {
    // One snapshot, one string: enumerating element queries faults the moment the
    // player's chrome animates mid-loop ("Failed to get matching snapshot").
    let tree = app.debugDescription
    let cap = 9000
    let body = tree.count > cap ? String(tree.prefix(cap)) + "\n…(truncated)" : tree
    return "== \(title) ==\n\(body)\n"
  }
#endif
}

#if os(tvOS)
extension XCUIApplication {
  /// Local hig Watch Now shots. Not a CI test — pair with a signed-in DEBUG build.
  /// `simctl ui appearance` is unsupported; pass `light` or `dark`.
  func launchForWatchNowShot(colorScheme: String, focusFirstPoster: Bool = false) {
    launchArguments += ["-ui-testing", "-PIRATICForceColorScheme", colorScheme]
    if focusFirstPoster {
      launchArguments += ["-PIRATICFocusFirstPoster"]
    }
    if let session = UITestDevSession.json {
      launchEnvironment["KINOPUB_DEV_SESSION"] = session
    }
    launch()
  }
}
#endif
