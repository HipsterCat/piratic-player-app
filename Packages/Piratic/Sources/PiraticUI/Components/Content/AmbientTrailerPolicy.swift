//
//  AmbientTrailerPolicy.swift
//  PiraticUI
//
//  Pure policy for the muted hero trailer: who owns the live `AVPlayer`, when it
//  plays or pauses, and when the scrolled-down wash may cover it. The player itself
//  stays in the app (`TrailerPreviewModel`); this file is the state machine that
//  file follows, so the handoff and the Apple TV focus model can be tested without
//  a screen or a stream.
//

import CoreGraphics
import Foundation

// MARK: - Chrome

/// Numbers the ambient preview is allowed: a muted backdrop, not a film.
public enum AmbientTrailerChrome {
  /// HDMI must never resync for a preview (`preferredDisplayCriteria` stays off).
  public static let appliesPreferredDisplayCriteria = false
  /// Cap at 1080p — a 4K Apple TV still gets a still-sized stream.
  public static let maximumResolution = CGSize(width: 1920, height: 1080)
  /// The heaviest segment, not the average: 1080p trailers average 2–5 Mbit/s with peaks
  /// to ~10. At 8 the honest peaks our worker states for TVOE's ladders left 720p on top
  /// (2026-12-22). The ladder cap may lower it further (`HLSLadderCap`).
  public static let peakBitRate: Double = 12_000_000
  /// Reveal the video layer only once `isReadyForDisplay`, over this fade.
  public static let fadeInDuration: TimeInterval = 1.2
  /// The hero's still comes back over this when its trailer pauses out of sight.
  public static let fadeOutDuration: TimeInterval = 0.6
  /// Paused frame stays up this long after a slide leaves, then the player is released.
  public static let slideHoldDuration: TimeInterval = 1.0
}

// MARK: - Reserve

/// How much of a trailer is loaded before it is shown, and when one that stopped moving
/// gives the picture back. Shown on its first frame, a trailer from a slow CDN stood over
/// the still as a frozen frame (Sasha, 2026-12-26).
public enum AmbientTrailerReserve {
  /// Seconds loaded ahead that carry a trailer over a link a little slower than it.
  public static let target: Double = 20
  /// Enough when it loads at least `fastRatio` times faster than it plays.
  public static let fastTarget: Double = 8
  public static let fastRatio: Double = 2
  /// What the player is asked to keep ahead: past `target`, not the whole trailer.
  public static let forwardBuffer: TimeInterval = 30
  /// No reserve by then: the link cannot carry it. The next source is tried, or the still stays.
  public static let patience: Double = 30
  /// Not a single second more in this long: the source is not answering, or drops every
  /// request (ivi's CDN from abroad, 2026-12-26). Slow ones take up to 20 s to begin.
  public static let idlePatience: Double = 10
  public static let openPatience: Double = 20
  /// A source given up on is not asked again for this long.
  public static let failureMemory: TimeInterval = 600
  /// Playing, but on the same frame for this long: stalled.
  public static let stallAfter: Double = 1.5
  /// Stalls refilled before the trailer is dropped for good.
  public static let maxStalls = 2
  /// Ready with no frame drawn for this long: the bar stops promising one.
  public static let framePatience: Double = 8

  /// `ahead`: seconds loaded past the playhead; `remaining`: seconds left to play (not
  /// finite when unknown); `loadingFor`: seconds spent loading them.
  public static func isEnough(ahead: Double, remaining: Double, loadingFor: Double) -> Bool {
    guard ahead > 0 else { return false }
    let wanted = remaining.isFinite && remaining > 0 ? min(target, remaining / 2) : target
    return ahead >= wanted || (ahead >= fastTarget && ahead >= loadingFor * fastRatio)
  }
}

// MARK: - Signed URL

/// CDN query `e=` (and `expires=`) as a unix expiry, when it looks like one.
public enum AmbientTrailerURL {
  /// Unix seconds that could be a 2001…2097 date — not a short flag or a hex token.
  private static let unixRange: ClosedRange<TimeInterval> = 1_000_000_000...4_000_000_000

  public static func expiryDate(of url: URL) -> Date? {
    guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
      return nil
    }
    for name in ["e", "expires", "Expires"] {
      guard let raw = items.first(where: { $0.name == name })?.value,
            let seconds = TimeInterval(raw),
            unixRange.contains(seconds) else { continue }
      return Date(timeIntervalSince1970: seconds)
    }
    return nil
  }

  public static func isExpired(_ url: URL, now: Date = Date()) -> Bool {
    guard let expiry = expiryDate(of: url) else { return false }
    return expiry <= now
  }
}

// MARK: - Handoff

public enum AmbientTrailerSurface: Equatable, Sendable {
  case home
  case details
}

public struct AmbientTrailerIdentity: Hashable, Sendable {
  public var itemID: Int
  public var url: URL

  public init(itemID: Int, url: URL) {
    self.itemID = itemID
    self.url = url
  }

