//
//  LiveTVModule.swift
//  Piratic
//
//  What the app gives the live TV module (`FeatureLiveTVCore`): kino.pub's channel list, the
//  viewer's own sources, and the words in the app's language.
//

import FeatureLiveTVCore
import Foundation
import KinoPubBackend
import ProviderJellyfin
import ProviderPlex

extension EPGServiceImpl {
  static let shared = EPGServiceImpl(ownSchedules: { ids in
    await MainActor.run { TVSourceStore.shared.schedules(for: ids) }
  })
}

extension TVChannelsModel {
  convenience init(contentService: VideoContentService,
                   epgService: EPGService = EPGServiceImpl.shared,
                   initialChannels: [TVChannel] = TVChannelCatalog.channels,
                   diskCacheURL: URL? = TVChannelsModel.defaultDiskCacheURL) {
    self.init(channelList: { try await contentService.fetchTVChannels() },
              epgService: epgService, initialChannels: initialChannels, diskCacheURL: diskCacheURL)
  }

  /// Channels the player can switch to: the grid's list, or the last one kept. A channel of
  /// the viewer's own playlist offers the rest of that playlist.
  static func playableChannels(playing: TVChannel? = nil) -> [TVChannel] {
    if let playing, TVSourceStore.isOwn(playing) {
      return TVSourceStore.shared.siblings(of: playing) ?? [playing]
    }
    return lastPlayableChannels()
  }
}

extension TVChannelSort {
  var title: String {
    switch self {
    case .standard: "TV_Sort_Standard".localized
    case .recent: "TV_Sort_Recent".localized
    case .frequent: "TV_Sort_Frequent".localized
    case .title: "Sort_Title".localized
    }
  }

  /// «Как на Кинопабе» only while kino.pub's channels are on the page; a guest's own
  /// channels keep their playlist's order.
  func title(hasKinoPub: Bool) -> String {
    self == .standard && !hasKinoPub ? "TV_Sort_SourceOrder".localized : title
  }
}

extension M3UPlaylist.ParseError: @retroactive LocalizedError {
  public var errorDescription: String? { "TVSource_Error_NotPlaylist".localized }
}

extension PlexServerClient.ClientError: @retroactive LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .noServer: "TVSource_Error_PlexNoServer".localized
    case .unreachable: "TVSource_Error_Unreachable".localized
    case .noStream: "TVSource_Error_NoStream".localized
    case .http(let code): String(format: "TVSource_Error_HTTP".localized, code)
    }
  }
}

extension JellyfinClient.ClientError: @retroactive LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .http(let code): String(format: "TVSource_Error_HTTP".localized, code)
    case .wrongCredentials: "TVSource_Error_Credentials".localized
    case .quickConnectDisabled: "TVSource_Error_QuickConnectOff".localized
    case .noStream: "TVSource_Error_NoStream".localized
    case .notJellyfin: "TVSource_Error_NotJellyfin".localized
    case .playback("NotAllowed"): "TVSource_Error_NotAllowed".localized
    case .playback(let code): String(format: "TVSource_Error_Playback".localized, code)
    }
  }
}

extension JellyfinClient {
  /// `jellyfin.local:8096` or a full URL: an address the way people type it.
  static func serverURL(from text: String) -> URL? {
    var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return nil }
    if !value.contains("://") { value = "http://" + value }
    while value.hasSuffix("/") { value.removeLast() }
    guard let url = URL(string: value), url.hasPlausibleHost else { return nil }
    return url
  }
}

extension TVSource {
  /// What the live TV module reads. Nil for a Plex server the viewer is signed out of.
  var feed: LiveTVFeed? {
    let kind: LiveTVFeed.Kind
    switch self.kind {
    case .playlist:
      kind = .playlist(url, guide: guideURL)
    case .plex:
      guard let token else { return nil }
      kind = .plex(PlexServerClient(baseURL: url, token: token))
    case .jellyfin, .emby:
      kind = .jellyfin(JellyfinClient(self))
    }
    return LiveTVFeed(id: id, kind: kind)
  }
}
