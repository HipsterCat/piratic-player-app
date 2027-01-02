//
//  VersionSourceMemoryTests.swift
//  PiraticTests
//
//  Per-title source and voice: Continue and the next episode open the same copy.
//

import XCTest
import KinoPubBackend
@testable import PiraticMetadata
@testable import ProviderLampac
@testable import Piratic

final class VersionSourceMemoryTests: XCTestCase {

  private var suiteNames: [String] = []

  override func tearDown() {
    for name in suiteNames { UserDefaults.standard.removePersistentDomain(forName: name) }
    suiteNames = []
  }

  private func suite() -> DefaultsSuite {
    let name = "VersionSourceMemoryTests.\(UUID().uuidString)"
    suiteNames.append(name)
    return .suite(name)
  }

  private func picks(_ source: String, title: Int, at date: Date) -> VersionSourceStore.Picks {
    .init(sources: [String(title): .init(value: source, date: date)])
  }

  func testSourceAndVoiceArePerTitle() {
    let store = VersionSourceStore(defaults: suite())
    store.record("filmix", for: 10)
    store.recordVoice("lostfilm", for: 10)
    store.record("soap4me", for: 20)
    store.recordVoice("4", for: 20)

    XCTAssertEqual(store.source(for: 10), "filmix")
    XCTAssertEqual(store.voice(for: 10), "lostfilm")
    XCTAssertEqual(store.source(for: 20), "soap4me")
    XCTAssertEqual(store.voice(for: 20), "4")
    XCTAssertNil(store.source(for: 30))
    XCTAssertNil(store.voice(for: 30))
  }

  func testALaterPickReplacesTheEarlierOneAndSurvivesALaunch() {
    let suite = suite()
    let store = VersionSourceStore(defaults: suite)
    store.record("filmix", for: 1)
    store.record("kinopub", for: 1)
    XCTAssertEqual(VersionSourceStore(defaults: suite).source(for: 1), "kinopub")
  }

  func testTheLatestPickOfAnyDeviceWins() {
    let store = VersionSourceStore(defaults: suite())
    let now = Date()
    store.record("kinopub", for: 1, at: now)
    store.record("kinopub", for: 2, at: now)
    store.receive(["ipad": picks("soap4me", title: 1, at: now.addingTimeInterval(60)),
                   "mac": picks("filmix", title: 2, at: now.addingTimeInterval(-60))])
    XCTAssertEqual(store.source(for: 1), "soap4me")
    XCTAssertEqual(store.source(for: 2), "kinopub")
  }

  /// Cards used to write kino.pub over the viewer's pick, with no date to tell which was last.
  func testUndatedPicksPreferTheOtherSource() {
    let suite = suite()
    suite.defaults.set(["1": "kinopub", "2": "filmix"], forKey: "versionSourceLast.v1")
    suite.defaults.set(["2": "lostfilm"], forKey: "versionSourceVoice.v1")
    let store = VersionSourceStore(defaults: suite)
    XCTAssertEqual(store.source(for: 1), "kinopub")
    XCTAssertEqual(store.source(for: 2), "filmix")
    XCTAssertEqual(store.voice(for: 2), "lostfilm")
    store.receive(["ipad": picks("soap4me", title: 1, at: Date(timeIntervalSince1970: 0))])
    XCTAssertEqual(store.source(for: 1), "soap4me")
  }

  func testAStandInDoesNotReplaceThePick() {
    let store = VersionSourceStore(defaults: suite())
    store.record("soap4me", for: 1)
    store.noteStandIn("kinopub", for: 1)
    store.recordPlayed("kinopub", for: 1)
    XCTAssertEqual(store.source(for: 1), "soap4me")
    // Picked by hand: now it is the viewer's choice, and stays one.
    store.record("kinopub", for: 1)
    store.record("soap4me", for: 1)
    store.recordPlayed("kinopub", for: 1)
    XCTAssertEqual(store.source(for: 1), "kinopub")
  }

  func testOnlyTheOldestPickGoesPastTheLimit() {
    let store = VersionSourceStore(defaults: suite())
    let start = Date()
    for title in 0...VersionSourceStore.limit {
      store.record("filmix", for: title, at: start.addingTimeInterval(Double(title)))
    }
    XCTAssertNil(store.source(for: 0))
    XCTAssertEqual(store.source(for: 1), "filmix")
    XCTAssertEqual(store.source(for: VersionSourceStore.limit), "filmix")
  }

