//
//  JellyfinLibrary.swift
//  Piratic
//
//  A Jellyfin server's films and series (docs/providers/media-servers.md): the ids it files
//  them under, the files behind an item, a stream, and the reports it keeps a viewer's place by.
//  An Emby server's too: the same requests but for what `product` tells apart.
//

import CoreMediaServers
import Foundation
import KinoPubBackend
import os

extension JellyfinClient: MediaServerLibrary {
  struct LibraryPage: Decodable {
    let items: [LibraryItem]
    let total: Int?
    private enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
  }

  struct LibraryItem: Decodable {
    struct UserData: Decodable {
      let positionTicks: Int64?
      private enum CodingKeys: String, CodingKey { case positionTicks = "PlaybackPositionTicks" }
    }
    let id: String
    let name: String?
    let providerIDs: [String: String]?
    let season: Int?
    let episode: Int?
    let lastEpisode: Int?
    /// `Virtual`: an episode the server only knows of, with no file.
    let location: String?
    let userData: UserData?
    let mediaSources: [LibrarySource]?
    private enum CodingKeys: String, CodingKey {
      case id = "Id", name = "Name", providerIDs = "ProviderIds", season = "ParentIndexNumber", episode = "IndexNumber"
      case lastEpisode = "IndexNumberEnd", location = "LocationType", userData = "UserData", mediaSources = "MediaSources"
    }
  }

  struct LibrarySource: Decodable {
    struct Stream: Decodable {
      let index: Int
      let type: String?
      let codec: String?
      let codecTag: String?
      let language: String?
      let title: String?
      let isDefault: Bool?
      let isForced: Bool?
      let isCaptions: Bool?
      let isText: Bool?
      let width: Int?
      let height: Int?
      let bitDepth: Int?
      let range: String?
      private enum CodingKeys: String, CodingKey {
        case index = "Index", type = "Type", codec = "Codec", codecTag = "CodecTag", language = "Language", title = "Title"
        case isDefault = "IsDefault", isForced = "IsForced", isCaptions = "IsHearingImpaired"
        case isText = "IsTextSubtitleStream", width = "Width", height = "Height", bitDepth = "BitDepth"
        case range = "VideoRangeType"
      }
    }
    /// Emby keeps an opening and the credits as chapters of a kind of their own.
    struct Chapter: Decodable {
      let start: Int64?
      let marker: String?
      private enum CodingKeys: String, CodingKey { case start = "StartPositionTicks", marker = "MarkerType" }
    }
    let id: String?
    let name: String?
    /// The file's own; the version's `name` can say less.
    let path: String?
    let bitrate: Int?
    let size: Int64?
    let container: String?
    let ticks: Int64?
    let chapters: [Chapter]?
    let streams: [Stream]?
    let defaultAudio: Int?
    let supportsDirectPlay: Bool?
    let transcodingURL: String?
    private enum CodingKeys: String, CodingKey {
      case id = "Id", name = "Name", path = "Path", bitrate = "Bitrate", size = "Size", container = "Container", ticks = "RunTimeTicks", streams = "MediaStreams"
      case chapters = "Chapters"
      case defaultAudio = "DefaultAudioStreamIndex", supportsDirectPlay = "SupportsDirectPlay"
      case transcodingURL = "TranscodingUrl"
    }

    /// `IntroStart` … `IntroEnd`; `CreditsStart` has no end of its own and runs to the file's.
    var marks: [ExternalVideo.SkipMarks.Mark] {
      func place(_ marker: String) -> TimeInterval? {
        chapters?.first { $0.marker == marker }?.start.map(JellyfinClient.seconds)
      }
      var marks: [ExternalVideo.SkipMarks.Mark] = []
      if let start = place("IntroStart"), let end = place("IntroEnd"), end > start {
        marks.append(.init(kind: .intro, start: start, end: end))
      }
      if let start = place("CreditsStart"), let end = ticks.map(JellyfinClient.seconds), end > start {
        marks.append(.init(kind: .credits, start: start, end: end))
      }
      return marks
    }
  }

  func index(isSeries: Bool) async throws -> MediaServerIndex {
    var index = MediaServerIndex()
    let pageSize = 500
    var start = 0
    while start < 50_000 {
      let page: LibraryPage = try await get(["Items"], query: user([
        URLQueryItem(name: "Recursive", value: "true"),
        URLQueryItem(name: "IncludeItemTypes", value: isSeries ? "Series" : "Movie"),
        URLQueryItem(name: "Fields", value: "ProviderIds"),
        URLQueryItem(name: "EnableImages", value: "false"),
        URLQueryItem(name: "EnableUserData", value: "false"),
        URLQueryItem(name: "SortBy", value: "DateCreated"),
        URLQueryItem(name: "StartIndex", value: String(start)),
        URLQueryItem(name: "Limit", value: String(pageSize)),
      ]))
      for item in page.items {
        index.add(item.id, keys: (item.providerIDs ?? [:]).compactMap { MediaServerIDs.key(catalogue: $0.key, value: $0.value) })
      }
      start += pageSize
      if page.items.isEmpty || start >= (page.total ?? 0) { break }
    }
    return index
  }

