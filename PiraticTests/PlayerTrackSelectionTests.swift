//
//  PlayerTrackSelectionTests.swift
//  PiraticTests
//
//  That the player asks the resolver — and gets the same answer — on every platform this
//  bundle runs on. The gap this covers was not a wrong rule but a missing one: the
//  cataloguing and the decision were fenced to tvOS, so on iOS nothing chose anything and
//  no test noticed, because there was no player test at all.
//
//  The bridge to what the system player can actually select (`SubtitleRenditions`) is
//  covered here too rather than only in `KinoPubBackend`: package tests run on macOS alone,
//  and this bundle runs on the iOS and tvOS simulators in CI.
//

import XCTest
import AVFoundation
import KinoPubBackend
import PiraticKit
import PiraticMedia
import PiraticMetadata
// The app target's module is `KinoPub` — see `PlaybackPreflightTests`.
@testable import Piratic

@MainActor
final class PlayerTrackSelectionTests: XCTestCase {

  private struct StubItem: PlayableItem {
    let id: Int
    var files: [FileInfo] = []
    var trailer: Trailer?
    var metadata: WatchingMetadata
    var subtitles: [Subtitle] = []
    var audioTracks: [AudioTrackInfo] = []
  }

  private var defaults: UserDefaults!
  private var suiteName: String!
  private var store: TrackPreferenceStore!
  private var preflight: PlaybackPreflight!

  /// The app's language settings live in `UserDefaults.standard`, which the player reads.
  /// Pinned for every test to Sasha's own setup — Russian audio, English subtitles, shown
  /// with foreign audio — so nothing here depends on the simulator's languages.
  private static let settingKeys = [PlaybackLanguagePreferences.audioLanguagesKey,
                                    PlaybackLanguagePreferences.subtitleLanguagesKey,
                                    PlaybackLanguagePreferences.subtitleModeKey]
  private var savedSettings: [String: Any] = [:]

