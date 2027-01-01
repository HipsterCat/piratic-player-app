//
//  MediaCardMenuCoordinator.swift
//  Piratic
//
//  Shared side effects for card context menus: play, watchlist, bookmark folders,
// mark watched, hide from Continue Watching. Views only pass navigation / openURL.
//

import CoreMediaServers
import Combine
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import KinoPubBackend
import PiraticUI
import PiraticMetadata
import PiraticMedia
import OSLog
import PiraticLogging

@MainActor
final class MediaCardMenuCoordinator: ObservableObject {

  @Published private(set) var folders: [Bookmark] = []
  /// When set, the hosting view should present the New Folder alert for this item.
  @Published var newFolderItemID: Int?
  @Published var newFolderName: String = ""
  /// What a bookmark toggle says, the same HUD the detail page shows.
  @Published var hudToast: HudToast?
  /// «Добавлено в Закладки ⌄» after a one-press add (`BookmarkQuickAdd`).
  @Published var bookmarkBanner: BookmarkAddedBanner?
  /// The title editor a card's menu asked for (admin only).
  @Published var imagePickerTarget: TitleImagePickerTarget?
  /// The title a card's «Скачать» is downloading: a series' episodes sheet over it, or a
  /// film's quality/cellular/no-room questions (`CardDownloadHost`).
  @Published var downloadModel: MediaItemModel?
  /// The source a card goes on in gave nothing: the reason, and the other sources to pick from.
  @Published var unavailableSource: UnavailableSource?
  /// A series' «Скачать» opens the detail page's episodes sheet.
  @Published var showsDownloadSheet = false
  /// Views on screen that present what «Скачать» opens (`CardDownloadHost`). A screen
  /// without one offers no «Скачать»: its press would open nothing.
  var downloadHosts = 0
  /// The latest «Скачать» press: an older lookup that answers late is dropped.
  private var downloadGeneration = 0
  /// The latest press on a trailer, while its stream is being found.
  private var trailerLookup: Task<Void, Never>?

  private let contentService: VideoContentService
  private let actionsService: UserActionsService
  private let contentStore: ContentStore
  private let membership: BookmarkMembershipStore
  private weak var errorHandler: ErrorHandler?

  init(contentService: VideoContentService,
       actionsService: UserActionsService,
       contentStore: ContentStore,
       membership: BookmarkMembershipStore = .shared) {
    self.contentService = contentService
    self.actionsService = actionsService
    self.contentStore = contentStore
    self.membership = membership
    // The list on hand from the start, so the first `refreshFolders()` has nothing to say.
    folders = BookmarkFoldersStore.shared.folders.recentlyUpdatedFirst()
  }

  /// Convenience from the shared app context. Call `bind(errorHandler:)` from the view.
  convenience init(appContext: AppContextProtocol = AppContext.shared) {
    self.init(contentService: appContext.contentService,
              actionsService: appContext.actionsService,
              contentStore: appContext.contentStore)
  }

  func bind(errorHandler: ErrorHandler) {
    self.errorHandler = errorHandler
    // A folder made anywhere (the one-press add's «Закладки», the banner's «Новая папка»)
    // reaches this menu's list without waiting for its view to appear again. The first
    // value is the list on hand, already given by `refreshFolders()`.
    guard folderSubscription == nil else { return }
    folderSubscription = BookmarkFoldersStore.shared.$folders
      .dropFirst()
      .receive(on: DispatchQueue.main)
      .sink { [weak self] in self?.show($0) }
  }

  private var folderSubscription: AnyCancellable?

  func report(_ error: Error) {
    errorHandler?.setError(error)
  }

  /// Bookmark folders, from the store shared by every coordinator in the app.
  ///
  /// Each screen that can show a card menu owns its own coordinator, and each one calls
  /// this on `.task` — so opening the app used to fire `GET /v1/bookmarks` twenty-odd
  /// times for the same 519 bytes, and every navigation fired more. The call sites are
  /// not wrong (a view should be able to ask for what it needs); fetching per-caller
  /// was. `BookmarkFoldersStore` keeps the list across launches and only goes to the
  /// network when it has nothing, so an ordinary screen — a detail page above all —
  /// opens without a bookmarks request at all.
  func refreshFolders() async {
    show(await BookmarkFoldersStore.shared.ensureLoaded(using: contentService))
  }

  /// Refetch after a mutation that changed the folder list itself. Every other
  /// coordinator picks the new list up from the store on its next `refreshFolders()`.
  func reloadFolders() async {
    show(await BookmarkFoldersStore.shared.reload(using: contentService))
  }

  /// Publishes only a list that differs. `.task` runs again on every return to a tab, and
  /// each mounted page re-published the same folders and rebuilt all its cards: the largest
  /// app share of a 0.7 s tab-switch hang on iPad (MetricKit, 2026-12-22).
  private func show(_ list: [Bookmark]) {
    let sorted = list.recentlyUpdatedFirst()
    if sorted != folders { folders = sorted }
  }