  func episodes(ofSeries itemID: String) async throws -> [MediaServerEpisode] {
    let page: LibraryPage = try await get(["Shows", itemID, "Episodes"], query: user([
      URLQueryItem(name: "EnableImages", value: "false"),
      URLQueryItem(name: "EnableUserData", value: "false"),
      URLQueryItem(name: "IsMissing", value: "false"),
    ]))
    return page.items.compactMap { item in
      guard item.location != "Virtual", let season = item.season, let episode = item.episode else { return nil }
      return MediaServerEpisode(season: season, episode: episode, lastEpisode: item.lastEpisode, itemID: item.id)
    }
  }

  func copies(of itemID: String) async throws -> [MediaServerCopy] {
    copies(in: try await item(itemID))
  }

  private func item(_ itemID: String) async throws -> LibraryItem {
    // Emby has an item under its user alone.
    let path = product == .emby ? ["Users", userID ?? "", "Items", itemID] : ["Items", itemID]
    return try await get(path, query: user([]))
  }

  func copies(in item: LibraryItem) -> [MediaServerCopy] {
    (item.mediaSources ?? []).compactMap { source in
      guard let id = source.id else { return nil }
      let streams = source.streams ?? []
      let video = streams.first { $0.type == "Video" }
      let audio = streams.filter { $0.type == "Audio" }
      let subtitles = streams.filter { $0.type == "Subtitle" }
      let chosen = source.defaultAudio ?? audio.first { $0.isDefault == true }?.index
      var copy = MediaServerCopy(itemID: item.id, versionID: id)
      copy.container = source.container
      copy.videoCodec = video?.codec
      copy.videoTag = video?.codecTag
      copy.videoBitDepth = video?.bitDepth
      copy.width = video?.width ?? 0
      copy.height = video?.height ?? 0
      copy.range = Self.range(video?.range)
      copy.bitrate = source.bitrate
      copy.size = source.size
      copy.edition = MediaServerCopy.edition(from: source.name, title: item.name)
      copy.release = MediaServerCopy.release(from: source.path ?? source.name)
      copy.duration = source.ticks.map(Self.seconds)
      copy.voices = audio.map {
        MediaServerCopy.Voice(id: String($0.index), name: $0.title, language: Self.language($0.language),
                              codec: $0.codec, isDefault: $0.index == chosen)
      }
      copy.hasSubtitles = !subtitles.isEmpty
      // Text subtitles inside the file too: the server extracts them.
      copy.subtitles = subtitles.compactMap { stream in
        guard stream.isText == true, let language = Self.language(stream.language) else { return nil }
        let url = baseURL.appending(path: "Videos/\(item.id)/\(id)/Subtitles/\(stream.index)/0/Stream.srt")
        return MediaServerCopy.SubtitleFile(language: language, url: withToken(url), isForced: stream.isForced == true,
                                            isCaptions: stream.isCaptions == true)
      }
      copy.resumeAt = item.userData?.positionTicks.map(Self.seconds)
      return copy
    }
  }

  /// `VideoRangeType`: `SDR`, `HDR10`, `HDR10Plus`, `HLG`, `DOVI`, `DOVIWithHDR10`…
  private static func range(_ type: String?) -> String? {
    guard let type else { return nil }
    if type.hasPrefix("DOVI") { return "Dolby Vision" }
    return ["HDR10": "HDR10", "HDR10Plus": "HDR10+", "HLG": "HLG"][type]
  }

  private static func seconds(_ ticks: Int64) -> TimeInterval { TimeInterval(ticks) / 10_000_000 }

  private static func language(_ code: String?) -> String? {
    guard let code, !code.isEmpty, code.lowercased() != "und" else { return nil }
    let key = SubtitleTracks.languageKey(code)
    return key.isEmpty ? nil : key
  }

  private func user(_ query: [URLQueryItem]) -> [URLQueryItem] {
    guard let userID else { return query }
    return query + [URLQueryItem(name: "userId", value: userID)]
  }