  override func setUp() async throws {
    suiteName = "PlayerTrackSelectionTests.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    store = TrackPreferenceStore(defaults: .suite(suiteName))
    preflight = PlaybackPreflight(preferences: store, contentService: VideoContentServiceMock())
    // Runs the one-time migration first, so it cannot overwrite the list below.
    _ = PlaybackLanguagePreferences.current
    for key in Self.settingKeys {
      savedSettings[key] = UserDefaults.standard.object(forKey: key)
    }
    PlaybackLanguageList.set(.audio, ["ru"])
    PlaybackLanguageList.set(.subtitles, ["en"])
    PlaybackLanguagePreferences.setSubtitleMode(.foreignAudio)
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suiteName)
    for key in Self.settingKeys {
      UserDefaults.standard.set(savedSettings[key], forKey: key)
    }
  }

  private func subtitles(_ languages: [String]) -> [Subtitle] {
    languages.map { Subtitle(lang: $0, shift: 0, embed: false, url: "https://e.x/\($0).srt") }
  }

  private func manager(for item: StubItem, mode: WatchMode = .media) -> PlayerManager {
    PlayerManager(playItem: item,
                  watchMode: mode,
                  downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>(fileSaver: FileSaver()),
                  actionsService: UserActionsServiceMock(),
                  contentService: VideoContentServiceMock(),
                  trackPreferences: store,
                  preflight: preflight)
  }

  private func item(subtitles languages: [String],
                    audio: [AudioTrackInfo] = []) -> StubItem {
    StubItem(id: 7,
             metadata: WatchingMetadata(id: 7, video: 1, season: nil),
             subtitles: subtitles(languages),
             audioTracks: audio)
  }

  // MARK: - The player asks, on every platform

  /// The catalogue existing at all is the platform-fenced half that was missing: off tvOS
  /// `subtitleTracks` stayed empty, so there was nothing for anything to decide between.
  func testTheItemsSubtitlesAreCataloguedWhereverThePlayerRuns() {
    let player = manager(for: item(subtitles: ["rus", "eng"]))
    XCTAssertEqual(player.subtitleTracks.count, 2)
    XCTAssertEqual(player.subtitleTracks.map(\.lang), ["rus", "eng"])
  }

  /// The player must not answer this question its own way. Whatever a card or a Play button
  /// would have been told is what the player opens with.
  func testTheOpeningSubtitleIsWhateverThePreflightDecided() {
    let stub = item(subtitles: ["rus", "eng"])
    let expected = preflight.plan(for: stub,
                                  profile: TitleTrackProfile(),
                                  subtitles: SubtitleSelector.tracks(in: stub.subtitles))
    XCTAssertEqual(manager(for: stub).primaryTrack, expected.decision.subtitle)
  }

  /// A remembered choice is the strongest input there is, and it has to reach the player on
  /// the platform the choice was made on *and* the ones it was not.
  func testARememberedChoiceIsWhatThePlayerOpensWith() throws {
    let stub = item(subtitles: ["rus", "eng"])
    let english = try XCTUnwrap(SubtitleSelector.tracks(in: stub.subtitles).last)
    store.recordSubtitle(SubtitleChoiceSignature(english),
                         in: preflight.scopes(for: stub, profile: TitleTrackProfile()),
                         picked: true)
    XCTAssertEqual(manager(for: stub).primaryTrack?.lang, "eng")
  }

  /// A forced track with no ISO language — common on Russian / third-party releases —
  /// still has to be the one the next episode opens with.
  func testARememberedLanguageLessForcedTrackOpensOnTheNextEpisode() throws {
    func unnamed(_ episode: Int) -> StubItem {
      StubItem(id: 7,
               metadata: WatchingMetadata(id: 7, video: episode, season: 1),
               subtitles: [
                 Subtitle(lang: "", shift: 0, embed: false,
                          url: "https://e.x/Show.S01E\(String(format: "%02d", episode)).srt"),
                 Subtitle(lang: "", shift: 0, embed: false,
                          url: "https://e.x/Show.S01E\(String(format: "%02d", episode)).forced.srt")
               ])
    }
    let first = unnamed(1)
    let forced = try XCTUnwrap(SubtitleSelector.tracks(in: first.subtitles).first { $0.isForced })
    store.recordSubtitle(SubtitleChoiceSignature(forced),
                         in: preflight.scopes(for: first, profile: TitleTrackProfile()),
                         picked: true)
    XCTAssertEqual(manager(for: unnamed(2)).primaryTrack?.url,
                   "https://e.x/Show.S01E02.forced.srt")
  }

  /// "Off" is a choice like any other — the next episode has to honour it.
  func testARememberedOffOpensWithoutSubtitles() {
    let stub = item(subtitles: ["rus", "eng"])
    PlaybackLanguagePreferences.setSubtitleMode(.always)
    store.recordSubtitle(.off, in: preflight.scopes(for: stub, profile: TitleTrackProfile()),
                         picked: true)
    XCTAssertNil(manager(for: stub).primaryTrack)
  }

  // MARK: - The everyday case: a pick carries to the next episode

  /// Five episodes of one season watched the way they opened — LostFilm, no subtitles —
  /// then, in episode 6, the viewer switches to the original and turns English subtitles
  /// on, and the next episode starts (Up Next, *Episodes*, or on its own) without leaving
  /// the player. Episode 7 has to open the way 6 was left.
  ///
  /// It did not: a pick counted as one play, the season had "LostFilm × 6, off × 6" against
  /// "original × 1, English × 1", and the count won — subtitles off, dub back, every time.
  private let lostFilm = AudioTrackInfo(lang: "rus", typeId: 2, typeTitle: "Многоголосый",
                                        authorTitle: "LostFilm", index: 1)
  private let kuraj = AudioTrackInfo(lang: "rus", typeId: 3, typeTitle: "Двухголосый",
                                     authorTitle: "Кураж-Бамбей", index: 2)
  private let original = AudioTrackInfo(lang: "eng", typeId: 6, typeTitle: "Оригинал", index: 3)
  /// A full dub that only arrives with a later episode — the "new better dub" rule's case.
  private let studioDub = AudioTrackInfo(lang: "rus", typeId: 4, typeTitle: "Дубляж",
                                         authorTitle: "Пифагор", index: 4)

  private func episode(_ number: Int, audio: [AudioTrackInfo]? = nil) -> StubItem {
    StubItem(id: 1000 + number,
             metadata: WatchingMetadata(id: 42, video: number, season: 1),
             subtitles: subtitles(["rus", "eng"]),
             audioTracks: audio ?? [lostFilm, kuraj, original])
  }

  /// What the tick writes for an episode watched past the Continue Watching floor the way
  /// it opened: one play of its dub. Subtitles are not counted.
  private func watchedAsOpened(_ item: StubItem) {
    let player = manager(for: item)
    let scopes = preflight.scopes(for: item, profile: TitleTrackProfile())
    if let audio = player.plan.decision.audio {
      store.recordAudio(AudioTrackSignature(audio), in: scopes)
    }
  }

  /// Written as the tick would have, rather than left to the ladder. The "off" plays are
  /// what builds used to count; they are here to show they no longer vote.
  private func seasonWatchedWithLostFilmAndNoSubtitles() throws {
    for number in 1...5 {
      let scopes = preflight.scopes(for: episode(number), profile: TitleTrackProfile())
      store.recordAudio(AudioTrackSignature(lostFilm), in: scopes)
      store.recordSubtitle(.off, in: scopes)
    }
    let sixth = manager(for: episode(6))
    XCTAssertEqual(sixth.plan.decision.audio, lostFilm, "the habit this test starts from")
    XCTAssertNil(sixth.primaryTrack, "the habit this test starts from")
  }

  func testSubtitlesAndDubPickedInOneEpisodeAreWhatTheNextOneOpensWith() throws {
    try seasonWatchedWithLostFilmAndNoSubtitles()

    // Episode 6: past the floor the tick has already counted what it opened with…
    watchedAsOpened(episode(6))
    // …then the viewer picks in the system menus.
    let sixth = manager(for: episode(6))
    let english = try XCTUnwrap(sixth.subtitleTracks.first { $0.lang == "eng" })
    sixth.viewerPicked(audio: AudioTrackSignature(original))
    sixth.viewerPicked(subtitle: SubtitleChoiceSignature(english))

    let seventh = manager(for: episode(7))
    XCTAssertEqual(seventh.plan.decision.audio, original, "the dub went back to the season's habit")
    XCTAssertEqual(seventh.primaryTrack?.lang, "eng", "subtitles went off on the next episode")
  }

  /// And it keeps holding: watching on with the pick does not let the old count take over
  /// again on episode 8.
  func testThePickHoldsForTheRestOfTheSeason() throws {
    try seasonWatchedWithLostFilmAndNoSubtitles()
    let sixth = manager(for: episode(6))
    let english = try XCTUnwrap(sixth.subtitleTracks.first { $0.lang == "eng" })
    sixth.viewerPicked(audio: AudioTrackSignature(original))
    sixth.viewerPicked(subtitle: SubtitleChoiceSignature(english))

    for number in 7...9 { watchedAsOpened(episode(number)) }
    let tenth = manager(for: episode(10))
    XCTAssertEqual(tenth.plan.decision.audio, original)
    XCTAssertEqual(tenth.primaryTrack?.lang, "eng")
  }

  /// A dub the viewer chose is not a stopgap: a studio dub showing up on the next episode
  /// does not take over a pick made one episode ago, however few plays it has.
  func testAPickIsNotDisplacedByANewDubOnTheNextEpisode() throws {
    try seasonWatchedWithLostFilmAndNoSubtitles()
    manager(for: episode(6)).viewerPicked(audio: AudioTrackSignature(original))

    let seventh = manager(for: episode(7, audio: [studioDub, lostFilm, kuraj, original]))
    XCTAssertEqual(seventh.plan.decision.audio, original)
  }

  /// Turning subtitles back off is a pick too, and the newest pick is the one that holds.
  func testTurningSubtitlesBackOffIsAlsoCarried() throws {
    try seasonWatchedWithLostFilmAndNoSubtitles()
    let sixth = manager(for: episode(6))
    let english = try XCTUnwrap(sixth.subtitleTracks.first { $0.lang == "eng" })
    sixth.viewerPicked(subtitle: SubtitleChoiceSignature(english))
    manager(for: episode(7)).viewerPicked(subtitle: .off)

    XCTAssertNil(manager(for: episode(8)).primaryTrack)
  }

  // MARK: - Subtitle mode, with no pick

  func testShownWithForeignAudioFollowsTheDub() {
    XCTAssertNil(manager(for: episode(1)).primaryTrack, "Russian audio is not foreign")
    XCTAssertEqual(manager(for: episode(1, audio: [original])).primaryTrack?.lang, "eng")
  }

  func testAlwaysEnabledPutsThemOnARussianDub() {
    PlaybackLanguagePreferences.setSubtitleMode(.always)
    XCTAssertEqual(manager(for: episode(1)).primaryTrack?.lang, "eng")
  }

  func testManuallySelectedOpensBareEvenInTheOriginal() {
    PlaybackLanguagePreferences.setSubtitleMode(.manual)
    XCTAssertNil(manager(for: episode(1, audio: [original])).primaryTrack)
  }

  /// "Ukrainian first" is a list edit, not a new setting.
  func testTheFirstListedSubtitleLanguageAnEpisodeHasWins() {
    PlaybackLanguagePreferences.setSubtitleMode(.always)
    PlaybackLanguageList.set(.subtitles, ["uk", "en"])
    let item = StubItem(id: 1, metadata: WatchingMetadata(id: 42, video: 1, season: 1),
                        subtitles: subtitles(["rus", "eng", "ukr"]), audioTracks: [lostFilm])
    XCTAssertEqual(manager(for: item).primaryTrack?.lang, "ukr")
  }

  /// What `noteViewerPicks` treats as a pick (`PickWatch`).
  func testWhatCountsAsAPick() {
    typealias Pick = SubtitleChoiceSignature
    let eng = Pick(languageKey: "eng", isCC: false)
    let rus = Pick(languageKey: "rus", isCC: false)
    var watch = PickWatch<Pick>()
    watch.request(eng)
    // The Mac's blip while English was being applied (2026-11-07): not the viewer.
    XCTAssertNil(watch.observe(Pick.off))
    XCTAssertNil(watch.observe(eng), "what was asked for, now on screen: settled, not a pick")
    XCTAssertEqual(watch.observe(Pick.off), Pick.off, "after that, Off is the viewer's")
    XCTAssertNil(watch.observe(Pick.off), "the same pick seen again is written once")
    XCTAssertEqual(watch.observe(rus), rus)
    XCTAssertEqual(watch.observe(eng), eng, "back to what it opened with is a pick too")
  }

  /// A selection the system never shows as asked settles on the first tick, as the baseline.
  func testATickSettlesWhateverIsShowing() {
    typealias Pick = SubtitleChoiceSignature
    let eng = Pick(languageKey: "eng", isCC: false)
    var watch = PickWatch<Pick>()
    watch.request(eng)
    XCTAssertNil(watch.observe(Pick.off, settling: true))
    XCTAssertNil(watch.observe(Pick.off))
    XCTAssertEqual(watch.observe(eng), eng)
  }

  func testATrailerChoosesNothingAndTeachesNothing() {
    let player = manager(for: item(subtitles: ["rus"]), mode: .trailer)
    XCTAssertTrue(player.subtitleTracks.isEmpty)
    XCTAssertNil(player.primaryTrack)
  }

  // MARK: - The bridge to what the system player can select

  /// Same assertions as the package's own, run here because these are the platforms the
  /// selection actually happens on.
  func testTheDecidedTrackFindsItsRenditionOnThisPlatform() throws {
    let catalog = SubtitleSelector.tracks(in: subtitles(["rus", "eng", "ai"]))
    let renditions = [StubRendition(renditionLanguageCode: "ru"),
                      StubRendition(renditionLanguageCode: "en"),
                      StubRendition(renditionLanguageCode: "ai")]
    for (index, track) in catalog.enumerated() {
      XCTAssertEqual(SubtitleRenditions.renditionIndex(for: track, among: catalog, in: renditions),
                     index,
                     "\(track.lang) did not find its rendition")
    }
  }

  func testMachineTranslatedRussianIsItsOwnLanguageOnThisPlatform() {
    XCTAssertNotEqual(SubtitleTracks.languageKey("ai"), SubtitleTracks.languageKey("rus"))
    XCTAssertEqual(SubtitleTracks.languageKey("uzb"), "uz")
    XCTAssertEqual(SubtitleTracks.languageKey("phi"), "fil")
  }

  /// Every language id kino.pub's own reference list ships, resolved through one table.
  /// A code that normalises to nothing matches nothing, and the viewer silently loses that
  /// language — which is what `uzb` and `phi` did.
  func testEveryKinoPubSubtitleLanguageResolvesToSomething() {
    let ids = ["rus", "eng", "ukr", "fre", "ger", "spa", "ita", "por", "fin", "pol", "chi",
               "jpn", "kor", "hin", "heb", "swe", "nor", "dan", "ron", "kaz", "uzb", "phi",
               "tur", "ai"]
    var keys: Set<String> = []
    for id in ids {
      let key = SubtitleTracks.languageKey(id)
      XCTAssertFalse(key.isEmpty, "\(id) normalised to nothing")
      XCTAssertTrue(keys.insert(key).inserted, "\(id) collided with another language on \(key)")
      XCTAssertFalse(LanguageNames.name(for: id).isEmpty, "\(id) has no name to show")
    }
  }

  // MARK: - What the system player is told

  /// The panel cannot be asserted without a device, but what the player hands it can —
  /// on the platforms whose panel we are talking about: an episode carries its series'
  /// name, description and **one** genre, through the identifiers Apple documents.
  func testAnEpisodeCarriesItsSeriesIntoTheInfoPanel() async throws {
    let series = MediaItem.mock()
    var episode = Episode(id: 900, title: "Pilot", thumbnail: "", duration: 1500, tracks: 1,
                          number: 2, ac3: 0, audios: [], watched: 0,
                          watching: EpisodeWatching(status: 0, time: 0), subtitles: [],
                          files: [])
    episode.seasonNumber = 1
    let draft = PlaybackMediaContext.draft(playing: episode, title: series, isTrailer: false)
    let context = try XCTUnwrap(MediaAggregator.merge(draft))
    let items = PlayerInfo(context: context, language: .en).metadataItems()
    func value(_ identifier: AVMetadataIdentifier) async -> String? {
      try? await items.first { $0.identifier == identifier }?.load(.stringValue)
    }
    let title = await value(.commonIdentifierTitle)
    let subtitle = await value(.iTunesMetadataTrackSubTitle)
    let description = await value(.commonIdentifierDescription)
    let genre = await value(.quickTimeMetadataGenre)
    let type = await value(.commonIdentifierType)
    XCTAssertEqual(title, series.localizedTitle)
    // The player's length (`MediaSurface.playerSubtitle`): a name makes room by shortening
    // the reference (docs/product/media-text.md).
    XCTAssertEqual(subtitle, "S1 E2: Pilot")
    XCTAssertEqual(description, series.plot)
    XCTAssertEqual(genre, "Comedy")
    XCTAssertNil(type, "genres went here once, and never showed")
  }

  /// The name the title page found opens the player at once, before any request
  /// (Sasha, 2026-12-23).
  func testTheNameFromTheTitlePageOpensThePlayer() throws {
    let episode = Episode(id: 987_654_321, title: "Young Blood", thumbnail: "", duration: 1500, tracks: 1,
                          number: 2, ac3: 0, audios: [], watched: 0,
                          watching: EpisodeWatching(status: 0, time: 0), subtitles: [], files: [])
    let season = Season(id: 987_654, title: "", number: 1,
                        watching: try JSONDecoder().decode(SeasonWatching.self, from: Data(#"{"status":0}"#.utf8)),
                        episodes: [episode])
    var schedule = EpisodeSchedule(episodeNumber: 2, seasonNumber: 1, name: "Свежая кровь", runtime: 25)
    // The names are kept for the interface language the test runs in.
    if MediaLanguage.current == .en { schedule.name = "Fresh Blood" }
    let alignment = KinoEpisodeGrid.alignment(seasons: [season], official: [schedule])
    KinoEpisodeGrid.rememberNames(seasons: [season], official: [schedule], alignment: alignment)
    let draft = PlaybackMediaContext.draft(playing: episode.stamped(season: 1, mediaId: 5, seriesTitle: "Show"),
                                           title: nil, isTrailer: false)
    XCTAssertEqual(MediaAggregator.merge(draft)?.item.title, schedule.name)
  }

  /// Continue Watching names an episode from TMDB's two lists only where kino.pub's name is
  /// one of them.
  func testContinueWatchingTranslatesOnlyAMatchingName() throws {
    func episode(_ number: Int, _ title: String) -> Episode {
      Episode(id: 987_000 + number, title: title, thumbnail: "", duration: 1500, tracks: 1, number: number,
              ac3: 0, audios: [], watched: 0, watching: EpisodeWatching(status: 0, time: 0), subtitles: [], files: [])
    }
    let season = Season(id: 987, title: "", number: 1,
                        watching: try JSONDecoder().decode(SeasonWatching.self, from: Data(#"{"status":0}"#.utf8)),
                        episodes: [episode(1, "Young Blood"), episode(2, "Another Show's Name"), episode(3, "Пилот"),
                                   episode(4, "You've Gotta Give a Little to Get a Little")])
    let rows = [EpisodeSchedule(episodeNumber: 1, seasonNumber: 1, name: "Свежая кровь"),
                EpisodeSchedule(episodeNumber: 2, seasonNumber: 1, name: "Вторая"),
                EpisodeSchedule(episodeNumber: 1, seasonNumber: 1, name: "Young Blood!"),
                EpisodeSchedule(episodeNumber: 2, seasonNumber: 1, name: "Second"),
                EpisodeSchedule(episodeNumber: 4, seasonNumber: 1, name: "Чтобы что-то получить, нужно немного отдать"),
                EpisodeSchedule(episodeNumber: 4, seasonNumber: 1, name: "You Gotta Give a Little to Get a Little")]
    let names = EpisodeNames()
    names.remember(KinoEpisodeGrid.translatedNames(season: season, rows: rows, language: .ru), language: .ru)
    XCTAssertEqual(names.name(for: 987_001, language: .ru), "Свежая кровь")
    XCTAssertNil(names.name(for: 987_002, language: .ru))
    XCTAssertNil(names.name(for: 987_003, language: .ru))
    XCTAssertEqual(names.name(for: 987_004, language: .ru), "Чтобы что-то получить, нужно немного отдать")
  }

  /// A downloaded episode names itself in the player as the same episode does online —
  /// «2 сезон, 6 серия: Name», not the bare reference (Sasha 2026-12-15, «Загружено»).
  func testADownloadedEpisodeCarriesItsNameIntoThePlayer() async throws {
    let meta = DownloadMeta(id: 7, files: [], originalTitle: "Young and Bold", localizedTitle: "Король гольфа",
                            imageUrl: "", metadata: WatchingMetadata(id: 7, video: 6, season: 2),
                            episode: "S2E6")
      .described(posterUrl: nil, stillUrl: nil, episodeTitle: "Юнг и дерзкие",
                 durationSeconds: 2_400, year: nil)
    let draft = PlaybackMediaContext.draft(playing: meta, title: nil, isTrailer: false)
    let context = try XCTUnwrap(MediaAggregator.merge(draft))
    let items = PlayerInfo(context: context, language: .ru).metadataItems()
    let title = try? await items.first { $0.identifier == .commonIdentifierTitle }?.load(.stringValue)
    let subtitle = try? await items.first { $0.identifier == .iTunesMetadataTrackSubTitle }?.load(.stringValue)
    XCTAssertEqual(title, "Король гольфа")
    XCTAssertEqual(subtitle, EpisodeText(season: 2, number: 6, name: "Юнг и дерзкие")
      .text(for: .playerSubtitle, language: .ru))
    XCTAssertTrue(subtitle?.hasSuffix("Юнг и дерзкие") == true)
  }

  /// A download's "S4E4" marker is the only numbering it keeps.
  func testADownloadMarkerReadsAsSeasonAndEpisode() {
    let numbers = PlaybackMediaContext.episodeNumbers("S4E12")
    XCTAssertEqual(numbers?.season, 4)
    XCTAssertEqual(numbers?.episode, 12)
    XCTAssertNil(PlaybackMediaContext.episodeNumbers("Film"))
  }

  private struct StubRendition: SubtitleRendition, Equatable {
    var renditionLanguageCode: String
    var isForcedRendition: Bool = false
    var isCaptioningRendition: Bool = false
  }
}

/// The master-playlist rewrite — what the system pickers (Audio / Subtitles) actually
/// list. Lives in this file because the test target's membership is spelled out file
/// by file in the project, and these cases belong to the same "what the player is
/// told" story as the selection tests above.
final class HLSAudioLabelerTests: XCTestCase {

  private let base = URL(string: "https://cdn.example.com/hls/master.m3u8")!

  /// Item 126352's shape: four real tracks repeated under three per-quality groups, and
  /// its four subtitle renditions — two Russian, one Russian forced, one English.
  private func master(audioGroups: [String] = ["audio1080", "audio720", "audio480"],
                      subtitleGroups: [String] = ["sub"],
                      names: [(name: String, lang: String)] = [("01. Многоголосый. Rezka (RUS)", "rus"),
                                                               ("02. Многоголосый. Rezka 18+ (RUS)", "rus"),
                                                               ("03. Двухголосый. AlphaProject (RUS)", "rus"),
                                                               ("04. Оригинал (ENG)", "eng")]) -> String {
    let subs: [(name: String, lang: String, forced: Bool)] = [("RUS #01", "rus", false),
                                                              ("RUS #02", "rus", false),
                                                              ("RUS #03 Forced", "rus", true),
                                                              ("ENG #04", "eng", false)]
    var lines = ["#EXTM3U", "#EXT-X-VERSION:4"]
    for (groupIndex, group) in subtitleGroups.enumerated() {
      for sub in subs {
        var line = "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"\(group)\",NAME=\"\(sub.name)\",LANGUAGE=\"\(sub.lang)\""
        if sub.forced { line += ",FORCED=YES" }
        line += ",URI=\"sub/\(sub.name)-\(groupIndex).m3u8\""
        lines.append(line)
      }
    }
    for (groupIndex, group) in audioGroups.enumerated() {
      for (nameIndex, rendition) in names.enumerated() {
        lines.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"\(group)\",NAME=\"\(rendition.name)\",LANGUAGE=\"\(rendition.lang)\",DEFAULT=\(nameIndex == 0 ? "YES" : "NO"),AUTOSELECT=YES,URI=\"a\(nameIndex)-\(groupIndex)/index.m3u8\"")
      }
    }
    for (groupIndex, group) in audioGroups.enumerated() {
      // As on the CDN, each variant stream points at its own quality's subtitle group.
      let subs = subtitleGroups[min(groupIndex, subtitleGroups.count - 1)]
      lines.append("#EXT-X-STREAM-INF:BANDWIDTH=1000,AUDIO=\"\(group)\",SUBTITLES=\"\(subs)\"")
      lines.append("vod/\(group).m3u8")
    }
    return lines.joined(separator: "\n")
  }

  /// The API's type ids, as item 126352 carries them — 6 is "Оригинал", not an index
  /// into the three named ones (an offset subscript there crashed the whole suite).
  private static let typeTitles = [1: "VO", 2: "Многоголосый", 3: "Двухголосый", 6: "Оригинал"]

  private func track(lang: String, typeId: Int, author: String? = nil, index: Int) -> AudioTrackInfo {
    AudioTrackInfo(lang: lang,
                   typeId: typeId,
                   typeTitle: Self.typeTitles[typeId],
                   typeShortTitle: nil,
                   authorTitle: author,
                   channels: 2,
                   codec: "aac",
                   index: index,
                   isAudioDescription: false)
  }

  private var apiTracks: [AudioTrackInfo] {
    [track(lang: "rus", typeId: 2, author: "Rezka", index: 1),
     track(lang: "rus", typeId: 2, author: "Rezka 18+", index: 2),
     track(lang: "rus", typeId: 3, author: "AlphaProject", index: 3),
     track(lang: "eng", typeId: 6, index: 4)]
  }

  private func audioLines(in playlist: String) -> [String] {
    playlist.split(separator: "\n", omittingEmptySubsequences: false)
      .map(String.init)
      .filter { $0.contains("#EXT-X-MEDIA:") && $0.contains("TYPE=AUDIO") }
  }

  private func attribute(_ key: String, in line: String) -> String? {
    guard let range = line.range(of: "\(key)=\"[^\"]*\"", options: .regularExpression) else { return nil }
    return String(line[range]).split(separator: "\"").dropFirst().first.map(String.init)
  }

  // MARK: - Audio names only (`FeatureFlags.namesStreamAudioTracks`)

  /// Every copy of a dub gets the same label (so AVFoundation still merges the per-quality
  /// copies), nothing else moves, and no rendition stays DEFAULT — AVKit would name that
  /// one by its language alone.
  func testRenamingAudioChangesOnlyNamesAndDefault() throws {
    let original = master()
    let renamed = try XCTUnwrap(HLSAudioLabeler.renamingAudio(original, tracks: apiTracks))
    let labels = AudioTracks.menuLabels(apiTracks)
    let audio = audioLines(in: renamed)
    XCTAssertEqual(audio.count, 12, "groups are not collapsed")
    XCTAssertEqual(audio.map { attribute("NAME", in: $0) }, Array((labels + labels + labels).map(Optional.some)))
    XCTAssertFalse(renamed.contains("DEFAULT=YES"))
    let untouched = { (text: String) in
      text.split(separator: "\n").filter { !$0.contains("TYPE=AUDIO") }
    }
    XCTAssertEqual(untouched(renamed), untouched(original))
  }

  /// Subtitles: language-first names, nothing else on the lines or around them moves.
  func testRenamingSubtitlesNamesEveryRenditionByLanguage() throws {
    let original = master()
    let renamed = try XCTUnwrap(HLSAudioLabeler.renamingSubtitles(original))
    let subs = renamed.split(separator: "\n").map(String.init).filter { $0.contains("TYPE=SUBTITLES") }
    XCTAssertEqual(subs.count, 4)
    XCTAssertFalse(subs.contains { (attribute("NAME", in: $0) ?? "").contains("#") })
    let untouched = { (text: String) in text.split(separator: "\n").filter { !$0.contains("TYPE=SUBTITLES") } }
    XCTAssertEqual(untouched(renamed), untouched(original))
  }

  /// What the system menu really shows, on whatever OS runs the tests (run on tvOS 26.5,
  /// macOS 27): the rewritten master served through a resource loader, and every option in
  /// the runner's own language named exactly as we wrote it — AVKit's rule
  /// (piratic-watch docs/player-app/providers/kinopub/hls.md). `-testLanguage ru` checks the Russian rows.
  func testTheSystemMenuShowsOurNamesInTheUILanguage() async throws {
    let names = try XCTUnwrap(HLSAudioLabeler.renamingAudio(master(), tracks: apiTracks))
    let rewritten = HLSAudioLabeler.absolutized(HLSAudioLabeler.renamingSubtitles(names) ?? names, baseURL: base)
    let loader = StaticMasterLoader(master: rewritten)
    let asset = AVURLAsset(url: URL(string: "piratic-test://cdn.example.com/master.m3u8")!)
    asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "test.master"))
    let ui = Locale.current.language.languageCode?.identifier ?? "en"
    var checked = 0
    for characteristic in [AVMediaCharacteristic.audible, .legible] {
      let loaded = try await asset.loadMediaSelectionGroup(for: characteristic)
      let group = try XCTUnwrap(loaded)
      for option in group.options where option.locale?.language.languageCode?.identifier == ui {
        let item = option.commonMetadata.first { $0.commonKey == .commonKeyTitle }
        guard let name = try await item?.load(.stringValue) else { continue }
        let shown = option.displayName(with: .current)
        if option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) {
          // The system's own « — обязательные субтитры» follows our name.
          XCTAssertTrue(shown.hasPrefix(name), "\(shown) vs \(name)")
        } else {
          XCTAssertEqual(shown, name, "\(characteristic.rawValue)")
        }
        checked += 1
      }
    }
    print("menu names checked in \(ui): \(checked)")
    _ = loader
  }

  /// Dexter: Resurrection S2E8 (2026-12-21): kino.pub re-uploaded the audio, a links
  /// refresh brought the new master, and the rows were still the old upload's — the
  /// English «04.» renamed «Russian ∙ 18+». A number naming a row in another language
  /// means the rows are stale: the names, and the rows the player pairs by, come from the
  /// master's own `NN. Kind. Studio (LANG)`.
  func testStaleRowsGiveWayToTheMastersOwnNames() throws {
    let stale = [track(lang: "rus", typeId: 2, author: "Rezka", index: 1),
                 track(lang: "rus", typeId: 2, author: "18+", index: 2),
                 track(lang: "rus", typeId: 2, author: "Old", index: 3),
                 track(lang: "rus", typeId: 2, author: "Older", index: 4)]
    let result = try XCTUnwrap(HLSAudioLabeler.renamingAudioRows(master(), tracks: stale))
    XCTAssertEqual(result.rows.count, 4, "one row per dub, not per quality copy")
    XCTAssertEqual(result.rows.map(\.lang), ["rus", "rus", "rus", "eng"])
    XCTAssertEqual(result.rows.map(\.authorTitle), ["Rezka", "Rezka 18+", "AlphaProject", nil])
    let names = audioLines(in: result.playlist).compactMap { attribute("NAME", in: $0) }
    let labels = AudioTracks.menuLabels(result.rows)
    XCTAssertEqual(names, labels + labels + labels)
    XCTAssertFalse(labels[3].contains("Rezka"))

    let surround = master().replacingOccurrences(of: "NAME=\"04. Оригинал (ENG)\",", with: "NAME=\"04. Оригинал (ENG)\",CHANNELS=\"6\",")
    let withChannels = try XCTUnwrap(HLSAudioLabeler.renamingAudioRows(surround, tracks: stale))
    XCTAssertEqual(withChannels.rows[3].channels, 6, "«5.1» kept from CHANNELS")
  }

  func testCurrentRowsStillName() throws {
    let result = try XCTUnwrap(HLSAudioLabeler.renamingAudioRows(master(), tracks: apiTracks))
    XCTAssertEqual(result.rows, apiTracks)
  }

  /// Every NAME gets its label in English and Russian for the localized rendition names
  /// dictionary, and AVFoundation then names a Russian dub with its studio on an English
  /// system too (draft-pantos-hls-rfc8216bis Appendix E; three bare «Russian» rows on
  /// Sasha's iPad, 2026-12-21).
  func testLocalizedRenditionNamesShowStudiosInEveryLanguage() async throws {
    let result = try XCTUnwrap(HLSAudioLabeler.renamingAudioRows(master(), tracks: apiTracks))
    let labels = AudioTracks.menuLabels(apiTracks)
    XCTAssertEqual(Set(result.localizedNames.keys), Set(labels))
    XCTAssertEqual(result.localizedNames[labels[0]]?["en"], AudioTracks.menuLabels(apiTracks, inLanguage: "en")[0])

    let names = HLSRenditionNames(names: result.localizedNames)
    let loader = StaticMasterLoader(master: HLSAudioLabeler.absolutized(names.augment(result.playlist), baseURL: base),
                                    extra: [HLSRenditionNames.host: names.json])
    let asset = AVURLAsset(url: URL(string: "piratic-test://cdn.example.com/master.m3u8")!)
    asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "test.names"))
    let audible = try await asset.loadMediaSelectionGroup(for: .audible)
    let group = try XCTUnwrap(audible)
    let english = AudioTracks.menuLabels(apiTracks, inLanguage: "en")
    let shown = Set(group.options.map { $0.displayName(with: Locale(identifier: "en_US")) })
    XCTAssertTrue(shown.contains(english[0]), "\(shown)")
    XCTAssertTrue(shown.contains(english[1]), "\(shown)")
    await RenditionNames.load(group)
    XCTAssertEqual(Set(group.options.compactMap { RenditionNames.name(of: $0) }), Set(labels),
                   "the NAME, not a translation, is what pairing reads")
    _ = loader
  }

  /// A rendition no API row pairs with: the master stays the CDN's, not half-renamed.
  func testRenamingAudioIsAllOrNothing() {
    XCTAssertNil(HLSAudioLabeler.renamingAudio(master(), tracks: Array(apiTracks.prefix(3))))
    XCTAssertNil(HLSAudioLabeler.renamingAudio(master(), tracks: []))
  }

  // MARK: - The per-quality collapse

  /// The bug behind "восемь русских озвучек": every track listed once per video
  /// quality, all rows identical. Four real tracks stay four rows.
  func testPerQualityCopiesCollapseIntoOneAudioGroup() {
    let rewritten = HLSAudioLabeler.rewrite(master(), baseURL: base, tracks: apiTracks)
    let audio = audioLines(in: rewritten)
    XCTAssertEqual(audio.count, 4)
    XCTAssertEqual(Set(audio.map { attribute("GROUP-ID", in: $0) }), ["audio1080"])

    let streamAudioGroups = rewritten.split(separator: "\n")
      .filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }
      .map { attribute("AUDIO", in: String($0)) }
    XCTAssertEqual(streamAudioGroups, ["audio1080", "audio1080", "audio1080"])

    XCTAssertTrue(rewritten.contains("GROUP-ID=\"sub\""), "a single subtitle group keeps its id")
  }

  // MARK: - Subtitle labels

  private func subtitleLines(in playlist: String) -> [String] {
    playlist.split(separator: "\n", omittingEmptySubsequences: false)
      .map(String.init)
      .filter { $0.contains("#EXT-X-MEDIA:") && $0.contains("TYPE=SUBTITLES") }
  }

  /// The bug behind "ENG #04 - English, Russian, Russian, Russian Forced" in the system
  /// menu: the CDN's language-prefixed names confuse AVKit's display-name derivation into
  /// stripping some rows and keeping others. Every rendition gets the clean language
  /// label, duplicates numbered, the forced kind spelled out.
  func testSubtitleNamesBecomeCleanLanguageLabels() {
    let rewritten = HLSAudioLabeler.rewrite(master(), baseURL: base, tracks: apiTracks)
    let subs = subtitleLines(in: rewritten)
    XCTAssertEqual(subs.count, 4)
    let rus = LanguageNames.name(for: "rus")
    let eng = LanguageNames.name(for: "eng")
    XCTAssertEqual(subs.map { attribute("NAME", in: $0) },
                   [rus, "\(rus) ∙ 2", "\(rus) (\("Forced".localized))", eng])
    XCTAssertTrue(subs[2].contains("FORCED=YES"), "the forced kind survives the rename")
  }

  /// Subtitles repeated under per-quality groups collapse exactly like audio does.
  func testPerQualitySubtitleCopiesCollapseIntoOneGroup() {
    let rewritten = HLSAudioLabeler.rewrite(master(subtitleGroups: ["sub1080", "sub720"]),
                                            baseURL: base, tracks: apiTracks)
    let subs = subtitleLines(in: rewritten)
    XCTAssertEqual(subs.count, 4)
    XCTAssertEqual(Set(subs.map { attribute("GROUP-ID", in: $0) }), ["sub1080"])
    let streamSubGroups = rewritten.split(separator: "\n")
      .filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }
      .map { attribute("SUBTITLES", in: String($0)) }
    XCTAssertEqual(streamSubGroups, ["sub1080", "sub1080", "sub1080"])
  }

  /// "01. …" in the CDN name is the API index — Rezka 18+ has to land on row 2 even
  /// when the API lists its tracks in another order.
  func testLabelsMatchTracksByTheLeadingNumber() {
    let rewritten = HLSAudioLabeler.rewrite(master(), baseURL: base, tracks: apiTracks.reversed())
    let names = audioLines(in: rewritten).map { attribute("NAME", in: $0) }
    XCTAssertEqual(names, [AudioTracks.baseLabel(track(lang: "rus", typeId: 2, author: "Rezka", index: 1)),
                           AudioTracks.baseLabel(track(lang: "rus", typeId: 2, author: "Rezka 18+", index: 2)),
                           AudioTracks.baseLabel(track(lang: "rus", typeId: 3, author: "AlphaProject", index: 3)),
                           AudioTracks.baseLabel(track(lang: "eng", typeId: 6, index: 4))])
  }

  /// Masters without numbered names still match by language, in master order.
  func testLanguageOrderIsTheFallbackWhenNamesHaveNoNumber() {
    let flat = master(audioGroups: ["audio"],
                      names: [("Russian", "rus"), ("Russian", "rus"), ("English", "eng")])
    let tracks = [track(lang: "rus", typeId: 1, author: "Red Head Sound", index: 1),
                  track(lang: "rus", typeId: 2, author: "LostFilm", index: 2),
                  track(lang: "eng", typeId: 6, index: 3)]
    let names = audioLines(in: HLSAudioLabeler.rewrite(flat, baseURL: base, tracks: tracks))
      .map { attribute("NAME", in: $0) }
    XCTAssertEqual(names, [AudioTracks.baseLabel(tracks[0]),
                           AudioTracks.baseLabel(tracks[1]),
                           AudioTracks.baseLabel(tracks[2])])
  }

  /// A rendition the API doesn't know keeps its CDN name — it says more than "Russian".
  func testUnmatchedSurvivorKeepsItsCDNName() {
    let rewritten = HLSAudioLabeler.rewrite(master(), baseURL: base,
                                            tracks: apiTracks.filter { $0.index != 3 })
    let names = audioLines(in: rewritten).map { attribute("NAME", in: $0) }
    XCTAssertEqual(names[2], "03. Двухголосый. AlphaProject (RUS)")
  }

  func testDuplicateLabelsAreUniqued() {
    let flat = master(audioGroups: ["audio"],
                      names: [("Russian", "rus"), ("Russian", "rus")])
    let colliding = [track(lang: "rus", typeId: 2, author: "NewStudio", index: 1),
                     track(lang: "rus", typeId: 2, author: "NewStudio", index: 2)]
    let names = audioLines(in: HLSAudioLabeler.rewrite(flat, baseURL: base, tracks: colliding))
      .map { attribute("NAME", in: $0) }
    XCTAssertEqual(names[0], AudioTracks.baseLabel(colliding[0]))
    XCTAssertEqual(names[1], "\(AudioTracks.baseLabel(colliding[0])) ∙ 2")
  }

  // MARK: - DEFAULT

  /// The signed default comes from the sort ladder: with English preferred, the
  /// original is the one AVFoundation opens with.
  func testDefaultMovesToTheBestTrack() {
    let rewritten = HLSAudioLabeler.rewrite(master(), baseURL: base, tracks: apiTracks,
                                            preferredLanguages: ["en-US"])
    let audio = audioLines(in: rewritten)
    XCTAssertEqual(audio.map { $0.contains("DEFAULT=YES") }, [false, false, false, true])
  }

  /// With no API tracks the collapse still happens, and the CDN's own DEFAULT pick
  /// survives untouched.
  func testWithoutAPITracksTheCDNDefaultSurvives() {
    let rewritten = HLSAudioLabeler.rewrite(master(), baseURL: base, tracks: [])
    let audio = audioLines(in: rewritten)
    XCTAssertEqual(audio.count, 4)
    XCTAssertEqual(audio.map { $0.contains("DEFAULT=YES") }, [true, false, false, false])
    XCTAssertEqual(audio.map { attribute("NAME", in: $0) }[0], "01. Многоголосый. Rezka (RUS)")
  }
}

