//
//  WarmPlaybackCache.swift
//  Piratic
//
//  A short-lived in-memory copy of the playback that just closed, so Back then Play
//  on the same title does not fetch details and stream links from scratch.
//

import Foundation
import KinoPubBackend
#if canImport(UIKit)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

/// **The session that just closed, kept warm for a few minutes.**
///
/// Holding a paused `AVPlayer` / `AVPlayerItem` would skip buffering too, but it also
/// holds a hardware decoder, the audio session, and stale HLS tokens — and on tvOS it
/// would sit on top of ambient trailers. So this cache keeps only the *resolved*
/// `PlayableItem` (files already filled), the last playhead, and a fingerprint of the
/// stream URLs. Re-open rebuilds `AVPlayer` from those URLs and seeks; the details and
/// `/v1/items/media-links` calls are skipped entirely.
///
/// One entry. Starting a different item, version or source, a playback error, a memory
/// warning, backgrounding or termination drop it. Signed kino.pub URLs live ~30 minutes
/// in `MediaLinksResolver`; this TTL is 3 minutes, well inside that, and a URL with no
/// playable link is never reused.
@MainActor
final class WarmPlaybackCache {

  static let shared = WarmPlaybackCache(observesLifecycle: true)

  /// How long a closed session stays reusable. Short enough that signed CDN links and
  /// HLS session tokens are still valid; long enough to cover Back → Play immediately.
  static let ttl: TimeInterval = 3 * 60

  struct Identity: Hashable, Sendable {
    let playableID: Int
    let titleID: Int
    let season: Int?
    let video: Int?
    /// Distinguishes kino.pub / a variant / another source / a download so a 48 fps
    /// copy is never reused as the 24 fps one, and Filmix is never reused as kino.pub.
    let source: String
    /// First playable URL, so a later source switch with the same ids still misses.
    let urlFingerprint: String
  }

  struct Entry {
    let identity: Identity
    let item: any PlayableItem
    let playhead: TimeInterval
    let cachedAt: Date
  }

  private var entry: Entry?
  private var lifecycleObservers: [NSObjectProtocol] = []

  init(observesLifecycle: Bool = false) {
    if observesLifecycle { observeLifecycle() }
  }

  // MARK: - Identity

  static func identity(of item: any PlayableItem) -> Identity {
    Identity(
      playableID: item.id,
      titleID: item.metadata.id,
      season: item.metadata.season,
      video: item.metadata.video,
      source: sourceKey(of: item),
      urlFingerprint: urlFingerprint(of: item)
    )
  }

  private static func sourceKey(of item: any PlayableItem) -> String {
    switch item {
    case is Episode: return "episode"
    case is PlaybackVariant: return "variant"
    case is MediaItem: return "media"
    case let video as ExternalVideo: return "external:\(video.sourceKey)"
    case is DownloadMeta: return "download"
    default: return String(describing: type(of: item))
    }
  }

  private static func urlFingerprint(of item: any PlayableItem) -> String {
    if let video = item as? ExternalVideo {
      return video.streamURL.absoluteString
    }
    for file in item.files {
      let url = [file.url.hls4, file.url.hls, file.url.hls2, file.url.http]
        .first { !$0.isEmpty } ?? ""
      if !url.isEmpty { return url }
    }
    return ""
  }

  // MARK: - Store / take

  /// Keep this playback after a normal Back/Menu close. No-op when there is nothing
  /// playable to reuse (a trailer, live, a failed stream, a still-resolving card).
  func retain(item: any PlayableItem, playhead: TimeInterval, now: Date = Date()) {
    let identity = Self.identity(of: item)
    guard !identity.urlFingerprint.isEmpty else { return }
    guard item is ExternalVideo || item.files.hasPlayableURLs else { return }
    entry = Entry(identity: identity,
                  item: item,
                  playhead: playhead.isFinite && playhead > 0 ? playhead : 0,
                  cachedAt: now)
  }

  func peek(matching item: any PlayableItem, now: Date = Date()) -> Entry? {
    guard let entry else { return nil }
    guard isValid(entry, at: now) else {
      self.entry = nil
      return nil
    }
    return Self.matches(entry.identity, item: item) ? entry : nil
  }

  /// Drop a warm session that belongs to a different title, version or source.
  func invalidateIfDifferent(from item: any PlayableItem) {
    guard let entry else { return }
    if !Self.matches(entry.identity, item: item) { clear() }
  }

  /// Same as `peek`, then drop the entry so a second open cannot reuse a consumed one.
  @discardableResult
  func consume(matching item: any PlayableItem, now: Date = Date()) -> Entry? {
    guard let hit = peek(matching: item, now: now) else {
      // A different title (or a stale one) is about to play: this session is done.
      if let entry, !Self.matches(entry.identity, item: item) { clear() }
      return nil
    }
    self.entry = nil
    return hit
  }

  /// A catalogue card whose Play would open this session: same title and, when the
  /// card points at a specific episode or version, the same season/video.
  func peek(titleID: Int, playableID: Int, season: Int?, video: Int?,
            now: Date = Date()) -> Entry? {
    guard let entry else { return nil }
    guard isValid(entry, at: now) else {
      self.entry = nil
      return nil
    }
    let id = entry.identity
    let sameTitle = id.titleID == titleID
    if let video {
      return sameTitle && id.video == video && id.season == season ? entry : nil
    }
    return (id.playableID == playableID || id.titleID == playableID || sameTitle)
      ? entry : nil
  }

  func consume(titleID: Int, playableID: Int, season: Int?, video: Int?,
               now: Date = Date()) -> Entry? {
    guard peek(titleID: titleID, playableID: playableID, season: season, video: video,
               now: now) != nil else { return nil }
    let hit = entry
    entry = nil
    return hit
  }

  func clear() { entry = nil }

  var hasEntry: Bool { entry != nil }

  // MARK: - Validity

  private func isValid(_ entry: Entry, at now: Date) -> Bool {
    now.timeIntervalSince(entry.cachedAt) < Self.ttl
      && !entry.identity.urlFingerprint.isEmpty
      && (entry.item is ExternalVideo || entry.item.files.hasPlayableURLs)
  }

  /// Incoming items often have no files yet (a card that still needs `media-links`).
  /// Match on identity; only compare the URL fingerprint when both sides have one.
  private static func matches(_ identity: Identity, item: any PlayableItem) -> Bool {
    let other = Self.identity(of: item)
    guard identity.playableID == other.playableID,
          identity.titleID == other.titleID,
          identity.season == other.season,
          identity.video == other.video,
          identity.source == other.source else { return false }
    if other.urlFingerprint.isEmpty || identity.urlFingerprint.isEmpty { return true }
    return identity.urlFingerprint == other.urlFingerprint
  }

  // MARK: - Lifecycle

  private func observeLifecycle() {
    let center = NotificationCenter.default
#if canImport(UIKit)
    lifecycleObservers.append(center.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.clear() }
    })
    lifecycleObservers.append(center.addObserver(
      forName: UIApplication.didEnterBackgroundNotification,
      object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.clear() }
    })
    lifecycleObservers.append(center.addObserver(
      forName: UIApplication.willTerminateNotification,
      object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.clear() }
    })
#elseif os(macOS)
    lifecycleObservers.append(center.addObserver(
      forName: NSApplication.willTerminateNotification,
      object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.clear() }
    })
#endif
  }
}
