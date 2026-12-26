//
//  OfflineArtwork.swift
//  PiraticUI
//
//  Pictures kept with downloads, for when there is no network. The artwork cache
//  (`Artwork.pipeline`) keys its bytes by the exact request URL, and every surface asks
//  at its own drawn width (`w=`): a still the title page cached at `w=720` was no help to
//  the Downloads row asking `w=450` in airplane mode, so the rows and covers came up
//  grey, without even their colours (Sasha, 2026-12-17: «превьюшки серий не скачал и не
//  сохранил даже в кеше»). The cache also sweeps entries after a week.
//
//  So a download keeps its pictures here, outside the cache, by the *picture* rather
//  than the request (`key(for:)`: the route's path, season, episode, language, wide
//  chain — no size, refresh stamp or source hints). Nothing reads them while the network
//  answers; `ArtworkDataLoader` turns to them only when a load fails, so a picture picked
//  in Change Images still shows online at once.
//

import Foundation
import CryptoKit
import Synchronization
import Nuke

public enum OfflineArtwork {

  /// Query items that tell one picture from another; the rest (`w`, `d`, `imdb`,
  /// `kinopoisk`, `src`, `tmdb`, `edit`) are the request's, not the picture's.
  static let pictureQueryItems: Set<String> = ["s", "e", "lang", "wide"]

  /// The picture a request URL names, at any size.
  public static func key(for url: URL) -> String {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return url.absoluteString
    }
    let kept = (components.queryItems ?? [])
      .filter { pictureQueryItems.contains($0.name) }
      .sorted { $0.name < $1.name }
    components.queryItems = kept.isEmpty ? nil : kept
    // One host or another (the worker's image host can move): the route is the picture.
    components.scheme = nil
    components.host = nil
    components.port = nil
    return components.string ?? url.absoluteString
  }

  /// Whether this picture is kept, at whatever size it was asked for.
  public static func contains(_ url: URL) -> Bool {
    index.withLock { $0.load(); return $0.entries[key(for: url)] != nil }
  }

  /// The kept bytes for this picture, if any.
  public static func data(for url: URL) -> Data? {
    let known = index.withLock { $0.load(); return $0.entries[key(for: url)] != nil }
    guard known, let file = file(for: url) else { return nil }
    return try? Data(contentsOf: file)
  }

  /// The colours the worker sent with the kept picture (`X-Piratic-Colors`).
  public static func colors(for url: URL) -> ArtworkColors? {
    let raw = index.withLock { $0.load(); return $0.entries[key(for: url)] ?? nil }
    return raw.flatMap(ArtworkColors.init(rawValue:))
  }

  /// Fetches the picture through the artwork pipeline (its disk cache first) and keeps
  /// it, with its colours. True when it is kept now. Online only in effect: offline the
  /// load fails and nothing changes.
  @discardableResult
  public static func keep(_ url: URL) async -> Bool {
    guard let file = file(for: url) else { return false }
    let data: Data
    do {
      data = try await Artwork.pipeline.data(for: Artwork.originalRequest(url)).0
    } catch {
      return contains(url)
    }
    guard !data.isEmpty else { return false }
    do {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                              withIntermediateDirectories: true)
      try data.write(to: file, options: .atomic)
    } catch {
      return false
    }
    // The colours: from this load's header, else one probe (the bytes may have come from
    // the disk cache, which keeps no headers).
    var colors = Artwork.colors(for: url)
    if colors == nil, Artwork.measuresColors(url) { colors = await Artwork.fetchColors(for: url) }
    let key = key(for: url)
    index.withLock {
      $0.load()
      $0.entries[key] = .some(colors?.rawValue)
      $0.save()
    }
    return true
  }

  /// Every picture kept, by `key(for:)`.
  public static func keptKeys() -> Set<String> {
    index.withLock { $0.load(); return Set($0.entries.keys) }
  }

  /// Lets these pictures go (their download was deleted).
  public static func remove(_ urls: some Sequence<URL>) {
    remove(keys: Set(urls.map(key(for:))))
  }

  /// Lets these pictures go, by `key(for:)`.
  public static func remove(keys: Set<String>) {
    guard !keys.isEmpty else { return }
    index.withLock {
      $0.load()
      for key in keys {
        $0.entries[key] = nil
        if let file = file(forKey: key) { try? FileManager.default.removeItem(at: file) }
      }
      $0.save()
    }
  }

  /// Bytes kept on disk, for Settings › Storage.
  public static func storedBytes() -> Int64 {
    guard let directory, let urls = try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
    return urls.reduce(0) { sum, url in
      sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
  }

  // MARK: - Storage

  /// Application Support, not Caches: the system may empty Caches, and these are what is
  /// left to show in a plane.
  static let directory: URL? = {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("com.soda.piratic.offline-artwork", isDirectory: true)
  }()

  private static func file(for url: URL) -> URL? { file(forKey: key(for: url)) }

  private static func file(forKey key: String) -> URL? {
    let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    return directory?.appendingPathComponent(digest)
  }

  /// Picture key → its colours' raw value (nil when the worker sent none). Read once,
  /// written on every change: a few hundred entries at most.
  struct Index {
    var entries: [String: String?] = [:]
    var loaded = false

    static var file: URL? { OfflineArtwork.directory?.appendingPathComponent("index.json") }

    mutating func load() {
      guard !loaded else { return }
      loaded = true
      guard let file = Self.file, let data = try? Data(contentsOf: file),
            let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return }
      entries = decoded.mapValues { $0.isEmpty ? nil : $0 }
    }

    func save() {
      guard let file = Self.file else { return }
      let flat = entries.mapValues { $0 ?? "" }
      guard let data = try? JSONEncoder().encode(flat) else { return }
      try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                              withIntermediateDirectories: true)
      try? data.write(to: file, options: .atomic)
    }
  }

  private static let index = Mutex(Index())
}