#if os(iOS)
import ObjectiveC
import UIKit

/// The player-menu keyboard suppression (`MenuTypeSelectSuppression`, installed by the
/// host app at launch) must reach the private `_UITypeSelectKeyInput` alone. It once
/// replaced `UIResponder.becomeFirstResponder` itself, and no text field on iPhone or
/// iPad could take a tap (2026-11-22).
@MainActor
final class MenuTypeSelectSuppressionTests: XCTestCase {

  func testOnlyThePrivateKeyInputIsSwizzled() throws {
    MenuTypeSelectSuppression.install()
    guard let keyInput = objc_getClass("_UITypeSelectKeyInput") as? AnyClass else {
      throw XCTSkip("no _UITypeSelectKeyInput on this SDK")
    }
    let selector = #selector(UIResponder.becomeFirstResponder)
    let responder = class_getMethodImplementation(UIResponder.self, selector)
    XCTAssertNotEqual(class_getMethodImplementation(keyInput, selector), responder,
                      "the key input keeps UIResponder's method: the swizzle did not land on it")
  }

  func testATextFieldBecomesFirstResponder() throws {
    MenuTypeSelectSuppression.install()
    guard let scene = UIApplication.shared.connectedScenes
      .compactMap({ $0 as? UIWindowScene }).first else {
      throw XCTSkip("no window scene in the host app")
    }
    let window = UIWindow(windowScene: scene)
    window.frame = scene.coordinateSpace.bounds
    window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    let field = UITextField(frame: CGRect(x: 20, y: 100, width: 200, height: 44))
    window.rootViewController?.view.addSubview(field)
    XCTAssertTrue(field.becomeFirstResponder())
    field.resignFirstResponder()
  }
}
#endif

