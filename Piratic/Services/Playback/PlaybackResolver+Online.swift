//
//  PlaybackResolver+Online.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// VK Видео and Rutube: a series' episodes from its playlists there, a film uploaded whole.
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
  nonisolated static var playsVKVideo: Bool { piraticAppKey != nil && workerBase != nil }

  /// An episode from VK Видео (`service` "vkvideo") or Rutube ("rutube"), the stream asked for
  /// by this device. Nil when the service refuses it here (both answer Russian addresses).
  func onlinePlay(service: String, season: Int, episode: Int) async -> ExternalVideo? {
    if service == "vkvideo", let found = onlineEpisodes?.vk(season: season, episode: episode) {
      return await onlinePlay(.vk(owner: found.owner, id: found.id), season: season, episode: episode)
    }
    if service == "rutube", let found = onlineEpisodes?.rutube(season: season, episode: episode) {
      return await onlinePlay(.rutube(id: found.id), season: season, episode: episode)
    }
    return nil
  }

  /// What a «Где смотреть» card of VK Видео or Rutube plays: the film on its page, or the
  /// series' episode Play opens (the one to go on with on a page opened without Кинопаб).
  struct OnlinePick {
    let video: OnlineVideo
    var season: Int? = nil
    var episode: Int? = nil
  }

  enum OnlineChoice {
    case pick(OnlinePick)
    /// The service has the series, not this episode.
    case noEpisode(season: Int, episode: Int)
    /// A page that is no single video (a playlist saved in Title IDs).
    case pageOnly
  }

  func onlineChoice(_ offer: WatchOffer) -> OnlineChoice {
    guard isSeriesTitle else {
      return offer.url.flatMap(OnlineVideo.init(page:)).map { .pick(OnlinePick(video: $0)) } ?? .pageOnly
    }
    let videos: [String: OnlineVideo] = offer.provider.id == "vkvideo"
      ? Dictionary((onlineEpisodes?.vk ?? []).map { ("\($0.season)x\($0.episode)", .vk(owner: $0.owner, id: $0.id)) },
                   uniquingKeysWith: { first, _ in first })
      : Dictionary((onlineEpisodes?.rutube ?? []).map { ("\($0.season)x\($0.episode)", .rutube(id: $0.id)) },
                   uniquingKeysWith: { first, _ in first })
    guard !videos.isEmpty,
          let numbers = title?.primaryEpisodeNumbers ?? (title?.isExternal == true
            ? Self.episodeToPlay(in: Array(videos.keys), last: ExternalTitleProgress.last(titleID: titleID)) : nil)
    else { return .pageOnly }
    guard let video = videos["\(numbers.season)x\(numbers.episode)"] else {
      return .noEpisode(season: numbers.season, episode: numbers.episode)
    }
    return .pick(OnlinePick(video: video, season: numbers.season, episode: numbers.episode))
  }

  /// The episode list for a press that came before it, or after the worker failed to give it.
  func ensureOnlineEpisodes() async {
    guard onlineEpisodes == nil, let identity, identity.isSeries else { return }
    let found = await Self.findOnlineEpisodes(identity)
    if onlineEpisodes == nil { onlineEpisodes = found }
  }

  /// Nil also when the stream itself is refused here, so the caller can open the service's app.
  func onlinePlay(_ pick: OnlinePick) async -> ExternalVideo? {
    await onlinePlay(pick.video, season: pick.season, episode: pick.episode, checksStream: true)
  }

  /// The film from the service it was last watched on, found again (a card's Play).
  func onlineFilmPlay(service: String) async -> ExternalVideo? {
    guard let identity, !identity.isSeries, let base = Self.workerBase,
          let film = await OnlineVideoClient.film(
            base: base, title: identity.title,
            original: identity.originalTitle == identity.title ? nil : identity.originalTitle,
            year: identity.year > 0 ? identity.year : nil, runtime: identity.runtimeMinutes) else { return nil }
    if service == "vkvideo", let found = film.vk { return await onlinePlay(.vk(owner: found.owner, id: found.id)) }
    if service == "rutube", let found = film.rutube { return await onlinePlay(.rutube(id: found.id)) }
    return nil
  }

  /// VK's own MP4 of the film or the episode, for a download.
  func vkFile(season: Int?, episode: Int?) async -> SourceDownloads.Stream? {
    guard let base = Self.workerBase, let appKey = Self.piraticAppKey else { return nil }
    var video: OnlineVideo?
    if let season, let episode {
      video = onlineEpisodes?.vk.first { $0.season == season && $0.episode == episode }.map { .vk(owner: $0.owner, id: $0.id) }
    } else {
      video = (watchOffers ?? []).first { $0.provider.id == "vkvideo" }?.url.flatMap(OnlineVideo.init(page:))
      if video == nil, let identity {
        video = await OnlineVideoClient.film(
          base: base, title: identity.title,
          original: identity.originalTitle == identity.title ? nil : identity.originalTitle,
          year: identity.year > 0 ? identity.year : nil, runtime: identity.runtimeMinutes)?
          .vk.map { .vk(owner: $0.owner, id: $0.id) }
      }
    }
    guard case .vk(let owner, let id)? = video,
          let stream = await OnlineVideoClient.vkStream(owner: owner, id: id, base: base, appKey: appKey),
          let file = stream.file else { return nil }
    return .init(url: file, isHLS: false, lines: stream.lines, headers: stream.headers)
  }

  private func onlinePlay(_ video: OnlineVideo, season: Int? = nil, episode: Int? = nil,
                          checksStream: Bool = false) async -> ExternalVideo? {
    let stream: OnlineStream?
    let name: String
    let sourceKey: String
    switch video {
    case .vk(let owner, let id):
      guard let base = Self.workerBase, let appKey = Self.piraticAppKey else { return nil }
      stream = await OnlineVideoClient.vkStream(owner: owner, id: id, base: base, appKey: appKey)
      name = "VK Видео"
      sourceKey = "online-vk-\(owner)_\(id)"
    case .rutube(let id):
      stream = await OnlineVideoClient.rutubeStream(id: id)
      name = "Rutube"
      sourceKey = "online-rutube-\(id)"
    }
    guard let stream else { return nil }
    if checksStream, await !OnlineVideoClient.answers(stream) { return nil }
    return asTitle(ExternalVideo(titleID: titleID, titleName: titleName, name: name,
                                 streamURL: stream.url, userAgent: nil, sourceKey: sourceKey,
                                 isHLS: stream.isHLS, pageURL: video.page, httpHeaders: stream.headers),
                   season: season, episode: episode)
  }
}
