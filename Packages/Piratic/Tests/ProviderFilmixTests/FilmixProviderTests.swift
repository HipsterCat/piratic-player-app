import CoreModels
import Foundation
import PiraticMedia
@testable import ProviderFilmix
import XCTest

/// Filmix as a `PlaybackProvider`: its voices within the account's quality, and which plays.
final class FilmixProviderTests: XCTestCase {
  private static func file(_ name: String, _ qualities: [Int]) -> FilmixFile {
    FilmixFile(translation: name, qualities: qualities, template: "https://h/\(FilmixFile.voiceKey(name))_{q}.mp4")
  }

  private static let posts: [Int: FilmixPost] = [
    7: FilmixPost(id: 7, pageURL: nil, movie: [
      file("MVO [1080, Ukr]", [1080, 480]), file("HEVC 4K AC3", [2160]), file("Дубляж [1080, Rus]", [1080, 720, 480]),
      file("MVO [720, ru, Синема УС]", [720, 480]),
    ], episodes: [:], blocked: false),
    8: FilmixPost(id: 8, pageURL: nil, movie: [], episodes: [
      1: [2: [file("LostFilm", [480])], 1: [file("LostFilm", [720]), file("ColdFilm", [480])]],
    ], blocked: false),
  ]
  private let film = TitleQuery(kind: .movie, keys: [.filmix: "7"])
  private let series = TitleQuery(kind: .show, keys: [.filmix: "8"])

  private func provider(_ limit: Int = 720, voice: String? = nil,
                        limited: [String: TimeInterval?] = [:], check: FilmixStreamCheck = .ok) -> FilmixProvider {
    FilmixProvider(qualityLimit: limit, voice: voice, service: .init(
      page: { $0.year == 2026 ? 7 : nil },
      post: { page in
        guard let post = Self.posts[page] else { throw FilmixError.badAnswer }
        return post
      },
      check: { url in
        limited.first { url.path.contains($0.key) }.map { .rateLimited(retryAfter: $0.value) } ?? check
      }))
  }

  private func failure(_ provider: FilmixProvider, _ video: FilmixProvider.Video) async -> FilmixProvider.Failure? {
    do {
      _ = try await provider.playback(of: video, in: provider.post(page: video.page))
      return nil
    } catch { return error as? FilmixProvider.Failure }
  }

  func testAFilmsVoicesWithinTheAccount() async throws {
    let streams = try await provider().streams(for: film, target: .title)
    XCTAssertEqual(streams.map(\.voice?.name), ["Дубляж", "Синема УС (MVO)", "MVO"], "4K alone needs PRO; Ukrainian last")
    XCTAssertEqual(streams.map(\.quality), [.hd, .hd, .sd])
    XCTAssertEqual(streams.last?.voice?.language, "uk")
    let pro = try await provider(2160).offers(for: film, target: .title)
    XCTAssertEqual(pro.first?.qualities, [.uhd, .fullHD, .hd])
    XCTAssertEqual(pro.first?.key, "7")
  }

  func testASeriesIsAskedByEpisodes() async throws {
    let first = try await provider().streams(for: series, target: .title)
    XCTAssertEqual(first.map(\.target), [.episode(season: 1, number: 1), .episode(season: 1, number: 1)])
    let second = try await provider().streams(for: series, target: .episode(season: 1, number: 2))
    let request = try await provider().playback(of: XCTUnwrap(second.first))
    XCTAssertEqual(request.url.absoluteString, "https://h/lostfilm_480.mp4")
    let whole = try await provider().offers(for: series, target: .title)
    XCTAssertEqual(whole.first?.qualities, [.sd, .hd])
  }

  func testWhatItLacksIsNotOffered() async throws {
    var offers = try await provider().offers(for: series, target: .episode(season: 1, number: 3))
    XCTAssertEqual(offers, [])
    offers = try await provider().offers(for: film, target: .episode(season: 1, number: 1))
    XCTAssertEqual(offers, [], "a film has no episodes")
    offers = try await provider(360).offers(for: film, target: .title)
    XCTAssertEqual(offers, [], "only a placeholder")
    offers = try await provider().offers(for: TitleQuery(kind: .movie, names: ["Дюна"], year: 1984), target: .title)
    XCTAssertEqual(offers, [])
    offers = try await provider().offers(for: TitleQuery(kind: .movie, names: ["Дюна"], year: 2026), target: .title)
    XCTAssertEqual(offers.map(\.key), ["7"], "found by the worker")
  }

  func testNoAnswerIsNotNothing() async {
    do {
      _ = try await provider().offers(for: TitleQuery(kind: .movie, keys: [.filmix: "9"]), target: .title)
      XCTFail("reads as «not there»")
    } catch { XCTAssertEqual(error as? FilmixError, .badAnswer) }
  }

