import CoreModels
import Foundation
@testable import ProviderOnlineVideo
import XCTest

/// VK Видео and Rutube as `PlaybackProvider`s.
final class OnlineVideoProviderTests: XCTestCase {
  private let film = TitleQuery(kind: .movie, names: ["Dune", "Дюна"], year: 2021)
  private let series = TitleQuery(kind: .show, names: ["След"])

  private func provider(_ service: OnlineVideoProvider.Service, checks: Bool = false, answers: Bool = true,
                        isUp: Bool = true) -> OnlineVideoProvider {
    OnlineVideoProvider(service, checksStream: checks, client: .init(
      episodes: { _ in
        let list = #"{"vk": {"episodes": [{"season": 1, "episode": 2, "owner": -5, "id": 12}, {"season": 1, "episode": 1, "owner": -5, "id": 11}, {"season": 0, "episode": 1, "owner": -5, "id": 1}]}}"#
        return isUp ? try? JSONDecoder().decode(OnlineEpisodes.self, from: Data(list.utf8)) : nil
      },
      film: { _ in isUp ? OnlineFilm(vk: .init(owner: -5, id: 7, duration: nil), asked: .init(vk: true, rutube: true)) : nil },
      stream: { video in
        guard case .vk(_, let id) = video else { return nil }
        return OnlineStream(url: URL(string: "https://vk.example/\(id)")!, isHLS: true, lines: 1080,
                            headers: OnlineVideoClient.vkHeaders, file: nil)
      },
      answers: { _ in answers }))
  }

  private func failure<T>(_ ask: () async throws -> T) async -> OnlineVideoProvider.Failure? {
    do {
      _ = try await ask()
      return nil
    } catch { return error as? OnlineVideoProvider.Failure }
  }

  func testAFilmAndAnEpisodePlay() async throws {
    let vk = provider(.vk)
    let whole = try await vk.streams(for: film, target: .title)
    let request = try await vk.playback(of: XCTUnwrap(whole.first))
    XCTAssertEqual(request.url.absoluteString, "https://vk.example/7")
    XCTAssertEqual(request.isHLS, true, "the link doesn't say it")
    XCTAssertEqual(request.headers["Referer"], "https://vkvideo.ru/")
    XCTAssertEqual(request.stream.quality, .fullHD)
    let second = try await vk.streams(for: series, target: .episode(season: 1, number: 2))
    XCTAssertEqual(second.map(\.key), ["vk/-5_12"])
    let first = try await vk.streams(for: series, target: .title)
    XCTAssertEqual(first.map(\.target), [.episode(season: 1, number: 1)], "not the special, nor the first listed")
  }

  func testNothingIsNotNoAnswer() async throws {
    let rutube = provider(.rutube)
    var offers = try await rutube.offers(for: film, target: .title)
    XCTAssertEqual(offers, [])
    offers = try await rutube.offers(for: series, target: .title)
    XCTAssertEqual(offers, [])
    offers = try await provider(.vk).offers(for: film, target: .episode(season: 1, number: 1))
    XCTAssertEqual(offers, [], "a film has no episodes")
    let down = provider(.vk, isUp: false)
    var error = await failure { try await down.offers(for: self.film, target: .title) }
    XCTAssertEqual(error, .noAnswer)
    error = await failure { try await down.offers(for: self.series, target: .title) }
    XCTAssertEqual(error, .noAnswer)
  }

  func testARefusedStreamDoesNotPlay() async {
    let video = OnlineVideo.vk(owner: -5, id: 7)
    let unchecked = await failure { try await self.provider(.vk, answers: false).open(video) }
    XCTAssertNil(unchecked)
    let checked = await failure { try await self.provider(.vk, checks: true, answers: false).open(video) }
    XCTAssertEqual(checked, .refused)
    let foreign = await failure { try await self.provider(.rutube).open(video) }
    XCTAssertEqual(foreign, .refused)
  }

  func testKeys() {
    for video in [OnlineVideo.vk(owner: -1, id: 2), .rutube(id: "ab12")] {
      XCTAssertEqual(OnlineVideo(key: video.key), video)
    }
    XCTAssertNil(OnlineVideo(key: "vk/1"))
    XCTAssertNil(OnlineVideo(key: "youtube/1"))
  }
}
