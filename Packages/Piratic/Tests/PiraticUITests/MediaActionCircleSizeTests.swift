//
//  MediaActionCircleSizeTests.swift
//  PiraticUITests
//
//  The hero row's circles are as tall as the pills beside them (Sasha, 2026-12-25:
//  Bookmarks was smaller than Play and Trailer).
//

#if !os(tvOS)
import SwiftUI
import XCTest
@testable import PiraticUI

@MainActor
final class MediaActionCircleSizeTests: XCTestCase {
  func testCirclesAreAsTallAsThePills() {
    let play = size(button(.play, .playPill, "play.fill", title: "Смотреть"))
    let trailer = size(button(.trailer, .pill, "", title: "Трейлер"))
    XCTAssertEqual(play.height, trailer.height, accuracy: 0.5)

    let bookmark = MediaActionAppearance(id: .bookmark, chrome: .circle, systemImage: "bookmark",
                                         title: nil, accessibilityLabel: "Bookmark")
    let circles: [(String, CGSize)] = [
      ("bookmark", size(MediaBookmarkControl(bookmark, action: {}) { Text(verbatim: "Folder") })),
      ("download", size(button(.download, .circle, "arrow.down", title: nil))),
      ("more", size(button(.more, .circle, "ellipsis", title: nil)))
    ]
    for (name, circle) in circles {
      XCTAssertEqual(circle.height, play.height, accuracy: 0.5, "\(name) \(circle) beside Play \(play)")
      XCTAssertEqual(circle.width, circle.height, accuracy: 0.5, "\(name) is not round: \(circle)")
    }
  }

  /// «Смотреть» with the magnifying glass is as wide as «Смотреть» with the triangle
  /// (Sasha, 2026-12-26).
  func testPlayIsAsWideWithAnyGlyph() {
    let play = size(button(.play, .playPill, "play.fill", title: "Смотреть"))
    for glyph in [MediaActionCatalog.whereToWatchGlyph, MediaActionCatalog.replayGlyph, "bookmark"] {
      let other = size(button(.play, .playPill, glyph, title: "Смотреть"))
      XCTAssertEqual(other.width, play.width, accuracy: 0.5, glyph)
      XCTAssertEqual(other.height, play.height, accuracy: 0.5, glyph)
    }
  }

  private func button(_ id: MediaActionID, _ chrome: MediaActionChrome, _ symbol: String,
                      title: String?) -> some View {
    MediaActionButton(MediaActionAppearance(id: id, chrome: chrome, systemImage: symbol,
                                            title: title, accessibilityLabel: "\(id)")) {}
  }

  private func size(_ view: some View) -> CGSize {
#if os(macOS)
    NSHostingView(rootView: view.fixedSize()).fittingSize
#else
    UIHostingController(rootView: view.fixedSize()).sizeThatFits(in: CGSize(width: 1000, height: 1000))
#endif
  }
}
#endif
