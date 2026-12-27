//
//  MediaServerLibrary.swift
//  Piratic
//
//  A title on one of the viewer's own servers. What a server answers, and how, is
//  `CoreMediaServers`' and each service's own module's (`ProviderPlex`).
//

import CoreMediaServers
import Foundation

/// A title found on one server.
struct MediaServerTitle: Hashable, Sendable {
  let source: TVSource
  let itemIDs: [String]
  /// A series' episodes; empty for a film.
  var episodes: [MediaServerEpisode] = []

  /// The items that hold the film (no numbers) or the episode.
  func items(season: Int?, episode: Int?) -> [String] {
    guard let season, let episode else { return episodes.isEmpty ? itemIDs : [] }
    return episodes.filter { $0.covers(season: season, episode: episode) }.map(\.itemID)
  }

  /// The items a watched mark on the film or the episode goes to. A file of several episodes
  /// is watched with its last one.
  func itemsToMark(watched: Bool, season: Int?, episode: Int?) -> [String] {
    guard watched, let season, let episode else { return items(season: season, episode: episode) }
    return episodes.filter { $0.covers(season: season, episode: episode) && episode >= ($0.lastEpisode ?? 0) }.map(\.itemID)
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.source.id == rhs.source.id && lhs.itemIDs == rhs.itemIDs && lhs.episodes == rhs.episodes
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(source.id)
    hasher.combine(itemIDs)
  }
}
