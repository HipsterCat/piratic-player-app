//
//  MediaCardListTextTests.swift
//
//  A «Список» row says at least what a captioned poster does, and all its source sent.
//

import XCTest
import PiraticMedia
@testable import PiraticUI

final class MediaCardListTextTests: XCTestCase {

  private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
    Calendar.current.date(from: DateComponents(year: year, month: month, day: day))!
  }

  private func series(_ fill: (inout MediaCardListFacts.Values) -> Void) -> MediaCard {
    var card = MediaCard(id: -1, posterURL: "", title: "Викинги", isSeries: true, year: 2013,
                         genres: ["action", "drama"].compactMap { GenreVocabulary.genre(id: $0) },
                         originalTitle: "Vikings")
    card.listFacts = MediaCardListFacts(fill)
    return card
  }

  func testAFinishedSeriesSaysItsYearsCountriesAndLength() throws {
    let card = series {
      $0.releaseDate = day(2013, 3, 3)
      $0.endYear = 2020
      $0.countries = ["Канада", "Ирландия"]
      $0.seasons = 6
      $0.episodes = 89
      $0.russianAge = 18
    }
    let facts = try XCTUnwrap(MediaCardListText(card, language: .ru).facts)
    XCTAssertTrue(facts.hasPrefix("2013–2020\u{00A0}· Канада, Ирландия\u{00A0}· "), facts)
    XCTAssertTrue(facts.hasSuffix("6\u{00A0}сезонов, 89\u{00A0}серий\u{00A0}· 18+"), facts)
    XCTAssertTrue(facts.contains("Боевик, драма"), facts)
  }

  func testOnlyTheFirstRussianGenreIsCapital() {
    XCTAssertEqual(MediaCard.genreList(["Драма", "Ёлки", "R&B / соул", "К-поп"]), "Драма, ёлки, R&B / соул, К-поп")
    XCTAssertEqual(MediaCard.genreList(["Sci-Fi", "Action"]), "Sci-Fi, Action")
    XCTAssertEqual(MediaCard.genreList([]), "")
  }

  func testBothNamesWhicheverIsPreferred() {
    let text = MediaCardListText(series { _ in })
    XCTAssertEqual(Set([text.title, text.otherTitle]), ["Викинги", "Vikings"])
  }

  func testOneNameIsNotSaidTwice() {
    let card = MediaCard(id: 1, posterURL: "", title: "Dune", subtitle: "dune", originalTitle: "Dune")
    XCTAssertNil(MediaCardListText(card).otherTitle)
  }

  func testTheCopysQualityAndPeople() {
    var card = MediaCard(id: 1, posterURL: "", title: "Фильм", is4K: true, isHD: true, year: 1994)
    card.listFacts = MediaCardListFacts {
      $0.overview = "Первая строка.\r\n\r\nВторая строка."
      $0.runtimeMinutes = 142
      $0.audioTracks = 5
      $0.hasAC3 = true
      $0.voice = "Многоголосый"
      $0.cast = "А Б, В Г,, Д Е"
    }
    let text = MediaCardListText(card, language: .ru)
    XCTAssertEqual(text.quality, "4K\u{00A0}· AC3\u{00A0}· 5 аудиодорожек\u{00A0}· Многоголосый")
    XCTAssertEqual(text.overview?.contains("\n"), false)
    XCTAssertEqual(text.people?.hasSuffix(": А Б, В Г, Д Е"), true)
    XCTAssertEqual(text.facts?.hasPrefix("1994\u{00A0}· "), true)
  }

  func testATitleKnownByNameAloneHasNoEmptyLines() {
    let text = MediaCardListText(MediaCard(id: 1, posterURL: "", title: "Имя"))
    XCTAssertNil(text.facts)
    XCTAssertNil(text.quality)
    XCTAssertNil(text.overview)
    XCTAssertNil(text.people)
  }

  func testTheFactsSurviveACopiedCard() {
    let card = series { $0.episodes = 89 }
    XCTAssertEqual(card.withPosterURL("https://x/y.jpg").listFacts?.values.episodes, 89)
    XCTAssertEqual(card.withViewerState(.unknown).listFacts?.values.episodes, 89)
  }
}