  /// Folder ids that contain this card's title — this device's membership over what the
  /// card's payload said. Read from the store, not the painted state: the card only paints
  /// folders its listing reported (`ViewerStateReader`), the menu needs everything known.
  /// Never hits the network (`get-item-folders` is gone on purpose).
  func containingFolders(for card: MediaCard) -> Set<Int> {
    membership.folderIDs(for: card.itemID, serverHint: card.reportedState.bookmarkFolderIDs ?? [])
  }

  func containingFolders(itemID: Int, serverHint: Set<Int> = []) -> Set<Int> {
    membership.folderIDs(for: itemID, serverHint: serverHint)
  }

  func promptNewFolder(for itemID: Int) {
    newFolderName = ""
    newFolderItemID = itemID
  }

  func cancelNewFolder() {
    newFolderItemID = nil
    newFolderName = ""
  }

  func confirmNewFolder() {
    let title = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let itemID = newFolderItemID, !title.isEmpty else {
      cancelNewFolder()
      return
    }
    newFolderItemID = nil
    newFolderName = ""
    Task {
      do {
        let folderId = try await actionsService.createBookmarkFolder(title: title)
        try await contentService.toggleBookmark(itemId: itemID, folderId: folderId)
        let wasSaved = membership.isBookmarked(itemID)
        _ = membership.toggle(itemID: itemID, folderID: folderId)
        if !wasSaved { DownloadWhenSaving.saved(itemID: itemID) }
        objectWillChange.send()
        // The folder list itself changed, so this is the one place a card menu is
        // allowed to go and fetch it again.
        await reloadFolders()
        contentStore.invalidateBookmarkMembership()
      } catch {
        errorHandler?.setError(error)
      }
    }
  }

  // MARK: - Actions

  /// Change Images is there only with a worker admin token.
  var canChangeImages: Bool {
    WorkerImageAdminTokenStore.isConfigured && AppContext.shared.metadataService.images.isConfigured
  }

  func changeImages(_ card: MediaCard) {
    imagePickerTarget = TitleImagePickerTarget(kinopubID: card.itemID, imdb: card.imdbID,
                                               title: card.title,
                                               kinopoisk: card.kinopoiskID,
                                               overview: card.listFacts?.values.overview)
  }

  func play(_ card: MediaCard, inHero: Bool = false, navigation: NavigationState) {
    // The same title just closed: skip the details lookup and open on the warm session.
    if let cached = WarmPlaybackCache.shared.peek(
      titleID: card.itemID, playableID: card.id, season: card.season, video: card.video
    )?.item {
      // The ticket ties the wait to this card, so the spinner is on it.
      if let (ticket, _) = PlaybackLauncher.shared.beginResolving(cardID: card.id, inHero: inHero,
                                                                  cancelLookup: {}) {
        navigation.push(.player(cached, token: ticket))
      }
      return
    }
    // The spinner is on the card from the press: finding the episode is part of the wait.
    let launcher = PlaybackLauncher.shared
    let lookup = Task { () throws -> any PlayableItem & Sendable in
      try Task.checkCancellation()
      do {
        let playable = try await Self.resolve(card, using: contentService, preferCachedTitle: inHero).playable
        try Task.checkCancellation()
        return playable
      } catch {
        // No answer for the title (a plane): its download plays, as from «Загружено».
        if !(error is CancellationError), !Task.isCancelled, let download = Self.offlineDownload(for: card) {
          Logger.app.notice("card play: item \(card.itemID) lookup failed, playing its download offline")
          return download
        }
        throw error
      }
    }
    guard let (ticket, deadline) = launcher.beginResolving(cardID: card.id, inHero: inHero,
                                                           cancelLookup: { lookup.cancel() }) else {
      lookup.cancel()
      return
    }
    let origin = PlaybackLauncher.place(of: navigation)
    func canPresent() -> Bool {
      guard launcher.isCurrent(ticket) else { return false }
      guard PlaybackLauncher.appIsActive, PlaybackLauncher.place(of: navigation) == origin else {
        launcher.endResolving(ticket)
        return false
      }
      return true
    }
    let handoff = Task {
      let clock = ContinuousClock()
      while !Task.isCancelled, canPresent() {
        let now = clock.now
        if now >= deadline {
          launcher.endResolving(ticket, keepsLookup: true)
          navigation.push(.player(DeferredCardPlayback(card: card, lookup: lookup), token: UUID()))
          return
        }
        try? await clock.sleep(until: min(now.advanced(by: .milliseconds(150)), deadline))
      }
    }
    Task {
      defer { handoff.cancel() }
      do {
        let playable = try await lookup.value
        guard canPresent() else { return }
        // Another source's copy opens at once, as from the title page: the launcher only
        // prepares kino.pub's streams.
        if playable is ExternalVideo { launcher.endResolving(ticket, keepsLookup: true) }
        navigation.push(.titlePlayer(playable, token: ticket))
      } catch {
        guard canPresent() else { return }
        launcher.endResolving(ticket)
        if let unavailable = error as? SourceUnavailable {
          offerSources(for: card, instead: unavailable.text, inHero: inHero, navigation: navigation)
        } else {
          errorHandler?.setError(error)
        }
      }
    }
  }

  // MARK: Another source, by the viewer's pick

