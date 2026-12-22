//
//  WarmPlaybackCacheTests.swift
//  PiraticTests
//
//  Immediate re-open of the same item/episode/version reuses resolved stream URLs;
//  TTL, a different item, a version/source switch and a playback error do not.
//

import XCTest
import KinoPubBackend
@testable import Piratic

@MainActor
final class WarmPlaybackCacheTests: XCTestCase {

  private var cache: WarmPlaybackCache!
  private let now = Date(timeIntervalSince1970: 1_000_000)

  override func setUp() async throws {
    cache = WarmPlaybackCache()
  }

  override func tearDown() async throws {
    cache.clear()
    WarmPlaybackCache.shared.clear()
  }

  // MARK: - Hit

  func testImmediateReopenOfTheSameEpisodeHits() {
    let episode = Self.episode(id: 42, titleID: 7, season: 2, number: 5,
                               url: "https://cdn.example/42.m3u8")
    cache.retain(item: episode, playhead: 184, now: now)

    let hit = cache.peek(matching: episode, now: now.addingTimeInterval(5))
    XCTAssertEqual(hit?.identity.playableID, 42)
    XCTAssertEqual(hit?.playhead, 184)
    XCTAssertTrue(hit?.item.files.hasPlayableURLs == true)

    let consumed = cache.consume(matching: episode, now: now.addingTimeInterval(6))
    XCTAssertEqual(consumed?.playhead, 184)
    XCTAssertNil(cache.peek(matching: episode, now: now.addingTimeInterval(7)),
                 "a consumed entry is not reused a second time")
  }

  func testCardPeekMatchesTheEpisodeTheCardWouldPlay() {
    let episode = Self.episode(id: 42, titleID: 7, season: 2, number: 5,
                               url: "https://cdn.example/42.m3u8")
    cache.retain(item: episode, playhead: 12, now: now)
    let hit = cache.peek(titleID: 7, playableID: 99, season: 2, video: 5, now: now)
    XCTAssertEqual(hit?.identity.playableID, 42)
    XCTAssertNil(cache.peek(titleID: 7, playableID: 99, season: 2, video: 6, now: now),
                 "another episode of the same show misses")
  }

  func testAnIncomingItemWithoutLinksStillHits() {
    let filled = Self.episode(id: 42, titleID: 7, season: 1, number: 1,
                              url: "https://cdn.example/42.m3u8")
    let bare = Self.episode(id: 42, titleID: 7, season: 1, number: 1, url: "")
    cache.retain(item: filled, playhead: 30, now: now)
    XCTAssertNotNil(cache.peek(matching: bare, now: now),
                    "a card's unresolved copy is the same episode")
  }

  // MARK: - TTL

  func testExpiredEntryIsDropped() {
    let episode = Self.episode(id: 1, titleID: 1, season: 1, number: 1,
                               url: "https://cdn.example/1.m3u8")
    cache.retain(item: episode, playhead: 10, now: now)
    XCTAssertNotNil(cache.peek(matching: episode, now: now.addingTimeInterval(WarmPlaybackCache.ttl - 1)))
    XCTAssertNil(cache.peek(matching: episode, now: now.addingTimeInterval(WarmPlaybackCache.ttl + 1)))
    XCTAssertFalse(cache.hasEntry, "expiry forgets the entry so a later play cannot revive it")
  }

  // MARK: - Invalidation

  func testADifferentItemMissesAndClears() {
    let first = Self.episode(id: 1, titleID: 10, season: 1, number: 1,
                             url: "https://cdn.example/1.m3u8")
    let other = Self.episode(id: 2, titleID: 10, season: 1, number: 2,
                             url: "https://cdn.example/2.m3u8")
    cache.retain(item: first, playhead: 40, now: now)
    XCTAssertNil(cache.consume(matching: other, now: now))
    XCTAssertFalse(cache.hasEntry)
  }

  func testADifferentVersionMisses() {
    let fps24 = Self.variant(id: 100, mediaID: 50, number: 1, url: "https://cdn.example/24.m3u8")
    let fps48 = Self.variant(id: 101, mediaID: 50, number: 2, url: "https://cdn.example/48.m3u8")
    cache.retain(item: fps24, playhead: 90, now: now)
    XCTAssertNil(cache.peek(matching: fps48, now: now))
    XCTAssertTrue(cache.hasEntry, "the 24 fps session stays until a 48 fps play starts")
    XCTAssertNil(cache.consume(matching: fps48, now: now))
    XCTAssertFalse(cache.hasEntry)
  }

