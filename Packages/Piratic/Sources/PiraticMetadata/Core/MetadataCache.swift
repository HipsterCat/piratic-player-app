import Foundation
import Synchronization

/// Memory + disk cache with inflight dedup and negative caching.
public actor MetadataCache {
  public struct Entry: Codable, Sendable {
    public let storedAt: Date
    public let payload: Data
    /// `true` when the payload is a confirmed miss (no logo, no match, …).
    public let isNegative: Bool

    public init(storedAt: Date = Date(), payload: Data, isNegative: Bool = false) {
      self.storedAt = storedAt
      self.payload = payload
      self.isNegative = isNegative
    }
  }

  private let directory: URL
  private var memory: [String: Entry] = [:]
  private var inflight: [String: Task<Entry?, Never>] = [:]
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  public init(directory: URL? = nil) {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    self.directory = directory ?? caches.appendingPathComponent("PiraticMetadata", isDirectory: true)
    try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    Self.register(self)
  }

  /// Every live cache writes the same default directory. Settings sizes that folder
  /// once; a per-title reset has to reach each cache's memory, not only the files.
  private struct Live {
    weak var cache: MetadataCache?
  }

  private static let registry = Mutex<[Live]>([])

  private static func register(_ cache: MetadataCache) {
    registry.withLock { $0.append(Live(cache: cache)) }
  }

  private static func registered() -> [MetadataCache] {
    registry.withLock { registry in
      registry.removeAll { $0.cache == nil }
      return registry.compactMap(\.cache)
    }
  }

  /// One row per kind of file in the metadata folder: how many answers, and
  /// how many bytes. The id is the cache-key prefix (`tmdb_find`, …).
  public struct DiskGroup: Sendable, Equatable {
    public var id: String
    public var count: Int
    public var bytes: Int64
  }

  public static func groups() -> [DiskGroup] {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    let directory = caches.appendingPathComponent("PiraticMetadata", isDirectory: true)
    let files = (try? FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
    )) ?? []
    let prefixes = [
      "tmdb_find", "tmdb_details", "tmdb_season", "tmdb_person",
      "kinopoisk_details", "kinopoisk_staff", "kinopoisk_awards",
      "kinopoisk_images", "kinopoisk_facts",
      "kinopoiskProxy_reviews", "kinopoiskProxy_staff", "kinopoiskProxy",
    ]
    var buckets: [String: (count: Int, bytes: Int64)] = [:]
    for url in files {
      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      guard values?.isRegularFile == true else { continue }
      let name = url.deletingPathExtension().lastPathComponent
      let id = prefixes.first { name.hasPrefix($0) } ?? "other"
      var bucket = buckets[id] ?? (0, 0)
      bucket.count += 1
      bucket.bytes += Int64(values?.fileSize ?? 0)
      buckets[id] = bucket
    }
    let known = prefixes.compactMap { id -> DiskGroup? in
      guard let bucket = buckets[id], bucket.count > 0 else { return nil }
      return DiskGroup(id: id, count: bucket.count, bytes: bucket.bytes)
    }
    guard let other = buckets["other"], other.count > 0 else { return known }
    return known + [DiskGroup(id: "other", count: other.count, bytes: other.bytes)]
  }

  public static func diskBytes() -> Int64 {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    return directorySize(caches.appendingPathComponent("PiraticMetadata", isDirectory: true))
  }

  public static func clearAll() async {
    for cache in registered() {
      await cache.removeAll()
    }
  }

  /// Drops cached TMDB / Kinopoisk answers for one title. `imdb` is `tt…`.
  /// `tmdbID` is optional because the find-file usually already carries it. `kinopub` finds the
  /// answers of a title with none of those ids (`kinopubKey`).
  public static func removeTitle(imdb: String?, kinopoisk: Int?, tmdbID knownTMDBID: Int?, kinopub: Int? = nil) async {
    var tmdbIDs = Set<Int>()
    if let knownTMDBID { tmdbIDs.insert(knownTMDBID) }
    if let imdb, let found = tmdbID(storedForIMDb: imdb) {
      tmdbIDs.insert(found)
    }
    guard let match = matcher(imdb: imdb, kinopoisk: kinopoisk, tmdbIDs: tmdbIDs, kinopub: kinopub) else { return }
    for cache in registered() {
      await cache.remove(where: match)
    }
  }

  /// The part of a key that names a title by Кинопаб's number, where it has no other id:
  /// «Музыкальный ринг» kept its old answers after its Wikidata id was set (2027-01-01).
  static func kinopubKey(_ id: Int) -> String { "kinopub/\(id)" }

  static func matcher(imdb: String?, kinopoisk: Int?, tmdbIDs: Set<Int>, kinopub: Int? = nil) -> (@Sendable (String) -> Bool)? {
    let imdbToken = imdb?.trimmingCharacters(in: .whitespacesAndNewlines)
    let kp = kinopoisk.flatMap { $0 > 0 ? $0 : nil }
    let own = kinopub.flatMap { $0 > 0 ? $0 : nil }
    guard imdbToken?.isEmpty == false || kp != nil || !tmdbIDs.isEmpty || own != nil else { return nil }
    return { @Sendable key in
      let normalized = key
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: ":", with: "_")
        .replacingOccurrences(of: "?", with: "_")
        .replacingOccurrences(of: "&", with: "_")
      if let imdbToken, !imdbToken.isEmpty, normalized.contains(imdbToken) { return true }
      if let kp, keyOwnsID(normalized, kp) { return true }
      for id in tmdbIDs where keyOwnsID(normalized, id) { return true }
      if let own, keyOwnsID(normalized, own, after: "kinopub_") { return true }
      return false
    }
  }

  /// `_550.json` and `_550_`, not `_5501`.
  private static func keyOwnsID(_ key: String, _ id: Int, after prefix: String = "_") -> Bool {
    let token = "\(prefix)\(id)"
    var search = key[...]
    while let range = search.range(of: token) {
      let after = search[range.upperBound...]
      if after.isEmpty || after.hasPrefix("_") || after.hasPrefix(".") { return true }
      search = after
    }
    return false
  }

  private static func tmdbID(storedForIMDb imdb: String) -> Int? {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    let url = caches
      .appendingPathComponent("PiraticMetadata", isDirectory: true)
      .appendingPathComponent("tmdb_find_\(imdb).json")
    guard let data = try? Data(contentsOf: url),
          let entry = try? JSONDecoder().decode(Entry.self, from: data),
          !entry.isNegative,
          let resolved = try? JSONDecoder().decode(TMDBResolvedID.self, from: entry.payload) else {
      return nil
    }
    return resolved.tmdbId
  }

  private static func directorySize(_ url: URL) -> Int64 {
    guard let enumerator = FileManager.default.enumerator(
      at: url,
      includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
    ) else { return 0 }
    var total: Int64 = 0
    for case let file as URL in enumerator {
      let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      if values?.isRegularFile == true {
        total += Int64(values?.fileSize ?? 0)
      }
    }
    return total
  }

  public func entry(for key: String, ttl: TimeInterval) -> Entry? {
    if let memory = memory[key], Date().timeIntervalSince(memory.storedAt) < ttl {
      return memory
    }
    if let disk = loadFromDisk(key: key), Date().timeIntervalSince(disk.storedAt) < ttl {
      memory[key] = disk
      return disk
    }
    return nil
  }

  public func store(_ entry: Entry, for key: String) {
    memory[key] = entry
    saveToDisk(key: key, entry: entry)
  }

  /// Runs `produce` at most once per key while in flight; callers share the result.
  ///
  /// `serveStale`: an entry past `ttl` is returned at once and `produce` runs in the
  /// background to replace it for the next look, so a score or review list we already
  /// hold never makes the page wait on its source again (Sasha, 2026-12-05: yandex, ivi,
  /// myShows, tvmaze held title pages 7–9 s). Only a key never fetched waits.
  ///
  /// Without it an entry past `ttl` waits for `produce`, and when that fails the old copy
  /// is still the answer: `ttl` says when to ask again, not when to forget (Sasha,
  /// 2026-12-31, about scores).
  ///
  /// `staleBudget`: with `serveStale`, the refresh is waited for this long first and its
  /// answer wins when it comes in time; the old copy is the fallback for a source that is
  /// slow or down. For answers that are read once and acted on, where an old copy is the
  /// wrong answer rather than a slightly old one: skip times of a new episode, asked when
  /// nobody had timed its credits yet, kept the player from offering them days later
  /// (Dexter: Resurrection 2x07, Sasha 2026-12-21).
  public func deduped(key: String, ttl: TimeInterval, serveStale: Bool = false,
                      staleBudget: Duration? = nil,
                      produce: @escaping @Sendable () async -> Entry?) async -> Entry? {
    if let cached = entry(for: key, ttl: ttl) {
      return cached
    }
    if serveStale, let stale = entry(for: key, ttl: .infinity) {
      let refresh: Task<Entry?, Never>
      if let running = inflight[key] {
        refresh = running
      } else {
        let task = Task<Entry?, Never> { await produce() }
        inflight[key] = task
        Task { [weak self] in
          let result = await task.value
          await self?.finishRefresh(key: key, result: result, replacing: stale)
        }
        refresh = task
      }
      guard let staleBudget,
            let fresh = await Self.value(of: refresh, within: staleBudget),
            !(fresh.isNegative && !stale.isNegative)
      else { return stale }
      return fresh
    }
    if let existing = inflight[key] {
      return await existing.value ?? lastKnown(key)
    }
    let task = Task<Entry?, Never> {
      await produce()
    }
    inflight[key] = task
    let result = await task.value
    inflight[key] = nil
    if let result {
      store(result, for: key)
    }
    return result ?? lastKnown(key)
  }

  /// The copy of any age for a key whose source did not answer; an old miss is no answer.
  private func lastKnown(_ key: String) -> Entry? {
    entry(for: key, ttl: .infinity).flatMap { $0.isNegative ? nil : $0 }
  }

  /// The task's answer if it comes within `budget`; nil when it fails or is late. The task
  /// itself runs on either way.
  static func value(of task: Task<Entry?, Never>, within budget: Duration) async -> Entry? {
    let once = FirstAnswer()
    return await withCheckedContinuation { continuation in
      once.set(continuation)
      Task { once.resume(await task.value) }
      Task {
        try? await Task.sleep(for: budget)
        once.resume(nil)
      }
    }
  }

  /// Resumes a continuation once: the first of the answer and the deadline wins.
  private final class FirstAnswer: Sendable {
    private let continuation = Mutex<CheckedContinuation<Entry?, Never>?>(nil)

    func set(_ value: CheckedContinuation<Entry?, Never>) {
      continuation.withLock { $0 = value }
    }

    func resume(_ entry: Entry?) {
      let waiting = continuation.withLock { stored -> CheckedContinuation<Entry?, Never>? in
        defer { stored = nil }
        return stored
      }
      waiting?.resume(returning: entry)
    }
  }

  /// A background refresh's answer: stored unless it failed, or is a miss over a hit.
  private func finishRefresh(key: String, result: Entry?, replacing stale: Entry) {
    inflight[key] = nil
    guard let result, !(result.isNegative && !stale.isNegative) else { return }
    store(result, for: key)
  }

  public func encode<T: Encodable>(_ value: T) throws -> Data {
    try encoder.encode(value)
  }

  public func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    try decoder.decode(T.self, from: data)
  }

  private func removeAll() {
    memory.removeAll()
    inflight.values.forEach { $0.cancel() }
    inflight.removeAll()
    removeFiles(where: { _ in true })
  }

  /// One answer, from memory and disk: what a title page's «reset» drops for a key no
  /// title id is in (a concert's music is keyed by its query's digest).
  public func remove(key: String) {
    memory[key] = nil
    inflight[key]?.cancel()
    inflight[key] = nil
    try? FileManager.default.removeItem(at: fileURL(for: key))
  }

  /// Drops the entries whose key starts with one of `prefixes`.
  func remove(prefixes: [String]) {
    for key in inflight.keys where prefixes.contains(where: key.hasPrefix) {
      inflight[key]?.cancel()
      inflight[key] = nil
    }
    let names = prefixes.map { $0.replacingOccurrences(of: "/", with: "_") }
    remove { key in prefixes.contains(where: key.hasPrefix) || names.contains(where: key.hasPrefix) }
  }

  private func remove(where predicate: @Sendable (String) -> Bool) {
    memory = memory.filter { !predicate($0.key) }
    removeFiles { predicate($0.deletingPathExtension().lastPathComponent) }
  }

  private func removeFiles(where predicate: (URL) -> Bool) {
    let contents = (try? FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    )) ?? []
    for url in contents where predicate(url) {
      try? FileManager.default.removeItem(at: url)
    }
  }

  // MARK: - Disk

  private func fileURL(for key: String) -> URL {
    let safe = key
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: ":", with: "_")
      .replacingOccurrences(of: "?", with: "_")
      .replacingOccurrences(of: "&", with: "_")
    return directory.appendingPathComponent("\(safe).json")
  }

  private func loadFromDisk(key: String) -> Entry? {
    let url = fileURL(for: key)
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? decoder.decode(Entry.self, from: data)
  }

  private func saveToDisk(key: String, entry: Entry) {
    guard let data = try? encoder.encode(entry) else { return }
    try? data.write(to: fileURL(for: key), options: [.atomic])
  }
}