  /// The alert over the card (`mediaCardNewFolderAlert` hosts it).
  struct UnavailableSource {
    let text: String
    let alternatives: [PlaybackAlternatives.Alternative]
    let play: @MainActor (PlaybackAlternatives.Alternative) -> Void
    /// The title's page, whose «Где смотреть» asks every source: the alert itself names only
    /// those known to have the title.
    let openPage: @MainActor () -> Void
  }

  /// `tried`: the sources picked already, which gave nothing either.
  private func offerSources(for card: MediaCard, instead text: String, tried: Set<String> = [], inHero: Bool,
                            navigation: NavigationState) {
    let failed = DeferredCardPlayback(card: card, failure: SourceUnavailable(text: text))
    let others = PlaybackAlternatives.shared.alternatives(for: failed).filter { !tried.contains($0.id) }
    unavailableSource = UnavailableSource(text: text, alternatives: others, play: { [weak self] alternative in
      self?.play(alternative, for: card, tried: tried.union([alternative.id]), inHero: inHero, navigation: navigation)
    }, openPage: {
      navigation.push(.detailsById(card.itemID))
    })
  }

  private func play(_ alternative: PlaybackAlternatives.Alternative, for card: MediaCard, tried: Set<String>,
                    inHero: Bool, navigation: NavigationState) {
    let launcher = PlaybackLauncher.shared
    let origin = PlaybackLauncher.place(of: navigation)
    var lookup: Task<Void, Never>?
    guard let (ticket, _) = launcher.beginResolving(cardID: card.id, inHero: inHero,
                                                    cancelLookup: { lookup?.cancel() }) else { return }
    lookup = Task {
      let outcome = await alternative.resolve()
      guard launcher.isCurrent(ticket) else { return }
      guard PlaybackLauncher.appIsActive, PlaybackLauncher.place(of: navigation) == origin else {
        return launcher.endResolving(ticket)
      }
      switch outcome {
      case let .play(playable, _):
        if playable is ExternalVideo { launcher.endResolving(ticket, keepsLookup: true) }
        navigation.push(.titlePlayer(playable, token: ticket))
      case .failed(let text):
        launcher.endResolving(ticket)
        offerSources(for: card, instead: text, tried: tried, inHero: inHero, navigation: navigation)
      case .serverFailed(let failure):
        launcher.endResolving(ticket)
        offerSources(for: card, instead: failure.text, tried: tried, inHero: inHero, navigation: navigation)
      }
    }
  }

  /// **What Play on a card plays** — the title's details, its seasons stamped, cached for
  /// the player, and the episode the card points at (or the title's next one). One answer
  /// for every surface that plays a card: Home, and the player's own Up Next tab. In the
  /// source the title was last watched from (`RememberedSourcePlayback`), else kino.pub's.
  /// Throws `SourceUnavailable` when that source gives nothing: another is the viewer's pick.
  static func resolve(_ card: MediaCard, using contentService: VideoContentService,
                      preferCachedTitle: Bool = false) async throws -> Resolved {
    let details = Task { try await resolveOnKinoPub(card, using: contentService, preferCachedTitle: preferCachedTitle) }
    return try await withTaskCancellationHandler {
      if let place = ServerContinue.shared.entry(for: card), let source = TVSourceStore.shared.source(id: place.sourceID) {
        return try await resolveOnServer(card, place, source: source, details: details)
      }
      return try await resolve(card, details: details)
    } onCancel: {
      details.cancel()
    }
  }

  typealias Resolved = (item: MediaItem, playable: any PlayableItem & Sendable)

  private static func resolve(_ card: MediaCard, details: Task<Resolved, Error>) async throws -> Resolved {
    guard RememberedSourcePlayback.source(for: card.itemID) != nil else { return try await details.value }
    // Another source plays: Кинопаб is only asked where the viewer stopped, and what is kept
    // of the title says that too when Кинопаб is slow or down.
    let kept = kept(card)
    let own: Resolved
    if let fresh = await answer(of: details, waiting: kept?.isWhole == true ? headStart : nil) {
      own = fresh
    } else if let kept, !Task.isCancelled {
      own = kept.title
    } else {
      own = try await details.value
    }
    switch await RememberedSourcePlayback.open(own.item, playing: own.playable,
                                               kinoPub: { try? await details.value.playable }) {
    case .own:
      // Downloaded, or a part other sources don't carry.
      return try await details.value
    case .copy(let video):
      try Task.checkCancellation()
      return (own.item, video)
    case .unavailable(let failure):
      try Task.checkCancellation()
      throw failure
    }
  }

  /// A card that shows the place of the viewer's own server goes on there.
  private static func resolveOnServer(_ card: MediaCard, _ entry: ServerContinue.Entry, source: TVSource,
                                      details: Task<Resolved, Error>) async throws -> Resolved {
    // kino.pub's item keeps the resume point and the marks; without it the server plays all the same.
    let hasKinoPub = card.itemID > 0
    let kept = AppContext.shared.localProgressStore.snapshot(for: card.itemID) ?? entry.item
    let own = hasKinoPub ? await answer(of: details, waiting: kept == nil ? nil : headStart) : nil
    try Task.checkCancellation()
    guard let item = own?.item ?? kept else { throw ServerPlaceError(kind: source.kind) }
    let kinoPub: @MainActor () async -> (any PlayableItem)? = { try? await details.value.playable }
    switch await RememberedSourcePlayback.open(entry.place, on: source, item: item, kinoPub: hasKinoPub ? kinoPub : nil) {
    case .copy(let video):
      try Task.checkCancellation()
      return (item, video)
    case .unavailable(let failure):
      try Task.checkCancellation()
      throw failure
    case .own:
      return try await details.value
    }
  }

