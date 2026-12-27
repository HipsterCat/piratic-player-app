//
//  MediaServersTests.swift
//  PiraticTests
//
//  Plex and Jellyfin as sources: finding a title by its ids, choosing its file and voice,
//  reading the servers' answers, and what the player is asked to open.
//

import CoreMediaServers
import CoreModels
import ProviderPlex
import XCTest
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
@testable import Piratic

final class MediaServersTests: XCTestCase {

  private let plex = PlexServerClient(baseURL: URL(string: "https://plex.example:32400")!, token: "secret")
  private let jellyfin = JellyfinClient(baseURL: URL(string: "https://jf.example/base")!, token: "secret", userID: "user")

  // MARK: - Finding

  func testAFileOfTwoEpisodesHoldsBoth() {
    let source = TVSource(kind: .jellyfin, name: "s", url: jellyfin.baseURL)
    let title = MediaServerTitle(source: source, itemIDs: ["show"], episodes: [
      MediaServerEpisode(season: 1, episode: 1, lastEpisode: 2, itemID: "a"),
      MediaServerEpisode(season: 1, episode: 3, itemID: "b"),
    ])
    XCTAssertEqual(title.items(season: 1, episode: 2), ["a"])
    XCTAssertEqual(title.items(season: 1, episode: 3), ["b"])
    XCTAssertEqual(title.items(season: 2, episode: 1), [])
    XCTAssertEqual(title.items(season: nil, episode: nil), [], "a series has no file of its own")
  }

  // MARK: - The library on the device

  /// Another launch knows the library; an address, a token or a place is never on disk.
  @MainActor
  func testTheLibraryIsKeptWithoutAddressesAndTokens() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let id = UUID()
    let ids = MediaServerIDs(imdb: "tt0903747", linkedTMDB: "tv/1396", isSeries: true)
    var copy = copy("v", width: 3840)
    copy.partPath = "/library/parts/7/file.mkv"
    copy.subtitles = [.init(language: "ru", url: URL(string: "https://plex.example:32400/s.srt?X-Plex-Token=secret")!)]
    copy.hasSubtitles = true
    copy.resumeAt = 600
    let cache = MediaServerCache(directory: directory)
    await cache.load([id])
    cache.keep(items: ["show"], for: ids, on: id)
    cache.keep([MediaServerEpisode(season: 1, episode: 1, itemID: "e1")], ofSeries: "show", on: id)
    cache.keep([copy], of: "e1", on: id)
    cache.flush()

    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    XCTAssertEqual(files.count, 2)
    for file in files {
      let text = try String(contentsOf: file, encoding: .utf8)
      XCTAssertFalse(text.contains("secret") || text.contains("plex.example"))
    }
    let next = MediaServerCache(directory: directory)
    XCTAssertNil(next.index(isSeries: true, on: id))
    await next.load([id])
    XCTAssertEqual(next.index(isSeries: true, on: id)?.value.items(for: ids), ["show"])
    XCTAssertEqual(next.index(isSeries: true, on: id)?.readAt, .distantPast, "the list itself was never read")
    XCTAssertEqual(next.episodes(ofSeries: "show", on: id)?.map(\.itemID), ["e1"])
    let kept = try XCTUnwrap(next.copies(of: "e1", on: id)?.first)
    XCTAssertEqual(kept.qualityMark, "4K")
    XCTAssertEqual(kept.voices, copy.voices)
    XCTAssertTrue(kept.hasSubtitles)
    XCTAssertNil(kept.resumeAt)

