import CoreModels
import Foundation
@testable import ProviderLampac
import XCTest

/// One Lampac source as a `PlaybackProvider`: the walk over its pages, and which file plays.
final class LampacProviderTests: XCTestCase {
  private static func url(_ path: String) -> URL { URL(string: "http://lampac.example/\(path)")! }

  private static func file(_ name: String, label: String? = nil, voice: String? = nil, quality: String? = nil,
                           episode: Int? = nil, method: LampacFile.Method = .play,
                           subtitles: [LampacSubtitle] = [], qualities: [String] = []) -> LampacFile {
    LampacFile(method: method, url: url(name), qualities: qualities.map { ($0, url("\($0).mp4")) }, subtitles: subtitles, headers: [:], label: label,
               voiceName: voice, maxQuality: quality, season: nil, episode: episode)
  }

  private static func link(_ name: String, _ path: String, active: Bool = false, number: Int? = nil) -> LampacLink {
    LampacLink(name: name, url: url(path), active: active, number: number)
  }

  /// A film with a row per voice, and a series behind an unsure list with a page per voice.
  private static let pages: [String: LampacPage] = [
    "film": .movie(voices: [], files: [
      file("dub.m3u8", label: "Дубляж", quality: "2160p",
           subtitles: [.init(label: "Русские", url: url("ru.srt")), .init(label: "Русские форсированные", url: url("f.srt"))]),
      file("lost.mp4", label: "LostFilm", quality: "1080p"), file("call", label: "Call", method: .call),
    ]),
    "series": .similar([link("Команда мечты", "other", number: 2020), link("Команды", "seasons", number: 2020)]),
    "seasons": .seasons(voices: [], seasons: [link("2 сезон", "s2", number: 2), link("1 сезон", "s1", number: 1)]),
    "s1": .episodes(voices: [link("LostFilm", "s1", active: true), link("ColdFilm", "s1c")],
                    files: [file("l1.m3u8", quality: "720p", episode: 1), file("l2.m3u8", quality: "480p", episode: 2)]),
    "s1c": .episodes(voices: [link("LostFilm", "s1"), link("ColdFilm", "s1c", active: true)], files: [file("c1.m3u8", episode: 1)]),
    "s2": .episodes(voices: [], files: [file("x.m3u8", voice: "Кубик", episode: 1)]),
    "dash": .movie(voices: [], files: [file("a.mpd", label: "A"), file("b.mp4", label: "B")]),
    "only-dash": .movie(voices: [], files: [file("a.mpd", label: "A")]),
    "search": .movie(voices: [], files: [file("review", label: "Дюна — анализ сюжета"), file("dune", label: "Дюна (2021) 1080p")]),
    "sizes": .movie(voices: [], files: [file("auto.m3u8", qualities: ["2160p", "1080p Ultra", "720p"])]),
    "empty": .empty,
  ]
  private let film = TitleQuery(kind: .movie, names: ["Дюна", "Dune"], year: 2021)
  private let series = TitleQuery(kind: .show, names: ["Команды"], year: 2020)

  private func provider(_ start: String, voice: String? = nil) -> LampacProvider {
    LampacProvider(LampacBalancer(name: "Rezka", id: "rezka", url: Self.url(start)),
                   server: LampacServer(baseURL: Self.url(""), uid: "me"), voice: voice, service: .init(
      page: { url in
        guard let page = Self.pages[url.lastPathComponent] else { throw URLError(.badServerResponse) }
        return page
      },
      resolve: { _ in Self.file("called.m3u8", subtitles: [.init(label: "eng", url: Self.url("en.srt"))]) }))
  }

  private func failure(_ provider: LampacProvider, _ target: LampacTarget) async -> LampacProvider.Failure? {
    do {
      _ = try await provider.playback(of: target)
      return nil
    } catch { return error as? LampacProvider.Failure }
  }

