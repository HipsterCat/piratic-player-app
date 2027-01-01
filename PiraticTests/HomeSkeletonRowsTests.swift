//
//  HomeSkeletonRowsTests.swift
//  PiraticTests
//
//  Home's shelves stand in their places before their titles come (Sasha, 2027-01-01).
//

import PiraticUI
import SwiftUI
import XCTest
@testable import Piratic
@testable import PiraticUI

@MainActor
final class HomeSkeletonRowsTests: XCTestCase {
  private func row(_ id: String, isPlaceholder: Bool = false) -> MediaRow {
    MediaRow(id: id, title: id, cards: [], isPlaceholder: isPlaceholder)
  }

  private func merged(_ rows: [String], _ awaited: [String], order: [String]) -> [String] {
    HomeCatalog.merged(rows.map { row($0) }, with: awaited.map { row($0, isPlaceholder: true) }, order: order).map(\.id)
  }

  func testSkeletonsStandInTheViewersOrder() {
    let order = ["a", "b", "c", "d"], watching = HomeCatalog.continueWatchingRowID
    XCTAssertEqual(merged([watching], order, order: order), [watching] + order)
    XCTAssertEqual(merged([watching, "b"], ["a", "c", "d"], order: order), [watching] + order)
    XCTAssertEqual(merged([], ["a", "b"], order: order), ["a", "b"])
    XCTAssertEqual(merged(["a", "c"], [watching, "b"], order: [watching] + order), [watching, "a", "b", "c"])
  }

  func testALoadedRowTakesItsSkeletonsPlace() {
    let order = ["a", "b"]
    let rows = HomeCatalog.merged([row("a")], with: [row("a", isPlaceholder: true), row("b", isPlaceholder: true)], order: order)
    XCTAssertEqual(rows.map(\.isPlaceholder), [false, true])
  }

  /// The skeletons drawn before the collections are known are the rows that come.
  func testFeedBeginsWithItsParts() {
    let now = Date(timeIntervalSince1970: 1_798_000_000)
    let parts = HomeFeedEntry.parts(taken: [], now: now).map(\.id)
    XCTAssertEqual(Array(HomeFeedEntry.feed(collections: [], now: now).map(\.id).prefix(parts.count)), parts)
  }

  func testOnlyWhatStoodAboveMovesThePage() {
    let frames = SkeletonFrames()
    func note() {
      frames.note(CGRect(x: 0, y: 100, width: 300, height: 200), of: "a")
      frames.note(CGRect(x: 0, y: 320, width: 300, height: 200), of: "b")
    }
    note()
    XCTAssertEqual(frames.offset(after: ["a"], from: 600, spacing: 20), 380)
    note()
    XCTAssertEqual(frames.offset(after: ["a", "b"], from: 420, spacing: 20), 100)
    note()
    XCTAssertNil(frames.offset(after: ["b"], from: 300, spacing: 20))
  }

#if os(iOS)
  /// Nothing under a shelf moves when its cards replace the skeleton.
  func testSkeletonIsAsTallAsTheShelf() {
    func height(_ row: MediaRow) -> CGFloat {
      let shelf = MediaPosterShelf<Int>(title: row.title, cards: row.cards, navigationLinkProvider: { $0.id },
                                        isPlaceholder: row.isPlaceholder, placeholderIsWide: row.isWide)
        .environment(\.pageWidth, 390)
        .environment(\.horizontalSizeClass, .compact)
      return UIHostingController(rootView: shelf).sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude)).height
    }
    let poster = MediaCard(id: 1, posterURL: "", title: "Орбита", year: 2026)
    XCTAssertEqual(height(MediaRow(id: "a", title: "A", cards: [], isPlaceholder: true)),
                   height(MediaRow(id: "a", title: "A", cards: [poster])), accuracy: 1)
    let rated = poster.withScores(MediaScores(imdb: 8.1, imdbVotes: 120_000, kinopoisk: 7.9, kinopoiskVotes: 90_000))
    XCTAssertEqual(height(MediaRow(id: "a", title: "A", cards: [], isPlaceholder: true)),
                   height(MediaRow(id: "a", title: "A", cards: [rated])), accuracy: 1)
    let wide = MediaCard(id: 1, posterURL: "", title: "Орбита", landscapeImageURL: "https://example.com/a.jpg",
                         overlayLabel: "Премьера 13 января", year: 2026, primaryAction: .play)
    XCTAssertEqual(height(MediaRow(id: "b", title: "B", cards: [], isPlaceholder: true, isWide: true)),
                   height(MediaRow(id: "b", title: "B", cards: [wide])), accuracy: 1)
  }
#endif
}