  /// What AVPlayer opens itself, and what the server should repack the rest into.
  struct LibraryProfile: Encodable {
    struct Direct: Encodable {
      let Container = "mp4,m4v,mov", `Type` = "Video", VideoCodec = "h264,hevc", AudioCodec = "aac,ac3,eac3,mp3,alac"
    }
    struct Transcoding: Encodable {
      let Container = "mp4", `Type` = "Video", VideoCodec = "hevc,h264", AudioCodec = "aac,ac3,eac3", `Protocol` = "hls"
      let Context = "Streaming", MaxAudioChannels = "8", MinSegments = 2, BreakOnNonKeyFrames = true
      var MaxWidth: Int?
    }
    struct Condition: Encodable {
      let Condition: String, Property: String, Value: String
      let IsRequired = false
    }
    struct Codec: Encodable {
      let `Type` = "Video"
      /// Nil: whatever the codec.
      var Codec: String?
      let Conditions: [LibraryProfile.Condition]
    }
    let Name = "Piratic"
    var MaxStreamingBitrate = 400_000_000
    let DirectPlayProfiles: [Direct]
    var TranscodingProfiles = [Transcoding()]
    var CodecProfiles: [Codec]

    init(product: Product, direct: Bool) {
      // No Apple decoder takes 10-bit H.264.
      let depth = Codec(Codec: "h264", Conditions: [.init(Condition: "LessThanEqual", Property: "VideoBitDepth", Value: "8")])
      let tag = Codec(Codec: "hevc", Conditions: [.init(Condition: "EqualsAny", Property: "VideoCodecTag", Value: "hvc1|dvh1")])
      // Emby asks the tag of the file, not of its own stream: an MP4 under `hev1` was encoded
      // again as H.264. Told that no file plays as it is, it copies the picture under `hvc1`.
      let isRepacking = product == .emby && !direct
      DirectPlayProfiles = isRepacking ? [] : [Direct()]
      CodecProfiles = isRepacking ? [depth] : [tag, depth]
    }

    /// The server picks no smaller picture for a low bitrate by itself. Emby passes over a
    /// condition on the width and takes the transcoding profile's own limit.
    mutating func limit(to quality: MediaServerQuality, product: Product) {
      MaxStreamingBitrate = quality.bitrate
      if product == .emby {
        TranscodingProfiles = [Transcoding(MaxWidth: quality.width)]
      } else {
        CodecProfiles.append(Codec(Conditions: [.init(Condition: "LessThanEqual", Property: "Width",
                                                      Value: String(quality.width))]))
      }
    }
  }

