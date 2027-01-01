import CoreMediaServers
import CoreModels
import Foundation
import PiraticMedia

/// A Plex server's films and series (docs/providers/media-servers.md): the ids it files them
/// under, the files behind an item, a stream, and the reports Plex keeps a viewer's place by.
extension PlexServerClient: MediaServerLibrary {
  /// Every film or show with its catalogue ids, read once in pages: Plex has no lookup by a
  /// TMDB or IMDb id that every version of the server answers.
  public func index(isSeries: Bool) async throws -> MediaServerIndex {
    let sections = try await json("library/sections")
    let kind = isSeries ? "show" : "movie"
    var index = MediaServerIndex()
    for section in Self.dictionaries(sections["Directory"]) where Self.string(section["type"]) == kind {
      guard let key = Self.string(section["key"]) else { continue }
      let pageSize = 500
      var start = 0
      while start < 50_000 {
        let page = try await json("library/sections/\(key)/all", query: [
          URLQueryItem(name: "type", value: isSeries ? "2" : "1"),
          URLQueryItem(name: "includeGuids", value: "1"),
          URLQueryItem(name: "excludeElements", value: "Media,Image,Genre,Country,Director,Writer,Role,Collection"),
          URLQueryItem(name: "excludeFields", value: "summary,tagline"),
          URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
          URLQueryItem(name: "X-Plex-Container-Size", value: String(pageSize)),
        ])
        let items = Self.dictionaries(page["Metadata"])
        for item in items {
          guard let id = Self.string(item["ratingKey"]) else { continue }
          index.add(id, keys: Self.catalogueKeys(item))
        }
        start += pageSize
        let total = Self.double(page["totalSize"]).map(Int.init) ?? 0
        if items.isEmpty || start >= total { break }
      }
    }
    return index
  }

  /// By Plex's own id, which its present agents file every title under. A library on the old
  /// agents has none, and the catalogues' ids are not looked up here (checked on 1.43).
  public func lookup(_ ids: MediaServerIDs) async throws -> [String] {
    guard let plex = ids.plex else { return [] }
    let answer = try await json("library/all", query: [
      URLQueryItem(name: "type", value: ids.isSeries ? "2" : "1"),
      URLQueryItem(name: "guid", value: "plex://\(ids.isSeries ? "show" : "movie")/\(plex)"),
    ])
    return Self.items(in: answer, withPlexID: plex)
  }

  /// Only items that do carry the id: a server that ignores the filter answers with everything.
  static func items(in answer: [String: Any], withPlexID plex: String) -> [String] {
    dictionaries(answer["Metadata"]).filter { string($0["guid"])?.hasSuffix("/\(plex)") == true }
      .compactMap { string($0["ratingKey"]) }
  }

  /// `Guid: [{id: "tmdb://550"}, …]`; a library still on the old agents names one catalogue in
  /// the item's own `guid` («com.plexapp.agents.imdb://tt0137523?lang=en»).
  static func catalogueKeys(_ item: [String: Any]) -> [String] {
    let guids = dictionaries(item["Guid"]).compactMap { string($0["id"]) } + [string(item["guid"])].compactMap { $0 }
    return guids.compactMap { guid in
      guard let split = guid.range(of: "://") else { return nil }
      let catalogue = guid[..<split.lowerBound].split(separator: ".").last.map(String.init) ?? ""
      let value = guid[split.upperBound...].prefix { $0 != "?" && $0 != "/" }
      return MediaServerIDs.key(catalogue: catalogue, value: String(value))
    }
  }

  public func episodes(ofSeries itemID: String) async throws -> [MediaServerEpisode] {
    let leaves = try await json("library/metadata/\(itemID)/allLeaves", query: [
      URLQueryItem(name: "excludeElements", value: "Media,Image,Director,Writer,Role,Guid"),
      URLQueryItem(name: "excludeFields", value: "summary"),
    ])
    return Self.dictionaries(leaves["Metadata"]).compactMap { item in
      guard let id = Self.string(item["ratingKey"]),
            let season = Self.double(item["parentIndex"]), let episode = Self.double(item["index"]) else { return nil }
      return MediaServerEpisode(season: Int(season), episode: Int(episode), itemID: id)
    }
  }

  /// A connection to a Plex server now and then hangs before its first byte while the next one
  /// answers at once. Together no longer than one ordinary request.
  static let fileWaits: [TimeInterval] = [5, 5, 10]

