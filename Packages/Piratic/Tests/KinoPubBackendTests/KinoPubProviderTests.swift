//
//  KinoPubProviderTests.swift
//
//  Кинопаб as a `PlaybackProvider`: finding the title, the video, the links.
//

import CoreModels
import PiraticMedia
import XCTest
@testable import KinoPubBackend

final class KinoPubProviderTests: XCTestCase {

  // MARK: - Builders

  private final class Catalog: KinoPubCatalog, @unchecked Sendable {
    var items: [Int: MediaItem] = [:]
    var searchAnswers: [String: [MediaItem]] = [:]
    var links: [Int: MediaLinks] = [:]
    var searched: [String] = []

    func details(id: Int) async throws -> MediaItem {
      guard let item = items[id] else { throw URLError(.fileDoesNotExist) }
      return item
    }

    func search(_ text: String) async throws -> [MediaItem] {
      searched.append(text)
      return searchAnswers[text] ?? []
    }

    func mediaLinks(mediaID: Int) async throws -> MediaLinks {
      guard let answer = links[mediaID] else { throw URLError(.fileDoesNotExist) }
      return answer
    }
  }

  private func item(id: Int, type: String = "movie", title: String = "Фильм / Film", year: Int = 2020,
                    imdb: Int? = nil, kinopoisk: Int? = nil, quality: Int = 1080,
                    seasons: [Season]? = nil, videos: [Video]? = nil) -> MediaItem {
    let mock = MediaItem.mock(id: id, type: type)
    return MediaItem(id: id, type: type, subtype: "", title: title,
                     year: year, cast: "", director: "", genres: [], countries: [], voice: nil,
                     duration: mock.duration, langs: 0, quality: quality, plot: "", imdb: imdb,
                     imdbRating: nil, imdbVotes: nil, kinopoisk: kinopoisk,
                     kinopoiskRating: nil, kinopoiskVotes: nil, rating: 0, ratingVotes: 0,
                     ratingPercentage: 0, views: 0, comments: 0, posters: mock.posters,
                     trailer: nil, finished: false, advert: false, poorQuality: false,
                     createdAt: 0, updatedAt: 0, inWatchlist: nil, subscribed: nil, ac3: nil,
                     bookmarks: nil, seasons: seasons, videos: videos)
  }

  private func episode(id: Int, number: Int, duration: Int = 2400) -> Episode {
    Episode(id: id, title: "", thumbnail: "", duration: duration, tracks: 1, number: number, ac3: 0,
            audios: [], watched: 0, watching: EpisodeWatching(status: 0, time: 0),
            subtitles: [], files: [])
  }

  private func season(_ number: Int, _ episodes: [Episode]) -> Season {
    Season(id: number, title: "", number: number, watching: SeasonWatching(status: 0), episodes: episodes)
  }

  private func video(id: Int, number: Int) -> Video {
    Video(id: id, title: "", thumbnail: "", duration: 7200, tracks: 1, number: number, ac3: 0,
          audios: [], watched: 0, watching: EpisodeWatching(status: 0, time: 0), subtitles: [], files: [])
  }

  private func file(_ height: Int, hls4: String = "", hls: String = "", http: String = "") -> FileInfo {
    FileInfo(codec: "h264", w: height * 16 / 9, h: height, quality: "\(height)p", qualityID: height,
             url: URLInfo(http: http, hls: hls, hls4: hls4, hls2: ""))
  }

  // MARK: - Offers

  func testOurKinoPubIDIsAskedDirectly() async throws {
    let catalog = Catalog()
    catalog.items[42] = item(id: 42, quality: 2160)
    let provider = KinoPubProvider(catalog: catalog)

    let offers = try await provider.offers(for: TitleQuery(kind: .movie, ids: [ExternalID(.kinopub, "42")],
                                                           names: ["Фильм"]), target: .title)
    XCTAssertEqual(offers.map(\.key), ["42"])
    XCTAssertEqual(offers.first?.access, [.inApp])
    XCTAssertEqual(offers.first?.qualities, [.uhd])
    XCTAssertTrue(catalog.searched.isEmpty, "an id we hold needs no search")
  }