/// A concert's songs reach the stream as Apple's JSON chapters (`HLSChapters`): the master
/// gets one session-data line on the loader's scheme, and the JSON keeps Apple's key names.
final class HLSChaptersTests: XCTestCase {

  private let songs = [
    HLSChapters.Chapter(title: "Overture", start: 0, image: URL(string: "https://cdn/thumb/a/bb/h/5000/480.jpg")),
    HLSChapters.Chapter(title: "Second Song", start: 226.5, image: nil),
  ]

  func testOneSongIsNoChapters() {
    XCTAssertNil(HLSChapters(chapters: Array(songs.prefix(1))))
  }

  func testMasterGetsTheSessionDataLineAfterTheHeader() throws {
    let chapters = try XCTUnwrap(HLSChapters(chapters: songs))
    let master = "#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhttps://cdn/1080.m3u8\n"
    let lines = chapters.augment(master).components(separatedBy: "\n")
    XCTAssertEqual(lines[0], "#EXTM3U")
    XCTAssertEqual(lines[1], "#EXT-X-SESSION-DATA:DATA-ID=\"com.apple.hls.chapters\",URI=\"\(chapters.url.absoluteString)\"")
    XCTAssertEqual(chapters.url.scheme, HLSMasterResourceLoader.scheme)
    XCTAssertTrue(chapters.handles(chapters.url))
    XCTAssertFalse(chapters.handles(URL(string: "\(HLSMasterResourceLoader.scheme)://chapters/other.json")!))
    // A master with chapters of its own keeps them.
    let own = "#EXTM3U\n#EXT-X-SESSION-DATA:DATA-ID=\"com.apple.hls.chapters\",URI=\"c.json\"\n"
    XCTAssertEqual(chapters.augment(own), own)
  }

