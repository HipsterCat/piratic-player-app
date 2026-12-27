//
//  M3UPlaylistTests.swift
//  FeatureLiveTVCoreTests
//

import XCTest
@testable import FeatureLiveTVCore

final class M3UPlaylistTests: XCTestCase {

  func testReadsAttributesNamesAndGuides() throws {
    let playlist = try M3UPlaylist.parse("""
    #EXTM3U url-tvg="https://a.example/epg.xml.gz, ftp://b.example/no.xml"
    #EXTINF:-1 tvg-id="one" tvg-name='One HD' tvg-logo="https://a.example/1.png" group-title="Кино, сериалы" tvg-chno=7,Первый, главный Ⓢ
    #EXTVLCOPT:http-user-agent=x
    https://a.example/1.m3u8
    #EXTGRP:Спорт
    #EXTINF:-1,Матч
    http://a.example/2.ts
    #EXTINF:-1,Not a stream
    file:///etc/passwd
    """)
    XCTAssertEqual(playlist.guideURLs.map(\.absoluteString), ["https://a.example/epg.xml.gz"])
    XCTAssertEqual(playlist.entries, [
      .init(guideID: "one", guideName: "One HD", logo: "https://a.example/1.png", group: "Кино, сериалы",
            number: 7, name: "Первый, главный", stream: "https://a.example/1.m3u8"),
      .init(guideID: nil, guideName: nil, logo: nil, group: "Спорт", number: nil, name: "Матч",
            stream: "http://a.example/2.ts")
    ])
  }

  func testWindows1251() throws {
    let data = try XCTUnwrap("#EXTM3U\r\n#EXTINF:-1,Первый\r\nhttp://a.example/1\r\n".data(using: .windowsCP1251))
    XCTAssertEqual(try M3UPlaylist.decode(data).entries.map(\.name), ["Первый"])
  }

  func testAWebPageIsNotAPlaylist() {
    XCTAssertThrowsError(try M3UPlaylist.parse("<html>\n<body>Sign in</body>\n</html>")) {
      XCTAssertEqual($0 as? M3UPlaylist.ParseError, .notAPlaylist)
    }
  }
}