  func testAFilmsRowsAreItsVoices() async throws {
    let facts = await provider("film").facts(for: .init(titles: ["Дюна"], year: 2021))
    XCTAssertEqual(facts.state, .found)
    XCTAssertEqual(facts.voiceNames, ["Дубляж", "LostFilm", "Call"])
    XCTAssertEqual(facts.openingVoice, "Дубляж")
    XCTAssertEqual(facts.quality, "4K")
    XCTAssertEqual(facts.subtitleFiles.map(\.url), [Self.url("ru.srt")], "signs alone are no subtitles")
    XCTAssertTrue(facts.subtitles)
    let streams = try await provider("film").streams(for: film, target: .title)
    XCTAssertEqual(streams.map(\.voice?.name), ["Дубляж", "LostFilm", "Call"])
    XCTAssertEqual(streams.map(\.quality), [.uhd, .fullHD, nil])
    let request = try await provider("film").playback(of: streams[1])
    XCTAssertEqual(request.url.absoluteString, "http://lampac.example/lost.mp4?uid=me")
  }

  func testAnEpisodeIsWalkedTo() async throws {
    let target = LampacTarget(titles: ["Команды"], year: 2020, season: 1, episode: 1)
    let facts = await provider("series").facts(for: target)
    XCTAssertEqual(facts.voiceNames, ["LostFilm", "ColdFilm"])
    XCTAssertEqual(facts.quality, "720p", "the episode's own")
    XCTAssertEqual(facts.seasons, [1, 2])
    XCTAssertEqual(facts.episodes, 2)
    let streams = try await provider("series").streams(for: series, target: .episode(season: 1, number: 1))
    XCTAssertEqual(streams.map(\.voice?.name), ["LostFilm", "ColdFilm"])
    let request = try await provider("series").playback(of: XCTUnwrap(streams.last))
    XCTAssertEqual(request.url.lastPathComponent, "c1.m3u8")
    XCTAssertEqual(request.stream.voice?.name, "ColdFilm")
  }

  func testASeriesOpensAtItsFirstEpisode() async throws {
    let streams = try await provider("series").streams(for: series, target: .title)
    XCTAssertEqual(streams.first?.target, .episode(season: 1, number: 1))
    let offers = try await provider("series").offers(for: series, target: .title)
    XCTAssertEqual(offers.map(\.provider), ["lampac:rezka"])
  }

  func testWhatItLacksIsNotOffered() async throws {
    var offers = try await provider("series").offers(for: series, target: .episode(season: 1, number: 9))
    XCTAssertEqual(offers, [])
    offers = try await provider("series").offers(for: series, target: .episode(season: 5, number: 1))
    XCTAssertEqual(offers, [])
    offers = try await provider("film").offers(for: film, target: .episode(season: 1, number: 1))
    XCTAssertEqual(offers, [], "a film has no episodes")
    offers = try await provider("empty").offers(for: film, target: .title)
    XCTAssertEqual(offers, [])
    do {
      _ = try await provider("down").offers(for: film, target: .title)
      XCTFail("no answer reads as «not there»")
    } catch { XCTAssertEqual(error as? LampacProvider.Failure, .noAnswer) }
  }

  func testTheRememberedVoiceOpensWhereTheSourceHasIt() async throws {
    let target = LampacTarget(titles: ["Команды"], year: 2020, season: 1, episode: 1)
    var request = try await provider("series", voice: "ColdFilm").playback(of: target)
    XCTAssertEqual(request.url.lastPathComponent, "c1.m3u8")
    request = try await provider("series", voice: "Другая").playback(of: target)
    XCTAssertEqual(request.stream.voice?.name, "LostFilm")
    request = try await provider("film", voice: "Call").playback(of: .init(titles: [], year: 0))
    XCTAssertEqual(request.url.lastPathComponent, "called.m3u8")
    XCTAssertEqual(request.subtitles.map(\.language), ["en"], "the ones that came with the stream")
    let second = LampacTarget(titles: ["Команды"], year: 2020, season: 1, episode: 2)
    let lacking = await failure(provider("series", voice: "ColdFilm"), second)
    XCTAssertEqual(lacking, .notFound, "the voice's page has no such episode")
  }