  func open(_ copy: MediaServerCopy, voice: MediaServerCopy.Voice?, quality: MediaServerQuality?,
            subtitles _: [String]) async throws -> MediaServerStream {
    struct Body: Encodable {
      let UserId: String?
      let MediaSourceId: String
      let AudioStreamIndex: Int?
      let SubtitleStreamIndex = -1
      let IsPlayback = true
      let EnableDirectPlay: Bool
      let EnableDirectStream = true
      let EnableTranscoding = true
      let AllowVideoStreamCopy = true
      let AllowAudioStreamCopy = true
      let MaxStreamingBitrate: Int
      let DeviceProfile: LibraryProfile
    }
    struct Info: Decodable {
      let mediaSources: [LibrarySource]?
      let playSessionID: String?
      let errorCode: String?
      private enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources", playSessionID = "PlaySessionId", errorCode = "ErrorCode"
      }
    }
    let direct = quality == nil && copy.playsDirectly(voice: voice)
    var profile = LibraryProfile(product: product, direct: direct)
    if let quality { profile.limit(to: quality, product: product) }
    let info: Info = try await send(["Items", copy.itemID, "PlaybackInfo"], method: "POST",
                                    body: Body(UserId: userID, MediaSourceId: copy.versionID,
                                               AudioStreamIndex: voice.flatMap { Int($0.id) }, EnableDirectPlay: direct,
                                               MaxStreamingBitrate: profile.MaxStreamingBitrate, DeviceProfile: profile),
                                    query: user([]))
    if let code = info.errorCode, !code.isEmpty { throw ClientError.playback(code) }
    guard let source = info.mediaSources?.first(where: { $0.id == copy.versionID }) ?? info.mediaSources?.first else {
      throw ClientError.noStream
    }
    let session = info.playSessionID ?? UUID().uuidString
    func stream(_ url: URL, isHLS: Bool) -> MediaServerStream {
      MediaServerStream(url: url, isHLS: isHLS, itemID: copy.itemID, versionID: copy.versionID, sessionID: session)
    }
    if direct, source.supportsDirectPlay == true,
       var parts = URLComponents(url: baseURL.appending(path: "Videos/\(copy.itemID)/stream.mp4"), resolvingAgainstBaseURL: false) {
      parts.queryItems = [URLQueryItem(name: "static", value: "true"),
                          URLQueryItem(name: "mediaSourceId", value: copy.versionID),
                          URLQueryItem(name: "playSessionId", value: session)]
      if let url = parts.url { return stream(withToken(url), isHLS: false) }
    }
    guard let path = source.transcodingURL, let url = address(ofServerPath: path) else { throw ClientError.noStream }
    return stream(withToken(url), isHLS: true)
  }

  func fileAddress(of copy: MediaServerCopy) -> URL? {
    // The name's ending tells a player what it gets.
    let ending = copy.container?.lowercased().split(separator: ",").first.map { ".\($0)" } ?? ""
    var parts = URLComponents(url: baseURL.appending(path: "Videos/\(copy.itemID)/stream\(ending)"),
                              resolvingAgainstBaseURL: false)
    parts?.queryItems = [URLQueryItem(name: "static", value: "true"),
                         URLQueryItem(name: "mediaSourceId", value: copy.versionID)]
    return parts?.url.map(withToken)
  }

  /// The sessions Emby was told of.
  private static let started = OSAllocatedUnfairLock(initialState: Set<String>())

  func report(_ stream: MediaServerStream, state: ExternalVideo.Session.State, seconds: TimeInterval?,
              duration: TimeInterval?) async {
    struct Body: Encodable {
      let ItemId: String
      let MediaSourceId: String
      let PlaySessionId: String
      let PositionTicks: Int64
      let IsPaused: Bool
      let CanSeek = true
      let PlayMethod: String
    }
    if let seconds, MediaServerReports.isEnabled {
      let body = try? JSONEncoder().encode(Body(ItemId: stream.itemID, MediaSourceId: stream.versionID,
                                                PlaySessionId: stream.sessionID,
                                                PositionTicks: Int64(max(seconds, 0) * 10_000_000),
                                                IsPaused: state == .paused,
                                                PlayMethod: stream.isHLS ? "Transcode" : "DirectPlay"))
      // Without a start Emby keeps the place but not the date: the title has no turn in its
      // own Continue Watching.
      if product == .emby, Self.started.withLock({ $0.insert(stream.sessionID).inserted }) {
        do {
          try await sendRaw(["Sessions", "Playing"], method: "POST", body: body)
        } catch {
          // Said again with the next report.
          Self.started.withLock { _ = $0.remove(stream.sessionID) }
        }
      }
      _ = try? await sendRaw(state == .stopped ? ["Sessions", "Playing", "Stopped"] : ["Sessions", "Playing", "Progress"],
                             method: "POST", body: body)
    } else if stream.isHLS, state != .stopped {
      // Keeps a paused stream's session without saying where the viewer is.
      _ = try? await sendRaw(["Sessions", "Playing", "Ping"], method: "POST", body: nil,
                             query: [URLQueryItem(name: "playSessionId", value: stream.sessionID)])
    }
    if state == .stopped { Self.started.withLock { _ = $0.remove(stream.sessionID) } }
    if stream.isHLS, state == .stopped {
      _ = try? await sendRaw(["Videos", "ActiveEncodings"], method: "DELETE", body: nil,
                             query: [URLQueryItem(name: "DeviceId", value: callingDeviceID),
                                     URLQueryItem(name: "PlaySessionId", value: stream.sessionID)])
    }
  }

  struct SkipPage: Decodable {
    struct Segment: Decodable {
      let type: String?
      let start: Int64?
      let end: Int64?
      private enum CodingKeys: String, CodingKey { case type = "Type", start = "StartTicks", end = "EndTicks" }
    }
    let items: [Segment]
    private enum CodingKeys: String, CodingKey { case items = "Items" }

    /// `Commercial` and `Unknown` are left out: the player has no such parts.
    var marks: [ExternalVideo.SkipMarks.Mark] {
      items.compactMap { segment in
        let kind: ExternalVideo.SkipMarks.Mark.Kind
        switch segment.type {
        case "Intro": kind = .intro
        case "Recap": kind = .recap
        case "Outro": kind = .credits
        case "Preview": kind = .preview
        default: return nil
        }
        guard let start = segment.start, let end = segment.end else { return nil }
        return .init(kind: kind, start: JellyfinClient.seconds(start), end: JellyfinClient.seconds(end))
      }
    }
  }

  /// Jellyfin since 10.10; an older server answers 404, and nothing is found without a plugin there.
  func skipMarks(of itemID: String) async throws -> [ExternalVideo.SkipMarks.Mark] {
    if product == .emby {
      // Of several files nothing says here which one is playing.
      let sources = try await item(itemID).mediaSources ?? []
      return sources.count == 1 ? sources[0].marks : []
    }
    let page: SkipPage = try await get(["MediaSegments", itemID])
    return page.marks
  }

  func setWatched(_ watched: Bool, itemID: String) async throws {
    let method = watched ? "POST" : "DELETE"
    do {
      try await sendRaw(["UserPlayedItems", itemID], method: method, body: nil, query: user([]))
    } catch ClientError.http(404) {
      // Before 10.9, as with favourites.
      guard let userID else { throw ClientError.http(404) }
      try await sendRaw(["Users", userID, "PlayedItems", itemID], method: method, body: nil)
    }
  }
}
