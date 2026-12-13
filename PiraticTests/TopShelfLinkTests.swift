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

  func testForeignAndMalformedURLsAreIgnored() {
    for raw in ["https://kino.pub/item/7", "piratic://title/", "piratic://title/abc", "piratic://episode/7", "piratic://play/7/x/2"] {
      XCTAssertNil(TopShelfLink(url: URL(string: raw)!), raw)
    }
  }
}
