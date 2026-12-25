import XCTest
@testable import PiraticMetadata

/// `/v1/watch` as the worker answers it (Анора, RU, measured 2026-11-29).
final class WhereToWatchTests: XCTestCase {
  private let body = """
  {"country":"RU","offers":[
   {"provider":{"id":"115","name":"Okko","logo":"https://image.tmdb.org/t/p/w154/okko.png"},"kinds":["flatrate","rent"],
    "countries":["RU"],"price":null,"url":"https://okko.tv/movie/anora","tvos":"okko://movie?uid=6bbb6577&type=MOVIE"},
   {"provider":{"id":"kp:START","name":"START","logo":null},"kinds":["flatrate","someday"],"countries":["RU"],
    "price":null,"url":"https://start.ru/watch/anora","tvos":null}
  ],"sources":["tmdb","justwatch","poiskkino"]}
  """

  func testDecodesOffersAndDropsUnknownKinds() throws {
    let dto = try JSONDecoder().decode(WhereToWatchClient.OffersDTO.self, from: Data(body.utf8))
    XCTAssertEqual(dto.offers.map(\.provider.name), ["Okko", "START"])
    XCTAssertEqual(dto.offers[0].kinds, [.flatrate, .rent])
    XCTAssertEqual(dto.offers[0].tvos?.scheme, "okko")
    XCTAssertNil(dto.offers[1].provider.logo)
    XCTAssertEqual(dto.offers[1].kinds, [.flatrate])
  }

  func testASearchIsNotThePage() throws {
    let body = """
    {"offers":[
     {"provider":{"id":"kp:START","name":"START"},"kinds":["flatrate"],"url":"https://start.ru/search?q=a","search":true},
     {"provider":{"id":"kinogo","name":"Kinogo"},"kinds":["free"],"url":"https://kinogo.li/80543-x.html"},
     {"provider":{"id":"2214","name":"CDA"},"kinds":["flatrate"],"url":null}]}
    """
    let offers = try JSONDecoder().decode(WhereToWatchClient.OffersDTO.self, from: Data(body.utf8)).offers
    XCTAssertEqual(offers.map(\.hasPage), [false, true, false])
  }

  /// Sasha 2026-12-25: «где ссылки нет … вести на гугл с названием сайта».
  func testAServiceOutsideTheTableIsSearchedByName() throws {
    let catalog = ServiceCatalog(defaults: nil)
    let url = try XCTUnwrap(catalog.search(watchName: "CDA", ru: nil, title: "Слово пацана", year: 2023, engine: .google))
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
    XCTAssertEqual(url.host(), "www.google.com")
    XCTAssertEqual(query, "CDA Слово пацана 2023")
    XCTAssertNil(catalog.search(watchName: "CDA", ru: nil, title: " ", year: 2023, engine: .google))
  }

  func testUntickedServicesAreHiddenAndNewOnesStay() throws {
    let offers = try JSONDecoder().decode(WhereToWatchClient.OffersDTO.self, from: Data(body.utf8)).offers
    XCTAssertEqual(offers.excluding(["115"]).map(\.provider.id), ["kp:START"])
    XCTAssertEqual(offers.excluding([]).count, 2)
  }

  func testQueryNeedsTMDBOrIMDb() {
    XCTAssertFalse(WatchQuery(tmdb: nil, imdb: nil, kinopoisk: 1, kinopub: 2, title: "x", year: nil, country: "RU").isAskable)
    let query = WatchQuery(tmdb: "movie/1064213", imdb: nil, kinopoisk: 5405057, kinopub: 9, title: "Anora", year: 2024,
                           country: "ALL", near: "AE")
    XCTAssertEqual(query.items().map(\.name), ["tmdb", "kp", "kinopub", "title", "year", "country", "near"])
  }
}
