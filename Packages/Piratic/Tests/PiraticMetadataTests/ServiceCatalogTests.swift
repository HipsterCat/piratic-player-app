//
//  ServiceCatalogTests.swift
//
//  The worker's `/v1/services` rows (workers/tmdb-proxy/src/services.js), a few of them, and
//  Sasha's pages from 2026-12-19.
//

import XCTest
@testable import PiraticMetadata

final class ServiceCatalogTests: XCTestCase {
  private func catalog() throws -> ServiceCatalog {
    let json = #"""
    {"version":1,"services":[
      {"key":"wink","name":"Wink","group":"watch","hosts":["wink.ru"],"paths":[{"match":"^/media_items/(\\d+)","value":"$1"}],"value":"^\\d{1,12}$","page":"https://wink.ru/media_items/{value}","page_series":null,"search":"https://wink.ru/search?query={query}","access":"flatrate","watch_name":"Wink"},
      {"key":"ivi","name":"Иви","group":"watch","hosts":["ivi.ru","www.ivi.ru"],"paths":[{"match":"^/watch/([a-z0-9_-]{1,160})","value":"$1"}],"value":"^(?:(?:compilation|video)/)?[a-z0-9_-]{1,160}$","page":"https://www.ivi.ru/watch/{tail}","page_series":null,"search":"https://www.ivi.ru/search?ivi_search={query}","access":"flatrate","watch_name":"Иви"},
      {"key":"okko","name":"Okko","group":"watch","hosts":["okko.tv"],"paths":[{"match":"^/(serial|movie|sport)/([a-z0-9-]{1,160})","value":"$1/$2"}],"value":"^(serial|movie|sport)/[a-z0-9-]{1,160}$","page":"https://okko.tv/{value}","page_series":null,"search":"https://okko.tv/search/{query}","access":"flatrate","watch_name":"Okko"},
      {"key":"ctc","name":"СТС","group":"tv","hosts":["ctc.ru"],"paths":[{"match":"^/projects/(serials|shows|movies|films|cartoons)/([a-z0-9-]{1,160})","value":"$1/$2"}],"value":"^(serials|shows|movies|films|cartoons)/[a-z0-9-]{1,160}$","page":"https://ctc.ru/projects/{value}/","page_series":null,"search":null,"access":"free","watch_name":"СТС"},
      {"key":"kinopoisk","name":"Кинопоиск","group":"base","hosts":["kinopoisk.ru","www.kinopoisk.ru"],"paths":[{"match":"^/(?:film|series)/(\\d+)(?=/|\\?|$)","value":"$1"}],"value":"^\\d{1,9}$","page":"https://www.kinopoisk.ru/film/{value}/","page_series":"https://www.kinopoisk.ru/series/{value}/","search":null,"access":null,"watch_name":"Кинопоиск"},
      {"key":"anisearch","name":"aniSearch","group":"anime","hosts":["anisearch.com"],"paths":[{"match":"^/anime/(\\d+)","value":"$1"}],"value":"^\\d{1,7}$","page":"https://www.anisearch.com/anime/{value}","page_series":null,"search":null,"access":null,"watch_name":"aniSearch"},
      {"key":"youtube","name":"YouTube","group":"watch","hosts":["youtube.com","youtu.be"],"paths":[{"match":"^/[^?]*\\?(?:.*&)?list=((?:PL|OL|FL|UU|EC)[A-Za-z0-9_-]{10,60})(?=&|$)","value":"$1"}],"value":"^(PL|OL|FL|UU|EC)[A-Za-z0-9_-]{10,60}$","page":"https://www.youtube.com/playlist?list={value}","page_series":null,"search":null,"access":"free","watch_name":"YouTube","keeps_case":true},
      {"key":"kinogo","name":"Kinogo","group":"watch","hosts":["kinogo.li","kinogo.*"],"paths":[{"match":"^/(?:[^?]*/)?(\\d{1,9})-[^/?]{1,200}\\.html","value":"$1"}],"value":"^\\d{1,9}$","page":"https://kinogo.li/{value}-x.html","page_series":null,"search":null,"access":null,"watch_name":"Kinogo","keeps_case":false,"lampac":{"modules":["kinogo"],"param":"href","value":"{value}-x.html"}},
      {"key":"seasonvar","name":"Seasonvar","group":"watch","hosts":["seasonvar.ru","seasonvar.*"],"paths":[{"match":"^/(serial-\\d{1,9}-[^/?#]{1,140}?)\\.html","value":"$1"}],"value":"^serial-\\d{1,9}-[A-Za-z0-9._-]{1,140}$","page":"http://seasonvar.ru/{value}.html","page_series":null,"search":null,"access":"free","watch_name":"Seasonvar","keeps_case":true}
    ]}
    """#
    struct Answer: Decodable { let services: [ServiceInfo] }
    let services = try JSONDecoder().decode(Answer.self, from: Data(json.utf8)).services
    let catalog = ServiceCatalog(defaults: nil)
    catalog.install(services)
    return catalog
  }

  func testPagesBecomeIDs() throws {
    let catalog = try catalog()
    XCTAssertEqual(catalog.parse("https://wink.ru/media_items/149635861?utm_source=kp")?.value, "149635861")
    XCTAssertEqual(catalog.parse("https://www.ivi.ru/watch/asyi-alyaski")?.source, "ivi")
    XCTAssertEqual(catalog.parse("okko.tv/serial/arsenev")?.value, "serial/arsenev")
    XCTAssertEqual(catalog.parse("https://ctc.ru/projects/serials/nyanka-v-pogonah/video/1-sezon/3-serija/")?.value,
                   "serials/nyanka-v-pogonah")
    XCTAssertEqual(catalog.parse("https://www.anisearch.com/anime/15,ajimu-kaigan-monogatari")?.value, "15")
    XCTAssertNil(catalog.parse("https://hd.kinopoisk.ru/film/4c1b0e7a2f3d"))
    XCTAssertNil(catalog.parse("https://wink.ru/search?query=x"))
    XCTAssertNil(catalog.parse("https://evil-ivi.ru/watch/x"))
    XCTAssertNil(catalog.parse("https://www.anisearch.com/anime/15", only: "wink"))
  }

  /// Sasha 2027-01-01: the three ways to name a Wikidata item, refused one after another.
  func testBareIDsAndWikipediaArticles() {
    let catalog = ServiceCatalog(defaults: nil)
    catalog.install([
      ServiceInfo(key: "imdb", name: "IMDb", group: "base", hosts: ["imdb.com"], value: #"^tt\d{5,10}$"#),
      ServiceInfo(key: "tmdb", name: "TMDB", group: "base", hosts: ["themoviedb.org"], value: #"^(movie|tv)/\d+$"#),
      ServiceInfo(key: "wikidata", name: "Wikidata", group: "base", hosts: ["wikidata.org"],
                  paths: [.init(match: #"^/(?:wiki|entity)/(?:(?:Special:(?:EntityPage|EntityData)|Item)[/:])?(Q\d+)"#, value: "$1")],
                  value: #"^Q\d+$"#),
    ])
    for text in ["Q4306671", " q4306671 ", "https://www.wikidata.org/wiki/Special:EntityPage/Q4306671"] {
      XCTAssertEqual(catalog.parse(text)?.source, "wikidata", text)
      XCTAssertEqual(catalog.parse(text)?.value, "Q4306671", text)
    }
    XCTAssertEqual(catalog.parse("tt0133093")?.source, "imdb")
    XCTAssertEqual(catalog.parse("tv/1399")?.value, "tv/1399")
    XCTAssertNil(catalog.parse("17975"))
    XCTAssertNil(catalog.parse("Q4306671", only: "imdb"))
    XCTAssertNil(catalog.parse("ruw385283"), "no such service in the table")

    XCTAssertNotNil(ServiceCatalog.wikipediaPage("https://ru.wikipedia.org/wiki/%D0%9C%D1%83%D0%B7"))
    XCTAssertNotNil(ServiceCatalog.wikipediaPage("en.m.wikipedia.org/wiki/Dune_(2021_film)"))
    XCTAssertNil(ServiceCatalog.wikipediaPage("https://evilwikipedia.org/wiki/Dune"))
    XCTAssertNil(ServiceCatalog.wikipediaPage("Q4306671"))
  }

  /// Sasha 2026-12-23: a pasted playlist vanished on save. Its id keeps its case, and a link that
  /// does not fit says why.
  func testYouTubePlaylistAndLinkProblems() throws {
    let catalog = try catalog()
    let list = "PLGRhcC_vtOrbghDNlDhKAzfFR1fNNcm4H"
    let found = catalog.parse("https://www.youtube.com/playlist?list=\(list)")
    XCTAssertEqual(found?.source, "youtube")
    XCTAssertEqual(found?.value, list)
    XCTAssertEqual(catalog.page("youtube", value: list)?.absoluteString, "https://www.youtube.com/playlist?list=\(list)")
    guard case .notATitle(let service) = catalog.problem("https://www.youtube.com/@gmanetwork") else { return XCTFail() }
    XCTAssertEqual(service.key, "youtube")
    XCTAssertEqual(catalog.problem("https://www.example.com/show/1"), .unknownSite("example.com"))
    XCTAssertEqual(catalog.problem("Home Sweet Home"), .notALink)
  }

  /// Sasha 2026-12-23: a kinogo.li page is an id, and Lampac is asked for that very page.
  func testKinogoPageGoesToLampac() throws {
    let catalog = try catalog()
    for link in ["https://kinogo.li/97408-komandy-15-12-2026.html", "https://www.kinogo.zone/serial/97408-komandy-15-12-2026.html"] {
      let found = catalog.parse(link)
      XCTAssertEqual(found?.source, "kinogo", link)
      XCTAssertEqual(found?.value, "97408", link)
    }
    XCTAssertNil(catalog.parse("https://evilkinogo.li/1-a.html"))
    XCTAssertNil(catalog.parse("https://kinogo.li.evil.com/1-a.html"))
    XCTAssertEqual(catalog.lampacPages(["kinogo": "97408", "wink": "7"]),
                   ["kinogo": URLQueryItem(name: "href", value: "97408-x.html")])
  }

  /// Sasha 2026-12-30: a link copied from Google's results is the page it leads to.
  func testGoogleResultLinkIsThePageItLeadsTo() throws {
    let catalog = try catalog()
    let page = "serial-51880-El_f-reinkarnator_dostigshij_vershin_magii_stal_zhivoj_legendoj_blagodarya_svoej_dolgoj_zhizni"
    let found = catalog.parse("https://www.google.com/url?opi=89978449&q=https://seasonvar.ru/\(page).html&sa=U&sqi=2&ved=2ahUKEwjiifzV_PuYAxXaC4AAHZ2fBPgQFnoECCkQAQ&usg=AOvVaw3ngVhZc64kLCSsYzG6Jrsw")
    XCTAssertEqual(found?.source, "seasonvar")
    XCTAssertEqual(found?.value, page)
    let list = "PLGRhcC_vtOrbghDNlDhKAzfFR1fNNcm4H"
    for link in ["https://www.google.co.uk/url?sa=t&url=https%3A%2F%2Fwww.youtube.com%2Fplaylist%3Flist%3D\(list)&usg=x",
                 "google.ru/url?q=https%3A%2F%2Fwww.youtube.com%2Fplaylist%3Fa%3D1%26list%3D\(list)&sa=U"] {
      XCTAssertEqual(catalog.parse(link)?.value, list, link)
    }
    // The reason names the page's own site, not Google.
    XCTAssertEqual(catalog.problem("https://www.google.com/url?q=https://www.example.com/show/1&sa=U"), .unknownSite("example.com"))
    for other in ["https://www.google.com/search?q=https://wink.ru/media_items/7", "https://evil-google.com/url?q=https://wink.ru/media_items/7",
                  "https://www.google.com/url?q=wink", "serial/arsenev"] {
      XCTAssertEqual(ServiceCatalog.unwrapped(other), other)
      XCTAssertNil(catalog.parse(other), other)
    }
  }

  /// Sasha 2027-01-01: a card opened in Yandex's search, its object inside `ento`.
  func testYandexSearchCardLinkIsItsObject() {
    let link = "https://yandex.ru/search/?text=%D0%BC%D1%83%D0%B7%D1%8B%D0%BA%D0%B0%D0%BB%D1%8C%D0%BD%D1%8B%D0%B9%20%D1%80%D0%B8%D0%BD%D0%B3&ento=0oCglydXczODUyODMYAiIxZ8c"
    XCTAssertEqual(ServiceCatalog.yandexEntity(link), "ruw385283")
    XCTAssertEqual(ServiceCatalog.unwrapped(link), "https://ya.ru/video/movies/entity?onto_id=ruw385283")
    for other in ["https://yandex.ru/search/?text=a", "https://yandex.ru/search/?ento=0o", "https://yandex.ru/search/?ento=0oCglydXcz",
                  "https://example.com/search/?ento=0oCglydXczODUyODMYAiIxZ8c"] {
      XCTAssertEqual(ServiceCatalog.unwrapped(other), other)
    }
  }

  func testIDsBecomePagesAndSearches() throws {
    let catalog = try catalog()
    XCTAssertEqual(catalog.page("ivi", value: "compilation/9187")?.absoluteString, "https://www.ivi.ru/watch/9187")
    XCTAssertEqual(catalog.page("kinopoisk", value: "277537", series: true)?.absoluteString,
                   "https://www.kinopoisk.ru/series/277537/")
    XCTAssertNil(catalog.page("wink", value: "not a number"))
    XCTAssertEqual(catalog.search("okko", ru: "любовь", title: "Love")?.absoluteString,
                   "https://okko.tv/search/%D0%BB%D1%8E%D0%B1%D0%BE%D0%B2%D1%8C")
    XCTAssertNil(catalog.search("ctc", ru: "Нянька", title: nil))
    XCTAssertEqual(catalog.siteQuery("ctc", ru: "Нянька в погонах", title: "Nanny", year: 2026),
                   "site:ctc.ru Нянька в погонах 2026 Nanny")
    let link = catalog.link("ctc", value: nil, series: true, ru: "Нянька", title: nil, year: 2026, engine: .yandex)
    XCTAssertEqual(link?.host, "yandex.ru")
    XCTAssertEqual(catalog.service(watchName: "Иви")?.key, "ivi")
  }

  // MARK: - A link in the search field

  func testALinkOrAnIMDbIDNamesOneTitle() {
    for text in ["https://www.kinopoisk.ru/film/301/", "kinopoisk.ru/film/301", "Матрица https://www.kinopoisk.ru/film/301/",
                 " tt0133093 ", "TT0133093", "https://kino.pub/item/view/56"] {
      XCTAssertTrue(ServiceCatalog.namesOneTitle(text), text)
    }
    for text in ["Матрица", "12345", "1917", "S.W.A.T.", "Mr. Robot", "Face/Off", "tt", "9-1-1", ""] {
      XCTAssertFalse(ServiceCatalog.namesOneTitle(text), text)
    }
  }

  func testKinopubIDComesFromAnyMirror() {
    XCTAssertEqual(ServiceCatalog.kinopubID(inLink: "https://some-mirror.site/item/view/56/s1e2"), 56)
    XCTAssertEqual(ServiceCatalog.kinopubID(inLink: "Смотри https://kino.watch/item/view/129358"), 129358)
    XCTAssertNil(ServiceCatalog.kinopubID(inLink: "https://www.kinopoisk.ru/film/301/"))
  }

  func testSearchAnswerCarriesTitlesTMDBLacks() {
    let json = #"{"page":1,"total_pages":1,"total_results":1,"results":[],"catalog":[{"query":"kinopub:777","kind":"movie","title":{"ru":"Концерт","original":null},"year":2011,"watch":[{"provider":"kinopub","id":777}]}]}"#
    let found = CatalogTitlesClient.searchCatalog(Data(json.utf8))
    XCTAssertEqual(found.map(\.kinopubIDs), [[777]])
    XCTAssertEqual(found.first?.title?.ru, "Концерт")
    XCTAssertEqual(CatalogTitlesClient.searchCatalog(Data(#"{"results":[]}"#.utf8)), [])
  }
}
