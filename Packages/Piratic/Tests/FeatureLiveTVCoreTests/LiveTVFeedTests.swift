//
//  LiveTVFeedTests.swift
//  FeatureLiveTVCoreTests
//

import XCTest
@testable import FeatureLiveTVCore
@testable import ProviderJellyfin
@testable import ProviderPlex

final class LiveTVFeedTests: XCTestCase {
  private let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

  func testPlaylistChannels() async throws {
    StubProtocol.reset(answer: Data("""
    #EXTM3U url-tvg="https://a.example/epg.xml"
    #EXTINF:-1 tvg-id="one" group-title="News",One
    https://a.example/1.m3u8
    #EXTINF:-1,One again
    https://a.example/1.m3u8
    """.utf8))
    var feed = LiveTVFeed(id: id, kind: .playlist(URL(string: "https://a.example/list.m3u")!, guide: nil))
    feed.session = StubProtocol.session
    let loaded = try await feed.channels()
    XCTAssertEqual(loaded.channels.map(\.channel.title), ["One"], "one stream is one channel")
    XCTAssertEqual(loaded.channels[0].origin.group, "News")
    XCTAssertEqual(loaded.playlistGuide?.absoluteString, "https://a.example/epg.xml")
    // Kept on disk and in the history of channels: the id may not change between builds.
    XCTAssertEqual(loaded.channels[0].channel.id, LiveTVFeed.channelID(source: id, key: "https://a.example/1.m3u8"))
    XCTAssertEqual(LiveTVFeed.channelID(source: id, key: "a"), -4694615284326566)
  }

  func testPlexChannelsAndGuide() async throws {
    let now = Date(timeIntervalSince1970: 1_000_000)
    StubProtocol.reset(answer: nil, answers: [
      "/livetv/dvrs": Data(#"{"MediaContainer":{"Dvr":[{"key":"157","lineup":"lineup://tv.plex.providers.epg.cloud/x"}]}}"#.utf8),
      "/media/providers": Data(#"{"MediaContainer":{"MediaProvider":[{"identifier":"tv.plex.providers.epg.cloud:157","Feature":[{"type":"grid","key":"/tv.plex.providers.epg.cloud:157/grid"}]}]}}"#.utf8),
      "/tv.plex.providers.epg.cloud:157/lineups/dvr/channels":
        Data(#"{"MediaContainer":{"Channel":[{"identifier":"c1","title":"News","channelVcn":7}]}}"#.utf8),
      "/tv.plex.providers.epg.cloud:157/grid":
        Data(#"{"MediaContainer":{"Metadata":[{"grandparentTitle":"Show","title":"Pilot","Media":[{"channelIdentifier":"c1","beginsAt":"999000","endsAt":1001000,"premiere":"1"}]}]}}"#.utf8)
    ])
    var client = PlexServerClient(baseURL: URL(string: "https://plex.example:32400")!, token: "t")
    client.session = StubProtocol.session
    let feed = LiveTVFeed(id: id, kind: .plex(client))
    let loaded = try await feed.channels()
    let entry = try XCTUnwrap(loaded.channels.first)
    XCTAssertEqual(entry.channel.title, "News")
    XCTAssertEqual(entry.channel.name, "7")
    XCTAssertLessThan(entry.channel.id, 0)
    XCTAssertEqual(entry.origin.dvrKey, "157")
    let programme = await feed.guide(of: loaded, now: now)[entry.channel.id]?.live(at: now)
    XCTAssertEqual(programme?.title, "Show — Pilot")
    XCTAssertEqual(programme?.isLiveBroadcast, true)
  }

  func testJellyfinChannelsGuideAndTuner() async throws {
    let now = ISO8601DateFormatter().date(from: "2026-12-27T12:00:00Z")!
    StubProtocol.reset(answer: Data("{}".utf8), answers: [
      "/LiveTv/Channels": Data(#"{"Items":[{"Id":"j1","Name":"News","ChannelNumber":"7","ImageTags":{"Primary":"tag"}}]}"#.utf8),
      "/LiveTv/Programs": Data(#"{"Items":[{"Name":"Weather","ChannelId":"j1","StartDate":"2026-12-27T11:30:00.0000000Z","EndDate":"2026-12-27T12:30:00.0000000Z"}]}"#.utf8),
      "/Items/j1/PlaybackInfo": Data(#"{"PlaySessionId":"p","MediaSources":[{"Id":"m","TranscodingUrl":"/videos/j1/live.m3u8","LiveStreamId":"l"}]}"#.utf8)
    ])
    var client = JellyfinClient(baseURL: URL(string: "https://jf.example")!, token: "t", userID: "u")
    client.session = StubProtocol.session
    let feed = LiveTVFeed(id: id, kind: .jellyfin(client))
    let loaded = try await feed.channels()
    let entry = try XCTUnwrap(loaded.channels.first)
    XCTAssertEqual(entry.channel.logo, "https://jf.example/Items/j1/Images/Primary?tag=tag&maxWidth=480")
    let guide = await feed.guide(of: loaded, now: now)
    XCTAssertEqual(guide[entry.channel.id]?.map(\.title), ["Weather"])

    let tuner = try await feed.open(entry.origin)
    XCTAssertEqual(tuner.url.absoluteString, "https://jf.example/videos/j1/live.m3u8?ApiKey=t")
    await tuner.close()
    let paths = StubProtocol.requests.compactMap { URL(string: $0)?.path }
    XCTAssertEqual(Array(paths.suffix(3)), ["/Sessions/Playing/Stopped", "/LiveStreams/Close", "/Videos/ActiveEncodings"])
  }
}
