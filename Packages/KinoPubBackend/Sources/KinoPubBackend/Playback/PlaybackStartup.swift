//
//  PlaybackStartup.swift
//  KinoPubBackend
//
//  How long a stream may sit silent before the next candidate is tried. Connect /
//  ready-to-play is not first frame: a host can accept TCP and never paint. A host
//  can also answer 200 with a tiny error clip (Flex and similar) — that is a failed
//  start too, not a short film.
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

  /// A loaded stream this short, when the title is a full movie or episode, is a stub
  /// ("unavailable / blocked / subscribe") rather than the work. Flex and similar
  /// online cinemas return HTTP 200 and a playable 5–20 s clip. 60 s leaves room for
  /// those without catching a genuine short whose expected runtime is also short.
  public static let stubCeiling: TimeInterval = 60

  /// Only treat a short clip as a stub when the catalogue says the title runs at least
  /// this long. Below that, the video may itself be a trailer, a clip, or a short.
  public static let stubExpectedMinimum: TimeInterval = 10 * 60

  /// Ready-to-play budget for the link about to load.
  public static func readyTimeout(hasBackup: Bool, progressive: Bool, lastChance: Bool) -> TimeInterval {
    if lastChance || !hasBackup { return lastLinkReady }
    return progressive ? progressiveReady : backupReady
  }

  /// Auto-fallback to another source is only for a start that never showed a frame —
  /// or a stub clip that is not the title. Mid-play of the real work stays
  /// recover-then-ask; switching behind the viewer's back after they have been
  /// watching is the case Sasha ruled out (2026-12-11).
  public static func shouldFallbackToNextCandidate(isPreparing: Bool, sawFirstFrame: Bool,
                                                   isStubClip: Bool = false) -> Bool {
    if isStubClip { return true }
    return isPreparing && !sawFirstFrame
  }

  /// A playable HTTP 200 whose duration is a tiny error clip, not the movie or episode
  /// we opened. Never on trailers, live/indefinite streams, or when the expected
  /// runtime is unknown or itself short — those can legitimately be 10 s.
  public static func isStubClip(loadedSeconds: Double?, expectedSeconds: Double?,
                                isTrailer: Bool, isLive: Bool) -> Bool {
    if isTrailer || isLive { return false }
    guard let loaded = loadedSeconds, loaded.isFinite, loaded > 0, loaded < stubCeiling else {
      return false
    }
    guard let expected = expectedSeconds, expected.isFinite, expected >= stubExpectedMinimum else {
      return false
    }
    return true
  }

  /// Catalogue runtime for a film or episode, in seconds. Nil when we do not know —
  /// a missing number must not condemn a stream that might be a short.
  public static func expectedRuntime(of item: some PlayableItem) -> TimeInterval? {
    if let episode = item as? Episode, episode.duration > 0 {
      return TimeInterval(episode.duration)
    }
    if let variant = item as? PlaybackVariant, variant.duration > 0 {
      return TimeInterval(variant.duration)
    }
    if let media = item as? MediaItem {
      return filmRuntime(media)
    }
    if let video = item as? ExternalVideo {
      if case let .title(season?, episode?) = video.content,
         let seasons = video.title?.seasons,
         let match = seasons.first(where: { $0.number == season })?
          .episodes.first(where: { $0.number == episode }),
         match.duration > 0 {
        return TimeInterval(match.duration)
      }
      if let title = video.title { return filmRuntime(title) }
    }
    return nil
  }

  /// Seek a mid-play source switch onto the new item. Unknown duration keeps the
  /// position; a copy a few seconds shorter must not land past the end (that would
  /// look watched).
  public static func clampedPosition(_ seconds: TimeInterval, durationSeconds: TimeInterval?,
                                     headroom: TimeInterval = 1) -> TimeInterval {
    guard seconds.isFinite, seconds > 0 else { return 0 }
    guard let duration = durationSeconds, duration.isFinite, duration > 0 else { return seconds }
    let maxSeek = max(duration - max(headroom, 0), 0)
    return min(seconds, maxSeek)
  }

  /// The film or episode playing, for deciding whether a source switch is the same
  /// work in another stream. Trailers and live channels have none. Version number is
  /// ignored so a 24 fps / 48 fps swap of the same film still keeps the place.
  public struct TitlePlayIdentity: Hashable, Sendable {
    public let titleID: Int
    public let season: Int?
    public let episode: Int?

    public init(titleID: Int, season: Int?, episode: Int?) {
      self.titleID = titleID
      self.season = season
      self.episode = episode
    }
  }

  /// Nil when `item` is not the film or episode itself (a trailer, a clip, a channel).
  public static func titleIdentity(of item: some PlayableItem, playsTitle: Bool) -> TitlePlayIdentity? {
    guard playsTitle else { return nil }
    if let video = item as? ExternalVideo {
      guard case let .title(season, episode) = video.content else { return nil }
      if let mark = video.kinoPubMark {
        // A film's mark carries the version number in `video`; that is not an episode.
        return TitlePlayIdentity(
          titleID: mark.id,
          season: mark.season,
          episode: mark.season == nil ? nil : mark.video
        )
      }
      return TitlePlayIdentity(titleID: video.titleID, season: season, episode: episode)
    }
    let meta = item.metadata
    guard meta.id > 0 else { return nil }
    if item is MediaItem || item is PlaybackVariant {
      return TitlePlayIdentity(titleID: meta.id, season: nil, episode: nil)
    }
    return TitlePlayIdentity(titleID: meta.id, season: meta.season, episode: meta.video)
  }

  /// Same film or the same episode, in another source or edition. Different episodes
  /// of a series do not keep the playhead.
  public static func shouldPreservePosition(from: TitlePlayIdentity?, to: TitlePlayIdentity?) -> Bool {
    guard let from, let to, from.titleID == to.titleID, from.titleID > 0 else { return false }
    return from.season == to.season && from.episode == to.episode
  }

  /// First remaining candidate that has not already been tried this start.
  public static func nextCandidate<ID: Hashable>(tried: Set<ID>, among candidates: [ID]) -> ID? {
    candidates.first { !tried.contains($0) }
  }

  private static func filmRuntime(_ media: MediaItem) -> TimeInterval? {
    if let duration = media.primaryVideo?.duration, duration > 0 {
      return TimeInterval(duration)
    }
    if media.duration.average > 0 { return media.duration.average }
    if !media.isSeries, media.duration.total > 0 { return media.duration.total }
    return nil
  }
}
