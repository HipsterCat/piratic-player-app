//
//  TopShelfLinkTests.swift
//  PiraticTests
//

import XCTest
@testable import Piratic

final class TopShelfLinkTests: XCTestCase {
  func testLinksRoundTripThroughTheirURL() {
    for link in [TopShelfLink.title(128125), .play(127393), .episode(127393, season: 2, episode: 3)] {
      XCTAssertEqual(TopShelfLink(url: link.url), link)
    }
    XCTAssertEqual(TopShelfLink.title(7).url.absoluteString, "piratic://title/7")
    XCTAssertEqual(TopShelfLink.play(7).url.absoluteString, "piratic://play/7")
    XCTAssertEqual(TopShelfLink.episode(7, season: 1, episode: 2).url.absoluteString, "piratic://play/7/1/2")
  }

  /// A guest shelf's TMDB title carries its stand-in id (`ExternalTitle.itemID`, ≤ -1e9).
  func testTMDBStandInIDsRoundTrip() {
    let id = ExternalTitle(tmdbID: 1399, isSeries: true).itemID
    for link in [TopShelfLink.title(id), .play(id)] {
      XCTAssertEqual(TopShelfLink(url: link.url), link)
    }
  }

  func testForeignAndMalformedURLsAreIgnored() {
    for raw in ["https://kino.pub/item/7", "piratic://title/", "piratic://title/abc", "piratic://episode/7", "piratic://play/7/x/2"] {
      XCTAssertNil(TopShelfLink(url: URL(string: raw)!), raw)
    }
  }
}
