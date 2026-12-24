//
//  EpisodeMarkStore.swift
//  Piratic
//
//  «Просмотрено» of episodes Кинопаб does not have: of a series it lacks, or the one it has
//  not got (Sasha, 2026-12-23: the circle on the right of the episode list is the watched
//  mark on every episode). By TMDB's numbers, on the device, and carried to the viewer's
//  other devices as their ratings are (`UserRatingStore`). Not in `LocalWatchProgressStore`:
//  its rows are places to resume from in Кинопаб's numbers, and would fill Continue Watching.
//

import Foundation
import Observation

@Observable
@MainActor
final class EpisodeMarkStore {
  static let shared = EpisodeMarkStore()
  static let storageKey = "episodeMarks.v1"

  /// Seconds since 1970 of the last change, below zero for a mark taken back: kept, so the
  /// other devices drop it too.
  typealias Marks = [String: [String: Int]]

  private(set) var marks: Marks

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let cloudStore: NSUbiquitousKeyValueStore?
  @ObservationIgnored private var syncEnabled: Bool
  @ObservationIgnored private var cloudObserver: NSObjectProtocol?
  private var cloud: NSUbiquitousKeyValueStore? { syncEnabled ? cloudStore : nil }

  init(defaults: UserDefaults = .standard, cloud: NSUbiquitousKeyValueStore? = .default) {
    self.defaults = defaults
    cloudStore = cloud
    syncEnabled = CloudDevice.isSyncEnabled(in: defaults)
    marks = Self.decode(defaults.data(forKey: Self.storageKey))
    guard let cloud else { return }
    cloudObserver = NotificationCenter.default.addObserver(
      forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.mergeFromCloud() }
    }
    mergeFromCloud()
  }

  /// The Settings switch (`SettingsCloudSync.setEnabled`).
  func setCloudSyncEnabled(_ enabled: Bool) {
    guard enabled != syncEnabled else { return }
    syncEnabled = enabled
    if enabled { mergeFromCloud() }
  }

  /// The title's episodes marked watched here, in TMDB's numbers.
  func watched(itemID: Int) -> Set<EpisodeNumber> {
    Set((marks[String(itemID)] ?? [:]).lazy.filter { $0.value > 0 }.compactMap { Self.number($0.key) })
  }

  func setWatched(_ watched: Bool, itemID: Int, episodes: [EpisodeNumber], at date: Date = Date()) {
    let stamp = Int(date.timeIntervalSince1970) * (watched ? 1 : -1)
    var title = marks[String(itemID)] ?? [:]
    for episode in episodes where ((title[Self.key(episode)] ?? 0) > 0) != watched {
      title[Self.key(episode)] = stamp
    }
    guard title != marks[String(itemID)] ?? [:] else { return }
    marks[String(itemID)] = title
    let data = Self.encode(marks)
    defaults.set(data, forKey: Self.storageKey)
    cloud?.set(data, forKey: Self.storageKey)
  }

  // MARK: - Storage

  /// The newer change per episode wins.
  nonisolated static func merged(_ mine: Marks, _ theirs: Marks) -> Marks {
    mine.merging(theirs) { a, b in a.merging(b) { abs($0) >= abs($1) ? $0 : $1 } }
  }

  private func mergeFromCloud() {
    guard let cloud else { return }
    let theirs = Self.decode(cloud.data(forKey: Self.storageKey))
    let next = Self.merged(marks, theirs)
    if next != marks {
      marks = next
      defaults.set(Self.encode(next), forKey: Self.storageKey)
    }
    if next != theirs { cloud.set(Self.encode(next), forKey: Self.storageKey) }
  }

  private nonisolated static func key(_ episode: EpisodeNumber) -> String { "\(episode.season)x\(episode.episode)" }

  private nonisolated static func number(_ key: String) -> EpisodeNumber? {
    let parts = key.split(separator: "x").compactMap { Int($0) }
    return parts.count == 2 ? EpisodeNumber(season: parts[0], episode: parts[1]) : nil
  }

  /// `{"-1396":{"3x10":1766500000}}`: the whole store shares iCloud's 1 MB with other settings.
  nonisolated static func encode(_ marks: Marks) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try? encoder.encode(marks)
  }

  nonisolated static func decode(_ data: Data?) -> Marks {
    data.flatMap { try? JSONDecoder().decode(Marks.self, from: $0) } ?? [:]
  }
}
