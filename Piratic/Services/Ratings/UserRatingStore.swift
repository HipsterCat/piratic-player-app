//
//  UserRatingStore.swift
//  Piratic
//
//  The viewer's own ratings, 1–10, of films, series, seasons and episodes (Sasha,
//  2026-12-23: «оценки каждой серии, сезона и тайтла с проставлением времени»). Kept on the
//  device and carried to the viewer's other devices by the iCloud key-value store, as local
//  follows are (`LocalFollowStore`). Кинопаб has only a thumb that can't be taken back, so a
//  rating never becomes one; the connected services get it through `TrackerOutbox`.
//

import Foundation
import Observation

/// One rating. A score of 0 is one taken back, kept so the other devices drop it too.
struct UserRating: Equatable, Sendable {
  var score: Int
  var ratedAt: Date
}

@Observable
@MainActor
final class UserRatingStore {
  static let shared = UserRatingStore()
  static let scores = 1...10
  static let storageKey = "userRatings.v1"

  private(set) var records: [String: UserRating]

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let cloudStore: CloudKeyValueStore?
  @ObservationIgnored private var syncEnabled: Bool
  @ObservationIgnored private var cloudReader: CloudKeyValueStore.Reader?
  private var cloud: CloudKeyValueStore? { syncEnabled ? cloudStore : nil }

  init(defaults: UserDefaults = .standard, cloud: CloudKeyValueStore? = .shared) {
    self.defaults = defaults
    cloudStore = cloud
    syncEnabled = CloudDevice.isSyncEnabled(in: defaults)
    records = Self.decode(defaults.data(forKey: Self.storageKey))
    guard let cloud else { return }
    let key = Self.storageKey
    cloudReader = cloud.reader(.key(key), isOn: { true }, decode: { Self.decode($0[key] as? Data) },
                               deliver: { [weak self] in self?.merge($0) })
    if syncEnabled { cloudReader?.read() }
  }

  /// The Settings switch (`SettingsCloudSync.setEnabled`).
  func setCloudSyncEnabled(_ enabled: Bool) {
    guard enabled != syncEnabled else { return }
    syncEnabled = enabled
    if enabled { cloudReader?.read() }
  }

  /// The viewer's score: of the title, of its season, or of an episode. `season` and
  /// `episode` are the page's own numbers (`Season.number`, `Episode.number`).
  func score(itemID: Int, season: Int? = nil, episode: Int? = nil) -> Int? {
    guard let score = records[Self.key(itemID: itemID, season: season, episode: episode)]?.score, score > 0 else { return nil }
    return score
  }

  /// Nil takes the rating back.
  func setScore(_ score: Int?, itemID: Int, season: Int? = nil, episode: Int? = nil, at date: Date = Date()) {
    let score = score.map { min(max($0, Self.scores.lowerBound), Self.scores.upperBound) } ?? 0
    let key = Self.key(itemID: itemID, season: season, episode: episode)
    guard score != records[key]?.score ?? 0 else { return }
    // Whole seconds, as stored: a fraction only here would beat a newer change read back.
    records[key] = UserRating(score: score, ratedAt: Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)))
    let data = Self.encode(records)
    defaults.set(data, forKey: Self.storageKey)
    cloud?.set(data, forKey: Self.storageKey)
  }

  // MARK: - Storage

  nonisolated static func key(itemID: Int, season: Int?, episode: Int?) -> String {
    [itemID, season, episode].compactMap { $0.map(String.init) }.joined(separator: ":")
  }

  /// The newer change per rating wins.
  static func merged(_ mine: [String: UserRating], _ theirs: [String: UserRating]) -> [String: UserRating] {
    mine.merging(theirs) { a, b in a.ratedAt >= b.ratedAt ? a : b }
  }

  /// `theirs` was read a moment ago: what the viewer changed here since is in `records` and
  /// goes out with the rest.
  private func merge(_ theirs: [String: UserRating]) {
    guard let cloud else { return }
    let next = Self.merged(records, theirs)
    if next != records {
      records = next
      defaults.set(Self.encode(next), forKey: Self.storageKey)
    }
    if next != theirs { cloud.set(Self.encode(next), forKey: Self.storageKey) }
  }

  /// `{"123:1:4":[8,1766500000]}`: the whole store shares iCloud's 1 MB with other settings.
  static func encode(_ records: [String: UserRating]) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try? encoder.encode(records.mapValues { [$0.score, Int($0.ratedAt.timeIntervalSince1970)] })
  }

  nonisolated static func decode(_ data: Data?) -> [String: UserRating] {
    guard let data, let raw = try? JSONDecoder().decode([String: [Int]].self, from: data) else { return [:] }
    return raw.compactMapValues { value in
      guard value.count == 2 else { return nil }
      return UserRating(score: value[0], ratedAt: Date(timeIntervalSince1970: TimeInterval(value[1])))
    }
  }
}
