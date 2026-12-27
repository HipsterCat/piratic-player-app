//
//  MediaServerCache.swift
//  Piratic
//
//  What the viewer's servers have, kept on this device (docs/providers/media-servers.md,
//  «The library on the device»).
//

import CoreMediaServers
import Foundation

/// **The servers' libraries on disk**: which films and series each has by our ids, the episodes
/// of its series, and what is known of their files. A title page and a card's Play answer from
/// here at once and read the server behind it (Sasha, 2026-12-25: «даже библиотека какая
/// кешируют все и файлы.. а мы постоянно грузим»).
///
/// Two JSON files a server in `Caches/`, named by the server's id on this device. Never in
/// them: an address, a token, a server's name, or anything that carries one (a subtitle's
/// link, see `MediaServerCopy.CodingKeys`).
@MainActor
final class MediaServerCache {
  struct Kept<Value: Codable & Sendable>: Codable, Sendable {
    var value: Value
    var readAt: Date
  }

  /// The films and the series by catalogue id.
  struct Library: Codable, Sendable {
    var films: Kept<MediaServerIndex>?
    var series: Kept<MediaServerIndex>?
  }

  /// What was read of single titles, by the server's item ids.
  struct Titles: Codable, Sendable {
    var episodes: [String: Kept<[MediaServerEpisode]>] = [:]
    var copies: [String: Kept<[MediaServerCopy]>] = [:]
  }

  static let seriesLimit = 300
  static let itemLimit = 500

  private let directory: URL
  /// Files are written off the main actor, in order.
  private let queue = DispatchQueue(label: "Piratic.MediaServerCache", qos: .utility)
  private var libraries: [UUID: Library] = [:]
  private var titles: [UUID: Titles] = [:]
  private var loading: [UUID: Task<(Library?, Titles?), Never>] = [:]
  private var loaded = Set<UUID>()
  private var unsaved = Set<UUID>()
  private var saving: Task<Void, Never>?

  init(directory: URL? = nil) {
    self.directory = directory
      ?? (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("MediaServers", isDirectory: true)
  }

  // MARK: - Reading

  /// Reads the servers' files, once each. What was learned meanwhile stays over them.
  func load(_ ids: [UUID]) async {
    for id in ids where !loaded.contains(id) {
      let task = loading[id] ?? Task.detached(priority: .userInitiated) { [directory] in
        (Self.read(Library.self, at: Self.libraryURL(id, in: directory)),
         Self.read(Titles.self, at: Self.titlesURL(id, in: directory)))
      }
      loading[id] = task
      let (library, kept) = await task.value
      // Another caller has put it in place, or the server was removed.
      guard loading.removeValue(forKey: id) != nil else { continue }
      loaded.insert(id)
      if let library {
        libraries[id] = Library(films: libraries[id]?.films ?? library.films, series: libraries[id]?.series ?? library.series)
      }
      if let kept {
        var both = titles[id] ?? Titles()
        both.episodes.merge(kept.episodes) { fresh, _ in fresh }
        both.copies.merge(kept.copies) { fresh, _ in fresh }
        titles[id] = both
      }
    }
  }

  func index(isSeries: Bool, on id: UUID) -> Kept<MediaServerIndex>? {
    isSeries ? libraries[id]?.series : libraries[id]?.films
  }

  func episodes(ofSeries itemID: String, on id: UUID) -> [MediaServerEpisode]? {
    titles[id]?.episodes[itemID]?.value
  }

  func copies(of itemID: String, on id: UUID) -> [MediaServerCopy]? {
    titles[id]?.copies[itemID]?.value
  }

  // MARK: - Writing

  func keep(_ index: MediaServerIndex, isSeries: Bool, on id: UUID, at date: Date = Date()) {
    let kept = Kept(value: index, readAt: date)
    if isSeries { libraries[id, default: Library()].series = kept } else { libraries[id, default: Library()].films = kept }
    save(id)
  }

  /// Items the server found by itself, without its whole list: known from now on, while the
  /// list stays as old as it was.
  func keep(items: [String], for ids: MediaServerIDs, on id: UUID) {
    let old = index(isSeries: ids.isSeries, on: id)
    var index = old?.value ?? MediaServerIndex()
    for item in items { index.add(item, keys: ids.keys) }
    guard index != old?.value else { return }
    keep(index, isSeries: ids.isSeries, on: id, at: old?.readAt ?? .distantPast)
  }

  /// An empty list drops the series: it is not there any more.
  func keep(_ episodes: [MediaServerEpisode], ofSeries itemID: String, on id: UUID, at date: Date = Date()) {
    var kept = titles[id] ?? Titles()
    kept.episodes[itemID] = episodes.isEmpty ? nil : Kept(value: episodes, readAt: date)
    Self.trim(&kept.episodes, to: Self.seriesLimit)
    titles[id] = kept
    save(id)
  }

  func keep(_ copies: [MediaServerCopy], of itemID: String, on id: UUID, at date: Date = Date()) {
    var kept = titles[id] ?? Titles()
    kept.copies[itemID] = copies.isEmpty ? nil : Kept(value: copies, readAt: date)
    Self.trim(&kept.copies, to: Self.itemLimit)
    titles[id] = kept
    save(id)
  }

  /// The server was removed from this device.
  func forget(_ id: UUID) {
    libraries[id] = nil
    titles[id] = nil
    loading[id] = nil
    loaded.remove(id)
    unsaved.remove(id)
    let files = [Self.libraryURL(id, in: directory), Self.titlesURL(id, in: directory)]
    queue.async { for file in files { try? FileManager.default.removeItem(at: file) } }
  }

  /// Everything learned so far is on disk.
  func flush() {
    writeUnsaved()
    queue.sync {}
  }

  /// A page reads several things of a server in a row: they are written together.
  private func save(_ id: UUID) {
    unsaved.insert(id)
    guard saving == nil else { return }
    saving = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      self?.saving = nil
      self?.writeUnsaved()
    }
  }

  private func writeUnsaved() {
    // One not read yet would lose what its files hold.
    for id in unsaved where loaded.contains(id) {
      unsaved.remove(id)
      let library = libraries[id], kept = titles[id], directory = directory
      queue.async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.write(library, to: Self.libraryURL(id, in: directory))
        Self.write(kept, to: Self.titlesURL(id, in: directory))
      }
    }
  }

  private static func trim<Value>(_ kept: inout [String: Kept<Value>], to limit: Int) {
    guard kept.count > limit, let oldest = kept.min(by: { $0.value.readAt < $1.value.readAt })?.key else { return }
    kept[oldest] = nil
  }

  nonisolated private static func libraryURL(_ id: UUID, in directory: URL) -> URL {
    directory.appendingPathComponent("\(id.uuidString)-library.json")
  }

  nonisolated private static func titlesURL(_ id: UUID, in directory: URL) -> URL {
    directory.appendingPathComponent("\(id.uuidString)-titles.json")
  }

  nonisolated private static func read<Value: Decodable>(_ type: Value.Type, at url: URL) -> Value? {
    (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) }
  }

  nonisolated private static func write<Value: Encodable>(_ value: Value?, to url: URL) {
    guard let value, let data = try? JSONEncoder().encode(value) else { return }
    try? data.write(to: url, options: .atomic)
  }
}