  func testSourceKeyMapsToThePickerRow() {
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "filmix-12-1-2-lostfilm"), "filmix")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "soap4me-99"), "soap4me")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "online-vk-1"), "vkvideo")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "online-rutube-1"), "rutube")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "lampac-rezka-10-1-1"), "hdrezka")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "lampac-anilibria-10"), "anilibria")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "lampac-collaps-10"), "collaps")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "lampac-phantom-10"), "alloha")
    XCTAssertNil(VersionSourceMemory.id(forSourceKey: "youtube-abc"))
  }

  /// Each source knows its own videos and no other's, and is found by its id.
  @MainActor
  func testASourceDescribesItself() {
    let sources = PlaybackSources.servers + PlaybackSources.services
    XCTAssertEqual(sources.map(\.id), ["plex", "jellyfin", "emby", "soap4me", "filmix", "vkvideo", "rutube"])
    XCTAssertEqual(sources.map(\.name), ["Plex", "Jellyfin", "Emby", "soap4.me", "Filmix", "VK Видео", "Rutube"])
    for source in sources {
      XCTAssertEqual(PlaybackSources.of(source.id).keyPrefix, source.keyPrefix)
      XCTAssertEqual(PlaybackSources.id(ofKey: source.keyPrefix + "1"), source.id)
    }
    XCTAssertEqual(["jellyfin", "kinopub", "soap4me", "filmix", "hdrezka"].map { SourceOrder.tier($0, last: nil) }, [1, 2, 2, 3, 3])
    XCTAssertEqual(SourceOrder.tier("hdrezka", last: "hdrezka"), 0)
    XCTAssertEqual(VersionSourceMemory.name(of: "hdrezka"), "Rezka")
    XCTAssertEqual(VersionSourceMemory.name(of: "collaps"), "Collaps")
    XCTAssertTrue(VersionSourceMemory.isAddon("addon:org.example|a"))
    XCTAssertEqual(VersionSourceMemory.name(of: "addon:unknown"), "unknown")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "addon:org.example|a|7-film"), "addon:org.example|a")
  }

  @MainActor
  func testLampacEnglishSourceNamesAndAudio() throws {
    let url = try XCTUnwrap(URL(string: "http://lampac.example/lite/x"))
    let vidSrc = LampacBalancer(name: "VidSrc (ENG)", id: "vidsrc", url: url)
    let movPi = LampacBalancer(name: "MovPI (eng) ", id: "movpi", url: url)
    let kodik = LampacBalancer(name: "Kodik (Аниме)", id: "kodik", url: url)
    XCTAssertEqual(LampacPlaybackSource.rowName(vidSrc), "VidSrc")
    XCTAssertEqual(LampacPlaybackSource.rowName(movPi), "MovPI")
    XCTAssertEqual(LampacPlaybackSource.rowName(kodik), "Kodik (Аниме)")
    XCTAssertEqual(LampacPlaybackSource.openingVoice(nil, balancer: vidSrc)?.language, "Eng")
    XCTAssertEqual(LampacPlaybackSource.openingVoice("По умолчанию", balancer: vidSrc)?.language, "Eng")
    XCTAssertEqual(LampacPlaybackSource.openingVoice("Рус. Оригинальный", balancer: vidSrc)?.language, "Рус")
    XCTAssertNil(LampacPlaybackSource.openingVoice(nil, balancer: kodik))
  }

  /// A Russian series' rows (Sasha 2026-12-23): «Не требуется» and «Рус. Оригинальный» had
  /// become the names of Alloha, HDVB and Lift. The service names the row; its line has the studio.
  @MainActor
  func testALampacRowsLineHasTheStudio() throws {
    let url = try XCTUnwrap(URL(string: "http://lampac.example/lite/x"))
    let alloha = LampacBalancer(name: "Alloha", id: "alloha", url: url)
    let vibix = LampacBalancer(name: "Vibix", id: "vibix", url: url)
    let lift = LampacBalancer(name: "Lift", id: "lift", url: url)
    XCTAssertEqual(LampacPlaybackSource.rowName(vibix), "Vibix")
    let studio = try XCTUnwrap(LampacPlaybackSource.openingVoice("ColdFilm", balancer: vibix))
    XCTAssertEqual([studio.language, studio.studio, studio.voicing], ["Рус", "ColdFilm", nil])
    XCTAssertEqual(LampacPlaybackSource.openingVoice("Рус. Оригинальный", balancer: lift), OpeningVoice(language: "Рус"))
    XCTAssertEqual(LampacPlaybackSource.openingVoice("Не требуется", balancer: alloha, originalLanguage: "ru"), OpeningVoice(language: "Рус"))
    XCTAssertNil(LampacPlaybackSource.openingVoice("Не требуется", balancer: alloha))
    XCTAssertNil(LampacPlaybackSource.openingVoice("По умолчанию", balancer: alloha, originalLanguage: "ru"))
    XCTAssertNil(LampacPlaybackSource.openingVoice("Vibix", balancer: vibix)?.studio, "the source's own name is no studio")
  }

  func testAVoicesLabelIsReadAsLanguageStudioAndKind() {
    func read(_ label: String, _ language: String? = nil) -> [String?] {
      let voice = OpeningVoice(label: label, language: language)
      return [voice?.language, voice?.studio, voice?.voicing]
    }
    XCTAssertEqual(read("Дублированный (Русский) Red Head Sound"), ["Рус", "Red Head Sound", "DUB"])
    XCTAssertEqual(read("Дубляж"), ["Рус", nil, "DUB"])
    XCTAssertEqual(read("Синема УС (MVO)"), ["Рус", "Синема УС", "MVO"])
    XCTAssertEqual(read("LostFilm (Укр)"), ["Укр", "LostFilm", nil])
    XCTAssertEqual(read("Cartoon Network"), ["Рус", "Cartoon Network", nil])
    XCTAssertEqual(read("English 5.1", "en"), ["Eng", nil, nil])
  }

  /// Sasha 2026-12-25: «понятно что рус но интереснее какая дорожка dub mvo coldfilm».
  @MainActor
  func testASourcesLineLeavesTheViewersOwnLanguageOut() {
    func line(_ label: String, _ language: String? = nil, own: String = "ru") -> [String?] {
      var facts = TitlePlaybackFacts(sourceQuality: "4K", captions: true)
      let voice = OpeningVoice(label: label, language: language)
      facts.languages = [voice?.language].compactMap { $0 }
      facts.studio = voice?.studio
      facts.voicing = voice?.voicing
      let named = facts.namingVoice(own: own)
      return [named.languages.first, named.studio, named.voicing]
    }
    XCTAssertEqual(line("ColdFilm"), [nil, "ColdFilm", nil])
    XCTAssertEqual(line("Дубляж"), [nil, nil, "DUB"])
    XCTAssertEqual(line("Русский", "ru"), ["Рус", nil, nil], "nothing else is known")
    XCTAssertEqual(line("LostFilm (Укр)"), ["Укр", "LostFilm", nil])
    XCTAssertEqual(line("ColdFilm", own: "en"), ["Рус", "ColdFilm", nil])
  }

  /// The hero's voice is the player's: the best dub, or the one remembered for the series.
  @MainActor
  func testTheOpeningVoiceIsTheOneThePlayerPicks() throws {
    let suite = "OpeningVoiceTests"
    UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    let store = TrackPreferenceStore(defaults: .suite(suite))
    let tracks = [
      AudioTrackInfo(lang: "rus", typeId: 2, authorTitle: "LE-Production", index: 1),
      AudioTrackInfo(lang: "rus", typeId: 2, authorTitle: "LostFilm", index: 2),
      AudioTrackInfo(lang: "eng", typeId: 6, index: 3),
    ]
    let episode = Episode(id: 7, title: "", thumbnail: "", duration: 60, tracks: 3, number: 1, ac3: 0, audios: [], watched: 0,
                          watching: EpisodeWatching(status: -1, time: 0), subtitles: [], files: [])
      .stamped(season: 1, mediaId: 70, seriesTitle: "")
    let scope = TrackMemoryScope.season(titleID: 70, season: 1)
    store.recordAudio(AudioTrackSignature(tracks[1]), in: [scope], picked: true)
    let voice = try XCTUnwrap(OpeningVoice(of: episode, tracks: tracks, preferences: store))
    XCTAssertEqual([voice.language, voice.studio, voice.voicing], ["Рус", "LostFilm", "MVO"])
  }

