//
//  TVSidebarSwitchUITests.swift
//  PiraticUITests
//
//  The Apple TV sidebar (Settings › Navigation) over an open title page: the place chosen
//  is the page on screen (Sasha, 2026-12-25: Settings opened under the title instead), and
//  the title is there again when the viewer comes back (Sasha, 2026-10-31).
//  A guest on real data, no session.
//

#if os(tvOS)
import XCTest

@MainActor
final class TVSidebarSwitchUITests: XCTestCase {

  private let app = XCUIApplication()
  private var title: XCUIElement { app.descendants(matching: .any)["piratic.page.detail"].firstMatch }

  /// On Home with a title open. `style`: `sidebar` or `tabBar`.
  private func launch(style: String, switching plan: String? = nil) {
    continueAfterFailure = true
    app.launchArguments = ["-ui-testing", "-PIRATICNoWhatsNew", "YES",
                           "-tvNavigationStyle", style,
                           "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                           "-featureFlag.homeHeroTrailer", "NO",
                           "-featureFlag.heroAmbientTrailer", "NO",
                           "-PIRATICOpenTMDB", "tv/259909:2025:Dexter: Resurrection"]
    if let plan { app.launchArguments += ["-PIRATICSwitchTabs", plan] }
    app.launch()
    XCTAssertTrue(title.waitForExistence(timeout: 60), "no title page")
    pause(3)
    // The app starts with the sidebar open; the title takes the focus from it once its
    // buttons are there. A walk begun before that loses its row half way.
    for _ in 0..<10 where !titleHasFocus { pause(1) }
  }

  func testSettingsChosenOverATitle() { chooseAndComeBack("Settings") }
  func testMoviesChosenOverATitle() { chooseAndComeBack("Movies") }
  func testSeriesChosenOverATitle() { chooseAndComeBack("Series") }

  /// A guest's Library is empty: the page's words hold the remote, or there is no way back.
  func testLibraryChosenOverATitle() { chooseAndComeBack("Library") }

  /// Every place a guest has, empty or not: something holds the focus, Left opens the
  /// sidebar and the app stays (Sasha's Apple TV, 2026-12-25: empty Bookmarks closed it).
  func testNoPlaceOfAGuestLosesTheRemote() {
    continueAfterFailure = true
    app.launchArguments = ["-ui-testing", "-PIRATICNoWhatsNew", "YES",
                           "-tvNavigationStyle", "sidebar",
                           "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                           "-featureFlag.homeHeroTrailer", "NO",
                           "-featureFlag.heroAmbientTrailer", "NO"]
    app.launch()
    pause(8)
    for _ in 0..<8 where focusedRow == nil { press(.left, 1) }
    let places = sidebarRows
    // One list, no headers: what is watched most, then Settings, then the services.
    XCTAssertEqual(Array(places.prefix(6)), ["Search", "Home", "Library", "Series", "Movies", "TV"], "rows: \(places)")
    for place in places where place != "Search" {
      choose(place)
      shoot("guest-\(place)-1-chosen")
      if focusedRow != nil { press(.right, 1.5) }
      XCTAssertNotNil(focused, "\(place): nothing has the focus")
      for _ in 0..<8 where focusedRow == nil { press(.left, 1) }
      shoot("guest-\(place)-2-sidebar")
      XCTAssertNotNil(focusedRow, "\(place): Left never opened the sidebar")
      // Menu from the page: to the sidebar, not out of the app.
      press(.right, 1.5)
      press(.menu, 2)
      XCTAssertEqual(app.state, .runningForeground, "\(place): Menu closed the app")
      guard app.state == .runningForeground else { return }
    }
  }

  func testSearchChosenOverATitle() { chooseAndComeBack("Search") }

  /// The place changed by the app itself (a link, a button), not by the row.
  func testPlaceChangedByTheAppWithTheSidebar() { switchAndComeBack(style: "sidebar") }

  /// The top tab bar: the same, as it always was.
  func testPlaceChangedByTheAppWithTheTabBar() { switchAndComeBack(style: "tabBar") }

