//
//  WinkSourceTests.swift
//
//  The worker's answer (`workers/tmdb-proxy/src/wink.js`, `winkTitle`), trimmed, for
//  «Пираты XXI века» (wink.ru/media_items/149635861) on 2026-12-14.
//

import XCTest
@testable import PiraticMetadata

final class WinkSourceTests: XCTestCase {
  func testScoreWithoutVotes() throws {
    let json = #"{"id":149635861,"url":"https://wink.ru/media_items/149635861","name":"Пираты XXI века","year":2026,"kind":"series","score":{"value":8.6,"max":10},"seasons":[{"season":1,"url":"https://wink.ru/media_items/149635862","episodes":[{"episode":1,"title":null,"still":"https://images.restream-media.net/images/dapuk18mifeejgtaur60.jpg","duration":2651,"overview":null}]}]}"#
    let dto = try JSONDecoder().decode(WinkTitleDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    WinkSource.apply(dto, to: &meta)
    let score = try XCTUnwrap(meta.externalRatings.first)
    XCTAssertEqual(score.kind, .wink)
    XCTAssertEqual(score.value, 8.6)
    XCTAssertNil(score.votes)
    XCTAssertEqual(score.score10, 8.6)
    XCTAssertEqual(score.url?.absoluteString, "https://wink.ru/media_items/149635861")
  }

  func testMissAddsNothing() throws {
    let dto = try JSONDecoder().decode(WinkTitleDTO.self, from: Data(#"{"id":null}"#.utf8))
    var meta = TitleMetadata()
    WinkSource.apply(dto, to: &meta)
    XCTAssertTrue(meta.externalRatings.isEmpty)
  }

  func testPendingDecodes() throws {
    let dto = try JSONDecoder().decode(WinkTitleDTO.self, from: Data(#"{"id":null,"pending":true}"#.utf8))
    XCTAssertEqual(dto.pending, true)
    XCTAssertNil(try JSONDecoder().decode(WinkTitleDTO.self, from: Data(#"{"id":null}"#.utf8)).pending)
  }
}
