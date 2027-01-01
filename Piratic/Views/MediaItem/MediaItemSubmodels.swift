//
//  MediaItemSubmodels.swift
//  Piratic
//
//  Focused `@Observable` buckets for the title page. `MediaItemModel` owns one of
//  each and forwards its published surface onto them, so a write to Similar does
//  not redraw the hero, and a write to the episode grid does not redraw reviews.
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// Hero, load, library chrome, votes, downloads prompts, external metadata.
@MainActor
@Observable
final class MediaItemHeroState {
  var mediaItem: MediaItem = MediaItem.mock()
  var itemLoaded: Bool = false
  var loadFailed: Bool = false
  var loadError: Error?
  var isRetrying: Bool = false
  var isUnreleased = false
  var releaseDay: Date?
  /// How many people wait for a title not out yet, per service, the largest first.
  var waiting: [WaitingCount] = []
  var externalMetadata: TitleMetadata = TitleMetadata()
  var externalMetadataLoaded: Bool = false
  var usesTitleCard: Bool = false
  var metadataPathMilliseconds: [Bool: Int] = [:]
  var localCacheEpoch = 0
  var folders: [Bookmark] = []
  var folderIDsContainingItem: Set<Int> = []
  var isWatched: Bool = false
  var isInWatchlist: Bool = false
  var myVote: MediaItemUserVote = .none
  var showsVoteChoice = false
  var showsVoteConfirm = false
  var pendingVoteUp = true
  var showsVoteLockedNotice = false
  var likeCount: Int = 0
  var dislikeCount: Int = 0
  var hudToast: HudToast?
  var bookmarkBanner: BookmarkAddedBanner?
  var downloadShortage: DownloadSpaceShortage?
  var downloadPrompt: DownloadPrompt?
  var isPreparingDownload = false
  var kinopubDetailsMissing = false
  var seededFromKeptCopy = false
  var kinopubLate = false
  var heroEpisodeScores: HeroEpisodeScores?
}

/// Seasons rail, official episode grid, per-episode download spinners.
@MainActor
@Observable
final class MediaItemSeasonsState {
  var seasonSchedules: [Int: [EpisodeSchedule]] = [:]
  var officialEpisodes: [EpisodeSchedule] = []
  var seasonLabels: [Int: Int] = [:]
  var externalSeasons: [Season]?
  var episodeGridSettled = false
  var preparingEpisodeDownloads: Set<String> = []
  var preparingSeasonDownloads: Set<Int> = []
}

/// «Где смотреть», trailers, skip times. What each source has is `PlaybackResolver`'s.
@MainActor
@Observable
final class MediaItemPlaybackState {
  var titlePageVideos: [TrailerRef] = []
  var titlePageVideosTotal = 0
  var videosPlace: TitleVideosPlace = .unknown
  var skipPreview: SkipSegmentsPreview?
  var watchOffers: [WatchOffer]?
  var kinoPubCatalogID: Int?
  var kinoPubCopy: MediaItemModel.KinoPubCopy?
  var watchCountry: String = WhereToWatchPreferences.country
  var watchCountryChanged = false
  var watchOffersLoading = false
}

/// Similar, people shelves, collections, characters, lists, concert music.
@MainActor
@Observable
final class MediaItemExtrasState {
  var similarItems: [MediaItem] = []
  var moreFromDirector: [MediaItem] = []
  var moreFromDirectorLoaded: Bool = false
  var moreWithActor: [MediaItem] = []
  var moreWithActorLoaded: Bool = false
  var collectionShelves: [MediaItemModel.CollectionShelf] = []
  var collectionAwards: [Award] = []
  var moreInGenre: [MediaItem] = []
  var moreInGenreTitle: String?
  var characters: [TitleCharacter] = []
  var titleLists: [CatalogTitlesClient.ListEntry] = []
  /// What the critics wrote, for the first cards beside the scores and the ratings page.
  var criticReviews = TitleCriticReviews()
  var concertMusic: ConcertMusic?
  var concertMusicSettled = false
}

/// The critics' reviews of a title and the IMDb id they were asked by: a relink asks again.
struct TitleCriticReviews: Equatable {
  var imdb: String?
  var reviews: [Review] = []
}
