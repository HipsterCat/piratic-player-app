//
//  TVServiceAppTests.swift
//
//  The services as `/v1/watch` names them on 2026-12-25, and the scores' pages.
//

import XCTest
@testable import PiraticMetadata

final class TVServiceAppTests: XCTestCase {
  func testServicesAreFoundByTheirNames() {
    let expected = ["Кинопоиск": "ru.kinopoisk", "Flex": "com.gruppainnova.films", "TVOE": "live.tvoe.app",
                    "Wink": "ru.rt.itv", "MUBI": "com.mubi.mubiapp", "Иви": "ru.ivi", "KION": "ru.mts.tvh",
                    "Disney Plus": "com.disney.disneyplus", "Amazon Prime Video": "com.amazon.aiv.AIVApp",
                    "Apple TV Store": "com.apple.TVWatchList", "Apple TV+": "com.apple.TVWatchList"]
    for (name, bundleID) in expected { XCTAssertEqual(TVServiceApp.find(name: name)?.bundleID, bundleID, name) }
    // No Apple TV app, or none in the App Store.
    for name in ["MyShows", "IMDb", "Okko", "PREMIER", "Rutube", "VK Видео", "Kinogo"] {
      XCTAssertNil(TVServiceApp.find(name: name), name)
    }
  }

  func testPagesNameTheirService() throws {
    func app(_ page: String) throws -> String? { TVServiceApp.find(page: try XCTUnwrap(URL(string: page)))?.bundleID }
    XCTAssertEqual(try app("https://www.kinopoisk.ru/film/409424/"), "ru.kinopoisk")
    XCTAssertEqual(try app("https://hd.kinopoisk.ru/film/4ba2562d"), "ru.kinopoisk")
    XCTAssertEqual(try app("https://app.trakt.tv/movies/dune-2021"), "tv.trakt.trakt")
    XCTAssertEqual(try app("https://play.hbomax.com/show/e7dc"), "com.wbd.stream")
    XCTAssertNil(try app("https://notmubi.com/films/198"))
    XCTAssertNil(try app("https://www.google.com/search?q=site:trakt.tv"))
  }

  func testTableNamesEachAppOnce() {
    XCTAssertEqual(Set(TVServiceApp.all.map(\.bundleID)).count, TVServiceApp.all.count)
    XCTAssertEqual(Set(TVServiceApp.all.map(\.appStoreID)).count, TVServiceApp.all.count)
  }

  func testYouTubeOpensAtTheVideo() throws {
    let page = try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=abc"))
    XCTAssertEqual(TVServiceApp.youTube.link(to: page)?.absoluteString, "youtube://www.youtube.com/watch?v=abc")
    XCTAssertEqual(TVServiceApp.kinopoisk.link(to: nil)?.absoluteString, "kp://")
    XCTAssertEqual(TVServiceApp.youTube.storeURL?.absoluteString, "itms-apps://apps.apple.com/app/id544007664")
  }
}