  /// How long Кинопаб may keep a card waiting that plays from another source.
  private static let headStart: Swift.Duration = .seconds(1)

  /// The title as this device keeps it. `isWhole`: it has the very episode of the card, or it
  /// is a film; otherwise only Кинопаб knows what comes next, and this will do when it is down.
  private static func kept(_ card: MediaCard) -> (title: Resolved, isWhole: Bool)? {
    guard let item = AppContext.shared.localProgressStore.snapshot(for: card.itemID) else { return nil }
    let playable = playable(from: item, preferring: card)
    let isWhole = item.isSeries
      ? card.season != nil && playable.metadata.season == card.season && playable.metadata.video == card.video
      : !(item.videos ?? []).isEmpty
    return ((item, playable), isWhole)
  }

  /// Nil when it failed, or did not come within `limit`.
  private static func answer(of details: Task<Resolved, Error>, waiting limit: Swift.Duration?) async -> Resolved? {
    guard let limit else { return try? await details.value }
    let (answers, first) = AsyncStream.makeStream(of: Resolved?.self)
    let asking = Task { first.yield(try? await details.value) }
    let timer = Task {
      try? await Task.sleep(for: limit)
      first.yield(nil)
    }
    defer {
      asking.cancel()
      timer.cancel()
      first.finish()
    }
    for await answer in answers { return answer }
    return nil
  }

  private static func resolveOnKinoPub(_ card: MediaCard, using contentService: VideoContentService,
                                       preferCachedTitle: Bool) async throws -> Resolved {
    if preferCachedTitle, let (item, season, episode) = cachedBannerEpisode(card) {
      var playable = episode.stamped(season: season.number, mediaId: item.id,
                                     seriesTitle: item.localizedTitle)
      playable.files = []  // Cached episode facts do not vouch for its signed URLs.
      AppContext.shared.localProgressStore.cacheItem(item)
      return (item, playable)
    }
    // The banner's ordinary movie already tells us the video id via its cached title.
    // Only signed links need refreshing. An incomplete listing or an ambiguous version
    // still goes through the same details lookup as a catalogue card.
    if preferCachedTitle, let cached = cachedBannerVideo(card),
       let links = await MediaLinksResolver.shared.links(forMediaId: cached.videoID, using: contentService),
       links.files.hasPlayableURLs {
      try Task.checkCancellation()
      var item = cached.item
      item.videos?[cached.index].applyPlaybackLinks(links)
      AppContext.shared.localProgressStore.cacheItem(item)
      return (item, item)
    }
    try Task.checkCancellation()
    var item = try await contentService.fetchDetails(
      for: "\(card.itemID)", excludeLinks: preferCachedTitle && card.isSeries
    ).item
    try Task.checkCancellation()
    // Stamp the seasons before an episode leaves this scope: `/v1/watching*` keys
    // on the item id and an episode carries it only from here.
    item.stampSeasons()
    AppContext.shared.localProgressStore.cacheItem(item)
    BookmarkMembershipStore.shared.seed(from: item)
    return (item, playable(from: item, preferring: card))
  }

  /// Only an unambiguous video we already know. Warming never asks for title details.
  func warmBannerLinks(_ card: MediaCard) {
    guard let videoID = Self.cachedBannerVideo(card)?.videoID
      ?? Self.cachedBannerEpisode(card)?.episode.id else { return }
    Task {
      await MediaLinksResolver.shared.warm(forMediaId: videoID, using: contentService)
    }
  }

  private static func cachedBannerEpisode(_ card: MediaCard) -> (item: MediaItem, season: Season, episode: Episode)? {
    guard card.isSeries, let seasonNumber = card.season, let episodeNumber = card.video,
          let cached = ListedItemCache.shared.item(id: card.itemID) else { return nil }
    let item = WatchingListCache.shared.reconciled(cached)
    guard let season = item.seasons?.first(where: { $0.number == seasonNumber }),
          let episode = season.episodes.first(where: { $0.number == episodeNumber }),
          episode.id > 0 else { return nil }
    return (item, season, episode)
  }

  private static func cachedBannerVideo(_ card: MediaCard) -> (item: MediaItem, videoID: Int, index: Int)? {
    guard card.itemID > 0, !card.isSeries,
          let cached = ListedItemCache.shared.item(id: card.itemID),
          !cached.isEpisodicType, cached.playbackVariants.isEmpty else { return nil }
    let item = WatchingListCache.shared.reconciled(cached)
    guard let video = item.primaryVideo, video.id > 0,
          let index = item.videos?.firstIndex(where: { $0.id == video.id }) else { return nil }
    return (item, video.id, index)
  }

