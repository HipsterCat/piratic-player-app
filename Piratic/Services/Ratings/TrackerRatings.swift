//
//  TrackerRatings.swift
//  Piratic
//
//  The viewer's rating and the time they say they watched, for the connected services
//  (Sasha, 2026-12-23). What each one takes: docs/providers/viewer-ratings.md.
//

import CoreModels
import Foundation

extension TrackerPreferences {
  static let traktRatingsKey = "traktRatingsEnabled"
  static let wetrakrRatingsKey = "wetrakrRatingsEnabled"
  static let simklRatingsKey = "simklRatingsEnabled"
  static let shikimoriRatingsKey = "shikimoriRatingsEnabled"
  static let anilistRatingsKey = "anilistRatingsEnabled"
}

extension TrackerSync {
  typealias Subject = TrackerSubject

  /// Queues a rating (nil: taken back) for every service that takes it and is switched on.
  static func rate(_ subject: Subject, score: Int?, at date: Date = Date()) {
    let takers = trackers.filter { $0.tracker.rates(subject) && $0.integration.isTracking(.ratings) }
    TrackerOutbox.shared.enqueue(takers.map { one in
      var job = TrackerJob(service: one.tracker.id, kinopubID: subject.itemID,
                           season: one.tracker.ratedSeason(of: subject), episode: subject.episode, watchedAt: date)
      job.score = score ?? 0
      job.isSeries = subject.isSeries
      return job
    })
  }

  /// Queues the watched mark with its date. `episodes` are the ones it covers (empty: a film).
  static func markWatched(_ subject: Subject, episodes: [EpisodeNumber], at moment: WatchedMoment) {
    guard !subject.isSeries || !episodes.isEmpty else { return }
    let now = Date()
    TrackerOutbox.shared.enqueue(trackers.filter { $0.integration.isTracking(.watched) }.flatMap { one in
      var job = TrackerJob(service: one.tracker.id, kinopubID: subject.itemID, season: subject.season,
                           episode: subject.episode, watchedAt: now)
      job.isSeries = subject.isSeries
      switch moment {
      case .now: job.playedAt = now
      case .date(let date): job.playedAt = date
      case .unknown: break
      }
      return one.tracker.marks(job, of: subject, plays: episodes, at: moment)
    })
  }
}
