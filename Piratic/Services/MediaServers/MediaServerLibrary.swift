//
//  MediaServerLibrary.swift
//  Piratic
//
//  The viewer's own Plex, Jellyfin or Emby server as a source of films and series: what a server
//  answers, in one shape for all (`PlexLibrary`, `JellyfinLibrary`), and the choices made
//  over it — which file, which voice, played as it is or through the server.
//

import Foundation
import KinoPubBackend

/// A title's ids in the catalogues a server files it under. A film and a series share TMDB
/// numbers, so an id only ever meets its own kind.
struct MediaServerIDs: Hashable, Sendable {
  var imdb: String?
  var tmdb: Int?
  var tvdb: Int?
  /// Plex's own id of the title, the same on every server (24 hex characters).
  var plex: String?
  let isSeries: Bool

  /// `linkedTMDB` is «movie/550» or «tv/1396»; one of the other kind is not this title.
  init(imdb: String?, linkedTMDB: String?, tmdb: Int? = nil, tvdb: Int? = nil, plex: String? = nil, isSeries: Bool) {
    self.imdb = imdb.flatMap { $0.hasPrefix("tt") ? $0 : nil }
    let parts = linkedTMDB?.split(separator: "/") ?? []
    let linked = parts.count == 2 && parts[0] == (isSeries ? "tv" : "movie") ? Int(parts[1]) : nil
    self.tmdb = linked ?? tmdb
    self.tvdb = tvdb
    self.plex = plex.flatMap { $0.count == 24 && $0.allSatisfy(\.isHexDigit) ? $0.lowercased() : nil }
    self.isSeries = isSeries
  }

  /// The index's keys, the surest catalogue first.
  var keys: [String] {
    [imdb.map { "imdb:\($0)" }, tmdb.map { "tmdb:\($0)" }, tvdb.map { "tvdb:\($0)" }].compactMap { $0 }
  }

  /// The key a server's own id makes; nil for a catalogue we hold no ids of.
  static func key(catalogue: String, value: String) -> String? {
    let value = value.trimmingCharacters(in: .whitespaces)
    guard !value.isEmpty else { return nil }
    switch catalogue.lowercased() {
    case "imdb": return value.hasPrefix("tt") ? "imdb:\(value)" : nil
    case "tmdb", "themoviedb": return Int(value).map { "tmdb:\($0)" }
    case "tvdb", "thetvdb": return Int(value).map { "tvdb:\($0)" }
    default: return nil
    }
  }
}

/// A server's films or series by catalogue id. Several items for one id: the same film in a
/// 4K library and an HD one.
struct MediaServerIndex: Codable, Equatable, Sendable {
  private(set) var items: [String: [String]] = [:]

  mutating func add(_ itemID: String, keys: [String]) {
    for key in keys where items[key]?.contains(itemID) != true { items[key, default: []].append(itemID) }
  }

  /// The items under the first catalogue that knows the title.
  func items(for ids: MediaServerIDs) -> [String] {
    ids.keys.lazy.compactMap { items[$0] }.first ?? []
  }
}

/// An episode as the server numbers it (TMDB's or TheTVDB's aired order).
struct MediaServerEpisode: Codable, Hashable, Sendable {
  let season: Int
  let episode: Int
  /// The last episode of a file that holds several.
  var lastEpisode: Int?
  let itemID: String

  func covers(season: Int, episode: Int) -> Bool {
    self.season == season && (self.episode...max(self.episode, lastEpisode ?? self.episode)).contains(episode)
  }
}

/// A title found on one server.
struct MediaServerTitle: Hashable, Sendable {
  let source: TVSource
  let itemIDs: [String]
  /// A series' episodes; empty for a film.
  var episodes: [MediaServerEpisode] = []

  /// The items that hold the film (no numbers) or the episode.
  func items(season: Int?, episode: Int?) -> [String] {
    guard let season, let episode else { return episodes.isEmpty ? itemIDs : [] }
    return episodes.filter { $0.covers(season: season, episode: episode) }.map(\.itemID)
  }

  /// The items a watched mark on the film or the episode goes to. A file of several episodes
  /// is watched with its last one.
  func itemsToMark(watched: Bool, season: Int?, episode: Int?) -> [String] {
    guard watched, let season, let episode else { return items(season: season, episode: episode) }
    return episodes.filter { $0.covers(season: season, episode: episode) && episode >= ($0.lastEpisode ?? 0) }.map(\.itemID)
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.source.id == rhs.source.id && lhs.itemIDs == rhs.itemIDs && lhs.episodes == rhs.episodes
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(source.id)
    hasher.combine(itemIDs)
  }
}

