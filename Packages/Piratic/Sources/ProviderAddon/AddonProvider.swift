import CoreModels
import Foundation

/// **A plugin's films and episodes**, asked by the title's IMDb id alone: the protocol knows
/// no names.
public struct AddonProvider: PlaybackProvider {
  public let addon: Addon
  public var id: ProviderID { addon.id }
  public var displayName: String { addon.manifest.name }

  init(_ addon: Addon) { self.addon = addon }

  /// A plugin answers for one episode, never for a series, so a series is asked about by its
  /// first one: a plugin with only the later seasons is missed here.
  public func offers(for title: TitleQuery, target: PlayTarget) async throws -> [Offer] {
    guard let imdb = Addon.imdb(title.id(.imdb)) else { return [] }
    let isSeries = title.kind != .movie
    let streams = try await streams(imdb, isSeries: isSeries, target: target)
    guard !streams.isEmpty else { return [] }
    return [Offer(provider: id, key: (isSeries ? "series/" : "movie/") + imdb, access: [.inApp],
                  qualities: Set(streams.compactMap(\.quality)))]
  }

  /// What it can play for a film or one episode, in its own order (best first by the
  /// protocol).
  public func streams(for title: TitleQuery, target: PlayTarget) async throws -> [PlaybackStream] {
    guard let imdb = Addon.imdb(title.id(.imdb)) else { return [] }
    return try await streams(imdb, isSeries: title.kind != .movie, target: target)
  }

  /// The others are no `alternates`: they may be another voice. The links are checked again:
  /// the same plugin added by another link has the same id, and only a home server may use
  /// plain HTTP.
  public func playback(of stream: PlaybackStream) async throws -> PlaybackRequest {
    guard stream.provider == id, let url = stream.url, addon.address.allows(url) else { throw AddonError.noStream }
    return PlaybackRequest(stream: stream, url: url, headers: stream.headers,
                           subtitles: stream.subtitles.filter { addon.address.allows($0.url) })
  }

  private func streams(_ imdb: String, isSeries: Bool, target: PlayTarget) async throws -> [PlaybackStream] {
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
    return answer.playable(from: addon.address, provider: id, target: target)
  }
}