    next.forget(id)
    next.flush()
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
  }

  /// A better file that came to the server in the middle of a film does not take over.
  @MainActor
  func testAWatchedFileGoesOn() throws {
    let name = "MediaServersTests.played"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let hd = copy("hd", width: 1920), uhd = copy("uhd", width: 3840)
    MediaServerPicks(defaults: defaults).recordPlayed(hd, on: UUID(), for: 7)
    let picks = MediaServerPicks(defaults: defaults)
    func opens(_ titleID: Int, _ copies: [MediaServerCopy], maxLines: Int? = nil) -> String? {
      MediaServers.opening(of: copies, titleID: titleID, picks: picks, maxLines: maxLines)?.copy.versionID
    }
    XCTAssertEqual(opens(7, [uhd, hd]), "hd")
    XCTAssertEqual(opens(8, [uhd, hd]), "uhd")
    XCTAssertEqual(opens(7, [uhd]), "uhd", "it is gone")
    XCTAssertEqual(opens(7, [copy("sd", width: 1280), hd], maxLines: 720), "sd", "Settings ask for less")
    picks.record(uhd, for: 7)
    XCTAssertEqual(opens(7, [uhd, hd]), "uhd", "the viewer's own pick")
  }

  // MARK: - Choosing

  private func copy(_ version: String, width: Int, container: String = "mkv", codec: String = "h264",
                    tag: String? = nil, depth: Int? = nil, audio: String = "aac") -> MediaServerCopy {
    var copy = MediaServerCopy(itemID: "1", versionID: version)
    copy.width = width
    copy.container = container
    copy.videoCodec = codec
    copy.videoTag = tag
    copy.videoBitDepth = depth
    copy.voices = [.init(id: "a", language: "ru", codec: audio, isDefault: true)]
    return copy
  }

  /// The track says only «Russian»; the file's name says whose dub it is.
  func testAFilesNameNamesTheStudioOfItsOnlyRussianDub() {
    func said(_ path: String, _ voices: [MediaServerCopy.Voice]) -> [String?] {
      var copy = MediaServerCopy(itemID: "1", versionID: "1")
      copy.release = MediaServerCopy.release(from: path)
      copy.voices = voices
      let voice = copy.openingVoice(voices.first)
      return [voice?.language, voice?.studio, voice?.voicing]
    }
    let dub = MediaServerCopy.Voice(id: "1", language: "ru"), original = MediaServerCopy.Voice(id: "2", language: "en")
    XCTAssertEqual(said("/tv/Harry Potter/Harry.Potter.S01E01.2160p.WEB-DL.H265-ColdFilm.mkv", [dub, original]), ["Рус", "ColdFilm", nil])
    XCTAssertEqual(said("Show.S01E02.1080p.WEBRip.MVO.Red.Head.Sound.mkv", [dub]), ["Рус", "Red Head Sound", "MVO"])
    XCTAssertEqual(said("Show.S01E02.1080p.RedHeadSound.mkv", [dub]), ["Рус", "Red Head Sound", nil])
    XCTAssertEqual(said("Rumble (2021) 1080p.mkv", [dub]), ["Рус", nil, nil], "the film's own name")
    XCTAssertEqual(said("Show.S01E01.1080p.Amazon.mkv", [dub]), ["Рус", nil, nil], "where the picture is from")
    XCTAssertEqual(said("Show.S01E01.1080p.LostFilm.mkv", [dub, .init(id: "3", language: "ru")]), ["Рус", nil, nil], "which of the two?")
    XCTAssertEqual(said("Show.S01E01.1080p.LostFilm.mkv", [.init(id: "1", name: "NewStudio", language: "ru")]), ["Рус", "NewStudio", nil])
    XCTAssertEqual(said("Show.S01E01.1080p.LostFilm.mkv", [original, dub]), ["Eng", nil, nil])
    XCTAssertEqual(said("Film.1080p.Blu-Ray.EUR.mkv", [dub]), ["Рус", nil, nil])
    XCTAssertNotEqual(said("Film.1080p.LostFilm.mkv", [.init(id: "3", name: "Комментарии", language: "ru"), dub])[1], "LostFilm")
    XCTAssertNil(MediaServerCopy.release(from: "/films/Dune.mkv"))
  }

  @MainActor
  func testVoicesThatReadAlikeAreToldApart() {
    let titles = MediaServers.titled([
      .init(id: "1", name: "Dub", codec: "ac3"), .init(id: "2", name: "Dub", codec: "aac"),
      .init(id: "3", name: "Dub", codec: "aac"), .init(id: "4", name: "Original"),
    ]).map(\.title)
    XCTAssertEqual(titles, ["Dub · AC3", "Dub · AAC", "Dub · AAC 2", "Original"])
  }

  // MARK: - Files and quality

  func testThePickedFileIsKeptAndFoundAgainInTheNextEpisode() {
    let copies = [copy("4k", width: 3840), copy("hd", width: 1920)]
    XCTAssertEqual(MediaServerCopy.chosen(from: copies, picked: nil, maxLines: nil)?.versionID, "4k")
    XCTAssertEqual(MediaServerCopy.chosen(from: copies, picked: .init(id: "1-hd", key: "x"), maxLines: nil)?.versionID, "hd")
    XCTAssertEqual(MediaServerCopy.chosen(from: copies, picked: .init(id: "other", key: "1080p"), maxLines: nil)?.versionID, "hd")
    XCTAssertEqual(MediaServerCopy.chosen(from: copies, picked: .init(id: "other", key: "480p"), maxLines: nil)?.versionID, "4k")
    XCTAssertEqual(MediaServerCopy.chosen(from: copies, picked: nil, maxLines: 1080)?.versionID, "hd",
                   "a file within the size set in Settings needs no converting")
  }

  func testJellyfinsProfileIsLimitedToTheSmallerPicture() throws {
    var profile = JellyfinClient.LibraryProfile(product: .jellyfin, direct: false)
    profile.limit(to: MediaServerQuality(lines: 720, bitrate: 4_000_000), product: .jellyfin)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any])
    XCTAssertEqual(json["MaxStreamingBitrate"] as? Int, 4_000_000)
    let limit = try XCTUnwrap((json["CodecProfiles"] as? [[String: Any]])?.last)
    XCTAssertNil(limit["Codec"], "whatever the codec")
    XCTAssertEqual(((limit["Conditions"] as? [[String: Any]])?.first)?["Value"] as? String, "1280")
  }

  func testEmbysProfileIsLimitedByTheTranscodingWidth() throws {
    var profile = JellyfinClient.LibraryProfile(product: .emby, direct: false)
    profile.limit(to: MediaServerQuality(lines: 720, bitrate: 4_000_000), product: .emby)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any])
    XCTAssertEqual(json["MaxStreamingBitrate"] as? Int, 4_000_000)
    XCTAssertEqual((json["TranscodingProfiles"] as? [[String: Any]])?.first?["MaxWidth"] as? Int, 1280)
  }

  @MainActor
  func testAFilePickIsKeptAndAQualityGoesWithTheApp() throws {
    let suite = "MediaServerPicksTests"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let picks = MediaServerPicks(defaults: defaults)
    picks.recordQuality("720-4000", for: 7)
    picks.record(copy("hd", width: 1920), for: 7)
    XCTAssertEqual(picks.quality(for: 7), MediaServerQuality.originalID, "a file is asked for as it is")
    let again = MediaServerPicks(defaults: defaults)
    XCTAssertEqual(again.file(for: 7), .init(id: "1-hd", key: "1080p"))
    XCTAssertNil(again.quality(for: 7))
  }

  // MARK: - What the title page says before Play

  @MainActor
  func testThePageNamesTheFileThatOpens() throws {
    let suite = "MediaServerOpeningTests"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let picks = MediaServerPicks(defaults: defaults)
    let files = [copy("uhd", width: 3840), copy("hd", width: 1920)]
    func opening(_ files: [MediaServerCopy], maxLines: Int? = nil) -> String? {
      MediaServers.opening(of: files, titleID: 7, picks: picks, maxLines: maxLines)
        .map { "\($0.copy.versionID) \($0.quality?.lines ?? 0)" }
    }
    XCTAssertEqual(opening(files), "uhd 0")
    XCTAssertEqual(opening(files, maxLines: 1080), "hd 0", "the file that fits Settings")
    XCTAssertEqual(opening([files[0]], maxLines: 1080), "uhd 1080", "the server makes it smaller")
    picks.record(files[1], for: 7)
    XCTAssertEqual(opening(files), "hd 0", "the file picked before")
    picks.recordQuality("720-4000", for: 7)
    XCTAssertEqual(opening(files), "hd 720")
    XCTAssertNil(opening([]))
  }

  func testAPageWithoutKinopubCountsWhatItsSourceHas() {
    let series = ExternalTitle(tmdbID: 1399, isSeries: true)
      .item(title: "Сериал", originalTitle: nil, year: 2023, posterURL: nil)
    var metadata = TitleMetadata()
    func blocks(_ volume: TitleInfoStripFacts.Volume? = nil, years: String? = nil) -> [String] {
      TitleInfoStripFacts.textBlocks(mediaItem: series, metadata: metadata, years: years, volume: volume)
    }
    let eight = EpisodesLeftText(8)?.formatted() ?? "", six = EpisodesLeftText(6)?.formatted() ?? ""
    XCTAssertFalse(blocks().contains(eight))
    metadata.numberOfSeasons = 1
    metadata.numberOfEpisodes = 8
    XCTAssertTrue(blocks().contains(eight), "TMDB's count while no source has it")
    XCTAssertTrue(blocks(.init(seasons: 1, episodes: 6)).contains(six))
    XCTAssertFalse(blocks(.init(seasons: 1, episodes: 6)).contains(eight))
    XCTAssertTrue(blocks(.init(seasons: 3, episodes: 6)).contains(SeasonCountText(3)?.formatted() ?? ""))
    XCTAssertFalse(blocks(years: "2027").contains(eight), "not out yet: nothing to count")
  }

  @MainActor
  func testTheSourcesLineTakesThePagesLengthAndAge() {
    var facts = TitlePlaybackFacts(sourceQuality: nil, captions: false)
    XCTAssertEqual(ConnectedOpening(playback: facts).line(ratings: ["18+"], runtime: "52 мин").runtime, "52 мин")
    facts.runtime = "49 мин"
    let line = ConnectedOpening(playback: facts).line(ratings: ["18+"], runtime: "52 мин")
    XCTAssertEqual(line.runtime, "49 мин")
    XCTAssertEqual(line.ratings, ["18+"])
  }

  // MARK: - Plex

  @MainActor
  func testAFailedStreamIsNamedByItsCause() {
    typealias Reason = ServerPlayFailure.Reason
    let undecodable = NSError(domain: "AVFoundationErrorDomain", code: -11833)
    let offline = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [
      NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)])
    XCTAssertEqual(Reason.stream(error: undecodable, status: -12938, comment: "HTTP 500: Internal Server Error"),
                   .conversionFailed(500))
    XCTAssertEqual(Reason.stream(error: undecodable, status: 0, comment: nil), .unplayable)
    XCTAssertEqual(Reason.stream(error: offline, status: 0, comment: nil), .noAnswer)
    let starved = NSError(domain: "CoreMediaErrorDomain", code: -12889)
    XCTAssertEqual(Reason.stream(error: starved, status: -12889, comment: "No response for media file in 10s"), .tooSlow)
    XCTAssertEqual(Reason.stream(error: nil, status: 0, comment: nil), .tooSlow)
    XCTAssertEqual(MediaServers.failure(PlexServerClient.ClientError.http(401)), .signedOut)
    XCTAssertEqual(MediaServers.failure(URLError(.timedOut)), .noAnswer)
  }

  @MainActor
  func testAServerThatIsOffOffersNoOtherPlayer() {
    let file = ExternalVideo.OriginalFile(url: URL(string: "https://plex.example/file.mkv")!, format: "MKV, H.264")
    XCTAssertTrue(ServerPlayFailure(source: "Plex", reason: .noAnswer, file: file).players.isEmpty)
    XCTAssertTrue(ServerPlayFailure(source: "Plex", reason: .tooSlow, file: file).players.isEmpty)
    XCTAssertTrue(ServerPlayFailure(source: "Plex", reason: .unplayable, file: file).text.contains("MKV, H.264"))
  }

  // MARK: - Jellyfin

  func testJellyfinFilesOfAnItem() throws {
    let item = try JSONDecoder().decode(JellyfinClient.LibraryItem.self, from: Data(#"""
    {"Id": "abc", "ProviderIds": {"Tmdb": "550", "Imdb": "tt0137523"},
     "UserData": {"PlaybackPositionTicks": 600000000},
     "MediaSources": [{"Id": "src", "Name": "1080p", "Bitrate": 18239254, "Size": 205191613, "Container": "mkv", "RunTimeTicks": 72000000000, "DefaultAudioStreamIndex": 2,
      "MediaStreams": [
       {"Index": 0, "Type": "Video", "Codec": "h264", "Width": 1920, "Height": 800, "BitDepth": 8},
       {"Index": 1, "Type": "Audio", "Codec": "ac3", "Language": "rus", "Title": "LostFilm", "IsDefault": true},
       {"Index": 2, "Type": "Audio", "Codec": "aac", "Language": "eng"},
       {"Index": 3, "Type": "Subtitle", "Codec": "subrip", "Language": "rus", "IsTextSubtitleStream": true},
       {"Index": 4, "Type": "Subtitle", "Codec": "pgssub", "Language": "eng", "IsTextSubtitleStream": false}]}]}
    """#.utf8))
    let copy = try XCTUnwrap(jellyfin.copies(in: item).first)
    XCTAssertEqual(copy.qualityMark, "HD", "a scope film is 1920×800")
    XCTAssertEqual(copy.title, "1080p")
    XCTAssertEqual(copy.bitrate, 18_239_254)
    XCTAssertEqual(copy.resumeAt, 60)
    XCTAssertEqual(copy.voices.map(\.language), ["ru", "en"])
    XCTAssertEqual(copy.voices.map(\.isDefault), [false, true])
    XCTAssertEqual(copy.subtitles.map(\.language), ["ru"])
    XCTAssertEqual(copy.subtitles.first?.url.path, "/base/Videos/abc/src/Subtitles/3/0/Stream.srt")
    XCTAssertTrue(copy.hasSubtitles)
  }

  // MARK: - Emby

  func testAServerIsToldByItsAnswer() throws {
    func product(_ json: String) throws -> JellyfinClient.Product? {
      try JSONDecoder().decode(JellyfinClient.PublicInfo.self, from: Data(json.utf8)).product
    }
    XCTAssertEqual(try product(#"{"ServerName": "a", "Version": "4.10.3.0", "Id": "1"}"#), .emby)
    XCTAssertEqual(try product(#"{"ProductName": "Jellyfin Server", "Version": "12.4.0", "Id": "1"}"#), .jellyfin)
    XCTAssertEqual(try product(#"{"Version": "10.8.0", "Id": "1"}"#), .jellyfin)
    XCTAssertNil(try product(#"{"Id": "1"}"#))
  }

  func testEmbyMarks() throws {
    let source = try JSONDecoder().decode(JellyfinClient.LibrarySource.self, from: Data(#"""
    {"Id": "mediasource_1", "RunTimeTicks": 1200000000, "Chapters": [
      {"StartPositionTicks": 0, "MarkerType": "Chapter"}, {"StartPositionTicks": 50000000, "MarkerType": "IntroStart"},
      {"StartPositionTicks": 200000000, "MarkerType": "IntroEnd"}, {"StartPositionTicks": 1100000000, "MarkerType": "CreditsStart"}]}
    """#.utf8))
    XCTAssertEqual(source.marks, [.init(kind: .intro, start: 5, end: 20), .init(kind: .credits, start: 110, end: 120)])
  }

  func testTheTokenIsNamedAsTheServerReadsIt() {
    let url = jellyfin.baseURL.appending(path: "Videos/1/stream.mp4")
    XCTAssertEqual(jellyfin.withToken(url).query(), "ApiKey=secret")
    let emby = JellyfinClient(TVSource(kind: .emby, name: "s", url: jellyfin.baseURL, accountID: "user", token: "secret"))
    XCTAssertEqual(emby.withToken(url).query(), "api_key=secret")
  }

  func testEmbyIsAskedToCopyThePicture() throws {
    func profile(_ product: JellyfinClient.Product, direct: Bool) throws -> String {
      String(decoding: try JSONEncoder().encode(JellyfinClient.LibraryProfile(product: product, direct: direct)), as: UTF8.self)
    }
    XCTAssertFalse(try profile(.emby, direct: false).contains("VideoCodecTag"))
    XCTAssertTrue(try profile(.emby, direct: false).contains(#""DirectPlayProfiles":[]"#))
    XCTAssertTrue(try profile(.emby, direct: true).contains("VideoCodecTag"))
    XCTAssertTrue(try profile(.jellyfin, direct: false).contains("VideoCodecTag"))
  }

  // MARK: - Plex's addresses

  func testASourceSavedBeforeItsPlaceWasKeptStillReads() throws {
    let source = TVSource(kind: .plex, name: "s", url: URL(string: "http://home")!, token: "t")
    var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any])
    saved["place"] = nil
    let read = try JSONDecoder().decode(TVSource.self, from: JSONSerialization.data(withJSONObject: saved))
    XCTAssertNil(read.place)
    XCTAssertTrue(read.allowsInsecure)
  }

  // MARK: - Skip marks

  func testAServersMarksAreThePlayersSkips() {
    let marks: [SkipMark] = [
      .init(kind: .intro, start: 1, end: 61),
      .init(kind: .credits, start: 7000, end: 7100),
      .init(kind: .credits, start: 7150, end: 7200),
    ]
    let segments = SkipSegments(serverMarks: marks)
    XCTAssertEqual(segments?.intro?.endMs, 61_000)
    XCTAssertEqual(segments?.credits?.startMs, 7_150_000, "the closing credits, not the ones before a last scene")
    XCTAssertNil(SkipSegments(serverMarks: []))
  }

  func testJellyfinMarks() throws {
    let page = try JSONDecoder().decode(JellyfinClient.SkipPage.self, from: Data(#"""
    {"Items": [{"Id": "1", "ItemId": "2", "Type": "Intro", "StartTicks": 50000000, "EndTicks": 200000000},
               {"Id": "3", "ItemId": "2", "Type": "Commercial", "StartTicks": 300000000, "EndTicks": 400000000},
               {"Id": "4", "ItemId": "2", "Type": "Outro", "StartTicks": 1100000000, "EndTicks": 1200000000}],
     "TotalRecordCount": 3, "StartIndex": 0}
    """#.utf8))
    XCTAssertEqual(page.marks, [.init(kind: .intro, start: 5, end: 20), .init(kind: .credits, start: 110, end: 120)])
  }

  // MARK: - Watched marks

  func testAFileOfTwoEpisodesIsWatchedWithItsLast() {
    let title = MediaServerTitle(source: TVSource(kind: .jellyfin, name: "s", url: jellyfin.baseURL), itemIDs: ["show"],
                                 episodes: [MediaServerEpisode(season: 1, episode: 1, lastEpisode: 2, itemID: "a")])
    XCTAssertEqual(title.itemsToMark(watched: true, season: 1, episode: 1), [])
    XCTAssertEqual(title.itemsToMark(watched: true, season: 1, episode: 2), ["a"])
    XCTAssertEqual(title.itemsToMark(watched: false, season: 1, episode: 1), ["a"])
  }

  // MARK: - Remembering

  func testTheRowIsRememberedByItsService() {
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "plex-42-0"), "plex")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "jellyfin-abc-src"), "jellyfin")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "emby-21-mediasource_21"), "emby")
  }
}
