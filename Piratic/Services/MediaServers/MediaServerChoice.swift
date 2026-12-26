//
//  MediaServerChoice.swift
//  Piratic
//
//  What the viewer chooses of a server's film or episode: which of its files, and how good
//  a picture (docs/providers/media-servers.md): the names both are listed under and what is
//  remembered of a pick.
//

import Foundation
import KinoPubBackend
import PiraticMetadata

/// A picture smaller than the file's own, which the server re-encodes for a slow connection.
/// No quality at all (nil) is the original.
struct MediaServerQuality: Hashable, Sendable {
  /// The picture's class: 1080, 720, 480.
  let lines: Int
  /// Bits a second, sound included.
  let bitrate: Int

  /// The id the original is listed and remembered by.
  static let originalID = "original"

  static let ladder = [
    MediaServerQuality(lines: 1080, bitrate: 20_000_000),
    MediaServerQuality(lines: 1080, bitrate: 10_000_000),
    MediaServerQuality(lines: 720, bitrate: 4_000_000),
    MediaServerQuality(lines: 480, bitrate: 1_500_000),
  ]

  var id: String { "\(lines)-\(bitrate / 1000)" }

  var width: Int {
    switch lines { case 1080: 1920; case 720: 1280; default: 854 }
  }

  /// «1080p · 20 Мбит/с».
  var title: String { "\(lines)p · " + Self.speed(bitrate) }

  static func speed(_ bitrate: Int) -> String {
    let megabits = Double(bitrate) / 1_000_000
    let number = megabits.formatted(.number.precision(.fractionLength(0...(megabits < 10 ? 1 : 0))))
    return String(format: "Player_Megabits".localized, number)
  }

  /// The steps that save something on this file: no bigger a picture, clearly fewer bits.
  static func steps(for copy: MediaServerCopy) -> [MediaServerQuality] {
    ladder.filter { step in
      if let lines = copy.lines, step.lines > lines { return false }
      guard let bitrate = copy.bitrate, bitrate > 0 else { return true }
      return Double(step.bitrate) <= Double(bitrate) * 0.8
    }
  }

  /// The best step within the picture size set in Settings; nil when the file fits as it is.
  static func fitting(_ copy: MediaServerCopy, maxLines: Int?) -> MediaServerQuality? {
    guard let maxLines, let lines = copy.lines, lines > maxLines else { return nil }
    return steps(for: copy).first { $0.lines <= maxLines }
  }
}

extension MediaServerCopy {
  /// One file among all of a title's: Plex numbers them within an item.
  var id: String { "\(itemID)-\(versionID)" }

  /// 2160, 1080, 720 or 480, by width too: a scope film is 1920×800.
  var lines: Int? {
    guard width > 0 || height > 0 else { return nil }
    if width >= 3200 || height >= 1800 { return 2160 }
    if width >= 1800 || height >= 1000 { return 1080 }
    return width >= 1200 || height >= 700 ? 720 : 480
  }

  /// «Режиссёрская версия · 4K · HDR10».
  var title: String {
    [edition, lines.map { $0 == 2160 ? "4K" : "\($0)p" }, range].compactMap { $0 }.joined(separator: " · ")
  }

  /// What a pick is remembered by for a series' other episodes, whose files have other ids.
  var key: String { title.lowercased() }

