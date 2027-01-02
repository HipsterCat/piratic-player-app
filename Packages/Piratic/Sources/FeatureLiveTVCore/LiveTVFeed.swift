//
//  LiveTVFeed.swift
//  FeatureLiveTVCore
//
//  A viewer's own source of channels, whatever stands behind it: an IPTV playlist, a Plex
//  server's DVR, a Jellyfin or Emby server's Live TV. The channels, their guide and a tuned
//  stream come out the same for each.
//

import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging
import ProviderJellyfin
import ProviderPlex

/// Where a source's channel came from: what to tune and what to look up in the guide.
public struct TVSourceChannel: Codable, Hashable, Sendable {
  public let sourceID: UUID
  /// Jellyfin channel id / Plex channel identifier; the stream for a playlist.
  public let providerID: String
  public var dvrKey: String?
  public var guideID: String?
  public var guideNames: [String] = []
  public var group: String?
  /// Plex: the lineup's guide path.
  public var guidePath: String?
}

public struct LiveTVFeed: Sendable {
  public enum Kind: Sendable {
    /// `guide`: the one the viewer typed, over the one the playlist names.
    case playlist(URL, guide: URL?)
    case plex(PlexServerClient)
    case jellyfin(JellyfinClient)
  }

  public let id: UUID
  let kind: Kind
  var session = URLSession.shared

  public init(id: UUID, kind: Kind) {
    self.id = id
    self.kind = kind
  }

  public struct Loaded: Codable, Sendable {
    public struct Entry: Codable, Sendable {
      public let channel: TVChannel
      public let origin: TVSourceChannel
    }
    public var channels: [Entry]
    public var playlistGuide: URL?
  }

  /// A stable negative id for a channel of a source, never a kino.pub id (they are > 0).
  static func channelID(source: UUID, key: String) -> Int {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in (source.uuidString + "|" + key).utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x100000001b3
    }
    return -Int(hash & 0x1F_FFFF_FFFF_FFFF) - 1
  }

  // MARK: - Channels

  public func channels() async throws -> Loaded {
    switch kind {
    case .playlist(let url, _):
      var request = URLRequest(url: url)
      request.timeoutInterval = 30
      let (data, response) = try await session.resolvedData(for: request)
      if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        throw JellyfinClient.ClientError.http(http.statusCode)
      }
      let playlist = try M3UPlaylist.decode(data)
      var seen = Set<Int>()
      let entries = playlist.entries.compactMap { entry -> Loaded.Entry? in
        let id = channelID(entry.stream)
        guard seen.insert(id).inserted else { return nil }
        return Loaded.Entry(
          channel: TVChannel(id: id, title: entry.name, name: entry.guideName, logo: entry.logo, stream: entry.stream),
          origin: TVSourceChannel(sourceID: self.id, providerID: entry.stream, guideID: entry.guideID,
                                  guideNames: [entry.name, entry.guideName].compactMap { $0 }, group: entry.group))
      }
      return Loaded(channels: entries, playlistGuide: playlist.guideURLs.first)
    case .jellyfin(let client):
      return Loaded(channels: try await client.channels().map { channel in
        Loaded.Entry(
          channel: TVChannel(id: channelID(channel.id), title: channel.name, name: channel.number,
                             logo: client.logoURL(for: channel)?.absoluteString, stream: ""),
          origin: TVSourceChannel(sourceID: id, providerID: channel.id))
      })
    case .plex(let client):
      return Loaded(channels: try await client.channels().map { channel in
        Loaded.Entry(
          channel: TVChannel(id: channelID(channel.identifier), title: channel.title, name: channel.number,
                             logo: channel.thumb?.absoluteString, stream: ""),
          origin: TVSourceChannel(sourceID: id, providerID: channel.identifier,
                                  dvrKey: channel.dvrKey, guidePath: channel.lineup))
      })
    }
  }

  private func channelID(_ key: String) -> Int { Self.channelID(source: id, key: key) }

  // MARK: - Guide

  /// Each channel's programmes around now, by channel id. Empty when there is no guide or it
  /// did not answer.
  public func guide(of loaded: Loaded, now: Date = Date()) async -> [Int: [EPGProgram]] {
    let from = now - XMLTVGuide.window.before
    let to = now + 12 * 3600
    do {
      switch kind {
      case .playlist(_, let typed):
        guard let url = typed ?? loaded.playlistGuide else { return [:] }
        let wanted = loaded.channels.map {
          XMLTVGuide.Wanted(channelID: $0.channel.id, guideID: $0.origin.guideID, names: $0.origin.guideNames)
        }
        return try await XMLTVGuide.schedules(from: url, for: wanted, now: now)
      case .jellyfin(let client):
        return byID(try await client.programmes(from: from, to: to), loaded: loaded)
      case .plex(let client):
        let gridPaths = Array(Set(loaded.channels.compactMap(\.origin.guidePath)))
        return byID(try await client.programmes(gridPaths: gridPaths, from: from, to: to), loaded: loaded)
      }
    } catch {
      Logger.app.info("TV source guide failed: \(error.localizedDescription, privacy: .public)")
      return [:]
    }
  }

  private func byID(_ byProvider: [String: [EPGProgram]], loaded: Loaded) -> [Int: [EPGProgram]] {
    var result: [Int: [EPGProgram]] = [:]
    for entry in loaded.channels {
      if let programmes = byProvider[entry.origin.providerID] {
        result[entry.channel.id] = programmes.sorted { $0.start < $1.start }
      }
    }
    return result
  }

  // MARK: - Tuning

  /// Opens a server's tuner on the channel. A playlist's channels carry their streams and
  /// are never tuned.
  public func open(_ origin: TVSourceChannel) async throws -> LiveTuner {
    switch kind {
    case .playlist:
      throw PlexServerClient.ClientError.noStream
    case .jellyfin(let client):
      let stream = try await client.openStream(channelID: origin.providerID)
      let started = Date()
      return LiveTuner(
        url: stream.url,
        keepAlive: {
          await client.reportPlaying(stream, seconds: 0, first: true)
          while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { break }
            await client.reportPlaying(stream, seconds: Date().timeIntervalSince(started), first: false)
          }
        },
        close: { await client.close(stream, seconds: Date().timeIntervalSince(started)) })
    case .plex(let client):
      guard let dvrKey = origin.dvrKey else { throw PlexServerClient.ClientError.noStream }
      let stream = try await client.tune(dvrKey: dvrKey, channel: origin.providerID)
      let started = Date()
      return LiveTuner(
        url: stream.url,
        keepAlive: {
          try? await Task.sleep(for: .seconds(3))
          while !Task.isCancelled {
            await client.timeline(stream, state: "playing", seconds: Date().timeIntervalSince(started))
            try? await Task.sleep(for: .seconds(10))
          }
        },
        close: { await client.stop(stream, seconds: Date().timeIntervalSince(started)) })
    }
  }
}
