#if os(tvOS)
//
//  TVCornerToastUITests.swift
//  PiraticUITests
//
//  The confirmation card in the top right corner (`TVCornerToast`) against the DEBUG film
//  fixture: Bookmarks pressed with the remote puts one card up, focus stays on the button,
//  a second press changes the words in place, and the card leaves by itself.
//

import XCTest

final class TVCornerToastUITests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  private var cards: XCUIElementQuery {
    app.descendants(matching: .any).matching(identifier: "piratic.toast")
  }

  private func hasFocus(_ id: String) -> Bool {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == %@ AND hasFocus == true", "piratic.hero.\(id)"))
      .firstMatch.exists
  }

  private var focusedDescription: String {
    app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true"))
      .allElementsBoundByIndex.map { "'\($0.identifier)' '\($0.label)'" }.joined(separator: ", ")
  }

  /// With several folders the card says how to pick another; the hold then opens them.
  @MainActor
  func testCardOffersAnotherFolderWhenThereAreSeveral() throws {
    app = XCUIApplication()
    app.launchArguments = ["-ui-testing", "-PIRATICDetailFixture", "film", "-PIRATICFixtureFolders", "YES",
                           "-PIRATICStatusToastSeconds", "6", "-PIRATICForceColorScheme", "dark",
                           "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    let remote = XCUIRemote.shared
    XCTAssertTrue(app.descendants(matching: .any)["piratic.hero.play"].waitForExistence(timeout: 20))
    for _ in 0..<5 where !hasFocus("bookmark") {
      remote.press(.right)
      Thread.sleep(forTimeInterval: 0.6)
    }
    XCTAssertTrue(hasFocus("bookmark"), "focused: \(focusedDescription)")
    remote.press(.select)
    XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 3), "no card after the press")
    // The fixture keeps its bookmarks between launches: the film may have been in already.
    if cards.firstMatch.label.contains("удалена") {
      remote.press(.select)
      Thread.sleep(forTimeInterval: 0.6)
    }
    XCTAssertTrue(cards.firstMatch.label.contains("Удерживайте кнопку"), cards.firstMatch.label)
    XCTAssertTrue(hasFocus("bookmark"), "focused: \(focusedDescription)")
    add(XCTAttachment(screenshot: app.screenshot()))
    // Taking it out says nothing about folders.
    remote.press(.select)
    Thread.sleep(forTimeInterval: 0.6)
    XCTAssertFalse(cards.firstMatch.label.contains("Удерживайте"), cards.firstMatch.label)
  }

  @MainActor
  func testBookmarksPutsOneCardInTheCorner() throws {
    app = XCUIApplication()
    app.launchArguments = ["-ui-testing", "-PIRATICDetailFixture", "film",
                           "-PIRATICForceColorScheme", "dark",
                           "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    let remote = XCUIRemote.shared
    let play = app.descendants(matching: .any).matching(identifier: "piratic.hero.play").firstMatch
    XCTAssertTrue(play.waitForExistence(timeout: 20))
    for _ in 0..<5 where !hasFocus("bookmark") {
      remote.press(.right)
      Thread.sleep(forTimeInterval: 0.6)
    }
    XCTAssertTrue(hasFocus("bookmark"), "focused: \(focusedDescription)")
    Thread.sleep(forTimeInterval: 1)

    // One press: the card, in the corner, and focus where it was.
    remote.press(.select)
    let card = cards.firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 3), "no card after the press")
    let words = card.label
    let frame = card.frame
    XCTAssertEqual(app.frame.maxX - frame.maxX, 50, accuracy: 1, "\(frame)")
    XCTAssertEqual(frame.minY, 50, accuracy: 1, "\(frame)")
    XCTAssertTrue(hasFocus("bookmark"), "focused: \(focusedDescription)")
    XCTAssertTrue(card.waitForNonExistence(timeout: 5), "the card stayed")
    XCTAssertTrue(hasFocus("bookmark"), "focused: \(focusedDescription)")

    // Two quick presses: one card, the second press's words.
    remote.press(.select)
    remote.press(.select)
    XCTAssertTrue(card.waitForExistence(timeout: 3))
    Thread.sleep(forTimeInterval: 0.3)
    XCTAssertEqual(cards.count, 1)
    XCTAssertEqual(card.label, words, "added → removed → added should end on the first words")
    XCTAssertTrue(card.waitForNonExistence(timeout: 5), "the card stayed")
    XCTAssertTrue(hasFocus("bookmark"), "focused: \(focusedDescription)")
  }
}
#endif
