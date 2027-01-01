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

  /// VK's own MP4 of the film or the episode, for a download in the quality chosen for them.
  func vkFile(season: Int?, episode: Int?, maxLines: Int?) async -> SourceDownloads.Stream? {
    guard let base = Self.workerBase, Self.piraticAppKey != nil else { return nil }
    var video = knownVKVideo(season: season, episode: episode)
    if video == nil, season == nil || episode == nil, let identity {
      video = await OnlineVideoClient.film(
        base: base, title: identity.title,
        original: identity.originalTitle == identity.title ? nil : identity.originalTitle,
        year: identity.year > 0 ? identity.year : nil, runtime: identity.runtimeMinutes)?
        .video(on: .vk)
    }
    let provider = Self.onlineProvider(.vk)
    guard let video, let stream = try? await provider.open(video),
          let file = await provider.file(of: stream, upTo: maxLines) else { return nil }
    return .init(url: file.url, isHLS: false, lines: file.lines, headers: stream.headers)
  }

  /// VK's video of the film or the episode, when the page has already found it.
  private func knownVKVideo(season: Int?, episode: Int?) -> OnlineVideo? {
    if let season, let episode { return onlineEpisodes?.video(on: .vk, season: season, episode: episode) }
    guard !isSeriesTitle else { return nil }
    return (watchOffers ?? []).first { $0.provider.id == "vkvideo" }?.url.flatMap(OnlineVideo.init(page:))
  }

  /// Whether VK may have subtitles for this title (`SubtitlePool`): its video is known here.
  var knowsVKVideo: Bool {
    guard Self.playsVKVideo else { return false }
    return isSeriesTitle ? onlineEpisodes?.vk.isEmpty == false : knownVKVideo(season: nil, episode: nil) != nil
  }

  /// The subtitles people made for VK's copy, for a video from another source. Only with the
  /// copy's length, which says whether it is the same cut.
  func vkSubtitleFiles(season: Int?, episode: Int?) async -> [PooledSubtitle] {
    guard knowsVKVideo, let video = knownVKVideo(season: season, episode: episode),
          let stream = try? await Self.onlineProvider(.vk).open(video),
          let duration = stream.duration, duration > 0 else { return [] }
    return Self.subtitles(stream.subtitles.filter { !$0.isAutomatic }).map {
      PooledSubtitle(sourceID: "vkvideo", sourceName: "VK Видео", file: $0, runtime: duration, headers: stream.headers)
    }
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
                                 isHLS: playback.isHLS ?? true, pageURL: video.page,
                                 subtitleFiles: Self.subtitles(playback.subtitles.filter { !$0.isAutomatic }),
                                 httpHeaders: playback.headers, alternateURLs: playback.alternates,
                                 automaticSubtitles: Self.subtitles(playback.subtitles.filter(\.isAutomatic))),
                   season: season, episode: episode)
  }
}

/// VK Видео or Rutube.
struct OnlinePlaybackSource: PlaybackSource {
  private let service: OnlineVideoProvider.Service

  init(_ service: OnlineVideoProvider.Service) { self.service = service }

  var id: String { service.rawValue }
  var name: String {
    switch service {
    case .vk: "VK Видео"
    case .rutube: "Rutube"
    }
  }
  var keyPrefix: String {
    switch service {
    case .vk: "online-vk"
    case .rutube: "online-rutube"
    }
  }

  let isAskedAfterFailedDownload = false
  let isFoundByName = true
  /// VK Видео's web client keys come only to a build with the app key.
  var playsInThisBuild: Bool { service != .vk || PlaybackResolver.playsVKVideo }
  var playFailedText: String { String(localized: "MediaItem_OnlinePlayFailed") }

  /// It needs no account.
  @MainActor var isConnected: Bool { true }

