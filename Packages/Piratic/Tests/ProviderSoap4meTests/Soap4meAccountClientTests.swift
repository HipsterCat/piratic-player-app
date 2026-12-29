//
//  Soap4meAccountClientTests.swift
//
//  soap4.me with the viewer's own account (`Soap4meAccountClient`): the episode list a
//  signed-in account gets, the stream hash, and the calls a play makes.
//

import PiraticMetadata
@testable import ProviderSoap4me
import XCTest

final class Soap4meAccountClientTests: XCTestCase {
  private let list = #"""
  {"episodes": [
    {"season": "1", "episode": "2", "title_en": "Paternity", "title_ru": "Отцовство",
     "files": [{"eid": "555", "quality": "2", "translate": "4", "hash": "abc"},
               {"eid": "556", "quality": "3", "translate": "1", "hash": "def"},
               {"eid": "557", "quality": "3", "translate": "4", "hash": "ghi"}]},
    {"season": "1", "episode": "2", "title_en": "Duplicate", "files": []},
    {"season": "1", "episode": "3", "title_en": "Occam's Razor", "title_ru": "", "files": []}
  ]}
  """#

  func testStreamHashIsTheTVMLAppsMD5() {
    XCTAssertEqual(Soap4meAccountClient.streamHash(token: "tok123", eid: 555, sid: 42, fileHash: "abc"),
                   "effc42e057bbdc0a8716238834bfabf7")
  }

  func testSignedInListKeepsHashesAndNames() throws {
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(list.utf8)) as? [String: Any])
    let rows = Soap4meAccountClient.episodes(object)
    XCTAssertEqual(rows.count, 2)
    XCTAssertEqual(rows[0].title, "Отцовство")
    XCTAssertEqual(rows[0].files.map(\.file.eid), [555, 556, 557])
    XCTAssertEqual(rows[0].files[0].hash, "abc")
    XCTAssertEqual(rows[0].files[1].file.qualityName, "Full HD")
    XCTAssertEqual(rows[1].title, "Occam's Razor")
  }

  func testPlayPicksRememberedVoiceThenPostsTheHash() async throws {
    let recorder = Recorder()
    let list = list
    let client = Soap4meAccountClient(session: .init(token: "tok123", cookies: ["PHPSESSID": "s"])) { request in
      await recorder.add(request)
      let path = request.url!.path
      let body: String
      if path.hasSuffix("/episodes/42") {
        body = list
      } else if path.hasSuffix("/play/episode/557") {
        body = #"{"ok": 1, "stream": "https://storage.example/v.mp4", "start_from": "61", "subs": {"available": 1, "ru": "https://s.example/ru.srt", "en": "https://s.example/en.srt"}}"#
      } else {
        body = "{}"
      }
      let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
      return (Data(body.utf8), response)
    }
    // Voice-over (4) remembered, quality up to Full HD: file 557.
    let playback = try await client.playback(sid: 42, season: 1, episode: 2, translate: 4, quality: 3)
    XCTAssertEqual(playback.eid, 557)
    XCTAssertEqual(playback.streamURL.absoluteString, "https://storage.example/v.mp4")
    XCTAssertEqual(playback.startFrom, 61)
    XCTAssertEqual(playback.title, "Отцовство")
    XCTAssertEqual(playback.subtitles.map(\.language), ["en", "ru"])
    let requests = await recorder.requests
    XCTAssertEqual(requests.count, 2)
    let play = requests[1]
    XCTAssertEqual(play.httpMethod, "POST")
    XCTAssertEqual(play.value(forHTTPHeaderField: "X-Api-Token"), "tok123")
    XCTAssertEqual(play.value(forHTTPHeaderField: "Cookie"), "PHPSESSID=s")
    let hash = Soap4meAccountClient.streamHash(token: "tok123", eid: 557, sid: 42, fileHash: "ghi")
    XCTAssertEqual(String(data: play.httpBody ?? Data(), encoding: .utf8), "eid=557&hash=\(hash)")
  }

  func testFollowAndPersonalEpisodeFeedUseTheViewersSession() async throws {
    let recorder = Recorder()
    let client = Soap4meAccountClient(session: .init(token: "viewer", cookies: ["PHPSESSID": "cookie"])) { request in
      await recorder.add(request)
      let body: String
      switch request.url!.path {
      case "/v2/soap/my":
        body = #"[{"sid":"42","imdb_id":"12345","kinopoisk_id":"100","updated":"1798490000"}]"#
      case "/v2/episodes/new/my":
        body = #"""
        [{"sid":"42","season":"2","episode":"10","files":[{"eid":"7","quality":"3","translate":"4","hash":"file"}]},
         {"sid":"84","season":"1","episode":"1","files":[]},
         {"sid":"99","season":"2","episode":"10","files":[{"eid":"8","quality":"3","translate":"1","hash":"another"}]}]
        """#
      case "/v2/soap/watch/84":
        body = #"{"ok":1}"#
      default:
        body = #"{}"#
      }
      return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    let followed = try await client.followedSeries()
    XCTAssertEqual(followed.first?.sid, 42)
    XCTAssertEqual(followed.first?.ids, ["imdb": "tt0012345", "kinopoisk": "100"])
    let feed = try await client.newFollowedEpisodes()
    XCTAssertEqual(feed[42]?.first?.episode, 10)
    XCTAssertTrue(feed[84]?.isEmpty == true)
    XCTAssertEqual(feed[99]?.first?.files.first?.eid, 8)
    try await client.follow(sid: 84)
    let calls = await recorder.requests
    XCTAssertEqual(calls.map(\.httpMethod), ["GET", "GET", "POST"])
    XCTAssertTrue(calls.allSatisfy { $0.value(forHTTPHeaderField: "X-Api-Token") == "viewer" })
  }

  func testAvailabilityExcludesAnnouncementsWithoutFiles() async throws {
    let list = list
    let client = Soap4meAccountClient(session: .init(token: "viewer", cookies: [:])) { request in
      (Data(list.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    let episodes = try await client.availableEpisodes(sid: 42)
    XCTAssertEqual(episodes.map(\.episode), [2])
    XCTAssertEqual(episodes.first?.files.count, 3)
  }

  func testExpiredTokenIsSignedOut() async {
    let client = Soap4meAccountClient(session: .init(token: "old", cookies: [:])) { request in
      (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
    }
    do {
      _ = try await client.moviePlayback(id: 7)
      XCTFail("expected signedOut")
    } catch {
      XCTAssertEqual(error as? Soap4meAccountClient.Failure, .signedOut)
    }
  }

  func testMovieStreamFromDescription() async throws {
    let client = Soap4meAccountClient(session: .init(token: "t", cookies: [:])) { request in
      let body = #"{"title": "Heat", "title_ru": "Схватка", "stream_url": "https://cdn.example/m.mp4", "start_from": 120}"#
      return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    let movie = try await client.moviePlayback(id: 7)
    XCTAssertEqual(movie.streamURL.absoluteString, "https://cdn.example/m.mp4")
    XCTAssertEqual(movie.startFrom, 120)
    XCTAssertEqual(movie.title, "Схватка")
  }
}

private actor Recorder {
  private(set) var requests: [URLRequest] = []
  func add(_ request: URLRequest) { requests.append(request) }
}