  func testADifferentSourceMisses() {
    let kinopub = Self.episode(id: 8, titleID: 3, season: 1, number: 1,
                               url: "https://cdn.example/kino.m3u8")
    let filmix = ExternalVideo(titleID: 3, titleName: "Film", name: nil,
                               streamURL: URL(string: "https://filmix.example/x.m3u8")!,
                               userAgent: nil, sourceKey: "filmix")
    cache.retain(item: kinopub, playhead: 20, now: now)
    XCTAssertNil(cache.peek(matching: filmix, now: now))
  }

  func testAnExternalStreamHitsOnTheSameSource() {
    let filmix = ExternalVideo(titleID: 3, titleName: "Film", name: nil,
                               streamURL: URL(string: "https://filmix.example/x.m3u8")!,
                               userAgent: nil, sourceKey: "filmix")
    cache.retain(item: filmix, playhead: 44, now: now)
    XCTAssertEqual(cache.peek(matching: filmix, now: now)?.playhead, 44)
    let soap = ExternalVideo(titleID: 3, titleName: "Film", name: nil,
                             streamURL: URL(string: "https://soap.example/y.m3u8")!,
                             userAgent: nil, sourceKey: "soap4me")
    XCTAssertNil(cache.peek(matching: soap, now: now))
  }

  func testClearDropsTheSession() {
    let episode = Self.episode(id: 1, titleID: 1, season: 1, number: 1,
                               url: "https://cdn.example/1.m3u8")
    cache.retain(item: episode, playhead: 5, now: now)
    cache.clear()
    XCTAssertNil(cache.peek(matching: episode, now: now))
  }

  func testNothingPlayableIsNotRetained() {
    let bare = Self.episode(id: 1, titleID: 1, season: 1, number: 1, url: "")
    cache.retain(item: bare, playhead: 0, now: now)
    XCTAssertFalse(cache.hasEntry)
  }

  /// Credits: the card's Play goes to the next episode, a film asks where to start.
  func testAWatchedOneIsNotRetained() {
    let episode = Self.episode(id: 1, titleID: 1, season: 1, number: 1,
                               url: "https://cdn.example/1.m3u8")
    cache.retain(item: episode, playhead: 800, duration: 1_000, now: now)
    XCTAssertTrue(cache.hasEntry)
    cache.retain(item: episode, playhead: 850, duration: 1_000, now: now)
    XCTAssertFalse(cache.hasEntry)
  }

  // MARK: - Fixtures

  private static func file(_ url: String) -> FileInfo {
    FileInfo(codec: "h264", w: 1920, h: 1080, quality: "1080p", qualityID: 3,
             url: URLInfo(http: "", hls: "", hls4: url, hls2: ""))
  }

  private static func episode(id: Int, titleID: Int, season: Int, number: Int,
                              url: String) -> Episode {
    Episode(id: id, title: "E\(number)", thumbnail: "", duration: 1_500, tracks: 1,
            number: number, ac3: 0, audios: [], watched: 0,
            watching: EpisodeWatching(status: 0, time: 0),
            subtitles: [], files: url.isEmpty ? [] : [file(url)])
      .stamped(season: season, mediaId: titleID, seriesTitle: "Show")
  }

  private static func variant(id: Int, mediaID: Int, number: Int, url: String) -> PlaybackVariant {
    // `Video`'s memberwise init is internal to KinoPubBackend; decode the public payload.
    let json = """
    {"id":\(id),"title":"\(number == 1 ? "24" : "48") fps","thumbnail":"",\
    "duration":7200,"tracks":1,"number":\(number),"ac3":0,"audios":[],"watched":0,\
    "watching":{"status":0,"time":0},"subtitles":[],\
    "files":[{"codec":"h264","w":1920,"h":1080,"quality":"1080p","quality_id":3,\
    "url":{"http":"","hls":"","hls4":"\(url)","hls2":""}}]}
    """
    let video = try! JSONDecoder().decode(Video.self, from: Data(json.utf8))
    return PlaybackVariant(video: video, mediaId: mediaID, movieTitle: "Film")
  }
}
