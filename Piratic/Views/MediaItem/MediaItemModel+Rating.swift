//
//  MediaItemModel+Rating.swift
//  Piratic
//
//  The viewer's rating from `RatingSheet`: kept here, marked watched where that was asked,
//  and sent on to the connected services (`TrackerRatings`).
//

import Foundation
import KinoPubBackend
import PiraticMetadata
import PiraticUI

extension MediaItemModel {
  /// The page's seasons; TMDB's, without episodes, for a title Кинопаб lacks.
  private var ratedSeasons: [Season] { mediaItem.seasons ?? externalSeasons ?? [] }

  private var isSeriesTitle: Bool { external?.isSeries ?? mediaItem.isEpisodic }

  /// The film or the whole series.
  var titleRatingTarget: RatingTarget {
    let isSeries = isSeriesTitle
    let episodes = (mediaItem.seasons ?? []).flatMap(\.episodes)
    return RatingTarget(
      itemID: mediaItemId, isSeries: isSeries, name: mediaItem.displayTitle,
      detail: mediaItem.year > 0 ? String(mediaItem.year) : nil,
      artwork: posterLadder,
      isWatched: isExternal || !isSeries ? isWatched : !episodes.isEmpty && episodes.allSatisfy(\.isWatched))
  }

  /// The requests the title's cards make for its cover, so the sheet draws the file they
  /// already brought. The hero's own address is as wide as the screen: no card has it.
  private var posterLadder: [URL] {
    var ladder = MediaCard(mediaItem).coverLadder
    var route: URL?
    if let external {
      route = CoverArtwork.editedURL(
        AppContext.shared.metadataService.images.url(.poster, tmdb: external.tmdbKey,
                                                     width: PersonFilmography.posterPixelWidth),
        titleID: external.itemID)
    } else if ladder.isEmpty {
      route = CoverArtwork.workerPosterURL(kinopubID: mediaItemId, imdb: mediaItem.imdb,
                                           kinopoisk: mediaItem.kinopoisk).flatMap(URL.init(string:))
    }
    if let route, !ladder.contains(route) { ladder.insert(route, at: 0) }
    return ladder
  }

  func submitRating(_ target: RatingTarget, score: Int, watched: WatchedMoment?) {
    let store = UserRatingStore.shared
    let changed = store.score(itemID: target.itemID, season: target.season, episode: target.episode) != score
    store.setScore(score, itemID: target.itemID, season: target.season, episode: target.episode)
    // Before the mark below flips them.
    let covered = watched == nil ? [] : episodesToMark(target)
    if watched != nil, !target.isWatched { markWatchedHere(target) }
    hudToast = HudToast(systemImage: "star.fill", title: String(format: "Rating.yours.value".localized, score))
    guard let subject = trackerSubject(target) else { return }
    // At once, not after the schedule below: a removal in the meantime has to come last.
    if changed { TrackerSync.rate(subject, score: score) }
    guard let watched else { return }
    trackPageTask { [weak self] in
      guard let self else { return }
      TrackerSync.markWatched(subject, episodes: await self.officialNumbers(of: covered, target: target), at: watched)
    }
  }

  func removeRating(_ target: RatingTarget) {
    UserRatingStore.shared.setScore(nil, itemID: target.itemID, season: target.season, episode: target.episode)
    hudToast = HudToast(systemImage: "star.slash", title: "Rating.removed".localized)
    if let subject = trackerSubject(target) { TrackerSync.rate(subject, score: nil) }
  }

  /// This app's own mark. The model's marks are toggles, so only what is not watched yet.
  /// Кинопаб keeps no date with it: the chosen one goes to the services.
  private func markWatchedHere(_ target: RatingTarget) {
    guard target.isMarkable else { return }
    guard let number = target.season else {
      if target.isSeries, !isExternal { markAllEpisodesWatched() } else if !isWatched { toggleWatched() }
      return
    }
    guard let season = mediaItem.seasons?.first(where: { $0.number == number }) else { return }
    guard let episodeNumber = target.episode else { return markUnwatchedInSeason(season) }
    if let episode = season.episodes.first(where: { $0.number == episodeNumber }), !episode.showsWatched {
      toggleWatched(episode: episode, season: season)
    }
  }

