//
//  HeroCreditLineLayoutTests.swift
//  PiraticTests
//
//  The title page's «В ролях» line wraps whole names rather than clipping the last one
//  with «…». tvOS used to force one line at the 640 pt people column (Sasha, 2026-12-17);
//  wrapping matches iPad and Mac (Sasha, 2026-12-21).
//
//  `PIRATIC_SNAPSHOT_DIR=/some/dir` also writes each rendering there as a PNG to look at.
//

import SwiftUI
import XCTest
@testable import Piratic
@testable import PiraticUI

@MainActor
final class HeroCreditLineLayoutTests: XCTestCase {

  /// Three long surnames that overflow the people column on every platform's type size.
  private let names = "Антон Пампушный, Максим Щеголев, Алексей Маклаков"
  private let role = "В ролях"

  /// tvOS's fixed 640 pt column; elsewhere the Mac/iPad 360 pt cap.
  private var columnWidth: CGFloat {
#if os(tvOS)
    MediaItemHeroView.tvCreditsColumnWidth
#else
    MediaItemHeroView.creditsColumnMaxWidth
#endif
  }

  /// The hero still names up to three leads — wrapping does not drop the third.
  func testHeroNamesUpToThreeLeads() {
    XCTAssertEqual(MediaItemHeroView.creditNameLimit, 3)
  }

  /// The phone's scores line measures its variants until one fits, so none is the one just
  /// tried again: each is a row of scores built and laid out (iphone_run.trace, 2027-01-01).
  func testPhoneScoresVariantsNeverRepeatALine() {
    let others: [MediaScoreLogo.Source] = [.tmdb, .trakt]
    for (kept, hasViews, plates) in [(others, true, false), (others, false, false), (others, true, true),
                                     (others, false, true), ([], true, false), ([], false, false)] {
      let variants = MediaItemHeroView.phoneScoresVariants(others: kept, hasViews: hasViews,
                                                           scorePlates: plates)
      XCTAssertFalse(variants.isEmpty)
      XCTAssertEqual(variants.map(\.id), Array(variants.indices))
      for (one, next) in zip(variants, variants.dropFirst()) {
        XCTAssertFalse(one.limit == next.limit && one.views == next.views && one.others == next.others
                       && one.votes == next.votes && one.totalVotes == next.totalVotes)
      }
      if !hasViews { XCTAssertFalse(variants.contains(where: \.views)) }
      // The fewest voters still give way one at a time, and the line can end up without them.
      if !kept.isEmpty {
        XCTAssertNil(variants.first?.others)
        XCTAssertTrue(variants.contains { $0.others?.count == 1 })
      }
    }
  }

  func testLongLeadNamesWrapInsideThePeopleColumn() throws {
    let wrapping = try render(wrappingLine, width: columnWidth, name: "credits-wrap")
    let truncated = try render(truncatedLine, width: columnWidth, name: "credits-trunc")
    XCTAssertLessThanOrEqual(wrapping.width, columnWidth + 0.5,
                             "wrapping names ran past the people column")
    XCTAssertGreaterThan(wrapping.height, truncated.height + 4,
                         "three long names must wrap, not sit on one clipped line")
  }

  /// The production modifier: wrap at the column, take as many lines as the names need.
  private var wrappingLine: some View {
    Text(verbatim: role + " " + names)
      .font(TypeScale.detailBody)
      .modifier(HeroCreditLineWrapping())
      .multilineTextAlignment(.leading)
      .frame(width: columnWidth, alignment: .leading)
  }

  /// What tvOS used to draw: one line ending in «…».
  private var truncatedLine: some View {
    Text(verbatim: role + " " + names)
      .font(TypeScale.detailBody)
      .lineLimit(1)
      .truncationMode(.tail)
      .multilineTextAlignment(.leading)
      .frame(width: columnWidth, alignment: .leading)
  }

  private func render(_ view: some View, width: CGFloat, name: String) throws -> CGSize {
    let content = view
      .environment(\.colorScheme, .dark)
      .foregroundStyle(Color.Piratic.text)
      .background(Color.black)
    let renderer = ImageRenderer(content: content)
    renderer.proposedSize = ProposedViewSize(width: width, height: nil)
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage, "nothing rendered at \(width) pt")
    if let dir = ProcessInfo.processInfo.environment["PIRATIC_SNAPSHOT_DIR"] {
      let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(Int(width)).png")
      if let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
      }
    }
    return CGSize(width: CGFloat(image.width) / renderer.scale,
                  height: CGFloat(image.height) / renderer.scale)
  }

#if os(iOS)
  /// The phone's poster ends above the words, which grow upward from Play.
  @MainActor
  func testPhonePosterMakesRoomForATallTitle() {
    let still: CGFloat = 382
    let full = (still * MediaItemHeroView.phonePosterShare).rounded()
    let box = (still * MediaItemHeroView.phonePlayAt).rounded() - MediaItemHeroView.actionsGap
    XCTAssertEqual(MediaItemHeroView.phonePosterHeight(still: still, titleHeight: 0), full)
    let tall = MediaItemHeroView.phonePosterHeight(still: still, titleHeight: 160)
    XCTAssertLessThan(tall, full)
    XCTAssertEqual(tall + MediaItemHeroView.phonePosterGap + 160, box)
    XCTAssertEqual(MediaItemHeroView.phonePosterHeight(still: still, titleHeight: 900),
                   (still * MediaItemHeroView.phonePosterMinShare).rounded())
  }
#endif
}
