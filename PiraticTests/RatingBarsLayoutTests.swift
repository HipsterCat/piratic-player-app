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
import PiraticMetadata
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

#if !os(tvOS)
  // Not on Apple TV: its ratings page is `MediaItemReviewsTVPage`, which has no bar cards, and the
  // strips below are measured for the text and corners of an iPhone, an iPad and a Mac.

  /// The last bar is always named: «100» is wider than its bar on a phone, and Charts dropped it.
  func testLastBarKeepsItsLabel() throws {
    for width in widths {
      for size in sizes {
        for step in [1, 10] {
          let named = try lastLabelInk(labelStep: step, width: width, size: size)
          XCTAssertGreaterThan(named, 20, "No label under the last bar at \(width) pt, \(size), step \(step)")
          let atEdges = try edgeInk(labelStep: step, width: width, size: size)
          XCTAssertLessThan(atEdges, 8, "A label is cut by the card's edge at \(width) pt, \(size), step \(step)")
        }
      }
    }
  }

  /// How far apart the darkest and the lightest pixel are under the last bar.
  private func lastLabelInk(labelStep: Int, width: CGFloat, size: DynamicTypeSize) throws -> Int {
    let image = try image(of: bars(imdb, labelStep: labelStep), width: width, size: size, name: "label-\(labelStep)")
    let scale = 2, padding = Int(BlockMetrics.padding)
    // A strip through the digits, over the end bar's middle: the label is centred there.
    let isStacked = size.isAccessibilitySize
    let plot = isStacked ? min(width - 2 * BlockMetrics.padding, 660) : (width < 600 ? 200 : 400)
    let slot = Int(plot) / 10
    let right = isStacked ? padding + Int(plot) - slot / 5 : Int(width) - padding
    let tall = isStacked ? 28 : 14
    // Two thirds of the slot: a whole one reached the «90» beside it and passed without «100».
    let reach = slot * 2 / 3
    let strip = CGRect(x: (right - reach) * scale, y: image.height - (padding + tall + 2) * scale,
                       width: reach * scale, height: tall * scale)
    return try contrast(of: image, in: strip)
  }

  /// The same over the card's outermost points beside the labels, above its rounded corners.
  private func edgeInk(labelStep: Int, width: CGFloat, size: DynamicTypeSize) throws -> Int {
    let image = try image(of: bars(imdb, labelStep: labelStep), width: width, size: size, name: "label-\(labelStep)")
    let scale = 2, inset = 2, padding = Int(BlockMetrics.padding)
    let tall = size.isAccessibilitySize ? 28 : 14
    let y = image.height - (padding + tall + 2) * scale
    return try [0, image.width - inset * scale].map { x in
      try contrast(of: image, in: CGRect(x: x, y: y, width: inset * scale, height: tall * scale))
    }.max() ?? 0
  }

  private func contrast(of image: CGImage, in strip: CGRect) throws -> Int {
    let crop = try XCTUnwrap(image.cropping(to: strip))
    var pixels = [UInt8](repeating: 0, count: crop.width * crop.height)
    let context = try XCTUnwrap(CGContext(data: &pixels, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                          bytesPerRow: crop.width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue))
    context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
    return Int(pixels.max() ?? 0) - Int(pixels.min() ?? 0)
  }