  @MainActor func find(_ identity: MediaIdentity, in resolver: PlaybackResolver, loadOffers: @MainActor () async -> Void) async {
    if identity.isSeries {
      resolver.onlineEpisodes = await PlaybackResolver.findOnlineEpisodes(identity)
    } else {
      await resolver.findLampacCopy(on: id, identity: identity)
      if let server = LampacAccount.shared.server { await resolver.checkLampacOffers(server: server, key: identity.lampacKey) }
    }
  }

  /// A film: only when Lampac turned up a video named as it. A series: from its playlists
  /// (Sasha 2026-12-14); the streams are asked for by this device on play, and both services
  /// answer Russian addresses.
  @MainActor func row(_ query: SourceQuery, in resolver: PlaybackResolver) -> VersionSource? {
    guard let season = query.season, let episode = query.episode else {
      guard let offer = resolver.lampacOffers[id] else { return nil }
      return VersionSource(id: id, name: offer.balancer.name, resolve: resolver.press {
        .init(await $0.lampacPlay(offer: offer), orFailed: String(localized: "MediaItem_LampacPlayFailed"))
      })
    }
    guard playsInThisBuild, let videos = resolver.onlineEpisodes?.videos(on: service), !videos.isEmpty else { return nil }
    let has = videos.contains { $0.season == season && $0.episode == episode }
    let extent = SourceExtent((seasons: Array(Set(videos.map(\.season))).sorted(),
                               episodes: videos.filter { $0.season == season }.count))
    return VersionSource(
      id: id, name: name, detail: has ? nil : String(localized: "VersionPicker_NoEpisode"),
      status: has ? .ready : .missing, extent: query.countsSeries ? extent.text : nil,
      resolve: resolver.press { await open(season: season, episode: episode, in: $0) })
  }

  @MainActor func has(season: Int, episode: Int, in resolver: PlaybackResolver) -> Bool? {
    resolver.onlineEpisodes.map { $0.video(on: service, season: season, episode: episode) != nil }
  }

  @MainActor func episodes(in resolver: PlaybackResolver) -> [EpisodeSchedule] {
    guard let found = resolver.onlineEpisodes else { return [] }
    func schedule(_ season: Int, _ episode: Int, _ seconds: Int?) -> EpisodeSchedule {
      EpisodeSchedule(episodeNumber: episode, seasonNumber: season, runtime: seconds.map { $0 / 60 })
    }
    return switch service {
    case .vk: found.vk.map { schedule($0.season, $0.episode, $0.duration) }
    case .rutube: found.rutube.map { schedule($0.season, $0.episode, $0.duration) }
    }
  }

  @MainActor func play(season: Int?, episode: Int?, in resolver: PlaybackResolver) async -> SourcePlayOutcome {
    if let season, let episode {
      return .init(await resolver.onlinePlay(service: id, season: season, episode: episode))
    }
    guard let offer = resolver.lampacOffers[id] else { return .init(await resolver.onlineFilmPlay(service: id)) }
    return .init(await resolver.lampacPlay(offer: offer))
  }

  @MainActor func hasDownloads(in resolver: PlaybackResolver) -> Bool {
    if resolver.isSeriesTitle { return resolver.onlineEpisodes?.videos(on: service).isEmpty == false }
    return (resolver.watchOffers ?? []).contains { $0.provider.id == id && $0.url.flatMap(OnlineVideo.init(page:)) != nil }
  }

  @MainActor func download(season: Int?, episode: Int?, maxLines: Int?, withSubtitles: Bool,
                           in resolver: PlaybackResolver) async -> SourceDownloadOutcome {
    switch service {
    case .vk:
      guard let file = await resolver.vkFile(season: season, episode: episode, maxLines: maxLines) else { return .failed(nil) }
      return .found(await PlaybackResolver.measured(file))
    case .rutube:
      return await resolver.downloadAsPlayed(from: id, season: season, episode: episode, maxLines: maxLines)
    }
  }

  @MainActor func downloadHeaders(for url: URL) -> [String: String] {
    switch service {
    case .vk: OnlineVideoClient.vkHeaders
    case .rutube: [:]
    }
  }
}