  func toggleWatchlist(_ card: MediaCard) {
    if let local = LocalFollow(card: card) {
      toggleLocalFollow(local)
      return
    }
    let library = AppContext.shared.libraryState
    let previous = AppContext.shared.viewerState
      .state(for: card.ref, reported: card.reportedState).isFollowing == true
    let next = !previous
    // Optimistic: the next menu open must already say «Подписаться» / «Отписаться».
    library.setWatchlist(itemId: card.itemID, value: next)
    if next { FollowedSeriesStore.shared.observe(card, isFollowed: true) }
    // Following is what new-episode notifications are for — ask here, not at launch.
    if next { NotificationPermission.shared.requestInContext() }
    hudToast = HudToast(
      systemImage: next ? "plus" : "minus",
      title: (next ? "Added to Watchlist" : "Removed from Watchlist").localized
    )
    objectWillChange.send()
    Task {
      do {
        try await actionsService.toggleWatchlist(id: card.itemID)
        contentStore.invalidate(family: .watch)
        await WatchingListCache.shared.refreshFollowed(using: contentService)
      } catch {
        library.setWatchlist(itemId: card.itemID, value: previous)
        objectWillChange.send()
        errorHandler?.setError(error)
      }
    }
  }

  func toggleBookmark(itemID: Int, folder: Bookmark, serverHint: Set<Int> = []) {
    let outcome = BookmarkFolderToggle.toggle(
      itemID: itemID, folderID: folder.id,
      current: membership.folderIDs(for: itemID, serverHint: serverHint),
      service: contentService, contentStore: contentStore, membership: membership
    ) { [weak self] _, error in
      self?.objectWillChange.send()
      self?.errorHandler?.setError(error)
    }
    hudToast = outcome.hud
    objectWillChange.send()
  }

  /// Safari's one press, from a card menu or the Home hero's Bookmarks: out of every
  /// folder, or into «Закладки» with the banner (`BookmarkQuickAdd`).
  func quickToggleBookmark(itemID: Int, serverHint: Set<Int> = [], subject: BookmarkSubject? = nil,
                           isFromButton: Bool = false) {
    BookmarkQuickAdd.toggle(
      itemID: itemID,
      current: membership.folderIDs(for: itemID, serverHint: serverHint),
      services: .init(content: contentService, actions: actionsService, contentStore: contentStore),
      update: { [weak self] _ in self?.objectWillChange.send() },
      banner: { [weak self] in
        var banner = $0
        banner.subject = subject
        banner.isFromButton = isFromButton
        self?.bookmarkBanner = banner
      },
      onError: { [weak self] in self?.errorHandler?.setError($0) }
    )
    objectWillChange.send()
  }

  /// A TMDB series' card: followed on the device (`LocalFollowStore`), with no account —
  /// the same HUD and the same in-context ask for notifications as a kino.pub follow.
  func toggleLocalFollow(_ entry: LocalFollow) {
    let next = LocalFollowStore.shared.toggle(entry)
    if next { NotificationPermission.shared.requestInContext() }
    hudToast = HudToast(
      systemImage: next ? "plus" : "minus",
      title: (next ? "Added to Watchlist" : "Removed from Watchlist").localized
    )
    objectWillChange.send()
  }

  /// A TMDB title's card: in or out of the device's «Закладки» (`LocalBookmarkStore`).
  func toggleLocalBookmark(_ entry: LocalBookmark) {
    if LocalBookmarkStore.shared.toggle(entry) {
      bookmarkBanner = BookmarkAddedBanner(itemID: entry.itemID, folderID: LocalBookmarkStore.folderID,
                                           folderTitle: LocalBookmarkHome.title,
                                           isLocal: true, subject: BookmarkSubject(local: entry))
    } else {
      bookmarkBanner = BookmarkQuickAdd.removedBanner(itemID: entry.itemID, from: [LocalBookmarkStore.folderID])
    }
    objectWillChange.send()
  }

  /// «Убрать из закладок»: out of every folder that holds the title.
  func removeFromAllBookmarks(itemID: Int, serverHint: Set<Int> = []) {
    let current = membership.folderIDs(for: itemID, serverHint: serverHint)
    BookmarkQuickAdd.removeAll(
      itemID: itemID,
      from: current,
      services: .init(content: contentService, actions: actionsService, contentStore: contentStore),
      update: { [weak self] _ in self?.objectWillChange.send() },
      onError: { [weak self] in self?.errorHandler?.setError($0) }
    )
    bookmarkBanner = BookmarkQuickAdd.removedBanner(itemID: itemID, from: current)
    objectWillChange.send()
  }

  /// Mark watched / new. `removeFromContinueWatching` for CW / episode rails only.
  func toggleWatched(_ card: MediaCard, removeFromContinueWatching: Bool) {
    let video = card.video ?? (card.isSeries ? nil : 1)
    guard let video else { return }
    let markingWatched = !card.isWatched
    if removeFromContinueWatching {
      contentStore.removeCard(id: card.id, from: .continueWatching)
      AppContext.shared.localProgressStore.clear(id: card.itemID)
    }
    // The optimistic mark the title page sets too, so a list that reads local marks
    // (Downloads' ticks) follows at once; fresh server data reconciles it away.
    let ref = MediaRef(itemID: card.itemID, season: card.season, number: video)
    let library = AppContext.shared.libraryState
    let previous = library.watched(ref)
    library.setWatched(ref, markingWatched)
    presentWatchedHud(nowWatched: markingWatched)
    Task {
      do {
        try await actionsService.setWatched(markingWatched, id: card.itemID, video: video, season: card.season)
        if !removeFromContinueWatching, !card.isSeries { keepFilmMark(card, watched: markingWatched) }
        watchMarkLanded(on: card.itemID)
        await RememberedSourcePlayback.markOnServers(itemID: card.itemID, watched: markingWatched,
                                                     season: card.season, episode: video, using: contentService)
      } catch {
        library.setWatched(ref, previous ?? !markingWatched)
        errorHandler?.setError(error)
        if removeFromContinueWatching {
          contentStore.invalidate(family: .watch)
        }
      }
    }
  }

