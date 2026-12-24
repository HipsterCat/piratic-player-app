//
//  KinoMailSourceTests.swift
//
//  The worker's answer (`workers/tmdb-proxy/src/kinomail.js`) for «Бедняков +1»
//  (kino.mail.ru/tvshow_911944_provodnik) on 2026-12-23.
//

import XCTest
@testable import PiraticMetadata

final class KinoMailSourceTests: XCTestCase {
  private func rating(_ json: String) throws -> ExternalRating? {
    KinoMailSource.rating(try JSONDecoder().decode(KinoMailRatingDTO.self, from: Data(json.utf8)))
  }

  func testScoreWithVotesAndPage() throws {
    let score = try XCTUnwrap(rating(#"{"kinomail":{"id":"911944","title":"Бедняков +1","year":2016,"value":8,"votes":102,"url":"https://kino.mail.ru/tvshow_911944_provodnik/","imdb":null}}"#))
    XCTAssertEqual(score.kind, .kinoMail)
    XCTAssertEqual(score.value, 8)
    XCTAssertEqual(score.votes, 102)
    XCTAssertEqual(score.score10, 8)
    XCTAssertEqual(score.kind.serviceKey, "kinomail")
    XCTAssertEqual(score.url?.absoluteString, "https://kino.mail.ru/tvshow_911944_provodnik/")
  }

  func testNoScoreYet() throws {
    XCTAssertNil(try rating(#"{"kinomail":null,"reason":"no_rating","id":"936235","url":"https://kino.mail.ru/tvshow_936235_chto_bilo_dalshe/"}"#))
    XCTAssertNil(try rating(#"{"kinomail":null,"pending":true}"#))
  }

  func testAskedOnlyWithAYear() throws {
    let base = try XCTUnwrap(URL(string: "https://w.test"))
    func url(year: Int) -> URL? {
      KinoMailSource.url(base: base, identity: MediaIdentity(
        kinopubId: 7, imdb: nil, kinopoisk: nil, title: "Орёл и решка", originalTitle: "", year: year, isSeries: true))
    }
    XCTAssertNil(url(year: 0))
    let items = try XCTUnwrap(URLComponents(url: XCTUnwrap(url(year: 2011)), resolvingAgainstBaseURL: false)?.queryItems)
    XCTAssertEqual(items.map(\.name), ["ru", "year", "series"])
    XCTAssertEqual(items.map(\.value), ["Орёл и решка", "2011", "1"])
  }
}