  func testJSONUsesApplesKeys() throws {
    let chapters = try XCTUnwrap(HLSChapters(chapters: songs))
    let list = try XCTUnwrap(JSONSerialization.jsonObject(with: chapters.json) as? [[String: Any]])
    XCTAssertEqual(list.count, 2)
    XCTAssertEqual(list[1]["start-time"] as? Double, 226.5)
    XCTAssertEqual(list[0]["chapter"] as? Int, 1)
    let titles = try XCTUnwrap(list[0]["titles"] as? [[String: String]])
    XCTAssertEqual(titles.first, ["language": "und", "title": "Overture"])
    let image = try XCTUnwrap((list[0]["images"] as? [[String: Any]])?.first)
    XCTAssertEqual(image["image-category"] as? String, "chapter")
    XCTAssertEqual(image["pixel-width"] as? Int, HLSChapters.imageWidth)
    XCTAssertEqual(image["url"] as? String, "https://cdn/thumb/a/bb/h/5000/480.jpg")
    XCTAssertNil(list[1]["images"])
  }
}

@MainActor
final class ExternalVideoFallbackTests: XCTestCase {
  func testOnlyFormatFailuresSuggestAnotherPlayer() async {
    XCTAssertTrue(PlayerManager.incompatibleStream(NSError(domain: AVFoundationErrorDomain, code: -11848)))
    XCTAssertFalse(PlayerManager.incompatibleStream(NSError(domain: NSURLErrorDomain, code: -11848)))
    XCTAssertFalse(PlayerManager.incompatibleStream(URLError(.timedOut) as NSError))
    XCTAssertFalse(PlayerManager.incompatibleStream(nil))
  }

  func testRecentPlaybackIsPerEpisodeAndExpires() async {
    let history = LampacPlaybackHistory()
    let now = Date()
    let key = "lampac-one-1-2-3"
    history.record(.incompatible, key: key, now: now)
    XCTAssertEqual(history.result(key, now: now), .incompatible)
    XCTAssertEqual(history.result("lampac-one-1-2-4", now: now), .unknown)
    history.record(.played, key: key, now: now)
    XCTAssertEqual(history.result(key, now: now), .played)
    XCTAssertEqual(history.result(key, now: now.addingTimeInterval(StreamHostHealth.memory)), .unknown)
  }

