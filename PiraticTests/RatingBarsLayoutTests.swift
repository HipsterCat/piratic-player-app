//
//  RatingBarsLayoutTests.swift
//  PiraticTests
//
//  The ratings page's bar cards keep every score label on one line at the narrowest card
//  an iPhone draws and at large Dynamic Type: IMDb's ten bars on an iPhone wrapped «10»
//  into «1» over «0» (Sasha, 2026-12-13). A wrapped label makes the card taller than
//  Douban's five-bar card of the same width, so the heights are compared.
//
//  `PIRATIC_SNAPSHOT_DIR=/some/dir` also writes each rendering there as a PNG to look at.
//

import SwiftUI
import XCTest
@testable import Piratic
@testable import PiraticUI

@MainActor
final class RatingBarsLayoutTests: XCTestCase {

  /// IMDb's ten, a real spread (Сделка, 9 499 votes).
  private let imdb: [Double] = [180, 60, 70, 160, 640, 1_610, 2_230, 1_480, 560, 510]
  private let douban: [Double] = [6, 31, 47, 14, 2]

  /// Card widths: iPhone SE / 13 mini, a 6.1″ iPhone, an iPad column, a Mac window.
  private let widths: [CGFloat] = [343, 361, 600, 900]
  private let sizes: [DynamicTypeSize] = [.large, .xxxLarge, .accessibility1, .accessibility5]

  func testTenBarsNeverTallerThanFive() throws {
    for width in widths {
      for size in sizes {
        let five = try render(buckets: douban, labelStep: 1, width: width, size: size, name: "douban")
        let ten = try render(buckets: imdb, labelStep: 1, width: width, size: size, name: "imdb")
        let anilist = try render(buckets: imdb, labelStep: 10, width: width, size: size, name: "anilist")
        XCTAssertLessThanOrEqual(ten, five + 0.5, "IMDb labels wrapped at \(width) pt, \(size)")
        XCTAssertLessThanOrEqual(anilist, five + 0.5, "AniList labels wrapped at \(width) pt, \(size)")
      }
    }
  }

  /// The card's height at this width and text size.
  private func render(buckets: [Double], labelStep: Int, width: CGFloat, size: DynamicTypeSize,
                      name: String) throws -> CGFloat {
    let card = RatingDistributionCard(title: Text(verbatim: "Оценки IMDb"), score: "6.3", votes: 9_499,
                                      buckets: buckets, tint: .yellow, labelStep: labelStep) { EmptyView() }
      .frame(width: width)
      .environment(\.dynamicTypeSize, size)
      .environment(\.colorScheme, .dark)
      .background(Color.black)
    let renderer = ImageRenderer(content: card)
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage, "nothing rendered at \(width) pt, \(size)")
    if let dir = ProcessInfo.processInfo.environment["PIRATIC_SNAPSHOT_DIR"] {
      let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(Int(width))-\(size).png")
      if let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
      }
    }
    return CGFloat(image.height) / renderer.scale
  }
}