  /// What tells files of one title apart where the picture does not: a voice only one of the
  /// alike has («LostFilm»), and last the size, only beside another file of the same quality
  /// (Sasha 2026-12-23: «не как номер один метрика и не когда два разных качества»).
  /// Rows that name their voice already pass `voices: false`.
  static func notes(_ copies: [MediaServerCopy], voices: Bool = true) -> [String?] {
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
  static func titles(_ copies: [MediaServerCopy]) -> [String] {
    zip(copies, notes(copies)).map { copy, note in
      [copy.title, note ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
  }

  /// The file to play: the one picked, else the best within the size set in Settings (a
  /// file that fits spares the server the work), else the best.
  static func chosen(from copies: [MediaServerCopy], picked: MediaServerPicks.File?, maxLines: Int?) -> MediaServerCopy? {
    if let picked {
      if let same = copies.first(where: { $0.id == picked.id }) { return same }
      if let alike = best(copies.filter { $0.key == picked.key }) { return alike }
    }
    if maxLines != nil, let fitting = best(copies.filter { $0.fits(maxLines) }) { return fitting }
    return best(copies)
  }

  /// No bigger than the size set in Settings.
  func fits(_ maxLines: Int?) -> Bool { maxLines.map { (lines ?? .max) <= $0 } ?? true }

  /// The words of a file's own name that say more than its picture does («Director's Cut»).
  /// Jellyfin names a version by what follows the film's name, or by the whole file name.
  static func edition(from name: String?, title: String?) -> String? {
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
  static func release(from path: String?) -> String? {
    guard let name = path?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) else { return nil }
    let start = #"(?i)(?<![\p{L}\p{N}])(2160p|1080[pi]|720p|576[pi]|480[pi]|4k|uhd|web-?dl|web-?rip|web|blu-?ray|bd-?rip|bdremux|remux|hdtv|hd-?rip|dvd-?rip)(?![\p{L}\p{N}])"#
    guard let found = name.range(of: start, options: .regularExpression) else { return nil }
    return String(name[found.lowerBound...])
      .replacingOccurrences(of: #"\.(mkv|mp4|m4v|mov|avi|ts)$"#, with: "", options: [.regularExpression, .caseInsensitive])
  }

  /// The voice's language, studio and kind. A track that names no studio takes the one in the
  /// file's name, where the file has a single Russian dub (Sasha 2026-12-25: «какая дорожка dub
  /// mvo coldfilm или нет»).
  func openingVoice(_ voice: Voice?) -> OpeningVoice? {
    var said = voice?.name.flatMap { OpeningVoice(label: $0, language: voice?.language) }
      ?? voice?.language.map { OpeningVoice(language: OpeningVoice.shortLanguage($0)) }
    guard said?.studio == nil, voice?.language == "ru", voice?.isCommentary == false, let release,
          voice?.name.flatMap({ LampacVoiceLabel.originalLanguage($0) }) == nil,
          voices.filter({ $0.language == "ru" && !$0.isCommentary }).count == 1 else { return said }
    said?.studio = Self.studio(inRelease: release)
    if said?.voicing == nil { said?.voicing = LampacVoiceLabel.kindTag(release) }
    return said
  }

  /// A studio Кинопаб knows, named whole in `release`: «Red.Head.Sound», «RedHeadSound».
  static func studio(inRelease release: String) -> String? {
    let words = tokens(of: release)
    let spaced = " " + words.joined(separator: " ") + " "
    return knownStudios.first { spaced.contains(" \($0.words) ") || words.contains($0.joined) }?.title
  }

  private static func tokens(of text: String) -> [String] {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }

  /// Longest first: «LineFilm 18+» before «LineFilm». Not where a film came from, which a
  /// file's name says of its picture.
  private static let knownStudios: [(title: String, words: String, joined: String)] = {
    let sources: Set<String> = ["amazon", "itunes", "bluray", "bdcee", "blurayeur", "superbit", "custom", "description",
                                "totaldvd", "dvdclassic", "yandex"]
    return VoiceoverAuthor.catalog.compactMap { author in
      let words = tokens(of: author.title)
      let joined = words.joined()
      guard joined.count >= 5, !sources.contains(joined) else { return nil }
      return (author.title, words.joined(separator: " "), joined)
    }.sorted { $0.joined.count > $1.joined.count }
  }()
}

/// The viewer's picks, on this device alone: a phone's small file is not the Apple TV's.
@MainActor
final class MediaServerPicks {
  struct File: Codable, Equatable {
    let id: String
    let key: String
  }

  /// The file last opened, and the server it is on: of two servers of one service, a title
  /// goes on where it was.
  struct Played: Codable, Equatable {
    let titleID: Int
    let id: String
    let serverID: UUID
  }

  static let shared = MediaServerPicks()
  private static let playedKey = "mediaServerPlayed.v1"
  private static let storageKey = "mediaServerFiles.v1"
  private static let limit = 200

  private struct Kept: Codable {
    let titleID: Int
    let file: File
  }

  private let defaults: UserDefaults
  /// The latest last.
  private var files: [Kept]
  private var played: [Played]
  /// Until the app quits: a quality is picked for the connection at hand, and one kept for
  /// good would leave a soft picture at home.
  private var qualities: [Int: String] = [:]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    files = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode([Kept].self, from: $0) } ?? []
    played = defaults.data(forKey: Self.playedKey).flatMap { try? JSONDecoder().decode([Played].self, from: $0) } ?? []
  }

  func played(for titleID: Int) -> Played? { played.last { $0.titleID == titleID } }

  func recordPlayed(_ copy: MediaServerCopy, on serverID: UUID, for titleID: Int) {
    let latest = Played(titleID: titleID, id: copy.id, serverID: serverID)
    guard played(for: titleID) != latest else { return }
    played.removeAll { $0.titleID == titleID }
    played.append(latest)
    played.removeFirst(max(0, played.count - Self.limit))
    if let data = try? JSONEncoder().encode(played) { defaults.set(data, forKey: Self.playedKey) }
  }

  func file(for titleID: Int) -> File? { files.last { $0.titleID == titleID }?.file }

  /// A file is asked for as it is: a smaller picture picked before does not follow it.
  func record(_ copy: MediaServerCopy, for titleID: Int) {
    files.removeAll { $0.titleID == titleID }
    files.append(Kept(titleID: titleID, file: File(id: copy.id, key: copy.key)))
    files.removeFirst(max(0, files.count - Self.limit))
    if let data = try? JSONEncoder().encode(files) { defaults.set(data, forKey: Self.storageKey) }
    qualities[titleID] = MediaServerQuality.originalID
  }

  /// A step's id or `originalID`; nil when nothing was picked.
  func quality(for titleID: Int) -> String? { qualities[titleID] }
  func recordQuality(_ id: String, for titleID: Int) { qualities[titleID] = id }
}
