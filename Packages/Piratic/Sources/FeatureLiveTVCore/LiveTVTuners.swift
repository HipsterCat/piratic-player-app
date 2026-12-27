//
//  LiveTVTuners.swift
//  FeatureLiveTVCore
//

import Foundation
import KinoPubBackend

/// One open tuner on a server: its stream, what keeps it from being taken for idle, and how
/// it is closed.
public struct LiveTuner: Sendable {
  let url: URL
  /// Runs until cancelled.
  let keepAlive: @Sendable () async -> Void
  let close: @Sendable () async -> Void
}

/// The tuners held for the player. A tuner stays open, kept alive, until the player leaves
/// the channel (`end`). A source still closing its previous tuner is waited for first:
/// Jellyfin keys a live stream per channel, and opening while a close is in flight leaks the
/// tuner (Sodalite's `LiveTunerGate`).
@MainActor
public final class LiveTVTuners {
  private struct Session {
    let sourceID: UUID
    /// The URL the player was given; only that playback may end this session.
    let stream: String
    let keepAlive: Task<Void, Never>
    let close: @Sendable () async -> Void
  }

  private var sessions: [Int: Session] = [:]
  /// Tunes in flight, per channel.
  private var opening: [Int: Task<TVChannel, Error>] = [:]
  /// Each source's closes in flight, in order.
  private var closing: [UUID: Task<Void, Never>] = [:]

  public init() {}

  /// `channel` with the stream of a tuner opened for it.
  public func playable(_ channel: TVChannel, on sourceID: UUID,
                       open: @escaping @Sendable () async throws -> LiveTuner) async throws -> TVChannel {
    // A second select of the same channel while it is being tuned joins that tune:
    // opening another would hold a second tuner nobody closes.
    if let pending = opening[channel.id] { return try await pending.value }
    let task = Task { try await self.tune(channel, on: sourceID, open: open) }
    opening[channel.id] = task
    defer { opening[channel.id] = nil }
    return try await task.value
  }

  private func tune(_ channel: TVChannel, on sourceID: UUID,
                    open: @Sendable () async throws -> LiveTuner) async throws -> TVChannel {
    end(channelID: channel.id)
    await closing[sourceID]?.value
    let tuner = try await open()
    end(channelID: channel.id)
    let stream = tuner.url.absoluteString
    let keepAlive = tuner.keepAlive
    sessions[channel.id] = Session(sourceID: sourceID, stream: stream,
                                   keepAlive: Task.detached { await keepAlive() }, close: tuner.close)
    return TVChannel(id: channel.id, title: channel.title, name: channel.name, logo: channel.logo, stream: stream)
  }

  /// The player left `channelID`: stops its keepalive and closes its tuner. `stream` names
  /// the playback that ended: a channel tuned again since (same id, new URL) keeps its new
  /// tuner.
  public func end(channelID: Int, stream: String? = nil) {
    guard let session = sessions[channelID], stream == nil || session.stream == stream else { return }
    sessions[channelID] = nil
    session.keepAlive.cancel()
    let previous = closing[session.sourceID]
    let close = session.close
    closing[session.sourceID] = Task {
      await previous?.value
      await close()
    }
  }
}
