//
//  ViewerState+KinoPub.swift
//  KinoPubBackend
//
//  What a kino.pub payload says of the viewer, as the shared `ViewerState`.
//

import Foundation
import PiraticMedia

public extension ViewerState {

  /// A title as the details or listing payload describes it. A series' progress is its
  /// episodes', not its own — ask each `Episode`.
  init(reportedBy item: MediaItem) {
    let isSeries = item.isSeries || item.isEpisodicType
    let video = isSeries ? nil : item.primaryVideo
    self.init(progress: video.map(\.watchProgress),
              isWatched: item.playbackAction == .playAgain,
              isFollowing: isSeries ? item.inWatchlist ?? item.subscribed : nil,
              bookmarkFolderIDs: item.bookmarks.map { Set($0.map(\.id)) })
  }

  /// One episode as its season lists it.
  init(reportedBy episode: Episode) {
    self.init(progress: episode.watchProgress, isWatched: episode.isWatched)
  }
}
