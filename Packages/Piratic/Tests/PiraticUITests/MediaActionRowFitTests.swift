//
//  MediaActionRowFitTests.swift
//  PiraticUITests
//
//  The hero's longest rows stay on one line at every width they are given (Sasha,
//  2026-12-25): Trailer leaves the row when there is no room for it.
//

#if !os(tvOS)
import SwiftUI
import XCTest
@testable import PiraticUI

@MainActor
final class MediaActionRowFitTests: XCTestCase {
  func testLongestRowKeepsOneLineDownToItsMinimum() {
    for (play, trailer) in [("Ещё 1ч 55 мин", "Трейлер"), ("1h 55 min left", "Trailer"),
                            ("Продолжить", "Трейлер"), ("Resume", "Trailer")] {
      let row = [resume(play), pill(trailer), circle(.bookmark, "bookmark"),
                 circle(.download, "arrow.down.to.line"), circle(.shuffle, "shuffle")]
      assertOneLine(row, from: MediaActionMetrics.minimumRowWidth, compact: false, name: play)
    }
  }

#if os(iOS)
  /// iPhone: «Продолжить», Bookmarks, Trailer between 20 pt margins, from 320 pt wide.
  func testPhoneRowKeepsOneLine() {
    for (play, trailer) in [("Продолжить", "Трейлер"), ("Resume", "Trailer")] {
      let row = [resume(play), pill(trailer), circle(.bookmark, "bookmark")]
      assertOneLine(row, from: 280, compact: true, name: play)
    }
  }
#endif

  /// The row without Trailer is as wide as the row that had to drop it.
  func testTrailerLeavesOnlyWhenTheRowIsFull() {
    let withTrailer = [resume("Продолжить"), pill("Трейлер"), circle(.bookmark, "bookmark")]
    let without = [withTrailer[0], withTrailer[2]]
    let all = ink(withTrailer, width: 900)
    let few = ink(without, width: 900)
    XCTAssertGreaterThan(all, few + 40)
    XCTAssertEqual(ink(withTrailer, width: all + 2), all, accuracy: 2, "it fits, so Trailer stays")
    XCTAssertEqual(ink(withTrailer, width: all - 6), few, accuracy: 2, "no room, so Trailer leaves")
  }

  /// How far right the row's controls reach when drawn.
  private func ink(_ row: [MediaActionAppearance], width: CGFloat) -> CGFloat {
    let renderer = ImageRenderer(content: MediaActionButtonRow(row) { _ in }
      .environment(\.colorScheme, .dark)
      .frame(width: width))
    guard let image = renderer.cgImage else { XCTFail("not drawn"); return 0 }
    let bitmap = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                           bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let pixels = bitmap.data!.assumingMemoryBound(to: UInt8.self)
    let last = (0..<image.width).last { x in
      (0..<image.height).contains { y in pixels[(y * image.width + x) * 4 + 3] > 8 }
    }
    return CGFloat((last ?? 0) + 1) * width / CGFloat(image.width)
  }

  private func assertOneLine(_ row: [MediaActionAppearance], from minimum: CGFloat, compact: Bool, name: String) {
    let one = height([row[0]], width: 2000, compact: compact)
    var narrowest: CGFloat = 1000
    for width in stride(from: CGFloat(1000), through: 200, by: -5) {
      guard abs(height(row, width: width, compact: compact) - one) < 1 else { break }
      narrowest = width
    }
    print("ROWFIT \(name) compact=\(compact) height=\(one) narrowest=\(narrowest)")
    XCTAssertLessThanOrEqual(narrowest, minimum, "«\(name)» wraps below \(narrowest)")
  }

  private func height(_ row: [MediaActionAppearance], width: CGFloat, compact: Bool) -> CGFloat {
    let view = MediaActionButtonRow(row) { _ in }
      .frame(width: width)
      .fixedSize(horizontal: false, vertical: true)
#if os(macOS)
    return NSHostingView(rootView: view).fittingSize.height
#else
    return UIHostingController(rootView: view.environment(\.horizontalSizeClass, compact ? .compact : .regular))
      .sizeThatFits(in: CGSize(width: width, height: 2000)).height
#endif
  }

  private func resume(_ title: String) -> MediaActionAppearance {
    MediaActionAppearance(id: .play, chrome: .playPill, systemImage: "play.fill", title: title,
                          progress: 0.3, accessibilityLabel: title)
  }

  private func pill(_ title: String) -> MediaActionAppearance {
    MediaActionAppearance(id: .trailer, chrome: .pill, systemImage: "", title: title, accessibilityLabel: title)
  }

  private func circle(_ id: MediaActionID, _ symbol: String) -> MediaActionAppearance {
    MediaActionAppearance(id: id, chrome: .circle, systemImage: symbol, accessibilityLabel: symbol)
  }
}
#endif