  public func copies(of itemID: String) async throws -> [MediaServerCopy] {
    // The file alone: with the cast and the pictures the answer is several times as long.
    let answer = try await json("library/metadata/\(itemID)", query: [
      URLQueryItem(name: "excludeElements", value: "Image,Genre,Country,Director,Writer,Producer,Role,Collection,Similar,Guid,Rating,Field,UltraBlurColors"),
      URLQueryItem(name: "excludeFields", value: "summary,tagline"),
    ], waits: Self.fileWaits)
    guard let item = Self.dictionaries(answer["Metadata"]).first else { return [] }
    return copies(in: item, itemID: itemID)
  }

  func copies(in item: [String: Any], itemID: String) -> [MediaServerCopy] {
    let resume = Self.double(item["viewOffset"]).map { $0 / 1000 }
    return Self.dictionaries(item["Media"]).enumerated().compactMap { index, media in
      // A film cut into «CD1», «CD2» would end halfway: the player opens one file.
      let parts = Self.dictionaries(media["Part"])
      guard parts.count == 1, let part = parts.first, let path = Self.string(part["key"]) else { return nil }
      let streams = Self.dictionaries(part["Stream"])
      func all(_ type: String) -> [[String: Any]] { streams.filter { Self.string($0["streamType"]) == type } }
      let video = all("1").first
      let audio = all("2")
      let picked = audio.contains { Self.flag($0["selected"]) }
      let subtitles = all("3")
      var copy = MediaServerCopy(itemID: itemID, versionID: String(index))
      copy.partID = Self.string(part["id"])
      copy.partPath = path
      copy.container = Self.string(part["container"] ?? media["container"])
      copy.videoCodec = Self.string(video?["codec"] ?? media["videoCodec"])
      copy.videoTag = Self.string(video?["codecID"])
      copy.videoBitDepth = Self.double(video?["bitDepth"]).map(Int.init)
      copy.width = Self.double(media["width"] ?? video?["width"]).map(Int.init) ?? 0
      copy.height = Self.double(media["height"] ?? video?["height"]).map(Int.init) ?? 0
      copy.range = Self.range(video)
      copy.bitrate = Self.double(media["bitrate"]).map { Int($0 * 1000) }
      copy.size = Self.double(part["size"]).map { Int64($0) }
      copy.edition = Self.string(item["editionTitle"]) ?? Self.string(media["title"])
      copy.release = MediaServerCopy.release(from: Self.string(part["file"]))
      copy.duration = Self.double(media["duration"] ?? item["duration"]).map { $0 / 1000 }
      copy.voices = audio.compactMap { stream in
        guard let id = Self.string(stream["id"]) else { return nil }
        return MediaServerCopy.Voice(id: id, name: Self.string(stream["title"]),
                                     language: Self.language(stream),
                                     codec: Self.string(stream["codec"]),
                                     isDefault: Self.flag(stream[picked ? "selected" : "default"]))
      }
      copy.hasSubtitles = !subtitles.isEmpty
      // Only a file beside the video has a `key`; Plex hands out no others.
      copy.subtitles = subtitles.compactMap { stream in
        guard let key = Self.string(stream["key"]), let language = Self.language(stream),
              ["srt", "subrip", "vtt", "webvtt"].contains(Self.string(stream["codec"])?.lowercased() ?? ""),
              let url = address(of: key) else { return nil }
        return MediaServerCopy.SubtitleFile(language: language, url: url, isForced: Self.flag(stream["forced"]),
                                            isCaptions: Self.flag(stream["hearingImpaired"]))
      }
      copy.embeddedSubtitles = subtitles.compactMap { stream in
        guard stream["key"] == nil, let id = Self.string(stream["id"]), let language = Self.language(stream),
              ["srt", "subrip", "ass", "ssa", "mov_text", "webvtt"].contains(Self.string(stream["codec"])?.lowercased() ?? "")
        else { return nil }
        return MediaServerCopy.EmbeddedSubtitle(id: id, language: language, isForced: Self.flag(stream["forced"]),
                                                isSelected: Self.flag(stream["selected"]))
      }
      copy.resumeAt = resume
      return copy
    }
  }

  private static func language(_ stream: [String: Any]) -> String? {
    string(stream["languageTag"] ?? stream["languageCode"]).map(LanguageCodes.canonical).flatMap { $0.isEmpty ? nil : $0 }
  }

  private static func range(_ video: [String: Any]?) -> String? {
    guard let video else { return nil }
    if flag(video["DOVIPresent"]) { return "Dolby Vision" }
    switch string(video["colorTrc"])?.lowercased() {
    case "smpte2084": return "HDR10"
    case "arib-std-b67": return "HLG"
    default: return nil
    }
  }