  /// Same title, same stream — the live player can move. Query strings (signed links)
  /// are part of identity: a rotated signature is a new stream.
  public func matches(_ other: AmbientTrailerIdentity) -> Bool {
    itemID == other.itemID && url == other.url
  }

  /// Same title when the other side has not resolved a URL yet (Details opening
  /// from the banner, stream still loading).
  public func matchesItem(_ itemID: Int) -> Bool {
    self.itemID == itemID
  }
}

/// What a surface should do with the live player after a claim or a release.
public enum AmbientTrailerCommand: Equatable, Sendable {
  /// This surface already owns the live player — leave it running.
  case keepPlaying
  /// Take the other surface's live `AVPlayer` / `AVPlayerItem` without stopping.
  case adoptLive
  /// Build a new player for this identity.
  case startNew
  /// A slide-exit hold is still parked for this identity: cancel the release, play.
  case resumeHold
  /// Keep the player, pause it (overlay, focus left the hero, scrolled down).
  case pause
  /// Pause, keep the current frame on screen, schedule a delayed teardown.
  case pauseAndHold(generation: Int)
  /// The delayed slide-exit hold elapsed: drop the player if this generation is current.
  case teardownHold(generation: Int)
  /// Drop the player now (stop, error, expired URL, or a hold that was superseded).
  case teardown
  /// Stay on the still — expired URL, or nothing to do.
  case skip
}

/// Who holds the one ambient `AVPlayer`, keyed by title and trailer URL.
public struct AmbientTrailerHandoff: Equatable, Sendable {
  public var owner: AmbientTrailerSurface?
  public var identity: AmbientTrailerIdentity?
  /// Slide-exit: the paused identity waiting for `teardownHold`, if any.
  public var holdIdentity: AmbientTrailerIdentity?
  public var holdGeneration: Int = 0

  public init() {}

  public var isHolding: Bool { holdIdentity != nil }

  /// A surface wants this identity on screen.
  public mutating func claim(_ surface: AmbientTrailerSurface,
                             identity: AmbientTrailerIdentity,
                             urlExpired: Bool) -> AmbientTrailerCommand {
    if urlExpired { return .skip }
    if let hold = holdIdentity, hold.matches(identity) {
      owner = surface
      self.identity = identity
      holdIdentity = nil
      return .resumeHold
    }
    if owner == surface, let current = self.identity, current.matches(identity) {
      return .keepPlaying
    }
    if let current = self.identity, current.matches(identity), owner != nil, owner != surface {
      owner = surface
      return .adoptLive
    }
    if owner == surface, let current = self.identity, current.matchesItem(identity.itemID),
       current.url == identity.url {
      return .keepPlaying
    }
    owner = surface
    self.identity = identity
    holdIdentity = nil
    return .startNew
  }

  /// Details (or Home) knows the title but not the URL yet: adopt if the live player
  /// is already this title.
  public mutating func claimItem(_ surface: AmbientTrailerSurface, itemID: Int) -> AmbientTrailerCommand {
    if let hold = holdIdentity, hold.matchesItem(itemID) {
      owner = surface
      identity = hold
      holdIdentity = nil
      return .resumeHold
    }
    guard let current = identity, current.matchesItem(itemID), owner != nil else { return .skip }
    if owner == surface { return .keepPlaying }
    owner = surface
    return .adoptLive
  }

  /// The surface is leaving for a reason. Overlay and focus loss pause; a push to the
  /// other surface for the same title leaves the player running for `claim` to adopt;
  /// a slide change parks the frame.
  public mutating func release(_ surface: AmbientTrailerSurface,
                               reason: AmbientTrailerReleaseReason) -> AmbientTrailerCommand {
    switch reason {
    case .stop, .failed:
      guard owner == surface || (owner == nil && holdIdentity != nil) else { return .skip }
      clear()
      return .teardown
    case .overlay, .focusLost, .scrolledDown:
      guard owner == surface else { return .skip }
      return .pause
    case .pageCovered:
      // The other surface will `claim` the same identity. Keep playing; do not pause.
      guard owner == surface else { return .skip }
      return .keepPlaying
    case .slideExit:
      guard owner == surface, let current = identity else { return .skip }
      holdGeneration += 1
      holdIdentity = current
      owner = nil
      identity = nil
      return .pauseAndHold(generation: holdGeneration)
    }
  }

  /// The delayed slide-exit elapsed. Ignore a stale generation (the user came back,
  /// or a newer slide already replaced the hold).
  public mutating func holdElapsed(_ generation: Int) -> AmbientTrailerCommand {
    guard generation == holdGeneration, holdIdentity != nil else { return .skip }
    holdIdentity = nil
    if owner == nil { identity = nil }
    return .teardownHold(generation: generation)
  }