  func testSearchMatchesByIMDbBeforeName() async throws {
    let catalog = Catalog()
    catalog.searchAnswers["Dune"] = [
      item(id: 1, title: "Дюна / Dune", year: 1984, imdb: 87182),
      item(id: 2, title: "Дюна / Dune", year: 2021, imdb: 1160419)
    ]
    let provider = KinoPubProvider(catalog: catalog)

    let title = TitleQuery(kind: .movie, ids: [ExternalID(.imdb, "tt1160419")], names: ["Dune"], year: 1984)
    let offers = try await provider.offers(for: title, target: .title)
    XCTAssertEqual(offers.map(\.key), ["2"], "an IMDb id beats a name and year")
  }

  func testSearchMatchesByKinopoiskID() async throws {
    let catalog = Catalog()
    catalog.searchAnswers["Брат"] = [item(id: 7, title: "Брат", year: 1997, kinopoisk: 41519)]
    let provider = KinoPubProvider(catalog: catalog)

    let offers = try await provider.offers(for: TitleQuery(kind: .movie, ids: [ExternalID(.kinopoisk, "41519")],
                                                           names: ["Брат"]), target: .title)
    XCTAssertEqual(offers.map(\.key), ["7"])
  }

  func testNameNeedsYearAndKind() async throws {
    let catalog = Catalog()
    catalog.searchAnswers["Ёлки"] = [
      item(id: 3, type: "serial", title: "Елки / Yolki", year: 2010),
      item(id: 4, title: "Елки / Yolki", year: 2010)
    ]
    let provider = KinoPubProvider(catalog: catalog)

    let film = try await provider.offers(for: TitleQuery(kind: .movie, names: ["Ёлки"], year: 2011), target: .title)
    XCTAssertEqual(film.map(\.key), ["4"], "ё folds to е, a year off by one still matches, a series does not")

    let noYear = try await provider.offers(for: TitleQuery(kind: .movie, names: ["Ёлки"]), target: .title)
    XCTAssertTrue(noYear.isEmpty, "a name alone is too weak")

    let farYear = try await provider.offers(for: TitleQuery(kind: .movie, names: ["Ёлки"], year: 2015), target: .title)
    XCTAssertTrue(farYear.isEmpty)
  }

  // MARK: - Playback

  func testEpisodePlaysItsOwnLinksInDeliveryOrder() async throws {
    let catalog = Catalog()
    catalog.items[9] = item(id: 9, type: "serial", seasons: [
      season(1, [episode(id: 101, number: 1), episode(id: 102, number: 2)]),
      season(2, [episode(id: 201, number: 1)])
    ])
    catalog.links[102] = MediaLinks(
      files: [file(720, hls4: "https://api.example/m/720.m3u8", hls: "https://cdn.example/720/hls.m3u8",
                   http: "https://cdn.example/720.mp4"),
              file(1080, hls4: "https://api.example/m/1080.m3u8", hls: "https://cdn.example/1080/hls.m3u8",
                   http: "https://cdn.example/1080.mp4")],
      subtitles: [Subtitle(lang: "eng", shift: 0, embed: false, url: "https://cdn.example/en.srt"),
                  Subtitle(lang: "rus", shift: 0, embed: true, url: "https://cdn.example/ru.srt")])
    let provider = KinoPubProvider(catalog: catalog)
    let series = TitleQuery(kind: .show, ids: [ExternalID(.kinopub, "9")])

    let streams = try await provider.streams(for: series, target: .episode(season: 1, number: 2))
    let request = try await provider.playback(of: XCTUnwrap(streams.first))
    XCTAssertEqual(request.url.absoluteString, "https://api.example/m/1080.m3u8")
    XCTAssertEqual(request.alternates.map(\.absoluteString),
                   ["https://cdn.example/1080.mp4", "https://cdn.example/1080/hls.m3u8"])
    XCTAssertEqual(request.subtitles.map(\.language), ["en"], "embedded subtitles are the stream's")

    let missing = try await provider.streams(for: series, target: .episode(season: 5, number: 1))
    XCTAssertEqual(missing, [])
    let offers = try await provider.offers(for: series, target: .episode(season: 5, number: 1))
    XCTAssertEqual(offers, [], "another episode's season is no answer")
  }

