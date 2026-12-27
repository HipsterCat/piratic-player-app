import CoreModels
import Foundation

/// **A plugin's films and episodes**, asked by the title's IMDb id alone: the protocol knows
/// no names.
public struct AddonProvider: PlaybackProvider {
  public let addon: Addon
  public var id: ProviderID { addon.id }
  public var displayName: String { addon.manifest.name }

  init(_ addon: Addon) { self.addon = addon }

  /// What it can play for a film or one episode, in its own order (best first by the
  /// protocol). `.title` of a series is its first episode. Empty when it has nothing.
  public func streams(for title: TitleQuery, target: PlayTarget) async throws -> [AddonStream] {
    guard let imdb = Addon.imdb(title.id(.imdb)) else { return [] }
    return try await streams(imdb, isSeries: title.kind != .movie, target: target)
  }

  /// A plugin answers for one episode, never for a series, so a series is asked about by its
  /// first one: a plugin with only the later seasons is missed here.
  public func offers(for title: TitleQuery) async throws -> [Offer] {
    guard let imdb = Addon.imdb(title.id(.imdb)) else { return [] }
    let isSeries = title.kind != .movie
    let streams = try await streams(imdb, isSeries: isSeries, target: .title)
    guard !streams.isEmpty else { return [] }
    return [Offer(provider: id, key: (isSeries ? "series/" : "movie/") + imdb, access: [.inApp],
                  qualities: Set(streams.compactMap(\.quality)))]
  }

  /// The plugin's first stream; `.version` counts its streams from 1.
  public func playback(of offer: Offer, target: PlayTarget) async throws -> PlaybackRequest {
    let key = offer.key.split(separator: "/").map(String.init)
    guard offer.provider == id, key.count == 2 else { throw AddonError.noStream }
    let streams = try await streams(key[1], isSeries: key[0] == "series", target: target)
    let index = if case .version(let number) = target { number - 1 } else { 0 }
    guard streams.indices.contains(index) else { throw AddonError.noStream }
    return playback(of: streams[index], offer: offer, target: target)
  }

  /// The one the viewer picked. The others are no `alternates`: they may be another voice.
  public func playback(of stream: AddonStream, offer: Offer, target: PlayTarget) -> PlaybackRequest {
    PlaybackRequest(offer: offer, target: target, url: stream.url, headers: stream.headers,
                    subtitles: stream.subtitles)
  }

  private func streams(_ imdb: String, isSeries: Bool, target: PlayTarget) async throws -> [AddonStream] {
    var video = imdb
    if case .episode(let season, let number) = target {
      guard isSeries else { return [] }
      video = Addon.video(imdb, season: season, episode: number)
    } else if isSeries {
      video = Addon.video(imdb, season: 1, episode: 1)
    }
    let kind: AddonManifest.Kind = isSeries ? .series : .movie
    guard addon.manifest.answers(.stream, kind, id: video),
          let url = addon.address.url("stream", type: kind.rawValue, id: video) else { return [] }
    let data: Data
    do {
      data = try await Addon.answer(url, send: addon.send)
    } catch AddonError.http(404) {
      // A plugin made of plain files has no file for what it does not have.
      return []
    }
    guard let answer = try? JSONDecoder().decode(AddonStreamAnswer.self, from: data) else { throw AddonError.notAddon }
    return answer.playable(from: addon.address)
  }
}