  private static func flag(_ value: Any?) -> Bool {
    (value as? Bool) ?? (string(value) == "1")
  }

  /// A path of the server with the token, for AVPlayer, which sends no headers of ours.
  private func address(of path: String) -> URL? {
    var parts = URLComponents(url: baseURL.appending(path: path.hasPrefix("/") ? String(path.dropFirst()) : path),
                              resolvingAgainstBaseURL: false)
    parts?.queryItems = [URLQueryItem(name: "X-Plex-Token", value: token)]
    return parts?.url
  }

  public func open(_ copy: MediaServerCopy, voice: MediaServerCopy.Voice?, quality: MediaServerQuality?,
            subtitles: [String]) async throws -> MediaServerStream {
    let session = UUID().uuidString
    if opensAsItIs(copy, voice: voice, quality: quality), let path = copy.partPath, let url = address(of: path) {
      return MediaServerStream(url: url, isHLS: false, itemID: copy.itemID, versionID: copy.versionID, sessionID: session)
    }
    // The transcoder takes the voice and the subtitles from the viewer's own choice kept on
    // the server and ignores ones named in its address (checked on 1.43): said there first,
    // as Plex's own apps do. Only when it is another choice.
    var subtitle = copy.embeddedSubtitle(languages: subtitles)
    var choice: [URLQueryItem] = []
    if let voice, !voice.isDefault { choice.append(URLQueryItem(name: "audioStreamID", value: voice.id)) }
    if let subtitle, !subtitle.isSelected { choice.append(URLQueryItem(name: "subtitleStreamID", value: subtitle.id)) }
    if !choice.isEmpty, let part = copy.partID, MediaServerReports.isEnabled {
      // Its answer is empty: read as JSON it failed, and the title with it (2026-12-25).
      try await send("library/parts/\(part)", query: choice, method: "PUT")
    } else if subtitle?.isSelected == false {
      subtitle = nil
    }
    let query = streamQuery(copy, quality: quality, withSubtitles: subtitle != nil, session: session)
    // The server answers 400 to a stream it was not asked to decide on first: always but for
    // the item's first one since it started, so a second play or a change of voice, file or
    // quality would fail (checked on 1.43).
    try await send("video/:/transcode/universal/decision", query: query)
    var parts = URLComponents(url: baseURL.appending(path: "video/:/transcode/universal/start.m3u8"),
                              resolvingAgainstBaseURL: false)
    parts?.queryItems = query + [URLQueryItem(name: "X-Plex-Token", value: token)]
    guard let url = parts?.url else { throw ClientError.noStream }
    return MediaServerStream(url: url, isHLS: true, itemID: copy.itemID, versionID: copy.versionID, sessionID: session)
  }

  /// Not through the relay: a whole file does not fit there.
  public func fileAddress(of copy: MediaServerCopy) -> URL? {
    isRelay ? nil : copy.partPath.flatMap(address(of:))
  }

  /// The file itself, never through the relay or when a smaller picture is wanted.
  func opensAsItIs(_ copy: MediaServerCopy, voice: MediaServerCopy.Voice?, quality: MediaServerQuality?) -> Bool {
    !isRelay && quality == nil && copy.playsDirectly(voice: voice)
  }

  func streamQuery(_ copy: MediaServerCopy, quality: MediaServerQuality?, withSubtitles: Bool, session: String) -> [URLQueryItem] {
    Self.transcodeQuery(copy, quality: isRelay ? Self.relayQuality(for: copy) : quality,
                        withSubtitles: withSubtitles, session: session)
  }

  /// What fits through Plex's relay, whatever the viewer picked; nil for a file that fits as
  /// it is. The limit is named only when needed: with one the server re-encodes even a file
  /// below it (1.43).
  public static func relayQuality(for copy: MediaServerCopy) -> MediaServerQuality? {
    let limit = MediaServerQuality(lines: 480, bitrate: 1_500_000)
    return copy.bitrate.map { $0 <= limit.bitrate } == true ? nil : limit
  }

