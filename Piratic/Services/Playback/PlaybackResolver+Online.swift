//
//  PlaybackResolver+Online.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// VK Видео and Rutube: a series' episodes from its playlists there.
extension PlaybackResolver {
  /// The build's app key, which the worker wants for VK's web client keys.
  nonisolated static var piraticAppKey: String? {
    guard let key = (Bundle.main.object(forInfoDictionaryKey: "PiraticAppKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
          !key.isEmpty, !key.hasPrefix("$(") else { return nil }
    return key
  }

  nonisolated static var workerBase: URL? {
    BundleConfiguration().tmdbProxyBaseURL.flatMap(URL.init(string:))
  }

  /// Asks the worker which episodes VK Видео and Rutube have, found in the series' playlists.
  func loadOnlineEpisodes() {
    onlineEpisodes = nil
    guard let identity, identity.isSeries else { return }
    let key = identity.filmixKey
    track { [weak self] in
      let found = await Self.findOnlineEpisodes(identity)
      guard let self, self.identity?.filmixKey == key else { return }
      self.onlineEpisodes = found
    }
  }

  static func findOnlineEpisodes(_ identity: MediaIdentity) async -> OnlineEpisodes? {
    guard let base = workerBase else { return nil }
    return await OnlineVideoClient.episodes(
      base: base, title: identity.title,
      original: identity.originalTitle == identity.title ? nil : identity.originalTitle,
      year: identity.year > 0 ? identity.year : nil)
  }

  /// Whether VK Видео can be asked from this build (its web client's keys come only to a
  /// build with the app key).
  var playsVKVideo: Bool { Self.piraticAppKey != nil && Self.workerBase != nil }

  /// An episode from VK Видео (`service` "vkvideo") or Rutube ("rutube"), the stream asked for
  /// by this device. Nil when the service refuses it here (both answer Russian addresses).
  func onlinePlay(service: String, season: Int, episode: Int) async -> ExternalVideo? {
    let stream: OnlineStream?
    let sourceKey: String
    let page: URL?
    if service == "vkvideo", let found = onlineEpisodes?.vk(season: season, episode: episode),
       let base = Self.workerBase, let appKey = Self.piraticAppKey {
      stream = await OnlineVideoClient.vkStream(owner: found.owner, id: found.id, base: base, appKey: appKey)
      sourceKey = "online-vk-\(found.owner)_\(found.id)"
      page = URL(string: "https://vkvideo.ru/video\(found.owner)_\(found.id)")
    } else if service == "rutube", let found = onlineEpisodes?.rutube(season: season, episode: episode) {
      stream = await OnlineVideoClient.rutubeStream(id: found.id)
      sourceKey = "online-rutube-\(found.id)"
      page = URL(string: "https://rutube.ru/video/\(found.id)/")
    } else {
      return nil
    }
    guard let stream else { return nil }
    return asTitle(ExternalVideo(titleID: titleID, titleName: titleName,
                                 name: service == "vkvideo" ? "VK Видео" : "Rutube",
                                 streamURL: stream.url, userAgent: nil, sourceKey: sourceKey,
                                 isHLS: stream.isHLS, pageURL: page, httpHeaders: stream.headers),
                   season: season, episode: episode)
  }
}
