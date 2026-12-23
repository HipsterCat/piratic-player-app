//
//  TitlePageFacts.swift
//  Piratic
//
//  The few facts a title page needs to stand still from its first frame, kept on disk
//  between launches.
//

import Foundation
import PiraticMetadata
import PiraticUI

/// What a kino.pub title's page knew when it was last open and its first frame depends on:
/// how many episodes a season has (where the episode rail stands), the season's episodes
/// (the hero's synopsis), the scores, the age rating, the bookmark folders. Without them a
/// page known by heart opened as if for the first time: the rail stood on the last episode
/// with an empty row after it and then jumped (Sasha, 2026-12-23: «больше всего беспокоит
/// изначальное знание о том сколько серий всего»).
///
/// `TitlePageMemory` holds the whole page for this session; this is the part of it that
/// outlives the session. Every value is asked again as always and corrected in place.
struct TitlePageFacts: Codable {
  /// What the facts depend on: other sources or another language, and they are not drawn.
  struct Context: Codable, Equatable {
    let sources: Set<MetadataSourceID>
    let usesTitleCard: Bool
    let language: String?
  }

  let context: Context
  var savedAt = Date()
  var folderIDs: Set<Int> = []
  var tmdbID: Int?
  var status: String?
  var ageRating: String?
  var tmdbRating: Double?
  var tmdbVotes: Int?
  /// IMDb's and Kinopoisk's newer numbers, drawn over the ones Кинопаб sends.
  var relayedIMDbRating: Double?
  var relayedIMDbVotes: Int?
  var relayedKinopoiskRating: Double?
  var relayedKinopoiskVotes: Int?
  var ratings: [ExternalRating] = []
  var seasons: [SeasonSummary] = []
  /// Seasons to come and the run of the show: the rail's season cards and the hero's status.
  /// Coming after the first frame, a second season put season cards before the episodes and
  /// pushed the whole row aside.
  var announcedSeasons: [SeasonSummary] = []
  var nextEpisode: EpisodeRef?
  var lastEpisode: EpisodeRef?
  var seriesType: String?
  var inProduction: Bool?
  var numberOfSeasons: Int?
  var numberOfEpisodes: Int?
  var firstAirDate: Date?
  var lastAirDate: Date?
  /// One season's episodes: the one Play opens.
  var episodes: [EpisodeSchedule] = []
  var heroEpisodeScores: HeroEpisodeScores?

  /// A season longer than this is not kept: the file is read before the first frame.
  static let maximumEpisodes = 200
}

/// MyShows' and soap4.me's scores of the episode the hero speaks of.
struct HeroEpisodeScores: Codable, Equatable {
  let season: Int
  let episode: Int
  var extras: [MediaScores.Extra]

  /// Another episode's scores are never drawn.
  func extras(for schedule: EpisodeSchedule?) -> [MediaScores.Extra] {
    schedule?.seasonNumber == season && schedule?.episodeNumber == episode ? extras : []
  }
}

/// `TitlePageFacts` on disk: a small JSON file per title in `Caches/`, the last
/// `limit` titles.
@MainActor
final class TitlePageFactsStore {
  static let shared = TitlePageFactsStore()

  nonisolated static let limit = 200
  static let maximumAge: TimeInterval = 30 * 24 * 3600

  private let directory: URL
  /// Files are written off the main actor, in order.
  private let queue = DispatchQueue(label: "Piratic.TitlePageFacts", qos: .utility)

  init(directory: URL? = nil) {
    self.directory = directory
      ?? (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("TitlePageFacts", isDirectory: true)
  }

  func facts(id: Int, now: Date = Date()) -> TitlePageFacts? {
    guard let data = try? Data(contentsOf: url(id)),
          let facts = try? JSONDecoder().decode(TitlePageFacts.self, from: data),
          now.timeIntervalSince(facts.savedAt) < Self.maximumAge else { return nil }
    return facts
  }

  func save(_ facts: TitlePageFacts, id: Int) {
    let url = url(id)
    let directory = directory
    queue.async {
      guard let data = try? JSONEncoder().encode(facts) else { return }
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try? data.write(to: url, options: .atomic)
      Self.prune(directory)
    }
  }

  func remove(id: Int) {
    let url = url(id)
    queue.sync { try? FileManager.default.removeItem(at: url) }
  }

  /// On sign-out too: the bookmarks in it are the account's.
  func clear() {
    let directory = directory
    queue.sync { try? FileManager.default.removeItem(at: directory) }
  }

  /// Everything saved so far is on disk.
  func flush() {
    queue.sync {}
  }

  private func url(_ id: Int) -> URL {
    directory.appendingPathComponent("\(id).json")
  }

  nonisolated private static func prune(_ directory: URL) {
    let key = URLResourceKey.contentModificationDateKey
    guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [key]),
          files.count > limit else { return }
    let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast) }
    for (file, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(limit) {
      try? FileManager.default.removeItem(at: file)
    }
  }
}
