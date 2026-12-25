//
//  TVSidebarSwitchUITests.swift
//  PiraticUITests
//
//  The Apple TV sidebar (Settings › Navigation) over an open title page: the place chosen
//  is the page on screen. Sasha, 2026-12-25: Settings opened under the title instead.
//  A guest on real data, no session.
//

#if os(tvOS)
import XCTest

final class TVSidebarSwitchUITests: XCTestCase {

  private var app: XCUIApplication!
  private var play: XCUIElement { app.buttons["piratic.hero.play"] }

  override func setUpWithError() throws {
    continueAfterFailure = true
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing", "-PIRATICNoWhatsNew", "YES",
                            "-tvNavigationStyle", "sidebar",
                            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                            "-featureFlag.homeHeroTrailer", "NO",
                            "-featureFlag.heroAmbientTrailer", "NO",
                            "-PIRATICOpenTMDB", "tv/259909:2025:Dexter: Resurrection"]
  }

  func testEveryPlaceChosenOverATitleIsShown() throws {
    for place in ["Settings", "Movies", "Series", "History", "Bookmarks", "Search"] {
      app.launch()
      XCTAssertTrue(play.waitForExistence(timeout: 30), "\(place): no title page")
      Thread.sleep(forTimeInterval: 3)
      shoot("\(place)-0-title")
      try openSidebar(place)
      shoot("\(place)-1-sidebar")
      try focusRow(place)
      shoot("\(place)-2-row")
      press(.select, 3)
      shoot("\(place)-3-chosen")
      XCTAssertFalse(play.exists && play.isHittable, "\(place): the title is still on screen")
      press(.right, 1.5)
      shoot("\(place)-4-right")
      XCTAssertFalse(play.exists && play.isHittable, "\(place): the title is still on screen after Right")
      dump("\(place)-tree")
      app.terminate()
    }
  }

  // MARK: Walking

  private func openSidebar(_ place: String) throws {
    for _ in 0..<8 where !rowFocused { press(.left, 0.8) }
    XCTAssertTrue(rowFocused, "\(place): Left never opened the sidebar: \(focused)")
  }

  private let rows = ["Search", "Home", "Movies", "Series", "TV", "Collections", "All Titles",
                      "Subscriptions", "Unfinished", "History", "Bookmarks", "Settings", "Anime",
                      "Cartoons", "Documentaries", "TV Shows", "Concerts"]

  private var focused: String {
    let element = app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasFocus == true")).firstMatch
    return element.exists ? element.label : ""
  }

  private var rowFocused: Bool { rows.contains(focused) }

  private func focusRow(_ name: String) throws {
    for _ in 0..<20 where focused != name { press(.up, 0.4) ; if focused == "Search" { break } }
    for _ in 0..<25 where focused != name { press(.down, 0.4) }
    XCTAssertEqual(focused, name, "never reached the row")
  }

  private func press(_ button: XCUIRemote.Button, _ pause: TimeInterval) {
    XCUIRemote.shared.press(button)
    Thread.sleep(forTimeInterval: pause)
  }

  private func shoot(_ name: String) {
    print("SIDEBAR \(name) focus=\(focused) play=\(play.exists)")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  private func dump(_ name: String) {
    let tree = XCTAttachment(string: app.debugDescription)
    tree.name = name
    tree.lifetime = .keepAlways
    add(tree)
  }
}
#endif
