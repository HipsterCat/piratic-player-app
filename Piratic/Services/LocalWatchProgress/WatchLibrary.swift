//
//  WatchLibrary.swift
//  Piratic
//
//  The SwiftData store behind `LocalWatchProgressStore`: one row per resume point
//  (per episode for a series, per title for a film) and one payload snapshot per
//  title, so a relaunch can still draw the card and resolve the series.
//
//  Where it lives: `Application Support/<bundle id>/PiraticLibrary/` on iPhone, iPad, Mac
//  and Vision Pro — kept, backed up and carried to a new device. `Caches/` is not:
//  Migration Assistant leaves it behind and the system empties it when the disk runs low,
//  and a Lampac/soap4.me play has no `marktime` round trip to bring it back (Sasha's new
//  Mac, 2026-12-15, came up with every local view gone). A store found in `Caches/` from
//  an older build is moved over once.
//  tvOS keeps `Caches/`: it gives an app 500 KB of `UserDefaults` and nothing else that
//  survives — "all other data must be purgeable by the operating system" (App
//  Programming Guide for tvOS). iCloud (`WatchProgressCloudSync`) refills it there.
//
//  CloudKit-ready on purpose: every attribute has a default and nothing is
//  `@Attribute(.unique)` — both are CloudKit requirements for a SwiftData schema.
//  Uniqueness is kept by `key` in code instead. Turning on iCloud is then a
//  `ModelConfiguration(cloudKitDatabase:)` change plus the iCloud capability.
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticLogging
import OSLog
import SwiftData

// MARK: - Models

@Model
final class WatchRecord {
  /// `"<itemID>:m"` for a film, `"<itemID>:<season>:<episode>"` for an episode.
  var key: String = ""
  var itemID: Int = 0
  var season: Int?
  var episode: Int?
  var position: Double = 0
  var duration: Double = 0
  var updatedAt: Date = Date.distantPast

  init(key: String, itemID: Int, season: Int?, episode: Int?,
       position: Double, duration: Double, updatedAt: Date) {
    self.key = key
    self.itemID = itemID
    self.season = season
    self.episode = episode
    self.position = position
    self.duration = duration
    self.updatedAt = updatedAt
  }

  /// A film has one resume point whatever `episode` says — `videos.first.number` does
  /// not round-trip reliably, so it is never part of a film's key.
  static func key(itemID: Int, season: Int?, episode: Int?) -> String {
    guard let season else { return "\(itemID):m" }
    return "\(itemID):\(season):\(episode ?? 0)"
  }
}

@Model
final class TitleSnapshot {
  var itemID: Int = 0
  /// JSON of the `MediaItem` the player last had for this title.
  var payload: Data = Data()
  var updatedAt: Date = Date.distantPast

  init(itemID: Int, payload: Data, updatedAt: Date) {
    self.itemID = itemID
    self.payload = payload
    self.updatedAt = updatedAt
  }
}

// MARK: - Plain values crossing actors

/// `@Model` objects stay inside their context; these are what the store hands around.
struct WatchRecordValue: Sendable, Equatable {
  var itemID: Int
  var season: Int?
  var episode: Int?
  var position: Double
  var duration: Double
  var updatedAt: Date

  var key: String { WatchRecord.key(itemID: itemID, season: season, episode: episode) }
  var watch: WatchProgress { WatchProgress(position: position, duration: duration) }
}

// MARK: - Container

enum WatchLibrary {
  static let schema = Schema([WatchRecord.self, TitleSnapshot.self])

  /// On disk under `directory` (see the top of the file). Falls back to memory only if
  /// the store cannot be opened at all (a corrupt file is removed and retried once
  /// first), so a broken store can never keep the app from launching.
  static func makeContainer() -> ModelContainer {
    let directory = storeDirectory()
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(storeName)
    let configuration = ModelConfiguration("Watch", schema: schema, url: url, cloudKitDatabase: .none)

    if let container = try? ModelContainer(for: schema, configurations: configuration) {
      return container
    }
    Logger.app.error("WatchLibrary: store at \(url.path) failed to open, recreating it")
    for name in storeFiles {
      try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
    if let container = try? ModelContainer(for: schema, configurations: configuration) {
      return container
    }
    Logger.app.error("WatchLibrary: falling back to an in-memory store")
    return makeInMemoryContainer()
  }

  static let storeName = "watch.store"
  private static let folderName = "PiraticLibrary"

  /// The SQLite file and its two companions.
  static let storeFiles = ["", "-shm", "-wal"].map { storeName + $0 }

  private static var cachesFolder: URL {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    return caches.appendingPathComponent(folderName, isDirectory: true)
  }

  static func storeDirectory(fileManager: FileManager = .default) -> URL {
    #if os(tvOS)
    return cachesFolder
    #else
    guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      return cachesFolder
    }
    // The bundle id keeps an unsandboxed Mac build (Debug) out of other apps' folders.
    let directory = support
      .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.soda.kinopub", isDirectory: true)
      .appendingPathComponent(folderName, isDirectory: true)
    // A move that failed keeps the old store in use; the next launch tries again.
    return moveStore(from: cachesFolder, to: directory, fileManager: fileManager) ? directory : cachesFolder
    #endif
  }

