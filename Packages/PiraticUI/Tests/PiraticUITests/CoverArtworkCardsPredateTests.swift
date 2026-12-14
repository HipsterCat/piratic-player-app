import XCTest
@testable import PiraticUI

/// «Курс на Ирландию» (2026-12-14): film.ru's Russian poster reached the worker a second after
/// the card's first answer; the picture sheet must tell that cards still draw the English one.
@MainActor
final class CoverArtworkCardsPredateTests: XCTestCase {
  private func ms(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

  func testNeverRefreshedCardsPredateAnEditFromToday() {
    let id = 2_000_000_000 + Int.random(in: 0..<1_000_000)
    let now = Date()
    XCTAssertTrue(CoverArtwork.cardsPredate(edit: ms(now), titleID: id, now: now))
  }

  func testAnEditFromBeforeTodayWasAskedForAgainToday() {
    let id = 2_000_000_000 + Int.random(in: 0..<1_000_000)
    let now = Date()
    let dayStart = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 86_400).rounded(.down) * 86_400)
    XCTAssertFalse(CoverArtwork.cardsPredate(edit: ms(dayStart) - 1, titleID: id, now: now))
  }

  func testRefreshAfterTheEditBringsCardsUpToDate() {
    let id = 2_000_000_000 + Int.random(in: 0..<1_000_000)
    let edit = ms(Date()) - 5
    XCTAssertTrue(CoverArtwork.cardsPredate(edit: edit, titleID: id))
    CoverArtwork.refreshTitle(id)
    XCTAssertFalse(CoverArtwork.cardsPredate(edit: edit, titleID: id))
    // A later edit (another device's pick) puts them behind again.
    XCTAssertTrue(CoverArtwork.cardsPredate(edit: ms(Date()) + 60_000, titleID: id))
  }
}