  func testFailedStartupResolvesNextVideoOnlyOnce() async throws {
    // Missing files exercise AVPlayer's failure callback without a network dependency.
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let next = ExternalVideo(titleID: 1, titleName: "Film", name: nil,
                             streamURL: directory.appendingPathComponent("next.mp4"),
                             userAgent: nil, sourceKey: "lampac-next", isHLS: false)
    var requests = 0
    let first = ExternalVideo(titleID: 1, titleName: "Film", name: nil,
                              streamURL: directory.appendingPathComponent("first.mp4"),
                              userAgent: nil, sourceKey: "lampac-first", isHLS: false,
                              fallback: .init { report in
                                report("Next")
                                requests += 1
                                return next
                              })
    let manager = PlayerManager(playItem: first, watchMode: .trailer,
                                downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>(fileSaver: FileSaver()),
                                actionsService: UserActionsServiceMock(), contentService: VideoContentServiceMock())
    defer { manager.tearDownForReplacement() }
    var messages: [String] = []
    let observer = manager.$sourceStatus.sink { if let message = $0 { messages.append(message) } }
    defer { observer.cancel() }
    XCTAssertEqual(requests, 0)
    await manager.preparePlayback()
    for _ in 0..<100 {
      if case .failed = manager.playbackState { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertEqual(requests, 1)
    XCTAssertTrue(messages.contains { $0.contains("Next") })
    XCTAssertNil(manager.sourceStatus)
    XCTAssertNil(manager.externalOption)
    XCTAssertEqual(manager.playItem as? ExternalVideo, next)
    guard case .failed = manager.playbackState else { return XCTFail("Exhausted sources must end startup") }
  }
  /// Another source's episode plays like kino.pub's own: subtitles, skip times and its
  /// kino.pub place survive a switch to the next source (Sasha, 2026-12-13).
  func testAnotherSourcesEpisodeStaysTheTitleAcrossFallback() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let mark = WatchingMetadata(id: 7, video: 2, season: 1)
    let next = ExternalVideo(titleID: 7, titleName: "Show", name: nil,
                             streamURL: directory.appendingPathComponent("next.mp4"),
                             userAgent: nil, sourceKey: "lampac-next", isHLS: false)
    let first = ExternalVideo(titleID: 7, titleName: "Show", name: nil,
                              streamURL: directory.appendingPathComponent("first.mp4"),
                              userAgent: nil, sourceKey: "lampac-first", isHLS: false,
                              fallback: .init { _ in next },
                              content: .title(season: 1, episode: 3), kinoPubMark: mark)
    XCTAssertEqual(first.metadata, mark)
    XCTAssertEqual(first.officialEpisode?.episode, 3)
    let manager = PlayerManager(playItem: first, watchMode: .trailer,
                                downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>(fileSaver: FileSaver()),
                                actionsService: UserActionsServiceMock(), contentService: VideoContentServiceMock())
    defer { manager.tearDownForReplacement() }
    XCTAssertTrue(manager.playsTitle)
    await manager.preparePlayback()
    for _ in 0..<100 {
      if (manager.playItem as? ExternalVideo)?.sourceKey == "lampac-next" { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    let playing = try XCTUnwrap(manager.playItem as? ExternalVideo)
    XCTAssertEqual(playing.sourceKey, "lampac-next")
    XCTAssertEqual(playing.content, .title(season: 1, episode: 3))
    XCTAssertEqual(playing.metadata, mark)
    XCTAssertTrue(manager.playsTitle)
  }

  /// A film or episode kino.pub doesn't carry keeps this device's place, forgotten once
  /// watched (Sasha, 2026-12-13).
  func testExternalTitleKeepsALocalPlace() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "ExternalTitleProgressTests"))
    defaults.removePersistentDomain(forName: "ExternalTitleProgressTests")
    let video = ExternalVideo(titleID: 9, titleName: "Show", name: nil, streamURL: URL(fileURLWithPath: "/tmp/e.mp4"),
                              userAgent: nil, sourceKey: "soap4me-1", isHLS: false, content: .title(season: 2, episode: 4))
    let other = ExternalVideo(titleID: 9, titleName: "Show", name: nil, streamURL: URL(fileURLWithPath: "/tmp/f.mp4"),
                              userAgent: nil, sourceKey: "filmix-1", isHLS: false, content: .title(season: 2, episode: 5))
    XCTAssertNil(ExternalTitleProgress.position(of: video, defaults: defaults))
    ExternalTitleProgress.record(video, position: 600, duration: 2400, defaults: defaults)
    XCTAssertEqual(ExternalTitleProgress.position(of: video, defaults: defaults), 600)
    let place = try XCTUnwrap(ExternalTitleProgress.places(titleID: 9, defaults: defaults).first)
    XCTAssertEqual([place.season, place.episode], [2, 4])
    XCTAssertEqual(place.watch.position, 600)
    XCTAssertTrue(ExternalTitleProgress.places(titleID: 90, defaults: defaults).isEmpty)
    XCTAssertNil(ExternalTitleProgress.position(of: other, defaults: defaults))
    ExternalTitleProgress.record(video, position: 2300, duration: 2400, defaults: defaults)
    XCTAssertNil(ExternalTitleProgress.position(of: video, defaults: defaults), "Nearly watched starts over")
    ExternalTitleProgress.record(video, position: 700, duration: 2400, defaults: defaults)
    XCTAssertEqual(ExternalTitleProgress.last(titleID: video.titleID, defaults: defaults),
                   .init(season: 2, episode: 4, isFinished: false))
    ExternalTitleProgress.finish(video, defaults: defaults)
    XCTAssertNil(ExternalTitleProgress.position(of: video, defaults: defaults))
    XCTAssertEqual(ExternalTitleProgress.last(titleID: video.titleID, defaults: defaults),
                   .init(season: 2, episode: 4, isFinished: true))
    XCTAssertNil(ExternalTitleProgress.last(titleID: 1, defaults: defaults))
  }

  /// soap4.me's SRT beside a remote MP4 becomes a subtitle option of the composition.
  /// Needs the network (a public 10 s sample); skipped without it.
  func testSidecarSRTBecomesALegibleOption() async throws {
    let srt = FileManager.default.temporaryDirectory.appendingPathComponent("sidecar-\(UUID().uuidString).srt")
    try "1\n00:00:01,000 --> 00:00:03,000\nFirst <i>line</i>\n\n2\n00:00:04,000 --> 00:00:06,000\nВторая\n"
      .write(to: srt, atomically: true, encoding: .utf8)
    let remote = AVURLAsset(url: try XCTUnwrap(URL(string:
      "https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/Big_Buck_Bunny_720_10s_1MB.mp4")))
    guard (try? await remote.load(.duration)) != nil else { throw XCTSkip("sample video unreachable") }
    let joined = await SidecarSubtitleComposition.asset(
      remote: remote, subtitles: [Subtitle(lang: "eng", shift: 0, embed: false, url: srt.absoluteString)])
    let asset = try XCTUnwrap(joined)
    let loaded = try await asset.loadMediaSelectionGroup(for: .legible)
    let group = try XCTUnwrap(loaded)
    XCTAssertTrue(group.options.contains { $0.extendedLanguageTag == "en" }, "\(group.options.map(\.displayName))")
  }

  func testAFilmsWorthOfLinesIsJoinedInTime() async throws {
    let remote = AVURLAsset(url: try XCTUnwrap(URL(string:
      "https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/Big_Buck_Bunny_720_10s_1MB.mp4")))
    guard (try? await remote.load(.duration)) != nil else { throw XCTSkip("sample video unreachable") }
    // 1 900 lines, 5 ms each: what a film's file holds, inside the sample's ten seconds.
    let lines = (0..<1900).map { (index: Int) -> String in
      let start = index * 5, end = start + 4
      return String(format: "%d\n00:00:%02d,%03d --> 00:00:%02d,%03d\nLine %d\n", index + 1,
                    start / 1000, start % 1000, end / 1000, end % 1000, index)
    }.joined(separator: "\n")
    // Feeding the lines slowly is slow every time; a busy CI Mac is slow for a while.
    // So one joining in time out of five is enough. In time is 3 s, or 12 s while the Mac
    // needs over a second for a file of one line: GitHub's Intel Macs do, and there the
    // film's file took more than the player's own four seconds (2026-12-24).
    var attempts: [String] = []
    for attempt in 1...5 {
      let (_, one) = try await join("1\n00:00:01,000 --> 00:00:02,000\nLine\n", to: remote, within: .seconds(12))
      let limit: Swift.Duration = one < .seconds(1) ? .seconds(3) : .seconds(12)
      let (joined, took) = try await join(lines, to: remote, within: limit)
      if joined, took < limit { return }
      attempts.append("\(attempt): \(joined ? "joined" : "not joined"), \(took) of \(limit), one line \(one)")
      try await Task.sleep(for: .seconds(2))
    }
    XCTFail("Not joined in time once: \(attempts.joined(separator: "; "))")
  }

