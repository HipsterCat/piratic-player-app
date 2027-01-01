import XCTest
@testable import ProviderOnlineVideo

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
    XCTAssertEqual(both?.files.map(\.lines), [1080, 720])
    let mp4 = OnlineVideoClient.vkStream(files: ["mp4_480": "https://v/480.mp4"])
    XCTAssertEqual(mp4?.isHLS, false)
    XCTAssertNil(OnlineVideoClient.vkStream(files: ["failover_host": "x"]))
  }

  func testTheSpareServerTakesTheSameLinks() throws {
    let stream = try XCTUnwrap(OnlineVideoClient.vkStream(files: [
      "hls": "https://vkvd1.okcdn.ru/video.m3u8?sig=a%2Fb&id=1", "mp4_720": "https://vkvd1.okcdn.ru/?type=3&sig=c",
      "failover_host": "vkvd2.okcdn.ru"]))
    XCTAssertEqual(stream.onSpareHost?.url.absoluteString, "https://vkvd2.okcdn.ru/video.m3u8?sig=a%2Fb&id=1")
    XCTAssertEqual(stream.onSpareHost?.files.map(\.url.absoluteString), ["https://vkvd2.okcdn.ru/?type=3&sig=c"])
    XCTAssertEqual(stream.onSpareHost?.headers, stream.headers)
    XCTAssertNil(stream.onSpareHost?.onSpareHost, "no going round in circles")
    for host in ["", "vkvd1.okcdn.ru", "a/b"] {
      XCTAssertNil(OnlineVideoClient.vkStream(files: ["hls": "https://vkvd1.okcdn.ru/m.m3u8", "failover_host": host])?.onSpareHost, host)
    }
  }

  func testVKNamesItsSubtitlesAndLength() throws {
    let json = #"""
    {"duration": 2843, "files": {"hls": "https://v/m.m3u8"}, "subtitles": [
      {"lang": "ru", "title": "Русские", "url": "https://v/ru.vtt", "is_auto": false},
      {"lang": "en", "url": "https://v/en.vtt", "is_auto": true},
      {"lang": "", "url": "https://v/x.vtt"}, {"lang": "de"}]}
    """#
    let item = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    let stream = try XCTUnwrap(OnlineVideoClient.vkStream(item: item))
    XCTAssertEqual(stream.duration, 2843)
    XCTAssertEqual(stream.subtitles.map(\.language), ["ru", "en"])
    XCTAssertEqual(stream.subtitles.map(\.isAutomatic), [false, true])
  }

  func testADownloadTakesTheChosenQuality() {
    let stream = OnlineVideoClient.vkStream(files: ["mp4_480": "https://v/480.mp4", "mp4_1080": "https://v/1080.mp4",
                                                    "mp4_720": "https://v/720.mp4", "hls": "https://v/m.m3u8"])
    XCTAssertEqual([nil, 2160, 1080, 900, 360].map { stream?.file(upTo: $0)?.lines }, [1080, 1080, 1080, 720, 480])
    XCTAssertEqual(stream?.file(upTo: 720)?.url.absoluteString, "https://v/720.mp4")
  }

  func testVideoIsReadFromItsPageOnly() {
    func video(_ page: String) -> OnlineVideo? { OnlineVideo(page: URL(string: page)!) }
    XCTAssertEqual(video("https://vkvideo.ru/video-232083435_456239176"), .vk(owner: -232083435, id: 456239176))
    XCTAssertEqual(video("https://vk.com/video12_34"), .vk(owner: 12, id: 34))
    XCTAssertNil(video("https://vkvideo.ru/playlist/-220020068_5"))
    let rutube = "https://rutube.ru/video/0123456789abcdef0123456789abcdef/"
    XCTAssertEqual(video(rutube)?.page?.absoluteString, rutube)
    XCTAssertNil(video("https://rutube.ru/search/?query=x"))
    XCTAssertNil(video("https://notvk.com/video1_2"))
  }
}