  /// Popping back: the covered surface is in front again. If we still own the player
  /// as the other surface, hand it back without stopping.
  public mutating func reclaim(_ surface: AmbientTrailerSurface) -> AmbientTrailerCommand {
    if let hold = holdIdentity, owner == nil {
      owner = surface
      identity = hold
      holdIdentity = nil
      return .resumeHold
    }
    guard identity != nil else { return .skip }
    if owner == surface { return .keepPlaying }
    if owner != nil {
      owner = surface
      return .adoptLive
    }
    return .skip
  }

  private mutating func clear() {
    owner = nil
    identity = nil
    holdIdentity = nil
  }
}

/// Why `HeroVideoSource.want` was called with nil / a new id.
public enum AmbientTrailerWantReason: Equatable, Sendable {
  case settled
  case unfocusedOrScrolled
  case overlay
  case slideExit
  case pageCovered
}

public enum AmbientTrailerReleaseReason: Equatable, Sendable {
  /// Sheet, alert, or the tvOS sidebar — pause, never the scroll-down wash.
  case overlay
  /// Focus left the hero into the page body.
  case focusLost
  /// Actual vertical scroll past the hero.
  case scrolledDown
  /// This surface is under a pushed page (banner → Details): keep playing for handoff.
  case pageCovered
  /// The Home hero is turning to another title.
  case slideExit
  /// Explicit stop (flag off, real playback, end of trailer).
  case stop
  /// The stream failed: back to the still.
  case failed
}

// MARK: - Focus / overlay / blur

/// Inputs the Apple TV focus engine and the page scroll actually know.
public struct AmbientTrailerFocusInput: Equatable, Sendable {
  /// Focus is on a hero control (Play / Details / the banner buttons).
  public var heroFocused: Bool
  /// A sheet, alert, cover, or the tvOS sidebar has focus.
  public var overlayActive: Bool
  /// How far the page has actually scrolled down, 0 at rest. Not an inset jitter.
  public var scrollOffset: CGFloat
  /// The page is on screen, not under a push.
  public var pageVisible: Bool
  /// A slide turn is painting the next still.
  public var turning: Bool

  public init(heroFocused: Bool,
              overlayActive: Bool,
              scrollOffset: CGFloat,
              pageVisible: Bool,
              turning: Bool = false) {
    self.heroFocused = heroFocused
    self.overlayActive = overlayActive
    self.scrollOffset = scrollOffset
    self.pageVisible = pageVisible
    self.turning = turning
  }
}

/// Play when the hero actually has focus and nothing is over it. The scroll-down
/// wash follows only the scroll offset — opening the sidebar is not a scroll.
public struct AmbientTrailerFocusPolicy: Equatable, Sendable {
  /// Recede / wash starts after this many points of real downward scroll.
  public static let blurStart: CGFloat = 1
  /// Playback pauses once the hero has receded this far (matches `TVPageHeroCarousel`
  /// stage `.receded` at ~0.3 of a 12 % screen span, but the policy itself takes
  /// points so tests do not need a screen).
  public static let pauseScroll: CGFloat = 24

  public var shouldPlay: Bool
  /// Dim / wash the picture because the user scrolled down. Never because the
  /// sidebar or a sheet took focus.
  public var applyScrollBlur: Bool
  public var release: AmbientTrailerReleaseReason?

  public init(input: AmbientTrailerFocusInput) {
    let scrolled = input.scrollOffset > Self.blurStart
    applyScrollBlur = scrolled && !input.overlayActive
    if !input.pageVisible {
      shouldPlay = false
      release = .pageCovered
      applyScrollBlur = false
      return
    }
    if input.overlayActive {
      shouldPlay = false
      release = .overlay
      applyScrollBlur = false
      return
    }
    if input.turning {
      shouldPlay = false
      release = .slideExit
      return
    }
    if !input.heroFocused {
      shouldPlay = false
      release = scrolled ? .scrolledDown : .focusLost
      return
    }
    if input.scrollOffset >= Self.pauseScroll {
      shouldPlay = false
      release = .scrolledDown
      return
    }
    shouldPlay = true
    release = nil
  }
}

// MARK: - Slide-exit hold

/// Pause-and-hold a leaving slide so the next still can crossfade over a frozen
/// frame, instead of fading a live video layer (GPU drops).
public struct AmbientTrailerSlideExit: Equatable, Sendable {
  public var generation: Int = 0
  public var parkedItemID: Int?

  public init() {}

  public mutating func leave(itemID: Int) -> (generation: Int, command: AmbientTrailerCommand) {
    generation += 1
    parkedItemID = itemID
    return (generation, .pauseAndHold(generation: generation))
  }

  /// The user turned back onto the parked title before the hold elapsed.
  public mutating func enter(itemID: Int) -> AmbientTrailerCommand {
    if parkedItemID == itemID {
      parkedItemID = nil
      return .resumeHold
    }
    parkedItemID = nil
    return .skip
  }

  public mutating func elapsed(_ generation: Int, itemID: Int) -> AmbientTrailerCommand {
    guard generation == self.generation, parkedItemID == itemID else { return .skip }
    parkedItemID = nil
    return .teardownHold(generation: generation)
  }
}
