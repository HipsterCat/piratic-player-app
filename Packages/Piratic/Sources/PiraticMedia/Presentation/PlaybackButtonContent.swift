//
//  PlaybackButtonContent.swift
//

import Foundation

/// What the detail page's primary play control should show.
///
/// Prefer the resume case with a mini progress bar (same capsule as Continue
/// Watching cards). Season/episode are numbers — the UI formats them via
/// `MediaActionCopy` (`1 сезон, 2 серия` / `S1, E2`).
public enum PlaybackButtonContent: Equatable, Sendable {
  /// Mid-title: progress bar + episode label *or* remaining minutes (not both).
  case resume(progress: Double, season: Int?, episode: Int?, durationSeconds: Int)
  /// Fresh start, or the next unwatched episode after finishing a previous one.
  case play(season: Int?, episode: Int?)
  /// Fully watched. Series carry the episode Replay would reopen (usually S1E1).
  case playAgain(season: Int?, episode: Int?)

  /// The same state, with the season number the chips use once a grid has been aligned.
  public func replacingSeason(_ season: Int) -> PlaybackButtonContent {
    switch self {
    case .resume(let progress, _, let episode, let duration):
      return .resume(progress: progress, season: season, episode: episode, durationSeconds: duration)
    case .play(_, let episode):
      return .play(season: season, episode: episode)
    case .playAgain(_, let episode):
      return .playAgain(season: season, episode: episode)
    }
  }
}