#if !os(tvOS)
  /// A scrolled list keeps its rows' places, but a source still being checked stays above
  /// the ones without the video.
  func testAScrolledListKeepsCheckedRowsAboveMissingOnes() {
    XCTAssertEqual(
      VersionPickerFeed.held(["found", "geo", "late", "rezka", "kinogo"],
                             frozen: ["rezka", "found", "kinogo", "geo"], missing: ["rezka", "kinogo"]),
      ["found", "geo", "late", "rezka", "kinogo"])
  }
#endif

  /// Sasha 2026-12-25: the last pick, own servers, Кинопаб and soap4.me, the rest; the better
  /// quality first within a group.
  @MainActor
  func testSourcesStandInTheirGroups() {
    func order(last: String?, _ marks: [String: String] = [:]) -> [String] {
      SourceOrder.sorted(["kinopub", "kinobase", "plex", "jellyfin", "soap4me", "filmix"], last: last,
                         quality: { SourceOrder.quality(marks[$0]) }, id: { $0 })
    }
    XCTAssertEqual(order(last: nil), ["plex", "jellyfin", "kinopub", "soap4me", "kinobase", "filmix"])
    XCTAssertEqual(order(last: "filmix"), ["filmix", "plex", "jellyfin", "kinopub", "soap4me", "kinobase"])
    XCTAssertEqual(order(last: "kinopub", ["jellyfin": "4K", "plex": "HD", "kinobase": "4K"]),
                   ["kinopub", "jellyfin", "plex", "soap4me", "kinobase", "filmix"])
    XCTAssertEqual(order(last: nil, ["kinopub": "HD", "soap4me": "4K"]),
                   ["plex", "jellyfin", "soap4me", "kinopub", "kinobase", "filmix"])
  }

  /// «Где смотреть» on the page and in its popup: a source found later joins at the end; with
  /// the last answer the better one leads.
  @MainActor
  func testSourcesStayPutWhileTheOthersAnswer() {
    let marks = ["vibix": "HD", "alloha": "4K", "plex": "HD"]
    func order(settled: Bool) -> [String] {
      SourceOrder.arriving(["alloha", "vibix", "plex"], last: nil, arrived: ["vibix"], settled: settled,
                           quality: { SourceOrder.quality(marks[$0]) }, voices: { _ in 0 }, id: { $0 })
    }
    XCTAssertEqual(order(settled: false), ["plex", "vibix", "alloha"])
    XCTAssertEqual(order(settled: true), ["plex", "alloha", "vibix"])
    XCTAssertEqual(SourceOrder.arrivals(["vibix"], showing: ["alloha", "vibix"], settled: false), ["vibix", "alloha"])
  }

  /// A series' popup lists what the page's row does: found, playing here, not listed already.
  @MainActor
  func testSourcesPlayingHere() {
    let row = { (id: String, status: VersionSourceStatus, outside: Bool) in
      VersionSource(id: id, name: id, status: status, opensOutside: outside, play: {},
                    resolve: outside ? nil : { @MainActor @Sendable in .failed("") })
    }
    let sources = [row("soap4me", .ready, false), row("vibix", .ready, false), row("rezka", .checking, false),
                   row("collaps", .missing, false), row("vkvideo", .ready, false), row("start", .ready, true)]
    XCTAssertEqual(VersionSource.playingHere(sources, besides: ["soap4me"]).map(\.id), ["vibix"])
  }

  /// Two Lampac modules of one service: the one still asking stands for the empty one.
  @MainActor
  func testOneRowPerService() {
    let row = { (id: String, status: VersionSourceStatus) in
      VersionSource(id: id, name: id, status: status, play: {})
    }
    let rows = VersionSource.onePerService([row("hdrezka", .checking), row("geo", .checking),
                                            row("hdrezka", .missing), row("kinogo", .missing), row("kinogo", .missing)])
    XCTAssertEqual(rows.map(\.id), ["hdrezka", "geo", "kinogo"])
    XCTAssertEqual(rows.map(\.status), [.checking, .checking, .missing])
  }
}
