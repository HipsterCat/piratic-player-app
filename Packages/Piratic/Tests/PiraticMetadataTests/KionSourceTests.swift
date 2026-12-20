//
//  KionSourceTests.swift
//
//  The worker's answer (`workers/tmdb-proxy/src/kion.js`, `parseKionPage`), trimmed, for
//  «Декстер» (kion.ru/serial/dekster) on 2026-12-14.
//

import XCTest
@testable import PiraticMetadata

final class KionSourceTests: XCTestCase {
  func testScoreWithoutVotes() throws {
    let json = #"{"slug":"dekster","kind":"series","url":"https://kion.ru/serial/dekster","hid":"438168354","title":"Декстер®","year":2006,"score":9.1,"votes":null,"kinopoisk":8.3,"imdb":8.6,"paid":["SVOD"],"provider":"AMEDIATEKA","assets":[],"seasons":[]}"#
    let dto = try JSONDecoder().decode(KionTitleDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    KionSource.apply(dto, to: &meta)
    let score = try XCTUnwrap(meta.externalRatings.first)
    XCTAssertEqual(score.kind, .kion)
    XCTAssertEqual(score.value, 9.1)
    XCTAssertNil(score.votes)
    XCTAssertEqual(score.score10, 9.1)
    XCTAssertEqual(score.url?.absoluteString, "https://kion.ru/serial/dekster")
  }

  func testMissAddsNothing() throws {
    let dto = try JSONDecoder().decode(KionTitleDTO.self, from: Data(#"{"slug":null}"#.utf8))
    var meta = TitleMetadata()
    KionSource.apply(dto, to: &meta)
    XCTAssertTrue(meta.externalRatings.isEmpty)
  }

  func testPendingDecodes() throws {
    let dto = try JSONDecoder().decode(KionTitleDTO.self, from: Data(#"{"slug":null,"pending":true}"#.utf8))
    XCTAssertEqual(dto.pending, true)
  }
}