/// One file of a film or an episode on a server.
struct MediaServerCopy: Codable, Hashable, Sendable {
  /// What is kept on the device (`MediaServerCache`). Not `subtitles`, whose links carry the
  /// server's address and token, and not `resumeAt`, which moves on.
  private enum CodingKeys: String, CodingKey {
    case itemID, versionID, partID, partPath, container, videoCodec, videoTag, videoBitDepth, width, height, range,
         bitrate, size, edition, duration, voices, embeddedSubtitles, hasSubtitles, release
  }

  struct Voice: Codable, Hashable, Sendable {
    let id: String
    /// The track's own title: a studio («LostFilm»), «Original».
    var name: String?
    /// As `SubtitleTracks.languageKey` writes it.
    var language: String?
    var codec: String?
    /// The one the server plays unasked.
    var isDefault = false

    /// What the pick is remembered by: ids change from file to file, names hold for a series.
    var key: String { "\(language ?? "")|\(name ?? "")".lowercased() }

    var isCommentary: Bool {
      let name = (name ?? "").lowercased()
      return name.contains("comment") || name.contains("коммент")
    }
  }

  struct SubtitleFile: Hashable, Sendable {
    let language: String
    let url: URL
    var isForced = false
    var isCaptions = false
  }

  /// Text subtitles inside the file, which Plex adds to the stream one at a time.
  struct EmbeddedSubtitle: Codable, Hashable, Sendable {
    let id: String
    let language: String
    var isForced = false
    /// The viewer's choice kept on the server.
    var isSelected = false
  }

  let itemID: String
  /// Plex: the media's place in the item; Jellyfin: the media source's id.
  let versionID: String
  /// Plex: the part's id, its file's path.
  var partID: String?
  var partPath: String?
  var container: String?
  var videoCodec: String?
  /// `hvc1`, `hev1`: AVPlayer opens HEVC in an MP4 only under the first.
  var videoTag: String?
  var videoBitDepth: Int?
  var width = 0
  var height = 0
  /// «HDR10», «Dolby Vision»; nil for an ordinary picture.
  var range: String?
  /// Bits a second, the whole file; its size in bytes.
  var bitrate: Int?
  var size: Int64?
  /// «Director's Cut», when the server names one.
  var edition: String?
  var duration: TimeInterval?
  /// The file's name after the title («2160p.WEB-DL.LostFilm»), without the title or the path:
  /// it often names the studio the track itself does not.
  var release: String?
  var voices: [Voice] = []
  /// Text subtitles the server hands out as files.
  var subtitles: [SubtitleFile] = []
  var embeddedSubtitles: [EmbeddedSubtitle] = []
  /// It has subtitles of any kind, inside the file too.
  var hasSubtitles = false
  /// Where the server says the viewer stopped.
  var resumeAt: TimeInterval?

  /// «MKV, HEVC»: what a failure names the file by.
  var formatName: String {
    let codec = switch videoCodec?.lowercased() {
    case "h264": "H.264"
    case "h265": "HEVC"
    case let other: other?.uppercased()
    }
    return [container?.split(separator: ",").first.map { $0.uppercased() }, codec]
      .compactMap { $0 }.joined(separator: ", ")
  }

  /// «4K», «HD», «SD», as the badges are named. By width too: a scope film is 1920×800.
  var qualityMark: String? {
    guard width > 0 || height > 0 else { return nil }
    if width >= 3200 || height >= 1800 { return "4K" }
    return width >= 1200 || height >= 700 ? "HD" : "SD"
  }

  /// The best of several files: the biggest picture, then the one AVPlayer opens by itself.
  static func best(_ copies: [MediaServerCopy]) -> MediaServerCopy? {
    func rank(_ copy: MediaServerCopy) -> (Int, Int) {
      let mark = switch copy.qualityMark { case "4K": 3; case "HD": 2; case "SD": 1; default: 0 }
      return (mark, copy.playsDirectly(voice: copy.voices.first { $0.isDefault } ?? copy.voices.first) ? 1 : 0)
    }
    return copies.enumerated().max { lhs, rhs in
      let left = rank(lhs.element), right = rank(rhs.element)
      return left == right ? lhs.offset > rhs.offset : left < right
    }?.element
  }