  /// A film's mark on the device too, as the title page keeps it: Кинопаб knows nothing of the
  /// films left unfinished under earlier accounts (`ImportedLibrary`), and a place left here or
  /// on another device would bring the film back to «Продолжить». Once Кинопаб has the mark, so
  /// that a refused one changes nothing.
  private func keepFilmMark(_ card: MediaCard, watched: Bool) {
    let store = AppContext.shared.localProgressStore
    let saved = store.savedWatch(forId: card.itemID, season: nil, episode: nil)
    if watched {
      store.recordFinished(mediaId: card.itemID,
                           duration: card.durationSeconds.map(Double.init) ?? saved?.duration ?? 1,
                           season: nil, episode: nil)
      contentStore.removeCard(id: card.itemID, from: .unfinishedSerials)
    } else if saved?.isFinished == true {
      store.clear(id: card.itemID)
    }
  }

  /// Bulk season toggle — same `/v1/watching/toggle` shape as the detail «…» menu.
  func markSeasonWatched(_ card: MediaCard, removeFromContinueWatching: Bool) {
    guard let season = card.season else { return }
    if removeFromContinueWatching {
      contentStore.removeCard(id: card.id, from: .continueWatching)
      AppContext.shared.localProgressStore.clear(id: card.itemID)
    }
    presentWatchedHud(nowWatched: true)
    Task {
      do {
        _ = try await actionsService.toggleWatching(id: card.itemID, video: nil, season: season)
        watchMarkLanded(on: card.itemID)
        await RememberedSourcePlayback.markOnServers(itemID: card.itemID, watched: true, season: season,
                                                     using: contentService)
      } catch {
        errorHandler?.setError(error)
        if removeFromContinueWatching {
          contentStore.invalidate(family: .watch)
        }
      }
    }
  }

  /// Completes remaining episodes in the card's season (detail «Отметить непросмотренные»).
  func markUnwatchedInSeason(_ card: MediaCard) {
    guard let season = card.season else { return }
    presentWatchedHud(nowWatched: true)
    Task {
      do {
        _ = try await actionsService.toggleWatching(id: card.itemID, video: nil, season: season)
        watchMarkLanded(on: card.itemID)
        await RememberedSourcePlayback.markOnServers(itemID: card.itemID, watched: true, season: season,
                                                     using: contentService)
      } catch {
        errorHandler?.setError(error)
      }
    }
  }

  /// Marks every incomplete season watched — fetches details for the season list.
  func markAllEpisodesWatched(_ card: MediaCard, removeFromContinueWatching: Bool) {
    if removeFromContinueWatching {
      contentStore.removeCard(id: card.id, from: .continueWatching)
      AppContext.shared.localProgressStore.clear(id: card.itemID)
    }
    presentWatchedHud(nowWatched: true)
    Task {
      do {
        let item = try await contentService.fetchDetails(for: "\(card.itemID)").item
        for season in item.seasons ?? [] where season.episodes.contains(where: { !$0.isWatched }) {
          _ = try await actionsService.toggleWatching(id: card.itemID, video: nil, season: season.number)
        }
        watchMarkLanded(on: card.itemID)
        await RememberedSourcePlayback.markOnServers(itemID: card.itemID, watched: true, using: contentService)
      } catch {
        errorHandler?.setError(error)
        if removeFromContinueWatching {
          contentStore.invalidate(family: .watch)
        }
      }
    }
  }

  /// The server has the mark: forget the title's kept payload (it still says what was
  /// watched before) and refetch the watch rows — Continue Watching repaints from both.
  private func watchMarkLanded(on itemID: Int) {
    HomeCatalog.forgetTitleDetails(itemID)
    contentStore.invalidate(family: .watch)
    Task { await LocalFollowCopies.shared.marksChanged(on: itemID, using: contentService) }
  }

  private func presentWatchedHud(nowWatched: Bool) {
    if nowWatched {
      hudToast = HudToast(systemImage: "checkmark", title: "Watched".localized)
    } else {
      hudToast = HudToast(systemImage: MediaCardContextMenus.unwatchedGlyph,
                          title: "Hud_MarkedUnwatched".localized)
    }
  }

  // MARK: Quick row: Найти, Трейлер, a TMDB title's watched mark

  /// «Где смотреть» for a TMDB title from its card (the quick row's «Найти»), the sheet
  /// the guest banner's «Смотреть» opens (`GuestWhereToWatch`).
  let whereToWatch = GuestWhereToWatch()

