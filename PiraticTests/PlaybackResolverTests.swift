import CoreMediaServers
import CoreModels
@testable import KinoPubBackend
@testable import PiraticMetadata
import PiraticUI
import ProviderAddon
@testable import ProviderFilmix
@testable import ProviderLampac
@testable import ProviderOnlineVideo
import XCTest
@testable import Piratic

/// Where a title plays from, without a page behind it (`PlaybackResolver`).
@MainActor
final class PlaybackResolverTests: XCTestCase {
  private final class StubTitle: PlaybackTitle {
    let resolver = PlaybackResolver(metadataService: MetadataService(sources: []))
    let mediaItem: MediaItem
    let isExternal = false
    var isUnreleased = false
    var identity: MediaIdentity?
    let externalMetadata = TitleMetadata()
    var catalogIDs: [String: String] = [:]
    let officialEpisodes = (1...8).map { EpisodeSchedule(episodeNumber: $0, seasonNumber: 1, name: "Эпизод \($0)") }
    let watchOffers: [WatchOffer]? = nil
    var changes: [PlaybackResolver.Source] = []

    init(_ item: MediaItem) {
      mediaItem = item
      resolver.resolve(for: self)
    }

    func ensureOfficialSeasonSchedule(_ seasonNumber: Int) async {}
    func sourceChanged(_ source: PlaybackResolver.Source) { changes.append(source) }
  }

  private func series(id: Int = 1, episodes: ClosedRange<Int> = 1...3) -> MediaItem {
    var item = MediaItem.mock(id: id)
    item.seasons = [Season(id: 900, title: "", number: 1, watching: SeasonWatching(status: 0),
                           episodes: episodes.map { number in
      Episode(id: 9_000 + number, title: "", thumbnail: "", duration: 2_640, tracks: 1, number: number,
              ac3: 0, audios: [], watched: 0, watching: EpisodeWatching(status: 0, time: 0),
              subtitles: [], files: [])
    })]
    return item
  }

  private func server(_ name: String, episode: Int) -> MediaServerTitle {
    MediaServerTitle(source: TVSource(kind: .jellyfin, name: name, url: URL(string: "http://10.0.0.2:8096")!),
                     itemIDs: [name],
                     episodes: [MediaServerEpisode(season: 1, episode: episode, itemID: "\(name)-\(episode)")])
  }