  private func join(_ srt: String, to remote: AVURLAsset,
                    within deadline: Swift.Duration) async throws -> (joined: Bool, took: Swift.Duration) {
    // A new address every time: a file written once is taken from Caches.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("film-\(UUID().uuidString).srt")
    try srt.write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: file) }
    let started = ContinuousClock.now
    let asset = await SidecarSubtitleComposition.asset(
      remote: remote, subtitles: [Subtitle(lang: "eng", shift: 0, embed: false, url: file.absoluteString)],
      deadline: deadline)
    return (asset != nil, started.duration(to: .now))
  }

  func testLinesPastTheEndAreAnotherCuts() {
    let cues = SubtitleCueParser.parse("1\n01:00:00,000 --> 01:00:02,000\nLate\n", shiftMilliseconds: 0)
    XCTAssertTrue(SidecarSubtitleComposition.fits(cues, duration: 3600))
    XCTAssertFalse(SidecarSubtitleComposition.fits(cues, duration: 3000))
  }

  // MARK: Other sources' subtitles (`SubtitlePool`)

  private func pooled(_ source: String, _ lang: String, _ file: String, runtime: TimeInterval? = nil) -> PooledSubtitle {
    PooledSubtitle(sourceID: source, sourceName: source,
                   file: Subtitle(lang: lang, shift: 0, embed: false, url: "https://x/\(file).srt"), runtime: runtime)
  }

  func testPoolPicksEachLanguageFromTheFirstSourceThatHasIt() {
    let files = [pooled("kinopub", "rus", "a.forced"), pooled("kinopub", "eng", "a.eng"),
                 pooled("soap4me", "ru", "b.rus"), pooled("soap4me", "en", "b.eng")]
    let picked = SubtitlePool.pick(["ru", "en", "fr"], from: files, runtime: 2400)
    XCTAssertEqual(picked.map(\.language), ["ru", "en"])
    XCTAssertEqual(picked.map(\.subtitle.sourceID), ["soap4me", "kinopub"], "Signs only never stand in for dialogue")
  }

  func testPoolLeavesOutAnotherCutsSubtitles() {
    let file = pooled("kinopub", "eng", "a", runtime: 2400)
    XCTAssertEqual(SubtitlePool.pick(["en"], from: [file], runtime: 2401.5).count, 1)
    XCTAssertTrue(SubtitlePool.pick(["en"], from: [file], runtime: 2431).isEmpty, "Half a minute of ads in front")
    XCTAssertEqual(SubtitlePool.pick(["en"], from: [file], runtime: nil).count, 1)
  }

  func testExternalSearchStartsOnlyWhenPlayerRequestsTheSubtitle() async throws {
    let srt = FileManager.default.temporaryDirectory.appendingPathComponent("subtitles-\(UUID().uuidString).srt")
    try "1\n00:00:04,000 --> 00:00:06,000\nHello\n".write(to: srt, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: srt) }
    let file = PooledSubtitle(sourceID: "test", sourceName: "Test",
                              file: Subtitle(lang: "en", shift: 0, embed: false, url: srt.absoluteString))
    let requests = SubtitleSearchRequests()
    let injection = ExternalSubtitleInjection(languages: ["en"], fallbackDuration: 60, serviceLanguages: ["en"],
                                              find: { language in
      await requests.append(language)
      return .init(language: language, origin: .source(file))
    })
    let master = """
    #EXTM3U
    #EXT-X-STREAM-INF:BANDWIDTH=1000
    file:///nowhere/v.m3u8
    """
    let base = try XCTUnwrap(URL(string: "file:///nowhere/master.m3u8"))
    let augmented = await injection.augment(master, baseURL: base, session: .shared)
    let search = try XCTUnwrap(augmented.components(separatedBy: "\n").first { $0.contains("LANGUAGE=\"en\"") })
    XCTAssertTrue(search.contains("AUTOSELECT=NO"))
    let uri = try XCTUnwrap(ExternalSubtitleInjection.attribute("URI", in: search).flatMap(URL.init(string:)))
    _ = await injection.response(for: uri)
    let before = await requests.languages
    XCTAssertTrue(before.isEmpty)

    let segment = uri.deletingPathExtension().appendingPathExtension("vtt")
    let (body, _) = await injection.response(for: segment)
    XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("Hello"))
    _ = await injection.response(for: segment)
    let after = await requests.languages
    XCTAssertEqual(after, ["en"])
  }

  private actor SubtitleSearchRequests {
    var languages: [String] = []
    func append(_ language: String) { languages.append(language) }
  }

  func testMasterGetsTheLanguageItLacksFromAnotherSource() async throws {
    let srt = FileManager.default.temporaryDirectory.appendingPathComponent("pool-\(UUID().uuidString).srt")
    try "1\n00:00:01,000 --> 00:00:03,000\nПривет\n".write(to: srt, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: srt) }
    let file = PooledSubtitle(sourceID: "kinopub", sourceName: "Кинопаб",
                              file: Subtitle(lang: "rus", shift: 500, embed: false, url: srt.absoluteString))
    // The first source's file is gone: the next one's stands in for it. Its name can't break the line.
    let gone = PooledSubtitle(sourceID: "lampac", sourceName: "Кинопаб\n#EXT-X-ENDLIST",
                              file: Subtitle(lang: "rus", shift: 0, embed: false, url: srt.absoluteString + ".gone"))
    let injection = ExternalSubtitleInjection(languages: ["en", "ru"], fallbackDuration: 60, asksPoolAtOnce: true,
                                              pool: { [gone, file] }, serviceLanguages: [], find: { _ in nil })
    let master = """
    #EXTM3U
    #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",NAME="Russian forced",LANGUAGE="ru",FORCED=YES,URI="https://x.invalid/signs.m3u8"
    #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",NAME="English",LANGUAGE="en",URI="https://x.invalid/en.m3u8"
    #EXT-X-STREAM-INF:BANDWIDTH=1000,SUBTITLES="s"
    file:///nowhere/v.m3u8
    """
    let base = try XCTUnwrap(URL(string: "file:///nowhere/master.m3u8"))
    let augmented = await injection.augment(master, baseURL: base, session: .shared)
    let added = try XCTUnwrap(augmented.components(separatedBy: "\n").first { $0.contains("LANGUAGE=\"ru\"") && $0.contains("FORCED=NO") })
    XCTAssertTrue(added.contains("Кинопаб #EXT-X-ENDLIST"))
    let uri = try XCTUnwrap(ExternalSubtitleInjection.attribute("URI", in: added).flatMap(URL.init(string:)))
    XCTAssertTrue(injection.handles(uri))
    let segment = try XCTUnwrap(URL(string: uri.absoluteString.replacingOccurrences(of: ".m3u8", with: ".vtt")))
    let (body, _) = await injection.response(for: segment)
    let text = String(decoding: body, as: UTF8.self)
    XCTAssertTrue(text.contains("00:00:01.500 --> 00:00:03.500\nПривет"), text)
  }

  /// VK's speech-recognised file: only where no person's file is, and after the services.
  func testAutomaticSubtitlesComeLast() async throws {
    let srt = FileManager.default.temporaryDirectory.appendingPathComponent("auto-\(UUID().uuidString).vtt")
    try "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello\n".write(to: srt, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: srt) }
    let automatic = PooledSubtitle(sourceID: "own-automatic", sourceName: "VK, auto",
                                   file: Subtitle(lang: "en", shift: 0, embed: false, url: srt.absoluteString))
    let human = pooled("kinopub", "eng", "human")
    let master = """
    #EXTM3U
    #EXT-X-STREAM-INF:BANDWIDTH=1000
    file:///nowhere/v.m3u8
    """
    let base = try XCTUnwrap(URL(string: "file:///nowhere/master.m3u8"))
    func added(pool: [PooledSubtitle], services: Set<String>) async throws -> (line: String, injection: ExternalSubtitleInjection) {
      let injection = ExternalSubtitleInjection(languages: ["en"], fallbackDuration: 60, automatic: [automatic],
                                                pool: { pool }, serviceLanguages: services, find: { _ in nil })
      let text = await injection.augment(master, baseURL: base, session: .shared)
      return (try XCTUnwrap(text.components(separatedBy: "\n").first { $0.contains("LANGUAGE=\"en\"") }), injection)
    }
    let alone = try await added(pool: [], services: [])
    XCTAssertTrue(alone.line.contains("VK, auto"))
    let beaten = try await added(pool: [human], services: [])
    XCTAssertTrue(beaten.line.contains("kinopub"))
    let searched = try await added(pool: [], services: ["en"])
    XCTAssertFalse(searched.line.contains("VK, auto"), "The service is asked first")
    let uri = try XCTUnwrap(ExternalSubtitleInjection.attribute("URI", in: searched.line).flatMap(URL.init(string:)))
    let (body, _) = await searched.injection.response(for: uri.deletingPathExtension().appendingPathExtension("vtt"))
    XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("Hello"), "It found nothing")
  }

  /// AVPlayer takes a segment only from a real URL: over loopback, and only at its own path.
  func testTheSubtitleSegmentIsServedOverLoopback() async throws {
    let body = Data("WEBVTT\n\n00:01.000 --> 00:02.000\nПривет\n".utf8)
    let file = LoopbackFile(body: body, contentType: "text/vtt", name: "ru.vtt")
    let started = await file.start()
    let url = try XCTUnwrap(started)
    XCTAssertEqual(url.host(), "127.0.0.1")
    let (data, response) = try await URLSession.shared.data(from: url)
    XCTAssertEqual(data, body)
    XCTAssertEqual((response as? HTTPURLResponse)?.mimeType, "text/vtt")
    let other = try XCTUnwrap(URL(string: "/ru.vtt", relativeTo: url))
    let (_, refused) = try await URLSession.shared.data(from: other)
    XCTAssertEqual((refused as? HTTPURLResponse)?.statusCode, 404)
  }

  /// AVFoundation can start the picture without asking the service and load the chosen
  /// subtitle while the picture is already playing (Apple's HLS sample).
  @MainActor
  func testDeferredSubtitlesPlayOnHLS() async throws {
    let remote = try XCTUnwrap(URL(string:
      "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_4x3/bipbop_4x3_variant.m3u8"))
    guard (try? await URLSession.shared.data(from: remote)) != nil else { throw XCTSkip("No network") }
    let srt = FileManager.default.temporaryDirectory.appendingPathComponent("hls-\(UUID().uuidString).srt")
    try "1\n00:00:02,000 --> 00:00:06,000\nПривет\n".write(to: srt, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: srt) }
    let offered = PooledSubtitle(sourceID: "soap4me", sourceName: "soap4.me",
                                 file: Subtitle(lang: "rus", shift: 0, embed: false, url: srt.absoluteString))
    let requests = SubtitleSearchRequests()
    let injection = ExternalSubtitleInjection(languages: ["ru"], fallbackDuration: nil, serviceLanguages: ["ru"],
                                              find: { language in
      await requests.append(language)
      return .init(language: language, origin: .source(offered))
    })
    let loader = HLSMasterResourceLoader(remote: remote, tracks: [], subtitles: injection)
    let asset = AVURLAsset(url: try XCTUnwrap(HLSMasterResourceLoader.maskedURL(for: remote)))
    asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "test.loader"))
    let item = AVPlayerItem(asset: asset)
    let lines = CueCollector()
    let output = AVPlayerItemLegibleOutput()
    output.setDelegate(lines, queue: .main)
    item.add(output)
    let loaded = try await asset.loadMediaSelectionGroup(for: .legible)
    let group = try XCTUnwrap(loaded)
    let option = try XCTUnwrap(group.options.first { $0.extendedLanguageTag == "ru" })
    let name = try XCTUnwrap(injection.localizedNames.values.first?["en"])
    XCTAssertEqual(option.displayName(with: Locale(identifier: "en_US")), name)
    let player = AVPlayer(playerItem: item)
    player.appliesMediaSelectionCriteriaAutomatically = false
    player.isMuted = true
    player.play()
    defer { player.replaceCurrentItem(with: nil) }
    for _ in 0..<150 where player.timeControlStatus != .playing && item.status != .failed {
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTAssertEqual(player.timeControlStatus, .playing)
    let before = await requests.languages
    XCTAssertTrue(before.isEmpty)
    item.select(option, in: group)
    for _ in 0..<300 where lines.first == nil && item.status != .failed {
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTAssertNil(item.error)
    let shown = try XCTUnwrap(lines.first, "No line in 30 s: \(String(describing: item.errorLog()?.events.last?.errorComment))")
    XCTAssertEqual(shown.text, "Привет")
    XCTAssertEqual(shown.time, 2, accuracy: 0.5)
    let after = await requests.languages
    XCTAssertEqual(after, ["ru"])
  }

  /// VeoVeo's masters name the language only in the rendition's name.
  func testARenditionsLanguageIsReadFromItsName() {
    func key(_ name: String?, _ language: String?) -> String? {
      ExternalSubtitleInjection.languageKey(of: HLSManifest.Rendition(
        type: "SUBTITLES", name: name, language: language, channels: nil, isDefault: false, forced: false))
    }
    XCTAssertEqual(key("RUS #02", nil), "ru")
    XCTAssertEqual(key("ENG #07", ""), "en")
    XCTAssertEqual(key("RUS #02", "eng"), "en")
    XCTAssertNil(key("#02", nil))
  }

  /// A series Кинопаб does not have goes on in soap4.me from what was watched last.
  func testTheSoap4meEpisodeAfterTheLastWatched() {
    let keys = ["1x10", "1x2", "1x1", "0x1", "2x1"]
    func next(_ last: ExternalTitleProgress.Last?) -> String? {
      PlaybackResolver.episodeToPlay(in: keys, last: last).map { "\($0.season)x\($0.episode)" }
    }
    XCTAssertEqual(next(nil), "1x1")
    XCTAssertEqual(next(.init(season: 1, episode: 2, isFinished: false)), "1x2")
    XCTAssertEqual(next(.init(season: 1, episode: 2, isFinished: true)), "1x10")
    XCTAssertEqual(next(.init(season: 1, episode: 10, isFinished: true)), "2x1")
    XCTAssertEqual(next(.init(season: 2, episode: 1, isFinished: true)), "1x1")
  }

  /// Black Sails without Кинопаб: a stand-in item has no seasons and is a series still.
  func testAStandInKnowsItIsASeries() {
    func standIn(_ isSeries: Bool) -> MediaItem {
      ExternalTitle(tmdbID: 47665, isSeries: isSeries).item(
        title: "Чёрные паруса", originalTitle: "Black Sails", year: 2014, posterURL: nil)
    }
    XCTAssertFalse(standIn(true).isSeries)
    XCTAssertTrue(standIn(true).isSeriesTitle)
    XCTAssertFalse(standIn(false).isSeriesTitle)
  }

  func testABarePlaylistGetsAMaster() throws {
    let media = "#EXTM3U\n#EXTINF:6,\nseg.ts\n#EXT-X-ENDLIST\n"
    XCTAssertTrue(HLSMasterResourceLoader.isMediaPlaylist(media))
    let master = HLSMasterResourceLoader.master(around: try XCTUnwrap(URL(string: "https://x/v.m3u8")))
    XCTAssertFalse(HLSMasterResourceLoader.isMediaPlaylist(master))
    XCTAssertTrue(ExternalSubtitleInjection.inject([("ru", "Русский")], into: master, token: "t")
      .contains("BANDWIDTH=5000000,SUBTITLES="))
  }

  /// A trailer stays a trailer: nothing decided, nothing skipped, nothing marked.
  func testTrailerIsNotTheTitle() {
    let trailer = ExternalVideo(titleID: 7, titleName: "Show", name: "Trailer",
                                streamURL: URL(fileURLWithPath: "/tmp/t.m3u8"), userAgent: nil, sourceKey: "yt")
    let manager = PlayerManager(playItem: trailer, watchMode: .trailer,
                                downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>(fileSaver: FileSaver()),
                                actionsService: UserActionsServiceMock(), contentService: VideoContentServiceMock())
    defer { manager.tearDownForReplacement() }
    XCTAssertFalse(manager.playsTitle)
    XCTAssertNil(manager.externalTitle)
  }
}