  /// The season's or the series' episodes as the mark finds them, in the page's numbers.
  private func episodesToMark(_ target: RatingTarget) -> [CoveredEpisode] {
    guard target.isSeries, target.episode == nil else { return [] }
    return (mediaItem.seasons ?? []).filter { target.season == nil || $0.number == target.season }
      .flatMap { season in
        season.episodes.map {
          CoveredEpisode(number: EpisodeNumber(season: season.number, episode: $0.number), isWatched: $0.isWatched,
                         isPlayable: EpisodePlayability.onService(fileCount: $0.files.count, durationSeconds: $0.duration))
        }
      }
  }

  private struct CoveredEpisode {
    let number: EpisodeNumber
    let isWatched: Bool
    /// Кинопаб has it: out, whatever its date says (`SeasonsRailView.clocksOut`).
    let isPlayable: Bool
  }

  /// The page's own number where the grid gave no other; nil when TMDB has a different
  /// episode under it (Кинопаб's extra beside it), which must not get this one's mark.
  private func unmatchedNumber(_ number: EpisodeNumber) -> EpisodeNumber? {
    officialEpisodes.contains { $0.seasonNumber == number.season && $0.episodeNumber == number.episode } ? nil : number
  }

  /// What the mark covers of them, in TMDB's numbering, as the services count: those not
  /// watched yet, or all when everything out is (a second viewing with its own date). A page without Кинопаб has only
  /// TMDB's list: what has aired of it.
  private func officialNumbers(of covered: [CoveredEpisode], target: RatingTarget) async -> [EpisodeNumber] {
    guard target.isSeries else { return [] }
    if let episode = target.episode {
      let own = EpisodeNumber(season: target.season ?? 1, episode: episode)
      return [target.official ?? unmatchedNumber(own)].compactMap { $0 }
    }
    guard covered.isEmpty else {
      for season in Set(covered.map(\.number.season)).sorted() { await ensureOfficialSeasonSchedule(season) }
      let out = covered.compactMap { one -> (number: EpisodeNumber, isWatched: Bool)? in
        guard let matched = officialNumbers(kinoSeason: one.number.season, episode: one.number.episode) else {
          return unmatchedNumber(one.number).map { ($0, one.isWatched) }
        }
        let isAhead = officialEpisodes.contains {
          $0.seasonNumber == matched.season && $0.episodeNumber == matched.episode && $0.isUpcoming
        }
        guard !isAhead || one.isPlayable else { return nil }
        return (EpisodeNumber(season: matched.season, episode: matched.episode), one.isWatched)
      }
      let unwatched = out.filter { !$0.isWatched }
      return (unwatched.isEmpty ? out : unwatched).map(\.number)
    }
    let seasons = target.season.map { [target.official?.season ?? $0] } ?? ratedSeasons.map(\.number)
    for season in seasons { await ensureOfficialSeasonSchedule(season) }
    let aired = officialEpisodes.filter { row in
      seasons.contains(row.seasonNumber) && row.airDate.map { $0 <= Date() } == true
    }
    return Array(Set(aired.map { EpisodeNumber(season: $0.seasonNumber, episode: $0.episodeNumber) }))
  }

  /// Nil: an episode the services would take for another one. Its rating stays here.
  private func trackerSubject(_ target: RatingTarget) -> TrackerSync.Subject? {
    if target.official == nil, let season = target.season, let episode = target.episode,
       unmatchedNumber(EpisodeNumber(season: season, episode: episode)) == nil { return nil }
    return TrackerSync.Subject(itemID: target.itemID, isSeries: target.isSeries,
                               season: target.season.map { target.official?.season ?? $0 },
                               episode: target.episode.map { target.official?.episode ?? $0 },
                               isSingleSeason: target.isSeries && ratedSeasons.count == 1)
  }
}
