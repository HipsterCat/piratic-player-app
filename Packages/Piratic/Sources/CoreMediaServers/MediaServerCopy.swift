import Foundation

/// One file of a film or an episode on a server.
public struct MediaServerCopy: Codable, Hashable, Sendable {
  /// What is kept on the device (`MediaServerCache`). Not `subtitles`, whose links carry the
  /// server's address and token, and not `resumeAt`, which moves on.
  private enum CodingKeys: String, CodingKey {
    case itemID, versionID, partID, partPath, container, videoCodec, videoTag, videoBitDepth, width, height, range,
         bitrate, size, edition, duration, voices, embeddedSubtitles, hasSubtitles, release
  }

  public struct Voice: Codable, Hashable, Sendable {
    public let id: String
    /// The track's own title: a studio («LostFilm»), «Original».
    public var name: String?
    /// As `SubtitleTracks.languageKey` writes it.
    public var language: String?
    public var codec: String?
    /// The one the server plays unasked.
    public var isDefault = false

    public init(id: String, name: String? = nil, language: String? = nil, codec: String? = nil, isDefault: Bool = false) {
      self.id = id
      self.name = name
      self.language = language
      self.codec = codec
      self.isDefault = isDefault
    }

    /// What the pick is remembered by: ids change from file to file, names hold for a series.
    public var key: String { "\(language ?? "")|\(name ?? "")".lowercased() }

    public var isCommentary: Bool {
      let name = (name ?? "").lowercased()
      return name.contains("comment") || name.contains("коммент")
    }
  }

  public struct SubtitleFile: Hashable, Sendable {
    public let language: String
    public let url: URL
    public var isForced = false
    public var isCaptions = false

    public init(language: String, url: URL, isForced: Bool = false, isCaptions: Bool = false) {
      self.language = language
      self.url = url
      self.isForced = isForced
      self.isCaptions = isCaptions
    }
  }

  /// Text subtitles inside the file, which Plex adds to the stream one at a time.
  public struct EmbeddedSubtitle: Codable, Hashable, Sendable {
    public let id: String
    public let language: String
    public var isForced = false
    /// The viewer's choice kept on the server.
    public var isSelected = false

    public init(id: String, language: String, isForced: Bool = false, isSelected: Bool = false) {
      self.id = id
      self.language = language
      self.isForced = isForced
      self.isSelected = isSelected
    }
  }

  public let itemID: String
  /// Plex: the media's place in the item; Jellyfin: the media source's id.
  public let versionID: String
  /// Plex: the part's id, its file's path.
  public var partID: String?
  public var partPath: String?
  public var container: String?
  public var videoCodec: String?
  /// `hvc1`, `hev1`: AVPlayer opens HEVC in an MP4 only under the first.
  public var videoTag: String?
  public var videoBitDepth: Int?
  public var width = 0
  public var height = 0
  /// «HDR10», «Dolby Vision»; nil for an ordinary picture.
  public var range: String?
  /// Bits a second, the whole file; its size in bytes.
  public var bitrate: Int?
  public var size: Int64?
  /// «Director's Cut», when the server names one.
  public var edition: String?
  public var duration: TimeInterval?
  /// The file's name after the title («2160p.WEB-DL.LostFilm»), without the title or the path:
  /// it often names the studio the track itself does not.
  public var release: String?
  public var voices: [Voice] = []
  /// Text subtitles the server hands out as files.
  public var subtitles: [SubtitleFile] = []
  public var embeddedSubtitles: [EmbeddedSubtitle] = []
  /// It has subtitles of any kind, inside the file too.
  public var hasSubtitles = false
  /// Where the server says the viewer stopped.
  public var resumeAt: TimeInterval?

  public init(itemID: String, versionID: String) {
    self.itemID = itemID
    self.versionID = versionID
  }

  /// «MKV, HEVC»: what a failure names the file by.
  public var formatName: String {
    let codec = switch videoCodec?.lowercased() {
    case "h264": "H.264"
    case "h265": "HEVC"
    case let other: other?.uppercased()
    }
    return [container?.split(separator: ",").first.map { $0.uppercased() }, codec]
      .compactMap { $0 }.joined(separator: ", ")
  }

  /// «4K», «HD», «SD», as the badges are named. By width too: a scope film is 1920×800.
  public var qualityMark: String? {
    guard width > 0 || height > 0 else { return nil }
    if width >= 3200 || height >= 1800 { return "4K" }
    return width >= 1200 || height >= 700 ? "HD" : "SD"
  }

