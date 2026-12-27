//
//  XMLTVGuideTests.swift
//  FeatureLiveTVCoreTests
//

import XCTest
@testable import FeatureLiveTVCore

final class XMLTVGuideTests: XCTestCase {
  private let now = XMLTVGuide.date("20261227120000 +0000")!

  private let xml = """
  <?xml version="1.0" encoding="UTF-8"?>
  <tv>
    <channel id="news-east"><display-name>News</display-name></channel>
    <channel id="news-west"><display-name>News</display-name></channel>
    <channel id="7"><display-name>Матч ТВ HD</display-name></channel>
    <programme start="20261227160000 +0300" stop="20261227170000 +0300" channel="7">
      <title>Хоккей</title><desc>КХЛ</desc><icon src="https://a.example/p.jpg"/>
    </programme>
    <programme start="20261227113000" stop="20261227123000" channel="7"><title>Обзор</title></programme>
    <programme start="20261220113000" stop="20261220123000" channel="7"><title>Last week</title></programme>
    <programme start="20261227113000" stop="20261227123000" channel="news-east"><title>East</title></programme>
    <programme start="20261227113000" stop="20261227123000" channel="news-west"><title>West</title></programme>
    <programme start="20261227113000" stop="20261227123000" channel="stranger"><title>Nobody's</title></programme>
  </tv>
  """

  /// Channels are met by their id, else by name; what is far from now is left out.
  func testMatchesChannelsAndKeepsTheHoursAroundNow() throws {
    let found = try XMLTVGuide.parse(data: Data(xml.utf8), wanted: [
      .init(channelID: -1, guideID: nil, names: ["Матч! ТВ"]),
      .init(channelID: -2, guideID: "News-West", names: ["News"])
    ], now: now)
    XCTAssertEqual(found.keys.sorted(), [-2, -1])
    XCTAssertEqual(found[-2]?.map(\.title), ["West"], "its own id, not a namesake's programmes")
    let match = try XCTUnwrap(found[-1])
    XCTAssertEqual(match.map(\.title), ["Обзор", "Хоккей"])
    XCTAssertEqual(match[1].start, XMLTVGuide.date("20261227130000"))
    XCTAssertEqual(match[1].summary, "КХЛ")
    XCTAssertEqual(match[1].picture?.absoluteString, "https://a.example/p.jpg")
  }

  func testAGzippedGuideIsInflated() throws {
    // `printf '<tv>guide</tv>' | gzip -9`, with the file's name in the header.
    let gzip = try XCTUnwrap(Data(base64Encoded: Self.gzipped))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("guide.gz")
    try gzip.write(to: file)
    let inflated = try XMLTVGuide.inflatedIfGzipped(file)
    XCTAssertNotEqual(inflated, file)
    XCTAssertEqual(try String(contentsOf: inflated, encoding: .utf8), "<tv>guide</tv>")
    XCTAssertEqual(try XMLTVGuide.inflatedIfGzipped(inflated), inflated, "plain XML stays as it is")
  }

  private static let gzipped = "H4sICP17MGsCA2d1aWRlLnhtbACzKSmzSy/NTEm10QeyAObDqY0OAAAA"
}