  /// HLS in fragmented MP4, the picture and the sound copied where AVPlayer decodes them.
  /// The platform is «Generic»: under «iOS» the server has a profile of its own for HLS
  /// (H.264 in MPEG-TS), refuses ours beside it and re-encodes every HEVC film.
  static func transcodeQuery(_ copy: MediaServerCopy, quality: MediaServerQuality? = nil, withSubtitles: Bool,
                             session: String) -> [URLQueryItem] {
    let profile = [
      "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mp4"
        + "&videoCodec=h264,hevc&audioCodec=aac,ac3,eac3)",
      // No Apple decoder takes 10-bit H.264. Not «required»: a file whose depth the server
      // never read would then be re-encoded too (checked on 1.43).
      "add-limitation(scope=videoCodec&scopeName=h264&type=upperBound&name=video.bitDepth&value=8&isRequired=false)",
      "add-transcode-target(type=subtitleProfile&context=all&protocol=hls&container=webvtt&subtitleCodec=webvtt)",
    ].joined(separator: "+")
    let limits = quality.map { quality in
      [URLQueryItem(name: "videoResolution", value: "\(quality.width)x\(quality.lines)"),
       URLQueryItem(name: "maxVideoBitrate", value: String(quality.bitrate / 1000)),
       // Without it the server's own middling quality wins: 8 Mbps under a limit of 20.
       URLQueryItem(name: "videoQuality", value: "100")]
    } ?? []
    return limits + [
      URLQueryItem(name: "path", value: "/library/metadata/\(copy.itemID)"),
      URLQueryItem(name: "protocol", value: "hls"),
      URLQueryItem(name: "mediaIndex", value: copy.versionID),
      URLQueryItem(name: "partIndex", value: "0"),
      URLQueryItem(name: "fastSeek", value: "1"),
      URLQueryItem(name: "directPlay", value: "0"),
      URLQueryItem(name: "directStream", value: "1"),
      URLQueryItem(name: "directStreamAudio", value: "1"),
      URLQueryItem(name: "subtitles", value: withSubtitles ? "segmented" : "none"),
      URLQueryItem(name: "session", value: session),
      URLQueryItem(name: "X-Plex-Session-Identifier", value: session),
      URLQueryItem(name: "X-Plex-Client-Identifier", value: clientIdentifier),
      URLQueryItem(name: "X-Plex-Product", value: "Piratic"),
      URLQueryItem(name: "X-Plex-Platform", value: "Generic"),
      URLQueryItem(name: "X-Plex-Client-Profile-Extra", value: profile),
    ]
  }

  public func report(_ stream: MediaServerStream, state: PlaybackState, seconds: TimeInterval?,
              duration: TimeInterval?) async {
    if let seconds, MediaServerReports.isEnabled {
      let name = switch state { case .playing: "playing"; case .paused: "paused"; case .stopped: "stopped" }
      _ = try? await json(":/timeline", query: [
        URLQueryItem(name: "ratingKey", value: stream.itemID),
        URLQueryItem(name: "key", value: "/library/metadata/\(stream.itemID)"),
        URLQueryItem(name: "state", value: name),
        URLQueryItem(name: "time", value: String(Int(max(seconds, 0) * 1000))),
        URLQueryItem(name: "duration", value: String(Int((duration ?? 0) * 1000))),
        URLQueryItem(name: "X-Plex-Session-Identifier", value: stream.sessionID),
      ])
    } else if stream.isHLS, state != .stopped {
      // Keeps a paused stream's session without saying where the viewer is.
      _ = try? await json("video/:/transcode/universal/ping", query: [URLQueryItem(name: "session", value: stream.sessionID)])
    }
    if stream.isHLS, state == .stopped {
      _ = try? await json("video/:/transcode/universal/stop",
                          query: [URLQueryItem(name: "session", value: stream.sessionID)])
    }
  }

  public func skipMarks(of itemID: String) async throws -> [SkipMark] {
    let answer = try await json("library/metadata/\(itemID)", query: [URLQueryItem(name: "includeMarkers", value: "1")])
    guard let item = Self.dictionaries(answer["Metadata"]).first else { return [] }
    return Self.skipMarks(in: item)
  }

  /// `Marker: [{type: "intro", startTimeOffset: 1000, endTimeOffset: 61000}, …]`, in
  /// milliseconds. Its `commercial` ones are left out: the player has no such part.
  static func skipMarks(in item: [String: Any]) -> [SkipMark] {
    dictionaries(item["Marker"]).compactMap { marker in
      let kind: SkipMark.Kind
      switch string(marker["type"]) {
      case "intro": kind = .intro
      case "credits": kind = .credits
      default: return nil
      }
      guard let start = double(marker["startTimeOffset"]), let end = double(marker["endTimeOffset"]) else { return nil }
      return .init(kind: kind, start: start / 1000, end: end / 1000)
    }
  }

  public func setWatched(_ watched: Bool, itemID: String) async throws {
    if watched {
      // Every mark counts as one more viewing there, so a watched title is left as it is.
      let answer = try await json("library/metadata/\(itemID)")
      let item = Self.dictionaries(answer["Metadata"]).first ?? [:]
      if (Self.double(item["viewCount"]) ?? 0) > 0, (Self.double(item["viewOffset"]) ?? 0) == 0 { return }
    }
    try await send(":/\(watched ? "scrobble" : "unscrobble")", query: [
      URLQueryItem(name: "identifier", value: "com.plexapp.plugins.library"),
      URLQueryItem(name: "key", value: itemID),
    ])
  }
}