  func testAStreamWhoseVoiceIsGoneDoesNotPlayAnother() async throws {
    let streams = try await provider("series").streams(for: series, target: .episode(season: 1, number: 1))
    let listed = try XCTUnwrap(streams.first)
    let gone = PlaybackStream(provider: listed.provider, key: listed.key.replacingOccurrences(of: "LostFilm", with: "Кубик"),
                              target: listed.target)
    do {
      _ = try await provider("series").playback(of: gone)
      XCTFail("plays another voice")
    } catch { XCTAssertEqual(error as? LampacProvider.Failure, .notFound) }
  }

  func testANativeFileComesBeforeDash() async throws {
    let target = LampacTarget(titles: [], year: 0)
    var request = try await provider("dash").playback(of: target)
    XCTAssertEqual(request.stream.voice?.name, "B")
    request = try await provider("only-dash").playback(of: target)
    XCTAssertEqual(request.url.lastPathComponent, "a.mpd")
    let dash = try XCTUnwrap(URL(string: "https://example.invalid/2160.mpd?sig=abcd"))
    let native = try XCTUnwrap(URL(string: "https://example.invalid/720.m3u8"))
    let other = try XCTUnwrap(URL(string: "file:///private/movie"))
    XCTAssertEqual(LampacProvider.preferred([dash, native]), native)
    XCTAssertEqual(LampacProvider.preferred([dash]), dash)
    XCTAssertNil(LampacProvider.preferred([other]), "only web links can leave the app")
  }

  func testADownloadTakesTheChosenQuality() async throws {
    let target = LampacTarget(titles: [], year: 0)
    for (lines, name) in [(nil, "2160p.mp4"), (1080, "1080p Ultra.mp4"), (900, "720p.mp4"), (480, "720p.mp4")] as [(Int?, String)] {
      let request = try await provider("sizes").playback(of: target, lines: lines)
      XCTAssertEqual(request.url.lastPathComponent, name)
    }
    let called = try await provider("film").playback(of: target, lines: 720)
    XCTAssertEqual(called.url.lastPathComponent, "dub.m3u8", "a source with one file gives it")
    let options = LampacProvider.ordered([("auto", Self.url("a")), ("4K", Self.url("4k")), ("720p", Self.url("720"))], wanted: 1080)
    XCTAssertEqual(options.map(\.lastPathComponent), ["720", "4k", "a"])
  }

  func testAListedVoiceOpensItsOwnFileEvenInDash() async throws {
    let lampac = provider("dash")
    let streams = try await lampac.streams(for: film, target: .title)
    XCTAssertEqual(streams.map(\.voice?.name), ["A", "B"])
    let request = try await lampac.playback(of: XCTUnwrap(streams.first))
    XCTAssertEqual(request.url.lastPathComponent, "a.mpd")
  }

  func testASearchModulesFilmIsKnownByItsName() async throws {
    let target = LampacTarget(titles: ["Дюна"], year: 2021)
    let found = await provider("search").namedFilm(for: target)
    XCTAssertEqual(found?.url.lastPathComponent, "dune")
    let request = await provider("search").playback(of: try XCTUnwrap(found))
    XCTAssertEqual(request?.url.absoluteString, "http://lampac.example/dune?uid=me")
  }

  // MARK: Whether it is this film