/// The first subtitle line shown and when, for `testAnotherSourcesSubtitlesPlayOnHLS`.
private final class CueCollector: NSObject, AVPlayerItemLegibleOutputPushDelegate, @unchecked Sendable {
  var first: (text: String, time: Double)?

  func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                     nativeSampleBuffers nativeSamples: [Any], forItemTime itemTime: CMTime) {
    guard first == nil, let text = strings.first?.string, !text.isEmpty else { return }
    first = (text, itemTime.seconds)
  }
}

/// Serves one master from memory for `testTheSystemMenuShowsOurNamesInTheUILanguage`.
private final class StaticMasterLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
  let master: Data
  /// Other answers by host — the rendition names JSON.
  let extra: [String: Data]
  init(master: String, extra: [String: Data] = [:]) {
    self.master = Data(master.utf8)
    self.extra = extra
  }
  func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                      shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
    if let host = loadingRequest.request.url?.host(), let body = extra[host] {
      loadingRequest.contentInformationRequest?.contentType = "public.json"
      loadingRequest.contentInformationRequest?.contentLength = Int64(body.count)
      loadingRequest.dataRequest?.respond(with: body)
      loadingRequest.finishLoading()
      return true
    }
    loadingRequest.contentInformationRequest?.contentType = "public.m3u8-playlist"
    loadingRequest.contentInformationRequest?.contentLength = Int64(master.count)
    loadingRequest.dataRequest?.respond(with: master)
    loadingRequest.finishLoading()
    return true
  }
}

/// «Загружено» and offline play (Sasha, 2026-12-17, in a plane): a series' episodes in the
/// order they came out, the card's episode from the device when its title can't be asked
/// for, and the audio rows a download keeps. In this file for the reason above.
final class DownloadsOfflineTests: XCTestCase {

  private func meta(_ id: Int, season: Int?, video: Int?) -> DownloadMeta {
    DownloadMeta(id: id, files: [], originalTitle: "", localizedTitle: "Title \(id)", imageUrl: "",
                 metadata: WatchingMetadata(id: id, video: video, season: season))
  }

  private func entry(_ meta: DownloadMeta, downloaded: TimeInterval) -> DownloadEntry {
    DownloadEntry(id: DownloadsLibrary.key(meta), meta: meta,
                  date: Date(timeIntervalSince1970: downloaded), state: .active(activityID: "x"))
  }

  /// The 8th downloaded first still comes after the 7th, under its series.
  @MainActor func testASeriesListsItsEpisodesInOrderWhateverTheDownloadOrder() {
    let eighth = entry(meta(1, season: 2, video: 8), downloaded: 100)
    let seventh = entry(meta(1, season: 2, video: 7), downloaded: 200)
    let film = entry(meta(2, season: nil, video: 1), downloaded: 150)
    let groups = DownloadsLibrary.groups([eighth, film, seventh], by: .downloadDate, descending: true)
    XCTAssertEqual(groups.map(\.id), [1, 2])
    XCTAssertEqual(groups[0].entries.map(\.episode), [7, 8])
  }

  /// The list: a series is a block of its own, films side by side share one.
  @MainActor func testFilmsSideBySideAreOneBlockOfTheList() {
    let series = entry(meta(1, season: 1, video: 1), downloaded: 100)
    let films = [entry(meta(2, season: nil, video: 1), downloaded: 300),
                 entry(meta(3, season: nil, video: 1), downloaded: 200),
                 entry(meta(4, season: nil, video: 1), downloaded: 50)]
    let blocks = DownloadsLibrary.blocks(
      DownloadsLibrary.groups(films + [series], by: .downloadDate, descending: true))
    XCTAssertEqual(blocks.map(\.isSeries), [false, true, false])
    XCTAssertEqual(blocks.map(\.entries.count), [2, 1, 1])
  }

  func testOfflinePickTakesTheCardsEpisodeThenTheNextThenTheFirstUnwatched() {
    let metas = [meta(1, season: 1, video: 3), meta(1, season: 1, video: 1), meta(1, season: 1, video: 2),
                 meta(9, season: nil, video: 1)]
    func pick(season: Int? = nil, video: Int? = nil, next: (Int?, Int?)? = nil,
              watched: Set<String> = []) -> Int? {
      DownloadsLibrary.offlinePick(from: metas, itemID: 1, season: season, video: video,
                                   next: next.map { (season: $0.0, video: $0.1) },
                                   watched: watched)?.metadata.video
    }
    XCTAssertEqual(pick(season: 1, video: 2), 2)
    XCTAssertEqual(pick(next: (1, 3)), 3)
    XCTAssertEqual(pick(watched: [DownloadsLibrary.key(metas[1])]), 2)
    XCTAssertEqual(pick(), 1)
    XCTAssertNil(DownloadsLibrary.offlinePick(from: metas, itemID: 5, season: nil, video: nil,
                                              next: nil, watched: []))
  }

  /// The rows it was downloaded with survive the save, so the player names the package's
  /// renditions by them offline.
  func testADownloadKeepsItsAudioRows() throws {
    let rows = try JSONDecoder().decode([EpisodeAudio].self, from: Data("""
      [{"id": 1, "index": 1, "codec": "aac", "channels": 2, "lang": "rus"},
       {"id": 2, "index": 2, "codec": "aac", "channels": 2, "lang": "eng"}]
      """.utf8))
    let stored = meta(1, season: 2, video: 7).with(episodeAudios: rows, videoAudios: nil)
    let decoded = try JSONDecoder().decode(DownloadMeta.self, from: JSONEncoder().encode(stored))
    XCTAssertEqual(decoded.audioTracks.count, 2)
    XCTAssertEqual(decoded.audioTracks.first?.lang, "rus")
  }
}
