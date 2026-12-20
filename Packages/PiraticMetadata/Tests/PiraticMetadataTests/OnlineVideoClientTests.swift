import XCTest
@testable import PiraticMetadata

final class OnlineVideoClientTests: XCTestCase {
  func testEpisodesDecodeAndSkipBrokenRows() throws {
    let json = """
    {"vk":{"albums":[],"episodes":[{"season":1,"episode":2,"owner":-220020068,"id":456261796,"duration":2843,"title":"x"},{"season":"bad"}]},
     "rutube":{"playlists":[],"episodes":[{"season":2,"episode":7,"id":"ab12","duration":3356}]}}
    """
    let episodes = try JSONDecoder().decode(OnlineEpisodes.self, from: Data(json.utf8))
    XCTAssertEqual(episodes.vk.count, 1)
    XCTAssertEqual(episodes.vk(season: 1, episode: 2)?.owner, -220020068)
    XCTAssertEqual(episodes.rutube(season: 2, episode: 7)?.id, "ab12")
    XCTAssertNil(episodes.rutube(season: 1, episode: 1))
  }

  func testFilmDecodeTellsMissFromNotAsked() throws {
    let found = try JSONDecoder().decode(OnlineFilm.self, from: Data("""
    {"rutube":{"id":"abc","title":"x","duration":6600},"vk":null,"asked":{"vk":true,"rutube":true}}
    """.utf8))
    XCTAssertEqual(found.rutube?.id, "abc")
    XCTAssertNil(found.vk)
    XCTAssertTrue(found.asked.vk, "asked, not there")
    let unasked = try JSONDecoder().decode(OnlineFilm.self, from: Data("""
    {"rutube":null,"asked":{"vk":false,"rutube":true}}
    """.utf8))
    XCTAssertFalse(unasked.asked.vk)
  }

  func testVKStreamPrefersHLSAndKnowsBestLines() {
    let both = OnlineVideoClient.vkStream(files: ["mp4_720": "https://v/720.mp4", "mp4_1080": "https://v/1080.mp4", "hls": "https://v/m.m3u8"])
    XCTAssertEqual(both?.url.absoluteString, "https://v/m.m3u8")
    XCTAssertEqual(both?.isHLS, true)
    XCTAssertEqual(both?.lines, 1080)
    XCTAssertEqual(both?.headers["Referer"], "https://vkvideo.ru/")
    let mp4 = OnlineVideoClient.vkStream(files: ["mp4_480": "https://v/480.mp4"])
    XCTAssertEqual(mp4?.isHLS, false)
    XCTAssertNil(OnlineVideoClient.vkStream(files: ["failover_host": "x"]))
  }
}