  private static let directContainers: Set<String> = ["mp4", "m4v", "mov"]
  private static let directAudio: Set<String> = ["aac", "ac3", "eac3", "mp3", "alac"]

  /// Whether AVPlayer opens the file itself. Anything else (an MKV above all) goes through
  /// the server, which repacks it as HLS and touches only what AVPlayer can't decode.
  func playsDirectly(voice: Voice?) -> Bool {
    guard let container, container.lowercased().split(separator: ",").contains(where: { Self.directContainers.contains(String($0)) })
    else { return false }
    switch videoCodec?.lowercased() {
    case "h264": guard (videoBitDepth ?? 8) <= 8 else { return false }
    case "hevc", "h265": guard let tag = videoTag?.lowercased(), ["hvc1", "dvh1"].contains(tag) else { return false }
    default: return false
    }
    guard let codec = voice?.codec?.lowercased() else { return voices.isEmpty }
    return Self.directAudio.contains(codec)
  }

  /// The voice to play: the one picked, else the first in the viewer's languages, in their
  /// order, else the server's own.
  func voice(picked: String?, languages: [String]) -> Voice? {
    if let picked, let match = voices.first(where: { $0.id == picked || $0.key == picked }) { return match }
    let spoken = voices.filter { !$0.isCommentary }
    for language in languages {
      let own = spoken.filter { $0.language == language }
      if let match = own.first(where: \.isDefault) ?? own.first { return match }
    }
    return spoken.first(where: \.isDefault) ?? spoken.first ?? voices.first
  }

  /// The subtitle inside the file to ask for: the first of the viewer's languages it has and
  /// no file beside the video covers, the whole dialogue rather than the signs alone.
  func embeddedSubtitle(languages: [String]) -> EmbeddedSubtitle? {
    for language in languages where !subtitles.contains(where: { $0.language == language && !$0.isForced }) {
      if let match = embeddedSubtitles.first(where: { $0.language == language && !$0.isForced }) { return match }
    }
    return nil
  }
}

/// A stream a server opened for us, and what its reports and its close name.
struct MediaServerStream: Sendable {
  let url: URL
  let isHLS: Bool
  let itemID: String
  let versionID: String
  let sessionID: String
}

/// What Plex, Jellyfin and Emby all do for us.
protocol MediaServerLibrary: Sendable {
  func index(isSeries: Bool) async throws -> MediaServerIndex
  /// The title asked by an id the server looks up itself, without the whole index. Empty when
  /// it can't tell: the index then answers.
  func lookup(_ ids: MediaServerIDs) async throws -> [String]
  func episodes(ofSeries itemID: String) async throws -> [MediaServerEpisode]
  /// The server's own Continue Watching: what was stopped midway and the episodes up next.
  func places() async throws -> [MediaServerPlace]
  /// The item's files that can be played.
  func copies(of itemID: String) async throws -> [MediaServerCopy]
  /// `quality`: a smaller picture than the file's; nil is the original. `subtitles`: the
  /// viewer's subtitle languages, most wanted first.
  func open(_ copy: MediaServerCopy, voice: MediaServerCopy.Voice?, quality: MediaServerQuality?,
            subtitles: [String]) async throws -> MediaServerStream
  /// The file as it lies on the server, for another player; nil when it can't be handed out.
  func fileAddress(of copy: MediaServerCopy) -> URL?
  /// Tells the server where the viewer is: its own apps go on from there, and it marks the
  /// film watched near the end. `stopped` also ends the server's work on the stream; with no
  /// `seconds` (nothing was shown) that alone.
  func report(_ stream: MediaServerStream, state: ExternalVideo.Session.State, seconds: TimeInterval?,
              duration: TimeInterval?) async
  /// The openings, recaps and credits the server found in the item's file.
  func skipMarks(of itemID: String) async throws -> [ExternalVideo.SkipMarks.Mark]
  /// Marks the film or episode watched or not, as the server's own apps do.
  func setWatched(_ watched: Bool, itemID: String) async throws
}

extension MediaServerLibrary {
  func lookup(_ ids: MediaServerIDs) async throws -> [String] { [] }
}

/// `-PIRATICServerReports NO` (DEBUG): a check on a real server leaves nothing there — no
/// place, no watched mark, no track pick.
enum MediaServerReports {
  static var isEnabled: Bool {
#if DEBUG
    if UserDefaults.standard.object(forKey: "PIRATICServerReports") != nil {
      return UserDefaults.standard.bool(forKey: "PIRATICServerReports")
    }
#endif
    return true
  }
}