  private func addon(answers streams: String) throws -> Addon {
    let manifest = #"{"id": "org.example|a", "name": "Пример", "resources": ["stream"], "types": ["series"], "idPrefixes": ["tt"]}"#
    return Addon(address: try AddonAddress("https://plugin.example/key/manifest.json"),
                 manifest: try JSONDecoder().decode(AddonManifest.self, from: Data(manifest.utf8)),
                 send: { request in
      let isAsked = request.url?.path.hasSuffix("/stream/series/tt0903747:1:2.json") == true
      return (Data((isAsked ? streams : #"{"streams": []}"#).utf8), 200)
    })
  }

  /// What was found by name while the page took the title for one that is out goes at once.
  func testATitleNotOutYetDropsWhatWasFoundByName() throws {
    let title = StubTitle(.mock(id: 1_479_429))
    title.resolver.lampacBalancers = [LampacBalancer(name: "VidSrc", id: "vidsrc", url: try XCTUnwrap(URL(string: "http://l.example/x")))]
    title.resolver.onlineEpisodes = OnlineEpisodes(vk: [], rutube: [])
    XCTAssertFalse(title.resolver.downloadSources.isEmpty)
    title.isUnreleased = true
    title.resolver.releaseChanged()
    XCTAssertTrue(title.resolver.lampacBalancers.isEmpty)
    XCTAssertNil(title.resolver.onlineEpisodes)
    XCTAssertTrue(title.resolver.downloadSources.isEmpty)
  }

  /// A plugin added by a link is asked about the episode, plays as the title itself, and is
  /// told from the other sources by its id.
  func testAPluginPlaysAnEpisode() async throws {
    // A new id each run: the pick below is remembered between runs.
    let item = series(id: .random(in: 1_000_000_000...2_000_000_000))
    let title = StubTitle(item)
    title.identity = MediaIdentity(mediaItem: item).withLinked(imdb: "tt0903747", tmdb: nil)
    let plugin = try addon(answers: """
    {"streams": [
      {"url": "https://cdn.example/a.m3u8", "name": "Пример 4K", "behaviorHints": {"bingeGroup": "4k"}},
      {"url": "https://cdn.example/b.mp4", "name": "Пример HD",
       "behaviorHints": {"bingeGroup": "hd", "proxyHeaders": {"request": {"Referer": "https://site.example"}}}}]}
    """)
    title.resolver.addons = { [plugin] }
    let id = plugin.id.rawValue

    let played = await title.playCopy(from: id, season: 1, episode: 2)
    let video = try XCTUnwrap(played)
    XCTAssertEqual(video.streamURL.absoluteString, "https://cdn.example/a.m3u8")
    XCTAssertEqual(video.officialEpisode?.episode, 2)
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: video.sourceKey), id)

    let streams = try XCTUnwrap(title.resolver.addonAnswer(id, season: 1, episode: 2)?.streams)
    XCTAssertEqual(streams.count, 2)
    let picked = await title.resolver.addonPlay(id, season: 1, episode: 2, stream: streams[1])
    XCTAssertEqual(picked?.streamURL.absoluteString, "https://cdn.example/b.mp4")
    XCTAssertEqual(picked?.httpHeaders, ["Referer": "https://site.example"])

    let absent = await title.playCopy(from: id, season: 1, episode: 3)
    XCTAssertNil(absent)
    XCTAssertEqual(title.resolver.addonAnswer(id, season: 1, episode: 3), .missing)
  }

  /// The player's lists for another source's episode: numbered the official way, Кинопаб's
  /// episode behind each it has, and a server's gaps not offered.
  func testAnotherSourcesEpisodesForThePlayer() throws {
    let title = StubTitle(series())
    title.resolver.setServerTitles([server("Дом", episode: 2), server("Дача", episode: 4)])
    let video = ExternalVideo(titleID: title.mediaItem.id, titleName: "", name: nil,
                              streamURL: URL(fileURLWithPath: "/tmp/e.mp4"), userAgent: nil,
                              sourceKey: "jellyfin-Дом-2", content: .title(season: 1, episode: 2))
    PlaybackAlternatives.shared.registerSeries(titleID: video.titleID, .init(title: title) { _, _, _ in .failed("") })
    let list = try XCTUnwrap(SourceEpisodes(video: video, service: MetadataService(sources: [])))
    XCTAssertEqual(list.sourceID, "jellyfin")
    XCTAssertEqual(list.seasons, [1])
    let rows = list.rows(season: 1)
    XCTAssertEqual(rows.map(\.number.episode), Array(1...8))
    XCTAssertEqual(rows.prefix(4).map(\.id), [9_001, 9_002, 9_003, SourceEpisodes.ownID((1, 4))])
    XCTAssertEqual(rows.filter(\.isPlaying).map(\.number.episode), [2])
    XCTAssertEqual(rows.filter(\.isPlayable).map(\.number.episode), [2, 4])
    XCTAssertEqual(list.next()?.number.episode, 4)
  }

  /// Rutube's card opens an episode as one of the series: the player lists what Rutube has,
  /// an episode the guides do not know included.
  func testRutubesEpisodesForThePlayer() throws {
    let title = StubTitle(series())
    let found = try JSONDecoder().decode(OnlineEpisodes.self, from: Data("""
    {"rutube":{"episodes":[{"season":1,"episode":1,"id":"a"},{"season":1,"episode":3,"id":"b"},
     {"season":1,"episode":9,"id":"c","duration":2700}]}}
    """.utf8))
    title.resolver.onlineEpisodes = found
    let video = title.resolver.asTitle(ExternalVideo(titleID: title.mediaItem.id, titleName: "", name: "Rutube",
                                                     streamURL: URL(fileURLWithPath: "/tmp/e.m3u8"), userAgent: nil,
                                                     sourceKey: "online-rutube-a"), season: 1, episode: 1)
    PlaybackAlternatives.shared.registerSeries(titleID: video.titleID, .init(title: title) { _, _, _ in .failed("") })
    let list = try XCTUnwrap(SourceEpisodes(video: video, service: MetadataService(sources: [])))
    XCTAssertEqual(list.sourceID, "rutube")
    let rows = list.rows(season: 1)
    XCTAssertEqual(rows.map(\.number.episode), Array(1...9))
    XCTAssertEqual(rows.filter(\.isPlayable).map(\.number.episode), [1, 3, 9])
    XCTAssertEqual(rows.last?.durationSeconds, 2_700)
    XCTAssertEqual(list.next()?.number.episode, 3)
  }

  /// A trailer has no episodes of its own to list.
  func testATrailerHasNoEpisodeList() {
    let title = StubTitle(series())
    PlaybackAlternatives.shared.registerSeries(titleID: title.mediaItem.id, .init(title: title) { _, _, _ in .failed("") })
    let trailer = ExternalVideo(titleID: title.mediaItem.id, titleName: "", name: nil,
                                streamURL: URL(fileURLWithPath: "/tmp/t.mp4"), userAgent: nil, sourceKey: "x")
    XCTAssertNil(SourceEpisodes(video: trailer))
  }

  /// Another source's episode keeps Кинопаб's place for it: the resume point and the mark.
  func testACopyStandsInKinoPubsPlace() {
    let title = StubTitle(series())
    let copy = title.resolver.asTitle(ExternalVideo(titleID: title.mediaItem.id, titleName: "", name: nil,
                                                    streamURL: URL(fileURLWithPath: "/tmp/e.mp4"), userAgent: nil,
                                                    sourceKey: "x"), season: 1, episode: 2)
    XCTAssertEqual(copy.officialEpisode?.episode, 2)
    XCTAssertEqual(copy.kinoPubMark?.season, 1)
    XCTAssertEqual(copy.kinoPubMark?.video, 2)
    XCTAssertEqual(copy.title?.id, title.mediaItem.id)
  }

  /// A series may be split between two servers of one service: one row, every episode.
  func testASeriesSharedByTwoServersIsOneSource() {
    let title = StubTitle(series())
    title.resolver.setServerTitles([server("a", episode: 1), server("b", episode: 2)])
    XCTAssertEqual(title.resolver.serverTitles.count, 1)
    XCTAssertTrue(title.resolver.serverHas("jellyfin", season: 1, episode: 2))
    XCTAssertFalse(title.resolver.serverHas("jellyfin", season: 1, episode: 3))
    XCTAssertEqual(title.changes, [.servers])
    let next = title.resolver.serverEpisodeToPlay("jellyfin")
    XCTAssertEqual(next?.season, 1)
    XCTAssertEqual(next?.episode, 1, "The episode Кинопаб's Play opens")
  }

  /// Two servers of one service with the same episode are a row each, by their own names; what is
  /// remembered of a pick names the service.
  func testTwoServersWithTheSameEpisodeAreARowEach() throws {
    let title = StubTitle(series())
    let (home, country) = (server("Дом", episode: 1), server("Дача", episode: 1))
    title.resolver.setServerTitles([home, country])
    let ids = title.resolver.serverRows.map(\.id)
    XCTAssertEqual(ids, ["jellyfin@\(home.source.id.uuidString)", "jellyfin@\(country.source.id.uuidString)"])
    XCTAssertEqual(title.resolver.serverTitle(ids[1], season: 1, episode: 1), country)
    let rows = title.resolver.versionSources(SourceQuery(season: 1, episode: 1)).filter { ids.contains($0.id) }
    XCTAssertEqual(rows.map(\.name), ["Jellyfin · Дом", "Jellyfin · Дача"])
    XCTAssertEqual(ServerSourceID.service(of: ids[1]), "jellyfin")
    XCTAssertEqual(SourceOrder.tier(ids[1], last: "jellyfin"), 0)
    XCTAssertEqual(SourceOrder.tier(ids[1], last: nil), 1)
    XCTAssertEqual(PlaybackSources.of(ids[1]).id, ids[1])
    XCTAssertEqual(VersionSource.remembered("jellyfin", titleID: -1, in: rows)?.id, ids[0])

    title.resolver.setServerTitles([server("Дом", episode: 1), server("Дача", episode: 2)])
    XCTAssertEqual(title.resolver.serverRows.map(\.id), ["jellyfin"], "a series shared out between two stays one row")
  }

  func testAServersLabel() {
    func label(_ kind: TVSource.Kind, _ name: String) -> String {
      TVSource(kind: kind, name: name, url: URL(string: "http://10.0.0.2")!).label
    }
    XCTAssertEqual(label(.plex, "Гостиная"), "Plex · Гостиная")
    XCTAssertEqual(label(.plex, "My Plex"), "My Plex")
    XCTAssertEqual(label(.jellyfin, " "), "Jellyfin")
  }

  /// What the kept library said and the server then confirmed keeps its files on the row; an
  /// episode that moved to another item is asked about anew.
  func testFilesStayWithTheirItem() {
    let title = StubTitle(series())
    let source = server("a", episode: 1).source
    func found(_ items: [Int: String]) -> [MediaServerTitle] {
      [MediaServerTitle(source: source, itemIDs: ["a"], episodes: items.sorted { $0.key < $1.key }.map {
        MediaServerEpisode(season: 1, episode: $0.key, itemID: $0.value)
      })]
    }
    let first = PlaybackResolver.ServerFileKey(sourceID: "jellyfin", season: 1, episode: 1)
    let second = PlaybackResolver.ServerFileKey(sourceID: "jellyfin", season: 1, episode: 2)
    title.resolver.setServerTitles(found([1: "x", 2: "y"]))
    title.resolver.serverFiles = [first: .found([MediaServerCopy(itemID: "x", versionID: "1")]),
                                  second: .found([MediaServerCopy(itemID: "y", versionID: "1")])]
    title.resolver.setServerTitles(found([1: "x", 2: "z", 3: "w"]))
    XCTAssertNotNil(title.resolver.serverFiles[first])
    XCTAssertNil(title.resolver.serverFiles[second])
    title.resolver.setServerTitles([])
    XCTAssertTrue(title.resolver.serverFiles.isEmpty)
  }

  /// The player walks on by itself only where nobody has to pick.
  func testACardsOtherSourceIsTheViewersPick() {
    let card = MediaCard(MediaItem.mock())
    let failed = DeferredCardPlayback(card: card, failure: SourceUnavailable(text: "Plex не отвечает"))
    PlaybackAlternatives.shared.setCard(titleID: card.itemID, provider: { _ in
      [.init(id: "kinopub", title: "", needsPick: true) { .failed("") }]
    }, advance: { _ in nil })
    XCTAssertEqual(PlaybackAlternatives.shared.alternatives(for: failed).map(\.needsPick), [true])
  }

  /// An episode on the viewer's server showed the magnifying glass while the series showed Play
  /// (Sasha, 2026-12-25).
  func testAnEpisodeOnAServerPlaysFromIt() {
    let title = StubTitle(series())
    title.resolver.setServerTitles([server("a", episode: 1), server("b", episode: 2)])
    XCTAssertEqual(title.resolver.connectedEpisodes.source(season: 1, episode: 2), "jellyfin")
    XCTAssertNil(title.resolver.connectedEpisodes.source(season: 1, episode: 3))
    title.resolver.setServerTitles([])
    XCTAssertNil(title.resolver.connectedEpisodes.source(season: 1, episode: 2))
  }

  func testTheSourceLastPickedGoesFirst() {
    let file = MediaServerEpisode(season: 1, episode: 1, lastEpisode: 2, itemID: "x")
    let url = URL(string: "http://10.0.0.2:8096")!
    let servers = ConnectedEpisodes.index([TVSource.Kind.plex, .jellyfin].map {
      MediaServerTitle(source: TVSource(kind: $0, name: "", url: url), itemIDs: ["x"], episodes: [file])
    })
    XCTAssertEqual(ConnectedEpisodes(servers: servers).source(season: 1, episode: 2), "plex")
    XCTAssertEqual(ConnectedEpisodes(servers: servers, last: "jellyfin").source(season: 1, episode: 2), "jellyfin")
    XCTAssertEqual(ConnectedEpisodes(servers: servers, last: "filmix").source(season: 1, episode: 2), "plex")
    let kinoPub: Set = [Soap4meSource.episodeKey(season: 1, episode: 2), Soap4meSource.episodeKey(season: 9, episode: 9)]
    let withKinoPub = ConnectedEpisodes(servers: servers, kinoPub: kinoPub)
    XCTAssertEqual(withKinoPub.source(season: 1, episode: 2), "plex")
    XCTAssertEqual(withKinoPub.source(season: 9, episode: 9), VersionSourceMemory.kinoPub)
  }

  /// A page learns the title's ids one source at a time and asks Filmix again each time. What
  /// was found stays meanwhile: without it «Где смотреть» went, and focus flew from its card
  /// up to Play (Sasha, 2026-12-25).
  func testFilmixStaysWhileTheTitleIsAskedAgain() {
    let title = StubTitle(MediaItem.mock())
    let old = MediaIdentity(mediaItem: title.mediaItem)
    title.identity = old
    let post = FilmixPost(id: 81_482, pageURL: nil, movie: [], episodes: [:], blocked: false)
    title.resolver.filmixPost = post
    title.changes = []

    title.identity = old.withLinked(imdb: "tt0816692", tmdb: nil)
    XCTAssertNotEqual(title.identity?.filmixKey, old.filmixKey)
    title.resolver.identityChanged(from: old)

    XCTAssertEqual(title.resolver.filmixPost, post)
    XCTAssertFalse(title.changes.contains(.filmix))
    title.resolver.cancel()
  }

  /// A Filmix page saved in Title IDs is the title's page (Sasha 2026-12-25: «вставил ссылку на
  /// филмикс … а она не появилась в где смотреть»), and a series gets a row, by the voices of
  /// the episode Play opens; a voice for PRO alone is not offered to others.
  func testFilmixSeriesHasItsRow() {
    let title = StubTitle(series())
    title.catalogIDs = ["filmix": "seria/drama/188826-v-garri-potter-2026"]
    XCTAssertEqual(title.resolver.filmixPage, 188_826)
    XCTAssertFalse(title.resolver.playsInPiratic(.filmix))
    func file(_ name: String, _ qualities: [Int]) -> FilmixFile {
      FilmixFile(translation: name, qualities: qualities, template: "https://h/\(name)_{q}.mp4")
    }
    title.resolver.filmixPost = FilmixPost(
      id: 188_826, pageURL: nil, movie: [],
      episodes: [1: [1: [file("ColdFilm", [480, 720]), file("Дубляж", [480]), file("Плеер", [2160])],
                     2: [file("ColdFilm", [480])]]], blocked: false)
    XCTAssertEqual(title.resolver.filmixEpisodeToPlay?.episode, 1, "The episode Кинопаб's Play opens")
    XCTAssertEqual(title.resolver.filmixRowFiles.map(\.translation).prefix(2), ["ColdFilm", "Дубляж"])
    XCTAssertTrue(title.resolver.playsInPiratic(.filmix))
    // Filmix has only another episode: the row stays.
    title.resolver.filmixPost = FilmixPost(id: 1, pageURL: nil, movie: [],
                                           episodes: [1: [5: [file("ColdFilm", [480])]]], blocked: false)
    XCTAssertEqual(title.resolver.filmixRowFiles.count, 1)
    // Only for PRO: Filmix would give a clip in its place, so no row.
    guard FilmixAccount.shared.qualityLimit <= FilmixClient.accountQuality else { return }
    title.resolver.filmixPost = FilmixPost(id: 1, pageURL: nil, movie: [],
                                           episodes: [1: [1: [file("HEVC 4K AC3", [2160])]]], blocked: false)
    XCTAssertFalse(title.resolver.playsInPiratic(.filmix))
  }

  /// What each source has of a series is asked of the source by its id alone.
  func testEachSourceSaysWhatItHas() {
    let title = StubTitle(series())
    let resolver = title.resolver
    XCTAssertNil(resolver.has((1, 1), on: "filmix"), "not asked yet")
    XCTAssertNil(resolver.has((1, 1), on: "jellyfin"))
    let voice = FilmixFile(translation: "ColdFilm", qualities: [480], template: "https://h/a_{q}.mp4")
    resolver.filmixPost = FilmixPost(id: 1, pageURL: nil, movie: [], episodes: [1: [2: [voice]]], blocked: false)
    resolver.setServerTitles([server("a", episode: 3)])
    XCTAssertEqual(resolver.has((1, 2), on: "filmix"), true)
    XCTAssertEqual(resolver.has((1, 3), on: "filmix"), false)
    XCTAssertEqual(resolver.has((1, 3), on: "jellyfin"), true)
    XCTAssertEqual(resolver.has((1, 3), on: "plex"), false)
    XCTAssertNil(resolver.has((1, 3), on: "hdrezka"), "only asking would tell")
    XCTAssertEqual(resolver.listed(on: "filmix").map(\.episodeNumber), [2])
    XCTAssertEqual(resolver.listed(on: "jellyfin").map(\.episodeNumber), [3])
    XCTAssertEqual(resolver.listed(on: "hdrezka").count, 0)
    XCTAssertEqual(Set(resolver.downloadSources), ["jellyfin", "filmix"])
    XCTAssertTrue(resolver.hasDownload(from: "jellyfin", season: 1, episode: 3))
    XCTAssertFalse(resolver.hasDownload(from: "filmix", season: 1, episode: 3))
    XCTAssertFalse(resolver.hasDownload(from: "hdrezka", season: 1, episode: 3))
  }

  /// Each source writes its own row. The ones without the episode go last, one row stands for a
  /// service, and Lampac's Filmix takes ours only once it shows the better picture.
  func testEverySourceHasItsRow() throws {
    let title = StubTitle(series())
    let resolver = title.resolver
    let query = SourceQuery(season: 1, episode: 2, countsSeries: true)
    XCTAssertTrue(resolver.versionSources(query).isEmpty)
    let voice = FilmixFile(translation: "ColdFilm", qualities: [480], template: "https://h/a_{q}.mp4")
    resolver.filmixPost = FilmixPost(id: 1, pageURL: nil, movie: [], episodes: [1: [2: [voice]]], blocked: false)
    resolver.setServerTitles([server("a", episode: 3)])
    resolver.onlineEpisodes = OnlineEpisodes(rutube: [.init(season: 1, episode: 2, id: "a", duration: nil)])
    let url = try XCTUnwrap(URL(string: "http://lampac.example/lite/x"))
    let modules = ["filmix", "rezka", "pizdatoehd"].map { LampacBalancer(name: $0, id: $0, url: url) }
    resolver.lampacBalancers = modules
    func answer(_ module: Int, _ state: LampacSourceFacts.State, quality: String? = nil) {
      var facts = LampacSourceFacts(state: state)
      facts.quality = quality
      resolver.lampacFacts[modules[module].playbackKey(resolver.titleID, season: 1, episode: 2)] = facts
    }
    answer(0, .checking, quality: "2160p")
    answer(1, .missing)
    answer(2, .found, quality: "720p")
    var rows = resolver.versionSources(query)
    XCTAssertEqual(rows.map(\.id), ["filmix", "hdrezka", "rutube", "jellyfin"])
    XCTAssertEqual(rows.map(\.status), [.ready, .ready, .ready, .missing])
    XCTAssertEqual(rows.first?.facts?.quality, ["480p"], "a quality Lampac hasn't shown is no reason")
    XCTAssertNotNil(rows.first?.extent)
    XCTAssertTrue(rows.allSatisfy { $0.resolve != nil })

    answer(0, .found, quality: "2160p")
    rows = resolver.versionSources(query)
    XCTAssertEqual(rows.map(\.id), ["filmix", "hdrezka", "rutube", "jellyfin"])
    XCTAssertEqual(rows.first?.facts?.quality, ["4K"])

    XCTAssertEqual(resolver.versionSources(SourceQuery(season: 1, episode: 3)).map(\.id).first, "jellyfin")
    XCTAssertNil(PlaybackSources.of("filmix").lead(next: nil, in: resolver), "Play goes to a connected account")
  }

  /// A saved page is opened once: names the title learns later do not ask for it again.
  func testFilmixPageIsAskedOnce() {
    let title = StubTitle(MediaItem.mock())
    title.identity = MediaIdentity(mediaItem: title.mediaItem)
    title.catalogIDs = ["filmix": "seria/drama/188826-v-garri-potter-2026"]
    title.resolver.loadFilmix()
    XCTAssertEqual(title.resolver.filmixAsking, .page(188_826))
    title.resolver.cancel()
    title.resolver.filmixPost = FilmixPost(id: 188_826, pageURL: nil, movie: [], episodes: [:], blocked: false)
    title.resolver.loadFilmix()
    XCTAssertNil(title.resolver.filmixAsking)
  }

  /// Filmix's saved page, where nothing plays here, is a site's page, not «В Пиратике».
  func testFilmixPageAloneIsASite() {
    let page = WhereToWatchClient.offer(.filmix, url: URL(string: "https://filmix.my/seria/drama/1-a.html"))
    XCTAssertTrue(WhereToWatchPreferences.isInApp(.filmix))
    XCTAssertFalse(WhereToWatchPreferences.isInApp(page))
    XCTAssertEqual(WhereToWatchPreferences.groups([page], country: "RU").local.map(\.provider.id), ["filmix"])
  }

  /// The resolver does not keep its title alive, and finds nothing without it.
  func testNothingIsFoundOnceTheTitleIsGone() async {
    var title: StubTitle? = StubTitle(series())
    let resolver = title!.resolver
    resolver.setServerTitles([server("a", episode: 1)])
    weak var gone = title
    title = nil
    XCTAssertNil(gone)
    let copy = await resolver.playCopy(from: "jellyfin", season: 1, episode: 1)
    XCTAssertNil(copy)
  }

#if !os(tvOS)
  private func page(_ external: ExternalTitle) -> MediaItemModel {
    let item = external.item(title: "Восход корпорации Vought", originalTitle: "Vought Rising", year: 2027, posterURL: nil)
    return MediaItemModel(mediaItemId: external.itemID, knownItem: item, itemsService: VideoContentServiceMock(),
                          downloadManager: AppContext.shared.downloadManager,
                          linkProvider: AppRoutesLinkProvider(), errorHandler: ErrorHandler())
  }

  /// Download stood on the page of a series not out yet: a source had named it, with no
  /// episode to take (Sasha, 2027-01-01, «Сериал еще не вышел зато кнопка скачать уже есть»).
  func testDownloadNeedsAnEpisodeOfASeriesKinopubLacks() throws {
    try XCTSkipUnless(FeatureFlags.downloadsEnabled)
    let page = page(ExternalTitle(tmdbID: 259_878, isSeries: true))
    XCTAssertTrue(page.isExternal)
    XCTAssertNil(page.downloadPhase)
    page.resolver.onlineEpisodes = OnlineEpisodes(rutube: [.init(season: 1, episode: 1, id: "a", duration: nil)])
    page.resolver.lampacBalancers = [LampacBalancer(name: "x", id: "x", url: try XCTUnwrap(URL(string: "http://l.example/x")))]
    XCTAssertNil(page.downloadPhase, "only named by a search")
    page.hero.isUnreleased = true
    XCTAssertNil(page.downloadPhase)
    page.resolver.setServerTitles([server("a", episode: 1)])
    XCTAssertEqual(page.downloadPhase, .idle, "the viewer's own server has the file")
  }

  func testDownloadOfAFilmNotOutYet() throws {
    try XCTSkipUnless(FeatureFlags.downloadsEnabled)
    let page = page(ExternalTitle(tmdbID: 259_879, isSeries: false))
    page.resolver.lampacBalancers = [LampacBalancer(name: "x", id: "x", url: try XCTUnwrap(URL(string: "http://l.example/x")))]
    XCTAssertEqual(page.downloadPhase, .idle, "out: as before")
    page.hero.isUnreleased = true
    XCTAssertNil(page.downloadPhase)
    page.resolver.setServerTitles([MediaServerTitle(
      source: TVSource(kind: .jellyfin, name: "a", url: try XCTUnwrap(URL(string: "http://10.0.0.2:8096"))),
      itemIDs: ["a"], episodes: [])])
    XCTAssertEqual(page.downloadPhase, .idle)
  }
#endif

  /// «Где смотреть» has its own observable; the sources' answers reach it through the page.
  func testAPagesPopupFollowsItsSources() {
    let page = MediaItemModel(mediaItemId: 7, knownItem: nil, itemsService: VideoContentServiceMock(),
                              downloadManager: AppContext.shared.downloadManager,
                              linkProvider: AppRoutesLinkProvider(), errorHandler: ErrorHandler())
    XCTAssertTrue(page.whereToWatchFeed.servers.isEmpty)
    page.resolver.setServerTitles([server("a", episode: 1)])
    XCTAssertEqual(page.whereToWatchFeed.servers.map(\.provider.id), ["jellyfin"])
    page.resolver.setServerTitles([])
    XCTAssertTrue(page.whereToWatchFeed.servers.isEmpty)
  }

  func testAnUnlistedSeasonIsAskedByTheRuleOfThePage() {
    var metadata = TitleMetadata()
    metadata.seasonSummaries = [SeasonSummary(seasonNumber: 1, episodeCount: 3), SeasonSummary(seasonNumber: 2, episodeCount: 8)]
    let item = series()
    XCTAssertEqual(OfficialSeasons.wanted(forKinoSeason: 1, of: item, isExternal: false, metadata: metadata), [1])
    XCTAssertEqual(OfficialSeasons.wanted(forKinoSeason: nil, of: item, isExternal: false, metadata: metadata), [])
    XCTAssertEqual(OfficialSeasons.wanted(forKinoSeason: 5, of: item, isExternal: true, metadata: metadata), [5])
  }

  /// «Задача трёх тел: Параллельные миры»: the season was asked by an IMDb id TMDB does not
  /// know, answered nothing and was never asked again.
  func testASeasonTMDBCountsIsAskedAgainAfterAnEmptyAnswer() {
    var metadata = TitleMetadata()
    metadata.tmdbId = 346619
    metadata.seasonSummaries = [SeasonSummary(seasonNumber: 1, episodeCount: 6)]
    func settled(_ fresh: [EpisodeSchedule], external: Bool = false) -> Set<Int> {
      OfficialSeasons.settled([1, 2], by: fresh, isExternal: external, metadata: metadata)
    }
    XCTAssertEqual(settled([]), [2])
    XCTAssertEqual(settled([], external: true), [])
    XCTAssertEqual(settled([EpisodeSchedule(episodeNumber: 1, seasonNumber: 1)]), [1, 2])
    metadata.tmdbId = nil
    XCTAssertEqual(settled([]), [])
  }

  /// «Рассвет Воут»: the schedule never came, and nothing asked for it again.
  func testOnlyASeasonThatShouldHaveEpisodesIsRetried() {
    var metadata = TitleMetadata()
    metadata.seasonSummaries = [SeasonSummary(seasonNumber: 1, episodeCount: 8), SeasonSummary(seasonNumber: 2, episodeCount: 0)]
    XCTAssertEqual(OfficialSeasons.unanswered([1, 2, 3], by: [], metadata: metadata), [1])
    XCTAssertEqual(OfficialSeasons.unanswered([1], by: [EpisodeSchedule(episodeNumber: 1, seasonNumber: 1)],
                                              metadata: metadata), [])
  }

  func testOnlyTheFirstEpisodeTakesTheDayItsSeasonStarts() {
    let premiere = Date(timeIntervalSince1970: 1_804_032_000)
    let own = premiere.addingTimeInterval(86_400)
    var metadata = TitleMetadata()
    metadata.firstAirDate = premiere
    metadata.seasonSummaries = [SeasonSummary(seasonNumber: 1, episodeCount: 8), SeasonSummary(seasonNumber: 2, episodeCount: 8)]
    func days(_ episodes: [EpisodeSchedule]) -> [Date?] {
      OfficialSeasons.dated(episodes, metadata: metadata).map(\.airDate)
    }
    func episode(_ season: Int, _ number: Int, _ day: Date? = nil) -> EpisodeSchedule {
      EpisodeSchedule(episodeNumber: number, seasonNumber: season, airDate: day)
    }
    XCTAssertEqual(days([episode(1, 1), episode(1, 2), episode(2, 1), episode(0, 1)]), [premiere, nil, nil, nil])
    XCTAssertEqual(days([episode(1, 1, own)]), [own], "the episode's own day wins")
    metadata.seasonSummaries[1].airDate = own
    XCTAssertEqual(days([episode(2, 1), episode(2, 2)]), [own, nil])
  }

  func testSeasonsAreAskedByTheTMDBIdOfTheMetadata() {
    let identity = MediaIdentity(kinopubId: 1, imdb: "tt53629363", kinopoisk: nil, title: "T",
                                 originalTitle: "T", year: 2026, isSeries: true)
    var metadata = TitleMetadata()
    metadata.tmdbId = 346619
    XCTAssertNil(OfficialSeasons.asking(identity, metadata: metadata).linkedTMDB, "not known to be a series")
    metadata.seasonSummaries = [SeasonSummary(seasonNumber: 1, episodeCount: 6)]
    let asking = OfficialSeasons.asking(identity, metadata: metadata)
    XCTAssertEqual(asking.linkedTMDB, "tv/346619")
    XCTAssertEqual(asking.imdb, "tt53629363")
    let linked = identity.withLinked(imdb: nil, tmdb: "tv/5")
    XCTAssertEqual(OfficialSeasons.asking(linked, metadata: metadata).linkedTMDB, "tv/5")
  }

  func testAnEpisodeAskedAgainReplacesItsCopy() {
    func episode(_ number: Int, _ name: String, _ overview: String) -> EpisodeSchedule {
      EpisodeSchedule(episodeNumber: number, seasonNumber: 1, name: name, overview: overview)
    }
    let merged = OfficialSeasons.merging([episode(1, "Пилот", "old"), episode(1, "Pilot", "en")], [episode(1, "Пилот", "new")])
    XCTAssertEqual(merged.map(\.overview), ["en", "new"])
  }

  /// A film's mark on soap4.me's card, read from the file: a wide 4K has no 2160 lines.
  func testSoap4meFilmMarkByThePictureSize() {
    XCTAssertEqual(PlaybackResolver.soap4meMark(width: 3840, height: 1600), "4K")
    XCTAssertEqual(PlaybackResolver.soap4meMark(width: 1920, height: 800), "HD")
    XCTAssertEqual(PlaybackResolver.soap4meMark(width: 1280, height: 536), "HD")
    XCTAssertEqual(PlaybackResolver.soap4meMark(width: 720, height: 400), "SD")
    XCTAssertNil(PlaybackResolver.soap4meMark(width: 0, height: 0))
  }

  private static let soap4mePlaylist = """
    #EXTM3U
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="low",NAME="Дубляж",LANGUAGE="rus",DEFAULT=YES,URI="ru-low.m3u8"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="low",NAME="Original",LANGUAGE="eng",URI="en-low.m3u8"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="high",NAME="Дубляж",LANGUAGE="rus",DEFAULT=YES,URI="ru.m3u8"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="high",NAME="Original",LANGUAGE="eng",URI="en.m3u8"
    #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",NAME="English",LANGUAGE="eng",URI="s.m3u8"
    #EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=854x356,AUDIO="low",SUBTITLES="s"
    low.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x800,AUDIO="high",SUBTITLES="s"
    high.m3u8
    """

  func testSoap4meFilmFileFromAPlaylist() {
    let file = PlaybackResolver.soap4mePlaylistFile(Self.soap4mePlaylist)
    XCTAssertEqual(file.quality, "HD")
    XCTAssertEqual(file.audio.map(\.languageKey), ["ru", "en"], "a group per picture size is one sound")
    XCTAssertTrue(file.hasSubtitles)
    XCTAssertTrue(PlaybackResolver.soap4mePlaylistFile("#EXTM3U").isEmpty)
    let signs = #"#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",NAME="Signs",LANGUAGE="ru",FORCED=YES,URI="s.m3u8""#
    XCTAssertFalse(PlaybackResolver.soap4mePlaylistFile(signs).hasSubtitles)
  }

  func testSoap4meFilmSoundNamedByItsNameAlone() {
    func languages(_ name: String) -> [String] {
      PlaybackResolver.soap4mePlaylistFile(#"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="\#(name)",URI="a.m3u8""#).audio.map(\.lang)
    }
    XCTAssertEqual(languages("Дубляж"), ["ru"])
    XCTAssertEqual(languages("ENG #02"), ["en"])
    XCTAssertEqual(languages("audio"), [""], "not taken for the original")
  }

  /// The line above Play on a film's page opened from soap4.me: the quality, one voice, CC
  /// (Sasha 2027-01-01: «а где тут звук и сс у project hail mary»).
  func testSoap4meFilmNamesWhatPlayOpens() throws {
    let title = StubTitle(.mock(id: 990_001))
    let source = Soap4mePlaybackSource()
    XCTAssertNil(source.opening(season: nil, episode: nil, in: title.resolver), "not read yet")
    title.resolver.soap4meFilmFile = PlaybackResolver.soap4mePlaylistFile(Self.soap4mePlaylist)
    let facts = try XCTUnwrap(source.opening(season: nil, episode: nil, in: title.resolver))
    XCTAssertEqual(facts.quality, ["HD"])
    XCTAssertEqual(facts.languages.count, 1)
    XCTAssertTrue(facts.captions)
    title.resolver.soap4meFilmFile = Soap4meFilmFile(quality: "4K", audio: [AudioTrackInfo(lang: "")])
    XCTAssertEqual(source.opening(season: nil, episode: nil, in: title.resolver)?.languages, [], "no name, no claim")
  }
}