#endif

  /// What Trakt's comments praise and fault is in Trakt's card, under its numbers (Sasha, 2026-12-25).
  func testTraktCardHoldsItsInsights() throws {
    let insights = ReviewInsights(good: ["Stunning visuals and animation"], bad: ["Plot sometimes deteriorates"],
                                  commentCount: 20)
    func card(_ insights: ReviewInsights?) -> some View {
      TraktDistributionCard(score: ExternalRating(kind: .trakt, value: 8.2, votes: 739),
                            distribution: [1: 5, 6: 60, 8: 250, 10: 320],
                            stats: AudienceStats(watchers: 3_100, plays: 3_500, collectors: 0, comments: 20,
                                                 lists: 1_900, votes: 739, favorited: 118),
                            insights: insights,
                            url: URL(string: "https://trakt.tv/"))
    }
    for width in widths {
      let without = try snapshot(card(nil), width: width, size: .large, name: "trakt-bare")
      let with = try snapshot(card(insights), width: width, size: .large, name: "trakt")
      XCTAssertGreaterThan(with, without + 60, "Trakt's insights are not in its card at \(width) pt")
    }
  }

  /// AniList's four lists under its ten bars.
  func testAniListCardHoldsItsLists() throws {
    var rating = ExternalRating(kind: .aniList, value: 61, votes: 417)
    func card(_ rating: ExternalRating) -> some View {
      SourceBarsCard(rating: rating, logo: .aniList, bars: [19, 12, 29, 42, 79, 98, 68, 40, 16, 14],
                     url: URL(string: "https://anilist.co/"))
    }
    let without = rating
    rating.listCounts = .init(planning: 1_762, watching: 1_359, completed: 473, dropped: 400, favorites: 39)
    for width in widths {
      let bare = try snapshot(card(without), width: width, size: .large, name: "anilist-bare")
      let full = try snapshot(card(rating), width: width, size: .large, name: "anilist-lists")
      XCTAssertGreaterThan(full, bare + 30, "AniList's lists are not in its card at \(width) pt")
    }
  }

  /// Shikimori's ten bars and five lists, with a two-decimal score beside them.
  func testShikimoriCardHoldsItsLists() throws {
    var rating = ExternalRating(kind: .shikimori, value: 7.61, votes: 70)
    func card(_ rating: ExternalRating) -> some View {
      SourceBarsCard(rating: rating, logo: .shikimori, bars: [3, 2, 5, 12, 13, 16, 9, 7, 0, 3],
                     url: URL(string: "https://shikimori.io/"))
    }
    let without = rating
    rating.listCounts = .init(planning: 1_063, watching: 170, completed: 56, dropped: 116, onHold: 39)
    for width in widths {
      let bare = try snapshot(card(without), width: width, size: .large, name: "shikimori-bare")
      let full = try snapshot(card(rating), width: width, size: .large, name: "shikimori-lists")
      XCTAssertGreaterThan(full, bare + 30, "Shikimori's lists are not in its card at \(width) pt")
    }
  }

  /// MyShows' five stars beside a long count add no height, on the narrowest phone too.
  func testMyShowsStarsFitBesideTheScore() throws {
    for width in widths {
      for size in [DynamicTypeSize.large, .xxxLarge] {
        func card(stars: Double?) -> some View {
          RatingDistributionCard(title: "MediaItem_MyShowsRatingTitle", logo: .myShows, url: nil, score: "4.4",
                                 votes: 1_234_567, buckets: [], stars: stars, tint: .red) { EmptyView() }
        }
        let bare = try snapshot(card(stars: nil), width: width, size: size, name: "stars-none")
        let stars = try snapshot(card(stars: 4.4), width: width, size: size, name: "stars")
        XCTAssertEqual(stars, bare, accuracy: 0.5, "The stars made the card taller at \(width) pt, \(size)")
      }
      let score = ExternalRating(kind: .myShows, value: 4.4, votes: 126)
      _ = try snapshot(MyShowsStatsCard(score: score, stats: MyShowsStats(watching: 0, watchingTotal: 0, watched: 383), url: URL(string: "https://myshows.me/")),
                       width: width, size: .large, name: "myshows")
    }
  }

  /// The card's height at this width and text size.
  private func render(buckets: [Double], labelStep: Int, width: CGFloat, size: DynamicTypeSize,
                      name: String) throws -> CGFloat {
    try snapshot(bars(buckets, labelStep: labelStep), width: width, size: size, name: name)
  }

  private func bars(_ buckets: [Double], labelStep: Int) -> some View {
    RatingDistributionCard(title: Text(verbatim: "Оценки IMDb"), logo: .imdb,
                           url: URL(string: "https://www.imdb.com/"), score: "6.3", votes: 9_499,
                           buckets: buckets, tint: .yellow, labelStep: labelStep) { EmptyView() }
  }

  private func snapshot(_ card: some View, width: CGFloat, size: DynamicTypeSize, name: String) throws -> CGFloat {
    CGFloat(try image(of: card, width: width, size: size, name: name).height) / 2
  }

  private func image(of card: some View, width: CGFloat, size: DynamicTypeSize, name: String) throws -> CGImage {
    let card = card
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
    return image
  }
}