extension PlexServerClient {
  /// Discover Watchlist belongs to the Plex account, independent of any media server.
  public static func watchlist(accountToken: String) async throws -> [MediaServerSavedTitle] {
    let client = PlexServerClient(baseURL: URL(string: "https://discover.provider.plex.tv")!, token: accountToken)
    return try await client.discoverWatchlist()
  }

  /// The Watchlist's own side: any film or series Plex's catalogue knows can be put on it,
  /// whether or not a server has the file.
  public struct Watchlist: Sendable {
    var discover: PlexServerClient
    var metadata: PlexServerClient

    public init(accountToken: String) {
      discover = PlexServerClient(baseURL: URL(string: "https://discover.provider.plex.tv")!, token: accountToken)
      metadata = PlexServerClient(baseURL: URL(string: "https://metadata.provider.plex.tv")!, token: accountToken)
    }

    /// Plex's own key of a TMDB title; nil when its catalogue has none.
    public func key(tmdbID: Int, isSeries: Bool) async throws -> String? {
      let answer = try await metadata.json("library/metadata/matches", query: [
        URLQueryItem(name: "type", value: isSeries ? "2" : "1"),
        URLQueryItem(name: "guid", value: "tmdb://\(tmdbID)"),
      ])
      return PlexServerClient.dictionaries(answer["Metadata"]).first.flatMap { PlexServerClient.string($0["ratingKey"]) }
    }

    /// `userState` names the day a title was put on the list. An answer without it is not
    /// taken for «no»: the list itself is read then.
    public func contains(_ key: String) async throws -> Bool {
      if let answer = try? await metadata.json("library/metadata/\(key)/userState"),
         let state = PlexServerClient.dictionaries(answer["UserState"]).first {
        return (PlexServerClient.double(state["watchlistedAt"]) ?? 0) > 0
      }
      return try await discover.discoverWatchlist().contains { $0.id == key }
    }

    public func set(_ key: String, _ isOn: Bool) async throws {
      _ = try await discover.send("actions/\(isOn ? "addToWatchlist" : "removeFromWatchlist")",
                              query: [URLQueryItem(name: "ratingKey", value: key)], method: "PUT")
    }
  }

  func discoverWatchlist() async throws -> [MediaServerSavedTitle] {
    let pageSize = 100
    var seen = Set<String>()
    var saved: [MediaServerSavedTitle] = []
    var start = 0
    while start < 10_000 {
      let query = [
        URLQueryItem(name: "includeGuids", value: "1"),
        URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
        URLQueryItem(name: "X-Plex-Container-Size", value: String(pageSize)),
      ]
      let data = try await json("library/sections/watchlist/all", query: query)
      guard !data.isEmpty else { throw URLError(.cannotParseResponse) }
      let items = Self.dictionaries(data["Metadata"])
      let ids = items.compactMap { Self.string($0["ratingKey"]) }
      guard ids.count == items.count, ids.allSatisfy({ seen.insert($0).inserted }) else {
        throw URLError(.cannotParseResponse)
      }
      saved += items.compactMap(Self.savedTitle)
      start += items.count
      if let total = Self.string(data["totalSize"]).flatMap(Int.init) {
        if start >= total { return saved }
      } else if items.count < pageSize {
        return saved
      }
      guard !items.isEmpty else { throw URLError(.cannotParseResponse) }
    }
    throw URLError(.dataLengthExceedsMaximum)
  }

  static func savedTitle(_ item: [String: Any]) -> MediaServerSavedTitle? {
    guard let id = string(item["ratingKey"]), let title = string(item["title"]),
          let type = string(item["type"]), type == "movie" || type == "show" else { return nil }
    let poster = string(item["thumb"]).flatMap { raw -> URL? in
      guard let parts = URLComponents(string: raw), parts.scheme == "https", parts.host != nil,
            parts.user == nil, parts.password == nil,
            parts.queryItems?.contains(where: { $0.name.caseInsensitiveCompare("X-Plex-Token") == .orderedSame }) != true
      else { return nil }
      return parts.url
    }
    return MediaServerSavedTitle(id: id, title: title, year: string(item["year"]).flatMap(Int.init),
                                 isSeries: type == "show", keys: catalogueKeys(item), poster: poster)
  }
}