  func testTheRememberedVoiceOpensElseTheFirst() async throws {
    let film = FilmixProvider.Video(page: 7)
    let post = try await provider().post(page: 7)
    var request = try await provider(voice: "mvoruсинемаус").playback(of: film, in: post)
    XCTAssertEqual(request.stream.voice?.name, "Синема УС (MVO)")
    request = try await provider(voice: "hevckac").playback(of: film, in: post)
    XCTAssertEqual(request.stream.voice?.name, "Дубляж", "the remembered one starts above the account")
  }

  func testALimitedFileGivesWayToTheNextVoice() async throws {
    let limited: [String: TimeInterval?] = ["дубляжrus": 7200]
    let request = try await provider(limited: limited).playback(of: .init(page: 7), in: Self.posts[7]!)
    XCTAssertEqual(request.stream.voice?.name, "Синема УС (MVO)")
    let picked = await failure(provider(limited: limited), .init(page: 7, voice: "дубляжrus"))
    XCTAssertEqual(picked, .rateLimited(retryAfter: 7200), "a picked voice is not swapped")
  }

  func testAStreamWhoseVoiceIsGoneDoesNotPlayAnother() async {
    let gone = PlaybackStream(provider: .filmix, key: FilmixProvider.Video(page: 7, voice: "кубик").key, target: .title)
    do {
      _ = try await provider().playback(of: gone)
      XCTFail("plays another voice")
    } catch { XCTAssertEqual(error as? FilmixProvider.Failure, .notFound) }
  }

  func testAllLimitedSaysTheSoonest() async {
    let all = await failure(provider(limited: ["дубляж": 7200, "синема": 60, "ukr": 9_000_000]), .init(page: 7))
    XCTAssertEqual(all, .rateLimited(retryAfter: 60))
    let unknown = await failure(provider(limited: ["_": nil]), .init(page: 7))
    XCTAssertEqual(unknown, .rateLimited(retryAfter: nil))
    let none = await failure(provider(), .init(page: 8))
    XCTAssertEqual(none, .notFound, "a series without an episode")
  }

  func testACheckWithoutAVerdictStopsNothing() async throws {
    let request = try await provider(check: .failed).playback(of: .init(page: 7), in: Self.posts[7]!)
    XCTAssertEqual(request.stream.voice?.name, "Дубляж")
  }

  func testKeys() {
    for video in [FilmixProvider.Video(page: 7), .init(page: 7, voice: "дубляж"), .init(page: 7, voice: ""),
                  .init(page: 8, episode: .init(season: 1, number: 2), voice: "lostfilm")] {
      XCTAssertEqual(FilmixProvider.Video(key: video.key), video, video.key)
    }
    XCTAssertNil(FilmixProvider.Video(key: "7"))
    XCTAssertNil(FilmixProvider.Video(key: "7/1/2"))
  }

  /// A download takes the picture chosen for downloads, in the voice that plays; a voice with
  /// nothing so small gives its smallest, never one above the account.
  func testADownloadTakesTheChosenQuality() async throws {
    let files = [FilmixFile(translation: "A", qualities: [2160, 1080, 720], template: "https://h/a_{q}.mp4"),
                 FilmixFile(translation: "B", qualities: [480], template: "https://h/b_{q}.mp4")]
    let post = FilmixPost(id: 7, pageURL: nil, movie: files, episodes: [:], blocked: false)
    func file(_ account: Int, _ lines: Int?) async throws -> String {
      try await provider(account).playback(of: .init(page: 7), in: post, lines: lines).url.lastPathComponent
    }
    var name = try await file(2160, nil)
    XCTAssertEqual(name, "a_2160.mp4")
    name = try await file(2160, 1080)
    XCTAssertEqual(name, "a_1080.mp4")
    name = try await file(2160, 480)
    XCTAssertEqual(name, "a_720.mp4")
    name = try await file(720, 1080)
    XCTAssertEqual(name, "a_720.mp4")
  }

  /// The voice's best file within the account's limit, another voice where the remembered one
  /// starts higher.
  func testTheBestFileTheAccountPlays() {
    let files = [FilmixFile(translation: "A", qualities: [2160, 1080], template: "a"),
                 FilmixFile(translation: "B", qualities: [1080, 720, 480], template: "b")]
    XCTAssertEqual(files.opening(upTo: 480, voice: "a")?.quality, 480)
    XCTAssertEqual(files.opening(upTo: 480, voice: "a")?.file.translation, "B")
    XCTAssertEqual(files.opening(upTo: 720, voice: nil)?.quality, 720)
    XCTAssertEqual(files.opening(upTo: 2160, voice: nil)?.quality, 2160)
    XCTAssertEqual(files.opening(upTo: 2160, voice: "b")?.quality, 1080)
    XCTAssertNil(files.opening(upTo: 360, voice: nil))
  }
}
