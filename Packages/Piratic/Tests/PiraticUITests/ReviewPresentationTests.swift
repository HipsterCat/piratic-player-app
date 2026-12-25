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
}
