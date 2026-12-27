import CoreModels
import PiraticMedia
import PiraticMetadata
@testable import ProviderSoap4me
import XCTest

/// soap4.me as a `PlaybackProvider`: what it has for an episode or a film, and which file plays.
final class Soap4meProviderTests: XCTestCase {
  private static let files: [String: [Soap4mePlayback.File]] = [
    "0x1": [.init(eid: 9, quality: 2, qualityName: "HD", translate: 4)],
    "1x2": [.init(eid: 555, quality: 2, qualityName: "HD", translate: 4),
            .init(eid: 556, quality: 3, qualityName: "Full HD", translate: 1),
            .init(eid: 557, quality: 3, qualityName: "Full HD", translate: 4)],
    "1x3": [],
  ]
  private let series = TitleQuery(kind: .show, keys: [.soap4me: "42"])
  private let film = TitleQuery(kind: .movie, ids: [ExternalID(.imdb, "tt1"), ExternalID(.kinopoisk, "7")])

  /// Plays whatever file it is asked for and knows one film.
  private func worker(_ preference: Soap4meProvider.Preference = .init()) -> Soap4meProvider {
    Soap4meProvider(account: .worker(.init(
      episode: { sid, season, episode, eid in
        eid.map {
          Soap4mePlayback(sid: sid, season: season, episode: episode, eid: $0, streamURL: URL(string: "https://s.example/\($0).mp4")!,
                          files: [], startFrom: 61, title: "Отцовство",
                          subtitles: [.init(language: "en", url: URL(string: "https://s.example/en.srt")!)])
        }
      },
      film: { imdb, kp in
        imdb == "tt1" && kp == 7
          ? Soap4meMoviePlayback(id: 3, streamURL: URL(string: "https://s.example/f.m3u8")!, startFrom: 0, title: nil) : nil
      })), preference: preference, files: { $0 == 42 ? Self.files : [:] })
  }

  private func viewer(_ answers: [String: String], status: Int = 200) -> Soap4meProvider {
    let client = Soap4meAccountClient(session: .init(token: "tok", cookies: [:])) { request in
      let path = request.url!.path
      let body = answers.first { path.contains($0.key) }?.value ?? "{}"
      return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    return Soap4meProvider(account: .viewer(client), files: { _ in Self.files })
  }

  func testAnEpisodesFilesAreItsStreams() async throws {
    let streams = try await worker().streams(for: series, target: .episode(season: 1, number: 2))
    XCTAssertEqual(streams.map(\.quality), [.hd, .fullHD, .fullHD])
    XCTAssertEqual(streams.map(\.voice?.id), ["4", "1", "4"])
    let request = try await worker().playback(of: streams[1])
    XCTAssertEqual(request.url.absoluteString, "https://s.example/556.mp4")
    XCTAssertEqual(request.resumeAt, 61)
    XCTAssertEqual(request.title, "Отцовство")
    XCTAssertEqual(request.subtitles.map(\.language), ["en"])
  }

  func testWhatItLacksIsNotOffered() async throws {
    let provider = worker()
    var offers = try await provider.offers(for: series, target: .episode(season: 1, number: 3))
    XCTAssertEqual(offers, [], "listed without a file")
    offers = try await provider.offers(for: series, target: .title)
    XCTAssertEqual(offers.map(\.qualities), [[.hd, .fullHD]])
    offers = try await provider.offers(for: TitleQuery(kind: .show, names: ["House"]), target: .title)
    XCTAssertEqual(offers, [], "never found by a name")
    offers = try await provider.offers(for: film, target: .episode(season: 1, number: 2))
    XCTAssertEqual(offers, [], "a film has no episodes")
    offers = try await provider.offers(for: series, target: .version(2))
    XCTAssertEqual(offers, [])
  }

  func testASeriesOpensAtItsFirstEpisodeNotASpecial() async throws {
    let streams = try await worker().streams(for: series, target: .title)
    XCTAssertEqual(streams.first?.target, .episode(season: 1, number: 2))
  }

  func testWithoutAPickTheRememberedVoiceOpens() async throws {
    let provider = worker(.init(voice: 1))
    let stream = provider.stream(of: .episode(sid: 42, season: 1, episode: 2, eid: nil))
    let request = try await provider.playback(of: stream)
    XCTAssertEqual(Soap4meProvider.Video(key: request.stream.key), .episode(sid: 42, season: 1, episode: 2, eid: 556))
  }

  func testTheWorkerFindsAFilmByItsIDs() async throws {
    let provider = worker()
    let streams = try await provider.streams(for: film, target: .title)
    let request = try await provider.playback(of: XCTUnwrap(streams.first))
    XCTAssertEqual(Soap4meProvider.Video(key: request.stream.key), .film(id: 3))
    XCTAssertNil(request.resumeAt, "not begun")
    let other = try await provider.streams(for: TitleQuery(kind: .movie, ids: [ExternalID(.imdb, "tt2")]), target: .title)
    XCTAssertEqual(other, [])
  }

  func testTheViewersAccountPlaysAFilmByItsOwnID() async throws {
    let provider = viewer(["movies/description/3": #"{"stream_url": "https://s.example/f.m3u8", "start_from": 5, "title_ru": "Дюна"}"#])
    let streams = try await provider.streams(for: TitleQuery(kind: .movie, keys: [.soap4me: "3"]), target: .title)
    let request = try await provider.playback(of: XCTUnwrap(streams.first))
    XCTAssertEqual(request.url.absoluteString, "https://s.example/f.m3u8")
    XCTAssertEqual(request.resumeAt, 5)
    let unknown = try await provider.streams(for: film, target: .title)
    XCTAssertEqual(unknown, [], "the account knows no IMDb ids")
  }

  func testASignedOutAccountSaysSo() async {
    let provider = viewer([:], status: 401)
    do {
      _ = try await provider.playback(of: provider.stream(of: .film(id: 3)))
      XCTFail("played")
    } catch {
      XCTAssertEqual(error as? Soap4meAccountClient.Failure, .signedOut)
    }
  }

  func testAKeyReadsBack() {
    for video in [Soap4meProvider.Video.episode(sid: 1, season: 0, episode: 3, eid: nil),
                  .episode(sid: 1, season: 2, episode: 3, eid: 4), .film(id: 5),
                  .filmByIDs(imdb: "tt1", kinopoisk: nil), .filmByIDs(imdb: nil, kinopoisk: 7)] {
      XCTAssertEqual(Soap4meProvider.Video(key: video.key), video)
    }
    XCTAssertNil(Soap4meProvider.Video(key: "film/x"))
  }
}
