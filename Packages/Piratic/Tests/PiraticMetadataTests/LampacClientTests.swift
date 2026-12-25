//
//  LampacClientTests.swift
//
//  Lampac's `rjson` answers, shaped as its templates write them
//  (lampac-nextgen/lampac 98ea4bd, Shared/Models/Templates). Replace with answers from the
//  viewer's real server once it runs.
//

import XCTest
@testable import PiraticMetadata

final class LampacClientTests: XCTestCase {
  let server = LampacServer(baseURL: URL(string: "https://lampac.example:9118")!, uid: "sasha")

  private func object(_ json: String) throws -> Any {
    try JSONSerialization.jsonObject(with: Data(json.utf8))
  }

  func testEventsListBalancers() throws {
    let json = #"""
    [{"name":"Rezka","url":"https://lampac.example:9118/lite/rezka?kinopoisk_id=1&serial=0","balanser":"rezka"},
     {"name":"Collaps","url":"/lite/collaps?kinopoisk_id=1","balanser":"collaps"},
     {"name":"Kodik","url":"/lite/kodik?kinopoisk_id=1","balanser":"kodik","show":false},
     {"name":"Rezka","url":"https://lampac.example:9118/lite/rezka?kinopoisk_id=1&serial=0","balanser":"rezka"}]
    """#
    let rows = LampacClient.parseBalancers(try object(json), server: server)
    XCTAssertEqual(rows.map(\.id), ["rezka", "collaps"])
    XCTAssertEqual(rows[1].url.absoluteString, "https://lampac.example:9118/lite/collaps?kinopoisk_id=1")
  }

  /// Lampac lists bare pages (seen on Sasha's server, «Раскопки»): the title's items go on.
  func testBareBalancerGetsTheTitleQuery() throws {
    let json = #"[{"name":"Phantom","url":"http://lampac.example:9118/lite/phantom","balanser":"phantom"},{"name":"Filmix","url":"http://lampac.example:9118/lite/filmix?kinopoisk_id=7","balanser":"filmix"}]"#
    let query = LampacQuery(kinopoiskID: 13796692, imdbID: "tt36843594", title: "Раскопки", originalTitle: "Dig",
                            year: 2026, isSeries: true)
    let rows = LampacClient.parseBalancers(try object(json), server: server, query: query.queryItems)
    let items = URLComponents(url: rows[0].url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(items.first { $0.name == "kinopoisk_id" }?.value, "13796692")
    XCTAssertEqual(items.first { $0.name == "serial" }?.value, "1")
    XCTAssertEqual(items.first { $0.name == "title" }?.value, "Раскопки")
    let kept = URLComponents(url: rows[1].url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(kept.filter { $0.name == "kinopoisk_id" }.map(\.value), ["7"])
  }

  /// With `id`, Lampac's online check appends the quality to the name (Sasha's server,
  /// «Декстер: Воскрешение», 2026-12-13) and flags device-only sources `rch`.
  func testCheckedEventsCarryQualityAndRCH() throws {
    let json = #"[{"name":"Filmix - 2160p","url":"/lite/filmix","balanser":"filmix","show":true,"index":0},{"name":"Zetflix ~ 1080p","url":"/lite/zetflix","balanser":"zetflix","show":true},{"name":"Lift - 1080p","url":"/lite/lift","balanser":"lift","show":true,"rch":true},{"name":"UaKino (Украинский) ~ 1080p","url":"/lite/uakino","balanser":"uakino","show":true},{"name":"RHS","url":"/lite/redheadsound","balanser":"redheadsound","show":false}]"#
    let rows = LampacClient.parseBalancers(try object(json), server: server)
    XCTAssertEqual(rows.map(\.name), ["Filmix", "Zetflix", "Lift", "UaKino (Украинский)"])
    // « ~ » is only declared by the module: not a quality.
    XCTAssertEqual(rows.map(\.quality), ["4K", nil, "1080p", nil])
    XCTAssertEqual(rows.map(\.needsDevice), [false, false, true, false])
  }

  /// A saved page leads its module there, listed even when the check by name found nothing.
  func testSavedPageOpensAtItsSource() throws {
    let json = #"[{"name":"Kinogo ~ 1080p","url":"/lite/kinogo","balanser":"kinogo","show":false},{"name":"RHS","url":"/lite/redheadsound","balanser":"redheadsound","show":false},{"name":"Collaps","url":"/lite/collaps","balanser":"collaps","show":true}]"#
    let page = URLQueryItem(name: "href", value: "97408-komandy-15-12-2026.html")
    let rows = LampacClient.parseBalancers(try object(json), server: server, pages: ["kinogo": page])
    XCTAssertEqual(rows.map(\.id), ["kinogo", "collaps"])
    let items = rows.map { URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
    XCTAssertEqual(items[0], [page])
    XCTAssertFalse(items[1].contains(page))
  }

  /// HDRezka lists what it found, unless its page of the title is saved.
  func testRezkaIsAskedForItsList() throws {
    let json = #"[{"name":"Rezka","url":"/lite/rezka","balanser":"rezka"},{"name":"Collaps","url":"/lite/collaps","balanser":"collaps"}]"#
    func items(_ pages: [String: URLQueryItem]) throws -> [[URLQueryItem]] {
      LampacClient.parseBalancers(try object(json), server: server, pages: pages)
        .map { URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
    }
    XCTAssertEqual(try items([:]), [[URLQueryItem(name: "similar", value: "true")], []])
    let page = URLQueryItem(name: "href", value: "series/drama/646-x.html")
    XCTAssertEqual(try items(["rezka": page]), [[page], []])
  }

  func testQueryAsksForTheCheckWithAnID() {
    let tmdb = LampacQuery(kinopoiskID: 6058297, tmdbID: 259909, isSeries: true).queryItems
    XCTAssertEqual(tmdb.first { $0.name == "id" }?.value, "259909")
    XCTAssertEqual(tmdb.first { $0.name == "source" }?.value, "tmdb")
    let kp = LampacQuery(kinopoiskID: 6058297, isSeries: true).queryItems
    XCTAssertEqual(kp.first { $0.name == "id" }?.value, "6058297")
    XCTAssertEqual(kp.first { $0.name == "source" }?.value, "cub")
  }

  func testPageURLCarriesRJSONAndUID() {
    let url = server.page(URL(string: "https://lampac.example:9118/lite/kodik?kinopoisk_id=5&rjson=False")!)
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(items.filter { $0.name == "rjson" }.map(\.value), ["true"])
    XCTAssertEqual(items.first { $0.name == "uid" }?.value, "sasha")
  }

  func testUIDStaysOnOwnServer() {
    let url = server.page(URL(string: "https://elsewhere.example/lite/x?a=1")!)
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertNil(items.first { $0.name == "uid" })
  }

  func testMovieWithVoicesAndQualities() throws {
    let json = #"""
    {"type":"movie",
     "voice":[{"method":"link","url":"/lite/rezka?t=1","active":true,"name":"Дубляж"},
              {"method":"link","url":"/lite/rezka?t=2","active":false,"name":"HDrezka Studio"}],
     "data":[{"method":"play","url":"https://cdn.example/720.m3u8",
              "quality":{"720p":"https://cdn.example/720.m3u8","1080p":"https://cdn.example/1080.m3u8","480p":"https://cdn.example/480.m3u8"},
              "subtitles":[{"label":"Русские","url":"https://cdn.example/ru.vtt"}],
              "translate":"Дубляж","maxquality":"1080p","title":"Дюна (Дубляж)"}]}
    """#
    guard case let .movie(voices, files) = LampacClient.parsePage(try object(json), server: server) else {
      return XCTFail("not a movie")
    }
    XCTAssertEqual(voices.map(\.name), ["Дубляж", "HDrezka Studio"])
    XCTAssertTrue(voices[0].active)
    let file = try XCTUnwrap(files.first)
    XCTAssertEqual(file.qualities.map(\.label), ["1080p", "720p", "480p"])
    XCTAssertEqual(file.bestURL.absoluteString, "https://cdn.example/1080.m3u8")
    XCTAssertEqual(file.subtitles.first?.label, "Русские")
    XCTAssertEqual(file.label, "Дубляж")
  }

  func testBlockedFilmIsEmpty() throws {
    let json = #"{"type":"movie","data":[{"method":"play","url":"https://x.test/s/T/film_480.mp4","translate":"Заблокировано правообладателем!","maxquality":"480p"}]}"#
    XCTAssertEqual(LampacClient.parsePage(try object(json), server: server), .empty)
  }

  func testSeasonsThenEpisodes() throws {
    let seasons = #"{"type":"season","maxquality":"1080p","data":[{"method":"link","id":1,"url":"/lite/collaps?s=1","name":"1 сезон"},{"method":"link","id":2,"url":"/lite/collaps?s=2","name":"2 сезон"}]}"#
    guard case let .seasons(_, rows) = LampacClient.parsePage(try object(seasons), server: server) else {
      return XCTFail("not seasons")
    }
    XCTAssertEqual(rows.map(\.number), [1, 2])

    let episodes = #"""
    {"type":"episode","voice":[],"data":[
      {"method":"call","url":"/lite/kodik/video?link=abc&episode=1","s":1,"e":1,"name":"1 серия","title":"Фрирен"},
      {"method":"play","url":"https://cdn.example/s1e2.m3u8","s":"1","e":"2","name":"2 серия","headers":{"Referer":"https://kodik.example/"}}]}
    """#
    guard case let .episodes(_, files) = LampacClient.parsePage(try object(episodes), server: server) else {
      return XCTFail("not episodes")
    }
    XCTAssertEqual(files.map(\.episode), [1, 2])
    XCTAssertEqual(files[0].method, .call)
    XCTAssertEqual(files[1].season, 1)
    XCTAssertEqual(files[1].headers["Referer"], "https://kodik.example/")
  }

  /// As Sasha's server answered 2026-12-11 (Лучше звоните Солу via phantom), tokens shortened.
  func testRealEpisodeAnswer() throws {
    let json = #"""
    {"type":"episode","voice":[{"method":"link","url":"http://lampac.example:9118/lite/phantom?rjson=True&s=1&t=34","active":true,"name":"LostFilm"},{"method":"link","url":"http://lampac.example:9118/lite/phantom?rjson=True&s=1&t=69","active":false,"name":"Кубик в Кубе"}],
     "data":[{"method":"call","url":"http://lampac.example:9118/lite/phantom/video?id_file=172270&token_movie=T","stream":"http://lampac.example:9118/lite/phantom/video.m3u8?id_file=172270&token_movie=T","s":1,"e":1,"details":"LostFilm","name":"1 серия","title":"Лучше звоните Солу (1 серия)"}]}
    """#
    let server = LampacServer(baseURL: URL(string: "http://lampac.example:9118")!, uid: "sasha")
    guard case let .episodes(voices, files) = LampacClient.parsePage(try object(json), server: server) else {
      return XCTFail("not episodes")
    }
    XCTAssertEqual(voices.first?.name, "LostFilm")
    let file = try XCTUnwrap(files.first)
    XCTAssertEqual(file.method, .call)
    XCTAssertEqual(file.stream?.path, "/lite/phantom/video.m3u8")
    let play = server.playable(try XCTUnwrap(file.stream))
    XCTAssertTrue(play.absoluteString.hasSuffix("&uid=sasha"))
    XCTAssertEqual(server.playable(URL(string: "https://cdn.example/a.m3u8")!).absoluteString, "https://cdn.example/a.m3u8")
    let page = server.page(voices[1].url)
    XCTAssertEqual(URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "rjson" }.count, 1)
  }

  func testSimilarAndEmpty() throws {
    let similar = #"{"type":"similar","data":[{"method":"link","url":"/lite/rezka?href=x","similar":true,"year":1997,"details":"Россия","title":"Брат"}]}"#
    guard case let .similar(rows) = LampacClient.parsePage(try object(similar), server: server) else {
      return XCTFail("not similar")
    }
    XCTAssertEqual(rows.first?.number, 1997)
    XCTAssertEqual(LampacClient.parsePage(try object("{}"), server: server), .empty)
  }

  func testQueryItems() {
    let query = LampacQuery(kinopoiskID: 409424, imdbID: "tt1160419", title: "Дюна", originalTitle: "Dune",
                            year: 2021, isSeries: false)
    let names = query.queryItems.map(\.name)
    // `id` (Kinopoisk's as `cub` without TMDB's) turns on Lampac's check of its sources.
    XCTAssertEqual(names, ["kinopoisk_id", "imdb_id", "id", "source", "title", "original_title", "year", "serial"])
  }

  /// Real answers for «Дюна» 2021: VK's four videos are the film, Rutube's three are not.
  func testTitleMatchKeepsTheFilmOnly() {
    let titles = ["Дюна", "Dune"]
    for name in ["2160p_Дюна_фильм_2021_4K_UHD.mp4", "Дюна 1 часть (2021)", "Дюна/Dune (2021)", "Дюна(часть1)2021"] {
      XCTAssertTrue(LampacTitleMatch.matches(name, titles: titles, year: 2021), name)
    }
    for name in ["Золотая дюна (фильм, 2021)",
                 "[КиноПозор] ДЮНА 2021 — Анализ сюжета. Часть 1",
                 "Дюна 2021. Визуал. Звук. Персонажи. Часть 2",
                 "Дюна: Часть вторая (2024)"] {
      XCTAssertFalse(LampacTitleMatch.matches(name, titles: titles, year: 2021), name)
    }
  }

  /// A source's list of possible matches: by name and year, never by the year alone.
  func testPicksTheTitleItself() {
    func pick(_ entries: [(String, Int?)], _ titles: [String], _ year: Int) -> String? {
      let links = entries.map { LampacLink(name: $0.0, url: URL(string: "https://lampac.example/x")!, number: $0.1) }
      return LampacTitleMatch.pick(links, titles: titles, year: year)?.name
    }
    let anime = "Как укротитель зверей, изгнанный из отряда героя, встретил девушку"
    XCTAssertNil(pick([(anime, 2026)], ["Команды"], 2026))
    XCTAssertNil(pick([(anime, nil)], ["Команды"], 2026))
    XCTAssertNil(pick([("Команды мечты", 2026)], ["Команды"], 2026))
    XCTAssertEqual(pick([(anime, 2026), ("Команды (1-3 Сезон)", 2026)], ["Команды"], 2026), "Команды (1-3 Сезон)")
    XCTAssertEqual(pick([("Фоллаут / Fallout", 2024)], ["Фоллаут", "Fallout"], 2024), "Фоллаут / Fallout")
    XCTAssertEqual(pick([("Дюна", 1984), ("Дюна: Часть первая", 2021)], ["Дюна", "Dune"], 2021), "Дюна: Часть первая")
    XCTAssertEqual(pick([("Дюна", 2020), ("Дюна", 2021)], ["Дюна"], 2021), "Дюна")
    XCTAssertEqual(pick([("Ёлки", nil)], ["Елки"], 2010), "Ёлки")
    XCTAssertEqual(pick([("1917", 2019)], ["1917"], 2019), "1917")
    // A lone namesake of another year is another film.
    XCTAssertNil(pick([("Home Sweet Home", 2012)], ["Home Sweet Home"], 1981))
  }

  /// Labels Lampac's sources gave a Russian series (2026-12-23), and real dubs beside them.
  func testVoiceLabelsThatNameNoDub() {
    for label in ["Не требуется", "не требуется ", "По умолчанию", "По умолчанию (1080p)", "1080p", "HEVC 4K", "Озвучка 2", ""] {
      XCTAssertTrue(LampacVoiceLabel.isPlaceholder(label), label)
    }
    for label in ["LostFilm", "Дубляж", "Рус. Оригинальный", "Оригинал", "1+1", "HD Rezka"] {
      XCTAssertFalse(LampacVoiceLabel.isPlaceholder(label), label)
    }
    XCTAssertEqual(LampacVoiceLabel.originalLanguage("Рус. Оригинальный"), "ru")
    XCTAssertEqual(LampacVoiceLabel.originalLanguage("Не требуется", titleOriginal: "ru"), "ru")
    XCTAssertNil(LampacVoiceLabel.originalLanguage("Не требуется"))
    XCTAssertNil(LampacVoiceLabel.originalLanguage("По умолчанию", titleOriginal: "ru"))
    XCTAssertNil(LampacVoiceLabel.originalLanguage("Оригинал", titleOriginal: "en"))
    XCTAssertNil(LampacVoiceLabel.originalLanguage("Русский дубляж", titleOriginal: "en"))
    XCTAssertNil(LampacVoiceLabel.originalLanguage("LostFilm", titleOriginal: "en"))
  }
}