  func findWhereToWatch(item: MediaItem, external: ExternalTitle) {
    whereToWatch.open(item: item, external: external, metadata: AppContext.shared.metadataService)
  }

  /// The trailer on YouTube instead: ours, if a press is still looking for it, does not open
  /// under it. On tvOS its app, there is no browser, or that app in the App Store.
  func openInYouTube(_ video: TrailerRef) {
    trailerLookup?.cancel()
#if os(tvOS)
    Task { await WatchServiceApp.openYouTube(video) }
#elseif os(macOS)
    if let url = video.webURL { NSWorkspace.shared.open(url) }
#else
    if let url = video.webURL { UIApplication.shared.open(url) }
#endif
  }

  /// The card's trailer in our player, as the title page's Trailer finds it: the worker's
  /// best with sound (TVOE, ivi, START, Kinopoisk, Apple), else kino.pub's own; a HUD
  /// when there is none.
  func playTrailer(_ card: MediaCard, pushRoute: @escaping (Route) -> Void) {
    let service = contentService
    trailerLookup?.cancel()
    trailerLookup = Task { @MainActor in
      let external = ExternalTitle(itemID: card.itemID)
      if let client = AppContext.shared.metadataService.tvoeTrailers {
        var refs: [HeroTrailerRef]
        if let trailer = card.trailer {
          refs = await client.heroTrailers(tmdb: trailer.tmdbKey, season: trailer.season)
        } else if let external {
          refs = await client.heroTrailers(tmdb: external.tmdbKey)
        } else {
          refs = await client.heroTrailers(kinopub: card.itemID)
        }
        guard !Task.isCancelled else { return }
        // A card of the trailers' rail plays even a silent cut rather than nothing.
        if let best = refs.first(where: \.hasSound) ?? (card.trailer == nil ? nil : refs.first) {
          let video = ExternalVideo(titleID: card.itemID, titleName: card.title, name: nil,
                                    streamURL: best.url, userAgent: nil,
                                    sourceKey: best.url.absoluteString,
                                    isHLS: best.isHLS)
          KnownTrailers.shared.note(HeroTrailerStream(best), itemID: card.itemID)
          pushRoute(.trailerPlayer(video, token: UUID()))
          return
        }
      }
      if external == nil,
         let item = try? await service.fetchDetails(for: "\(card.itemID)", excludeLinks: true).item,
         let own = item.trailerURL {
        guard !Task.isCancelled else { return }
        KnownTrailers.shared.note(HeroTrailerStream(url: own), itemID: card.itemID)
        pushRoute(.trailerPlayer(item, token: UUID()))
        return
      }
      guard !Task.isCancelled else { return }
      hudToast = HudToast(systemImage: "play.slash", title: "Menu_Quick_NoTrailer".localized)
    }
  }

  /// A TMDB title's watched mark, kept on the device (and in iCloud with the history).
  func isLocallyWatched(_ card: MediaCard) -> Bool {
    AppContext.shared.localProgressStore
      .savedWatch(forId: card.itemID, season: nil, episode: nil)?.isFinished == true
  }

  func toggleLocalWatched(_ card: MediaCard) {
    let store = AppContext.shared.localProgressStore
    let nowWatched = !isLocallyWatched(card)
    if nowWatched {
      store.recordFinished(mediaId: card.itemID, duration: 1, season: nil, episode: nil)
      if card.serverID != nil { contentStore.removeCard(id: card.itemID, from: .continueWatching) }
    } else {
      store.clear(id: card.itemID)
    }
    SubscriptionCalendar.shared.setWatched(nowWatched, itemID: card.itemID)
    if let external = ExternalTitle(itemID: card.itemID), !external.isSeries {
      let ids = MediaServerIDs(imdb: nil, linkedTMDB: external.tmdbKey, isSeries: false)
      Task { MediaServers.shared.setWatched(nowWatched, titles: await MediaServers.shared.titles(for: ids)) }
    }
    presentWatchedHud(nowWatched: nowWatched)
  }

  /// A card's «Скачать»: a kino.pub title, on a platform that downloads.
  func canDownload(_ card: MediaCard) -> Bool {
    FeatureFlags.downloadsEnabled && downloadHosts > 0 && ExternalTitle(itemID: card.itemID) == nil
  }

  /// Whether the card's menu shows «Скачать»: not for a film or an episode that is downloading
  /// or on the device already. A series' card that names no episode keeps it: it opens the
  /// list of all episodes.
  func offersDownload(_ card: MediaCard) -> Bool {
    guard canDownload(card) else { return false }
    let center = AppContext.shared.downloadsCenter
    guard card.isSeries else { return !center.holds(itemID: card.itemID, season: nil, video: card.video) }
    guard let season = card.season, let video = card.video else { return true }
    return !center.holds(itemID: card.itemID, season: season, video: video)
  }