  /// A source of the given id, its pages told apart by what they are asked with.
  private func source(_ id: String, query: String = "imdb_id=tt1&title=T", ownPage: Bool = false, minutes: Double? = nil,
                      page: @escaping @Sendable (_ names: Set<String>) -> LampacPage?) throws -> LampacProvider {
    var balancer = LampacBalancer(name: id, id: id, url: try XCTUnwrap(URL(string: "http://lampac.example/lite/\(id)?\(query)")))
    balancer.hasOwnPage = ownPage
    return LampacProvider(balancer, server: LampacServer(baseURL: Self.url("")), voice: nil, service: .init(
      page: { url in
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let page = page(Set(items.map(\.name))) else { throw URLError(.badServerResponse) }
        return page
      },
      resolve: { _ in Self.file("called.m3u8") },
      length: { _ in minutes.map { $0 * 60 } }))
  }

  private static let anyFilm = LampacPage.movie(voices: [], files: [file("a.m3u8", label: "1080p")])
  private static let calledFilm = LampacPage.movie(voices: [], files: [file("video", label: "English", method: .call)])

  /// The Surgeon (2027): VeoVeo opened its namesake of 2022, found by the name alone.
  private static func veoVeo(hasID: Bool) -> @Sendable (Set<String>) -> LampacPage? {
    { names in
      if names.contains("movieid") { return anyFilm }
      if names.contains("similar") {
        return .similar([link("Хирург", "lite/veoveo?movieid=1", number: 2022), link("Хирург", "lite/veoveo?movieid=2", number: 2026)])
      }
      return hasID || names.contains("title") ? anyFilm : nil
    }
  }

  func testVeoVeosNamesakeOfAnotherYearIsNotTheFilm() async throws {
    let lampac = try source("veoveo", minutes: 92, page: Self.veoVeo(hasID: false))
    var target = LampacTarget(titles: ["Хирург", "The Surgeon"], year: 2024, minutes: 92)
    var facts = await lampac.facts(for: target)
    XCTAssertEqual(facts.state, .missing)
    let failed = await failure(lampac, target)
    XCTAssertEqual(failed, .notFound)
    target.year = 2022
    facts = await lampac.facts(for: target)
    XCTAssertEqual(facts.state, .found, "the film of 2022 itself is still found by name")
    let request = try await lampac.playback(of: target)
    XCTAssertEqual(request.url.lastPathComponent, "a.m3u8")
  }

  func testVeoVeoIsBelievedByID() async throws {
    let facts = await (try source("veoveo", page: Self.veoVeo(hasID: true)))
      .facts(for: .init(titles: ["Другое имя"], year: 1990, minutes: 92))
    XCTAssertEqual(facts.state, .found, "its name and year there do not matter")
  }

  func testANameMatchIsCheckedByLength() async throws {
    // (year asked for, the video's minutes, whether it is the film), the entry being of 2022 or 2026.
    for (year, minutes, expected) in [(2022, 92, true), (2022, 118, true), (2022, 20, false), (2023, 95, true),
                                      (2023, 110, false), (2022, nil, true)] as [(Int, Double?, Bool)] {
      let lampac = try source("veoveo", minutes: minutes, page: Self.veoVeo(hasID: false))
      let target = LampacTarget(titles: ["Хирург"], year: year, minutes: 92)
      let facts = await lampac.facts(for: target)
      XCTAssertEqual(facts.state == .found, expected, "\(year) \(minutes ?? -1)")
      let failed = await failure(lampac, target)
      XCTAssertEqual(failed == nil, expected, "\(year) \(minutes ?? -1)")
    }
  }

  /// VeoVeo's list answers 500, so its namesake is told by the length alone.
  func testWithoutAListTheNameNeedsTheExactLength() async throws {
    for (known, minutes, expected) in [(133, 134, true), (92, 89, false), (92, nil, false), (nil, 92, false)] as [(Int?, Double?, Bool)] {
      let lampac = try source("veoveo", minutes: minutes) { $0.contains("title") && !$0.contains("similar") ? Self.anyFilm : nil }
      let target = LampacTarget(titles: ["T"], year: 2025, minutes: known)
      let facts = await lampac.facts(for: target)
      XCTAssertEqual(facts.state == .found, expected, "\(minutes ?? -1) for \(known ?? -1)")
      let failed = await failure(lampac, target)
      XCTAssertEqual(failed == nil, expected, "\(minutes ?? -1) for \(known ?? -1)")
    }
  }

