//
//  TrendingKeysTests.swift
//
//  `/3/trending/{kind}/week` → `movie/603`-style keys, the Home hero's TMDB side.
//

import XCTest
@testable import PiraticMetadata

final class TrendingKeysTests: XCTestCase {
  func testAllKeepsOrderAndDropsPeople() {
    let json = """
    {"page":1,"results":[
      {"id":1311031,"media_type":"movie","title":"A"},
      {"id":4242,"media_type":"person","name":"Someone"},
      {"id":1399,"media_type":"tv","name":"B"},
      {"id":0,"media_type":"movie"}
    ]}
    """
    XCTAssertEqual(CatalogTitlesClient.trendingKeys(Data(json.utf8), kind: .all), ["movie/1311031", "tv/1399"])
  }

  /// `/3/network/49` as the worker answered it (2026-12-23); a studio with no address sends "".
  func testACompanyPage() throws {
    let json = #"{"headquarters":"New York City, New York","homepage":"https://www.hbo.com","id":49,"logo_path":"/tuomPhY2UtuPTqqFnKMVHvSb724.png","name":"HBO","origin_country":"US"}"#
    let hbo = try XCTUnwrap(CatalogTitlesClient.company(Data(json.utf8)))
    XCTAssertEqual(hbo.name, "HBO")
    XCTAssertEqual(hbo.country, "US")
    XCTAssertEqual(hbo.headquarters, "New York City, New York")
    XCTAssertEqual(hbo.homepage?.absoluteString, "https://www.hbo.com")
    XCTAssertEqual(hbo.logoURL?.lastPathComponent, "tuomPhY2UtuPTqqFnKMVHvSb724.png")
    let proxied = CatalogTitlesClient.company(Data(json.utf8), proxyBase: URL(string: "https://proxy.example"))
    XCTAssertNotEqual(proxied?.logoURL?.host, "image.tmdb.org", "blocked in some networks")
    let bare = CatalogTitlesClient.company(Data(#"{"id":1,"name":"A","headquarters":"","homepage":"","logo_path":null}"#.utf8))
    XCTAssertNil(bare?.headquarters)
    XCTAssertNil(bare?.homepage)
    XCTAssertNil(bare?.logoURL)
  }

  func testTypedListTakesTheKindAsked() {
    let json = #"{"results":[{"id":603},{"id":604}]}"#
    XCTAssertEqual(CatalogTitlesClient.trendingKeys(Data(json.utf8), kind: .tv), ["tv/603", "tv/604"])
  }

  /// `/v1/title?kinopub=100,124447,99999999` as the worker answered it (2026-12-14): the
  /// cards' fresh IMDb / Kinopoisk numbers come back by `kinopub:` query, unknown cards in
  /// `missing`.
  func testKinopubBatchAnswerCarriesRatings() throws {
    let json = #"""
    {"results":[
      {"query":"kinopub:100","ratings":{"imdb":{"value":7.5,"votes":719508},"kinopoisk":{"value":7.9,"votes":566866},"tvoe":{"value":9.6,"votes":null}},"watch":[{"provider":"kinopub","id":100}]},
      {"query":"kinopub:124447","ratings":{"imdb":{"value":6.4,"votes":137414},"kinopoisk":{"value":6.2,"votes":25429}}}
    ],"missing":["kinopub:99999999"]}
    """#
    let titles = try XCTUnwrap(CatalogTitlesClient.results(Data(json.utf8)))
    XCTAssertEqual(titles.map(\.query), ["kinopub:100", "kinopub:124447"])
    XCTAssertEqual(titles[0].ratings["imdb"]?.value, 7.5)
    XCTAssertEqual(titles[0].ratings["imdb"]?.votes, 719508)
    XCTAssertEqual(titles[1].ratings["kinopoisk"]?.value, 6.2)
    XCTAssertEqual(titles[0].kinopubIDs, [100])
  }

  func testNotTrendingIsNil() {
    XCTAssertNil(CatalogTitlesClient.trendingKeys(Data(#"{"error":"x"}"#.utf8), kind: .all))
  }

  func testListTitlesReadNamesYearsAndKinds() {
    let json = """
    {"results":[
      {"id":603,"media_type":"movie","title":"Матрица","original_title":"The Matrix","release_date":"1999-03-30","poster_path":"/p.jpg","vote_average":8.2,"vote_count":26000},
      {"id":4242,"media_type":"person","name":"Someone"},
      {"id":1399,"media_type":"tv","name":"Игра престолов","original_name":"Game of Thrones","first_air_date":"2011-04-17"},
      {"id":7,"media_type":"movie","title":""}
    ]}
    """
    let titles = CatalogTitlesClient.listTitles(Data(json.utf8), kind: nil)
    XCTAssertEqual(titles?.map(\.key), ["movie/603", "tv/1399"])
    XCTAssertEqual(titles?.first?.title, "Матрица")
    XCTAssertEqual(titles?.first?.originalTitle, "The Matrix")
    XCTAssertEqual(titles?.first?.year, 1999)
    XCTAssertEqual(titles?.last?.isSeries, true)
    XCTAssertEqual(titles?.last?.year, 2011)
  }

  func testTypedListTitlesTakeTheKindAsked() {
    let json = #"{"results":[{"id":1399,"name":"B","first_air_date":""}]}"#
    let titles = CatalogTitlesClient.listTitles(Data(json.utf8), kind: "tv")
    XCTAssertEqual(titles?.first?.key, "tv/1399")
    XCTAssertNil(titles?.first?.year)
  }

  func testListTitleKnowsItsReleaseDay() throws {
    let json = #"""
    {"results":[
      {"id":1,"title":"Out","release_date":"2026-11-20"},
      {"id":2,"title":"Coming","release_date":"2026-12-18"},
      {"id":3,"title":"Unannounced","release_date":""}
    ]}
    """#
    let titles = try XCTUnwrap(CatalogTitlesClient.listTitles(Data(json.utf8), kind: "movie"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12)))
    XCTAssertEqual(titles.map(\.releaseDay), ["2026-11-20", "2026-12-18", nil])
    XCTAssertEqual(titles.map { $0.isReleased(today: today) }, [true, false, false])
    XCTAssertEqual(titles[0].releaseDate.map { calendar.component(.day, from: $0) }, 20)
  }

  func testUntranslatedScriptNamesAskForEnglish() throws {
    let json = #"{"results":[{"id":1,"title":"किंग"},{"id":2,"title":"Дюна"},{"id":3,"title":"Recep İvedik 8"},{"id":4,"title":"ちびまる子ちゃん"}]}"#
    let titles = try XCTUnwrap(CatalogTitlesClient.listTitles(Data(json.utf8), kind: "movie"))
    XCTAssertEqual(titles.map(CatalogTitlesClient.needsEnglishName), [true, false, false, true])
  }

  func testComingRowsSayWhenTheyAreOutAtHome() throws {
    let json = #"""
    {"view":"rows","results":[
      {"id":1,"type":"tv","title":"A","ids":{"tmdb":"tv/1"},"sources":{},"release":{"kind":"season","date":"2026-12-24","season":6}},
      {"id":2,"type":"movie","title":"B","ids":{"tmdb":"movie/2"},"sources":{},"release":{"kind":"later","date":"2026-12-24"}},
      {"id":3,"type":"movie","title":"C","ids":{"tmdb":"movie/3"},"sources":{}}
    ]}
    """#
    let titles = try XCTUnwrap(CatalogTitlesClient.listTitles(Data(json.utf8), kind: nil))
    XCTAssertEqual(titles.map { $0.row?.release?.kind }, [.season, nil, nil], "a kind not known here is no release")
    XCTAssertEqual(titles[0].row?.release?.season, 6)
    let day = try XCTUnwrap(titles[0].homeReleaseDate)
    XCTAssertEqual(Calendar.current.dateComponents([.month, .day], from: day), DateComponents(month: 12, day: 24))
  }

  /// Our rows (`view=rows`, piratic-watch src/rows.js): the card's words plus everything the
  /// title's page draws before it asks for anything.
  func testOurRowsReadAsListTitlesWithTheirFacts() throws {
    let json = #"""
    {"page":1,"view":"rows","item_count":48,"results":[
      {"id":48213,"type":"tv","title":"Во все тяжкие","original_title":"Breaking Bad","overview":"Химик варит.",
       "year":2008,"release_date":"2008-01-20","countries":["US"],"genres":["drama","crime"],"age":{"ru":18,"mpaa":"TV-MA"},
       "runtime":47,"ratings":{"tmdb":{"value":8.9,"votes":16000},"kinopoisk":{"value":8.9,"votes":650000}},
       "ids":{"tmdb":"tv/1396","imdb":"tt0903747"},"sources":{"kinopub":{"id":10},"soap4me":{"id":"breaking_bad"}},
       "tv":{"status":"ended","seasons":5,"episodes":62,"next":{"season":6,"episode":1,"air_date":"2027-01-03"},
             "last_air":"2013-09-29","air_days":["sun"]},
       "has_logo":true,"trailers":2,"colors":{"poster":"111111,222222,333333,444444"}},
      {"id":7,"type":"tv","title":"Только на kino.pub","ids":{},"sources":{"kinopub":{"id":20}}},
      {"id":8,"type":"movie","title":"Новый фильм","ids":{"tmdb":"movie/777"},"sources":{},"has_logo":false,"has_poster":false,"trailers":null,"colors":null}
    ]}
    """#
    let titles = try XCTUnwrap(CatalogTitlesClient.listTitles(Data(json.utf8), kind: nil))
    XCTAssertEqual(titles.map(\.key), ["tv/1396", "movie/777"], "a title only kino.pub has is left to its own lists")
    let bad = titles[0]
    XCTAssertEqual(bad.title, "Во все тяжкие")
    XCTAssertEqual(bad.overview, "Химик варит.")
    XCTAssertEqual(bad.releaseDay, "2008-01-20")
    XCTAssertEqual(bad.voteAverage, 8.9)
    XCTAssertNil(bad.posterPath)
    XCTAssertTrue(bad.hasPoster, "a row that does not say has one")
    XCTAssertFalse(titles[1].hasPoster)
    XCTAssertEqual(bad.pictureColors["poster"], "111111,222222,333333,444444")
    let row = try XCTUnwrap(bad.row)
    XCTAssertEqual(row.id, 48213)
    XCTAssertEqual(row.sources.kinopub, 10)
    XCTAssertEqual(row.sources.soap4me, "breaking_bad")
    XCTAssertEqual(row.ids["imdb"], "tt0903747")
    XCTAssertEqual(row.age?.ru, 18)
    XCTAssertEqual(row.ratings["kinopoisk"]?.votes, 650000)
    XCTAssertTrue(row.hasLogo)
    XCTAssertEqual(row.trailers, 2)
    XCTAssertEqual(row.series?.next?.airDate, "2027-01-03")
    XCTAssertEqual(row.series?.airDays, ["sun"])
    XCTAssertEqual(titles[1].row?.sources, CatalogTitlesClient.CatalogRow.Sources())
    XCTAssertNil(titles[1].row?.trailers)
    XCTAssertTrue(titles[1].pictureColors.isEmpty)
  }

  func testListEntriesReadSourceSubcategoryAndPreview() throws {
    let json = #"{"id":"trakt/42","source":"trakt","subcategory":"popular","group":"popular","title":"Best","count":30,"preview":["movie/603","tv/1399"],"poster":null,"path":"v1/lists/trakt/42"}"#
    let entry = try JSONDecoder().decode(CatalogTitlesClient.ListEntry.self, from: Data(json.utf8))
    XCTAssertEqual(entry.source, "trakt")
    XCTAssertEqual(entry.subcategory, "popular")
    XCTAssertEqual(entry.preview, ["movie/603", "tv/1399"])
    let old = try JSONDecoder().decode(CatalogTitlesClient.ListEntry.self,
                                       from: Data(#"{"id":"kinopub/1","title":"X","path":"v1/lists/kinopub/1"}"#.utf8))
    XCTAssertEqual(old.preview, [])
  }

  func testDigitalIsTheRowsWordElseThreeMonthsAfterThePremiere() throws {
    let json = """
    {"results":[
      {"type":"movie","title":"In cinemas","release_date":"2026-12-18","ids":{"tmdb":"movie/1"}},
      {"type":"movie","title":"Summer","release_date":"2026-06-01","ids":{"tmdb":"movie/2"}},
      {"type":"movie","title":"Digital","release_date":"2026-12-01","digital":true,"ids":{"tmdb":"movie/3"}},
      {"type":"movie","title":"Only cinemas","release_date":"2026-06-01","digital":false,"ids":{"tmdb":"movie/4"}},
      {"type":"tv","title":"Series","release_date":"2026-12-18","ids":{"tmdb":"tv/5"}}
    ]}
    """
    let body = try JSONDecoder().decode(CatalogTitlesClient.RowsBody.self, from: Data(json.utf8))
    let now = Date(timeIntervalSince1970: 1_798_000_000)  // 2026-12-23
    XCTAssertEqual(body.results.compactMap(\.listTitle).filter { $0.isDigital(today: now) }.map(\.tmdbID), [2, 3, 5])
  }
}
