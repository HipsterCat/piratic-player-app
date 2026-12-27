//
//  JellyfinLiveTV.swift
//  Piratic
//
//  A Jellyfin or Emby server as a TV source: its Live TV channels, their guide, and a playable
//  stream for one channel. Sign-in and the requests are `ProviderJellyfin`'s.
//
//  `/LiveTv/Channels` and `/LiveTv/Programs` list the guide, and `POST /Items/{id}/PlaybackInfo`
//  with `AutoOpenLiveStream` opens a tuner and answers with the HLS `TranscodingUrl` (or a
//  direct HLS path).
//

import FeatureLiveTVCore
import Foundation
import ProviderJellyfin

extension JellyfinClient.ClientError: @retroactive LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .http(let code): String(format: "TVSource_Error_HTTP".localized, code)
    case .wrongCredentials: "TVSource_Error_Credentials".localized
    case .quickConnectDisabled: "TVSource_Error_QuickConnectOff".localized
    case .noStream: "TVSource_Error_NoStream".localized
    case .notJellyfin: "TVSource_Error_NotJellyfin".localized
    case .playback("NotAllowed"): "TVSource_Error_NotAllowed".localized
    case .playback(let code): String(format: "TVSource_Error_Playback".localized, code)
    }
  }
}

extension JellyfinClient {
  /// `jellyfin.local:8096` or a full URL: an address the way people type it.
  static func serverURL(from text: String) -> URL? {
    var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return nil }
    if !value.contains("://") { value = "http://" + value }
    while value.hasSuffix("/") { value.removeLast() }
    guard let url = URL(string: value), url.hasPlausibleHost else { return nil }
    return url
  }

  // MARK: - Live TV

  struct Channel: Decodable, Sendable {
    let id: String
    let name: String
    let number: String?
    let imageTags: [String: String]?
    let currentProgram: Program?
    private enum CodingKeys: String, CodingKey {
      case id = "Id", name = "Name", number = "ChannelNumber", imageTags = "ImageTags", currentProgram = "CurrentProgram"
    }
  }

  struct Program: Decodable, Sendable {
    let name: String?
    let channelID: String?
    let start: String?
    let end: String?
    let overview: String?
    let isLive: Bool?
    private enum CodingKeys: String, CodingKey {
      case name = "Name", channelID = "ChannelId", start = "StartDate", end = "EndDate", overview = "Overview", isLive = "IsLive"
    }
  }

  private struct Page<Item: Decodable>: Decodable {
    let items: [Item]
    private enum CodingKeys: String, CodingKey { case items = "Items" }
  }

  func channels() async throws -> [Channel] {
    var query = [URLQueryItem(name: "EnableImages", value: "true"),
                 URLQueryItem(name: "SortBy", value: "SortName")]
    if let userID { query.append(URLQueryItem(name: "UserId", value: userID)) }
    let page: Page<Channel> = try await get(["LiveTv", "Channels"], query: query)
    return page.items
  }

  func logoURL(for channel: Channel) -> URL? {
    guard let tag = channel.imageTags?["Primary"] else { return nil }
    var parts = URLComponents(url: baseURL.appending(path: "Items/\(channel.id)/Images/Primary"),
                              resolvingAgainstBaseURL: false)
    parts?.queryItems = [URLQueryItem(name: "tag", value: tag), URLQueryItem(name: "maxWidth", value: "480")]
    return parts?.url
  }

  /// Each channel's programmes around now, by Jellyfin channel id.
  func programmes(from: Date, to: Date) async throws -> [String: [EPGProgram]] {
    let iso = ISO8601DateFormatter()
    var query = [URLQueryItem(name: "MinEndDate", value: iso.string(from: from)),
                 URLQueryItem(name: "MaxStartDate", value: iso.string(from: to)),
                 URLQueryItem(name: "SortBy", value: "StartDate"),
                 URLQueryItem(name: "Fields", value: "Overview")]
    if let userID { query.append(URLQueryItem(name: "UserId", value: userID)) }
    let page: Page<Program> = try await get(["LiveTv", "Programs"], query: query)
    var result: [String: [EPGProgram]] = [:]
    for program in page.items {
      guard let channel = program.channelID, let title = program.name,
            let start = program.start.flatMap(Self.date), let stop = program.end.flatMap(Self.date),
            stop > start else { continue }
      result[channel, default: []].append(EPGProgram(title: title, start: start, stop: stop,
                                                     live: program.isLive, summary: program.overview))
    }
    return result
  }

  /// An open tuner: the stream, and the ids the session reports and the close name.
  struct LiveStream: Sendable {
    let url: URL
    let itemID: String
    let playSessionID: String?
    let mediaSourceID: String?
    let liveStreamID: String?
    let isTranscoding: Bool
  }

  private struct DeviceProfile: Encodable {
    struct DirectPlay: Encodable { let Container: String; let AudioCodec: String; let VideoCodec: String; let `Type` = "Video" }
    struct Transcoding: Encodable {
      let Container = "ts"; let `Type` = "Video"; let VideoCodec = "hevc,h264"
      let AudioCodec = "aac,ac3,eac3,mp3"; let `Protocol` = "hls"; let Context = "Streaming"
      let BreakOnNonKeyFrames = true
    }
    let Name = "Piratic Live TV"
    let MaxStreamingBitrate = 120_000_000
    let DirectPlayProfiles = [DirectPlay(Container: "hls,mp4,m4v,mov,ts,mpegts", AudioCodec: "aac,ac3,eac3,mp3",
                                         VideoCodec: "h264,hevc")]
    let TranscodingProfiles = [Transcoding()]
  }

  private struct MediaSource: Decodable {
    let id: String?
    let path: String?
    let container: String?
    let transcodingURL: String?
    let liveStreamID: String?
    let requiresOpening: Bool?
    let openToken: String?
    private enum CodingKeys: String, CodingKey {
      case id = "Id", path = "Path", container = "Container", transcodingURL = "TranscodingUrl"
      case liveStreamID = "LiveStreamId", requiresOpening = "RequiresOpening", openToken = "OpenToken"
    }
  }

  /// Opens the channel's tuner (`PlaybackInfo` with `AutoOpenLiveStream`; a source that
  /// still `RequiresOpening` goes through `/LiveStreams/Open` with its token, as Plozz
  /// does) and answers with a stream AVPlayer plays: the server's HLS transcode (remuxed
  /// when the codecs allow), or the channel's own HLS when the server passes it through.
  func openStream(channelID: String) async throws -> LiveStream {
    struct Body: Encodable {
      let UserId: String?
      let IsPlayback = true
      let AutoOpenLiveStream = true
      let EnableDirectPlay = true
      let EnableDirectStream = true
      let EnableTranscoding = true
      let AllowVideoStreamCopy = true
      let AllowAudioStreamCopy = true
      let MaxStreamingBitrate = 120_000_000
      let DeviceProfile: JellyfinClient.DeviceProfile
    }
    struct Info: Decodable {
      let mediaSources: [MediaSource]?
      let playSessionID: String?
      let errorCode: String?
      private enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources", playSessionID = "PlaySessionId", errorCode = "ErrorCode"
      }
    }
    struct OpenBody: Encodable {
      let OpenToken: String
      let UserId: String?
      let PlaySessionId: String?
      let ItemId: String
      let DeviceProfile: JellyfinClient.DeviceProfile
    }
    struct Opened: Decodable {
      let mediaSource: MediaSource?
      private enum CodingKeys: String, CodingKey { case mediaSource = "MediaSource" }
    }
    var query: [URLQueryItem] = []
    if let userID { query.append(URLQueryItem(name: "UserId", value: userID)) }
    let info: Info = try await send(["Items", channelID, "PlaybackInfo"], method: "POST",
                                    body: Body(UserId: userID, DeviceProfile: DeviceProfile()), query: query)
    if let code = info.errorCode, !code.isEmpty { throw ClientError.playback(code) }
    guard var source = info.mediaSources?.first else { throw ClientError.noStream }
    if source.requiresOpening == true, source.liveStreamID == nil, let token = source.openToken {
      let opened: Opened = try await send(["LiveStreams", "Open"], method: "POST",
                                          body: OpenBody(OpenToken: token, UserId: userID,
                                                         PlaySessionId: info.playSessionID, ItemId: channelID,
                                                         DeviceProfile: DeviceProfile()),
                                          query: query)
      if let fresh = opened.mediaSource { source = fresh }
    }
    func stream(_ url: URL, transcoding: Bool) -> LiveStream {
      LiveStream(url: url, itemID: channelID, playSessionID: info.playSessionID, mediaSourceID: source.id,
                 liveStreamID: source.liveStreamID, isTranscoding: transcoding)
    }
    if let transcoding = source.transcodingURL, let url = address(ofServerPath: transcoding) {
      return stream(withToken(url), transcoding: true)
    }
    if let path = source.path, let url = URL(string: path), ["http", "https"].contains(url.scheme?.lowercased()),
       source.container?.lowercased() == "hls" || url.pathExtension.lowercased() == "m3u8" {
      return stream(url, transcoding: false)
    }
    // Nothing playable, but a tuner may already be held: free it before giving up.
    if source.liveStreamID != nil { await close(stream(baseURL, transcoding: false), seconds: 0) }
    throw ClientError.noStream
  }

  private struct PlaybackReport: Encodable {
    let ItemId: String
    let MediaSourceId: String?
    let PlaySessionId: String?
    let LiveStreamId: String?
    let PositionTicks: Int64
    let IsPaused: Bool
    let PlayMethod: String
  }

  private func report(_ stream: LiveStream, seconds: TimeInterval) -> PlaybackReport {
    PlaybackReport(ItemId: stream.itemID, MediaSourceId: stream.mediaSourceID, PlaySessionId: stream.playSessionID,
                   LiveStreamId: stream.liveStreamID, PositionTicks: Int64(max(seconds, 0) * 10_000_000),
                   IsPaused: false, PlayMethod: stream.isTranscoding ? "Transcode" : "DirectStream")
  }

  /// `/Sessions/Playing` once, then `/Progress`: the server's dashboard shows the play,
  /// and the session is not reaped as idle.
  func reportPlaying(_ stream: LiveStream, seconds: TimeInterval, first: Bool) async {
    let path = first ? ["Sessions", "Playing"] : ["Sessions", "Playing", "Progress"]
    _ = try? await sendRaw(path, method: "POST", body: try? JSONEncoder().encode(report(stream, seconds: seconds)))
  }

  /// Stops the session and closes the tuner: `Stopped`, `LiveStreams/Close`, and the
  /// transcode's encoding (strimr and Plozz do the same; a tuner left open stays held).
  func close(_ stream: LiveStream, seconds: TimeInterval) async {
    _ = try? await sendRaw(["Sessions", "Playing", "Stopped"], method: "POST",
                           body: try? JSONEncoder().encode(report(stream, seconds: seconds)))
    if let liveStreamID = stream.liveStreamID {
      _ = try? await sendRaw(["LiveStreams", "Close"], method: "POST", body: nil,
                             query: [URLQueryItem(name: "LiveStreamId", value: liveStreamID)])
    }
    if stream.isTranscoding, let playSession = stream.playSessionID {
      _ = try? await sendRaw(["Videos", "ActiveEncodings"], method: "DELETE", body: nil,
                             query: [URLQueryItem(name: "DeviceId", value: callingDeviceID),
                                     URLQueryItem(name: "PlaySessionId", value: playSession)])
    }
  }
}