  func testAFilesLengthIsReadFromItsHead() {
    func bytes(_ value: UInt64, _ size: Int) -> [UInt8] { (0..<size).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) } }
    let lead = Array("....ftypisom....moov....mvhd".utf8)
    let short = lead + [0, 0, 0, 0] + bytes(1, 4) + bytes(1, 4) + bytes(1_000, 4) + bytes(6_204_000, 4)
    let long = lead + [1, 0, 0, 0] + bytes(1, 8) + bytes(1, 8) + bytes(600, 4) + bytes(3_722_400, 8)
    XCTAssertEqual(LampacProvider.movieLength(inHead: Data(short)), 6_204)
    XCTAssertEqual(LampacProvider.movieLength(inHead: Data(long)), 6_204)
    XCTAssertNil(LampacProvider.movieLength(inHead: Data(short.dropLast(2))), "cut short")
    XCTAssertNil(LampacProvider.movieLength(inHead: Data("ftypisom....mdat".utf8)), "the index is at the end")
  }

  func testAFilmNotOutYetNeedsProof() async throws {
    let target = LampacTarget(titles: ["Хирург", "The Surgeon"], year: 2026, minutes: 92, isReleased: false)
    func state(_ lampac: LampacProvider, _ target: LampacTarget) async -> LampacSourceFacts.State {
      await lampac.facts(for: target).state
    }
    for id in ["vidsrc", "vidlink", "videasy", "movpi"] {
      let player = try source(id, minutes: 92) { _ in Self.calledFilm }
      XCTAssertTrue(player.balancer.answersAnyID)
      var found = await state(player, target)
      XCTAssertEqual(found, .missing, "\(id) links to any id")
      found = await state(player, .init(titles: ["Дюна"], year: 2021, minutes: 155))
      XCTAssertEqual(found, .found, "\(id) stays for a film that is out")
    }
    var found = await state(try source("veoveo", minutes: 92, page: Self.veoVeo(hasID: false)), target)
    XCTAssertEqual(found, .noAnswer, "asked by its ids alone it answers 503; its namesake of the same year is no proof")
    found = await state(try source("veoveo", query: "title=T", minutes: 92, page: Self.veoVeo(hasID: true)), target)
    XCTAssertEqual(found, .missing, "no id to ask by")
    for (minutes, expected) in [(92, .found), (2, .missing), (nil, .noAnswer)] as [(Double?, LampacSourceFacts.State)] {
      found = await state(try source("collaps", minutes: minutes) { $0.contains("title") ? nil : Self.calledFilm }, target)
      XCTAssertEqual(found, expected, "found by id, \(minutes ?? -1) minutes")
    }
    found = await state(try source("kinogo", query: "title=T&href=x", ownPage: true, minutes: 92) { _ in Self.anyFilm }, target)
    XCTAssertEqual(found, .found, "the page a person saved")
  }

  func testCaptionsComeAfterDialogueAndSignsAreSkipped() {
    let files = [("Русские форсированные", "f"), ("English SDH", "s"), ("English", "e"), ("Русские", "r"), ("English", "e")]
      .map { LampacSubtitle(label: $0.0, url: URL(string: "https://x/\($0.1).srt")!) }
    XCTAssertEqual(LampacProvider.subtitles(files).map(\.url.absoluteString), ["https://x/e.srt", "https://x/r.srt", "https://x/s.srt"])
  }

  func testQualityInTheSourcesWords() {
    XCTAssertEqual(["4K HDR", "2160p", "1080p Ultra", "720p", "480p", "auto"].map(LampacProvider.quality),
                   [.uhd, .uhd, .fullHD, .hd, .sd, nil])
  }
}