  func testATitleFoundBySearchIsReadBeforeItPlays() async throws {
    let catalog = Catalog()
    catalog.searchAnswers["Dune"] = [item(id: 2, imdb: 1160419)]
    catalog.items[2] = item(id: 2, imdb: 1160419, videos: [video(id: 51, number: 1), video(id: 52, number: 2)])
    let provider = KinoPubProvider(catalog: catalog)
    let title = TitleQuery(kind: .movie, ids: [ExternalID(.imdb, "tt1160419")], names: ["Dune"])

    let film = try await provider.streams(for: title, target: .title)
    XCTAssertEqual(film.map(\.key), ["51"], "search lists no videos")
    let second = try await provider.offers(for: title, target: .version(2))
    XCTAssertEqual(second.map(\.key), ["2"])
    let third = try await provider.offers(for: title, target: .version(3))
    XCTAssertEqual(third, [])
  }

  func testTitleOfASeriesIsItsFirstEpisodeOnService() {
    let series = item(id: 9, type: "serial", seasons: [
      season(2, [episode(id: 201, number: 1)]),
      season(1, [episode(id: 100, number: 0, duration: 0), episode(id: 101, number: 1)])
    ])
    XCTAssertEqual(KinoPubProvider.mediaID(in: series, for: .title), 101)
    XCTAssertEqual(KinoPubProvider.mediaID(in: series, for: .episode(season: 2, number: 1)), 201)
    XCTAssertNil(KinoPubProvider.mediaID(in: series, for: .episode(season: 3, number: 1)))
  }

  func testVersionPicksThatVideo() {
    let film = item(id: 5, videos: [video(id: 51, number: 1), video(id: 52, number: 2)])
    XCTAssertEqual(KinoPubProvider.mediaID(in: film, for: .version(2)), 52)
    XCTAssertEqual(KinoPubProvider.mediaID(in: film, for: .title), 51)
  }

  func testAnotherProvidersStreamIsRefused() async {
    let provider = KinoPubProvider(catalog: Catalog())
    do {
      _ = try await provider.playback(of: PlaybackStream(provider: .soap4me, key: "9", target: .title))
      XCTFail("expected a refusal")
    } catch {
      XCTAssertEqual(error as? KinoPubProvider.PlaybackError, .notThisProvider)
    }
  }

  // MARK: - Delivery

  func testDeliveryFitsTheScreenWhenAsked() {
    let files = [file(720, hls4: "a720"), file(1080, hls4: "a1080"), file(2160, hls4: "a2160")]
    XCTAssertEqual(KinoPubDelivery.bestURL(in: files), "a2160")
    XCTAssertEqual(KinoPubDelivery.bestURL(in: files, fitting: 1170), "a1080")
    XCTAssertEqual(KinoPubDelivery.bestURL(in: files, fitting: 480), "a2160", "nothing fits: the top rung")
  }

  func testDeliveryProgressiveRungKeepsUnderTheCap() {
    let files = [file(720, hls4: "https://m/720", http: "https://c/720.mp4"),
                 file(1080, hls4: "https://m/1080", http: "https://c/1080.mp4")]
    let chain = KinoPubDelivery.chain(for: files, maxHeight: 720).map(\.absoluteString)
    XCTAssertEqual(chain, ["https://m/1080", "https://c/720.mp4"])
  }

  func testDemotingMovesFailedHostsLast() {
    let chain = ["https://a/1", "https://b/2", "https://a/3"].compactMap(URL.init(string:))
    XCTAssertEqual(KinoPubDelivery.demoting(chain, hosts: ["a"]).map(\.absoluteString),
                   ["https://b/2", "https://a/1", "https://a/3"])
  }
}
