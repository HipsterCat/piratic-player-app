import CoreMediaServers
import XCTest

/// Finding a title on a server by its ids, and choosing its file, voice and picture.
final class MediaServerChoiceTests: XCTestCase {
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

  func testAnIDOfTheOtherKindIsNotTheTitle() {
    XCTAssertEqual(MediaServerIDs(imdb: nil, linkedTMDB: "movie/550", isSeries: false).keys, ["tmdb:550"])
    XCTAssertEqual(MediaServerIDs(imdb: nil, linkedTMDB: "movie/550", isSeries: true).keys, [])
    XCTAssertEqual(MediaServerIDs(imdb: "tt0903747", linkedTMDB: "tv/1396", tvdb: 81189, isSeries: true).keys,
                   ["imdb:tt0903747", "tmdb:1396", "tvdb:81189"])
  }

  func testTheFirstCatalogueThatKnowsTheTitleAnswers() {
    var index = MediaServerIndex()
    index.add("10", keys: ["tmdb:550"])
    index.add("11", keys: ["tmdb:550"])
    index.add("12", keys: ["tvdb:9"])
    let ids = MediaServerIDs(imdb: "tt0137523", linkedTMDB: "movie/550", tvdb: 9, isSeries: false)
    XCTAssertEqual(index.items(for: ids), ["10", "11"])
    XCTAssertEqual(index.items(for: MediaServerIDs(imdb: "tt1", linkedTMDB: nil, isSeries: false)), [])
  }

  func testTheBiggestPictureWinsThenTheFileThatPlaysByItself() {
    XCTAssertEqual(MediaServerCopy.best([copy("hd", width: 1920, container: "mp4"), copy("4k", width: 3840)])?.versionID, "4k")
    XCTAssertEqual(MediaServerCopy.best([copy("mkv", width: 1920), copy("mp4", width: 1920, container: "mp4")])?.versionID, "mp4")
    XCTAssertEqual(MediaServerCopy.best([copy("first", width: 1920), copy("second", width: 1920)])?.versionID, "first")
  }

  func testOnlyWhatAVPlayerDecodesPlaysAsItIs() {
    func plays(_ copy: MediaServerCopy) -> Bool { copy.playsDirectly(voice: copy.voices.first) }
    XCTAssertTrue(plays(copy("", width: 1920, container: "mov,mp4,m4a")))
    XCTAssertFalse(plays(copy("", width: 1920)), "MKV")
    XCTAssertFalse(plays(copy("", width: 1920, container: "mp4", depth: 10)), "10-bit H.264")
    XCTAssertTrue(plays(copy("", width: 3840, container: "mp4", codec: "hevc", tag: "hvc1", depth: 10)))
    XCTAssertFalse(plays(copy("", width: 3840, container: "mp4", codec: "hevc", tag: "hev1")))
    XCTAssertFalse(plays(copy("", width: 1920, container: "mp4", audio: "dca")), "DTS")
  }

  func testThePickedVoiceComesBeforeTheLanguages() {
    var copy = copy("", width: 1920)
    copy.voices = [
      .init(id: "1", name: "Director's commentary", language: "ru"),
      .init(id: "2", name: "LostFilm", language: "ru"),
      .init(id: "3", name: "Original", language: "en", isDefault: true),
    ]
    XCTAssertEqual(copy.voice(picked: "en|original", languages: ["ru"])?.id, "3")
    XCTAssertEqual(copy.voice(picked: "de|x", languages: ["ru", "en"])?.id, "2", "a commentary is never the voice")
    XCTAssertEqual(copy.voice(picked: nil, languages: ["fr"])?.id, "3")
  }

  func testAFileIsNamedByWhatSetsItApart() {
    var hdr = copy("0", width: 3840)
    hdr.range = "HDR10"
    var cut = copy("1", width: 1920)
    cut.edition = "Director's Cut"
    XCTAssertEqual(MediaServerCopy.titles([hdr, cut, copy("2", width: 1920), copy("3", width: 1920, container: "mov,mp4")]),
                   ["4K · HDR10", "Director's Cut · 1080p", "1080p · MKV", "1080p · MOV"])
    XCTAssertEqual(MediaServerCopy.titles([copy("0", width: 0), copy("1", width: 0)]), ["MKV", "MKV · 2"])
    var lost = copy("0", width: 1920), dubbed = copy("1", width: 1920)
    lost.voices = [.init(id: "1", name: "LostFilm", language: "ru"), .init(id: "2", name: "Original", language: "en")]
    dubbed.voices = [.init(id: "1", name: "Дубляж", language: "ru"), .init(id: "2", name: "Original", language: "en")]
    XCTAssertEqual(MediaServerCopy.titles([lost, dubbed]), ["1080p · LostFilm", "1080p · Дубляж"])
  }

  func testAFilesSizeIsSaidOnlyBesideAnotherOfTheSameQualityAndLast() {
    var big = copy("0", width: 3840), small = copy("1", width: 3840), hd = copy("2", width: 1920)
    big.size = 60_000_000_000
    small.size = 20_000_000_000
    hd.size = 8_000_000_000
    let text = { (bytes: Int64) in bytes.formatted(.byteCount(style: .file)) }
    XCTAssertEqual(MediaServerCopy.notes([big, hd]), [nil, nil])
    XCTAssertEqual(MediaServerCopy.notes([big, small, hd]), [text(60_000_000_000), text(20_000_000_000), nil])
    big.range = "HDR10"
    XCTAssertEqual(MediaServerCopy.notes([big, small, hd]), [text(60_000_000_000), text(20_000_000_000), nil])
    big.range = nil
    big.voices = [.init(id: "1", name: "LostFilm", language: "ru")]
    XCTAssertEqual(MediaServerCopy.titles([big, small])[0], "4K · LostFilm · " + text(60_000_000_000))
  }

  func testAVersionsNameIsAnEditionOnlyWhenItSaysMoreThanThePicture() {
    XCTAssertNil(MediaServerCopy.edition(from: "2160p HDR", title: "Fight Club"))
    XCTAssertNil(MediaServerCopy.edition(from: "Fight Club (1999)", title: "Fight Club"))
    XCTAssertNil(MediaServerCopy.edition(from: "Show - S01E02 - 1080p", title: "Pilot"))
    XCTAssertEqual(MediaServerCopy.edition(from: "Director's Cut - 1080p", title: "Fight Club"), "Director's Cut")
  }

  func testOnlySmallerPicturesAreOffered() {
    var film = copy("0", width: 1920)
    film.bitrate = 18_000_000
    XCTAssertEqual(MediaServerQuality.steps(for: film).map(\.id), ["1080-10000", "720-4000", "480-1500"])
    film.width = 1280
    film.bitrate = 1_500_000
    XCTAssertEqual(MediaServerQuality.steps(for: film), [])
    var uhd = copy("1", width: 3840)
    uhd.bitrate = 40_000_000
    XCTAssertEqual(MediaServerQuality.fitting(uhd, maxLines: 720)?.id, "720-4000")
    XCTAssertNil(MediaServerQuality.fitting(uhd, maxLines: nil))
    XCTAssertNil(MediaServerQuality.fitting(film, maxLines: 720))
  }

  func testOnlyAPlexIDIsLookedUp() {
    XCTAssertNil(MediaServerIDs(imdb: nil, linkedTMDB: nil, plex: "603", isSeries: false).plex)
    XCTAssertEqual(MediaServerIDs(imdb: nil, linkedTMDB: nil, plex: "5D776825880197001ec967c6", isSeries: false).plex,
                   "5d776825880197001ec967c6")
  }
}
