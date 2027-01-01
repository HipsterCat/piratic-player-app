//
//  SourceRows.swift
//  Piratic
//

import CoreModels
import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticUI
import ProviderAddon

/// An episode in the official numbering (TMDB / TVmaze).
struct EpisodeNumbers: Hashable, Identifiable {
  let season: Int
  let episode: Int
  var id: Self { self }
}

/// What a list of sources asks each of them about: the film, or one episode (official numbering).
struct SourceQuery {
  var season: Int?
  var episode: Int?
  /// The list speaks of the series, so a row says how much of it the source has.
  var countsSeries = false
}

/// What Play opens on a source, on a page without Кинопаб.
struct SourceLead {
  /// Nil for a film.
  var episode: EpisodeNumbers?
  let resolve: @MainActor () async -> PlaybackAlternatives.Outcome
}

/// What a source has of a series.
struct SourceExtent {
  var seasons: [Int]
  /// Of the season asked about.
  var episodes: Int
  var noun: EpisodeNoun

  init(_ found: (seasons: [Int], episodes: Int), _ noun: EpisodeNoun) {
    self.noun = noun
    seasons = found.seasons
    episodes = found.episodes
  }

  /// «Сезоны 1–2» where the source has several seasons, «7 серий» for one.
  var text: String? {
    if seasons.count > 1, let first = seasons.first, let last = seasons.last {
      return String(format: String(localized: "VersionPicker_Seasons"), first, last)
    }
    guard episodes > 0 else { return nil }
    return String(format: "VersionPicker_EpisodeCount".localized(noun), episodes)
  }
}

extension PlaybackAlternatives.Outcome {
  init(_ video: ExternalVideo?, orFailed text: String) {
    self = video.map { .play($0, .trailer) } ?? .failed(text)
  }
}

extension PlaybackResolver {
  /// **Every source that plays the film or the episode here, a row each**, built by the source
  /// itself (`PlaybackSource.row`): the ones known to lack it, or silent, last.
  func versionSources(_ query: SourceQuery) -> [VersionSource] {
    var rows: [VersionSource] = []
    var missing: [VersionSource] = []
    func add(_ sources: [any PlaybackSource]) {
      for row in sources.compactMap({ $0.row(query, in: self) }) {
        if row.status == .missing { missing.append(row) } else { rows.append(row) }
      }
    }
    add(serverTitles.map { PlaybackSources.of($0.source.kind.rawValue) })
    add(PlaybackSources.services.filter { !$0.isFoundByName })
    // Lampac is a server, not a source: each source it found is its own row, under that
    // service's name and mark (Sasha, 2026-12-13: «это независимые кнопки должны быть»).
    for row in LampacPlaybackSource.rows(query, in: self) {
      // One row per service, the better of the two: Lampac's Filmix beside our guest SD. Only
      // once Lampac's copy really has it: a quality it hasn't shown is no reason (Sasha
      // 2026-12-14: «не нашелся же а обман получается»).
      if let own = rows.firstIndex(where: { $0.id == row.id }) {
        guard row.status == .ready, TitlePlaybackFacts.rank(row.facts) > TitlePlaybackFacts.rank(rows[own].facts)
        else { continue }
        rows.remove(at: own)
      }
      if row.status == .missing { missing.append(row) } else { rows.append(row) }
    }
    add(PlaybackSources.services.filter(\.isFoundByName))
    add(addonProviders.map { PlaybackSources.of($0.id.rawValue) })
    // Several Lampac modules are one service (three of them HDRezka): the row that has it, or
    // is still asking, stands for the ones that don't.
    return VersionSource.onePerService(rows + missing)
  }

  /// What a row does when pressed. It holds the title: the resolver finds nothing once that
  /// is gone.
  func press(_ open: @escaping @MainActor (PlaybackResolver) async -> PlaybackAlternatives.Outcome)
    -> @MainActor () async -> PlaybackAlternatives.Outcome {
    { [self, title] in
      let outcome = await open(self)
      withExtendedLifetime(title) {}
      return outcome
    }
  }
}

/// The words and marks of the sources' rows.
extension TitlePlaybackFacts {
  /// «2160p» / «1080p» / «480p» as the badges the hero draws: 4K, HD, SD (`badges/`).
  static func mark(label: String) -> String {
    let lower = label.lowercased()
    if lower.hasPrefix("4k") || lower.contains("2160") { return "4K" }
    let lines = Int(lower.prefix { $0.isNumber }) ?? 0
    return lines >= 720 ? "HD" : "SD"
  }

  /// Which of two copies is the better one; 0 where the quality is not known.
  static func rank(_ facts: TitlePlaybackFacts?) -> Int {
    switch facts?.quality.first { case "4K": 3; case "HD", "720p": 2; case "SD", "480p": 1; default: 0 }
  }

  @MainActor static func runtimeText(_ seconds: TimeInterval?) -> String? {
    guard let seconds, seconds > 0 else { return nil }
    return RuntimeText(seconds: seconds).formatted(MediaItemHeroView.runtimeLength)
  }
}