  /// **What «Скачать» on a card does**: what the detail page's Download does, without
  /// opening the page. A series opens the episodes sheet (`DownloadEpisodesSheet`); a
  /// film starts its download, asking what the page would ask. The title's details come
  /// first: a card carries no seasons or links.
  func download(_ card: MediaCard) {
    guard canDownload(card) else { return }
    downloadGeneration += 1
    let generation = downloadGeneration
    let service = contentService
    let errors = errorHandler
    Task { @MainActor in
      do {
        var item = try await service.fetchDetails(for: "\(card.itemID)", excludeLinks: card.isSeries).item
        guard generation == downloadGeneration else { return }
        item.stampSeasons()
        AppContext.shared.localProgressStore.cacheItem(item)
        // Bookmark membership is not seeded from here: a lookup that answers after a
        // folder change would bring the old folders back.
        let model = MediaItemModel(mediaItemId: item.id,
                                   knownItem: item,
                                   itemsService: service,
                                   downloadManager: AppContext.shared.downloadManager,
                                   linkProvider: AppRoutesLinkProvider(),
                                   errorHandler: errors ?? ErrorHandler())
        // The earlier title's open question, if any, is answered «Cancel» before it goes.
        downloadModel?.downloadPrompt?.answer(nil)
        downloadModel = model
        if item.isSeries, !(item.seasons ?? []).isEmpty {
          showsDownloadSheet = true
        } else {
          showsDownloadSheet = false
          model.startCurrentDownload()
        }
      } catch {
        report(error)
      }
    }
  }

  func hideFromContinueWatching(_ card: MediaCard) {
    contentStore.removeCard(id: card.id, from: .continueWatching)
    AppContext.shared.localProgressStore.clear(id: card.itemID)
    // A title kino.pub lacks has no history there.
    guard card.itemID > 0 else { return }
    Task {
      do {
        try await actionsService.clearHistoryForItem(id: card.itemID)
      } catch {
        errorHandler?.setError(error)
        contentStore.invalidate(family: .watch)
      }
    }
  }

  // MARK: - Play target

  /// The card's title from the device, when it can't be asked for: the episode the card
  /// names, else the one the last seen title would play next (`DownloadsLibrary.offlinePick`).
  @MainActor
  static func offlineDownload(for card: MediaCard) -> DownloadMeta? {
    let context = AppContext.shared
    let metas = context.downloadsCenter.downloaded.map(\.meta)
    guard metas.contains(where: { $0.id == card.itemID }) else { return nil }
    let next: (season: Int?, video: Int?)? = context.localProgressStore.snapshot(for: card.itemID)
      .flatMap { item in
        guard let (season, episode) = item.primaryEpisode else { return nil }
        return (season.number, episode.number)
      }
    return DownloadsLibrary.offlinePick(from: metas, itemID: card.itemID,
                                        season: card.season, video: card.video, next: next,
                                        watched: DownloadWatched.keys(of: metas.filter { $0.id == card.itemID },
                                                                      context: context))
  }

  private static func playable(from item: MediaItem, preferring card: MediaCard) -> any PlayableItem & Sendable {
    if let seasonNum = card.season, let video = card.video,
       let season = item.seasons?.first(where: { $0.number == seasonNum }),
       let episode = season.episodes.first(where: { $0.number == video }) {
      return episode.stamped(season: season.number, mediaId: season.mediaId,
                             seriesTitle: item.localizedTitle)
    }
    if let (season, episode) = item.primaryEpisode {
      return episode.stamped(season: season.number, mediaId: season.mediaId,
                             seriesTitle: item.localizedTitle)
    }
    // A title in several videos: the one the card says, else the one its first play button
    // offers — the next set of a concert. `item` alone plays `primaryVideo`, which is the
    // first set again once it is watched.
    let variants = item.playbackVariants
    if !variants.isEmpty {
      if card.season == nil, let video = card.video,
         let offered = variants.first(where: { $0.number == video }) {
        return offered
      }
      if let next = item.playChoices.first(where: { !$0.isWatched }) ?? item.playChoices.first {
        return next
      }
    }
    return item
  }
}

/// A card whose original details request is still in flight when its player opens.
/// Keep the route identity stable while the player adopts the actual film or episode.
final class DeferredCardPlayback: PlayableItem {
  let card: MediaCard
  private let identity = UUID()
  @MainActor private var lookup: Task<any PlayableItem & Sendable, Error>?

  var id: Int { card.itemID }
  var metadata: WatchingMetadata { .init(id: id, video: card.video, season: card.season) }
  var files: [FileInfo] { [] }
  var trailer: Trailer? { nil }
  var subtitles: [Subtitle] { [] }

  @MainActor
  init(card: MediaCard, lookup: Task<any PlayableItem & Sendable, Error>) {
    self.card = card
    self.lookup = lookup
  }

  /// A lookup that has already come to nothing: the player opens on the reason and the other
  /// sources, and «Попробовать снова» looks again.
  @MainActor
  convenience init(card: MediaCard, failure: SourceUnavailable) {
    self.init(card: card, lookup: Task { throw failure })
  }

  @MainActor
  func takeLookup(using service: VideoContentService) -> Task<any PlayableItem & Sendable, Error> {
    if let lookup {
      self.lookup = nil
      return lookup
    }
    return Task { try await MediaCardMenuCoordinator.resolve(card, using: service).playable }
  }

  static func == (lhs: DeferredCardPlayback, rhs: DeferredCardPlayback) -> Bool { lhs.identity == rhs.identity }
  func hash(into hasher: inout Hasher) { hasher.combine(identity) }
}
