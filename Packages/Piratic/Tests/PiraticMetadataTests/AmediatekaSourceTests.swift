//
//  AmediatekaSourceTests.swift
//
//  The worker's answer (`workers/tmdb-proxy/src/amediateka.js`, `amediatekaTitle`), trimmed, for
//  «Дом дракона» (amediateka.ru/watch/series_31294_dom-drakona) on 2026-12-14.
//

import XCTest
@testable import PiraticMetadata

final class AmediatekaSourceTests: XCTestCase {
  func testScoreWithVotes() throws {
    let json = #"{"id":31294,"url":"https://www.amediateka.ru/watch/series_31294_dom-drakona","name":"Дом дракона","original":"House of the Dragon","year":2022,"kind":"series","score":{"value":9.2,"max":10,"votes":10701},"paid":["SVOD"],"assets":[],"seasons":[{"season":1,"id":31295,"url":"https://api.amediateka.tech/gateway/v1/cms/content/seasons/31295/"}]}"#
    let dto = try JSONDecoder().decode(AmediatekaTitleDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    AmediatekaSource.apply(dto, to: &meta)
    let score = try XCTUnwrap(meta.externalRatings.first)
    XCTAssertEqual(score.kind, .amediateka)
    XCTAssertEqual(score.value, 9.2)
    XCTAssertEqual(score.votes, 10701)
    XCTAssertEqual(score.score10, 9.2)
    XCTAssertEqual(score.url?.absoluteString, "https://www.amediateka.ru/watch/series_31294_dom-drakona")
  }

  func testMissAddsNothing() throws {
    let dto = try JSONDecoder().decode(AmediatekaTitleDTO.self, from: Data(#"{"id":null}"#.utf8))
    var meta = TitleMetadata()
    AmediatekaSource.apply(dto, to: &meta)
    XCTAssertTrue(meta.externalRatings.isEmpty)
  }
}
