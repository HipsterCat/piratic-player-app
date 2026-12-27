//
//  PlaybackResolver+Online.swift
//  Piratic
//

import CoreModels
import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI
import ProviderOnlineVideo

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
    guard let service = OnlineVideoProvider.Service(rawValue: service),
          let video = onlineEpisodes?.video(on: service, season: season, episode: episode) else { return nil }
    return await onlinePlay(video, season: season, episode: episode)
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
    let service = OnlineVideoProvider.Service(rawValue: offer.provider.id) ?? .rutube
    let videos = Dictionary((onlineEpisodes?.videos(on: service) ?? []).map { ("\($0.season)x\($0.episode)", $0.video) },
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
    guard let service = OnlineVideoProvider.Service(rawValue: service),
          let identity, !identity.isSeries, let base = Self.workerBase,
          let film = await OnlineVideoClient.film(
            base: base, title: identity.title,
            original: identity.originalTitle == identity.title ? nil : identity.originalTitle,
            year: identity.year > 0 ? identity.year : nil, runtime: identity.runtimeMinutes),
          let video = film.video(on: service) else { return nil }
    return await onlinePlay(video)
  }

  /// VK's own MP4 of the film or the episode, for a download.
  func vkFile(season: Int?, episode: Int?) async -> SourceDownloads.Stream? {
    guard let base = Self.workerBase, Self.piraticAppKey != nil else { return nil }
    var video: OnlineVideo?
    if let season, let episode {
      video = onlineEpisodes?.video(on: .vk, season: season, episode: episode)
    } else {
      video = (watchOffers ?? []).first { $0.provider.id == "vkvideo" }?.url.flatMap(OnlineVideo.init(page:))
      if video == nil, let identity {
        video = await OnlineVideoClient.film(
          base: base, title: identity.title,
          original: identity.originalTitle == identity.title ? nil : identity.originalTitle,
          year: identity.year > 0 ? identity.year : nil, runtime: identity.runtimeMinutes)?
          .video(on: .vk)
      }
    }
    guard let video, let stream = try? await Self.onlineProvider(.vk).open(video), let file = stream.file else { return nil }
    return .init(url: file, isHLS: false, lines: stream.lines, headers: stream.headers)
  }

  private static func onlineProvider(_ service: OnlineVideoProvider.Service, checksStream: Bool = false) -> OnlineVideoProvider {
    OnlineVideoProvider(service, worker: workerBase, appKey: piraticAppKey, checksStream: checksStream)
  }

  private func onlinePlay(_ video: OnlineVideo, season: Int? = nil, episode: Int? = nil,
                          checksStream: Bool = false) async -> ExternalVideo? {
    let provider = Self.onlineProvider(video.service, checksStream: checksStream)
    let target: PlayTarget = if let season, let episode { .episode(season: season, number: episode) } else { .title }
    guard let playback = try? await provider.playback(of: provider.stream(of: video, target: target)) else { return nil }
    let sourceKey = switch video {
    case .vk(let owner, let id): "online-vk-\(owner)_\(id)"
    case .rutube(let id): "online-rutube-\(id)"
    }
    return asTitle(ExternalVideo(titleID: titleID, titleName: titleName, name: provider.displayName,
                                 streamURL: playback.url, userAgent: nil, sourceKey: sourceKey,
                                 isHLS: playback.isHLS ?? true, pageURL: video.page, httpHeaders: playback.headers),
                   season: season, episode: episode)
  }
}
