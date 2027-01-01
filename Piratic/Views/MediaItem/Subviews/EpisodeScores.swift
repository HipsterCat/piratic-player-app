//
//  EpisodeScores.swift
//  Piratic
//
//  A series' episode scores as one overview: what the «Оценки серий» page is opened with,
//  and how its board is put together (Sasha, 2026-12-23).
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import SwiftUI
import PiraticUI

/// Everything the «Оценки серий» page is opened with: the scores themselves are two cached
/// answers for the whole series, asked by the card that leads here.
struct EpisodeScores: Hashable {
  let item: MediaItem
  let identity: MediaIdentity?
  let imdb: String?
  /// Nil for a title Кинопаб does not have.
  let kinopub: Int?
  /// The episodes the title page has already loaded.
  let known: [EpisodeSchedule]
  let seasons: [SeasonSummary]
  /// Nothing from here on has aired, whatever score it already has.
  let next: EpisodeRef?

  var noun: EpisodeNoun { EpisodeNoun.of(item.id) == .issue ? .issue : .of(kinopub) }

  /// By the series: a season loaded since the push is not another destination.
  static func == (lhs: Self, rhs: Self) -> Bool { lhs.item.id == rhs.item.id }
  func hash(into hasher: inout Hasher) { hasher.combine(item.id) }

  /// Asks again when more of the series is known.
  var loadKey: String { "\(item.id)-\(imdb ?? "")-\(known.count)-\(next?.seasonNumber ?? 0)x\(next?.episodeNumber ?? 0)" }
}

#if !os(tvOS)

extension EpisodeScores {
  typealias Position = EpisodeScoreBoard.Position

  struct Loaded: Equatable {
    let board: EpisodeScoreBoard
    let episodes: [Position: EpisodeSchedule]
    /// IMDb's own numbers: the schedule and the stills of the same numbers are other episodes'.
    let isIMDbNumbered: Bool
  }

  /// The board, by the same score per episode as the season rail and the episode list.
  /// Nil where too few episodes are rated.
  @MainActor
  func load(from service: MetadataService, shown: TitleScoresPreference = .current) async -> Loaded? {
    let series = await service.seriesEpisodes(seriesIMDb: imdb, kinopub: kinopub ?? item.id, known: known)
    let rows = series.episodes
    // `next` is in the schedule's numbers.
    let coming = series.isIMDbNumbered ? nil : next.flatMap { next in
      next.airDate.map { $0 > Date() } == false ? nil
        : Position(season: next.seasonNumber, episode: next.episodeNumber)
    }
    // A known episode may have a row per language.
    var episodes: [Position: EpisodeSchedule] = [:]
    for (position, same) in Dictionary(grouping: rows, by: {
      Position(season: $0.seasonNumber, episode: $0.episodeNumber)
    }) {
      if let coming, position >= coming { continue }
      guard position.season > 0, let first = same.first,
            var episode = SeasonsRailView.enrichedSchedule(first, from: same), !episode.isUpcoming else { continue }
      episode.name = KinoEpisodeGrid.preferredName(same.compactMap(\.name), number: position.episode)
      episodes[position] = episode
    }
    let cells = episodes.compactMap { position, episode in
      SeasonsRailView.episodeScore(episode, scores: shown).map {
        EpisodeScoreBoard.Cell(season: position.season, episode: position.episode, score: $0)
      }
    }
    return EpisodeScoreBoard(cells: cells, episodeCount: episodes.count).map {
      Loaded(board: $0, episodes: episodes, isIMDbNumbered: series.isIMDbNumbered)
    }
  }

  func seasonName(_ number: Int) -> String {
    SeasonsRailView.seasonName(seasons.first { $0.seasonNumber == number }?.name, number: number)
  }
}

/// The page's state: the board, and the names, dates and stills of the seasons looked at.
@MainActor @Observable
final class EpisodeScoresModel {
  let payload: EpisodeScores
  private(set) var loaded: EpisodeScores.Loaded?
  /// The scores have been asked and there are too few.
  private(set) var isEmpty = false
  /// Names and dates, a season at a time.
  private var details: [EpisodeScores.Position: EpisodeSchedule] = [:]
  private var asked: Set<Int> = []

  init(payload: EpisodeScores) {
    self.payload = payload
  }

  func load(from service: MetadataService) async {
    guard loaded == nil else { return }
    let answer = await payload.load(from: service)
    guard !Task.isCancelled else { return }
    loaded = answer
    isEmpty = answer == nil
    guard let board = answer?.board else { return }
    for season in Set([board.highest, board.lowest].compactMap { $0?.season }).sorted() {
      await loadDetails(season: season, from: service)
    }
  }

  func loadDetails(season: Int, from service: MetadataService) async {
    guard loaded?.isIMDbNumbered == false, let identity = payload.identity, asked.insert(season).inserted else { return }
    let rows = await service.schedule(for: identity, season: season)
    guard !rows.isEmpty else {
      asked.remove(season)
      return
    }
    for row in rows where row.seasonNumber == season {
      details[.init(season: season, episode: row.episodeNumber)] = row
    }
  }

  func episode(_ position: EpisodeScores.Position) -> EpisodeSchedule? {
    details[position] ?? loaded?.episodes[position]
  }

  func name(_ position: EpisodeScores.Position) -> String? {
    EpisodeTitle.meaningful(loaded?.episodes[position]?.name, number: position.episode)
      ?? EpisodeTitle.meaningful(details[position]?.name, number: position.episode)
  }

  /// «6 сезон, 9 серия»; the number alone in a series of one season.
  func reference(_ position: EpisodeScores.Position) -> String {
    EpisodeText(season: position.season, number: position.episode, seasonCount: loaded?.board.seasons.count,
                noun: payload.noun)
      .formatted(.long)
  }
}

/// How an episode's score is coloured: the app's red to green (`ScoreSummaryTint`), stretched
/// over the scores episodes really get, or a whole series would be one green.
enum EpisodeScoreTint {
  static let range = 5.0...9.5

  static func color(_ score: Double) -> Color {
    let share = min(max((score - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    return ScoreSummaryTint.color(for: Int((10 + share * 80).rounded()))
  }

  /// The same colours up the chart's score axis.
  static func gradient(floor: Double) -> LinearGradient {
    let steps = 12
    let stops = (0...steps).map { step in
      let share = Double(step) / Double(steps)
      return Gradient.Stop(color: color(floor + (10 - floor) * share), location: share)
    }
    return LinearGradient(stops: stops, startPoint: .bottom, endPoint: .top)
  }
}

/// «311K оценок»: a shortened count takes the word for many, whatever its last digit was.
enum EpisodeVotesText {
  static func string(_ votes: Int) -> String? {
    guard votes > 0 else { return nil }
    let unit = votes < 1000 ? TraktDistributionCard.unit(votes) : "MediaItem_UnitRatingMany".localized
    return "\(CompactCountFormat.string(votes)) \(unit)"
  }
}
#endif
