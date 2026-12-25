import Foundation
import PiraticMetadata
import SwiftUI
import XCTest
@testable import PiraticUI

final class ReviewPresentationTests: XCTestCase {
  func testTraktTagKeepsItsNameAndLinksInTheFullReview() {
    let url = "https://app.trakt.tv/people/hunter-schafer"
    let review = Review(author: "Nickname", title: "", body: "[Hunter Schafer](\(url)) was great.\n\nMore thoughts.",
                        helpfulVotes: 14, source: .trakt, replyCount: 1, authorRating: 9)
    let card = ReviewPresentation(review, locale: Locale(identifier: "en_US"))

    XCTAssertNil(card.title)
    XCTAssertEqual(card.score, 4.5)
    XCTAssertEqual(card.counters.map(\.kind), [.replies, .likes])
    XCTAssertEqual(String(card.excerpt.characters), "Hunter Schafer was great. More thoughts.")
    for text in [card.excerpt, card.body] {
      let plain = ReviewPresentation.styled(text, linksEnabled: false)
      XCTAssertTrue(plain.runs.allSatisfy { $0.link == nil && $0.underlineStyle == nil })
    }
    let full = ReviewPresentation.styled(card.body, linksEnabled: true)
    XCTAssertEqual(String(full.characters), "Hunter Schafer was great.\n\nMore thoughts.")
    XCTAssertEqual(full.runs.compactMap(\.link), [URL(string: url)!])
  }

  func testLikesAndDislikesShowAsOneSignedSum() {
    let review = Review(author: "Viewer", title: "Title", body: "Review", helpfulVotes: 12, unhelpfulVotes: 2)
    let card = ReviewPresentation(review, locale: Locale(identifier: "ru_RU"))
    XCTAssertEqual(card.counters.map(\.kind), [.votes])
    XCTAssertEqual(card.counters.map(\.value), ["+10"])
    XCTAssertEqual(card.counters.first?.sign, 1)
    XCTAssertEqual(card.counters.first?.leadingSymbol, "hand.thumbsup")
    XCTAssertEqual(card.counters.first?.symbol, "hand.thumbsdown")

    let disliked = Review(author: "Viewer", title: "", body: "Review", unhelpfulVotes: 12, source: .myShows)
    let minus = ReviewPresentation(disliked, locale: Locale(identifier: "ru_RU"))
    XCTAssertEqual(minus.counters.map(\.value), ["\u{2212}12"])
    XCTAssertEqual(minus.counters.first?.sign, -1)
  }

  func testMustRatesOutOfTenWithItsHand() {
    let review = Review(author: "Viewer", title: "", body: "Review", helpfulVotes: 4, source: .must, authorRating: 9)
    let card = ReviewPresentation(review, locale: Locale(identifier: "ru_RU"))
    XCTAssertEqual(card.scale, 10)
    XCTAssertEqual(card.score, 9)
    XCTAssertEqual(card.counters.map(\.symbol), ["hand.raised"])
  }

  func testYandexRatesOutOfTen() {
    let review = Review(author: "Viewer", title: "", body: "Review", source: .yandex, authorRating: 6)
    let card = ReviewPresentation(review, locale: Locale(identifier: "ru_RU"))
    XCTAssertEqual(card.scale, 10)
    XCTAssertEqual(card.scoreText, "6")
  }

  func testCardsLeaveOutReactionsNobodyLeft() {
    for source in [MetadataSourceID.yandex, .trakt] {
      let review = Review(author: "Viewer", title: "", body: "Review", source: source)
      let card = ReviewPresentation(review, locale: Locale(identifier: "ru_RU"))
      XCTAssertEqual(card.counters.map(\.value), [""])
      XCTAssertFalse(card.hasCountedCounters)
    }
  }

  func testPublicationsAreFoundUnderTheNamesTheSitesPrint() {
    for name in ["The Hollywood Reporter", "Variety", "IndieWire", "The New York Times", "Common Sense Media",
                 "The A.V. Club", "The Telegraph (UK)", "TheWrap", "Wall Street Journal", "Los Angeles Times"] {
      XCTAssertNotNil(PublicationLogo(name), name)
    }
    XCTAssertNil(PublicationLogo("Time Out"))
    XCTAssertNil(PublicationLogo("InSession Film"))
  }

  func testNewPublicationNamesResolveToTheirOwnLogos() {
    let namesAndAssets = [
      ("Associated Press", "associatedpress"),
      ("AP", "associatedpress"),
      ("BBC", "bbc"),
      ("BBC.com", "bbc"),
      ("BBC Culture", "bbc"),
      ("Esquire", "esquire"),
      ("Mashable", "mashable"),
      ("Newsweek", "newsweek"),
      ("The New Yorker", "thenewyorker"),
      ("The Times (UK)", "thetimes"),
      ("Time", "time"),
    ]
    for (name, asset) in namesAndAssets {
      XCTAssertEqual(PublicationLogo(name)?.asset, "publications/\(asset)", name)
    }
  }

  /// Common Sense Media's file was replaced with a wider one and drew at half its size
  /// (Sasha, 2026-12-25).
  func testPublicationLogosKeepTheirFilesProportions() throws {
    let folder = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "Sources/PiraticUI/Media.xcassets/publications")
    for (asset, aspect) in PublicationLogo.logos.values {
      let svg = try String(contentsOf: folder.appending(path: "\(asset).imageset/\(asset).svg"), encoding: .utf8)
      let tag = try XCTUnwrap(svg.firstMatch(of: /<svg[^>]*>/), asset).output
      let size: (Double?, Double?)
      if let width = tag.firstMatch(of: /\swidth="([\d.]+)/), let height = tag.firstMatch(of: /\sheight="([\d.]+)/) {
        size = (Double(width.output.1), Double(height.output.1))
      } else {
        let box = try XCTUnwrap(tag.firstMatch(of: /viewBox="[-\d.]+ [-\d.]+ ([\d.]+) ([\d.]+)"/), asset).output
        size = (Double(box.1), Double(box.2))
      }
      let ratio = try XCTUnwrap(size.0, asset) / XCTUnwrap(size.1, asset)
      XCTAssertEqual(Double(aspect), ratio, accuracy: 0.03, asset)
    }
  }
}