  /// Moves an older build's store out of `Caches/` once. All its files are copied into a
  /// staging folder that then becomes the new one in a single rename, so an interrupted
  /// move never leaves half a store at the new place. A store already there wins; the old
  /// copy is then left for the system to purge. Returns whether the new place is the one
  /// to open.
  @discardableResult
  static func moveStore(from old: URL, to new: URL, fileManager: FileManager = .default) -> Bool {
    if fileManager.fileExists(atPath: new.appendingPathComponent(storeName).path) { return true }
    let present = storeFiles.filter { fileManager.fileExists(atPath: old.appendingPathComponent($0).path) }
    guard present.contains(storeName) else { return true }
    let staging = new.deletingLastPathComponent()
      .appendingPathComponent(".\(folderName)-\(UUID().uuidString)", isDirectory: true)
    do {
      try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
      for name in present {
        try fileManager.copyItem(at: old.appendingPathComponent(name), to: staging.appendingPathComponent(name))
      }
      // An empty folder (no store in it) left by an earlier launch.
      if fileManager.fileExists(atPath: new.path) { try fileManager.removeItem(at: new) }
      try fileManager.moveItem(at: staging, to: new)
      for name in present { try? fileManager.removeItem(at: old.appendingPathComponent(name)) }
      Logger.app.info("WatchLibrary: moved the store from Caches to \(new.path, privacy: .public)")
      return true
    } catch {
      try? fileManager.removeItem(at: staging)
      Logger.app.error("WatchLibrary: moving the store out of Caches failed: \(error.localizedDescription)")
      return false
    }
  }

  /// Gone when the app quits: the fallback above, and the store of a fixture run, whose
  /// stand-in titles must never reach the viewer's Continue Watching.
  static func makeInMemoryContainer() -> ModelContainer {
    let memory = ModelConfiguration("Watch", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    // An in-memory store with a valid schema does not fail to open.
    // swiftlint:disable:next force_try
    return try! ModelContainer(for: schema, configurations: memory)
  }
}

// MARK: - Writer

/// Every write goes through here, off the main thread. The player calls in every ~10s,
/// so the caller never waits on disk.
@ModelActor
actor WatchLibraryWriter {

  func upsert(_ value: WatchRecordValue) {
    let key = value.key
    var descriptor = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.key == key })
    descriptor.fetchLimit = 1
    if let existing = try? modelContext.fetch(descriptor).first {
      existing.position = value.position
      existing.duration = value.duration
      existing.episode = value.episode
      existing.updatedAt = value.updatedAt
    } else {
      modelContext.insert(WatchRecord(key: key,
                                      itemID: value.itemID,
                                      season: value.season,
                                      episode: value.episode,
                                      position: value.position,
                                      duration: value.duration,
                                      updatedAt: value.updatedAt))
    }
    save()
  }

  func upsertSnapshot(itemID: Int, payload: Data) {
    var descriptor = FetchDescriptor<TitleSnapshot>(predicate: #Predicate { $0.itemID == itemID })
    descriptor.fetchLimit = 1
    if let existing = try? modelContext.fetch(descriptor).first {
      existing.payload = payload
      existing.updatedAt = Date()
    } else {
      modelContext.insert(TitleSnapshot(itemID: itemID, payload: payload, updatedAt: Date()))
    }
    save()
  }

  /// Some of a title's resume points; its payload stays for the ones left.
  func delete(keys: [String]) {
    for key in keys {
      try? modelContext.delete(model: WatchRecord.self, where: #Predicate { $0.key == key })
    }
    save()
  }

  func deleteAll(itemID: Int) {
    try? modelContext.delete(model: WatchRecord.self, where: #Predicate { $0.itemID == itemID })
    try? modelContext.delete(model: TitleSnapshot.self, where: #Predicate { $0.itemID == itemID })
    save()
  }

  private func save() {
    do {
      try modelContext.save()
    } catch {
      Logger.app.error("WatchLibrary: save failed: \(error.localizedDescription)")
    }
  }
}
