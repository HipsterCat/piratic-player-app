//
//  MediaServerChoice.swift
//  Piratic
//
//  What the viewer chooses of a server's film or episode: which of its files, and how good
//  a picture (docs/providers/media-servers.md): the names both are listed under and what is
//  remembered of a pick.
//

import CoreMediaServers
import Foundation
import KinoPubBackend
import PiraticMetadata

extension MediaServerQuality {
  /// «1080p · 20 Мбит/с».
  var title: String { "\(lines)p · " + Self.speed(bitrate) }

  static func speed(_ bitrate: Int) -> String {
    let megabits = Double(bitrate) / 1_000_000
    let number = megabits.formatted(.number.precision(.fractionLength(0...(megabits < 10 ? 1 : 0))))
    return String(format: "Player_Megabits".localized, number)
  }
}

extension MediaServerCopy {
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