  /// The best of several files: the biggest picture, then the one AVPlayer opens by itself.
  public static func best(_ copies: [MediaServerCopy]) -> MediaServerCopy? {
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
  public func playsDirectly(voice: Voice?) -> Bool {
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
  public func voice(picked: String?, languages: [String]) -> Voice? {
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
  public func embeddedSubtitle(languages: [String]) -> EmbeddedSubtitle? {
    for language in languages where !subtitles.contains(where: { $0.language == language && !$0.isForced }) {
      if let match = embeddedSubtitles.first(where: { $0.language == language && !$0.isForced }) { return match }
    }
    return nil
  }
}

extension MediaServerCopy {
  /// One file among all of a title's: Plex numbers them within an item.
  public var id: String { "\(itemID)-\(versionID)" }

  /// 2160, 1080, 720 or 480, by width too: a scope film is 1920×800.
  public var lines: Int? {
    guard width > 0 || height > 0 else { return nil }
    if width >= 3200 || height >= 1800 { return 2160 }
    if width >= 1800 || height >= 1000 { return 1080 }
    return width >= 1200 || height >= 700 ? 720 : 480
  }

  /// «Режиссёрская версия · 4K · HDR10».
  public var title: String {
    [edition, lines.map { $0 == 2160 ? "4K" : "\($0)p" }, range].compactMap { $0 }.joined(separator: " · ")
  }

  /// What a pick is remembered by for a series' other episodes, whose files have other ids.
  public var key: String { title.lowercased() }

  /// What tells files of one title apart where the picture does not: a voice only one of the
  /// alike has («LostFilm»), and last the size, only beside another file of the same quality
  /// (Sasha 2026-12-23: «не как номер один метрика и не когда два разных качества»).
  /// Rows that name their voice already pass `voices: false`.
  public static func notes(_ copies: [MediaServerCopy], voices: Bool = true) -> [String?] {
    var used: [String: Int] = [:]
    return copies.map { copy in
      let others = copies.filter { $0.id != copy.id }
      let alike = others.filter { $0.title == copy.title }
      var parts: [String] = []
      if voices, !alike.isEmpty {
        let heard = Set(alike.flatMap(\.voices).compactMap { $0.name?.lowercased() })
        let own = copy.voices.first { voice in
          guard let name = voice.name, !name.isEmpty, !voice.isCommentary else { return false }
          return !heard.contains(name.lowercased())
        }
        if let name = own?.name { parts.append(name) }
      }
      if others.contains(where: { $0.lines == copy.lines }), let size = copy.size, size > 0 {
        parts.append(size.formatted(.byteCount(style: .file)))
      }
      if parts.isEmpty, !alike.isEmpty, let container = copy.container?.split(separator: ",").first {
        parts.append(container.uppercased())
      }
      guard !alike.isEmpty else { return parts.isEmpty ? nil : parts.joined(separator: " · ") }
      let key = ([copy.title] + parts).joined(separator: " · ")
      let count = (used[key] ?? 0) + 1
      used[key] = count
      if count > 1 || (parts.isEmpty && copy.title.isEmpty) { parts.append("\(count)") }
      return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
  }

  /// The files' names in words, for the player's menu: «4K · HDR10», «1080p · LostFilm · 8 ГБ».
  public static func titles(_ copies: [MediaServerCopy]) -> [String] {
    zip(copies, notes(copies)).map { copy, note in
      [copy.title, note ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
  }

  /// No bigger than the size set in Settings.
  public func fits(_ maxLines: Int?) -> Bool { maxLines.map { (lines ?? .max) <= $0 } ?? true }

  /// The words of a file's own name that say more than its picture does («Director's Cut»).
  /// Jellyfin names a version by what follows the film's name, or by the whole file name.
  public static func edition(from name: String?, title: String?) -> String? {
    guard var name else { return nil }
    if let title, !title.isEmpty, name.localizedCaseInsensitiveContains(title) { return nil }
    if name.range(of: #"(?i)\bs\d+e\d+"#, options: .regularExpression) != nil { return nil }
    let picture = #"(?i)\b(2160p|1080[pi]|720p|576[pi]|480[pi]|4k|uhd|fhd|hd|sd|sdr|hdr10\+?|hdr|dolby vision|dovi|dv|hlg)(?![\p{L}\p{N}])\+?"#
    name = name.replacingOccurrences(of: picture, with: " ", options: .regularExpression)
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: " -_.·[]()"))
    return name.isEmpty || name.count > 40 ? nil : name
  }

  /// What a file's name says after the title: from its picture or its source on
  /// («2160p.WEB-DL.H265-ColdFilm»). Nil when it names neither.
  public static func release(from path: String?) -> String? {
    guard let name = path?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) else { return nil }
    let start = #"(?i)(?<![\p{L}\p{N}])(2160p|1080[pi]|720p|576[pi]|480[pi]|4k|uhd|web-?dl|web-?rip|web|blu-?ray|bd-?rip|bdremux|remux|hdtv|hd-?rip|dvd-?rip)(?![\p{L}\p{N}])"#
    guard let found = name.range(of: start, options: .regularExpression) else { return nil }
    return String(name[found.lowerBound...])
      .replacingOccurrences(of: #"\.(mkv|mp4|m4v|mov|avi|ts)$"#, with: "", options: [.regularExpression, .caseInsensitive])
  }
}
