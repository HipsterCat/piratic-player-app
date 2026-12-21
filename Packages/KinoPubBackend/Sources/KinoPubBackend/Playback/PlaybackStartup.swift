//
//  PlaybackStartup.swift
//  KinoPubBackend
//
//  How long a stream may sit silent before the next candidate is tried. Connect /
//  ready-to-play is not first frame: a host can accept TCP and never paint.
//

import Foundation

/// Timeouts for opening a stream, and whether a stall still counts as "never started".
/// The player arms these; it does not invent new numbers at the call site.
public enum PlaybackStartup: Sendable {
  /// An HLS (or similar) link with another behind it may take this long to become ready.
  /// A blocked host answers nothing, and the system walks its addresses slowly; a working
  /// CDN is ready well within this. Matches the old `backupStartTimeout`.
  public static let backupReady: TimeInterval = 8

  /// A progressive MP4 opens slower than HLS: AVFoundation reads its header in ~1 MB
  /// range requests. Measured 11–13 s to `readyToPlay` for 480p–1080p.
  public static let progressiveReady: TimeInterval = 20

  /// The last link in the chain, or a lone link, gets this long before giving up.
  public static let lastLinkReady: TimeInterval = 25

  /// After `play()`, how long we wait for the picture to actually move. Distinct from
  /// `readyToPlay`: a host that accepted the socket and returned a stalled or empty
  /// stream can sit ready forever with a black screen.
  public static let firstFrame: TimeInterval = 10

  /// Ready-to-play budget for the link about to load.
  public static func readyTimeout(hasBackup: Bool, progressive: Bool, lastChance: Bool) -> TimeInterval {
    if lastChance || !hasBackup { return lastLinkReady }
    return progressive ? progressiveReady : backupReady
  }

  /// Auto-fallback to another source is only for a start that never showed a frame.
  /// Mid-play stays recover-then-ask; switching behind the viewer's back after they
  /// have been watching is the case Sasha ruled out (2026-12-11).
  public static func shouldFallbackToNextCandidate(isPreparing: Bool, sawFirstFrame: Bool) -> Bool {
    isPreparing && !sawFirstFrame
  }

  /// First remaining candidate that has not already been tried this start.
  public static func nextCandidate<ID: Hashable>(tried: Set<ID>, among candidates: [ID]) -> ID? {
    candidates.first { !tried.contains($0) }
  }
}