  private func switchAndComeBack(style: String) {
    launch(style: style, switching: "series,home")
    shoot("\(style)-0-title")
    XCTAssertTrue(title.waitForNonExistence(timeout: 40), "\(style): the title is still over Series")
    shoot("\(style)-1-series")
    XCTAssertTrue(title.waitForExistence(timeout: 20), "\(style): the title is not back on Home")
    pause(2)
    shoot("\(style)-2-home")
    // On the tab bar the focus was on the bar, which the title hides: nothing has it after a
    // switch nobody pressed, before the sidebar's change as well.
    guard style == "sidebar" else { return }
    press(.menu, 3)
    shoot("\(style)-3-menu")
    XCTAssertFalse(title.exists, "\(style): Menu did not go back to Home's root")
  }

  private func chooseAndComeBack(_ place: String) {
    launch(style: "sidebar")
    shoot("\(place)-0-title")
    choose(place)
    shoot("\(place)-1-chosen")
    XCTAssertFalse(title.exists, "\(place): the title is still on screen")

    choose("Home")
    XCTAssertTrue(title.waitForExistence(timeout: 10), "\(place): the title is not back on Home")
    pause(2)
    shoot("\(place)-2-home")

    if !titleHasFocus { press(.right, 1.5) }
    press(.menu, 3)
    shoot("\(place)-3-menu")
    XCTAssertFalse(title.exists, "\(place): Menu did not go back to Home's root")
  }

  // MARK: Walking

  private func choose(_ place: String) {
    for _ in 0..<8 where focusedRow == nil { press(.left, 1) }
    guard focusedRow != nil else {
      XCTFail("\(place): Left never opened the sidebar, focus on «\(focused?.label ?? "")»")
      return
    }
    // The rows as they are on screen, top to bottom: the way to `place` from the focused one.
    for _ in 0..<30 {
      guard let row = focusedRow, row != place else { break }
      let rows = sidebarRows
      guard let from = rows.firstIndex(of: row) else { break }
      press((rows.firstIndex(of: place) ?? rows.count) < from ? .up : .down, 0.5)
    }
    XCTAssertEqual(focusedRow, place, "never reached the row")
    shoot("\(place)-row")
    press(.select, 4)
  }

  private var sidebar: XCUIElementSnapshot? {
    guard let root = try? app.snapshot() else { return nil }
    return first(in: root) { $0.elementType == .collectionView && $0.label == "Sidebar" }
  }

  /// Cells only: the list's scroll bars are its children too, «0 pages» by label. The
  /// lines between the groups are cells the focus passes over.
  private var sidebarRows: [String] {
    (sidebar?.children ?? []).filter { $0.elementType == .cell }.map(label)
      .filter { !$0.allSatisfy { $0 == "─" } }
  }

  /// The focus is on the row's cell, which has no label of its own: its button does.
  private var focusedRow: String? {
    guard let sidebar, let cell = sidebar.children.first(where: { cell in
      first(in: cell) { $0.hasFocus } != nil
    }) else { return nil }
    return label(cell)
  }

  private var focused: XCUIElementSnapshot? {
    guard let root = try? app.snapshot() else { return nil }
    return first(in: root) { $0.hasFocus }
  }

  private var titleHasFocus: Bool {
    guard let root = try? app.snapshot(),
          let page = first(in: root, where: { $0.identifier == "piratic.page.detail" }) else { return false }
    return first(in: page) { $0.hasFocus } != nil
  }

  private func first(in element: XCUIElementSnapshot,
                     where matches: (XCUIElementSnapshot) -> Bool) -> XCUIElementSnapshot? {
    if matches(element) { return element }
    for child in element.children {
      if let hit = first(in: child, where: matches) { return hit }
    }
    return nil
  }

  private func label(_ element: XCUIElementSnapshot) -> String {
    first(in: element) { !$0.label.isEmpty }?.label ?? ""
  }

  private func press(_ button: XCUIRemote.Button, _ seconds: TimeInterval) {
    XCUIRemote.shared.press(button)
    pause(seconds)
  }

  private func pause(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
  }

  private func shoot(_ name: String) {
    print("SIDEBAR \(name) row=\(focusedRow ?? "-") focus=\(focused.map(label) ?? "-") title=\(title.exists)")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }
}
#endif
