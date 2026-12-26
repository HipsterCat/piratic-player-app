import SwiftUI
import XCTest
import PiraticMedia
@testable import PiraticUI

final class EpisodeCardCaptionTests: XCTestCase {
  private func caption(name: String? = "Bart the Genius", isFinale: Bool = false, season: String? = nil,
                       score: Double? = 7.41, comments: Int? = nil, duration: Int? = 24 * 60,
                       date: String? = "15 янв. 1990", isAhead: Bool = false,
                       language: MediaLanguage = .ru) -> EpisodeCardCaption {
    EpisodeCardCaption(number: 2, name: name, isFinale: isFinale, season: season, summary: .none, score: score,
                       comments: comments, durationSeconds: duration, date: date, isAhead: isAhead, language: language)
  }

  func testTitleIsTheUsualCards() {
    XCTAssertEqual(caption().title, "2: Bart the Genius")
    XCTAssertEqual(caption(name: nil).title, "2 серия")
    XCTAssertEqual(caption(name: "Серия 2").title, "2 серия")
    XCTAssertEqual(caption(name: nil, language: .en).title, "Episode 2")
  }

  func testScoreComesFirstThenLengthThenDate() {
    XCTAssertEqual(caption(season: "5 сезон").spoken.suffix(3), ["5 сезон", "24 мин", "15 янв. 1990"])
    XCTAssertEqual(caption().scoreText, "7.4")
    XCTAssertNil(caption(score: 0).score)
    XCTAssertNil(caption(comments: 0).comments)
    XCTAssertNil(caption(date: "").date)
  }

  /// Only a date with something beside it waits for the pointer.
  func testDateOfAnEpisodeAheadStands() {
    XCTAssertFalse(caption().keepsDateShown)
    XCTAssertTrue(caption(isAhead: true).keepsDateShown)
    XCTAssertTrue(caption(score: nil, duration: nil).keepsDateShown)
  }

  /// Whole columns, fewer than the usual cards', and three where those are four.
  func testLargeCardsKeepTheGrid() {
    for (usual, large) in [(3, 2), (4, 3), (5, 4), (6, 5), (7, 5)] {
      let metrics = ShelfMetrics(inset: 20, gutter: 10, columns: usual).enlarged(in: 1200)
      XCTAssertEqual(metrics.columns, large)
      XCTAssertEqual(metrics.cardWidth(in: 1200) * CGFloat(large) + 10 * CGFloat(large - 1) + 40, 1200, accuracy: 0.01)
    }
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
    let full = EpisodeCardCaption(number: 2, name: "Bart the Genius", isFinale: true, summary: .text(long),
                                  score: 7.4, comments: 210, durationSeconds: 1440, date: "15 янв. 1990")
    XCTAssertEqual(height(full), height(.blank), accuracy: 0.5)
    XCTAssertEqual(height(caption(score: nil, duration: nil, date: nil)), height(.blank), accuracy: 0.5)
  }

  /// A finale's name is cut short before its badge; it never draws over the next card.
  @MainActor
  func testLongFinaleStaysWithinItsCard() {
    let finale = EpisodeCardCaption(number: 10, name: String(repeating: "Опрос при увольнении ", count: 4),
                                    isFinale: true, summary: .none, score: 9.1, durationSeconds: 2400, date: nil)
    let host = NSHostingController(rootView: EpisodeCardCaptionView(caption: finale))
    XCTAssertLessThanOrEqual(host.sizeThatFits(in: CGSize(width: 260, height: 1000)).width, 260.5)
  }
#endif
}
