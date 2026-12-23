import SwiftUI
import XCTest
import PiraticMedia
@testable import PiraticUI

final class EpisodeCardCaptionTests: XCTestCase {
  private func caption(name: String? = "Bart the Genius", seasonCount: Int? = 37,
                       duration: Int? = 24 * 60, date: String? = "15 янв. 1990",
                       score: Double? = 7.41, language: MediaLanguage = .ru) -> EpisodeCardCaption {
    EpisodeCardCaption(season: 1, number: 2, seasonCount: seasonCount, name: name, summary: .none,
                       durationSeconds: duration, dateLabel: date, score: score, language: language)
  }

  func testReferenceNameAndFacts() {
    let caption = caption()
    XCTAssertEqual(caption.reference, "1 сезон, 2 серия")
    XCTAssertEqual(caption.title, "Bart the Genius")
    XCTAssertEqual(caption.facts, "24 мин · 15 янв. 1990")
    XCTAssertEqual(caption.scoreText, "7.4")
    XCTAssertEqual(self.caption(language: .en).reference, "S1 E2")
  }

  func testNumberIsTheTitleWithoutAName() {
    let caption = caption(name: nil)
    XCTAssertEqual(caption.reference, "1 сезон")
    XCTAssertEqual(caption.title, "2 серия")
  }

  func testMissingFactsLeaveNoSeparators() {
    XCTAssertEqual(caption(duration: nil).facts, "15 янв. 1990")
    XCTAssertEqual(caption(date: "").facts, "24 мин")
    XCTAssertNil(caption(duration: nil, date: nil).facts)
    XCTAssertNil(caption(score: 0).score)
  }

  /// Two large cards and their gap are as wide as three usual cards and theirs.
  func testLargeCardsKeepTheGrid() {
    let base = ShelfMetrics(inset: 20, gutter: 10, columns: 4)
    let usual = base.cardWidth(in: 800)
    let large = base.enlarged(in: 800).cardWidth(in: 800)
    XCTAssertEqual(large * 2 + 10, usual * 3 + 20, accuracy: 0.01)
  }

  /// On a phone the next episode shows past a season's poster and the first large card.
  func testNextLargeCardPeeksInOnPhones() {
    for width in [375, 390, 402, 430, 440] as [CGFloat] {
      let metrics = ShelfMetrics(inset: 20, gutter: 10, columns: 2).enlarged(in: width)
      let card = metrics.cardWidth(in: width)
      let seasonPoster = card * 9 / 16 * 2 / 3
      let next = metrics.inset + seasonPoster + card + metrics.gutter * 2
      XCTAssertLessThan(next, width - 16, "width \(width)")
    }
  }

#if os(macOS)
  /// Every card of a rail is one height, whatever its episode has.
  @MainActor
  func testCaptionHeightIsConstant() {
    func height(_ caption: EpisodeCardCaption) -> CGFloat {
      let host = NSHostingView(rootView: EpisodeCardCaptionView(caption: caption).frame(width: 260))
      return host.fittingSize.height
    }
    let long = String(repeating: "Барта по ошибке принимают за гения. ", count: 6)
    let full = EpisodeCardCaption(season: 1, number: 2, name: "Bart the Genius", summary: .text(long),
                                  durationSeconds: 1440, dateLabel: "15 янв. 1990", score: 7.4)
    XCTAssertEqual(height(full), height(.blank), accuracy: 0.5)
    XCTAssertEqual(height(caption(duration: nil, date: nil, score: nil)), height(.blank), accuracy: 0.5)
  }
#endif
}
