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

  /// Sasha 2027-01-02, a series a day before its premiere: a page on a service, nothing to play.
  func testAnAnnouncedTitleIsComingNotOnTheService() throws {
    let body = """
    {"offers":[
     {"provider":{"id":"115","name":"Okko"},"kinds":["flatrate"],"url":"https://okko.tv/serial/a","coming":true,"from":"2027-01-07"},
     {"provider":{"id":"kp:Иви","name":"Иви"},"kinds":["flatrate"],"url":"https://www.ivi.ru/watch/a","coming":true},
     {"provider":{"id":"8","name":"Netflix"},"kinds":["flatrate"],"url":"https://www.netflix.com/title/1"}]}
    """
    let offers = try JSONDecoder().decode(WhereToWatchClient.OffersDTO.self, from: Data(body.utf8)).offers
    XCTAssertEqual(offers.map(\.isComing), [true, true, false])
    XCTAssertEqual(offers.map(\.isOnService), [false, false, true])
    let day = try XCTUnwrap(offers[0].comingDay)
    XCTAssertEqual(Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: day),
                   DateComponents(year: 2027, month: 1, day: 7))
    XCTAssertNil(offers[1].comingDay)
    let copy = WhereToWatchClient.offer(offers[0], url: offers[0].url)
    XCTAssertEqual([copy.isComing, copy.comingDay == day], [true, true])
  }

  func testAnUnreleasedTitleAsksWhatIsComing() {
    var query = WatchQuery(tmdb: "tv/248172", imdb: nil, kinopoisk: nil, kinopub: nil, title: "Baywatch", year: 2027, country: "RU")
    XCTAssertFalse(query.items().contains { $0.name == "soon" })
    query.isUnreleased = true
    XCTAssertEqual(query.items().last, URLQueryItem(name: "soon", value: "1"))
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
