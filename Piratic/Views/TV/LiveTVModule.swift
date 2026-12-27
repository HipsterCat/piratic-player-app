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
