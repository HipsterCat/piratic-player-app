import Combine
import Foundation
import SwiftUI
import KinoPubBackend
import PiraticMedia
import OSLog
import PiraticLogging
import PiraticKit
import PiraticMetadata
import PiraticUI

/// The viewer's own kino.pub thumbs vote for a title. Votes are one-shot server-side.
enum MediaItemUserVote: Equatable {
  case none
  case up
  case down
}

/// A result belongs to one playable on this device. Lampac's online check only
/// means that the provider found a match, and several providers share a proxy host.
@MainActor @Observable
final class LampacPlaybackHistory {
  static let shared = LampacPlaybackHistory()
  enum Result: Int { case played, unknown, failed, incompatible }
  private var results: [String: (Result, Date)] = [:]

  func record(_ result: Result, key: String, now: Date = Date()) {
    results = results.filter { now.timeIntervalSince($0.value.1) < StreamHostHealth.memory }
    results[key] = (result, now)
  }

  func result(_ key: String, now: Date = Date()) -> Result {
    guard let (result, date) = results[key], now.timeIntervalSince(date) < StreamHostHealth.memory else { return .unknown }
    return result
  }

  func clear() { results.removeAll() }
}

extension LampacBalancer {
  func playbackKey(_ id: Int, season: Int? = nil, episode: Int? = nil) -> String {
    "lampac-\(self.id)-\(id)-\(season ?? 0)-\(episode ?? 0)"
  }

  @MainActor
  func menuName(_ id: Int, season: Int? = nil, episode: Int? = nil) -> String {
    guard let status = menuStatus(id, season: season, episode: episode) else { return name }
    return name + " · " + status
  }

  /// How this source did last time for this film or episode, or nil when it hasn't been tried.
  @MainActor
  func menuStatus(_ id: Int, season: Int? = nil, episode: Int? = nil) -> String? {
    switch LampacPlaybackHistory.shared.result(playbackKey(id, season: season, episode: episode)) {
    case .unknown: nil
    case .played: String(localized: "Lampac_Played")
    case .failed: String(localized: "Lampac_Failed")
    case .incompatible: String(localized: "Lampac_Incompatible")
    }
  }
}

/// What the «Где смотреть» popup lists, as its answers come in: the world's services, whether
/// they are still asked, VK Видео's and Rutube's live search. Its own observable, read only
/// inside the popup, so an answer redraws the popup alone — never the page or banner that
/// holds it (Sasha 2026-12-20: the title page «прыгает» under the popup as answers arrive).
@MainActor
@Observable
final class WhereToWatchFeed {
  /// The world's services; nil while first asked.
  var offers: [WatchOffer]?
  var loading = false
  /// VK Видео's and Rutube's live search, by offer id.
  var online: [String: OnlineSearchState] = [:]
  /// Offer ids Lampac found the film on (`MediaItemModel.lampacOffers`).
  var lampacFound: Set<String> = []
  /// Filmix and the viewer's Lampac server have this title: «В Пиратике» lists them as the
  /// page's row does (Sasha 2026-12-22: «почему тут разные списки?»).
  var filmixVoices: [FilmixVoice] = []
  /// The sources the viewer's Lampac server found the film on, each by its own name (Sasha
  /// 2026-12-23: not one «Lampac · Бесплатно» that may hold nothing); `lampacChecking` while
  /// some are still asked and none has it yet.
  var lampacSources: [LampacSourceRow] = []
  var lampacChecking = false
  /// The source picked on the popup's or the row's card, read once by the play that follows.
  var lampacPick: String?
  /// The viewer's Plex and Jellyfin servers that have the title, as their offers.
  var servers: [WatchOffer] = []
  /// The voice picked on the popup's Filmix row, read once by the play that follows.
  var filmixPick: String?
  /// A concert: VK Видео's and Rutube's cards stay, as their search, when the live search
  /// found nothing (Sasha 2026-12-23: «их карточки можно не убирать если не нашлось»).
  var keepsSearchCards = false

  var filmix: Bool { !filmixVoices.isEmpty }

  /// The live search as the popup shows it: a film Lampac found on VK Видео or Rutube counts
  /// as found when the worker's own search missed it.
  var onlineStates: [String: OnlineSearchState] {
    var states = keepsSearchCards ? online.filter { $0.value != .missing } : online
    for id in WhereToWatchPreferences.onlineProviders where lampacFound.contains(id) {
      if case .found? = states[id] { continue }
      states[id] = .found(nil, nil)
    }
    return states
  }
}

extension MediaIdentity {
  /// What Lampac is asked by: the title's names and ids, the Kinopoisk one included.
  var lampacKey: String { "\(filmixKey)|\(kinopoisk ?? 0)" }
}

/// One source the viewer's Lampac server found a film on: the service's name and mark, and
/// what it has (its voices, quality).
struct LampacSourceRow: Hashable, Identifiable {
  /// Lampac's module id (`hdvb`, `rezka`).
  let id: String
  let provider: WatchProvider
  let line: String?
}

/// One of Filmix's voices of a film: its name as shown, and Filmix's own label it plays by.
struct FilmixVoice: Hashable {
  let name: String
  let translation: String
}

/// What one Lampac source has for the film or an episode, for «Выберите версию».
struct LampacSourceFacts: Equatable {
  enum State: Equatable { case checking, found, missing, noAnswer }
  var state: State
  var voices = 0
  /// The dubs' own names («LostFilm», «ColdFilm»), in the source's order.
  var voiceNames: [String] = []
  /// The dub it plays unless another was picked, by the source's label.
  var openingVoice: String?
  var subtitles = false
  /// The files behind `subtitles`, for another source's video (`SubtitlePool`).
  var subtitleFiles: [Subtitle] = []
  var quality: String?
  /// The source's seasons (numbers), and how many episodes the asked season has.
  var seasons: [Int] = []
  var episodes = 0

  static let checking = LampacSourceFacts(state: .checking)
  static let missing = LampacSourceFacts(state: .missing)
  static let noAnswer = LampacSourceFacts(state: .noAnswer)
}

@MainActor
@Observable
final class MediaItemModel {

  @ObservationIgnored
  private var itemsService: VideoContentService
  @ObservationIgnored
  private var downloadManager: DownloadManager<DownloadMeta>
  @ObservationIgnored
  private var errorHandler: ErrorHandler
  @ObservationIgnored
  private var metadataService: MetadataService
  public var linkProvider: NavigationLinkProvider
  public var mediaItemId: Int

  /// Hero / metadata / library chrome. Sections that draw the title read this, not the page.
  let hero = MediaItemHeroState()
  /// Seasons, episode grid, download-prep sets for the rail.
  let seasons = MediaItemSeasonsState()
  /// Offers, streams, trailers, «Где смотреть».
  let playback = MediaItemPlaybackState()
  /// Similar, people shelves, collections, characters, lists, concert music.
  let extras = MediaItemExtrasState()
  /// Bumped when library / kino.pub status / download chrome change without a published field.
  var libraryRevision = 0

  /// Unstructured page work, cancelled when the cache drops this model; `.load` on a reload too.
  /// Keyed by UUID so a finished task leaves the map in `defer` — keeping completed
  /// tasks until `cancelPageLoads()` retains the model when a closure captures `self`.
  @ObservationIgnored private var pageTasks: [UUID: (kind: PageTaskKind, task: Task<Void, Never>)] = [:]
  @ObservationIgnored private var applyingExternalMetadata = false
  /// `didSet` did not run during `init`; computed setters do. Side effects wait until init ends.
  @ObservationIgnored private var didFinishInit = false

  private func noteMediaItemChanged(from oldValue: MediaItem) {
    if mediaItem.id != oldValue.id || mediaItem.cast != oldValue.cast
      || mediaItem.isEpisodicType != oldValue.isEpisodicType {
      cachedCast = nil
    }
  }

  private func noteExternalMetadataChanged(from oldValue: TitleMetadata) {
    guard didFinishInit, !applyingExternalMetadata else { return }
    applyingExternalMetadata = true
    defer { applyingExternalMetadata = false }
    if externalMetadata.cast != oldValue.cast || externalMetadata.crew != oldValue.crew {
      cachedCast = nil
    }
    if externalMetadata.soap4meID != oldValue.soap4meID, !playsWithoutPage { loadSoap4meFiles() }
    // The worker title's ids ride on every copy the page draws (sources never carry them).
    if externalMetadata.catalogIDs.isEmpty, !catalogIDs.isEmpty { externalMetadata.catalogIDs = catalogIDs }
    if externalMetadata.catalogRejected.isEmpty, !catalogRejected.isEmpty { externalMetadata.catalogRejected = catalogRejected }
    if externalMetadata.externalRatings != oldValue.externalRatings || externalMetadata.catalogIDs != oldValue.catalogIDs
        || externalMetadata.catalogRejected != oldValue.catalogRejected {
      recomposeWatchOffers()
    }
    if !playsWithoutPage { loadServerTitles() }
  }

  private func noteServerTitlesChanged() {
    let offers = serverTitles.map { WatchOffer.server($0.source.kind) }
    if whereToWatchFeed.servers != offers { whereToWatchFeed.servers = offers }
  }

  private func noteFilmixPostChanged() {
    let voices = filmixFiles().map { FilmixVoice(name: $0.displayName, translation: $0.translation) }
    if whereToWatchFeed.filmixVoices != voices { whereToWatchFeed.filmixVoices = voices }
  }

  private func noteLampacOffersChanged() {
    let found = Set(lampacOffers.keys)
    if whereToWatchFeed.lampacFound != found { whereToWatchFeed.lampacFound = found }
  }

  /// What a reload does with a page task that is still out.
  enum PageTaskKind {
    /// `fetchData()` asks for it again: the old one is dropped.
    case load
    /// Asked once per title (soap4.me's files, Plex, Filmix, Lampac, a season's schedule):
    /// a reload does not ask again, so the answer on its way is still wanted.
    case source
  }

  /// Another load of the same page: the details, shelves and metadata still out are stale.
  /// The sources and the viewer's own actions go on.
  private func cancelReloadedLoads() {
    // A metadata pass cut short must not draw its empty answer.
    metadataLoadGeneration += 1
    for (id, entry) in pageTasks where entry.kind == .load {
      entry.task.cancel()
      pageTasks[id] = nil
    }
    videoProbe?.cancel()
    videoProbe = nil
    metadataAheadOfKinopub = nil
  }

  /// The page is gone (popped, its model let go): everything still being read for it stops.
  /// Never the viewer's actions (`runUserAction`): a mark, a vote or a download pressed
  /// just before Back still reaches the server.
  func cancelPageLoads() {
    cancelReloadedLoads()
    pageTasks.values.forEach { $0.task.cancel() }
    pageTasks.removeAll()
    // Nothing is left that could answer.
    endVideosAsk()
    soap4meFilesLoad?.cancel()
    soap4meFilesLoad = nil
    lampacSearch?.cancel()
    lampacSearch = nil
  }

  /// Something the viewer asked for: watched, follow, a vote, a folder, a download. Not a
  /// page load — it holds the model and runs to its end after a reload or Back, or the
  /// change shown at once would be rolled back unsent.
  @discardableResult
  func runUserAction(_ operation: @escaping @MainActor (MediaItemModel) async -> Void) -> Task<Void, Never> {
    Task { @MainActor in await operation(self) }
  }

  /// Store an unstructured page task, dropped with the page (and by a reload for `.load`).
  @discardableResult
  func trackPageTask(_ kind: PageTaskKind = .source,
                     _ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    trackPageTask(kind) { _ in await operation() }
  }

  /// Same as `trackPageTask(_:_:)`, with the page passed in so the closure need not
  /// capture `self` — an escaping capture would keep the model alive past cache eviction.
  @discardableResult
  func trackPageTask(_ kind: PageTaskKind = .source,
                     _ operation: @escaping @MainActor (MediaItemModel) async -> Void) -> Task<Void, Never> {
    let id = UUID()
    let task = Task { @MainActor [weak self] in
      defer { self?.pageTasks.removeValue(forKey: id) }
      guard let self, !Task.isCancelled else { return }
      await operation(self)
    }
    pageTasks[id] = (kind, task)
    return task
  }

  isolated deinit {
    cancelPageLoads()
  }


  public var mediaItem: MediaItem {
    get { hero.mediaItem }
    set {
      let oldValue = hero.mediaItem
      hero.mediaItem = newValue
      noteMediaItemChanged(from: oldValue)
    }
  }

  struct CastSectionData {
    let members: [CastMember]
    let crew: [CastMember]
    let people: [(person: MediaPerson, member: CastMember)]
  }

  @ObservationIgnored
  private var cachedCast: CastSectionData?

  var castSection: CastSectionData {
    if let cachedCast { return cachedCast }
    let listed = TitleMetadata.enrich(names: mediaItem.castMembers, roleDepartment: "Acting", from: externalMetadata)
    let others = CastRanking.unlisted(externalMetadata.cast, besides: listed)
    let ranked = CastRanking.ranked(listed: listed, others: others, isEpisodic: mediaItem.isEpisodicType)
    let data = CastSectionData(members: listed + others, crew: externalMetadata.crew, people: ranked.map { member in
      // Through the worker (md5 of the Russian name, else TMDB); the card's own face is
    // the fallback when the worker cannot answer.
    let photo = ActorImageProvider.portraitURL(for: member) ?? member.photo
      return (MediaPerson.from(member, role: .actor, photoURL: photo, sourceItemID: mediaItem.id), member)
    })
    cachedCast = data
    return data
  }

  /// The rail's leads by name, for the hero of a title whose cast kino.pub does not list.
  /// Off the cached `castSection`; empty when kino.pub has its own list.
  var externalCastNames: [String] {
    guard mediaItem.castMembers.isEmpty, !externalMetadata.cast.isEmpty else { return [] }
    return castSection.people.map(\.member.name)
  }

  public var itemLoaded: Bool  {
    get { hero.itemLoaded }
    set { hero.itemLoaded = newValue }
  }
  /// True after `fetchDetails` fails. The page says so where the details would have
  /// been: under a hero painted from the card (`hasPaintedItem`), or over the whole
  /// page when there is nothing to paint — never only as a toast, which left an empty
  /// page with a message that was gone in a moment (Sasha, 2026-11-08).
  public var loadFailed: Bool  {
    get { hero.loadFailed }
    set { hero.loadFailed = newValue }
  }
  /// The failure behind `loadFailed`, so the retry state can say what actually went wrong.
  public var loadError: Error? {
    get { hero.loadError }
    set { hero.loadError = newValue }
  }
  /// Try Again is out: the failure stays on screen until the answer (`retry()`).
  public var isRetrying: Bool  {
    get { hero.isRetrying }
    set { hero.isRetrying = newValue }
  }

  /// Card → detail already handed us the item, or a previous fetch succeeded.
  /// Auth blips and revalidation failures must not wipe this paint.
  var hasPaintedItem: Bool { mediaItem.id == mediaItemId }

  /// "More like this", loaded alongside the page. Empty until it arrives, and left
  /// empty when it fails — the section hides itself rather than erroring over the art.
  public var similarItems: [MediaItem]  {
    get { extras.similarItems }
    set { extras.similarItems = newValue }
  }

  /// The author shelf — every credited director/creator at once, `/v1/items?director=`.
  /// Empty + loaded hides the section; not-yet-loaded shows a skeleton rail.
  public var moreFromDirector: [MediaItem]  {
    get { extras.moreFromDirector }
    set { extras.moreFromDirector = newValue }
  }
  public var moreFromDirectorLoaded: Bool  {
    get { extras.moreFromDirectorLoaded }
    set { extras.moreFromDirectorLoaded = newValue }
  }
  /// The cast shelf — `/v1/items?cast=`, scoped by `CastShelfPolicy`: one actor for a
  /// film, every performer for a concert or a stand-up set.
  public var moreWithActor: [MediaItem]  {
    get { extras.moreWithActor }
    set { extras.moreWithActor = newValue }
  }
  public var moreWithActorLoaded: Bool  {
    get { extras.moreWithActorLoaded }
    set { extras.moreWithActorLoaded = newValue }
  }

  /// The collections this title sits in, each with its own items — one shelf per
  /// collection, and the page's only editorial recommendation.
  public var collectionShelves: [CollectionShelf]  {
    get { extras.collectionShelves }
    set { extras.collectionShelves = newValue }
  }
  /// The Oscar and festival collections kino.pub files this title in, as awards: the
  /// fallback where Kinopoisk lists none (Sasha, 2026-11-29).
  public var collectionAwards: [Award]  {
    get { extras.collectionAwards }
    set { extras.collectionAwards = newValue }
  }

  /// Kinopoisk's list where it has one, else kino.pub's award collections.
  var awards: [Award] {
    externalMetadata.awards.isEmpty ? collectionAwards : externalMetadata.awards
  }

  /// The floor under the related area: more of the same type and genre, asked for only
  /// when everything above came back empty, so a concert or a TV show is never a page
  /// that recommends nothing.
  public var moreInGenre: [MediaItem]  {
    get { extras.moreInGenre }
    set { extras.moreInGenre = newValue }
  }
  public var moreInGenreTitle: String? {
    get { extras.moreInGenreTitle }
    set { extras.moreInGenreTitle = newValue }
  }
  /// The genres actually asked for — part of the row's id, so a shelf can never be
  /// mistaken for the previous page's.
  @ObservationIgnored
  private(set) var moreInGenreGenreIDs: [Int] = []

  /// Answered-or-failed flags. The genre floor waits on **all** of them: "still empty"
  /// and "came back empty" are different states, and firing on the first one asked for
  /// comedies while a concert's payload was still in flight.
  @ObservationIgnored
  private var similarLoaded = false
  @ObservationIgnored
  private var collectionsLoaded = false

  /// One collection the current title belongs to, with what is in it.
  public struct CollectionShelf: Identifiable {
    public let collection: Collection
    public let items: [MediaItem]
    public var id: Int { collection.id }
  }

  /// All bookmark folders, and the ids of those already holding this item.
  public var folders: [Bookmark]  {
    get { hero.folders }
    set { hero.folders = newValue }
  }
  public var folderIDsContainingItem: Set<Int>  {
    get { hero.folderIDsContainingItem }
    set { hero.folderIDsContainingItem = newValue }
  }
  public var isWatched: Bool  {
    get { hero.isWatched }
    set { hero.isWatched = newValue }
  }
  /// Where the page was scrolled to, for coming back to it (`MediaItemModelCache`).
  let scrollMemory = ScrollMemory()
  /// What the hero settled on (picture or poster, logo or lettered title) and how the
  /// page sits under the bars — kept here so coming back shows the same hero.
  let heroPhase = MediaItemHeroPhase()
  /// The season the rail is on, for coming back to it.
  let seasonsRail = SeasonsRailMemory()
  /// The hero's ambient trailer (macOS), kept with the page: coming back resumes it.
  let trailer = TrailerPreviewModel()
  public var myVote: MediaItemUserVote  {
    get { hero.myVote }
    set { hero.myVote = newValue }
  }
  /// The chooser, before a thumb is cast. kino.pub will not take it back.
  var showsVoteChoice: Bool {
    get { hero.showsVoteChoice }
    set { hero.showsVoteChoice = newValue }
  }
  /// Confirm a specific thumb (iOS / iPadOS / macOS ratings tile) before casting.
  var showsVoteConfirm: Bool {
    get { hero.showsVoteConfirm }
    set { hero.showsVoteConfirm = newValue }
  }
  /// A download asked for that the device has no room for; the page shows it as an alert.
  var downloadShortage: DownloadSpaceShortage? {
    get { hero.downloadShortage }
    set { hero.downloadShortage = newValue }
  }
  /// A question before a download starts: which quality, or whether cellular may carry it.
  var downloadPrompt: DownloadPrompt? {
    get { hero.downloadPrompt }
    set { hero.downloadPrompt = newValue }
  }
  /// The hero's download was pressed and is being got ready (links, skip timings, size):
  /// the circle spins from the press, not from when the network answers.
  private(set) var isPreparingDownload: Bool {
    get { hero.isPreparingDownload }
    set { hero.isPreparingDownload = newValue }
  }
  /// Episodes the download sheet has asked for that are still being got ready
  /// (`"<season>|<episode>"`): their buttons spin from the press.
  private(set) var preparingEpisodeDownloads: Set<String>  {
    get { seasons.preparingEpisodeDownloads }
    set { seasons.preparingEpisodeDownloads = newValue }
  }
  /// Seasons whose «Все» is gathering links and sizes: its button spins and a second
  /// press is ignored (Sasha's six presses gathered the season six times, 2026-12-07).
  private(set) var preparingSeasonDownloads: Set<Int>  {
    get { seasons.preparingSeasonDownloads }
    set { seasons.preparingSeasonDownloads = newValue }
  }
  /// Direction waiting on `showsVoteConfirm` (`true` = like).
  var pendingVoteUp: Bool {
    get { hero.pendingVoteUp }
    set { hero.pendingVoteUp = newValue }
  }
  /// Said again after the vote, once the chooser has gone.
  var showsVoteLockedNotice: Bool {
    get { hero.showsVoteLockedNotice }
    set { hero.showsVoteLockedNotice = newValue }
  }
  public var likeCount: Int  {
    get { hero.likeCount }
    set { hero.likeCount = newValue }
  }
  public var dislikeCount: Int  {
    get { hero.dislikeCount }
    set { hero.dislikeCount = newValue }
  }
  /// Glyph + Title confirmation for hero library actions. Cleared by the view
  /// modifier as soon as presentation starts.
  public var hudToast: HudToast? {
    get { hero.hudToast }
    set { hero.hudToast = newValue }
  }
  /// «Добавлено в Закладки ⌄» after a one-press add (`BookmarkQuickAdd`).
  var bookmarkBanner: BookmarkAddedBanner? {
    get { hero.bookmarkBanner }
    set { hero.bookmarkBanner = newValue }
  }

  /// TMDB (and later other sources) overlay. Empty when the proxy is unset or the
  /// title has no IMDb id — the page then draws exactly as before.
  public var externalMetadata: TitleMetadata {
    get { hero.externalMetadata }
    set {
      let oldValue = hero.externalMetadata
      hero.externalMetadata = newValue
      noteExternalMetadataChanged(from: oldValue)
    }
  }

  /// Keys rejected for the worker title (`/v1/title` `rejected`): their scores are not drawn.
  @ObservationIgnored
  private var catalogRejected: Set<String> = [] {
    didSet {
      if catalogRejected != oldValue, externalMetadata.catalogRejected != catalogRejected {
        externalMetadata.catalogRejected = catalogRejected
      }
    }
  }

  /// The worker title's ids (`/v1/title`), hand-set ones included, for «Перейти в».
  @ObservationIgnored
  private var catalogIDs: [String: String] = [:] {
    didSet {
      if catalogIDs != oldValue, externalMetadata.catalogIDs != catalogIDs { externalMetadata.catalogIDs = catalogIDs }
    }
  }

  private func loadCatalogIDs(generation: Int) async {
    guard let lookup = metadataService.catalogTitles else { return }
    let title: CatalogTitle?
    if let external {
      title = await lookup.byTMDB([external.tmdbKey])?[external.tmdbKey]
    } else {
      title = await lookup.byKinopub(mediaItemId)
    }
    // A title the worker answered for sets the ids even when it holds none; no answer keeps them.
    guard generation == metadataLoadGeneration, let title else { return }
    // The table reads a rejected score's page, whatever «Где смотреть» is set to.
    await metadataService.whereToWatch?.refreshServices()
    guard generation == metadataLoadGeneration else { return }
    catalogIDs = title.ids
    catalogRejected = title.rejected
    refreshingFrom?.catalogIDs = title.ids
    refreshingFrom?.catalogRejected = title.rejected
    if title.ids.isEmpty { externalMetadata.catalogIDs = [:] }
    reloadLampacForPages()
  }

  /// soap4.me's files of each episode (audio × quality), keyed `Soap4meSource.episodeKey`,
  /// for «Смотреть на soap4.me» in the episode's menu. Read once soap4.me is known to carry
  /// the series and this device may play from it.
  public private(set) var soap4meFiles: [String: [Soap4mePlayback.File]]  {
    get { playback.soap4meFiles }
    set { playback.soap4meFiles = newValue }
  }
  /// The title on the viewer's Plex and Jellyfin servers, one per service: the first server
  /// that has it.
  private(set) var serverTitles: [MediaServerTitle] {
    get { playback.serverTitles }
    set {
      let oldValue = playback.serverTitles
      playback.serverTitles = newValue
      noteServerTitlesChanged()
    }
  }
  /// Every server that has it: a series may be split between two of one service.
  @ObservationIgnored
  private var allServerTitles: [MediaServerTitle] = []
  /// What the servers were last asked for.
  @ObservationIgnored
  private var serverIDs: MediaServerIDs?
  /// Their files of the film or an episode, asked as «Выберите версию» opens.
  private(set) var serverFiles: [ServerFileKey: ServerFile]  {
    get { playback.serverFiles }
    set { playback.serverFiles = newValue }
  }

  struct ServerFileKey: Hashable {
    let sourceID: String
    let season: Int?
    let episode: Int?
  }

  enum ServerFile: Equatable {
    case checking, missing, noAnswer
    /// Its files there, never empty.
    case found([MediaServerCopy])
  }

  /// What Filmix plays of this title (its voices; links are asked again at play time), nil
  /// while unknown or when Filmix does not carry it surely.
  public private(set) var filmixPost: FilmixPost? {
    get { playback.filmixPost }
    set {
      let oldValue = playback.filmixPost
      playback.filmixPost = newValue
      noteFilmixPostChanged()
    }
  }
  /// The sources the viewer's own Lampac server lists for this title (Rezka's voices through
  /// phantom, Collaps, Kodik…), best first; empty without a server or while unknown.
  public private(set) var lampacBalancers: [LampacBalancer] {
    get { playback.lampacBalancers }
    set {
      let oldValue = playback.lampacBalancers
      playback.lampacBalancers = newValue
      syncLampacFeed()
    }
  }
  private(set) var lampacStatus: String? {
    get { playback.lampacStatus }
    set { playback.lampacStatus = newValue }
  }
  /// «Где смотреть» services Lampac found this film on, by offer id (`rutube`, `vkvideo`,
  /// `anilibria`): their cards play that video here instead of searching the site.
  public private(set) var lampacOffers: [String: LampacOffer] {
    get { playback.lampacOffers }
    set {
      let oldValue = playback.lampacOffers
      playback.lampacOffers = newValue
      noteLampacOffersChanged()
    }
  }
  /// What each Lampac source has for the film or the episode Play opens, asked when
  /// «Выберите версию» opens (`probeLampac`), by `LampacBalancer.playbackKey`.
  private(set) var lampacFacts: [String: LampacSourceFacts] {
    get { playback.lampacFacts }
    set {
      let oldValue = playback.lampacFacts
      playback.lampacFacts = newValue
      syncLampacFeed()
    }
  }
  /// The server that gave them.
  @ObservationIgnored
  private var lampacFactsServer: LampacServer?
  /// Lampac is still checking which of its sources have the title.
  private(set) var lampacSearching: Bool {
    get { playback.lampacSearching }
    set {
      let oldValue = playback.lampacSearching
      playback.lampacSearching = newValue
      syncLampacFeed()
    }
  }
  /// The series' episodes on VK Видео and Rutube, from its playlists (worker
  /// `/v1/online/episodes`, Sasha 2026-12-14). Nil until asked, for films and without a worker.
  private(set) var onlineEpisodes: OnlineEpisodes? {
    get { playback.onlineEpisodes }
    set { playback.onlineEpisodes = newValue }
  }
  /// «Выберите версию» was opened on this page: sources arriving later are asked too.
  @ObservationIgnored
  private var lampacPickerOpen = false
  @ObservationIgnored
  private var lampacProbeEpisode: (season: Int, episode: Int)?

  /// The title page's YouTube videos: `TrailerRef.forTitlePage`'s languages and order,
  /// without the removed ones (`YouTubeThumbnailProbe`). Empty until they are checked, so
  /// a rail never shows a card it is about to drop.
  public private(set) var titlePageVideos: [TrailerRef]  {
    get { playback.titlePageVideos }
    set { playback.titlePageVideos = newValue }
  }
  /// Whether «Трейлеры и видео» gets a place on the page (`TitleVideosPlace`).
  private(set) var videosPlace: TitleVideosPlace {
    get { playback.videosPlace }
    set { playback.videosPlace = newValue }
  }
  /// On: the page reads `/v2/title` and the Kinopoisk proxy without staff, and does not
  /// call TMDB. Off: the calls the page has always made. Starts from
  /// `FeatureFlags.titleCardMetadata` (Settings › Diagnostics); the Debug sheet can flip
  /// it for this page only, to compare the two on one title.
  public var usesTitleCard: Bool {
    get { hero.usesTitleCard }
    set { hero.usesTitleCard = newValue }
  }
  /// Last measured load of each path, including the episode grid. Keyed by `usesTitleCard`.
  public var metadataPathMilliseconds: [Bool: Int]  {
    get { hero.metadataPathMilliseconds }
    set { hero.metadataPathMilliseconds = newValue }
  }
  @ObservationIgnored
  private var metadataLoadGeneration = 0
  /// Bumped when this title's local pictures are dropped, so the hero reloads them.
  var localCacheEpoch: Int {
    get { hero.localCacheEpoch }
    set { hero.localCacheEpoch = newValue }
  }

  /// True once `loadExternalMetadata` finishes or is skipped. Cast photos wait on
  /// this before falling back to the pushbr CDN so URLs don't swap mid-paint.
  public var externalMetadataLoaded: Bool  {
    get { hero.externalMetadataLoaded }
    set { hero.externalMetadataLoaded = newValue }
  }
  /// What the player will offer to skip on this title (`SkipSegmentsPreview`); nil while
  /// it is being asked or when no skip-times source is on.
  var skipPreview: SkipSegmentsPreview? {
    get { playback.skipPreview }
    set { playback.skipPreview = newValue }
  }
  /// «Где смотреть» in the country Settings names, without the services the viewer unticked.
  /// Nil while asked, when it is off, or when the worker could not be reached.
  var watchOffers: [WatchOffer]? {
    get { playback.watchOffers }
    set { playback.watchOffers = newValue }
  }
  /// The kino.pub card of a page opened without kino.pub (a TMDB list, a guest), when the
  /// worker's catalogue has the title there: «Где смотреть» then offers kino.pub too, to sign
  /// in to or to open (Sasha, 2026-12-05: «че он кинопаб то не предлагает … когда он не
  /// подключен»). Nil on kino.pub's own pages, while asked and when kino.pub lacks it.
  var kinoPubCatalogID: Int? {
    get { playback.kinoPubCatalogID }
    set { playback.kinoPubCatalogID = newValue }
  }
  /// An animated title's characters with their art and voices (`/v1/characters`, else TMDB's
  /// voice cast). Empty for everything not animated, while asked, and when Settings turns
  /// Characters off.
  var characters: [TitleCharacter]  {
    get { extras.characters }
    set { extras.characters = newValue }
  }
  /// The lists the title is in (`listsContaining`): Trakt's, TMDB's, ivi's and kino.pub's own.
  /// Empty while asked and when there are none.
  var titleLists: [CatalogTitlesClient.ListEntry]  {
    get { extras.titleLists }
    set { extras.titleLists = newValue }
  }
  /// Whose lists `titleLists` are: another TMDB id from «ID» must not keep the old title's.
  @ObservationIgnored
  private var titleListsID: Int?
  /// The page of those lists, for the counter in the information block; nil without any.
  var titleListsPage: TitleLists? {
    guard let titleListsID, !titleLists.isEmpty else { return nil }
    return TitleLists(tmdbID: titleListsID, isSeries: mediaItem.isEpisodic,
                      title: mediaItem.displayTitle, lists: titleLists)
  }
  /// A concert's music (`/v1/music/concert`): each set-list song's Apple Music cover and
  /// link, the artist (a group or a person), a group's members with photos, the event.
  /// Nil for everything not a concert, while asked, and when the worker has nothing.
  var concertMusic: ConcertMusic? {
    get { extras.concertMusic }
    set { extras.concertMusic = newValue }
  }
  /// The worker answered (or could not) for `concertMusic`: until then the set list keeps a
  /// cover slot on every row, so the covers land without moving the names.
  var concertMusicSettled: Bool {
    get { extras.concertMusicSettled }
    set { extras.concertMusicSettled = newValue }
  }
  /// Trailers the characters' sources carry (MAL's PV, TheTVDB) beyond the metadata's own;
  /// `checkTitlePageVideos` adds them to «Трейлеры и видео».
  @ObservationIgnored
  private var sourceTrailers: [TrailerRef] = []
  /// The country `watchOffers` was asked for (`WhereToWatchPreferences.country` then).
  var watchCountry: String  {
    get { playback.watchCountry }
    set { playback.watchCountry = newValue }
  }
  /// The country was switched on this page: the block stays, empty or not, so the switch back
  /// is still there (otherwise a block with nothing in it is absent).
  var watchCountryChanged: Bool {
    get { playback.watchCountryChanged }
    set { playback.watchCountryChanged = newValue }
  }
  /// The worker is being asked for `requestedWatchCountry`'s services.
  private(set) var watchOffersLoading: Bool {
    get { playback.watchOffersLoading }
    set { playback.watchOffersLoading = newValue }
  }

  /// The country «Где смотреть» is asked for: Settings' own, one country remembered in one
  /// place (Sasha 2026-12-20: the popup's own pick «забывает в одном месте а в другом помнит»).
  var requestedWatchCountry: String { WhereToWatchPreferences.country }

  /// What the «Где смотреть» popup shows: the whole world's services, laid out by the chosen
  /// country (Sasha 2026-12-20), and VK Видео's and Rutube's live search. Its own observable,
  /// not `@Published` here: read only inside the popup, so its answers redraw the popup and
  /// never the page under it (Sasha 2026-12-20: the page «прыгает» under the popup).
  let whereToWatchFeed = WhereToWatchFeed()
  /// The page load the world was asked for.
  /// The page load and Kinopoisk id the popup's world list was asked with: a Kinopoisk id that
  /// comes later asks again (its own services, «Кино1ТВ», come only with it).
  @ObservationIgnored
  private var worldWatchAsked: String?
  /// The title VK Видео and Rutube were searched for, once a title.
  @ObservationIgnored
  private var onlineSearchKey: String?

  /// Season number → episode schedules from TMDB. Loaded on demand per season.
  public var seasonSchedules: [Int: [EpisodeSchedule]]  {
    get { seasons.seasonSchedules }
    set { seasons.seasonSchedules = newValue }
  }
  /// Official episodes (configured language and English) aligned onto the kino.pub
  /// blocks by `EpisodeGridMatch`. Empty until that grid has been fetched.
  public var officialEpisodes: [EpisodeSchedule]  {
    get { seasons.officialEpisodes }
    set { seasons.officialEpisodes = newValue }
  }
  /// TMDB seasons being fetched for the rail's stand-ins, so a season is asked for once.
  @ObservationIgnored
  private var requestedOfficialSeasons = Set<Int>()
  /// Season chip / play-button number per `Season.id`, once the grid has a confident
  /// season. Absent means the title's own number still stands.
  public var seasonLabels: [Int: Int]  {
    get { seasons.seasonLabels }
    set { seasons.seasonLabels = newValue }
  }
  /// A series kino.pub does not have: TMDB's seasons, with no episodes of their own, so the
  /// episode rail draws every episode as one there is nothing to play for — still, name,
  /// synopsis, air date — and Play leads to «Где смотреть» (Sasha, 2026-12-06: «а че где
  /// серии то на тмдб??»). Nil for every kino.pub title.
  private(set) var externalSeasons: [Season]? {
    get { seasons.externalSeasons }
    set { seasons.externalSeasons = newValue }
  }
  @ObservationIgnored
  private var didLoadEpisodeGrid = false
  /// The first pass at the official episode grid has answered — found, empty or failed.
  /// Until then the episode rail keeps room after its last card for the episodes the
  /// grid adds, so the opening episode stands on the page margin from the first frame.
  public private(set) var episodeGridSettled: Bool {
    get { seasons.episodeGridSettled }
    set { seasons.episodeGridSettled = newValue }
  }
  /// TMDB season numbers already merged into `officialEpisodes` (lazy grid).
  @ObservationIgnored
  private var loadedOfficialSeasonNumbers = Set<Int>()

  @ObservationIgnored
  private var actionsService: UserActionsService
  @ObservationIgnored
  private var contentStore: ContentStore
  @ObservationIgnored
  private var collectionsService: CollectionsService
  @ObservationIgnored
  private var libraryState: MediaLibraryStore
  @ObservationIgnored
  private var identity: MediaIdentity? {
    didSet {
      if identity?.filmixKey != oldValue?.filmixKey, !playsWithoutPage {
        loadFilmix()
        loadOnlineEpisodes()
      }
      // Lampac again once the Kinopoisk id comes (a TMDB page learns it late): HDVB and
      // others search by that id alone, by the name only without it, and «Home Sweet Home»
      // has many namesakes (2026-12-23).
      if identity?.lampacKey != oldValue?.lampacKey, !playsWithoutPage { loadLampac() }
      if identity != oldValue, !playsWithoutPage { loadServerTitles() }
    }
  }

  public var isBookmarked: Bool { !folderIDsContainingItem.isEmpty }

  /// The hero's logo: the worker's image route by kino.pub id, the very URL the Home
  /// banner loads, so a title opened from the banner paints it from the artwork cache
  /// on the first frame. Built at once and kept (`latchedHeroURL`), so it never swaps
  /// under the slot. The TMDB overlay's logo only when no worker is configured.
  var heroLogoURL: URL? {
    if usesTitleCard { return externalMetadata.titleLogoURL }
    let images = metadataService.images
    // A title kino.pub does not have: the route by its TMDB id, asked at once, as a kino.pub
    // title's route is (Sasha, 2026-11-30: «картинки запрашиваемые по тмдб»).
    guard images.isConfigured else { return externalMetadata.titleLogoURL }
    return latchedHeroURL("logo") {
      Self.heroArtworkURL(.logo, itemID: mediaItemId, item: hasPaintedItem ? mediaItem : nil, images: images)
    }
  }

  /// Same route and rule as ``heroLogoURL``, for the textless backdrop.
  var heroBackdropURL: URL? {
    if usesTitleCard { return externalMetadata.backdropURL }
    let images = metadataService.images
    guard images.isConfigured else { return externalMetadata.backdropURL }
    return latchedHeroURL("backdrop") {
      Self.heroArtworkURL(.backdrop, itemID: mediaItemId, item: hasPaintedItem ? mediaItem : nil, images: images)
    }
  }

  /// The hero's backdrop or logo for a title, from what its card already holds: the page
  /// asks for exactly this URL, and so does `TitlePagePrefetch` for a card on screen — one
  /// cache entry for both, so the page opens on a picture that is already there.
  /// A title kino.pub does not have: the route by its TMDB id (Sasha, 2026-11-30); else the
  /// route by kino.pub id, with the IMDb id and a concert's artist when the item names them.
  static func heroArtworkURL(_ kind: TitleImageRoute.Kind, itemID: Int, item: MediaItem?,
                             images: TitleImageRoute) -> URL? {
    let width = kind == .logo ? ArtworkPixelWidth.logo : ArtworkPixelWidth.backdrop
    if let external = ExternalTitle(itemID: itemID) {
      return CoverArtwork.editedURL(images.url(kind, tmdb: external.tmdbKey, width: width),
                                    titleID: external.itemID)
    }
    return images.url(kind, kinopubID: itemID, imdb: item?.imdb, width: width,
                      artist: item.flatMap(concertArtist(of:)))
  }

  /// The logo lookup is over: the route answers by itself (its 404 is the miss), or
  /// the TMDB overlay has finished. The title card's logo is the card's own URL.
  var heroLogoResolved: Bool {
    if usesTitleCard { return externalMetadataLoaded }
    return metadataService.images.isConfigured ? true : externalMetadataLoaded
  }

  /// Fallback caption rules from the `?lang=` query when the served stamp is not known yet.
  var heroLogoRequestKind: TitleLogoRequestKind {
    if usesTitleCard {
      return TitleLogoRequestKind(routeLanguage: externalMetadata.titleLogoLanguage)
    }
    if metadataService.images.isConfigured {
      return metadataService.images.logoRequestKind
    }
    return TitleLogoRequestKind(routeLanguage: TitleImageRoute.appLanguage)
  }

  /// What the Debug sheet prints under the path picker: how much of the page the
  /// active path actually filled.
  var metadataCompareSummary: String {
    let episodes = Set(externalMetadata.schedule.flatMap { season, rows in
      rows.map { "\(season):\($0.episodeNumber)" }
    }).count
    return "cast \(externalMetadata.cast.count) · eps \(episodes) · stills \(externalMetadata.stills.count)"
  }

  /// Flips this page between the existing metadata calls and `/v2/title`, for the
  /// Debug sheet's comparison. Not saved: the setting is the flag in Diagnostics.
  func setUsesTitleCard(_ enabled: Bool) {
    // `/v2/title` is asked by kino.pub id: a title kino.pub lacks has none.
    guard usesTitleCard != enabled, external == nil else { return }
    cancelReloadedLoads()
    usesTitleCard = enabled
    seasonSchedules = [:]
    officialEpisodes = []
    seasonLabels = [:]
    didLoadEpisodeGrid = false
    loadedOfficialSeasonNumbers = []
    externalMetadataLoaded = false
    restartVideosWait()
    guard identity != nil else { return }
    trackPageTask(.load) { [weak self] in
      guard let self else { return }
      await self.loadExternalMetadata()
      if let lastSeason = self.mediaItem.seasons?.last?.number {
        await self.ensureSeasonSchedule(lastSeason)
      }
    }
  }

  /// Second line under lettered hero type — kino.pub's `RU / EN` split, else Kinopoisk
  /// when the catalog title has no slash. Wordmarks pass this as ``partner`` into
  /// ``TitleLogoRequestKind/supplementaryUnderLogo``.
  var heroTitlePartnerLine: String? {
    if let aka = mediaItem.alsoKnownAsTitle { return aka }
    for fragment in externalMetadata.fragments where fragment.source == .kinopoisk {
      let original = fragment.entity.originalTitle?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard !original.isEmpty, original != mediaItem.localizedTitle else { continue }
      return original
    }
    return nil
  }

  /// The hero's worker URLs, built **at once** from the kino.pub id and kept for the
  /// page's life. They used to wait for an item carrying its IMDb id (or for the details
  /// call), and the page held the previous title's backdrop all that time (Sasha,
  /// 2026-11-21: «конченная идея ждать чего-то ещё»). The IMDb id is only a hint for a
  /// title the worker has never seen; every listing carries it, so the URL is the very
  /// one the card's banner built. Kept, never rebuilt: an id that arrived later must not
  /// swap the URL — and the picture — under a hero that already shows it.
  @ObservationIgnored
  private var heroURLs: [String: URL] = [:]

  /// A concert's artist, so the worker can find a concert with no IMDb id on fanart.tv.
  private static func concertArtist(of item: MediaItem) -> String? {
    guard item.type.trimmingCharacters(in: .whitespaces).lowercased() == "concert" else { return nil }
    return TitleImageRoute.concertArtist(fromTitle: item.title)
  }

  private func latchedHeroURL(_ kind: String, make: () -> URL?) -> URL? {
    if let url = heroURLs[kind] { return url }
    guard let url = make().map(withArtworkEdit) else { return nil }
    heroURLs[kind] = url
    return url
  }

  /// Bumped when the admin changed this title's pictures (Change Images, Title IDs):
  /// the hero asks for `edit=<n>`, a URL no cache has, and the worker redirects it to
  /// the file it serves now (Sasha 2026-11-29: the backdrop stayed the old one). The time
  /// of the change, not a counter: `edit=1` from an earlier launch may still sit in the
  /// edge cache with the picture before.
  @ObservationIgnored
  private var artworkEdit: Int64 = 0

  private func withArtworkEdit(_ url: URL) -> URL {
    guard artworkEdit > 0,
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    components.queryItems = (components.queryItems ?? []) + [
      URLQueryItem(name: "edit", value: String(artworkEdit)),
    ]
    return components.url ?? url
  }

  /// The people behind the author shelf — **one request each**, because `/v1/items`
  /// matches `director` against the credits as written and a comma-joined pair matches
  /// nothing (verified live). Two names, so a co-directed film asks about both without
  /// turning a shelf into a crawl.
  ///
  /// Empty where the shelf has no meaning — a concert's director is a TV credit nobody
  /// follows (`MediaPresentationProfile.showsAuthorShelf`).
  public var shelfAuthors: [MediaPerson] {
    guard mediaItem.presentation.showsAuthorShelf else { return [] }
    return MediaPerson.each(of: mediaItem.directorNames,
                            role: .director,
                            limit: Self.creditQueryLimit)
  }

  /// How the author shelf is labelled: director or creator, one or several. With two
  /// names there is no single one to print, so the header names the role instead.
  public var authorShelfTitle: String {
    let authors = shelfAuthors
    if let names = Self.russianNames(of: authors, in: .genitive, gender: creditGender(department: "Directing")) {
      return String(format: "More from %@".localized, names)
    }
    return mediaItem.presentation.authorShelfTitleKey(count: authors.count).localized
  }

  /// The shelf's people by name in a Russian case — «Кевина Брайта и Гари Хэлворсона» — or nil
  /// when the interface is not Russian or any one name cannot be declined safely, and the header
  /// keeps a wording that needs no case (docs/product/media-text.md, «Person shelves»).
  ///
  /// `gender` is asked only for a name the guess alone cannot decline («Хван Джон-мин»: a man's
  /// surname takes the case, a woman's does not) — TMDB's credit gender settles it.
  static func russianNames(of people: [MediaPerson], in grammaticalCase: RussianCase,
                           gender: (MediaPerson) -> RussianPersonName.Gender? = { _ in nil }) -> String? {
    guard !people.isEmpty, MediaLanguage.current == .ru else { return nil }
    var names: [String] = []
    for person in people {
      guard let name = RussianPersonName.inflect(person.name, to: grammaticalCase)
              ?? gender(person).flatMap({ RussianPersonName.inflect(person.name, to: grammaticalCase, gender: $0) })
      else { return nil }
      names.append(name)
    }
    return names.formatted(.list(type: .and).locale(Locale(identifier: "ru_RU")))
  }

  /// The person's gender from the title's TMDB credits, matched by name the way the cast rail
  /// matches them (`TitleMetadata.enrich`). Nil before the metadata lands or when TMDB does
  /// not say.
  private func creditGender(department: String) -> (MediaPerson) -> RussianPersonName.Gender? {
    let metadata = externalMetadata
    return { person in
      switch TitleMetadata.enrich(names: [person.name], roleDepartment: department, from: metadata).first?.gender {
      case .male: return .male
      case .female: return .female
      default: return nil
      }
    }
  }

  /// Who the cast shelf asks for — again one request per name. A film asks about its
  /// billed lead; a concert or a stand-up set asks about the two people on stage, who
  /// *are* the title. Empty for animation, where `cast` is the voice actors
  /// (`MediaPresentationProfile.showsCastShelf`).
  public var shelfCast: [MediaPerson] {
    let profile = mediaItem.presentation
    guard profile.showsCastShelf else { return [] }
    return MediaPerson.each(of: mediaItem.castMembers,
                            role: .actor,
                            limit: profile.castShelf.nameLimit)
  }

  /// Role-worded for the stage kinds ("More from These Comedians"), and the actor's own
  /// name everywhere else, which reads better when there is exactly one of them.
  ///
  /// In Russian the names are declined: «Ещё с Александром Незлобиным» under a film, «При участии
  /// Майкла Че» under a stand-up set. A name that cannot be declined safely is printed as it is
  /// after a colon («Другие роли: Мишель Уильямс»), and a stand-up set falls back to its role.
  /// A concert keeps its role: its billing is as often a band as a person.
  public var castShelfTitle: String {
    let cast = shelfCast
    guard let first = cast.first else { return "" }
    let profile = mediaItem.presentation
    if let key = profile.castShelfTitleKey(count: cast.count) {
      if profile.kind == .standup,
         let names = Self.russianNames(of: cast, in: .genitive, gender: creditGender(department: "Acting")) {
        return String(format: "Featuring %@".localized, names)
      }
      return key.localized
    }
    if MediaLanguage.current == .ru {
      if let name = Self.russianNames(of: [first], in: .instrumental, gender: creditGender(department: "Acting")) {
        return String(format: "More with %@".localized, name)
      }
      return String(format: "MediaItem_OtherRolesOf %@".localized, first.name)
    }
    return String(format: "More with %@".localized, first.name)
  }

  /// Two names per shelf: each one is its own request.
  private static let creditQueryLimit = 2

  /// Similar + person-credit shelves as one data-driven list — the same `MediaRow`
  /// shape `MediaRowsView` renders on Home, so the detail page's related rows go
  /// through the identical rendering + cross-row focus-memory mechanism instead of
  /// being three independently-wired shelves (see `MediaItemRelatedRowsSection`).
  /// A row is only included once its query has actually returned something; the
  /// still-loading state is `pendingRelatedShelfTitles` below, kept separate because
  /// `MediaRow` has no notion of "loading."
  public var relatedRows: [MediaRow] {
    var rows: [MediaRow] = []
    if !similarItems.isEmpty {
      rows.append(MediaRow(id: "similar", title: "Similar".localized, cards: similarItems.map(MediaCard.init)))
    }
    // `destination` on the person rows is what makes their header navigate to that
    // person's page — the shelves' one route to it besides a cast circle. A shelf
    // standing for several directors has no one page to open, so it gets no header
    // link rather than an arbitrary one.
    let authors = shelfAuthors
    if let first = authors.first, !moreFromDirector.isEmpty {
      rows.append(MediaRow(id: "director-\(first.id)",
                           title: authorShelfTitle,
                           cards: moreFromDirector.map(MediaCard.init),
                           destination: authors.count == 1 ? linkProvider.person(for: first) : nil))
    }
    let cast = shelfCast
    if let first = cast.first, !moreWithActor.isEmpty {
      rows.append(MediaRow(id: "actor-\(first.id)",
                           title: castShelfTitle,
                           cards: moreWithActor.map(MediaCard.init),
                           destination: cast.count == 1 ? linkProvider.person(for: first) : nil))
    }
    // Editorial, and the only shelf on the page somebody actually assembled by hand —
    // so it follows the queries rather than opening over them.
    for shelf in collectionShelves where !shelf.items.isEmpty {
      rows.append(MediaRow(id: "collection-\(shelf.collection.id)",
                           title: shelf.collection.title,
                           cards: shelf.items.map(MediaCard.init),
                           destination: linkProvider.collection(shelf.collection)))
    }
    if !moreInGenre.isEmpty, let title = moreInGenreTitle {
      let id = moreInGenreGenreIDs.map(String.init).joined(separator: "-")
      rows.append(MediaRow(id: "genre-\(id)", title: title, cards: moreInGenre.map(MediaCard.init)))
    }
    return rows
  }

  /// Кинопаб's status page (through our worker) reports its API down right now.
  static var kinopubIsDown: Bool { KinopubStatusMonitor.shared.current?.apiOutage != nil }

  /// Titles for person shelves still in flight — rendered as skeleton rails
  /// alongside `relatedRows` until their query resolves one way or the other.
  public var pendingRelatedShelfTitles: [String] {
    // While Кинопаб is down a shelf only appears once it has cards: a row of empty
    // posters for a query that will most likely fail promises what is not coming
    // (Sasha, 2026-12-13).
    guard !Self.kinopubIsDown else { return [] }
    var titles: [String] = []
    if !shelfAuthors.isEmpty, moreFromDirector.isEmpty, !moreFromDirectorLoaded {
      titles.append(authorShelfTitle)
    }
    if !shelfCast.isEmpty, moreWithActor.isEmpty, !moreWithActorLoaded {
      titles.append(castShelfTitle)
    }
    return titles
  }

  /// A person's shelf as a group of the tvOS page's *Similar* section: the words over it, and
  /// whether its query is still in flight — the group holds its place as skeleton posters,
  /// so the row does not jump when it lands.
  public struct RelatedPeopleGroup: Equatable {
    public var title: String
    public var isPending: Bool
  }

  /// "От этого режиссёра" — the role the author shelf asked for, with no name in it. Nil where
  /// the title has no author shelf.
  public var authorGroup: RelatedPeopleGroup? {
    let authors = shelfAuthors
    guard !authors.isEmpty else { return nil }
    return RelatedPeopleGroup(title: mediaItem.presentation.similarAuthorTitleKey(count: authors.count).localized,
                              isPending: moreFromDirector.isEmpty && !moreFromDirectorLoaded && !Self.kinopubIsDown)
  }

  /// "Эти же актёры". A concert or a stand-up set keeps its role-worded shelf title
  /// ("Ещё от комика"): its people are not actors in a cast.
  public var castGroup: RelatedPeopleGroup? {
    let cast = shelfCast
    guard !cast.isEmpty else { return nil }
    let title = mediaItem.presentation.castShelfTitleKey(count: cast.count) != nil
      ? castShelfTitle
      : "MediaItem_SimilarCast".localized
    return RelatedPeopleGroup(title: title, isPending: moreWithActor.isEmpty && !moreWithActorLoaded && !Self.kinopubIsDown)
  }

  /// A related row's card back to its source item — `MediaCard` alone doesn't carry
  /// the full `MediaItem` payload `NavigationLinkProvider.link(for:)` needs.
  public func relatedItem(forCardID id: Int) -> MediaItem? {
    similarItems.first(where: { $0.id == id })
      ?? moreFromDirector.first(where: { $0.id == id })
      ?? moreWithActor.first(where: { $0.id == id })
      ?? moreInGenre.first(where: { $0.id == id })
      ?? collectionShelves.lazy.compactMap { $0.items.first(where: { $0.id == id }) }.first
  }

  /// - Parameter knownItem: the listing's copy of the item, where the caller has one.
  ///   The page draws its hero from it at once and fills in what only the details call
  ///   knows (seasons, the episode on Play) in place (`MediaItemView.paintsPage`).
  init(mediaItemId: Int,
       knownItem: MediaItem? = nil,
       itemsService: VideoContentService,
       downloadManager: DownloadManager<DownloadMeta>,
       linkProvider: NavigationLinkProvider,
       errorHandler: ErrorHandler,
       actionsService: UserActionsService = AppContext.shared.actionsService,
       metadataService: MetadataService = AppContext.shared.metadataService,
       contentStore: ContentStore = AppContext.shared.contentStore,
       collectionsService: CollectionsService = AppContext.shared.collectionsService,
       libraryState: MediaLibraryStore = AppContext.shared.libraryState) {
    self.itemsService = itemsService
    self.mediaItemId = mediaItemId
    self.linkProvider = linkProvider
    self.errorHandler = errorHandler
    self.downloadManager = downloadManager
    self.actionsService = actionsService
    self.metadataService = metadataService
    self.contentStore = contentStore
    self.collectionsService = collectionsService
    self.libraryState = libraryState
    // Only the card can tell us this is episodic before the details call answers, and
    // only for episodic items is `nolinks=1` worth it (a film's link block is small, and
    // its `Video` is a struct we would have to write back through the item).
    self.excludeLinksOnFetch = FeatureFlags.seriesDetailsWithoutLinks && (knownItem?.isEpisodicType ?? false)
    let external = ExternalTitle(itemID: mediaItemId)
    self.external = external
    self.usesTitleCard = FeatureFlags.titleCardMetadata && external == nil
    switch libraryState.userVote(itemId: mediaItemId) {
    case true: myVote = .up
    case false: myVote = .down
    case nil: break
    }
    if var knownItem {
      if external == nil { AppContext.shared.localProgressStore.layFinishedEpisodes(over: &knownItem) }
      self.mediaItem = knownItem
      // A series' thin card never replaces its full copy of this session: `seedFromKeptCopy`
      // paints the seasons from it.
      if external == nil {
        let store = AppContext.shared.localProgressStore
        let keptSeasons = store.snapshot(for: knownItem.id)?.seasons?.count ?? 0
        if keptSeasons <= (knownItem.seasons?.count ?? 0) { store.cacheItem(knownItem) }
      }
      // Follow is a series' alone; a film has bookmarks (user's call, 2026-10-03).
      let reported = ViewerState(reportedBy: knownItem)
      if let serverFollowing = reported.isFollowing {
        libraryState.seedWatchlistIfAbsent(itemId: knownItem.id, value: serverFollowing)
      }
      isInWatchlist = viewerState(of: knownItem).isFollowing ?? false
      isWatched = viewerState(of: knownItem).isWatched
    } else if let external {
      // Opened by its id alone (Top Shelf, a link, Spotlight): no names, no year until TMDB
      // answers. `MediaItem.mock()` stood here — «Стражи Галактики. Часть 3», 2023 — and the
      // page showed it and asked every source by it: «Дюна: Часть третья» got Guardians' year
      // and Must score (2026-12-16).
      self.mediaItem = external.item(title: "", originalTitle: nil, year: nil, posterURL: nil)
    }
    if let external {
      isWatched = AppContext.shared.localProgressStore
        .savedWatch(forId: external.itemID, season: nil, episode: nil)?.isFinished == true
      isInWatchlist = external.isSeries && LocalFollowStore.shared.contains(external.itemID)
    }
    showKnownBookmarks()
    // Out or not before the first frame: set later in `load()`, the hero drew «Где смотреть»
    // for a beat and its glyph lagged into «Открыть на TMDB» (Sasha, 2026-12-05).
    if let external {
      seedRelease(external)
      // The card's TMDB score, until TMDB's own answer replaces the whole metadata.
      if let hint = ExternalTitle.tmdbScoreHints[external.itemID] {
        externalMetadata.tmdbId = external.tmdbID
        externalMetadata.tmdbRating = hint.rating
        externalMetadata.tmdbVotes = hint.votes
      }
    }
#if DEBUG
    // `-PIRATICDetailFixture`: TMDB stand-in on the first frame, so Follow can
    // be `defaultFocus` when it leads. The async metadata Task used to land
    // after Play already had focus, and the 2026-12-01 reclaim loops are gone.
    _ = applyLaunchedDetailFixtureMetadata()
#endif
    // Download chrome lives on `libraryState`; republish so the hero circle tracks
    // progress / downloaded without a second observer in the view.
    // Only changes that may concern this title: another title's download ticking used
    // to redraw this page several times a second.
    // `kinopubIsDown` is read from the monitor, which SwiftUI does not watch: a new answer
    // redraws the page, so shelf skeletons leave the moment an outage is reported.
    NotificationCenter.default.publisher(for: KinopubStatusMonitor.didChangeNotification)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.libraryRevision += 1 }
      .store(in: &libraryCancellables)
    let pageItemID = mediaItemId
    libraryState.changes
      .filter { $0 == nil || $0 == pageItemID }
      .sink { [weak self] _ in self?.libraryRevision += 1 }
      .store(in: &libraryCancellables)
    // The player closing is a return to this page even when the page never left the
    // screen: the macOS player is its own window, and Picture in Picture ends long after
    // the route popped. Neither runs `onAppear`, so the hero kept «2 сер» and the rail its
    // old «Ещё 37м» (Sasha, 2026-11-22). One repaint when the session goes idle — no
    // progress subscription, so a hidden page is not redrawn on every player tick.
    // `stop` writes the final position before the session's `manager` turns nil.
    PlaybackSession.shared.$manager
      .map { $0 == nil }
      .removeDuplicates()
      .dropFirst()
      .filter { $0 }
      .sink { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.repaintFromLocalProgress()
          // The copy's progress lives on its own card; ask it again after a play.
          if !self.mediaItem.otherCopies.isEmpty {
            self.trackPageTask(.load) { await $0.loadOtherCopies() }
          }
        }
      }
      .store(in: &libraryCancellables)
    didFinishInit = true
  }

  /// True when this page fetched its item with `nolinks=1` — episode links then arrive
  /// per episode, through `MediaLinksResolver`.
  @ObservationIgnored
  private let excludeLinksOnFetch: Bool

  /// Set when this page is a title kino.pub does not have, opened by its TMDB id: no
  /// kino.pub call, no library, no player; Play is «Где смотреть».
  @ObservationIgnored
  let external: ExternalTitle?

  var isExternal: Bool { external != nil }

  /// The page may still get its details, kino.pub's or TMDB's.
  var awaitsDetails: Bool { !loadFailed && !(itemLoaded && externalMetadataLoaded) }

  /// A title kino.pub does not have that is not out yet (TMDB's status and dates; until
  /// TMDB answers, a year ahead of this one): no ratings to look for, no «Где смотреть» —
  /// its Play opens TMDB instead (Sasha, 2026-11-30).
  private(set) var isUnreleased: Bool {
    get { hero.isUnreleased }
    set { hero.isUnreleased = newValue }
  }

  /// Its release day, as the opener or TMDB named it: the hero's date for one not out yet.
  private(set) var releaseDay: Date? {
    get { hero.releaseDay }
    set { hero.releaseDay = newValue }
  }

  /// In place of the year in the hero's facts, for a title not out yet: its day, its year,
  /// or «Скоро».
  var upcomingReleaseText: String? {
    guard isExternal, isUnreleased else { return nil }
    return ExternalTitle.upcomingLabel(day: releaseDay, year: mediaItem.year)
  }

  /// Try Again: the failure stays where it is, with a spinner under the button, until
  /// the details answer — not swapped for a loader and back.
  func retry() {
    guard !isRetrying else { return }
    isRetrying = true
    fetchData(keepingFailure: true)
  }

  func fetchData(keepingFailure: Bool = false) {
    cancelReloadedLoads()
    // What the last visit left on the page stays while it is asked again.
    let reopened = reopenedFromMemory
    reopenedFromMemory = false
    let shelvesKept = shelvesFromMemory
    shelvesFromMemory = false
    if !keepingFailure {
      loadFailed = false
      loadError = nil
    }
#if DEBUG
    let keepFixtureMetadata = applyLaunchedDetailFixtureMetadata()
#else
    let keepFixtureMetadata = false
#endif
    if !keepFixtureMetadata, !reopened {
      externalMetadataLoaded = false
    }
    restartVideosWait()
    if keepFixtureMetadata { endVideosAsk() }
    if !shelvesKept {
      moreFromDirector = []
      moreWithActor = []
      moreFromDirectorLoaded = false
      moreWithActorLoaded = false
      collectionShelves = []
      moreInGenre = []
      moreInGenreTitle = nil
      moreInGenreGenreIDs = []
      similarLoaded = false
      collectionsLoaded = false
    }
    if let external {
      applyBookmarkState()
      followBookmarkFolders()
      loadExternalTitle(external)
      return
    }
    // Draw the library controls from what is already on disk, then correct them from
    // the payload below. The old version raced the details call from its own Task and
    // read `mediaItem.bookmarks` before it had arrived.
    showKnownBookmarks()
    followBookmarkFolders()
    seedFromKeptCopy()
    startMetadataAheadOfKinopub()
    trackPageTask(.load) { model in
      await model.loadKinopubDetails(shelvesKept: shelvesKept)
    }
    guard !shelvesKept else { return }
    trackPageTask(.load) { model in
      await model.loadSimilar()
      // Whichever query answers last is the one that fires the floor — every one of
      // them has to have answered before "nothing to recommend" is true.
      await model.ensureSomethingRelated()
    }
  }

  /// Кинопаб details for this page. Lives on the model so the unstructured
  /// load task can call it without capturing `self` in an escaping closure.
  private func loadKinopubDetails(shelvesKept: Bool) async {
    do {
      let requestedAt = Date()
      guard isKinopubSignedIn() else { throw KinopubSignedOut() }
      var details = try await itemsService.fetchDetails(for: "\(mediaItemId)",
                                                        excludeLinks: excludeLinksOnFetch).item
      details.stampSeasons()
      // The other card's copy stays on screen until its own refresh below answers —
      // dropping it here blinked the version picker away on every return from the player.
      details.otherCopies = mediaItem.id == details.id ? mediaItem.otherCopies : []
      // The details land in one update with no animation: the hero's own morphs (caption,
      // facts line, button-row membership) are for changes on a page already settled. Run
      // as the card's hero turned into the title's, they drew the old and the new facts
      // lines and both button rows over each other for a quarter second (2026-11-30).
      // Finishes from the last day that kino.pub may not have yet (another device's,
      // through iCloud): the copy painted first had them, and the hero went back to the
      // episode just finished over a rail standing on the next one.
      AppContext.shared.localProgressStore.layFinishedEpisodes(
        over: &details, since: requestedAt.addingTimeInterval(-24 * 3600))
      withTransaction(\.disablesAnimations, true) {
        mediaItem = details
        payloadRequestedAt = requestedAt
        AppContext.shared.localProgressStore.cacheItem(mediaItem)
        contentStore.refreshRecord(with: mediaItem)
        isWatched = viewerState(of: mediaItem).isWatched
        applyBookmarkState()
        // Without this the hero's follow control opened as "not following" on every
        // visit, whatever the account actually had, and the first tap unfollowed.
        // Follow is a series' alone; a film has bookmarks (user's call, 2026-10-03).
        // The details are the server's word: they correct a mark seeded from a card or
        // left from another device, and lose only to a toggle made since they were asked.
        let reported = ViewerState(reportedBy: mediaItem)
        if let serverFollowing = reported.isFollowing {
          libraryState.reconcileWatchlist([mediaItem.id: serverFollowing], requestedAt: requestedAt)
        }
        isInWatchlist = viewerState(of: mediaItem).isFollowing ?? false
        if reported.isFollowing != nil {
          FollowedSeriesStore.shared.observe(MediaCard(mediaItem), isFollowed: isInWatchlist)
        }
        seedVoteCounts()
        var reportedWatched: [MediaRef: Bool] = [
          mediaItem.titleRef: mediaItem.playbackAction == .playAgain
        ]
        for season in mediaItem.seasons ?? [] {
          for episode in season.episodes {
            reportedWatched[.episode(mediaItem.id, season: season.number,
                                     number: episode.number)] = episode.watched > 0
          }
        }
        libraryState.reconcileWatched(reportedWatched)
        // What the payload actually carried, so a "nothing plays" report can be told
        // apart from a link-resolution one without guessing.
        Logger.app.info(
          "details id=\(self.mediaItemId) nolinks=\(self.excludeLinksOnFetch) type=\(self.mediaItem.type) seasons=\(self.mediaItem.seasons?.count ?? 0) firstEpisodeFiles=\(self.mediaItem.seasons?.first?.episodes.first?.files.count ?? -1) videoFiles=\(self.mediaItem.videos?.first?.files.count ?? -1) trailer=\(self.mediaItem.trailerURL?.host ?? "none")"
        )
        itemLoaded = true
        kinopubDetailsMissing = false
        loadFailed = false
        loadError = nil
        isRetrying = false
        repaintFromLocalProgress()
        // Kept episodes laid over a card that had no seasons yet.
        if !officialEpisodes.isEmpty, seasonLabels.isEmpty { applyEpisodeGridLabels(officialEpisodes) }
        identity = identityAfterDetails(MediaIdentity(mediaItem: mediaItem))
      }
      // People shelves need credit names from the details payload — kick them
      // off as soon as we have them, in parallel with TMDB enrichment. The
      // collections only need the id, but they run here too so the genre floor
      // below them sees whether they found anything.
      if !shelvesKept {
        trackPageTask(.load) { model in
          await model.loadCollectionShelves()
          await model.ensureSomethingRelated()
        }
        trackPageTask(.load) { model in await model.loadPeopleShelves() }
      }
      trackPageTask(.load) { model in await model.loadOtherCopies() }
      await loadExternalMetadataAfterKinopub()
      // Settled once the external metadata has answered too, and only after the update
      // that drew it: the original title, «в эфире» and the logo come from it, and it
      // landing under the hero's morphs was the doubled caption / facts line / button
      // row (`detailsSettled`).
      if !heroPhase.detailsSettled {
        trackPageTask { [heroPhase] in heroPhase.detailsSettled = true }
      }
      // The "what's next" data lives on the latest season, not the first one —
      // and a long-running show should not fan out schedule fetches for every
      // published season (the rest load lazily when their tab is selected).
      if let lastSeason = mediaItem.seasons?.last?.number {
        await ensureSeasonSchedule(lastSeason)
      }
      episodeGridSettled = true
    } catch {
      // Dropped by a newer load or with the page: its failure is nobody's answer.
      guard !Task.isCancelled else { return }
      Logger.app.error("Failed to load item \(self.mediaItemId): \(error)")
      if await continueWithoutKinopub(after: error) { return }
      loadError = error
      // The card's hero stays; the view puts the failure under it, not over it.
      loadFailed = true
      isRetrying = false
      endVideosAsk()
      externalMetadataLoaded = true
      episodeGridSettled = true
      moreFromDirectorLoaded = true
      moreWithActorLoaded = true
      collectionsLoaded = true
    }
  }

  /// **Кинопаб is one source of the page, not the page** (Sasha, 2026-12-13: «у меня Lampac,
  /// TMDB и Filmix — меня должно волновать, что Кинопаб не ответил?»). When its details call
  /// fails on a page already drawn from the card (or this session's copy of the title), the
  /// failure is a toast, and everything that does not need Кинопаб loads as usual: TMDB and
  /// the worker (trailers, reviews, ratings, cast, pictures), Lampac, Filmix. The details are
  /// asked again quietly a little later. A dead session still gets the full Sign In state,
  /// and so does a page with nothing to draw.
  ///
  /// True when the page went on without Кинопаб.
  ///
  /// Signed out of Кинопаб (`KinopubSignedOut`, or its 401 after a sign-out mid-visit) it is
  /// the same page without the toast and without asking again: there is no session to fix.
  private func continueWithoutKinopub(after error: Error) async -> Bool {
    let signedOut = error is KinopubSignedOut || !isKinopubSignedIn()
    // A dead session (401) is not a reason to cover the page either: what our sources have
    // is drawn, the session's state is a toast (Sasha, 2026-12-16, Apple TV «Session
    // Expired» over «Человек-паук» opened again from the actor's filmography).
    let deadSession = (error as? APIClientError)?.isFatalAuthError == true
    if let apiError = error as? APIClientError, apiError.isCancellation {
      return false
    }
    // This session's last full copy of the title beats the thin card: seasons, credits,
    // languages (`LocalWatchProgressStore.cacheItem`).
    if let copy = AppContext.shared.localProgressStore.snapshot(for: mediaItemId), copy.id == mediaItemId,
       !hasPaintedItem || (copy.seasons?.count ?? 0) >= (mediaItem.seasons?.count ?? 0) {
      withTransaction(\.disablesAnimations, true) { mediaItem = copy }
    }
    // Opened by id with nothing better (a Continue Watching card, a history row): the card
    // a row already holds names the title, its poster, picture and Kinopoisk id — enough
    // for our worker to find the logo, the cover and the rest by the Кинопаб id
    // (Sasha, 2026-12-13: «не обмениваться данными между методами — грех»).
    if !hasPaintedItem, let standIn = cardStandIn() {
      withTransaction(\.disablesAnimations, true) { mediaItem = standIn }
    }
    // No card either: the worker names the title by its Кинопаб id (name, year, ids, scores).
    if !hasPaintedItem, let standIn = await workerStandIn() {
      withTransaction(\.disablesAnimations, true) { mediaItem = standIn }
    }
    guard hasPaintedItem else { return false }
    if !signedOut { errorHandler.setError(error) }
    loadError = nil
    loadFailed = false
    isRetrying = false
    kinopubDetailsMissing = true
    // Кинопаб's own shelves (credits, collections) wait for its next answer; «Похожие» asks
    // on its own.
    moreFromDirectorLoaded = true
    moreWithActorLoaded = true
    collectionsLoaded = true
    if identity == nil { identity = MediaIdentity(mediaItem: mediaItem) }
    if !signedOut, !deadSession { scheduleQuietDetailsRetry() }
    await loadExternalMetadataAfterKinopub()
    if !heroPhase.detailsSettled {
      trackPageTask { [heroPhase] in heroPhase.detailsSettled = true }
    }
    if let lastSeason = mediaItem.seasons?.last?.number {
      await ensureSeasonSchedule(lastSeason)
    }
    episodeGridSettled = true
    return true
  }

  /// The metadata pass started from the card before Кинопаб answered, and the ids it asked
  /// with (`metadataAskKey`).
  @ObservationIgnored
  private var metadataAheadOfKinopub: (key: String, task: Task<Void, Never>)?

  /// What decides the answer of the metadata pass: the ids it looks the title up by.
  private static func metadataAskKey(_ identity: MediaIdentity) -> String {
    "\(identity.imdb ?? "-")|\(identity.kinopoisk.map(String.init) ?? "-")|\(identity.isSeries)"
  }

  /// **Our sources never wait for Кинопаб** (Sasha, 2026-12-14: «сначала ждём их, а потом
  /// запрашиваем своё»). The card the page opened from already names the title by its
  /// Кинопаб, IMDb and Kinopoisk ids, and our worker knows the rest by the Кинопаб id
  /// (`linkedIdentity`), so TMDB, the worker's ratings, cast, trailers and pictures are
  /// asked at once, side by side with `/v1/items`. Before this the pass started only after
  /// the details answered — or, on a 502, after every Кинопаб host had failed in turn
  /// (10 s each), so the page stood on IMDb alone, with initials for the cast.
  /// A film's skip times go from the card; a series' episode grid and skip times from the
  /// title's kept full copy (`seedFromKeptCopy`), or without one TMDB's latest season. Only
  /// which episode Play opens on a never-kept series, and a concert's music, wait for
  /// Кинопаб (`loadExternalMetadataAfterKinopub`).
  private func startMetadataAheadOfKinopub() {
    metadataAheadOfKinopub = nil
    guard hasPaintedItem, !itemLoaded else { return }
    let known = MediaIdentity(mediaItem: mediaItem)
    if identity == nil { identity = known }
    let task = trackPageTask(.load) { [weak self] in
      guard let self else { return }
      await self.loadExternalMetadata(aheadOfKinopub: true)
      // Ours is in and Кинопаб is not: give it a moment, then draw the page on ours.
      guard !self.itemLoaded, !self.kinopubDetailsMissing else { return }
      try? await Task.sleep(for: .seconds(1.5))
      if !self.itemLoaded, !self.kinopubDetailsMissing { self.kinopubLate = true }
    }
    metadataAheadOfKinopub = (Self.metadataAskKey(known), task)
  }

  /// This title's last full copy, when the page opened on a thinner card: this session's
  /// (`LocalWatchProgressStore`) or the Continue Watching payload kept on disk (≤ 6 h). It
  /// carries seasons, episodes and runtimes, so the episode grid and the skip times are
  /// asked from it at once; Кинопаб's answer replaces it in one update (Sasha, 2026-12-14:
  /// «тем более учитывая что мы кешировали это всё»).
  private func seedFromKeptCopy() {
    guard !itemLoaded, !kinopubDetailsMissing else { return }
    let kept = AppContext.shared.localProgressStore.snapshot(for: mediaItemId)
      ?? ContinueWatchingDetailCache.shared.anyItem(id: mediaItemId)
    guard let kept, kept.id == mediaItemId else { return }
    if hasPaintedItem, mediaItem.isEpisodic,
       (kept.seasons?.count ?? 0) <= (mediaItem.seasons?.count ?? 0) { return }
    var copy = kept
    copy.otherCopies = mediaItem.id == kept.id ? mediaItem.otherCopies : []
    AppContext.shared.localProgressStore.layFinishedEpisodes(over: &copy)
    withTransaction(\.disablesAnimations, true) {
      mediaItem = copy
      seededFromKeptCopy = true
    }
  }

  /// Before Кинопаб answers, what of its shape we already know: a film is whole from its
  /// card (runtime, ids); a series needs its seasons from a kept copy.
  private var knowsKinopubShape: Bool {
    !mediaItem.isEpisodic || !(mediaItem.seasons?.isEmpty ?? true)
  }

  /// The identity the details carry, keeping the TMDB id the early pass linked when both
  /// name the title by the same ids.
  private func identityAfterDetails(_ fresh: MediaIdentity) -> MediaIdentity {
    guard let ahead = metadataAheadOfKinopub, ahead.key == Self.metadataAskKey(fresh),
          let current = identity, current.kinopubId == fresh.kinopubId else { return fresh }
    return fresh.withLinked(imdb: current.imdb, tmdb: current.linkedTMDB)
  }

  /// The metadata once Кинопаб has answered (or failed): the pass already out from the card
  /// when it asked with the same ids, then only the steps that need the details; a new
  /// pass when the details named the title differently.
  private func loadExternalMetadataAfterKinopub() async {
    guard let ahead = metadataAheadOfKinopub,
          ahead.key == Self.metadataAskKey(MediaIdentity(mediaItem: mediaItem)) else {
      metadataAheadOfKinopub = nil
      await loadExternalMetadata()
      return
    }
    updateVideosPlace()
    await ahead.task.value
    metadataAheadOfKinopub = nil
    let generation = metadataLoadGeneration
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled else { return }
    trackPageTask { [weak self] in await self?.loadConcertMusic(generation: generation) }
    let prefer = mediaItem.primaryEpisode?.season.number ?? mediaItem.seasons?.first?.number
    if let prefer {
      await ensureSeasonSchedule(prefer)
    }
    guard external == nil, generation == metadataLoadGeneration else { return }
    await loadSkipPreview(generation: generation)
  }

  /// The worker's copy of a Кинопаб card (`/v1/title?any=kinopub:`): enough for the hero and
  /// for our sources to find the rest by its ids, when Кинопаб can't be asked.
  private func workerStandIn() async -> MediaItem? {
    guard mediaItemId > 0, let lookup = metadataService.catalogTitles,
          let title = await lookup.byKinopub(mediaItemId) else { return nil }
    let names = [title.title?.ru, title.title?.original].compactMap { $0 }
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    guard let name = names.first else { return nil }
    let original = title.title?.original?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let full = original.isEmpty || original == name ? name : "\(name) / \(original)"
    let poster = metadataService.images.url(.poster, kinopubID: mediaItemId, imdb: nil, width: 500)?
      .absoluteString ?? ""
    let isSeries = title.kind == "show"
    return MediaItem(
      id: mediaItemId, type: title.type ?? (isSeries ? "serial" : "movie"), subtype: "", title: full,
      year: title.year ?? 0, cast: "", director: "", genres: [], countries: [], voice: nil,
      duration: Duration(average: 0, total: 0), langs: 0, quality: 0, plot: "",
      imdb: title.ids["imdb"].flatMap { Int($0.dropFirst(2)) },
      imdbRating: title.ratings["imdb"]?.value, imdbVotes: title.ratings["imdb"]?.votes,
      kinopoisk: title.ids["kinopoisk"].flatMap(Int.init),
      kinopoiskRating: title.ratings["kinopoisk"]?.value, kinopoiskVotes: title.ratings["kinopoisk"]?.votes,
      rating: 0, ratingVotes: 0, ratingPercentage: 0, views: 0, comments: 0,
      posters: Posters(small: poster, medium: poster, big: poster),
      trailer: nil, finished: false, advert: false, poorQuality: false,
      createdAt: 0, updatedAt: 0, inWatchlist: nil, subscribed: nil, ac3: nil,
      bookmarks: nil, seasons: nil, videos: nil)
  }

  /// The title as a card some row already shows it (`ContentStore`): Continue Watching,
  /// history, a shelf. Nil when no row has it.
  private func cardStandIn() -> MediaItem? {
    guard let card = contentStore.allCards.first(where: { $0.itemID == mediaItemId && !$0.opensCollection })
    else { return nil }
    let poster = card.posterURL
    let seconds = TimeInterval(card.durationSeconds ?? 0)
    return MediaItem(
      id: mediaItemId, type: card.isSeries ? "serial" : "movie", subtype: "", title: card.title,
      year: card.year ?? 0, cast: "", director: "", genres: [], countries: [], voice: nil,
      duration: Duration(average: card.isSeries ? 0 : seconds, total: card.isSeries ? 0 : seconds),
      langs: 0, quality: 0, plot: card.overview ?? "",
      imdb: nil, imdbRating: card.imdbRating, imdbVotes: nil,
      kinopoisk: card.kinopoiskID, kinopoiskRating: card.kinopoiskRating, kinopoiskVotes: nil,
      rating: 0, ratingVotes: 0, ratingPercentage: 0, views: 0, comments: 0,
      posters: Posters(small: poster, medium: poster, big: poster, wide: card.backdropURL),
      trailer: nil, finished: false, advert: false, poorQuality: false,
      createdAt: 0, updatedAt: 0, inWatchlist: nil, subscribed: nil, ac3: nil,
      bookmarks: nil, seasons: nil, videos: nil)
  }

  /// The details were not had from Кинопаб this visit; the page runs on the card and the
  /// other sources until a quiet retry answers.
  private(set) var kinopubDetailsMissing: Bool {
    get { hero.kinopubDetailsMissing }
    set { hero.kinopubDetailsMissing = newValue }
  }

  /// Someone is signed in to Кинопаб (set by the route from `AuthState`). Without that its
  /// details are not asked at all: the answer is a 401 that drew «Сессия истекла» over a
  /// page our own sources fill, for a person who never signed in (Sasha, 2026-12-16:
  /// «кринж перекрывать такой ошибкой то что мы и так можем показать»).
  @ObservationIgnored
  var isKinopubSignedIn: @MainActor () -> Bool = { true }

  /// Thrown in place of the details call while nobody is signed in to Кинопаб.
  private struct KinopubSignedOut: Error {}

  /// The page below the hero may draw: Кинопаб's details are in, the page went on without
  /// them (`continueWithoutKinopub`), or our own data is: the title's kept full copy, or the
  /// metadata pass that answered while Кинопаб is still out (`kinopubLate`).
  var pageContentReady: Bool { itemLoaded || kinopubDetailsMissing || seededFromKeptCopy || kinopubLate }

  /// The episodes are still to come: the rail keeps its placeholder, not a jump.
  var kinopubEpisodesPending: Bool {
    // A series kino.pub does not have gets its seasons with TMDB's answer.
    if isExternal { return externalSeasons == nil && !externalMetadataLoaded }
    return !itemLoaded && !kinopubDetailsMissing && (mediaItem.seasons?.isEmpty ?? true)
  }

  /// Painted from this title's kept full copy (this session's, or Continue Watching's on
  /// disk) before Кинопаб answered.
  private(set) var seededFromKeptCopy: Bool {
    get { hero.seededFromKeptCopy }
    set { hero.seededFromKeptCopy = newValue }
  }
  /// Our metadata answered and Кинопаб had not, a moment later: the page draws on ours.
  private(set) var kinopubLate: Bool {
    get { hero.kinopubLate }
    set { hero.kinopubLate = newValue }
  }
  @ObservationIgnored
  private var quietRetryAttempt = 0

  /// Asks Кинопаб again at 20 s, 1 min, then every 3 min while the page is open, without
  /// touching what is on screen until it answers.
  private func scheduleQuietDetailsRetry() {
    let delays: [Double] = [20, 60, 180]
    let delay = delays[min(quietRetryAttempt, delays.count - 1)]
    quietRetryAttempt += 1
    trackPageTask(.load) { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard let self, !Task.isCancelled, self.kinopubDetailsMissing else { return }
      await self.quietDetailsRetry()
    }
  }

  private func quietDetailsRetry() async {
    do {
      _ = try await itemsService.fetchDetails(for: "\(mediaItemId)", excludeLinks: excludeLinksOnFetch)
    } catch {
      guard !Task.isCancelled else { return }
      Logger.app.info("details id=\(self.mediaItemId) still not answered by Кинопаб: \(error)")
      scheduleQuietDetailsRetry()
      return
    }
    // It answers again: the normal load takes over (the details are cached by now).
    kinopubDetailsMissing = false
    quietRetryAttempt = 0
    fetchData()
  }

  /// The film's other kino.pub card — its 3D copy, or the flat one of a 3D film — attached
  /// as versions (docs/engineering/film-copies.md). Which cards: the worker's title
  /// (`/v1/title?any=kinopub:`) plus any pair a list folded this session; each is fetched
  /// from kino.pub for its own videos and watch state, and kept only if it really is a copy.
  private func loadOtherCopies() async {
    let own = mediaItem
    guard !own.isEpisodicType, !own.isSeries else { return }
    var ids = FilmCopies.shared.copies(of: own.id)
    if let lookup = metadataService.catalogTitles, let title = await lookup.byKinopub(own.id) {
      ids.formUnion(title.kinopubIDs)
    }
    ids.remove(own.id)
    guard !ids.isEmpty else { return }
    let cards = await withTaskGroup(of: MediaItem?.self) { group in
      for id in ids.sorted().prefix(3) {
        group.addTask { [itemsService] in
          try? await itemsService.fetchDetails(for: "\(id)", excludeLinks: false).item
        }
      }
      var found: [MediaItem] = []
      for await card in group { if let card { found.append(card) } }
      return found
    }
    guard !Task.isCancelled, mediaItem.id == own.id else { return }
    let copies = mediaItem.attachingCopies(cards).otherCopies
    guard copies != mediaItem.otherCopies else { return }
    Logger.app.info("details id=\(own.id) copies=\(copies.map(\.mediaId))")
    mediaItem.otherCopies = copies
  }

  /// A title kino.pub does not have: the stand-in item is the page until TMDB answers, then
  /// carries TMDB's overview and IMDb id. kino.pub's shelves have nothing to ask by.
  private func loadExternalTitle(_ external: ExternalTitle) {
    itemLoaded = true
    loadFailed = false
    loadError = nil
    isRetrying = false
    moreFromDirectorLoaded = true
    moreWithActorLoaded = true
    collectionsLoaded = true
    similarLoaded = true
    seedRelease(external)
    identity = MediaIdentity(kinopubId: mediaItemId, imdb: nil, kinopoisk: nil,
                             title: mediaItem.localizedTitle, originalTitle: mediaItem.originalTitle,
                             year: mediaItem.year, isSeries: external.isSeries,
                             linkedTMDB: external.tmdbKey)
    trackPageTask(.load) { [weak self] in await self?.loadExternalMetadata() }
  }

  /// How the opener dated the title (`ExternalTitle.releasedHints`, `undatedHints`), else a
  /// year ahead of this one: what the page draws until TMDB answers.
  private func seedRelease(_ external: ExternalTitle) {
    let unreleased = ExternalTitle.releasedHints[external.itemID].map { !$0 }
      ?? (ExternalTitle.undatedHints.contains(external.itemID)
          || mediaItem.year > Calendar.current.component(.year, from: Date()))
    if isUnreleased != unreleased { isUnreleased = unreleased }
    let day = ExternalTitle.releaseDayHints[external.itemID]
    if releaseDay != day { releaseDay = day }
  }

  /// MyShows' score and comments for one episode, numbered as TMDB / TVmaze number it.
  func myShowsEpisode(season: Int, episode: Int) async -> MyShowsEpisodeInfo? {
    guard let showID = externalMetadata.myShowsID, !externalMetadata.myShowsIsMovie else {
      Logger.app.info("myShowsEpisode s\(season)e\(episode): no MyShows id")
      return nil
    }
    let info = await metadataService.myShowsEpisode(showID: showID, season: season, episode: episode)
    Logger.app.info("myShowsEpisode show=\(showID) s\(season)e\(episode): \(info.map { "rating \($0.rating ?? 0)" } ?? "nil")")
    return info
  }

  /// Rotten Tomatoes' and Metacritic's scores of one episode, numbered as TMDB numbers it.
  func episodeSiteRatings(season: Int, episode: Int) async -> EpisodeSiteRatings? {
    guard let imdb = identity?.imdb ?? externalMetadata.linkedIMDb else { return nil }
    return await metadataService.episodeSiteRatings(seriesIMDb: imdb, season: season, episode: episode,
                                                    kinopub: isExternal ? nil : mediaItemId)
  }

  /// What «Оценки серий» is opened with; nil for a film and for a series not out yet.
  var episodeScores: EpisodeScores? {
    guard mediaItem.isEpisodic, !isUnreleased else { return nil }
    return EpisodeScores(item: mediaItem, identity: identity,
                         imdb: identity?.imdb ?? externalMetadata.linkedIMDb,
                         kinopub: isExternal ? nil : mediaItemId, known: officialEpisodes,
                         seasons: externalMetadata.seasonSummaries, next: externalMetadata.nextEpisode)
  }

  /// IMDb's scores of every episode of the series, for the episode list and its best.
  func seriesEpisodeScores() async -> [IMDbEpisodeScores.Key: IMDbEpisodeScores.Score] {
    guard let imdb = identity?.imdb ?? externalMetadata.linkedIMDb else { return [:] }
    return await metadataService.seriesEpisodeScores(seriesIMDb: imdb)
  }

  /// The other services' scores of every episode of the series.
  func seriesServiceScores() async -> [EpisodeServiceScores.Key: [EpisodeServiceScore]] {
    guard !isExternal else { return [:] }
    return await metadataService.seriesServiceScores(kinopub: mediaItemId)
  }

  /// TMDB's season 0, a row per language, for the episode list. Never among
  /// `officialEpisodes`: the page counts, matches and plays on from those.
  func specialEpisodes() async -> [EpisodeSchedule] {
    guard let identity, identity.imdb != nil || identity.linkedTMDB != nil else { return [] }
    return await metadataService.episodeGrid(for: identity, seasons: [0]).filter { $0.seasonNumber == 0 }
  }

  /// soap4.me's score for one episode, numbered as TMDB / TVmaze number it.
  func soap4meEpisode(season: Int, episode: Int) async -> Soap4meEpisodeInfo? {
    guard let sid = externalMetadata.soap4meID else { return nil }
    return await metadataService.soap4meEpisode(sid: sid, season: season, episode: episode)
  }

  /// Whether this series can play from soap4.me: soap4.me carries it, and the viewer signed
  /// in with their own soap4.me account (Sasha 2026-12-13: friends while Кинопаб is down) or
  /// this device holds the worker's admin token (the owner's paid account, 2026-11-29).
  var canPlayFromSoap4me: Bool {
    externalMetadata.soap4meID != nil && Self.hasSoap4meAccess
  }

  /// The viewer's own soap4.me account, else the worker's on the owner's devices.
  private static var hasSoap4meAccess: Bool {
    Soap4meAccount.shared.isSignedIn || WorkerImageAdminTokenStore.isConfigured
  }

  /// A play with the viewer's own account that soap4.me refused as signed out: the session
  /// goes, so Settings offers to sign in again.
  private func soap4meOwnPlay<T>(_ play: (Soap4meAccountClient) async throws -> T) async -> T? {
    guard let client = Soap4meAccount.client else { return nil }
    do {
      return try await play(client)
    } catch Soap4meAccountClient.Failure.signedOut {
      Soap4meAccount.shared.expire(token: client.session.token)
      return nil
    } catch {
      return nil
    }
  }

  /// The episode list being fetched, for who can't take «not there yet» for «not there».
  @ObservationIgnored
  private var soap4meFilesLoad: Task<Void, Never>?

  private func loadSoap4meFiles() {
    guard canPlayFromSoap4me, let sid = externalMetadata.soap4meID else {
      soap4meFilesLoad = nil
      soap4meFiles = [:]
      return
    }
    soap4meFilesLoad = trackPageTask { [weak self, metadataService] in
      guard let self else { return }
      let files = await metadataService.soap4meFiles(sid: sid)
      guard self.externalMetadata.soap4meID == sid else { return }
      self.soap4meFiles = files
    }
  }

  /// One episode from soap4.me, as a video our player opens (trailer mode: it reports
  /// nothing to kino.pub; its progress goes to soap4.me, and it opens where soap4.me says
  /// the viewer stopped). `eid` is a file picked in the menu, which is remembered; without
  /// one, the remembered voice and quality (`Soap4meSource.pick`), else the worker's best.
  /// Numbered as TMDB / TVmaze number it.
  func soap4mePlay(season: Int, episode: Int, eid: Int? = nil) async -> ExternalVideo? {
    guard let sid = externalMetadata.soap4meID else { return nil }
    let files = soap4meFiles[Soap4meSource.episodeKey(season: season, episode: episode)] ?? []
    let defaults = UserDefaults.standard
    if let eid, let picked = files.first(where: { $0.eid == eid }) {
      VersionSourceMemory.recordVoice(String(picked.translate), for: mediaItem.id)
      defaults.set(picked.translate, forKey: Self.soap4meTranslateKey)
      defaults.set(picked.quality, forKey: Self.soap4meQualityKey)
    }
    guard let playback = await soap4mePlayback(sid: sid, season: season, episode: episode, eid: eid) else { return nil }
    let number = String(format: "S%02dE%02d", season, episode)
    let name = playback.title.map { "\(number) \($0)" } ?? number
    return asTitle(ExternalVideo(titleID: mediaItem.id, titleName: mediaItem.displayTitle, name: name,
                                 streamURL: playback.streamURL, userAgent: nil, sourceKey: "soap4me-\(playback.eid)",
                                 isHLS: Self.isPlaylist(playback.streamURL),
                                 resumeAt: playback.startFrom > 0 ? TimeInterval(playback.startFrom) : nil,
                                 progressKey: Soap4meSource.progressKey(sid: sid, season: season, episode: episode,
                                                                        eid: playback.eid),
                                 pageURL: soap4mePageURL, subtitleFiles: Self.subtitles(playback.subtitles)),
                   season: season, episode: episode)
  }

  /// soap4.me hands out films as HLS and episodes as MP4, or the other way round; only the
  /// link says which.
  nonisolated static func isPlaylist(_ url: URL) -> Bool {
    url.path.lowercased().contains(".m3u8")
  }

  /// The episode a series' soap4.me row opens (official numbering): the one Кинопаб's Play
  /// would. A series Кинопаб does not have goes on from what was last watched here, from
  /// soap4.me's own list.
  func soap4meEpisodeToPlay() async -> (season: Int, episode: Int)? {
    if let schedule = primaryEpisodeSchedule { return (schedule.seasonNumber, schedule.episodeNumber) }
    guard isExternal else { return nil }
    await soap4meFilesLoad?.value
    return Self.episodeToPlay(in: soap4meFiles.filter { !$0.value.isEmpty }.map(\.key),
                              last: ExternalTitleProgress.last(titleID: mediaItem.id))
  }

  /// The last watched episode while it is unfinished, else the next one there is; the first
  /// when nothing was watched. Specials (season 0) only while in them.
  nonisolated static func episodeToPlay(in keys: [String], last: ExternalTitleProgress.Last?)
    -> (season: Int, episode: Int)? {
    let all = keys.compactMap { key -> (season: Int, episode: Int)? in
      let parts = key.split(separator: "x").compactMap { Int($0) }
      return parts.count == 2 ? (parts[0], parts[1]) : nil
    }.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
    let first = all.first { $0.season > 0 } ?? all.first
    guard let last else { return first }
    if !last.isFinished, all.contains(where: { $0 == (last.season, last.episode) }) {
      return (last.season, last.episode)
    }
    return all.first { $0 > (last.season, last.episode) } ?? first
  }

  /// What soap4.me answers for the episode: the stream, its files, its subtitles.
  private func soap4mePlayback(sid: Int, season: Int, episode: Int, eid: Int?) async -> Soap4mePlayback? {
    let files = soap4meFiles[Soap4meSource.episodeKey(season: season, episode: episode)] ?? []
    let defaults = UserDefaults.standard
    let translate = VersionSourceMemory.voice(for: mediaItem.id).flatMap(Int.init)
      ?? defaults.object(forKey: Self.soap4meTranslateKey) as? Int
    let quality = defaults.object(forKey: Self.soap4meQualityKey) as? Int
    if Soap4meAccount.shared.isSignedIn {
      // The viewer's own account, straight from the device: its subscription, its progress.
      return await soap4meOwnPlay {
        try await $0.playback(sid: sid, season: season, episode: episode, eid: eid, translate: translate, quality: quality)
      }
    }
    let chosen = eid ?? Soap4meSource.pick(files, translate: translate, quality: quality)?.eid
    guard let token = WorkerImageAdminTokenStore.token else { return nil }
    return await metadataService.soap4mePlayback(sid: sid, season: season, episode: episode,
                                                 eid: chosen, adminToken: token)
  }

  /// Whether this model has found soap4.me's copy, so its subtitles can be asked for.
  var knowsSoap4meCopy: Bool {
    mediaItem.isSeriesTitle ? externalMetadata.soap4meID != nil : watchOffers != nil
  }

  /// soap4.me's subtitle files for the film or the episode (official numbering), for
  /// another source's video (`SubtitlePool`).
  func soap4meSubtitleFiles(season: Int?, episode: Int?) async -> [Subtitle] {
    guard mediaItem.isSeriesTitle else { return Self.subtitles(await soap4meMoviePlayback()?.subtitles ?? []) }
    await soap4meFilesLoad?.value
    // Only the episode soap4.me has, never another one.
    guard let season, let episode, let sid = externalMetadata.soap4meID,
          soap4meDefaultFile(season: season, episode: episode) != nil else { return [] }
    return Self.subtitles(await soap4mePlayback(sid: sid, season: season, episode: episode, eid: nil)?.subtitles ?? [])
  }

  /// The files Lampac's sources showed for the film or the episode while the version list
  /// was open: walking every source's pages for them alone would cost dozens of requests.
  /// Nothing from a server the viewer has since disconnected or replaced.
  func lampacSubtitleFiles(season: Int?, episode: Int?, excluding sourceKey: String?) -> [PooledSubtitle] {
    guard let server = lampacFactsServer, server == LampacAccount.storedServer else { return [] }
    return lampacBalancers.flatMap { balancer -> [PooledSubtitle] in
      let key = balancer.playbackKey(mediaItem.id, season: season, episode: episode)
      guard key != sourceKey, let facts = lampacFacts[key] else { return [] }
      return facts.subtitleFiles.map { PooledSubtitle(sourceID: balancer.id, sourceName: balancer.name, file: $0) }
    }
  }

  /// Lampac's subtitle files in kino.pub's shape. Signs-only files are left out: nothing in
  /// the shape says so, and one would pass for the whole dialogue. Captions for the hard of
  /// hearing go last for the same reason: a plain file of the language is met first.
  static func subtitles(_ files: [LampacSubtitle]) -> [Subtitle] {
    var seen = Set<URL>()
    return (files.filter { !$0.isCaptions } + files.filter(\.isCaptions)).compactMap { file in
      guard !file.isForced, let language = file.language, seen.insert(file.url).inserted else { return nil }
      return Subtitle(lang: language, shift: 0, embed: false, url: file.url.absoluteString)
    }
  }

  /// Whether «Где смотреть»'s soap4.me card plays this film here: soap4.me carries it (its
  /// offer is listed) and this device holds the worker's admin token.
  /// kino.pub's card on «Где смотреть»: the hero's Play target, where the title has videos here.
  var kinoPubWatchEntry: KinoPubWatchEntry? {
    guard !isExternal, !(mediaItem.videos ?? []).isEmpty || !(mediaItem.seasons ?? []).isEmpty else { return nil }
    let target: any PlayableItem
    if let (season, episode) = mediaItem.primaryEpisode {
      target = episode.stamped(season: season.number, mediaId: season.mediaId, seriesTitle: mediaItem.displayTitle)
    } else {
      target = mediaItem
    }
    return KinoPubWatchEntry(route: linkProvider.player(for: target), item: target)
  }

  /// Whether the popup's row of a service plays the title in our player here: soap4.me where
  /// this device may, Filmix and Lampac where they have it.
  func playsInPiratic(_ offer: WatchOffer) -> Bool {
    switch offer.provider.id {
    case WatchOffer.filmix.provider.id: !filmixFiles().isEmpty
    case WatchOffer.lampac.provider.id: !lampacFilmBalancers.isEmpty
    case let id where MediaServers.sourceIDs.contains(id): serverTitles.contains { $0.source.kind.rawValue == id }
    default: playsSoap4meInApp(offer)
    }
  }

  func playsSoap4meInApp(_ offer: WatchOffer) -> Bool {
    guard offer.provider.id == "soap4me" else { return false }
    // A series plays its episode from soap4.me where this device may (Sasha 2026-12-15: the
    // card opened soap4.me's description and «Войдите…» on the owner's own iPhone).
    if mediaItem.isSeriesTitle { return canPlayFromSoap4me }
    return WorkerImageAdminTokenStore.isConfigured || (Soap4meAccount.shared.isSignedIn && offer.soap4meMovieID != nil)
  }

  /// The film from soap4.me as a video our player opens: from where soap4.me says the viewer
  /// stopped, its progress going back there (Sasha, 2026-11-30: «делаем всё … внутри»).
  func soap4mePlayMovie() async -> ExternalVideo? {
    guard let playback = await soap4meMoviePlayback() else { return nil }
    return asTitle(ExternalVideo(titleID: mediaItem.id, titleName: mediaItem.displayTitle, name: "soap4.me",
                                 streamURL: playback.streamURL, userAgent: nil,
                                 sourceKey: "soap4me-movie-\(playback.id)",
                                 isHLS: Self.isPlaylist(playback.streamURL),
                                 resumeAt: playback.startFrom > 0 ? playback.startFrom : nil,
                                 progressKey: Soap4meSource.movieProgressKey(id: playback.id),
                                 pageURL: soap4mePageURL, subtitleFiles: Self.subtitles(playback.subtitles)))
  }

  private func soap4meMoviePlayback() async -> Soap4meMoviePlayback? {
    guard !mediaItem.isSeriesTitle else { return nil }
    if Soap4meAccount.shared.isSignedIn,
       let id = watchOffers?.first(where: { $0.provider.id == "soap4me" })?.soap4meMovieID {
      // The viewer's own account, by soap4.me's id on «Где смотреть»'s card.
      return await soap4meOwnPlay { try await $0.moviePlayback(id: id) }
    }
    guard let token = WorkerImageAdminTokenStore.token else { return nil }
    return await metadataService.soap4meMoviePlayback(imdb: identity?.imdb, kp: identity?.kinopoisk, adminToken: token)
  }

  /// The show's page on soap4.me, as its score links it: what the player's Share hands out
  /// for a soap4.me video. Nil (the title's own page then) when soap4.me gave none.
  private var soap4mePageURL: URL? {
    externalMetadata.externalRatings.first { $0.kind == .soap4me }?.url
  }

  // MARK: Other sources' copies

  /// soap4.me's subtitle files in kino.pub's shape, which the player's subtitle decision
  /// reads (a file without a language is taken as English: soap4.me subtitles foreign shows).
  static func subtitles(_ files: [Soap4meSubtitle]) -> [Subtitle] {
    files.map { Subtitle(lang: $0.language ?? "en", shift: 0, embed: false, url: $0.url.absoluteString) }
  }

  /// The file `soap4mePlay` opens for an episode without a pick: the remembered voice and
  /// quality, else the best. Nil when soap4.me has none for it or this device can't play it.
  func soap4meDefaultFile(season: Int, episode: Int) -> Soap4mePlayback.File? {
    guard canPlayFromSoap4me else { return nil }
    let files = soap4meFiles[Soap4meSource.episodeKey(season: season, episode: episode)] ?? []
    let defaults = UserDefaults.standard
    let translate = VersionSourceMemory.voice(for: mediaItem.id).flatMap(Int.init)
      ?? defaults.object(forKey: Self.soap4meTranslateKey) as? Int
    return Soap4meSource.pick(files, translate: translate,
                              quality: defaults.object(forKey: Self.soap4meQualityKey) as? Int)
  }

  /// The voice `filmixPlay` opens without a pick: the remembered one, else the first.
  func filmixDefaultFile(season: Int? = nil, episode: Int? = nil) -> FilmixFile? {
    let files = filmixFiles(season: season, episode: episode)
    let wanted = VersionSourceMemory.voice(for: mediaItem.id)
      ?? UserDefaults.standard.string(forKey: Self.filmixVoiceKey)
    return files.first { FilmixFile.voiceKey($0.translation) == wanted } ?? files.first
  }

  /// The label of the voice a Lampac source plays without a pick: the remembered one where
  /// the source has it, else the source's own first.
  func lampacOpeningVoice(_ found: LampacSourceFacts) -> String? {
    let wanted = VersionSourceMemory.voice(for: mediaItem.id)
      ?? UserDefaults.standard.string(forKey: Self.lampacVoiceKey)
    if let wanted, found.voiceNames.contains(wanted) { return wanted }
    return found.openingVoice ?? found.voiceNames.first
  }

  /// Another source's copy of this film (no numbers) or of an episode (official numbering)
  /// as the title itself: the player then treats it as it treats kino.pub's stream —
  /// subtitles and the dub decided, skip times, and the resume point and the watched mark
  /// kept in kino.pub's place for it, when kino.pub carries it (Sasha, 2026-12-13: «почему
  /// разные плееры такие?»).
  func asTitle(_ video: ExternalVideo, season: Int? = nil, episode: Int? = nil) -> ExternalVideo {
    video.with(content: .title(season: season, episode: episode),
               kinoPubMark: kinoPubMark(season: season, episode: episode),
               title: mediaItem)
  }

  /// kino.pub's place for a film, or for an episode in the official numbering (lined up
  /// with kino.pub's season blocks the way the rail lines them up). Nil when kino.pub
  /// doesn't carry it, or the episode didn't line up.
  func kinoPubMark(season: Int?, episode: Int?) -> WatchingMetadata? {
    guard !isExternal else { return nil }
    guard let season, let episode else {
      guard !mediaItem.isSeries, !(mediaItem.videos ?? []).isEmpty else { return nil }
      return mediaItem.metadata
    }
    let seasons = mediaItem.seasons ?? []
    let alignment = KinoEpisodeGrid.alignment(seasons: seasons, official: officialEpisodes)
    guard let hit = alignment.hits.first(where: { $0.official.season == season && $0.official.number == episode }),
          let block = seasons.first(where: { $0.id == hit.kino.blockID }),
          let found = block.episodes.first(where: { $0.number == hit.kino.number }) else { return nil }
    return found.stamped(season: block.number, mediaId: block.mediaId ?? mediaItem.id, seriesTitle: mediaItem.displayTitle).metadata
  }

  /// kino.pub's own episode for an episode in the official numbering, ready to play (the
  /// player's failure alert offers it when another source failed). Nil when it didn't line up.
  func kinoPubEpisode(season: Int, episode: Int) -> Episode? {
    guard !isExternal else { return nil }
    let seasons = mediaItem.seasons ?? []
    let alignment = KinoEpisodeGrid.alignment(seasons: seasons, official: officialEpisodes)
    guard let hit = alignment.hits.first(where: { $0.official.season == season && $0.official.number == episode }),
          let block = seasons.first(where: { $0.id == hit.kino.blockID }),
          let found = block.episodes.first(where: { $0.number == hit.kino.number }) else { return nil }
    return found.stamped(season: block.number, mediaId: block.mediaId ?? mediaItem.id, seriesTitle: mediaItem.displayTitle)
  }

  /// The official season and episode of kino.pub's own episode (its season block's number and
  /// the episode's number there), lined up the way the rail lines them up.
  func officialNumbers(kinoSeason: Int, episode: Int) -> (season: Int, episode: Int)? {
    let seasons = mediaItem.seasons ?? []
    guard let block = seasons.first(where: { $0.number == kinoSeason }) else { return nil }
    let alignment = KinoEpisodeGrid.alignment(seasons: seasons, official: officialEpisodes)
    guard let hit = alignment.hits.first(where: { $0.kino.blockID == block.id && $0.kino.number == episode })
    else { return nil }
    return (hit.official.season, hit.official.number)
  }

  /// A concert lives on VK Видео, Rutube and Яндекс, not on the film sites (Sasha 2026-12-23:
  /// «не думаю что концерты где-то еще будут»): Filmix and Lampac's film sources are not asked.
  var isConcert: Bool { mediaItem.presentation.showsSetlist }

  // MARK: Filmix

  /// Finds the title on Filmix (worker, strict match) and reads its voices as a guest.
  /// Only explicit playback uses the saved account token. A miss leaves `filmixPost` nil.
  private func loadFilmix() {
    filmixPost = nil
    guard let identity, !isConcert else { return }
    let key = identity.filmixKey
    trackPageTask { [weak self] in
      let post = await Self.findFilmix(identity)
      guard let self, self.identity?.filmixKey == key, let post else { return }
      self.filmixPost = post
    }
  }

  private static func findFilmix(_ identity: MediaIdentity) async -> FilmixPost? {
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled, identity.year > 0,
          let base = workerBase,
          let entry = await FilmixClient.lookup(
            base: base, imdb: identity.imdb, kinopoisk: identity.kinopoisk,
            nameRu: identity.title, nameOriginal: identity.originalTitle, year: identity.year,
            isSeries: identity.isSeries, runtime: identity.runtimeMinutes),
          let post = try? await FilmixClient.post(id: entry.id, token: nil, deviceID: FilmixAccount.deviceID),
          !post.isEmpty else { return nil }
    return post
  }

  /// The voices Filmix offers for a film, or an episode (TMDB / TVmaze numbering), Russian
  /// first (Filmix lists Ukrainian ones beside them).
  /// Filmix's seasons of the series, and how many episodes `season` has there.
  func filmixExtent(season: Int) -> (seasons: [Int], episodes: Int) {
    guard let post = filmixPost else { return ([], 0) }
    return (post.episodes.keys.sorted(), post.episodes[season]?.count ?? 0)
  }

  func filmixFiles(season: Int? = nil, episode: Int? = nil) -> [FilmixFile] {
    guard let post = filmixPost else { return [] }
    let files = if let season, let episode { post.files(season: season, episode: episode) } else { post.movie }
    return files.filter { !$0.isUkrainian } + files.filter(\.isUkrainian)
  }

  /// What one `filmixPlay` call gave: the video, or why not (nil: the generic «не отдал»).
  struct FilmixPlayOutcome {
    var video: ExternalVideo?
    var failure: String?
  }

  /// A film or an episode from Filmix as a video our player opens (trailer mode: nothing is
  /// reported to kino.pub). `translation` is a voice picked in the menu, which is remembered;
  /// without one, the remembered voice, else Filmix's first Russian one. Links are asked
  /// again here: Filmix issues them per request. Quality: the best this account plays (480p
  /// without an account, 720 with one, all with PRO).
  ///
  /// The file is checked before the player gets it: Filmix's CDN answers 429 for a file it
  /// limits for this address (per file, not per host: on one host some voices answer 206,
  /// others 429 for up to 10 h), which AVPlayer only shows as a timeout. Without a picked
  /// voice the next voice is tried (at most four checks), only on 429: a check that merely
  /// failed (no answer, another status) doesn't veto the file, which goes to the player as
  /// before.
  func filmixPlay(season: Int? = nil, episode: Int? = nil, translation: String? = nil) async -> FilmixPlayOutcome {
    guard let id = filmixPost?.id else { return FilmixPlayOutcome() }
    let defaults = UserDefaults.standard
    if let translation {
      let key = FilmixFile.voiceKey(translation)
      VersionSourceMemory.recordVoice(key, for: mediaItem.id)
      defaults.set(key, forKey: Self.filmixVoiceKey)
    }
    // The limit that goes with the token the links are asked with (a sign-in may finish meanwhile).
    let limit = FilmixAccount.shared.qualityLimit
    guard let fresh = try? await FilmixClient.post(id: id, token: FilmixAccount.storedToken,
                                                   deviceID: FilmixAccount.deviceID) else { return FilmixPlayOutcome() }
    filmixPost = fresh
    // Only files this account may play: above the limit Filmix serves a placeholder.
    let files = filmixFiles(season: season, episode: episode).filter { $0.best(upTo: limit) != nil }
    let wanted = translation.map(FilmixFile.voiceKey)
      ?? VersionSourceMemory.voice(for: mediaItem.id)
      ?? defaults.string(forKey: Self.filmixVoiceKey)
    guard let first = files.first(where: { FilmixFile.voiceKey($0.translation) == wanted }) ?? files.first else {
      return FilmixPlayOutcome()
    }
    func video(_ file: FilmixFile, _ url: URL) -> ExternalVideo {
      var name = "Filmix · \(file.displayName)"
      if let season, let episode { name = String(format: "S%02dE%02d", season, episode) + " · " + file.displayName }
      return asTitle(ExternalVideo(titleID: mediaItem.id, titleName: mediaItem.displayTitle, name: name,
                                   streamURL: url, userAgent: nil,
                                   sourceKey: "filmix-\(id)-\(season ?? 0)-\(episode ?? 0)-\(FilmixFile.voiceKey(file.translation))",
                                   isHLS: false, pageURL: fresh.pageURL),
                     season: season, episode: episode)
    }
    // A picked voice is played or reported, never swapped for another.
    let candidates = translation != nil ? [first] : [first] + files.filter { $0 != first }
    var limited = false
    var retryAfter: TimeInterval?
    var checks = 0
    for file in candidates where checks < 4 {
      guard let quality = file.best(upTo: limit), let url = file.url(quality: quality) else { continue }
      checks += 1
      switch await FilmixClient.check(url) {
      case .ok:
        return FilmixPlayOutcome(video: video(file, url))
      case let .rateLimited(seconds):
        limited = true
        if let seconds, seconds > 0, seconds <= 7 * 86_400 { retryAfter = min(retryAfter ?? seconds, seconds) }
      case .failed:
        // No verdict: the player gets the file, as before the check.
        return FilmixPlayOutcome(video: video(file, url))
      }
    }
    return FilmixPlayOutcome(failure: limited ? Self.filmixRateLimitedText(retryAfter: retryAfter) : nil)
  }

  private static func filmixRateLimitedText(retryAfter: TimeInterval?) -> String {
    guard let retryAfter, retryAfter > 0 else { return String(localized: "MediaItem_FilmixRateLimited") }
    let wait = Swift.Duration.seconds(max(60, retryAfter))
      .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 1, fractionalPart: .hide(rounded: .up)))
    return String(format: String(localized: "MediaItem_FilmixRateLimitedFor"), wait)
  }

  // MARK: Plex and Jellyfin

  /// The title's ids as they come in: kino.pub's, the linked TMDB title, the worker's.
  private var currentServerIDs: MediaServerIDs? {
    guard let identity else { return nil }
    let ids = externalMetadata.catalogIDs
    return MediaServerIDs(imdb: identity.imdb ?? externalMetadata.linkedIMDb ?? ids["imdb"],
                          linkedTMDB: identity.linkedTMDB, tmdb: externalMetadata.tmdbId,
                          tvdb: ids["tvdb"].flatMap(Int.init), plex: externalMetadata.plexID, isSeries: identity.isSeries)
  }

  /// Looks the title up on the viewer's servers, again when another of its ids turned up.
  private func loadServerTitles() {
    guard let ids = currentServerIDs, ids != serverIDs, !TVSourceStore.shared.servers.isEmpty else { return }
    serverIDs = ids
    trackPageTask { [weak self] in
      let found = await MediaServers.shared.titles(for: ids)
      guard let self, self.serverIDs == ids else { return }
      self.setServerTitles(found)
    }
  }

  /// A server was connected or signed out while the page is open.
  func serversChanged() {
    serverIDs = nil
    if TVSourceStore.shared.servers.isEmpty { setServerTitles([]) } else { loadServerTitles() }
  }

  private func setServerTitles(_ found: [MediaServerTitle]) {
    guard found != allServerTitles else { return }
    allServerTitles = found
    serverFiles = [:]
    var kinds = Set<TVSource.Kind>()
    serverTitles = found.filter { kinds.insert($0.source.kind).inserted }
  }

  /// The server of this service that has the film or the episode.
  private func serverTitle(_ sourceID: String, season: Int?, episode: Int?) -> MediaServerTitle? {
    allServerTitles.first {
      $0.source.kind.rawValue == sourceID && !$0.items(season: season, episode: episode).isEmpty
    }
  }

  func serverHas(_ sourceID: String, season: Int?, episode: Int?) -> Bool {
    serverTitle(sourceID, season: season, episode: episode) != nil
  }

  /// The seasons of a series on this service, and how many episodes `season` has there.
  func serverExtent(_ sourceID: String, season: Int) -> (seasons: [Int], episodes: Int) {
    let episodes = allServerTitles.filter { $0.source.kind.rawValue == sourceID }.flatMap(\.episodes)
    let numbers = episodes.filter { $0.season == season }
      .flatMap { Array($0.episode...max($0.episode, $0.lastEpisode ?? $0.episode)) }
    return (Set(episodes.map(\.season)).filter { $0 > 0 }.sorted(), Set(numbers).count)
  }

  /// Asks every server what file it has of the film or this episode: quality, voices,
  /// subtitles, for its row in «Выберите версию».
  func probeServers(season: Int?, episode: Int?) {
    for title in serverTitles {
      let sourceID = title.source.kind.rawValue
      let key = ServerFileKey(sourceID: sourceID, season: season, episode: episode)
      // One that did not answer is asked again with the next opening.
      switch serverFiles[key] {
      case .checking, .missing, .found: continue
      case .noAnswer, nil: break
      }
      guard let holder = serverTitle(sourceID, season: season, episode: episode) else {
        serverFiles[key] = .missing
        continue
      }
      serverFiles[key] = .checking
      trackPageTask { [weak self] in
        let answer: ServerFile
        do {
          let copies = try await MediaServers.shared.copies(of: holder, season: season, episode: episode)
          answer = copies.isEmpty ? .missing : .found(copies)
        } catch {
          answer = .noAnswer
        }
        // Another id of the same title may have come meanwhile; the file is still its own.
        guard let self, self.allServerTitles.contains(holder) else { return }
        self.serverFiles[key] = answer
      }
    }
  }

  /// The film or an episode (TMDB / TheTVDB numbering) from the viewer's server. `file`: the
  /// one of its files picked in «Выберите версию».
  func serverPlay(_ sourceID: String, season: Int? = nil, episode: Int? = nil,
                  file: MediaServerCopy? = nil) async -> ExternalVideo? {
    if let file { MediaServerPicks.shared.record(file, for: mediaItem.id) }
    guard let title = serverTitle(sourceID, season: season, episode: episode),
          let video = await MediaServers.shared.video(of: title, item: mediaItem, season: season, episode: episode)
    else { return nil }
    return asTitle(video, season: season, episode: episode)
  }

  /// A mark the viewer set by hand goes to their servers too. `episodes`: kino.pub's own
  /// numbers, nil for a film. One whose official number is unknown is left out, never guessed.
  func markOnServers(watched: Bool, episodes: [(season: Int, episode: Int)]? = nil) {
    let titles = allServerTitles
    guard !titles.isEmpty else { return }
    guard let episodes else { return MediaServers.shared.setWatched(watched, titles: titles) }
    runUserAction { model in
      for season in Set(episodes.map(\.season)).sorted() { await model.ensureOfficialSeasonSchedule(season) }
      let official = episodes.compactMap { model.officialNumbers(kinoSeason: $0.season, episode: $0.episode) }
      guard !official.isEmpty else { return }
      MediaServers.shared.setWatched(watched, titles: titles, episodes: official)
    }
  }

  /// The episode a series' row of this service opens: the one Кинопаб's Play would; without
  /// Кинопаб the one after what was last watched here, among the server's own.
  func serverEpisodeToPlay(_ sourceID: String) -> (season: Int, episode: Int)? {
    if let schedule = primaryEpisodeSchedule { return (schedule.seasonNumber, schedule.episodeNumber) }
    let keys = allServerTitles.filter { $0.source.kind.rawValue == sourceID }.flatMap(\.episodes)
      .map { "\($0.season)x\($0.episode)" }
    return Self.episodeToPlay(in: keys, last: ExternalTitleProgress.last(titleID: mediaItem.id))
  }

  // MARK: VK Видео and Rutube

  /// The build's app key, which the worker wants for VK's web client keys.
  nonisolated static var piraticAppKey: String? {
    guard let key = (Bundle.main.object(forInfoDictionaryKey: "PiraticAppKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
          !key.isEmpty, !key.hasPrefix("$(") else { return nil }
    return key
  }

  private nonisolated static var workerBase: URL? {
    BundleConfiguration().tmdbProxyBaseURL.flatMap(URL.init(string:))
  }

  /// Asks the worker which episodes VK Видео and Rutube have, found in the series' playlists.
  func loadOnlineEpisodes() {
    onlineEpisodes = nil
    guard let identity, identity.isSeries else { return }
    let key = identity.filmixKey
    trackPageTask { [weak self] in
      let found = await Self.findOnlineEpisodes(identity)
      guard let self, self.identity?.filmixKey == key else { return }
      self.onlineEpisodes = found
    }
  }

  private static func findOnlineEpisodes(_ identity: MediaIdentity) async -> OnlineEpisodes? {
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
    return asTitle(ExternalVideo(titleID: mediaItem.id, titleName: mediaItem.displayTitle,
                                 name: service == "vkvideo" ? "VK Видео" : "Rutube",
                                 streamURL: stream.url, userAgent: nil, sourceKey: sourceKey,
                                 isHLS: stream.isHLS, pageURL: page, httpHeaders: stream.headers),
                   season: season, episode: episode)
  }

  // MARK: Lampac

  /// Asks the viewer's Lampac server which sources carry the title. Ones it lists but the app
  /// can't play are left out: `pidtor` (torrents) and the ones Lampac answers only through
  /// Lampa's own websocket client (RCH: kinogo, animevost…), found at play time.
  func loadLampac() {
    lampacBalancers = []
    lampacOffers = [:]
    lampacFacts = [:]
    lampacFactsServer = nil
    lampacPickerOpen = false
    guard let server = LampacAccount.storedServer, let identity, identity.year > 0 else { return }
    let key = identity.lampacKey
    let pages = ServiceCatalog.shared.lampacPages(catalogIDs)
    let query = Self.lampacQuery(identity, pages: pages)
    lampacPages = pages
    lampacSearching = true
    trackPageTask { [weak self] in
      // Sources come in as Lampac's check finds them, each with its checked quality.
      try? await LampacClient.liveBalancers(for: query, server: server) { [weak self] found in
        guard let self, self.identity?.lampacKey == key, self.lampacPages == pages else { return }
        // A concert: only Lampac's VK Видео and Rutube searches.
        self.lampacBalancers = Self.lampacOrdered(found.filter {
          !Self.lampacSkipped.contains($0.id) && (!self.isConcert || Self.lampacOfferIDs[$0.id] != nil)
        })
        if self.lampacPickerOpen { self.probeLampac(season: self.lampacProbeEpisode?.season,
                                                    episode: self.lampacProbeEpisode?.episode) }
        // A film's «Где смотреть» names the sources that really have it: each one's page is
        // walked as they come in (Sasha 2026-12-23: «Смотреть» found nothing, HDVB had it).
        else if !identity.isSeries { self.probeLampacFilm() }
      }
      guard let self, self.identity?.lampacKey == key, self.lampacPages == pages else { return }
      self.lampacSearching = false
      await self.checkLampacOffers(server: server, key: key)
    }
  }

  /// The pages Lampac was last asked by. A page saved in Title IDs, or read after the first
  /// ask, asks again.
  @ObservationIgnored
  private var lampacPages: [String: URLQueryItem] = [:]
  private func reloadLampacForPages() {
    guard !playsWithoutPage, LampacAccount.storedServer != nil,
          ServiceCatalog.shared.lampacPages(catalogIDs) != lampacPages else { return }
    loadLampac()
  }

  private static func lampacQuery(_ identity: MediaIdentity, pages: [String: URLQueryItem]) -> LampacQuery {
    LampacQuery(kinopoiskID: identity.kinopoisk, imdbID: identity.imdb,
                tmdbID: identity.linkedTMDB.flatMap { $0.split(separator: "/").last.flatMap { Int($0) } },
                title: identity.title, originalTitle: identity.originalTitle,
                year: identity.year, isSeries: identity.isSeries,
                originalLanguage: identity.isAnime ? "ja" : nil, pages: pages)
  }

  /// Lampac lists Rutube, VK Видео and AniLiberty for every film; a service has it only when a
  /// video it found is named as the film (Rutube and VK search the title and year; films only).
  private static let lampacOfferIDs = ["rutubemovie": "rutube", "vkmovie": "vkvideo", "aniliberty": "anilibria"]
  private func checkLampacOffers(server: LampacServer, key: String) async {
    guard let identity, !identity.isSeries else { return }
    let titles = [identity.title, identity.originalTitle].filter { !$0.isEmpty }
    let year = identity.year
    await withTaskGroup(of: (String, LampacOffer)?.self) { group in
      for balancer in lampacBalancers {
        guard let offer = Self.lampacOfferIDs[balancer.id] else { continue }
        group.addTask {
          guard case let .movie(_, files) = try? await LampacClient.page(balancer.url, server: server),
                // `translate` is the video's own name; `title` is ours with it in brackets.
                let file = files.first(where: { file in
                  file.label.map { LampacTitleMatch.matches($0, titles: titles, year: year) } ?? false
                }) else { return nil }
          return (offer, LampacOffer(balancer: balancer, file: file))
        }
      }
      for await found in group {
        guard let found, self.identity?.lampacKey == key else { continue }
        lampacOffers[found.0] = found.1
      }
    }
  }

  /// Asks every Lampac source, in parallel, what it has for the film or this episode:
  /// whether it has it, how many voices, subtitles, quality (Sasha 2026-12-13: «важно
  /// понимать че там по сабам аудио и звуку с качеством для сравнения и серии»). Lampac's
  /// own check says only that a source found the title and its quality; the rest is on the
  /// source's pages, as Lampa shows them once a source is open. Asked once per page visit.
  func probeLampac(season: Int?, episode: Int?) {
    lampacPickerOpen = true
    lampacProbeEpisode = episode.map { (season ?? 0, $0) }
    guard let server = LampacAccount.storedServer else { return }
    let id = mediaItem.id
    let year = identity?.year ?? 0
    let titles = lampacTitles
    let pending = lampacBalancers.filter { lampacFacts[$0.playbackKey(id, season: season, episode: episode)] == nil }
    guard !pending.isEmpty else { return }
    for balancer in pending {
      lampacFacts[balancer.playbackKey(id, season: season, episode: episode)] = .checking
    }
    let key = identity?.lampacKey
    for balancer in pending {
      trackPageTask { [weak self] in
        let facts = await Self.lampacFacts(balancer, server: server, titles: titles, year: year, season: season, episode: episode)
        guard let self, self.identity?.lampacKey == key else { return }
        self.lampacFacts[balancer.playbackKey(id, season: season, episode: episode)] = facts
        self.lampacFactsServer = server
      }
    }
  }

  /// The names a source's list is matched by.
  private var lampacTitles: [String] {
    [identity?.title, identity?.originalTitle].compactMap { $0 }.filter { !$0.isEmpty }
  }

  /// `probeLampac` for the film itself, without opening the version picker's state.
  private func probeLampacFilm() {
    guard let server = LampacAccount.storedServer else { return }
    let id = mediaItem.id
    let year = identity?.year ?? 0
    let titles = lampacTitles
    let key = identity?.lampacKey
    for balancer in lampacFilmBalancers where Self.lampacOfferIDs[balancer.id] == nil
      && lampacFacts[balancer.playbackKey(id)] == nil {
      lampacFacts[balancer.playbackKey(id)] = .checking
      trackPageTask { [weak self] in
        let facts = await Self.lampacFacts(balancer, server: server, titles: titles, year: year, season: nil, episode: nil)
        guard let self, self.identity?.lampacKey == key else { return }
        self.lampacFacts[balancer.playbackKey(id)] = facts
        self.lampacFactsServer = server
      }
    }
  }

  /// «В Пиратике»'s Lampac rows: the film's sources that found it, by name, with their voices.
  private func syncLampacFeed() {
    let id = mediaItem.id
    var rows: [LampacSourceRow] = []
    var checking = lampacSearching
    var seen = Set<String>()
    for balancer in lampacFilmBalancers where Self.lampacOfferIDs[balancer.id] == nil {
      let facts = lampacFacts[balancer.playbackKey(id)]
      guard let facts, facts.state == .found else {
        if facts == nil || facts?.state == .checking { checking = true }
        continue
      }
      let name = MediaItemView.lampacRowName(balancer)
      guard seen.insert(name).inserted else { continue }
      rows.append(LampacSourceRow(id: balancer.id,
                                  provider: WatchProvider(id: VersionSourceMemory.lampacServiceID(balancer.id), name: name),
                                  line: Self.lampacLine(facts)))
    }
    checking = checking && rows.isEmpty && !lampacFilmBalancers.isEmpty
    if whereToWatchFeed.lampacSources != rows { whereToWatchFeed.lampacSources = rows }
    if whereToWatchFeed.lampacChecking != checking { whereToWatchFeed.lampacChecking = checking }
  }

  /// «Многоголосый закадровый · 1080p», «LostFilm и ещё 3 · 4K».
  private static func lampacLine(_ facts: LampacSourceFacts) -> String? {
    var parts: [String] = []
    // «По умолчанию» names no voice (Sasha 2026-12-23: «можно и не писать раз сказать нечего»).
    let voices = facts.voiceNames.filter { !LampacVoiceLabel.isPlaceholder($0) }
    if let first = voices.first {
      parts.append(voices.count > 1
        ? String(format: String(localized: "WhereToWatch_VoiceAndMore"), first, voices.count - 1) : first)
    }
    if let quality = facts.quality { parts.append(quality == "2160p" ? "4K" : quality) }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// Walks a source's pages to the film or the episode without resolving a stream.
  static func lampacFacts(_ balancer: LampacBalancer, server: LampacServer, titles: [String], year: Int,
                          season: Int?, episode: Int?) async -> LampacSourceFacts {
    var url = balancer.url
    var seasonNumbers: [Int] = []
    for _ in 0..<4 {
      guard let page = try? await LampacClient.page(url, server: server) else { return .noAnswer }
      switch page {
      case .empty:
        return .missing
      case let .similar(matches):
        guard let match = LampacTitleMatch.pick(matches, titles: titles, year: year)
        else { return .missing }
        url = match.url
      case let .seasons(_, seasons):
        seasonNumbers = seasons.compactMap(\.number).sorted()
        guard let season, let next = seasons.first(where: { $0.number == season }) else {
          var missing = LampacSourceFacts.missing
          missing.seasons = seasonNumbers
          return missing
        }
        url = next.url
      case let .movie(voices, files), let .episodes(voices, files):
        let episodeCount = Set(files.compactMap(\.episode)).count
        var pool = files
        if let episode { pool = pool.filter { $0.episode == episode && ($0.season == nil || season == nil || $0.season == season) } }
        guard !pool.isEmpty else { return .missing }
        // A film's page lists one row per voice; an episode's page switches voices by `voice`.
        let named = Set(pool.compactMap { episode == nil ? ($0.label ?? $0.voiceName) : $0.voiceName })
        // Only the episode's own files: Lampac's check measures the source's best file,
        // not this episode (Filmix «- 2160p», this episode 480p).
        let quality = pool.lazy.compactMap { $0.maxQuality ?? $0.qualities.first?.label }.first
        // The voice switch's names, else the files' own (a film lists one row per voice).
        var seen = Set<String>()
        let names = (voices.isEmpty ? pool.compactMap { episode == nil ? ($0.label ?? $0.voiceName) : $0.voiceName } : voices.map(\.name))
          .map { $0.trimmingCharacters(in: .whitespaces) }
          .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        // As `lampacStream` names what it plays.
        let active = voices.first(where: \.active)?.name
        let opening = episode == nil ? (pool.first?.label ?? active) : (active ?? pool.first?.voiceName)
        return LampacSourceFacts(state: .found, voices: max(voices.count, named.count), voiceNames: names,
                                 openingVoice: opening,
                                 subtitles: pool.contains { !$0.subtitles.isEmpty },
                                 subtitleFiles: Self.subtitles(pool.flatMap(\.subtitles)),
                                 quality: quality.map { $0 == "2160p" ? "4K" : $0 },
                                 seasons: seasonNumbers, episodes: episodeCount)
      }
    }
    return .missing
  }

  /// The film a «Где смотреть» card found through Lampac, in our player.
  func lampacPlay(offer: LampacOffer) async -> ExternalVideo? {
    guard let server = LampacAccount.storedServer,
          let (url, subtitles) = await Self.lampacPlayable(offer.file, server: server) else { return nil }
    let path = url.path.lowercased()
    return asTitle(ExternalVideo(titleID: mediaItem.id, titleName: mediaItem.displayTitle, name: offer.balancer.name,
                                 streamURL: url, userAgent: nil,
                                 sourceKey: offer.balancer.playbackKey(mediaItem.id),
                                 isHLS: !path.hasSuffix(".mp4") && !path.hasSuffix(".mkv"), pageURL: nil,
                                 subtitleFiles: Self.subtitles(subtitles)))
  }

  /// «Где смотреть» with the services Lampac found turned from a search into a free card.
  var watchOffersWithLampac: [WatchOffer]? {
    guard let offers = watchOffers, !lampacOffers.isEmpty else { return watchOffers }
    return offers.map { offer in
      guard lampacOffers[offer.provider.id] != nil, offer.kinds.contains(.search) else { return offer }
      return WatchOffer(provider: offer.provider, kinds: [.free], countries: offer.countries, url: offer.url)
    }
  }

  /// The sources for a film's menu and «Где смотреть». A series' episode menus name no
  /// source (Sasha, 2026-12-13): other sources come from the player's error and the
  /// episode's «Где смотреть».
  var lampacFilmBalancers: [LampacBalancer] { identity?.isSeries == false ? lampacBalancers : [] }

  /// Played elsewhere or not by AVPlayer: torrents.
  private static let lampacSkipped: Set<String> = ["pidtor"]
  /// Prefer sources that reached playback in AVPlayer. A valid master alone is
  /// insufficient (Phantom: incompatible asset, Collaps: empty variant playlists).
  private static let lampacPreferred = ["veoveo", "filmix", "aniliberty", "anidub", "phantom", "collaps",
                                        "hdvb", "vibix", "cdnvideohub", "lift", "kodik", "rutubemovie", "vkmovie"]
  /// Lampac names a dub in another language in brackets: «UaKino (Украинский)».
  static func isOtherLanguage(_ name: String) -> Bool {
    guard let open = name.lastIndex(of: "("), name.hasSuffix(")") else { return false }
    let word = name[name.index(after: open)..<name.index(before: name.endIndex)].lowercased()
    return word.hasSuffix("ский") && word != "русский"
  }

  static func lampacOrdered(_ balancers: [LampacBalancer]) -> [LampacBalancer] {
    func rank(_ balancer: LampacBalancer) -> Int {
      // Sources in another language («Eneyida (Украинский)», «Kinoflix (Грузинский)») go last
      // (Sasha 2026-12-13: «пусть будут в конце»).
      if isOtherLanguage(balancer.name) { return lampacPreferred.count + 1 }
      return lampacPreferred.firstIndex(of: balancer.id) ?? lampacPreferred.count
    }
    return balancers.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
  }

  /// A film or an episode (TMDB numbering) from Lampac as a video for our player (trailer
  /// mode). `balancer` is the one picked in the menu; nil tries the listed ones in order, at
  /// most four, until one gives a stream. The voice last played through Lampac is kept when
  /// the source has it. `announces`: the page's toast names the source being checked; false
  /// where the pressed row says so itself.
  func lampacPlay(balancer: LampacBalancer? = nil, season: Int? = nil, episode: Int? = nil,
                  announces: Bool = true) async -> ExternalVideo? {
    guard let server = LampacAccount.storedServer else { return nil }
    let id = mediaItem.id
    let history = LampacPlaybackHistory.shared
    let now = Date()
    let candidates = balancer.map { [$0] } ?? Array(lampacBalancers.sorted {
      history.result($0.playbackKey(id, season: season, episode: episode), now: now).rawValue
        < history.result($1.playbackKey(id, season: season, episode: episode), now: now).rawValue
    }.prefix(4))
    defer { if announces { lampacStatus = nil } }
    let found = await Self.lampacVideo(candidates[...], server: server, id: id, title: mediaItem.displayTitle,
                                       titles: lampacTitles, year: identity?.year ?? 0, season: season, episode: episode) { [weak self] name in
      guard announces else { return }
      self?.lampacStatus = String(format: String(localized: "Lampac_Checking"), name)
    }
    return found.map { asTitle($0, season: season, episode: episode) }
  }

  static func lampacVideo(_ candidates: ArraySlice<LampacBalancer>, server: LampacServer, id: Int,
                          title: String, titles: [String], year: Int, season: Int?, episode: Int?,
                          progress: @escaping ExternalVideo.Fallback.Progress) async -> ExternalVideo? {
    for index in candidates.indices {
      guard !Task.isCancelled else { return nil }
      let candidate = candidates[index]
      progress(candidate.name)
      guard let found = await lampacStream(candidate, server: server, titleID: id, titles: titles, year: year, season: season, episode: episode),
            !Task.isCancelled else {
        guard !Task.isCancelled else { return nil }
        LampacPlaybackHistory.shared.record(.failed, key: candidate.playbackKey(id, season: season, episode: episode))
        continue
      }
      let remaining = candidates[(index + 1)...]
      let fallback = remaining.isEmpty ? nil : ExternalVideo.Fallback { report in
        await lampacVideo(remaining, server: server, id: id, title: title, titles: titles, year: year,
                          season: season, episode: episode, progress: report)
      }
      // «Не требуется» / «По умолчанию» is no voice: not shown, and not remembered over a real one.
      let voice = found.voice.flatMap { LampacVoiceLabel.isPlaceholder($0) ? nil : $0 }
      if let voice {
        VersionSourceMemory.recordVoice(voice, for: id)
        UserDefaults.standard.set(voice, forKey: Self.lampacVoiceKey)
      }
      var name = "\(candidate.name)"
      if let voice { name += " · \(voice)" }
      if let season, let episode { name = String(format: "S%02dE%02d", season, episode) + " · " + name }
      let path = found.url.path.lowercased()
      return ExternalVideo(titleID: id, titleName: title, name: name,
                           streamURL: found.url, userAgent: nil,
                           sourceKey: candidate.playbackKey(id, season: season, episode: episode),
                           isHLS: !path.hasSuffix(".mp4") && !path.hasSuffix(".mkv"), fallback: fallback,
                           subtitleFiles: subtitles(found.subtitles))
    }
    return nil
  }

  /// Walks one source's pages to a stream: the closest match when it isn't sure, the season,
  /// the remembered voice when offered, then the film's or the episode's file.
  private static func lampacStream(_ balancer: LampacBalancer, server: LampacServer, titleID: Int, titles: [String], year: Int,
                                   season: Int?, episode: Int?) async -> (url: URL, voice: String?, subtitles: [LampacSubtitle])? {
    let wantedVoice = VersionSourceMemory.voice(for: titleID)
      ?? UserDefaults.standard.string(forKey: Self.lampacVoiceKey)
    var url = balancer.url
    var switchedVoice = false
    for _ in 0..<5 {
      guard !Task.isCancelled, let page = try? await LampacClient.page(url, server: server) else { return nil }
      switch page {
      case .empty:
        return nil
      case let .similar(matches):
        guard let match = LampacTitleMatch.pick(matches, titles: titles, year: year)
        else { return nil }
        url = match.url
      case let .seasons(_, seasons):
        guard let season, let next = seasons.first(where: { $0.number == season }) else { return nil }
        url = next.url
      case let .movie(voices, files), let .episodes(voices, files):
        if !switchedVoice, let wantedVoice, let other = voices.first(where: { !$0.active && $0.name == wantedVoice }) {
          switchedVoice = true
          url = other.url
          continue
        }
        let activeVoice = voices.first(where: \.active)?.name
        var pool = files
        if let episode { pool = pool.filter { $0.episode == episode && ($0.season == nil || season == nil || $0.season == season) } }
        // A voice row on a film's page names its voice in `label`.
        let ordered = pool.filter { wantedVoice != nil && ($0.label == wantedVoice || $0.voiceName == wantedVoice) }
          + pool.filter { !(wantedVoice != nil && ($0.label == wantedVoice || $0.voiceName == wantedVoice)) }
        var dash: (URL, String?, [LampacSubtitle])?
        for file in ordered.prefix(3) {
          guard !Task.isCancelled else { return nil }
          if let (stream, subtitles) = await lampacPlayable(file, server: server) {
            let voice = episode == nil ? (file.label ?? activeVoice) : (activeVoice ?? file.voiceName)
            if stream.pathExtension.lowercased() != "mpd" { return (stream, voice, subtitles) }
            if dash == nil { dash = (stream, voice, subtitles) }
          }
        }
        return dash
      }
    }
    return nil
  }

  /// A higher quality may be DASH-only. Prefer a native rendition, keeping
  /// the manifest for an explicit external handoff if no alternative exists.
  static func lampacStreamURL(_ options: [URL]) -> URL? {
    let streams = options.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host != nil }
    return streams.first { $0.pathExtension.lowercased() != "mpd" } ?? streams.first
  }

  private static func lampacPlayable(_ file: LampacFile, server: LampacServer) async -> (URL, [LampacSubtitle])? {
    var options: [URL] = []
    var subtitles = file.subtitles
    switch file.method {
    case .link:
      return nil
    case .play:
      options = file.qualities.map(\.url) + [file.url]
    case .call:
      if let resolved = try? await LampacClient.resolve(file, server: server), resolved.method == .play {
        options = resolved.qualities.map(\.url) + [resolved.url]
        subtitles = resolved.subtitles
      }
      if let stream = file.stream { options.append(stream) }
    }
    return lampacStreamURL(options).map { (server.playable($0), subtitles) }
  }

  // MARK: A card's Play, without a page

  /// This model has no page: it was made to play one source (`RememberedSourcePlayback`),
  /// so knowing the title's ids does not send it asking every other one.
  @ObservationIgnored
  private var playsWithoutPage = false
  @ObservationIgnored
  private var lampacSearch: Task<Void, Never>?

  /// Finds this title in one source and nothing else. `kinoSeason`: the kino.pub season
  /// block of the episode to play, whose official numbers the sources go by.
  func prepareToPlay(from sourceID: String, kinoSeason: Int?) async {
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled else { return }
    playsWithoutPage = true
    usesTitleCard = false
    var asking = MediaIdentity(mediaItem: mediaItem)
    if asking.imdb == nil, let linked = await metadataService.linkedIdentity(for: asking) { asking = linked }
    identity = asking
    async let copy: Void = findCopy(on: sourceID, identity: asking)
    if let kinoSeason { await loadOfficialNumbers(asking, sourceID: sourceID, kinoSeason: kinoSeason) }
    await copy
    // The episode's numbers came with more of the title's ids.
    if MediaServers.sourceIDs.contains(sourceID), allServerTitles.isEmpty, currentServerIDs != serverIDs {
      await findCopy(on: sourceID, identity: asking)
    }
    if sourceID == "soap4me", canPlayFromSoap4me, let sid = externalMetadata.soap4meID {
      soap4meFiles = await metadataService.soap4meFiles(sid: sid)
    }
  }

  /// A place of the viewer's own server: its copy is known, nothing is looked up. The
  /// official schedule lines the episode up with kino.pub's, which keeps the resume point
  /// and the watched mark; a title kino.pub lacks needs it only for the episode after this
  /// one, so playing does not wait for it.
  func prepareToPlay(_ place: MediaServerPlace, on source: TVSource) async {
    playsWithoutPage = true
    usesTitleCard = false
    let known = MediaIdentity(mediaItem: mediaItem)
    let asking = external.map { known.withLinked(imdb: known.imdb, tmdb: $0.tmdbKey) } ?? known
    identity = asking
    let title = MediaServerTitle(source: source, itemIDs: [place.seriesID ?? place.itemID])
    guard let seriesID = place.seriesID, let season = place.season, let episode = place.episode else {
      setServerTitles([title])
      return
    }
    setServerTitles([MediaServerTitle(source: source, itemIDs: title.itemIDs,
                                      episodes: [MediaServerEpisode(season: season, episode: episode, itemID: place.itemID)])])
    // The rest of the series, for the next episode.
    trackPageTask { [weak self] in
      let episodes = await MediaServers.shared.episodes(ofSeries: seriesID, on: source)
      guard let self, episodes.contains(where: { $0.itemID == place.itemID }) else { return }
      self.setServerTitles([MediaServerTitle(source: source, itemIDs: title.itemIDs, episodes: episodes)])
    }
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled else { return }
    let schedule = trackPageTask { [weak self] in
      guard let self else { return }
      await self.loadOfficialMetadata(asking, sourceID: source.kind.rawValue)
      await self.ensureOfficialSeasonSchedule(season)
    }
    if external == nil { await schedule.value }
  }

  private func loadOfficialNumbers(_ identity: MediaIdentity, sourceID: String, kinoSeason: Int) async {
    await loadOfficialMetadata(identity, sourceID: sourceID)
    await ensureSeasonSchedule(kinoSeason)
  }

  private func loadOfficialMetadata(_ identity: MediaIdentity, sourceID: String) async {
    // soap4.me's id for the series comes with its scores.
    let sources: Set<MetadataSourceID> = sourceID == "soap4me" ? [.tmdb, .soap4me] : [.tmdb]
    var asking = identity
    var found = await metadataService.metadata(for: asking, only: sources, excluding: [], base: nil)
    // TMDB does not know this IMDb id; the worker may hold the TMDB id itself.
    if found.tmdbId == nil, asking.linkedTMDB == nil,
       let linked = await metadataService.linkedIdentity(for: asking), linked.linkedTMDB != nil {
      asking = linked
      self.identity = linked
      found = await metadataService.metadata(for: linked, only: sources, excluding: [], base: nil)
    }
    externalMetadata = found
    externalMetadataLoaded = true
  }

  private func findCopy(on sourceID: String, identity: MediaIdentity) async {
    switch sourceID {
    case "soap4me":
      // A series is found by its id (`loadOfficialNumbers`), a film through the owner's
      // worker by the title's ids; the viewer's own account wants soap4.me's film id.
      guard !identity.isSeries, Soap4meAccount.shared.isSignedIn else { return }
      watchOffers = await metadataService.whereToWatch?
        .offers(watchQuery(externalMetadata, identity: identity, country: requestedWatchCountry))
    case "filmix":
      filmixPost = await Self.findFilmix(identity)
      if filmixPost == nil { await findLampacCopy(on: sourceID, identity: identity) }
    case "vkvideo", "rutube":
      if identity.isSeries {
        onlineEpisodes = await Self.findOnlineEpisodes(identity)
      } else {
        await findLampacCopy(on: sourceID, identity: identity)
        if let server = LampacAccount.storedServer { await checkLampacOffers(server: server, key: identity.lampacKey) }
      }
    case _ where MediaServers.sourceIDs.contains(sourceID):
      guard let ids = currentServerIDs else { return }
      serverIDs = ids
      setServerTitles(await MediaServers.shared.titles(for: ids))
    default:
      await findLampacCopy(on: sourceID, identity: identity)
    }
  }

  /// Lampac names its sources one by one as it checks them: no need to wait past ours.
  private func findLampacCopy(on service: String, identity: MediaIdentity) async {
    guard let server = LampacAccount.storedServer, identity.year > 0 else { return }
    let query = Self.lampacQuery(identity, pages: ServiceCatalog.shared.lampacPages(catalogIDs))
    let search = trackPageTask { [weak self] in
      _ = try? await LampacClient.liveBalancers(for: query, server: server) { [weak self] found in
        guard let self else { return }
        self.lampacBalancers = Self.lampacOrdered(found.filter { VersionSourceMemory.lampacServiceID($0.id) == service })
        if !self.lampacBalancers.isEmpty { self.lampacSearch?.cancel() }
      }
    }
    lampacSearch = search
    await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
  }

  /// The film or episode (official numbering) from the source `prepareToPlay` found it in.
  func playCopy(from sourceID: String, season: Int? = nil, episode: Int? = nil) async -> ExternalVideo? {
#if DEBUG
    if let stream = DebugLaunch.fixtureSourceStream {
      return asTitle(ExternalVideo(titleID: mediaItem.id, titleName: mediaItem.displayTitle, name: sourceID,
                                   streamURL: stream, userAgent: nil, sourceKey: "\(sourceID)-fixture"),
                     season: season, episode: episode)
    }
#endif
    if sourceID == "soap4me" {
      guard let season, let episode else { return await soap4mePlayMovie() }
      // Only the episode soap4.me has, never another one.
      guard soap4meDefaultFile(season: season, episode: episode) != nil else { return nil }
      return await soap4mePlay(season: season, episode: episode)
    }
    if MediaServers.sourceIDs.contains(sourceID) {
      return await serverPlay(sourceID, season: season, episode: episode)
    }
    if sourceID == "filmix", filmixPost != nil {
      return await filmixPlay(season: season, episode: episode).video
    }
    if let season, let episode, onlineEpisodes != nil {
      return await onlinePlay(service: sourceID, season: season, episode: episode)
    }
    if sourceID == "vkvideo" || sourceID == "rutube" {
      guard season == nil, let offer = lampacOffers[sourceID] else { return nil }
      return await lampacPlay(offer: offer)
    }
    for balancer in lampacBalancers.prefix(3) {
      if let video = await lampacPlay(balancer: balancer, season: season, episode: episode) { return video }
    }
    return nil
  }

  private static let lampacVoiceKey = "lampacVoice"

  /// The Filmix voice last picked (any title), as `FilmixFile.voiceKey`.
  private static let filmixVoiceKey = "filmixVoice"

  /// The voice-over kind and quality last picked for soap4.me (any series).
  private static let soap4meTranslateKey = "soap4meTranslate"
  private static let soap4meQualityKey = "soap4meQuality"

  /// TMDB's posters for a season, to look through from the season card's menu.
  func seasonPosters(_ seasonNumber: Int) async -> [URL] {
    guard let identity else { return [] }
    return await metadataService.seasonPosters(for: identity, season: seasonNumber)
  }

  /// TMDB's page of one season (its number on TMDB), for the season's page and the Info
  /// popup's «Сезон» tab.
  func seasonDetails(_ seasonNumber: Int) async -> SeasonDetails? {
    guard let identity else { return nil }
    return await metadataService.seasonDetails(for: identity, season: seasonNumber,
                                               originalLanguage: externalMetadata.originalLanguage)
  }

  /// TMDB's frames of one episode (TMDB / TVmaze numbering), for its Info sheet.
  func episodeStills(season: Int, episode: Int) async -> [URL] {
    guard let identity else { return [] }
    return await metadataService.episodeStills(for: identity, season: season, episode: episode)
  }

  /// Loads official episodes for the visible kino.pub season first. Year-titled or
  /// unmapped blocks fall back to the remaining TMDB seasons only when that tab opens —
  /// opening a multi-season title used to fetch every season × two languages up front.
  func ensureSeasonSchedule(_ kinoSeasonNumber: Int) async {
    Logger.metadata.debug("TMDB schedule tab s\(kinoSeasonNumber)")
    await ensureEpisodeGrid(preferringKinoSeason: kinoSeasonNumber)
  }

  func ensureEpisodeGrid(preferringKinoSeason kinoSeasonNumber: Int? = nil) async {
    guard let identity, externalMetadataLoaded else { return }
    if !usesTitleCard, identity.imdb == nil, identity.linkedTMDB == nil { return }

    if usesTitleCard {
      guard !didLoadEpisodeGrid else { return }
      didLoadEpisodeGrid = true
      let episodes = externalMetadata.schedule.keys.sorted()
        .flatMap { externalMetadata.schedule[$0] ?? [] }
      loadedOfficialSeasonNumbers = Set(episodes.map(\.seasonNumber))
      officialEpisodes = episodes
      applyEpisodeGridLabels(episodes)
      return
    }

    let preferred = kinoSeasonNumber ?? mediaItem.seasons?.last?.number
    let toFetch = officialSeasonsToFetch(forKinoSeason: preferred)
    // Nothing new and we already painted once — keep what we have.
    if toFetch.isEmpty {
      if !didLoadEpisodeGrid {
        didLoadEpisodeGrid = true
        applyEpisodeGridLabels(officialEpisodes)
      }
      return
    }

    // Flat TMDB + Production groups: schedules already remapped on the title card —
    // do not re-fetch /season/1 absolute numbers (24→54 under S1).
    if externalMetadata.usesEpisodeGroupSeasons,
       !externalMetadata.episodeGroupSchedule.isEmpty {
      let fresh = toFetch.sorted().flatMap { externalMetadata.episodeGroupSchedule[$0] ?? [] }
      Logger.metadata.info(
        "TMDB episode groups kinopub=\(self.mediaItemId) seasons=\(toFetch.sorted()) eps=\(fresh.count)"
      )
      loadedOfficialSeasonNumbers.formUnion(toFetch)
      officialEpisodes = mergingOfficialEpisodes(officialEpisodes, fresh)
      didLoadEpisodeGrid = true
      applyEpisodeGridLabels(officialEpisodes)
      return
    }

    Logger.metadata.info(
      "TMDB episode grid kinopub=\(self.mediaItemId) fetch=\(toFetch.sorted()) prefer=\(preferred.map(String.init) ?? "nil")"
    )
    let fresh = await metadataService.episodeGrid(for: identity, seasons: Array(toFetch))
    // Nothing came (a failed fetch reads the same as an empty season): not recorded as
    // loaded, so the next ask for it (a rail drawn again) fetches it again.
    if !fresh.isEmpty || external == nil { loadedOfficialSeasonNumbers.formUnion(toFetch) }
    officialEpisodes = mergingOfficialEpisodes(officialEpisodes, fresh)
    didLoadEpisodeGrid = true
    applyEpisodeGridLabels(officialEpisodes)
    // A page built from TMDB has no Kinopub load to settle the grid: its first season does.
    if external != nil, !episodeGridSettled { episodeGridSettled = true }
  }

  /// TMDB's episodes of one TMDB season kino.pub does not have (the rail's stand-ins for
  /// «4–7»): asked by its own number, never mapped through a kino.pub block.
  func ensureOfficialSeasonSchedule(_ seasonNumber: Int) async {
    guard let identity, externalMetadataLoaded,
          !loadedOfficialSeasonNumbers.contains(seasonNumber),
          requestedOfficialSeasons.insert(seasonNumber).inserted else { return }
    defer { requestedOfficialSeasons.remove(seasonNumber) }
    if usesTitleCard {
      // The title card brings every season at once.
      await ensureEpisodeGrid()
      return
    }
    if identity.imdb == nil, identity.linkedTMDB == nil { return }
    let fresh: [EpisodeSchedule]
    if externalMetadata.usesEpisodeGroupSeasons, !externalMetadata.episodeGroupSchedule.isEmpty {
      fresh = externalMetadata.episodeGroupSchedule[seasonNumber] ?? []
    } else {
      fresh = await metadataService.episodeGrid(for: identity, seasons: [seasonNumber])
    }
    guard !fresh.isEmpty else { return }
    loadedOfficialSeasonNumbers.insert(seasonNumber)
    officialEpisodes = mergingOfficialEpisodes(officialEpisodes, fresh)
    applyEpisodeGridLabels(officialEpisodes)
  }

  /// TMDB season numbers still needed for this kino block. A mapped block loads one
  /// season. Unmapped / year-titled never loads every remaining summary — that was the
  /// 15-season hang on open (Sasha, 2026-11-14). Guess one season by episode count, or
  /// the same index when TMDB has it; otherwise wait for the next tab.
  private func officialSeasonsToFetch(forKinoSeason kinoNumber: Int?) -> Set<Int> {
    // TMDB's own seasons: the number is TMDB's.
    if external != nil {
      return Set([kinoNumber].compactMap { $0 }).subtracting(loadedOfficialSeasonNumbers)
    }
    var candidates: [Int] = []
    if let kinoNumber, let tmdb = tmdbSeasonNumber(forKinoSeason: kinoNumber) {
      candidates = [tmdb]
    } else if let kinoNumber {
      let summaries = externalMetadata.seasonSummaries.map {
        (number: $0.seasonNumber, episodeCount: $0.episodeCount)
      }
      let own = kinoSeason(for: kinoNumber).map { $0.titleSeasonNumber ?? $0.number } ?? kinoNumber
      if own > (summaries.map(\.number).max() ?? 0), SeriesFacts.isPastTMDB(mediaItem, externalMetadata) {
        // A season TMDB has not heard of: asked by its own number, and whichever source has
        // it answers (`MetadataService.schedule`), never a TMDB season of the same length.
        candidates = [own]
      } else {
        candidates = TMDBSeasonMatch.unmappedSeasonCandidates(
          kinoNumber: kinoNumber,
          kinoEpisodeCount: kinoSeason(for: kinoNumber)?.episodes.count,
          summaries: summaries)
      }
    }
    return Set(candidates).subtracting(loadedOfficialSeasonNumbers)
  }

  private func applyEpisodeGridLabels(_ episodes: [EpisodeSchedule]) {
    let alignment = KinoEpisodeGrid.alignment(seasons: mediaItem.seasons ?? [], official: episodes)
    var labels: [Int: Int] = [:]
    var byBlock: [Int: [EpisodeSchedule]] = [:]
    var claimed = Set<Int>()
    for season in mediaItem.seasons ?? [] {
      // Never write a year into Play / chip labels.
      if let shown = alignment.displaySeason(blockID: season.id, titledNumber: season.titleSeasonNumber),
         !Season.isCalendarYear(shown),
         claimed.insert(shown).inserted {
        labels[season.id] = shown
      } else {
        let fallback = KinoPubMediaMapping.seasonNumber(season)
        if claimed.insert(fallback).inserted {
          labels[season.id] = fallback
        }
      }
      let matched = Set(alignment.hits.filter { $0.kino.blockID == season.id }.map(\.official.season))
      guard matched.count == 1, let seasonNumber = matched.first else { continue }
      byBlock[season.number] = alignment.official
        .filter { $0.season == seasonNumber }
        .map(KinoEpisodeGrid.schedule)
    }
    KinoEpisodeGrid.rememberNames(seasons: mediaItem.seasons ?? [], official: episodes, alignment: alignment)
    seasonLabels = labels
    seasonSchedules = byBlock
    Logger.metadata.info(
      "TMDB episode grid result episodes=\(episodes.count) labels=\(labels.count) loaded=\(self.loadedOfficialSeasonNumbers.sorted())"
    )
  }

  private func mergingOfficialEpisodes(_ existing: [EpisodeSchedule],
                                       _ fresh: [EpisodeSchedule]) -> [EpisodeSchedule] {
    guard !existing.isEmpty else { return fresh }
    let answered = seasonsFromFacts.intersection(fresh.map(\.seasonNumber))
    if !answered.isEmpty {
      seasonsFromFacts.subtract(answered)
      return mergingOfficialEpisodes(existing.filter { !answered.contains($0.seasonNumber) }, fresh)
    }
    if replacesOfficialSeasons {
      let seasons = Set(fresh.map(\.seasonNumber))
      return existing.filter { !seasons.contains($0.seasonNumber) } + fresh
    }
    func key(_ episode: EpisodeSchedule) -> String {
      "\(episode.seasonNumber):\(episode.episodeNumber):\(episode.name ?? "")"
    }
    let refreshed = Set(fresh.map(key))
    return existing.filter { !refreshed.contains(key($0)) } + fresh
  }

  private func kinoSeason(for number: Int) -> Season? {
    mediaItem.seasons?.first(where: { $0.number == number })
  }

  /// The rule itself is `TMDBSeasonMatch`, shared with the player.
  private func tmdbSeasonNumber(forKinoSeason kinoNumber: Int) -> Int? {
    guard let kinoSeason = kinoSeason(for: kinoNumber) else { return nil }
    return TMDBSeasonMatch.tmdbSeason(
      kinoNumber: kinoNumber,
      titleNumber: kinoSeason.titleSeasonNumber,
      tmdbSeasons: Set(externalMetadata.seasonSummaries.map(\.seasonNumber)))
  }

  func schedule(for episode: Episode, in season: Season) -> EpisodeSchedule? {
    let alignment = KinoEpisodeGrid.alignment(seasons: mediaItem.seasons ?? [], official: officialEpisodes)
    guard let hit = alignment.hit(blockID: season.id, number: episode.number) else { return nil }
    var schedule = KinoEpisodeGrid.schedule(hit.official)
    // The grid's match carries TMDB's fields only: IMDb's and TVmaze's scores (laid over the official list)
    // comes from that row, for the hero's episode line.
    if let row = officialEpisodes.first(where: {
      $0.seasonNumber == schedule.seasonNumber && $0.episodeNumber == schedule.episodeNumber && $0.imdbRating != nil
    }) {
      schedule.imdbRating = row.imdbRating
      schedule.imdbVotes = row.imdbVotes
    }
    // TVmaze's score sits on the official rows too, often where IMDb has none.
    if schedule.tvmazeRating == nil, let row = officialEpisodes.first(where: {
      $0.seasonNumber == schedule.seasonNumber && $0.episodeNumber == schedule.episodeNumber && $0.tvmazeRating != nil
    }) {
      schedule.tvmazeRating = row.tvmazeRating
    }
    return schedule
  }

  /// Pictures and metadata cached for this title only. The catalog row stays.
  /// The hero reads ``localCacheEpoch`` and loads the pictures again.
  @MainActor
  /// The title's pictures changed (a pick elsewhere, or Change Images refreshing cards): the
  /// hero drops the URLs it latched when the page opened, which may carry an older `edit=`.
  func refreshArtwork() {
    heroURLs = [:]
    artworkEdit = Int64(Date().timeIntervalSince1970 * 1000)
    localCacheEpoch += 1
  }

  func resetLocalCache() async {
    // The hero's own URLs too: they were latched when the page opened and can differ
    // from the ones built from the loaded item (no IMDb id before it painted).
    Artwork.remove(urls: localImageURLs() + Array(heroURLs.values))
    heroURLs = [:]
    artworkEdit = Int64(Date().timeIntervalSince1970 * 1000)
    await MetadataCache.removeTitle(
      imdb: identity?.imdb,
      kinopoisk: mediaItem.kinopoisk,
      tmdbID: externalMetadata.tmdbId
    )
    TitlePageFactsStore.shared.remove(id: mediaItemId)
    // The worker title's ids («Перейти в») are kept six hours by the catalogue client.
    await metadataService.catalogTitles?.forget(kinopub: mediaItemId, tmdbKey: external?.tmdbKey)
    // A concert's music is keyed by its query, not a title id: drop it by name.
    if mediaItem.presentation.showsSetlist, let query = concertMusicQuery {
      await metadataService.concertMusic?.forget(query)
    }
    // The episodes on the rail stay while they are asked again, and every season the page
    // had loaded is asked again after the reload. They used to be wiped here and only the
    // season Play opens came back (none at all on a TMDB-only page): after Change Images the
    // rail stood with bare «1 серия» cards, no stills or names, until the page was opened
    // anew (Sasha 2026-12-21).
    let reloadSeasons = loadedOfficialSeasonNumbers
    let previousTMDB = externalMetadata.tmdbId
    didLoadEpisodeGrid = false
    loadedOfficialSeasonNumbers = []
    replacesOfficialSeasons = true
    localCacheEpoch += 1
    // What the page shows stays while it is asked again: the first, TMDB-only step of the
    // reload used to wipe every score but IMDb and TMDB and draw them anew (Sasha 2026-12-06,
    // after a Title IDs save). The full answer replaces it as usual.
    refreshingFrom = externalMetadata
    await loadExternalMetadata()
    refreshingFrom = nil
    // A relink to another TMDB title (Title IDs): nothing of the old title's episodes stays.
    if let previousTMDB, let now = externalMetadata.tmdbId, now != previousTMDB {
      let refreshed = loadedOfficialSeasonNumbers
      officialEpisodes = officialEpisodes.filter { refreshed.contains($0.seasonNumber) }
      applyEpisodeGridLabels(officialEpisodes)
    }
    for season in reloadSeasons.sorted() where !loadedOfficialSeasonNumbers.contains(season) {
      await ensureOfficialSeasonSchedule(season)
    }
    replacesOfficialSeasons = false
  }

  /// During ``resetLocalCache``: a season asked again replaces the copy already on the rail
  /// whole, rather than merging by name (a renamed episode would be there twice).
  @ObservationIgnored
  private var replacesOfficialSeasons = false

  /// The page's metadata before a reload (`resetLocalCache`) or from the last visit
  /// (`reopenFromMemory`), until the full answer replaces it.
  @ObservationIgnored
  private var refreshingFrom: TitleMetadata?

  /// `refreshingFrom` when it is about the same title as `meta`: a relink to another TMDB
  /// title keeps nothing of the old one (its episode groups and seasons would stand in for
  /// the new match's).
  private func previousCopy(for meta: TitleMetadata) -> TitleMetadata? {
    guard let previous = refreshingFrom,
          meta.tmdbId == nil || previous.tmdbId == nil || meta.tmdbId == previous.tmdbId else { return nil }
    return previous
  }

  /// A reload's partial step with what the page already showed under it, so scores and
  /// sections update in place rather than vanish and come back.
  private func interim(_ meta: TitleMetadata) -> TitleMetadata {
    guard var previous = previousCopy(for: meta) else { return meta }
    var meta = meta
    // The people as they stood, whole: matching two copies of one cast by name on every
    // step costs time and changes nothing.
    if !previous.cast.isEmpty { meta.cast = previous.cast }
    if !previous.crew.isEmpty { meta.crew = previous.crew }
    previous.cast = []
    previous.crew = []
    // These two add up instead of filling: a source that answered again speaks for itself.
    let logged = Set(meta.debugLog.map(\.source))
    previous.debugLog.removeAll { logged.contains($0.source) }
    let answered = Set(meta.fragments.map(\.source))
    previous.fragments.removeAll { answered.contains($0.source) }
    meta.merge(previous)
    return meta
  }

  /// The full answer, with the last copy's part of every source that failed or timed out
  /// this time: a score already on the page does not leave because its site was slow.
  private func settled(_ meta: TitleMetadata) -> TitleMetadata {
    defer { refreshingFrom = nil }
    guard let previous = previousCopy(for: meta) else { return meta }
    var meta = meta
    for (source, part) in previous.parts.sorted(by: { $0.key.rawValue < $1.key.rawValue })
    where meta.parts[source] == nil {
      meta.merge(part)
      meta.parts[source] = part
    }
    return meta
  }

  // MARK: - The last visit

  /// The page opened on its last visit's copy: its scores do not count up from zero again.
  private(set) var wasReopened = false
  /// Outside scores of the episode Play opens, for the hero's line.
  private(set) var heroEpisodeScores: HeroEpisodeScores? {
    get { hero.heroEpisodeScores }
    set { hero.heroEpisodeScores = newValue }
  }

  /// A site that did not answer this time keeps the score it gave this episode before.
  func noteHeroEpisodeScores(_ extras: [MediaScores.Extra], of schedule: EpisodeSchedule) {
    let missing = (heroEpisodeScores?.extras(for: schedule) ?? [])
      .filter { old in !extras.contains { $0.source == old.source } }
    let scores = HeroEpisodeScores(season: schedule.seasonNumber, episode: schedule.episodeNumber,
                                   extras: (extras + missing).sorted { $0.source.rawValue < $1.source.rawValue })
    if scores != heroEpisodeScores { heroEpisodeScores = scores }
  }

  /// The page opened on something kept of it (`TitlePageMemory`, `TitlePageFacts`): its logo
  /// stands on the first frame instead of arriving.
  private(set) var opensOnKnownPage = false
  /// Set by `reopenFromMemory`, read once by `fetchData`.
  @ObservationIgnored
  private var reopenedFromMemory = false
  @ObservationIgnored
  private var shelvesFromMemory = false
  @ObservationIgnored
  private var keepsSourceTrailers = false
  /// When what this page took from a recent visit without asking again was first kept: its
  /// age goes on through every reopening.
  @ObservationIgnored
  private var recentPartsKeptAt: Date?

  /// Sources asked for this page now: a copy made with other ones (a source switched off in
  /// Settings since) is not drawn.
  private var memoryContext: TitlePageCopy.Context {
    .init(sources: DetailsEnrichmentPreferences.metadataFetchingEnabled ? metadataService.configuredSourceIDs : [],
          usesTitleCard: usesTitleCard)
  }

  /// Keeps what the page shows for the next visit (`TitlePageMemory`): once its metadata is
  /// whole, and when the page leaves its stack.
  func remember() {
    keepFacts()
    guard externalMetadata.tmdbId != nil, !externalMetadata.parts.isEmpty else { return }
    var copy = TitlePageCopy(context: memoryContext, metadata: externalMetadata)
    if let recentPartsKeptAt { copy.keptAt = recentPartsKeptAt }
    copy.catalogIDs = catalogIDs
    copy.catalogRejected = catalogRejected
    copy.officialEpisodes = officialEpisodes
    copy.officialSeasons = loadedOfficialSeasonNumbers
    copy.seasonLabels = seasonLabels
    copy.seasonSchedules = seasonSchedules
    copy.episodeGridSettled = episodeGridSettled
    copy.sourceTrailers = sourceTrailers
    copy.heroEpisodeScores = heroEpisodeScores
    copy.videoCandidates = videoCandidates
    copy.videoChecked = videoChecked
    copy.videoAvailable = videoAvailable
    copy.videoTVOE = videoTVOE
    copy.videosPlace = videosPlace
    copy.characters = characters
    copy.titleLists = titleLists
    copy.concertMusic = concertMusic
    copy.concertMusicSettled = concertMusicSettled
    copy.albumRating = appliedAlbumRating
    copy.skipPreview = skipPreview
    copy.watchOffers = watchOffers
    copy.watchOffersAsked = watchOffersAsked
    copy.watchCountry = watchCountry
    copy.kinoPubCatalogID = kinoPubCatalogID
    copy.soap4meFiles = soap4meFiles
    copy.likeCount = likeCount
    copy.dislikeCount = dislikeCount
    // Whole only: a shelf that failed or was still out is asked again on the next visit.
    if external == nil, itemLoaded, !kinopubDetailsMissing, similarLoaded, collectionsLoaded,
       moreFromDirectorLoaded, moreWithActorLoaded, !relatedRows.isEmpty {
      copy.shelves = .init(similar: similarItems, director: moreFromDirector, actor: moreWithActor,
                           collections: collectionShelves, awards: collectionAwards,
                           genre: moreInGenre, genreTitle: moreInGenreTitle, genreIDs: moreInGenreGenreIDs)
    }
    TitlePageMemory.shared.keep(copy, id: mediaItemId)
  }

  private var factsContext: TitlePageFacts.Context {
    .init(sources: memoryContext.sources, usesTitleCard: usesTitleCard, language: TitleImageRoute.appLanguage)
  }

  /// The part of the page its first frame depends on, for the next launch (`TitlePageFacts`).
  private func keepFacts() {
    guard external == nil, itemLoaded, externalMetadata.tmdbId != nil else { return }
    var facts = TitlePageFacts(context: factsContext)
    facts.folderIDs = folderIDsContainingItem
    facts.tmdbID = externalMetadata.tmdbId
    facts.status = externalMetadata.status
    facts.ageRating = externalMetadata.ageRating
    facts.tmdbRating = externalMetadata.tmdbRating
    facts.tmdbVotes = externalMetadata.tmdbVotes
    facts.ratings = externalMetadata.externalRatings.filter { $0 != appliedAlbumRating }
    facts.seasons = externalMetadata.seasonSummaries
    facts.seriesType = externalMetadata.seriesType
    facts.inProduction = externalMetadata.inProduction
    facts.numberOfSeasons = externalMetadata.numberOfSeasons
    facts.numberOfEpisodes = externalMetadata.numberOfEpisodes
    facts.firstAirDate = externalMetadata.firstAirDate
    facts.lastAirDate = externalMetadata.lastAirDate
    facts.nextEpisode = externalMetadata.nextEpisode
    facts.lastEpisode = externalMetadata.lastEpisode
    facts.announcedSeasons = externalMetadata.announcedSeasons
    facts.relayedIMDbRating = externalMetadata.relayedIMDbRating
    facts.relayedIMDbVotes = externalMetadata.relayedIMDbVotes
    facts.relayedKinopoiskRating = externalMetadata.relayedKinopoiskRating
    facts.relayedKinopoiskVotes = externalMetadata.relayedKinopoiskVotes
    if let season = primaryEpisodeSchedule?.seasonNumber ?? officialEpisodes.last?.seasonNumber {
      let episodes = officialEpisodes.filter { $0.seasonNumber == season }
      if episodes.count <= TitlePageFacts.maximumEpisodes { facts.episodes = episodes }
    }
    facts.heroEpisodeScores = heroEpisodeScores
    TitlePageFactsStore.shared.save(facts, id: mediaItemId)
  }

  /// No copy of the page in this session: what is on disk of it. Nothing counts as loaded,
  /// every source is asked as on a first visit.
  private func openOnFacts() {
    guard external == nil, let facts = TitlePageFactsStore.shared.facts(id: mediaItemId) else { return }
    // Bookmarks are the account's, whatever the sources.
    if BookmarkMembershipStore.shared.knownFolderIDs(for: mediaItemId) == nil,
       !hasPaintedItem || mediaItem.bookmarks == nil {
      folderIDsContainingItem = facts.folderIDs
    }
    guard facts.context == factsContext, !facts.context.sources.isEmpty else { return }
    opensOnKnownPage = true
    wasReopened = !facts.ratings.isEmpty
    seedFromKeptCopy()
    var meta = externalMetadata
    meta.tmdbId = facts.tmdbID
    meta.status = facts.status
    meta.ageRating = facts.ageRating
    meta.tmdbRating = facts.tmdbRating
    meta.tmdbVotes = facts.tmdbVotes
    meta.externalRatings = facts.ratings
    meta.seasonSummaries = facts.seasons
    meta.seriesType = facts.seriesType
    meta.inProduction = facts.inProduction
    meta.numberOfSeasons = facts.numberOfSeasons
    meta.numberOfEpisodes = facts.numberOfEpisodes
    meta.firstAirDate = facts.firstAirDate
    meta.lastAirDate = facts.lastAirDate
    meta.nextEpisode = facts.nextEpisode
    meta.lastEpisode = facts.lastEpisode
    meta.announcedSeasons = facts.announcedSeasons
    meta.relayedIMDbRating = facts.relayedIMDbRating
    meta.relayedIMDbVotes = facts.relayedIMDbVotes
    meta.relayedKinopoiskRating = facts.relayedKinopoiskRating
    meta.relayedKinopoiskVotes = facts.relayedKinopoiskVotes
    externalMetadata = meta
    refreshingFrom = meta
    heroEpisodeScores = facts.heroEpisodeScores
    if !facts.episodes.isEmpty {
      officialEpisodes = facts.episodes
      seasonsFromFacts = Set(facts.episodes.map(\.seasonNumber))
      applyEpisodeGridLabels(facts.episodes)
    }
  }

  /// Seasons of `officialEpisodes` that are `TitlePageFacts`' copy: the answer replaces them
  /// whole (a renamed episode would be there twice).
  @ObservationIgnored
  private var seasonsFromFacts = Set<Int>()

  /// A title opened again: the page draws what the last visit had from its first frame,
  /// and the sources, asked again as always, update it in place (Sasha, 2026-12-23: «каждый
  /// раз оценки заново появляются хотя только что же их получал»). Each source's answer was
  /// cached all along, but a new page started empty and drew them only at its early step,
  /// two seconds in, or once the slowest source was done.
  ///
  /// Called right after the model is made for a page, before anything observes it.
  func reopenFromMemory(now: Date = Date()) {
    guard let copy = TitlePageMemory.shared.copy(id: mediaItemId), copy.context == memoryContext else {
      openOnFacts()
      return
    }
    opensOnKnownPage = true
    catalogIDs = copy.catalogIDs
    catalogRejected = copy.catalogRejected
    if let external {
      showExternalTitle(copy.metadata, external: external, imdb: copy.metadata.linkedIMDb)
    } else {
      externalMetadata = copy.metadata
      seedFromKeptCopy()
      likeCount = copy.likeCount
      dislikeCount = copy.dislikeCount
    }
    refreshingFrom = copy.metadata
    externalMetadataLoaded = true
    heroEpisodeScores = copy.heroEpisodeScores
    reopenedFromMemory = true
    wasReopened = !copy.metadata.externalRatings.isEmpty
    Logger.metadata.info("title reopened kinopub=\(self.mediaItemId) scores=\(copy.metadata.externalRatings.count) age=\(Int(now.timeIntervalSince(copy.keptAt))) s")
#if !os(tvOS)
    // The videos of any visit: the rows under them stand in their place from the first frame.
    restoreVideos(from: copy)
#endif
    // The rest is not asked of every source again by itself, or changes with the day (a new
    // episode, a service that dropped the title): only from a recent visit.
    guard now.timeIntervalSince(copy.keptAt) < TitlePageMemory.recent else { return }
    recentPartsKeptAt = copy.keptAt
    officialEpisodes = copy.officialEpisodes
    loadedOfficialSeasonNumbers = copy.officialSeasons
    seasonLabels = copy.seasonLabels
    seasonSchedules = copy.seasonSchedules
    episodeGridSettled = copy.episodeGridSettled
#if os(tvOS)
    restoreVideos(from: copy)
#endif
    characters = copy.characters
    titleLists = copy.titleLists
    titleListsID = copy.metadata.tmdbId
    concertMusic = copy.concertMusic
    concertMusicSettled = copy.concertMusicSettled
    appliedAlbumRating = copy.albumRating
    skipPreview = copy.skipPreview
    kinoPubCatalogID = copy.kinoPubCatalogID
    soap4meFiles = copy.soap4meFiles
    if copy.watchCountry == requestedWatchCountry, WhereToWatchPreferences.isEnabled || external != nil {
      watchOffersAsked = copy.watchOffersAsked
      watchCountry = copy.watchCountry
      watchOffers = copy.watchOffers
      // The services hidden in Settings since then.
      if watchOffersAsked != nil { watchOffers = composedWatchOffers() }
    }
    if let shelves = copy.shelves {
      similarItems = shelves.similar
      moreFromDirector = shelves.director
      moreWithActor = shelves.actor
      collectionShelves = shelves.collections
      collectionAwards = shelves.awards
      moreInGenre = shelves.genre
      moreInGenreTitle = shelves.genreTitle
      moreInGenreGenreIDs = shelves.genreIDs
      similarLoaded = true
      collectionsLoaded = true
      moreFromDirectorLoaded = true
      moreWithActorLoaded = true
      shelvesFromMemory = true
    }
  }

  @MainActor
  private func localImageURLs() -> [URL] {
    var urls: [URL] = []
    func add(_ string: String) {
      let resolved = CoverArtwork.resolve(url: string, kinopoiskID: mediaItem.kinopoisk)
      if let url = URL(string: resolved) { urls.append(url) }
      if resolved != string, let original = URL(string: string) { urls.append(original) }
    }
    for raw in [mediaItem.posters.small, mediaItem.posters.medium, mediaItem.posters.big,
                mediaItem.posters.wide, mediaItem.posters.wideURL] {
      if let raw, !raw.isEmpty { add(raw) }
    }
    for season in mediaItem.seasons ?? [] {
      for episode in season.episodes where !episode.thumbnail.isEmpty {
        add(episode.thumbnail)
      }
    }
    for video in mediaItem.videos ?? [] where !video.thumbnail.isEmpty {
      add(video.thumbnail)
    }
    let images = metadataService.images
    let artist = Self.concertArtist(of: mediaItem)
    if let logo = images.logo(kinopubID: mediaItem.id, imdb: mediaItem.imdb, width: ArtworkPixelWidth.logo,
                              artist: artist) {
      urls.append(logo)
    }
    if let backdrop = images.backdrop(kinopubID: mediaItem.id, imdb: mediaItem.imdb,
                                      width: ArtworkPixelWidth.backdrop, artist: artist) {
      urls.append(backdrop)
    }
    if let logo = externalMetadata.titleLogoURL { urls.append(logo) }
    if let poster = externalMetadata.artwork.poster { urls.append(poster) }
    if let backdrop = externalMetadata.backdropURL { urls.append(backdrop) }
    for member in externalMetadata.cast {
      if let photo = member.photo { urls.append(photo) }
    }
    for still in externalMetadata.stills {
      urls.append(still.url)
      if let preview = still.previewURL { urls.append(preview) }
    }
    for episodes in seasonSchedules.values {
      for episode in episodes {
        if let still = episode.still { urls.append(still) }
      }
    }
    return urls
  }

#if DEBUG
  /// `-PIRATICDetailFixture`: the stand-in TMDB card and episode dates, synchronously,
  /// so Follow can be the page's `defaultFocus` on the first paint. The usual
  /// `loadExternalMetadata` Task answers after Play already has focus, and the
  /// reclaim loops that used to move it were removed (Sasha, 2026-12-01).
  @discardableResult
  private func applyLaunchedDetailFixtureMetadata() -> Bool {
    guard DebugLaunch.slowMetadata == nil,
          let fixture = DetailFixture.launched, fixture.itemID == mediaItemId,
          mediaItem.id == fixture.itemID else { return false }
    identity = MediaIdentity(mediaItem: mediaItem)
    var meta = fixture.metadata
    let episodes = fixture.allSchedules
    if !episodes.isEmpty {
      var bySeason: [Int: [EpisodeSchedule]] = [:]
      for episode in episodes {
        bySeason[episode.seasonNumber, default: []].append(episode)
      }
      meta.schedule = bySeason
      officialEpisodes = episodes
      loadedOfficialSeasonNumbers = Set(episodes.map(\.seasonNumber))
      didLoadEpisodeGrid = true
      applyEpisodeGridLabels(episodes)
    }
    externalMetadata = meta
    externalMetadataLoaded = true
    episodeGridSettled = true
    return true
  }
#endif

  private func loadExternalMetadata(aheadOfKinopub: Bool = false) async {
    metadataLoadGeneration += 1
    let generation = metadataLoadGeneration
    // A reopened page keeps the last visit's until the characters answer again: without
    // them the rail's candidates would change, and its cards would go and come back.
    if !keepsSourceTrailers { sourceTrailers = [] }
    keepsSourceTrailers = false
    videoCandidatesKnown = false
    videoTVOEKnown = false
    earlyMetadata = nil
    let started = ContinuousClock().now
    defer {
      if generation == metadataLoadGeneration {
        externalMetadataLoaded = true
        // Over before it could ask for videos (no ids, metadata off): there are none.
        if !videoCandidatesKnown {
          videoCandidatesKnown = true
          videoTVOEKnown = true
#if !os(tvOS)
          // Kept from the pass before, whose check of them a reload stopped: checked again.
          probeTitlePageVideosIfNeeded(generation: generation)
#endif
        }
        updateVideosPlace()
      }
    }
#if DEBUG
    if applyLaunchedDetailFixtureMetadata() { return }
#endif
    seedWatchSearch()
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled else {
      Logger.metadata.info("metadata skip kinopub=\(self.mediaItemId): Settings › Details off")
      concertMusicSettled = true
      return
    }
    // Needs only kino.pub's own fields, so it does not wait for the other sources. Off with
    // Settings › Details, like every other outside source.
    trackPageTask { [weak self] in await self?.loadConcertMusic(generation: generation) }
    trackPageTask { [weak self] in await self?.loadCatalogIDs(generation: generation) }
#if !os(tvOS)
    // Side by side with TMDB, not after it: the rows under the rail wait for both
    // (`videosPlace`). `checkTitlePageVideos` joins this ask.
    trackPageTask(.load) { [weak self] in _ = await self?.tvoeTrailers() }
#endif
    guard let identity else {
      Logger.metadata.info("metadata skip kinopub=\(self.mediaItemId): no identity")
      return
    }
    if let external {
      await loadExternalTitleMetadata(identity, external: external, generation: generation, started: started)
      return
    }
    // A film's skip times need nothing from the other sources (only an episode needs the
    // official numbering below), so the card no longer waits for the slowest of them
    // (Sasha, 2026-12-13: «Главы и сегменты» span on a film for the whole page load).
    // Ahead of Кинопаб a film asks from its card; a series only from a kept copy that has
    // its seasons (`knowsKinopubShape`), else the Play episode is not known yet.
    let skipPreviewWaitsForGrid = mediaItem.primaryEpisode != nil
    if !skipPreviewWaitsForGrid, !aheadOfKinopub || knowsKinopubShape {
      trackPageTask { [weak self] in await self?.loadSkipPreview(generation: generation) }
    }
    var meta: TitleMetadata
    if usesTitleCard {
      Logger.metadata.info("title card fetch kinopub=\(self.mediaItemId)")
      meta = await metadataService.titleCardMetadata(for: identity)
    } else {
      do {
        // From kino.pub's own ids each time, so a relink in Title IDs is read again.
        var asking = MediaIdentity(mediaItem: mediaItem)
        if asking.imdb == nil, let linked = await metadataService.linkedIdentity(for: asking) {
          asking = linked
        }
        guard asking.imdb != nil || asking.linkedTMDB != nil else {
          Logger.metadata.info("TMDB skip kinopub=\(self.mediaItemId): no imdb id, nothing linked")
          return
        }
        Logger.metadata.info(
          "TMDB metadata fetch kinopub=\(self.mediaItemId) imdb=\(asking.imdb ?? "nil") linked=\(asking.linkedTMDB ?? "nil") series=\(asking.isSeries) title=\(asking.title)"
        )
        var found = await stagedMetadata(for: asking, generation: generation)
        // TMDB does not know this IMDb id; the worker may hold the TMDB id itself.
        if found.tmdbId == nil, asking.linkedTMDB == nil,
           let linked = await metadataService.linkedIdentity(for: asking), linked.linkedTMDB != nil {
          asking = linked
          found = await stagedMetadata(for: linked, generation: generation)
        }
        guard generation == metadataLoadGeneration else { return }
        // Asked from the card, answered after the details: the details' own fields
        // (runtime, titles) stay, with what the worker linked.
        self.identity = MediaIdentity(mediaItem: mediaItem).withLinked(imdb: asking.imdb, tmdb: asking.linkedTMDB)
        if (mediaItem.imdb ?? 0) <= 0 { found.linkedIMDb = asking.imdb }
        meta = found
      }
    }
    guard generation == metadataLoadGeneration else { return }
    let early = earlyMetadata
    // When the page was drawn from the early step: the stragglers after it held nothing.
    let drawnMilliseconds = early == nil ? nil : earlyDrawnMilliseconds
    earlyMetadata = nil
    meta = settled(meta)
    externalMetadata = withConcertRatings(meta)
    remember()
    // Drawn early already: only what the late sources changed is asked again.
    if early == nil || early?.trailers != meta.trailers {
      checkTitlePageVideos(meta, generation: generation)
    }
    if early == nil || early?.tmdbId != meta.tmdbId {
      trackPageTask { [weak self, meta] in await self?.loadWatchOffers(meta, generation: generation) }
    }
    trackPageTask { [weak self, meta] in await self?.loadCharacters(meta, generation: generation) }
    trackPageTask { [weak self, meta] in await self?.loadTitleLists(meta, generation: generation) }
    externalMetadataLoaded = true
    var times = metadataPathMilliseconds
    times[usesTitleCard] = MetadataTiming.milliseconds(since: started)
    metadataPathMilliseconds = times
    let resultLine = "metadata result path=\(self.usesTitleCard ? "v2" : "tmdb") kinopub=\(self.mediaItemId) ms=\(times[self.usesTitleCard] ?? -1) tmdbId=\(meta.tmdbId.map(String.init) ?? "nil") cast=\(meta.cast.count) photos=\(meta.cast.filter { $0.photo != nil }.count) drawn=\(drawnMilliseconds.map(String.init) ?? "end") logo=\(self.heroLogoURL?.absoluteString ?? "nil") next=\(meta.nextEpisode.map { "S\($0.seasonNumber)E\($0.episodeNumber)" } ?? "nil") status=\(meta.status ?? "nil")"
    // `logo=` is the hero's own picture (the worker's sized route), not TMDB's w500 copy.
    if (drawnMilliseconds ?? times[usesTitleCard] ?? 0) >= MetadataService.slowLoadMilliseconds {
      // An error, so a slow page stands out in Xcode's console; «metadata SLOW» or
      // «metadata timing» above says which source held it.
      Logger.metadata.error("\(resultLine, privacy: .public) SLOW")
    } else {
      Logger.metadata.info("\(resultLine, privacy: .public)")
    }
    // A series ahead of Кинопаб with no kept copy: which season Play opens is Кинопаб's
    // word, but TMDB's latest season is ours to ask now; the rest once the details are in
    // (`loadExternalMetadataAfterKinopub`).
    if aheadOfKinopub, !knowsKinopubShape {
      if mediaItem.isEpisodic,
         let latest = meta.seasonSummaries.map(\.seasonNumber).filter({ $0 > 0 }).max() {
        await ensureOfficialSeasonSchedule(latest)
      }
      return
    }
    // Visible / continue-target season only — not every TMDB season on first open
    // (eager 168KB did not help lag; Sasha, 2026-11-14). Prefer what Play opens.
    let prefer = mediaItem.primaryEpisode?.season.number
      ?? mediaItem.seasons?.first?.number
    if let prefer {
      await ensureSeasonSchedule(prefer)
    }
    // After the grid: the skip times ask in the official numbering, from the same cached calls.
    // Nothing plays on a title kino.pub does not have.
    guard external == nil, skipPreviewWaitsForGrid else { return }
    await loadSkipPreview(generation: generation)
  }

  private func loadSkipPreview(generation: Int) async {
    let preview = await SkipSegmentsPreview.load(for: mediaItem, service: metadataService)
    guard generation == metadataLoadGeneration else { return }
    skipPreview = preview
  }

  /// What the early step drew, while the late sources are still out; nil otherwise.
  @ObservationIgnored
  private var earlyMetadata: TitleMetadata?

  /// How long a kino.pub title page waits for all its sources before it draws what is in
  /// and lets the rest join (MetadataService's early step). TMDB must be in either way.
  private static let metadataEarlyAfter: Double = 2

  /// Every source for a kino.pub title: what answered within `metadataEarlyAfter`, then
  /// each source as it answers (at most one draw a second), then everything. One slow
  /// source (douban 5.4 s, yandex 1.9 s, criticsLive 2.7 s on an iPad, 2026-12-02) held the
  /// whole page; with two steps only, a rating that came at 2.1 s waited for the slowest
  /// source (up to 15 s) — the live ratings, cached by the worker, looked late on every page
  /// (Sasha 2026-12-20).
  private func stagedMetadata(for asking: MediaIdentity, generation: Int) async -> TitleMetadata {
    let began = ContinuousClock.now
    earlyDrawnMilliseconds = nil
    return await metadataService.metadata(
      for: asking, only: nil, excluding: [], base: nil,
      earlyAfter: Self.metadataEarlyAfter, earlyNeeds: [.tmdb],
      onNeeds: { [weak self] tmdb in await self?.noteVideos(of: tmdb, generation: generation) },
      onEarly: { [weak self] early in
        let drawn = MetadataTiming.milliseconds(since: began)
        await self?.showEarlyMetadata(early, asking: asking, generation: generation, drawnMilliseconds: drawn)
      },
      onProgress: { [weak self] progress in
        await self?.showProgressMetadata(progress, asking: asking, generation: generation)
      }
    )
  }

  /// When `showEarlyMetadata` drew the page, for the result line.
  @ObservationIgnored
  private var earlyDrawnMilliseconds: Int?

  /// TMDB answered: the videos are known now, not at the early step two seconds in. Until
  /// then the rows under their rail wait (`videosPlace`).
  private func noteVideos(of tmdb: TitleMetadata, generation: Int) {
#if !os(tvOS)
    // Without a match the caller asks again by the worker's ids.
    guard tmdb.tmdbId != nil else { return }
    checkTitlePageVideos(tmdb, generation: generation)
#endif
  }

  private func showEarlyMetadata(_ early: TitleMetadata, asking: MediaIdentity, generation: Int,
                                 drawnMilliseconds: Int) {
    // Without TMDB the caller asks again by the worker's ids; nothing to draw yet.
    guard generation == metadataLoadGeneration, early.tmdbId != nil else { return }
    earlyDrawnMilliseconds = drawnMilliseconds
    var early = early
    identity = asking
    if (mediaItem.imdb ?? 0) <= 0 { early.linkedIMDb = asking.imdb }
    early = interim(early)
    earlyMetadata = early
    externalMetadata = withConcertRatings(early)
    externalMetadataLoaded = true
    checkTitlePageVideos(early, generation: generation)
    trackPageTask { [weak self, early] in await self?.loadWatchOffers(early, generation: generation) }
    let prefer = mediaItem.primaryEpisode?.season.number ?? mediaItem.seasons?.first?.number
    if let prefer {
      trackPageTask { [weak self] in await self?.ensureSeasonSchedule(prefer) }
    }
  }

  /// A source that answered after the early step, drawn over it at once: the ratings row
  /// and the hero take each live score as it comes. Only the metadata changes; the early
  /// step's side asks (videos, «Где смотреть», the season) stay as they were, and the final
  /// result redoes what the late sources changed.
  private func showProgressMetadata(_ progress: TitleMetadata, asking: MediaIdentity, generation: Int) {
    // Nothing drawn early (no TMDB yet): the caller may ask again by the worker's ids.
    guard generation == metadataLoadGeneration, earlyMetadata != nil, progress.tmdbId != nil else { return }
    var progress = progress
    if (mediaItem.imdb ?? 0) <= 0 { progress.linkedIMDb = asking.imdb }
    externalMetadata = withConcertRatings(interim(progress))
  }

  /// «Где смотреть» again after its country changed (the header's menu, Settings).
  func reloadWatchOffers() {
    guard watchCountry != requestedWatchCountry, externalMetadataLoaded else {
      // Back on the country on screen: the request for the other one no longer matters.
      if watchCountry == requestedWatchCountry { watchOffersLoading = false }
      return
    }
    watchCountryChanged = true
    let meta = externalMetadata
    let generation = metadataLoadGeneration
    trackPageTask { [weak self] in await self?.loadWatchOffers(meta, generation: generation) }
  }

  /// Settings' country changed (the section header's menu, the popup's country heading).
  func storedWatchCountryChanged() {
    reloadWatchOffers()
  }

  /// The «Где смотреть» popup is opening: the world's services and VK Видео's and Rutube's
  /// live search, each asked once for this page.
  func prepareWhereToWatch() {
    loadWorldWatchOffers()
    searchOnline()
  }

  private func loadWorldWatchOffers() {
    let generation = metadataLoadGeneration
    guard !isUnreleased, let client = metadataService.whereToWatch, let identity else { return }
    let asked = "\(generation)|\(identity.kinopoisk ?? 0)"
    guard worldWatchAsked != asked else { return }
    worldWatchAsked = asked
    let world = WhereToWatchPreferences.allCountries
    let country = WhereToWatchPreferences.country
    var query = watchQuery(externalMetadata, identity: identity, country: world)
    // The chosen country's services lead the worker's order too.
    query.near = country == world ? WhereToWatchPreferences.near(for: world) : country
    let feed = whereToWatchFeed
    // The page's row already holds the whole world's answer (Settings: «Весь мир»): the popup
    // lists exactly that, at once, never asks it again (Sasha 2026-12-22: «почему тут разные
    // списки?»).
    if watchCountry == world, watchOffersAsked?.country == world, let offers = watchOffers {
      feed.offers = offers
      feed.loading = false
      return
    }
    feed.loading = true
    // What the page already has stands while the world is asked: its services and VK Видео's
    // and Rutube's searches (a title the worker has not cached yet takes ~40 s).
    if feed.offers == nil {
      let seed = watchOffers ?? watchSearchOffers(country: world)
      if !seed.isEmpty { feed.offers = seed }
    }
    trackPageTask { [weak self] in
      await client.refreshServices()
      let found = await client.offers(query)
      // A later ask (the Kinopoisk id came) answers instead.
      guard let self, generation == self.metadataLoadGeneration, self.worldWatchAsked == asked else { return }
      feed.loading = false
      var offers = self.withServicePages(found ?? [], query: query, series: identity.isSeries)
      let known = Set(offers.map(\.provider.id))
      offers += self.watchSearchOffers(country: world).filter { !known.contains($0.provider.id) }
      feed.offers = WhereToWatchPreferences.ordered(offers.excluding(WhereToWatchPreferences.hiddenProviders))
    }
  }

  /// VK Видео and Rutube searched for this title, each row's line «Ищу…» until it answers.
  private func searchOnline() {
    guard let identity else { return }
    let title = mediaItem.localizedTitle.isEmpty ? identity.title : mediaItem.localizedTitle
    let key = "\(identity.isSeries)|\(title)|\(identity.year)"
    guard onlineSearchKey != key else { return }
    onlineSearchKey = key
    whereToWatchFeed.keepsSearchCards = isConcert
    whereToWatchFeed.online = OnlineSearch.checking
    let original = identity.originalTitle.isEmpty ? nil : identity.originalTitle
    let year = identity.year > 0 ? identity.year : nil
    let runtime = identity.runtimeMinutes ?? externalMetadata.runtime
    trackPageTask { [weak self] in
      let states = await OnlineSearch.states(series: identity.isSeries, title: title, original: original,
                                             year: year, runtime: runtime)
      guard let self, self.onlineSearchKey == key else { return }
      self.whereToWatchFeed.online = states
    }
  }

  /// Rutube and VK Видео: a search for the title in Russian, last (Sasha, 2026-11-29). Not on
  /// Apple TV, which has no browser to open a search page in.
  private func watchSearchOffers(country: String) -> [WatchOffer] {
    #if os(tvOS)
    return []
    #else
    // Every country: they open from abroad too (Sasha, 2026-12-01: «доступны и из ОАЭ»).
    guard let client = metadataService.whereToWatch else { return [] }
    let title = mediaItem.localizedTitle.isEmpty ? mediaItem.title : mediaItem.localizedTitle
    return client.searchOffers(title: title, year: mediaItem.year > 0 ? mediaItem.year : nil)
      .excluding(WhereToWatchPreferences.hiddenProviders)
    #endif
  }

  /// The search rows need only the title, so «Где смотреть» is there with the page; the worker's
  /// services join them as they come (Sasha, 2026-11-29: «зачем дожидаемся … все равно останутся
  /// рутуб и вк»).
  private func seedWatchSearch() {
    guard WhereToWatchPreferences.isEnabled, watchOffers == nil, !isUnreleased else { return }
    let seed = watchSearchOffers(country: requestedWatchCountry)
    if !seed.isEmpty {
      watchOffers = seed
      watchCountry = requestedWatchCountry
    }
  }

  /// A concert's music, asked with kino.pub's «Artist / Show», the year and the songs in
  /// order (Sasha, 2026-12-06). The rows keep their place while it comes: the cover slot is
  /// there from the first frame.
  /// What the worker is asked for a concert: kino.pub's title as the artist, the original
  /// title as the show, the set list's song names in order.
  private var concertMusicQuery: ConcertMusicQuery? {
    let artist = mediaItem.localizedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !artist.isEmpty else { return nil }
    let show = mediaItem.originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    return ConcertMusicQuery(artist: artist,
                             show: show == artist ? nil : show,
                             year: mediaItem.year > 0 ? mediaItem.year : nil,
                             tracks: SetlistTrack.queryTitles(of: mediaItem))
  }

  private func loadConcertMusic(generation: Int) async {
    // After the details: a card's copy has no setlist yet.
    guard itemLoaded, mediaItem.presentation.showsSetlist else { return }
    guard let client = metadataService.concertMusic, let query = concertMusicQuery else {
      concertMusicSettled = true
      return
    }
    let music = await client.music(query)
    guard generation == metadataLoadGeneration else { return }
    if music != concertMusic { concertMusic = music }
    if !concertMusicSettled { concertMusicSettled = true }
    let scored = withConcertRatings(externalMetadata, published: true)
    if scored.externalRatings != externalMetadata.externalRatings { externalMetadata = scored }
  }

  /// The concert's record's critics beside the page's own scores (scout #108, Sasha
  /// 2026-12-06: «Альбомы: Metacritic, когда он есть»): its Metascore where the page has none
  /// of its own (a concert film keeps the film's). Discogs, MusicBrainz and the YouTube views
  /// stand in the music section, never as a star the concert did not get.
  /// `published`: `meta` is the page's own published copy, which may carry the album score
  /// added before; fresh title metadata never does, so its own Metascore is never taken out.
  private func withConcertRatings(_ meta: TitleMetadata, published: Bool = false) -> TitleMetadata {
    var meta = meta
    // The album's score added before (an earlier release) goes first, so it is never taken for
    // the page's own Metacritic.
    if let applied = appliedAlbumRating {
      if published { meta.externalRatings.removeAll { $0 == applied } }
      appliedAlbumRating = nil
    }
    guard let rating = concertMusic?.release?.metacriticRating,
          !meta.externalRatings.contains(where: { $0.kind == .metacritic && $0.value > 0 }) else { return meta }
    meta.externalRatings.removeAll { $0.kind == .metacritic }
    meta.externalRatings.append(rating)
    appliedAlbumRating = rating
    return meta
  }

  /// The album Metascore `withConcertRatings` put among the page's ratings, to take it back out.
  @ObservationIgnored
  private var appliedAlbumRating: ExternalRating?

  /// Characters for an animated title only (`MediaPresentationProfile.showsCharacters`): the
  /// worker's (MAL + Shikimori for anime, TheTVDB otherwise), each voice matched to the
  /// cast; without them, TMDB's voice cast.
  private func loadCharacters(_ meta: TitleMetadata, generation: Int) async {
    guard mediaItem.presentation.showsCharacters, DetailsEnrichmentPreferences.isCharactersEnabled else { return }
    var found: [TitleCharacter] = []
    var trailers: [TrailerRef] = []
    if let client = metadataService.characters {
      let query = CharactersQuery(kinopub: mediaItemId,
                                  imdb: identity?.imdb ?? meta.linkedIMDb,
                                  mal: meta.malID ?? identity?.mal,
                                  isSeries: mediaItem.isSeriesTitle)
      let answer = await client.answer(query)
      found = answer?.characters ?? []
      trailers = answer?.trailers ?? []
    }
    guard generation == metadataLoadGeneration else { return }
    // MAL's PV and TheTVDB's trailers join «Трейлеры и видео» (Sasha, 2026-11-30). MAL names no
    // language: its PV is in the title's original one.
    let known = Set(meta.trailers.map(\.key))
    let extra = trailers.filter { !known.contains($0.key) }.map {
      TrailerRef(site: $0.site, key: $0.key, type: $0.type, official: $0.official,
                 language: $0.language ?? meta.originalLanguage, name: $0.name)
    }
    if !extra.isEmpty {
      sourceTrailers = extra
      checkTitlePageVideos(meta, generation: generation)
    }
    let list = found.isEmpty ? TitleCharacter.fromVoiceCast(meta.cast) : TitleCharacter.matched(found, cast: meta.cast)
    if list != characters { characters = list }
  }

  /// «Списки»: the lists the title is in. No answer keeps what a reopened page brought along.
  private func loadTitleLists(_ meta: TitleMetadata, generation: Int) async {
    guard let tmdbID = meta.tmdbId, let client = metadataService.catalogTitles,
          generation == metadataLoadGeneration else { return }
    if titleListsID != tmdbID {
      titleListsID = tmdbID
      if !titleLists.isEmpty {
        titleLists = []
        remember()
      }
    }
    guard let found = await client.listsContaining(tmdbID: tmdbID, isSeries: mediaItem.isEpisodic),
          generation == metadataLoadGeneration else { return }
    let lists = found.map(GuestCollectionsView.kinoPubNamed)
#if os(tvOS)
    TitleListFans.register(lists)
#endif
    if lists != titleLists { titleLists = lists }
    remember()
  }

  /// A title kino.pub does not have, in two steps (Sasha, 2026-11-30: «так долго всё грузит»):
  /// TMDB alone by the id the page was opened with, drawn at once — text, picture ids, cast,
  /// trailers, «Где смотреть»; then the other sources with the IMDb id TMDB lists, over it.
  /// Those that only play kino.pub's files, or know only what kino.pub has, are not asked;
  /// a title not out yet asks none that rate or review (nothing to rate, and a title search
  /// matched «Аватар 5» to «Аватар: Пламя и пепел»).
  private func loadExternalTitleMetadata(_ identity: MediaIdentity, external: ExternalTitle,
                                         generation: Int, started: ContinuousClock.Instant) async {
    Logger.metadata.info("TMDB-only title fetch \(external.tmdbKey)")
    var asking = identity
    // The ids set by hand (Title IDs) live in the worker's document of this TMDB id. TMDB often
    // names no IMDb id at all, and the hand-set one was never read here: no IMDb score came
    // after a save (Sasha 2026-12-23, «Home Sweet Home» tv/47123).
    async let documentIDs = metadataService.documentIDs(standIn: external.itemID)
    var tmdb = await metadataService.metadata(for: asking, only: [.tmdb], excluding: [], base: nil)
    // Not after the worker's ids, which say nothing about videos.
    noteVideos(of: tmdb, generation: generation)
    let held = await documentIDs
    guard generation == metadataLoadGeneration else { return }
    if asking.imdb == nil, let imdb = tmdb.tmdbIMDb {
      asking = asking.withLinked(imdb: imdb, tmdb: nil)
    }
    asking = asking.withDocument(held)
    self.identity = asking
    tmdb.linkedIMDb = tmdb.linkedIMDb ?? asking.imdb
    // The list's dating, when the page was opened from one, stands: no button swap.
    let unreleased = ExternalTitle.releasedHints[external.itemID].map { !$0 }
      ?? ExternalTitle.isUnreleased(tmdb, year: mediaItem.year)
    if isUnreleased != unreleased { isUnreleased = unreleased }
    let day = ExternalTitle.releaseDayHints[external.itemID]
      ?? (external.isSeries ? tmdb.firstAirDate : (tmdb.releaseDate ?? tmdb.firstAirDate))
    if releaseDay != day { releaseDay = day }
    showExternalTitle(interim(tmdb), external: external, imdb: asking.imdb)
    // TMDB's genres can make it anime (the page says «Аниме-сериал»): MAL, Simkl's anime
    // kind and the other anime sources go by `isAnime`, which a title kino.pub does not
    // have was built without, so MAL was never asked (Sasha 2026-12-19, Meitantei Conan).
    if mediaItem.presentation.isAnime, !asking.isAnime {
      asking = asking.withAnime()
      self.identity = asking
    }
    // A page opened by its id alone knew no names or year: the sources after TMDB (and
    // «Где смотреть») are asked by TMDB's.
    // So does one opened by its Russian name alone: TMDB's original name finds it where only
    // that one is known (Filmix had «Самый лучший босс» only as «El buen patrón», 2026-12-22).
    let learnedOriginal = !mediaItem.originalTitle.isEmpty && mediaItem.originalTitle != mediaItem.localizedTitle
      && (asking.originalTitle.isEmpty || asking.originalTitle == asking.title)
    if asking.title.isEmpty || asking.year <= 0 || learnedOriginal {
      asking = asking.withNames(title: mediaItem.localizedTitle, originalTitle: mediaItem.originalTitle,
                                year: mediaItem.year)
      self.identity = asking
    }
    // Only «Где смотреть» shows it, and a title not out yet has none.
    if !unreleased {
      trackPageTask { [weak self] in await self?.findOnKinoPub(external, generation: generation) }
    } else if kinoPubCatalogID != nil {
      kinoPubCatalogID = nil
    }
    if !unreleased {
      trackPageTask { [weak self] in await self?.loadWatchOffers(tmdb, generation: generation) }
    } else if watchOffers != nil {
      watchOffers = nil
    }
    checkTitlePageVideos(interim(tmdb), generation: generation)
    // «Главы и сегменты» are asked by the IMDb id, so they need no Кинопаб: soap4.me, Filmix
    // and Lampac play the title with the same skips. Without this they said «Загрузка…»
    // for good (Sasha, 2026-12-16). A title not out yet has no markup: settled at once.
    if unreleased {
      skipPreview = .none(anime: mediaItem.presentation.isAnime)
    } else {
      trackPageTask { [weak self] in await self?.loadSkipPreview(generation: generation) }
    }
    externalMetadataLoaded = true
    let tmdbMilliseconds = MetadataTiming.milliseconds(since: started)

    var skipped = ExternalTitle.unaskedSources
    if unreleased { skipped.formUnion(ExternalTitle.unreleasedUnaskedSources) }
    skipped.insert(.tmdb)
    // Each source drawn as it answers (the live ratings from the worker's KV in a fraction
    // of a second), not all of them once the slowest has (Sasha 2026-12-20).
    let imdb = asking.imdb
    var all = await metadataService.metadata(
      for: asking, only: nil, excluding: skipped, base: tmdb,
      earlyAfter: nil, earlyNeeds: [], onEarly: nil,
      onProgress: { [weak self] progress in
        await self?.showExternalProgress(progress, external: external, imdb: imdb, generation: generation)
      }
    )
    guard generation == metadataLoadGeneration else { return }
    all.linkedIMDb = all.linkedIMDb ?? asking.imdb
    all = settled(all)
    showExternalTitle(all, external: external, imdb: asking.imdb)
    remember()
    // Kinopoisk's id comes only with this step (its score by IMDb, Wikidata, MyShows). The
    // worker's ratings call already asked Okko, Иви and Яндекс with the id it found; the page
    // does not ask its sources a second time (Sasha 2026-12-20: «повтор не нужен»).
    // Kinopoisk's reviews load when the ratings and reviews page opens. «Где смотреть» takes
    // Kinopoisk's own list with the id.
    if !unreleased, (asking.kinopoisk ?? 0) <= 0, let kinopoisk = all.kinopoiskID, kinopoisk > 0 {
      asking = asking.withKinopoisk(kinopoisk)
      self.identity = asking
      let shown = all
      trackPageTask { [weak self] in await self?.loadWatchOffers(shown, generation: generation) }
      // The popup's world list, if it was asked already, takes Kinopoisk's services too.
      if worldWatchAsked != nil { loadWorldWatchOffers() }
    }
    if all.trailers != tmdb.trailers {
      checkTitlePageVideos(all, generation: generation)
    }
    trackPageTask { [weak self] in await self?.loadCharacters(all, generation: generation) }
    trackPageTask { [weak self] in await self?.loadTitleLists(all, generation: generation) }
    var times = metadataPathMilliseconds
    times[false] = MetadataTiming.milliseconds(since: started)
    metadataPathMilliseconds = times
    let line = "metadata result path=tmdb-only \(external.tmdbKey) tmdbMs=\(tmdbMilliseconds) ms=\(times[false] ?? -1) unreleased=\(unreleased) imdb=\(asking.imdb ?? "nil") status=\(all.status ?? "nil")"
    Logger.metadata.info("\(line, privacy: .public)")
  }

  private func showExternalProgress(_ progress: TitleMetadata, external: ExternalTitle, imdb: String?,
                                    generation: Int) {
    guard generation == metadataLoadGeneration else { return }
    var progress = progress
    progress.linkedIMDb = progress.linkedIMDb ?? imdb
    // `interim` keeps the scores already on the page until their sources answer again.
    showExternalTitle(interim(progress), external: external, imdb: imdb)
  }

  /// Whether kino.pub has the title, by its TMDB id in the worker's catalogue
  /// (`/v1/title?tmdb=`, the person page's lookup).
  private func findOnKinoPub(_ external: ExternalTitle, generation: Int) async {
    guard let lookup = metadataService.catalogTitles else { return }
    let found = await lookup.byTMDB([external.tmdbKey])?[external.tmdbKey]?.kinopubIDs.first
    guard generation == metadataLoadGeneration, found != kinoPubCatalogID else { return }
    kinoPubCatalogID = found
  }

  /// The stand-in item takes what TMDB (and after it Kinopoisk) say: the overview, in English
  /// when nobody wrote one in Russian, the runtime and the countries; the metadata goes out
  /// once per step. Nothing is written when nothing changed, so the page draws once a step.
  private func showExternalTitle(_ meta: TitleMetadata, external: ExternalTitle, imdb: String?) {
    let plot = meta.overview ?? meta.overviewEnglish ?? mediaItem.plot
    // The opener's names stand; TMDB's fill what it did not know — a page opened by a bare
    // name lost the original under the logo (Sasha, 2026-12-04: «Whalefall · США» → «США»).
    let names = ExternalTitle.names(seeded: (mediaItem.localizedTitle, mediaItem.originalTitle),
                                    localized: meta.localizedName, original: meta.originalName)
    let item = external.item(title: names.localized, originalTitle: names.original,
                             year: mediaItem.year > 0 ? mediaItem.year : ExternalTitle.year(meta, isSeries: external.isSeries),
                             posterURL: mediaItem.posters.big.isEmpty
                               ? meta.artwork.poster?.absoluteString : mediaItem.posters.big,
                             plot: plot, imdb: imdb, runtimeMinutes: meta.runtime,
                             countryCodes: meta.productionCountries,
                             genres: ExternalTitle.genres(meta),
                             scores: ExternalTitle.CardScores(mediaItem))
    if item != mediaItem { mediaItem = item }
    if external.isSeries {
      let seasons = ExternalTitle.seasons(meta.seasonSummaries)
      if seasons != externalSeasons { externalSeasons = seasons }
    }
    externalMetadata = withConcertRatings(meta)
  }

  private func loadWatchOffers(_ meta: TitleMetadata, generation: Int) async {
    // A title kino.pub does not have asks whatever Settings say: its Play is this list.
    guard WhereToWatchPreferences.isEnabled || external != nil, !isUnreleased,
          let client = metadataService.whereToWatch,
          let identity else { return }
    let country = requestedWatchCountry
    let query = watchQuery(meta, identity: identity, country: country)
    // Another country picked: its search rows at once where it has them; otherwise the old
    // services stay until the new ones come, rather than a block that blinks out.
    if watchCountry != country {
      let seed = watchSearchOffers(country: country)
      if !seed.isEmpty { watchOffers = seed; watchCountry = country }
    }
    watchOffersLoading = true
#if !os(tvOS)
    // VK Видео's and Rutube's cards say what the search found, as the popup's rows do.
    searchOnline()
#endif
    async let services: Void = client.refreshServices()
    let found = await client.offers(query)
    _ = await services
    guard generation == metadataLoadGeneration, country == requestedWatchCountry else { return }
    watchOffersLoading = false
    watchOffersAsked = WatchOffersAsked(offers: found ?? [], query: query, series: identity.isSeries, country: country)
    let offers = composedWatchOffers()
    watchCountry = country
    guard found != nil || !offers.isEmpty else {
      if watchCountryChanged { watchOffers = [] }
      return
    }
    watchOffers = offers
    // The row asked the whole world: the popup lists the same answer.
    if country == WhereToWatchPreferences.allCountries, whereToWatchFeed.offers != nil {
      whereToWatchFeed.offers = offers
      whereToWatchFeed.loading = false
    }
  }

  /// The worker's answer «Где смотреть» was last built from: built again when the page's scores
  /// or the title's ids change (a Wink score that comes later still lists Wink).
  struct WatchOffersAsked {
    let offers: [WatchOffer]
    let query: WatchQuery
    let series: Bool
    let country: String
  }

  @ObservationIgnored
  private var watchOffersAsked: WatchOffersAsked?

  private func composedWatchOffers() -> [WatchOffer] {
    guard let asked = watchOffersAsked else { return watchOffers ?? [] }
    var offers = withServicePages(asked.offers, query: asked.query, series: asked.series)
    let known = Set(offers.map(\.provider.id))
    offers += watchSearchOffers(country: asked.country).filter { !known.contains($0.provider.id) }
    return WhereToWatchPreferences.ordered(offers.excluding(WhereToWatchPreferences.hiddenProviders))
  }

  /// «Где смотреть» built again from the same answer, when what it reads besides it changed.
  private func recomposeWatchOffers() {
    guard watchOffersAsked != nil else { return }
    let offers = composedWatchOffers()
    // A list that was never drawn (the worker failed, searches hidden) appears only with rows.
    if watchOffers == nil, offers.isEmpty { return }
    if offers != watchOffers { watchOffers = offers }
  }

  private func watchQuery(_ meta: TitleMetadata, identity: MediaIdentity, country: String) -> WatchQuery {
    let tmdb = meta.tmdbId.map { "\(identity.isSeries ? "tv" : "movie")/\($0)" } ?? identity.linkedTMDB
    return WatchQuery(tmdb: tmdb,
                      imdb: identity.imdb ?? meta.linkedIMDb,
                      kinopoisk: identity.kinopoisk,
                      kinopub: external == nil ? mediaItemId : nil,
                      title: identity.originalTitle.isEmpty ? identity.title : identity.originalTitle,
                      ru: mediaItem.localizedTitle.isEmpty ? nil : mediaItem.localizedTitle,
                      year: identity.year,
                      country: country,
                      near: WhereToWatchPreferences.near(for: country))
  }

  /// Title IDs › «Найдено»: every page the page's sources point at — the scores' pages, Trakt's,
  /// «Где смотреть» asked again now — read as the service and id each would be, for a person to
  /// confirm or reject (Sasha 2026-12-19: «в попапе илентификаторов крутить лоадер с поиском в
  /// моменте… и там я смог бы выбирать так ли это… верно ли сматчило»).
  func titleIDCandidates() async -> [TitleIDCandidate] {
    let catalog = ServiceCatalog.shared
    var pages: [(URL, TitleIDCandidate.Origin, String)] = []
    for rating in externalMetadata.externalRatings {
      guard let url = rating.url else { continue }
      let via = rating.kind.serviceKey.flatMap { catalog.service($0)?.name } ?? rating.kind.rawValue
      pages.append((url, .rating, via))
    }
    if let trakt = externalMetadata.traktURL { pages.append((trakt, .trakt, "Trakt")) }
    var offers = watchOffers ?? []
    if let client = metadataService.whereToWatch {
      await client.refreshServices()
      if let identity, !isUnreleased, let found = await client.offers(watchQuery(externalMetadata, identity: identity,
                                                                                 country: WhereToWatchPreferences.allCountries)) {
        offers = found + offers
      }
    }
    for offer in offers {
      if let url = offer.url, !offer.kinds.contains(.search) { pages.append((url, .watch, offer.provider.name)) }
    }
    var seen = Set<String>()
    var result: [TitleIDCandidate] = []
    for (url, origin, via) in pages {
      guard let found = catalog.parse(url.absoluteString), seen.insert("\(found.source):\(found.value)").inserted else { continue }
      result.append(TitleIDCandidate(source: found.source, value: found.value, origin: origin, via: via, url: url))
    }
    return result
  }

  /// «Где смотреть» and the ratings are one service (Sasha, 2026-12-19: «оценка wink ставится…
  /// но где смотреть отсутствует… и наоборот»): a service whose score the page shows with its
  /// page is listed with that page, and a service listed with no link opens the title's page from
  /// its stored id, else its own search, else the search engine with `site:` (Settings).
  private func withServicePages(_ offers: [WatchOffer], query: WatchQuery, series: Bool) -> [WatchOffer] {
    #if os(tvOS)
    return offers
    #else
    let catalog = ServiceCatalog.shared
    let engine = SearchEnginePreferences.engine
    let ids = catalogIDs
    var result = offers.map { offer -> WatchOffer in
      guard offer.url == nil, let service = catalog.service(watchName: offer.provider.name) else { return offer }
      let page = ids[service.key].flatMap { catalog.page(service.key, value: $0, series: series) }
      let link = page ?? catalog.link(service.key, value: nil, series: series, ru: query.ru,
                                      title: query.title, year: query.year, engine: engine)
      return link.map { WhereToWatchClient.offer(offer, url: $0, isSearch: page == nil) } ?? offer
    }
    var listed = Set(result.map { ServiceCatalog.nameKey($0.provider.name) })
    for rating in externalMetadata.externalRatings {
      guard let url = rating.url, let found = catalog.parse(url.absoluteString),
            !catalogRejected.contains("\(found.source):\(found.value)"),
            let service = catalog.service(found.source), service.isWatch else { continue }
      let name = service.watchName ?? service.name
      guard listed.insert(ServiceCatalog.nameKey(name)).inserted else { continue }
      result.append(WatchOffer(provider: WatchProvider(id: service.key, name: name),
                               kinds: [service.access == "free" ? .free : .flatrate], countries: ["RU"], url: url))
    }
    return result
    #endif
  }

  /// TVOE's trailers for a kino.pub title (`TVOETrailersClient`, cached a day). A title
  /// that is not on kino.pub has no TVOE match to ask by.
  private func tvoeTrailers() async -> [TrailerRef] {
    guard mediaItemId > 0, let client = metadataService.tvoeTrailers else { return [] }
    return await client.trailers(kinopub: mediaItemId)
  }

  private func checkTitlePageVideos(_ meta: TitleMetadata, generation: Int) {
    guard generation == metadataLoadGeneration else { return }
    let ordered = TrailerRef.forTitlePage(meta.trailers + sourceTrailers,
                                          appLanguage: Bundle.main.preferredLocalizations.first ?? "ru",
                                          originalLanguage: meta.originalLanguage)
#if !os(tvOS)
    setVideoCandidates(ordered)
    videoCandidatesKnown = true
    updateVideosPlace()
#endif
    trackPageTask(.load) { [weak self] in
      // TVOE's trailers (HLS, Russian audio, play in our player) lead, after kino.pub's own.
      guard let tvoe = await self?.tvoeTrailers(),
            let self, generation == self.metadataLoadGeneration else { return }
#if os(tvOS)
      self.setVideoCandidates(ordered)
#endif
      self.videoTVOE = tvoe
      self.videoTVOEKnown = true
      self.publishTitlePageVideos()
      self.probeTitlePageVideosIfNeeded(generation: generation)
    }
  }

  private func setVideoCandidates(_ ordered: [TrailerRef]) {
    guard ordered != videoCandidates else { return }
    videoProbe?.cancel()
    videoProbe = nil
    videoCandidates = ordered
    videoChecked = 0
    videoAvailable = []
  }

  private func restoreVideos(from copy: TitlePageCopy) {
    sourceTrailers = copy.sourceTrailers
    keepsSourceTrailers = true
    videoCandidates = copy.videoCandidates
    videoChecked = copy.videoChecked
    videoAvailable = copy.videoAvailable
    videoTVOE = copy.videoTVOE
    videosPlace = copy.videosPlace
    publishTitlePageVideos()
  }

  // MARK: The videos' place

  /// `videoCandidates` are the answer, not the empty start.
  @ObservationIgnored
  private var videoCandidatesKnown = false
  @ObservationIgnored
  private var videoTVOEKnown = false
  /// Nothing is left that could answer: the load failed, or the page was let go.
  @ObservationIgnored
  private var videosAskOver = false
  /// The rows have waited `videosWaitLimit`: they show with a place held for the videos.
  @ObservationIgnored
  private var videosWaitOver = false
  @ObservationIgnored
  private var videosRowsDrawn = false
  @ObservationIgnored
  private var videosWait: Task<Void, Never>?

  /// How long the rows under the videos wait, once drawn, to learn whether there are any.
  static let videosWaitLimit: Swift.Duration = .milliseconds(250)

  private func updateVideosPlace() {
#if !os(tvOS)
    // A title kino.pub does not have was never to bring its trailer.
    let detailsKnown = isExternal || itemLoaded || kinopubDetailsMissing || loadFailed
    let place = TitleVideosPlace.resolve(
      hasVideos: mediaItem.trailerURL != nil || !videoTVOE.isEmpty || !videoAvailable.isEmpty
        || videoChecked < videoCandidates.count,
      allAnswered: videosAskOver || (detailsKnown && videoCandidatesKnown && videoTVOEKnown),
      waitOver: videosWaitOver, from: videosPlace)
    if place != videosPlace { videosPlace = place }
    if place != .unknown { videosWait?.cancel() }
#endif
  }

  /// The rows under the videos are laid out, not yet shown: their wait starts here, not with
  /// the load, so it costs the same however long the page took to draw.
  func videosRowsAppeared() {
    guard !videosRowsDrawn else { return }
    videosRowsDrawn = true
    limitVideosWait()
  }

  /// Everything is asked anew: a reload dropped the wait with the load it was for.
  private func restartVideosWait() {
    videosAskOver = false
    videosWaitOver = false
    updateVideosPlace()
    limitVideosWait()
  }

  /// No answer in time: almost every title has videos, so their place is held and the rows
  /// show under it. Every source answering without one closes it.
  private func limitVideosWait() {
#if !os(tvOS)
    videosWait?.cancel()
    guard videosRowsDrawn, videosPlace == .unknown else { return }
    videosWait = trackPageTask(.load) { model in
      try? await Task.sleep(for: Self.videosWaitLimit)
      guard !Task.isCancelled else { return }
      model.videosWaitOver = true
      model.updateVideosPlace()
    }
#endif
  }

  private func endVideosAsk() {
    videosAskOver = true
    updateVideosPlace()
  }

  /// A card of «Трейлеры и видео» came on screen (`entryIndex` counts kino.pub's card): the
  /// YouTube videos up to a couple past it get their stills checked. Only what the rail
  /// shows is asked: a title can list 80+ videos, two or three fit on screen (Sasha,
  /// 2026-12-05: «нафига 12 если видно 4 максимум»).
  func titlePageVideoShown(_ entryIndex: Int) {
    let wanted = entryIndex + 1 + Self.titlePageVideosAhead
    guard wanted > videoWanted else { return }
    videoWanted = wanted
    probeTitlePageVideosIfNeeded(generation: metadataLoadGeneration)
  }

  /// Checked past the last card on screen; before the rail shows, the first ones.
  private static let titlePageVideosAhead = 2

  /// TMDB's YouTube videos in rail order, not yet all checked (`YouTubeThumbnailProbe`).
  /// Observed, with `videoChecked`: the rail draws `titlePageVideosPending`.
  private var videoCandidates: [TrailerRef] = []
  /// How many of `videoCandidates` are checked; `videoAvailable` the ones that stay.
  private var videoChecked = 0
  @ObservationIgnored
  private var videoAvailable: [TrailerRef] = []
  @ObservationIgnored
  private var videoTVOE: [TrailerRef] = []
  /// How many cards the rail wants ready: grows as it scrolls.
  @ObservationIgnored
  private var videoWanted = 1 + MediaItemModel.titlePageVideosAhead
  @ObservationIgnored
  private var videoProbe: Task<Void, Never>?

  /// Every video the header counts: the checked ones that stay, plus those not checked yet.
  public private(set) var titlePageVideosTotal: Int {
    get { playback.titlePageVideosTotal }
    set { playback.titlePageVideosTotal = newValue }
  }
  /// The ones not checked yet, for the videos page, which checks them itself.
  var titlePageVideosPending: [TrailerRef] { Array(videoCandidates.dropFirst(videoChecked)) }

  private func probeTitlePageVideosIfNeeded(generation: Int) {
    let ready = videoTVOE.count + videoAvailable.count
    guard videoProbe == nil, ready < videoWanted, videoChecked < videoCandidates.count else { return }
    let end = min(videoCandidates.count, videoChecked + (videoWanted - ready))
    let batch = Array(videoCandidates[videoChecked..<end])
    let candidates = videoCandidates
    videoProbe = trackPageTask { [weak self] in
      let available = await YouTubeThumbnailProbe.available(batch)
      guard let self, generation == self.metadataLoadGeneration, candidates == self.videoCandidates,
            !Task.isCancelled else { return }
      self.videoChecked += batch.count
      self.videoAvailable += available
      self.videoProbe = nil
      self.publishTitlePageVideos()
      self.probeTitlePageVideosIfNeeded(generation: generation)
    }
  }

  private func publishTitlePageVideos() {
    let available = videoTVOE + videoAvailable
    let total = available.count + videoCandidates.count - videoChecked
    if titlePageVideosTotal != total { titlePageVideosTotal = total }
    defer { updateVideosPlace() }
    guard available != titlePageVideos else { return }
    titlePageVideos = available
  }

  // MARK: - Actions

  /// Bookmark state, entirely from what the page already has: membership from the item
  /// payload (`bookmarks`) with the local store as the fallback, folder names from
  /// `BookmarkFoldersStore`. Opening a title costs no bookmarks request — neither
  /// `get-item-folders` nor the folder list, which only changes when the viewer
  /// creates or deletes one.
  /// Folder names for the hero's bookmark menu come from the shared store, restored from
  /// disk at launch — the page never asks the server for them. Following the store rather
  /// than copying it once means a folder created from a card menu on this same page shows
  /// up here too.
  ///
  /// Set up here, not in `init`: this model is built inside a view body
  /// (`RouteDestination.detailsView`), and a subscription that delivers its current value
  /// straight away publishes during that update — "Publishing changes from within view
  /// updates is not allowed". `fetchData()` runs from `.task`, off the update.
  private func followBookmarkFolders() {
    guard folderSubscription == nil else { return }
    folders = BookmarkFoldersStore.shared.folders
    folderSubscription = BookmarkFoldersStore.shared.$folders
      .dropFirst()
      .sink { [weak self] in self?.folders = $0 }
    // A move from the bottom banner, or a card menu on this page, changes the folders
    // without going through this model: the menu's checkmarks follow.
    membershipSubscription = NotificationCenter.default
      .publisher(for: .bookmarkMembershipDidChange)
      .compactMap { BookmarkFolderToggle.change(from: $0) }
      .receive(on: DispatchQueue.main)
      .sink { [weak self] change in
        guard let self, change.itemID == self.mediaItemId,
              change.folderIDs != self.folderIDsContainingItem else { return }
        self.folderIDsContainingItem = change.folderIDs
      }
    // A TMDB series followed or unfollowed from a card menu or another device.
    if external != nil {
      followSubscription = NotificationCenter.default
        .publisher(for: .localFollowDidChange)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] note in
          guard let self, note.userInfo?[LocalFollowStore.itemIDKey] as? Int == self.mediaItemId,
                let followed = note.userInfo?[LocalFollowStore.isFollowedKey] as? Bool,
                followed != self.isInWatchlist else { return }
          self.isInWatchlist = followed
        }
    }
  }

  /// Detail pages read the store and never poll; call once from the hero so a cold
  /// install still gets folder names for the multi-select menu.
  func ensureBookmarkFoldersLoaded() async {
    let loaded = await BookmarkFoldersStore.shared.ensureLoaded(using: itemsService)
      .recentlyUpdatedFirst()
    folders = loaded
  }

  @ObservationIgnored
  private var folderSubscription: AnyCancellable?
  @ObservationIgnored
  private var membershipSubscription: AnyCancellable?
  @ObservationIgnored
  private var followSubscription: AnyCancellable?
  @ObservationIgnored
  private var libraryCancellables = Set<AnyCancellable>()

  // MARK: - Local watch progress

  /// When the payload on this page was asked for. The server's positions are as of then.
  @ObservationIgnored
  private var payloadRequestedAt = Date.distantPast

  /// Lays the player's local positions over the payload. Only what was written after the
  /// payload was requested counts: anything older the server has already seen through
  /// `marktime` and answered with, and the payload is the better source for it.
  ///
  /// Called from the page's `onAppear` (and, on macOS, when its window becomes key again)
  /// and when the player session ends, not from a progress subscription: the page stays
  /// mounted under the player, so `.task` does not run again when the player closes, and
  /// the rail kept the old checkmarks while the hero kept offering the episode just
  /// finished. Repainting on appear catches that without redrawing a hidden page on
  /// every ~10s player tick. Costs no request.
  func repaintFromLocalProgress() {
    guard itemLoaded else { return }
    let store = AppContext.shared.localProgressStore
    // On a copy: `&mediaItem` writes the published value back even when nothing changed, and
    // every tab switch and closed player rebuilt the page for it (iPad hang, 2026-12-22).
    var repainted = mediaItem
    guard store.layPositions(over: &repainted, writtenAfter: payloadRequestedAt) else { return }
    mediaItem = repainted
    store.updateSnapshot(for: mediaItemId) {
      store.layPositions(over: &$0, writtenAfter: payloadRequestedAt)
    }
    isWatched = viewerState(of: mediaItem).isWatched
  }

  /// What the viewer has done with this title: the payload's word, this device's on top.
  private func viewerState(of item: MediaItem) -> ViewerState {
    AppContext.shared.viewerState.state(for: item.titleRef, reported: ViewerState(reportedBy: item))
  }

  /// The folders this device already knows the title is in, before anything is asked: a
  /// toggle made anywhere since beats a copy of the title kept from before it. Runs in
  /// `init`, so the glyph is filled on the page's first frame; filled a beat later it drew
  /// the outline and animated on every opening, as if the page had forgotten the bookmark
  /// (Sasha, 2026-12-23).
  private func showKnownBookmarks() {
    guard external == nil else { return applyBookmarkState() }
    let known = BookmarkMembershipStore.shared.knownFolderIDs(for: mediaItemId)
      ?? (hasPaintedItem ? mediaItem.bookmarks.map { Set($0.map(\.id)) } : nil)
    if let known, known != folderIDsContainingItem { folderIDsContainingItem = known }
  }

  private func applyBookmarkState() {
    if external != nil {
      // A TMDB page is bookmarked on the device (`LocalBookmarkStore`), account or not.
      folderIDsContainingItem = LocalBookmarkStore.shared.contains(mediaItemId)
        ? [LocalBookmarkStore.folderID] : []
    } else if let bookmarks = mediaItem.bookmarks {
      let ids = Set(bookmarks.map(\.id))
      folderIDsContainingItem = ids
      BookmarkMembershipStore.shared.replace(itemID: mediaItemId, folderIDs: ids)
    } else {
      showKnownBookmarks()
    }
  }

  /// Related items are a tail-end extra, so — like the bookmark state — a failure is
  /// logged and swallowed rather than thrown at the user over the artwork.
  private func loadSimilar() async {
    defer { if !Task.isCancelled { similarLoaded = true } }
    do {
      similarItems = try await itemsService.fetchSimilar(for: "\(mediaItemId)").items
    } catch {
      Logger.app.error("Failed to load similar items for \(self.mediaItemId): \(error)")
    }
  }

  /// The author shelf ("More by This Director" / "…These Creators") and "More with
  /// actor" — best-effort, same swallow-on-failure rule as `loadSimilar`. The author
  /// query covers every credited director at once; the actor one is the first billed
  /// name (community heuristic). Picked by
  /// Kinopoisk rating so the rail is a "best of" strip rather than upload order, then
  /// shown newest first — a filmography reads as a timeline, and "known for" ordering
  /// waits until we have a signal worth ranking on.
  /// Current title is always dropped; titles that land in both rails stay on the
  /// director shelf only so the pair doesn't repeat the same poster twice — by film,
  /// not by id, so the flat copy of a 3D entry counts as the same title.
  private func loadPeopleShelves() async {
    let policy = mediaItem.presentation.castShelf
    async let directorItems = fetchPeopleShelf(people: shelfAuthors)
    async let actorItems = fetchPeopleShelf(people: shelfCast, onlyType: policy.onlyType)
    let director = await directorItems
    let actor = await actorItems.preferringTypes(policy.preferredTypes)
    guard !Task.isCancelled else { return }
    let directorFilms = Set(director.map(\.filmIdentity))
    moreFromDirector = director
    moreWithActor = actor.filter { !directorFilms.contains($0.filmIdentity) }
    moreFromDirectorLoaded = true
    moreWithActorLoaded = true
    await ensureSomethingRelated()
  }

  /// **One request per name, merged.** `/v1/items` matches `cast` / `director` on the
  /// credits field as written, so `director=A,B` matches nobody — a co-directed film
  /// has to ask twice. The union is collapsed by film, so the titles both of them
  /// worked on appear once.
  ///
  /// One card per film for the other reason too: kino.pub files the 3D encoding as its
  /// own entry under the same credits. Which copy survives follows the page — a 3D
  /// title keeps 3D company — and collapsing happens before the shelf is cut to length,
  /// so a duplicate never costs a slot.
  private func fetchPeopleShelf(people: [MediaPerson], onlyType: MediaType? = nil) async -> [MediaItem] {
    guard !people.isEmpty else { return [] }
    var merged: [MediaItem] = []
    for person in people {
      merged.append(contentsOf: await fetchPersonShelf(person: person, onlyType: onlyType))
    }
    let items = merged
      .collapsingFilmVariants(preferring3D: mediaItem.is3D)
    return Array(items.prefix(Self.peopleShelfLimit)).sortedNewestFirst()
  }

  private func fetchPersonShelf(person: MediaPerson, onlyType: MediaType?) async -> [MediaItem] {
      let filter = LibraryFilter(
        contentType: onlyType,
        sort: .year,
        person: person
      )
    do {
      let items = try await itemsService.fetchItems(filter: filter, page: nil, perPage: Self.shelfFetchSize).items
        .filter { $0.filmIdentity != mediaItem.filmIdentity }
      Logger.app.info(
        "credit shelf id=\(self.mediaItemId) \(person.role.rawValue)=\(person.name) items=\(items.count)"
      )
      return items
    } catch {
      Logger.app.error(
        "Failed to load \(person.role.rawValue) shelf for \(person.name): \(error)"
      )
      return []
    }
  }

  // MARK: - Collections and the genre floor

  /// The collections this title sits in, each as its own shelf. Editorial, so it is
  /// worth a request of its own — but capped, because every collection costs a second
  /// one to read what is in it.
  ///
  /// 🔎 The endpoint was captured from the PWA on its `api2/v1.1` branch and this asks
  /// our own host for the same path; the log line is what will tell us whether it
  /// answers at all. A failure is silence, like every other related shelf.
  private func loadCollectionShelves() async {
    defer { if !Task.isCancelled { collectionsLoaded = true } }
    do {
      let all = try await collectionsService.fetchCollections(forItem: mediaItemId)
      collectionAwards = KinopubAwardCollections.awards(collectionIDs: all.map(\.id))
      let collections = Array(all.prefix(Self.collectionShelfLimit))
      Logger.app.info("item collections id=\(self.mediaItemId) count=\(collections.count)")
      guard !collections.isEmpty else { return }
      var shelves: [CollectionShelf] = []
      for collection in collections {
        guard let items = try? await collectionsService.fetchCollection(id: collection.id).1 else {
          continue
        }
        // The collection page's own order (year, newest first, or the one picked there),
        // not the curator's: the shelf is that page's first cards, and the same request's
        // answer (shared read) is what the page sorts when it opens.
        let cards = CollectionOrders.shared.filter(for: collection.id).sortingLocally(items)
          .filter { $0.filmIdentity != mediaItem.filmIdentity }
          .collapsingFilmVariants(preferring3D: mediaItem.is3D)
        guard !cards.isEmpty else { continue }
        shelves.append(CollectionShelf(collection: collection,
                                       items: Array(cards.prefix(Self.peopleShelfLimit))))
      }
      guard !Task.isCancelled else { return }
      collectionShelves = shelves
    } catch {
      Logger.app.error("Failed to load collections for \(self.mediaItemId): \(error)")
    }
  }

  /// The floor, and **the last resort**: only when similar, both credit shelves and the
  /// collections have all come back with nothing does the page ask for more of the same
  /// type and genre. That is the normal state of a TV show, a concert or a stand-up set
  /// and the rare state of a film.
  ///
  /// It waits for every other shelf to have *answered* — not merely to be empty — or it
  /// would fire against `MediaItem.mock()` while the details are still in flight and
  /// recommend comedies on a page that turns out to be a concert.
  ///
  /// **The query is the web client's own genre page**: type, several genres
  /// (`genre=23,26` — mult + short), the country, and a `period` window, ordered by
  /// what was updated last. The point is what there is to watch *now*, not the all-time
  /// top of a genre.
  ///
  /// It asks up to three times, narrowest first, because a narrow query on a thin genre
  /// answers nothing and an empty shelf is the thing this whole mechanism exists to
  /// prevent: country + genres + this month → genres alone → the one genre that
  /// describes the title best.
  private func ensureSomethingRelated() async {
    guard itemLoaded, similarLoaded, collectionsLoaded,
          moreFromDirectorLoaded, moreWithActorLoaded else { return }
    guard moreInGenre.isEmpty,
          similarItems.isEmpty,
          moreFromDirector.isEmpty,
          moreWithActor.isEmpty,
          collectionShelves.isEmpty else { return }

    let profile = mediaItem.presentation
    let named = mediaItem.genres.filter { !($0.title ?? "").isEmpty }
    guard !named.isEmpty else { return }
    let signature = named.first { profile.signatureGenreIDs.contains($0.id) }
    // A film asks about one genre — "more comedy" under a comedy is a truism. Anything
    // else is described by the combination it is filed under, not by the first entry.
    let wide = profile.genreShelfUsesEveryGenre
      ? Array(named.prefix(Self.genreQueryLimit))
      : [signature ?? named[0]]
    let narrow = [signature ?? named[0]]

    for attempt in genreShelfAttempts(wide: wide, narrow: narrow) {
      let items = await fetchGenreShelf(attempt.filter)
      if !items.isEmpty {
        apply(genreShelf: items, genres: attempt.genres)
        return
      }
    }
  }

  private func genreShelfAttempts(wide: [TypeClass],
                                  narrow: [TypeClass]) -> [(filter: LibraryFilter, genres: [TypeClass])] {
    let type = mediaItem.contentTypeFilter
    let country = mediaItem.countries.first?.id
    var attempts: [(LibraryFilter, [TypeClass])] = []
    if let country {
      attempts.append((LibraryFilter(contentType: type,
                                     sort: .recentlyUpdated,
                                     genreIDs: wide.map(\.id),
                                     countryID: country,
                                     period: .month), wide))
    }
    attempts.append((LibraryFilter(contentType: type,
                                   sort: .recentlyUpdated,
                                   genreIDs: wide.map(\.id)), wide))
    // Several genres at once is unverified — the vendor docs say nothing about a comma
    // on `genre`. Ending on one genre means an unlucky guess still leaves a shelf.
    if wide.count > 1 {
      attempts.append((LibraryFilter(contentType: type,
                                     sort: .recentlyUpdated,
                                     genreIDs: narrow.map(\.id)), narrow))
    }
    return attempts
  }

  private func apply(genreShelf items: [MediaItem], genres: [TypeClass]) {
    guard !items.isEmpty else { return }
    moreInGenre = items
    moreInGenreGenreIDs = genres.map(\.id)
    moreInGenreTitle = String(format: "MediaItem_MoreInGenre".localized,
                              genres.compactMap(\.title).joined(separator: " · "))
  }

  private func fetchGenreShelf(_ filter: LibraryFilter) async -> [MediaItem] {
    do {
      let items = try await itemsService.fetchItems(filter: filter, page: nil, perPage: Self.shelfFetchSize).items
        .filter { $0.filmIdentity != mediaItem.filmIdentity }
        .collapsingFilmVariants(preferring3D: mediaItem.is3D)
      Logger.app.info(
        "genre floor id=\(self.mediaItemId) type=\(filter.contentType?.rawValue ?? "any") genres=\(filter.genreIDs.map(String.init).joined(separator: ",")) country=\(filter.countryID.map(String.init) ?? "any") period=\(filter.period?.rawValue ?? "all") items=\(items.count)"
      )
      return Array(items.prefix(Self.peopleShelfLimit))
    } catch {
      Logger.app.error("Failed to load genre shelf for \(self.mediaItemId): \(error)")
      return []
    }
  }

  private static let genreQueryLimit = 4
  /// One screen of posters, as a Home rail asks for (8 on tvOS, 12 on iOS and macOS);
  /// a tvOS «Похожие» group holds the same (`MediaItemTVSections.similarLimit`).
  private static var peopleShelfLimit: Int { HomeCatalog.shelfPageSize }
  /// What a shelf asks `/v1/items` for: the shelf plus room for what the page drops (this
  /// title, its 3D copy, titles the cast group already showed). Without it the server
  /// sends its default 50 (~7 KB a person).
  private static var shelfFetchSize: Int { peopleShelfLimit + 4 }
  private static let collectionShelfLimit = 3

  /// Something of this title was played or marked here or on kino.pub: only then does
  /// «…» offer «Убрать из Недавно просмотренных». It used to be there on every page, even
  /// for titles never watched (Sasha, 2026-12-16).
  var isInWatchHistory: Bool {
    if external != nil { return false }  // nothing of kino.pub's to remove
    if isWatched { return true }
    if !AppContext.shared.localProgressStore.records(forItem: mediaItemId).isEmpty { return true }
    let videos = mediaItem.videos ?? []
    if videos.contains(where: { $0.watched > 0 || $0.watching.time > 0 }) { return true }
    return (mediaItem.seasons ?? []).contains { season in
      season.episodes.contains { $0.watched > 0 || $0.watching.time > 0 }
    }
  }

  func toggleWatched() {
    if let external {
      // A title kino.pub does not have is marked on the device, as its Bookmarks are, and
      // goes to the other devices with the rest of the watch history (iCloud). Asked for on
      // the Apple TV without an account (Sasha, 2026-12-16: «где галочка о просмотре?»).
      isWatched.toggle()
      let store = AppContext.shared.localProgressStore
      if isWatched {
        store.recordFinished(mediaId: external.itemID, duration: 1, season: nil, episode: nil)
      } else {
        store.clear(id: external.itemID)
      }
      SubscriptionCalendar.shared.setWatched(isWatched, itemID: external.itemID)
      if !external.isSeries { markOnServers(watched: isWatched) }
      presentWatchedHud(nowWatched: isWatched)
      return
    }
    if let (season, episode) = mediaItem.primaryEpisode {
      toggleWatched(episode: episode, season: season)
      return
    }
    let previous = isWatched
    let firstVideo = mediaItem.videos?.first
    let playedToEnd = firstVideo?.isWatchedToEnd == true
    // Same rule as an episode: watched by its play head alone, the flag is already off.
    let togglesFlag = !previous || (firstVideo?.watched ?? 1) > 0
    isWatched.toggle()
    libraryState.setWatched(.title(mediaItemId), isWatched)
    // Optimistic: flip the payload flag so `playbackButtonContent` reorders Play →
    // Play Again (and Mark Watched scales out) without waiting on the network.
    if var videos = mediaItem.videos, !videos.isEmpty {
      videos[videos.startIndex].watched = isWatched ? 1 : 0
      // A play head past the credits is watched whatever the flag says.
      if !isWatched, playedToEnd {
        let watching = videos[videos.startIndex].watching
        videos[videos.startIndex].watching = EpisodeWatching(status: watching.status, time: 0)
      }
      mediaItem.videos = videos
      mediaItem = mediaItem
    }
    presentWatchedHud(nowWatched: isWatched)
    if isWatched {
      recordLocalFinished(season: nil,
                          episode: mediaItem.videos?.first?.number,
                          durationSeconds: mediaItem.videos?.first?.duration
                            ?? Int(mediaItem.duration.average))
    } else {
      AppContext.shared.localProgressStore.clear(id: mediaItemId)
    }
    runUserAction { model in
      do {
        if togglesFlag {
          try await model.actionsService.toggleWatching(id: model.mediaItemId, video: 1, season: nil)
        }
        if previous, playedToEnd {
          try await model.actionsService.markWatch(id: model.mediaItemId, time: 0,
                                             video: firstVideo?.number ?? 1, season: nil)
        }
        model.markOnServers(watched: !previous)
        HomeCatalog.forgetTitleDetails(model.mediaItemId)
        model.contentStore.invalidate(family: .watch)
      } catch {
        model.isWatched = previous
        model.libraryState.setWatched(.title(model.mediaItemId), previous)
        if var videos = model.mediaItem.videos, !videos.isEmpty {
          videos[videos.startIndex].watched = previous ? 1 : 0
          model.mediaItem.videos = videos
          model.mediaItem = model.mediaItem
        }
        model.errorHandler.setError(error)
      }
    }
  }

  /// Episodes Кинопаб does not have, in TMDB's numbers: marked on the device and on the
  /// viewer's own servers.
  func setWatched(_ watched: Bool, missingEpisodes numbers: [EpisodeNumber]) {
    guard !numbers.isEmpty else { return }
    EpisodeMarkStore.shared.setWatched(watched, itemID: mediaItemId, episodes: numbers)
    presentWatchedHud(nowWatched: watched)
    MediaServers.shared.setWatched(watched, titles: allServerTitles,
                                   episodes: numbers.map { (season: $0.season, episode: $0.episode) })
  }

  /// Marks one episode watched/unwatched from the season rail's context menu.
  func toggleWatched(episode: Episode, season: Season) {
    let ref = MediaRef.episode(mediaItemId, season: season.number, number: episode.number)
    // The page's own mark: the rail may hand over a copy from before the last change.
    let current = mediaItem.episode(id: episode.id) ?? episode
    let previous = current.watched
    let previousWatching = current.watching
    // What the rail shows, flag or play head: an episode watched to the credits with no
    // flag set is «Просмотрено» there, so its menu offers «Убрать просмотр». A watched one
    // played again to mid-way shows its bar, and its menu «Отметить просмотр» (the card's
    // `showsWatched`): that finishes it again rather than taking the flag off.
    let target = current.showsWatched ? 0 : 1
    let playedToEnd = current.isWatchedToEnd
    // Marked watched mid-way: the place left there would keep the card's bar and «Ещё 17м»
    // over the checkmark, and the menu on «Отметить просмотр» (Sasha, 2026-12-13). Marking
    // finishes it, as Apple does: the play head goes to the end, after the flag (should
    // kino.pub set the flag from the play head, the toggle would undo it the other way).
    let dropsResumePoint = target > 0 && current.watchProgress.resumeFraction != nil
    // `toggle` flips the server's flag. Watched only by its play head, the flag is already
    // off and a toggle would turn it on — rewinding the play head is the whole job.
    let togglesFlag = (target > 0) != (previous > 0)
    setWatched([episode.id: target])
    libraryState.setWatched(ref, target > 0)
    presentWatchedHud(nowWatched: target > 0)
    var finish: LocalFinish?
    if target > 0 {
      finish = recordLocalFinished(season: season.number,
                                   episode: episode.number,
                                   durationSeconds: episode.duration)
    } else {
      AppContext.shared.localProgressStore.recordUnwatched(
        mediaId: mediaItemId, duration: Double(max(episode.duration, 1)),
        season: season.number, episode: episode.number)
    }
    runUserAction { model in
      do {
        let watched = togglesFlag
          ? try await model.actionsService.toggleWatching(id: model.mediaItemId,
                                                    video: episode.number,
                                                    season: season.number)
          : nil
        // kino.pub reads watched from the play head too (`WatchProgress.watchedFraction`):
        // back to the start, or the next payload says watched again.
        if target == 0, playedToEnd {
          try await model.actionsService.markWatch(id: model.mediaItemId, time: 0,
                                             video: episode.number, season: season.number)
        }
        if dropsResumePoint {
          try await model.actionsService.markWatch(id: model.mediaItemId, time: episode.duration,
                                             video: episode.number, season: season.number)
        }
        if let watched {
          model.setWatched([episode.id: watched])
          model.libraryState.setWatched(ref, watched > 0)
        }
        model.markOnServers(watched: (watched ?? target) > 0, episodes: [(season.number, episode.number)])
        HomeCatalog.forgetTitleDetails(model.mediaItemId)
        model.contentStore.invalidate(family: .watch)
      } catch {
        model.setWatched([episode.id: previous])
        model.revertLocalFinish(finish)
        if dropsResumePoint {
          // The place mid-way, as it was: the mark moved it to the end.
          let restore: (inout MediaItem) -> Void = {
            $0.updateEpisode(id: episode.id) { $0.watching = previousWatching }
          }
          var item = model.mediaItem
          restore(&item)
          model.mediaItem = item
          AppContext.shared.localProgressStore.updateSnapshot(for: model.mediaItemId, restore)
        }
        model.libraryState.setWatched(ref, previous > 0)
        model.errorHandler.setError(error)
      }
    }
  }

  /// Episode id → watched flag, into the page's item (which republishes it, so the rail
  /// redraws its marks) and into the copy the player reads.
  private func setWatched(_ flags: [Int: Int]) {
    func apply(_ item: inout MediaItem) {
      for (id, watched) in flags {
        item.updateEpisode(id: id) {
          $0.watched = watched
          // A play head past the credits reads as watched whatever the flag says
          // (`Episode.isWatched`): «Отметить как новое» left the checkmark, the menu and
          // the hero's next episode as they were (Sasha, 2026-11-30). An unfinished one
          // is a resume point and stays.
          if watched <= 0, $0.isWatchedToEnd {
            $0.watching = EpisodeWatching(status: $0.watching.status, time: 0)
          }
          // Marked watched, a place mid-way goes to the end: a resume point wins over
          // the flag on the card (`Episode.showsWatched`), so the checkmark never showed.
          if watched > 0, $0.watchProgress.resumeFraction != nil {
            $0.watching = EpisodeWatching(status: $0.watching.status, time: $0.duration)
          }
        }
      }
    }
    var item = mediaItem
    apply(&item)
    mediaItem = item
    AppContext.shared.localProgressStore.updateSnapshot(for: mediaItemId, apply)
    isWatched = mediaItem.playbackAction == .playAgain
  }

  /// Marks a whole season watched/unwatched at once. `/v1/watching/toggle` with a
  /// season and no video number is the API's own bulk form, and it flips the season
  /// to the opposite of what it mostly is — so a part-watched season completes rather
  /// than resetting. The response carries no per-episode flags, hence the refetch.
  func toggleWatched(season: Season) {
    guard !isExternal else { return }
    let season = mediaItem.seasons?.first { $0.id == season.id } ?? season
    let target = season.episodes.contains { !$0.isWatched } ? 1 : 0
    let previous = Dictionary(season.episodes.map { ($0.id, $0.watched) }, uniquingKeysWith: { first, _ in first })
    // Unmarking: episodes watched to the credits stay watched by their play heads unless
    // those go back to the start too (`toggleWatched(episode:season:)`).
    let playedToEnd = target == 0 ? season.episodes.filter(\.isWatchedToEnd) : []
    // Marking: places mid-way go to the end after the toggle, or the refetch brings them back.
    let resumePoints = target > 0 ? season.episodes.filter { $0.watchProgress.resumeFraction != nil } : []
    let previousWatching = Dictionary(resumePoints.map { ($0.id, $0.watching) },
                                      uniquingKeysWith: { first, _ in first })
    setWatched(previous.mapValues { _ in target })
    for episode in playedToEnd {
      AppContext.shared.localProgressStore.recordUnwatched(
        mediaId: mediaItemId, duration: Double(max(episode.duration, 1)),
        season: season.number, episode: episode.number)
    }
    presentWatchedHud(nowWatched: target > 0)
    var finish: LocalFinish?
    if target > 0, let last = season.episodes.max(by: { $0.number < $1.number }) {
      finish = recordLocalFinished(season: season.number,
                                   episode: last.number,
                                   durationSeconds: last.duration)
    }
    runUserAction { model in
      do {
        _ = try await model.actionsService.toggleWatching(id: model.mediaItemId, video: nil, season: season.number)
        for episode in resumePoints {
          try await model.actionsService.markWatch(id: model.mediaItemId, time: episode.duration,
                                             video: episode.number, season: season.number)
        }
        for episode in playedToEnd {
          try await model.actionsService.markWatch(id: model.mediaItemId, time: 0,
                                             video: episode.number, season: season.number)
        }
        model.markOnServers(watched: target > 0, episodes: season.episodes.map { (season.number, $0.number) })
        HomeCatalog.forgetTitleDetails(model.mediaItemId)
        model.contentStore.invalidate(family: .watch)
        // The optimistic flip above is a guess at what a bulk toggle did; the item's
        // own episode flags are the answer.
        var refreshed = try await model.itemsService.fetchDetails(for: "\(model.mediaItemId)").item
        refreshed.stampSeasons()
        model.mediaItem = refreshed
        AppContext.shared.localProgressStore.cacheItem(refreshed)
        model.isWatched = model.mediaItem.playbackAction == .playAgain
      } catch {
        model.setWatched(previous)
        model.revertLocalFinish(finish)
        if !previousWatching.isEmpty {
          // The places mid-way, as they were: the mark moved them to the end.
          let restore: (inout MediaItem) -> Void = { item in
            for (id, watching) in previousWatching {
              item.updateEpisode(id: id) { $0.watching = watching }
            }
          }
          var item = model.mediaItem
          restore(&item)
          model.mediaItem = item
          AppContext.shared.localProgressStore.updateSnapshot(for: model.mediaItemId, restore)
        }
        model.errorHandler.setError(error)
      }
    }
  }

  /// Drops the title from history so it stops cluttering Continue Watching.
  func clearFromContinueWatching() {
    guard external == nil else { return }  // nothing of kino.pub's on that page
    presentHud(systemImage: "trash", title: "Removed")
    // Paint Home immediately: drop the cached card, then clear local so overlay
    // cannot re-insert it. The store notify on `clear` is what Home assembles on.
    contentStore.removeCard(id: mediaItemId, from: .continueWatching)
    AppContext.shared.localProgressStore.clear(id: mediaItemId)
    runUserAction { model in
      do {
        try await model.actionsService.clearHistoryForItem(id: model.mediaItemId)
        model.contentStore.invalidate(family: .watch)
      } catch {
        model.errorHandler.setError(error)
      }
    }
  }

  /// Continue Watching paints from local tombstones immediately (Home already
  /// listens for `localWatchProgressDidChange`). The watch-family invalidate
  /// after the toggle returns is what matches the server. Without the tombstone,
  /// a film marked watched on this page stayed on Home: overlay re-inserted the
  /// in-progress playhead onto a card `watching/movies` no longer listed.
  @discardableResult
  private func recordLocalFinished(season: Int?, episode: Int?, durationSeconds: Int) -> LocalFinish {
    let written = AppContext.shared.localProgressStore.recordFinished(
      mediaId: mediaItemId,
      duration: Double(max(durationSeconds, 1)),
      season: season,
      episode: episode
    )
    return LocalFinish(written: written?.value, previous: written?.previous)
  }

  /// A finish written before kino.pub answered, and what stood before it.
  private struct LocalFinish {
    let written: WatchRecordValue?
    let previous: WatchRecordValue?
  }

  /// kino.pub refused the mark: the local finish goes, here and on the other devices,
  /// unless something newer replaced it meanwhile.
  private func revertLocalFinish(_ finish: LocalFinish?) {
    guard let finish, let written = finish.written else { return }
    AppContext.shared.localProgressStore.revertFinished(written, to: finish.previous)
  }

  /// Drops one episode from history so it stops cluttering Continue Watching.
  func hide(episode: Episode, season: Season) {
    runUserAction { model in
      do {
        try await model.actionsService.clearHistoryForMedia(id: episode.id)
        model.contentStore.invalidate(family: .watch)
      } catch {
        model.errorHandler.setError(error)
      }
    }
  }

  /// Bookmark folders live in `ContentStore` too (`.folder(id)`), so a toggle here
  /// needs both folders it affects to refetch next time Library is shown, not sit
  /// stale for up to 10 minutes.
  func toggleFolder(_ folder: Bookmark) {
    guard external == nil else { return }  // nothing of kino.pub's on that page
    let outcome = BookmarkFolderToggle.toggle(
      itemID: mediaItemId, folderID: folder.id, current: folderIDsContainingItem,
      service: itemsService, contentStore: contentStore
    ) { [weak self] previous, error in
      self?.folderIDsContainingItem = previous
      self?.errorHandler.setError(error)
    }
    folderIDsContainingItem = outcome.folderIDs
    hudToast = outcome.hud
  }

  /// Series follow state — `/v1/watching/togglewatchlist`, seeded from the item's own
  /// `in_watchlist` / `subscribed` flags. Distinct from bookmark folders (a shelf you
  /// file things on) and from watched (how far you got).
  public var isInWatchlist: Bool  {
    get { hero.isInWatchlist }
    set { hero.isInWatchlist = newValue }
  }

  func toggleWatchlist() {
    if external != nil {
      toggleLocalFollow()
      return
    }
    let previous = isInWatchlist
    isInWatchlist.toggle()
    libraryState.setWatchlist(itemId: mediaItemId, value: isInWatchlist)
    if isInWatchlist {
      FollowedSeriesStore.shared.observe(MediaCard(mediaItem), isFollowed: true)
      // Following is what new-episode notifications are for — ask now, not at launch.
      NotificationPermission.shared.requestInContext()
      presentHud(systemImage: "plus", title: "Added to Watchlist")
    } else {
      presentHud(systemImage: "minus", title: "Removed from Watchlist")
    }
    runUserAction { model in
      do {
        try await model.actionsService.toggleWatchlist(id: model.mediaItemId)
        model.contentStore.invalidate(family: .watch)
        // The badge and «Новые серии» count from this list: fetch it now, not at the
        // next tab switch or launch (2026-11-24).
        await WatchingListCache.shared.refreshFollowed(using: model.itemsService)
      } catch {
        model.isInWatchlist = previous
        model.libraryState.setWatchlist(itemId: model.mediaItemId, value: previous)
        model.errorHandler.setError(error)
      }
    }
  }

  /// A TMDB series' Follow: on the device (`LocalFollowStore`), no account needed — TMDB
  /// tells when the next episode is out (Sasha, 2026-12-18).
  private func toggleLocalFollow() {
    guard let entry = LocalFollow(item: mediaItem) else { return }
    isInWatchlist = LocalFollowStore.shared.toggle(entry)
    if isInWatchlist {
      NotificationPermission.shared.requestInContext()
      presentHud(systemImage: "plus", title: "Added to Watchlist")
    } else {
      presentHud(systemImage: "minus", title: "Removed from Watchlist")
    }
  }

  /// A press of the hero's Bookmarks, on every platform: out of every folder that holds
  /// the title, or into «Закладки» (made in the viewer's language the first time), with
  /// Safari's banner to move it elsewhere. Picking folders is the long press and «…»
  /// (Sasha, 2026-12-06).
  func toggleBookmark() {
    if external != nil {
      toggleLocalBookmark()
      return
    }
    BookmarkQuickAdd.toggle(
      itemID: mediaItemId,
      current: folderIDsContainingItem,
      services: .init(content: itemsService, actions: actionsService, contentStore: contentStore),
      update: { [weak self] in self?.folderIDsContainingItem = $0 },
      banner: { [weak self] in self?.showBookmarkBanner($0) },
      onError: { [weak self] in self?.errorHandler.setError($0) }
    )
  }

  /// The banner with this page's title on it, for the card in «Изменить закладку».
  private func showBookmarkBanner(_ banner: BookmarkAddedBanner) {
    var banner = banner
    banner.subject = BookmarkSubject(item: mediaItem)
    bookmarkBanner = banner
  }

  /// A TMDB page's Bookmarks: in or out of the device's «Закладки», synced by iCloud.
  /// The banner has no folder menu — there is only the one list.
  private func toggleLocalBookmark() {
    guard let entry = LocalBookmark(item: mediaItem) else { return }
    let added = LocalBookmarkStore.shared.toggle(entry)
    folderIDsContainingItem = added ? [LocalBookmarkStore.folderID] : []
    if added {
      showBookmarkBanner(BookmarkAddedBanner(itemID: mediaItemId, folderID: LocalBookmarkStore.folderID,
                                             folderTitle: BookmarkQuickAdd.defaultFolderTitle,
                                             isLocal: true))
    } else {
      showBookmarkBanner(BookmarkQuickAdd.removedBanner(itemID: mediaItemId, from: [LocalBookmarkStore.folderID]))
    }
  }

  /// Create a bookmark folder and put this item in it.
  func createFolderAndAdd(named name: String) {
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    runUserAction { model in
      do {
        let folderId = try await model.actionsService.createBookmarkFolder(title: title)
        try await model.itemsService.toggleBookmark(itemId: model.mediaItemId, folderId: folderId)
        NotificationPermission.shared.requestInContext()
        let wasSaved = !model.folderIDsContainingItem.isEmpty
        model.folderIDsContainingItem = BookmarkMembershipStore.shared.toggle(
          itemID: model.mediaItemId, folderID: folderId, serverHint: model.folderIDsContainingItem)
        if !wasSaved { DownloadWhenSaving.saved(itemID: model.mediaItemId) }
        // The folder list itself changed — the one case where this page fetches it.
        // `folders` follows the store, so the new folder lands in the menu here.
        await BookmarkFoldersStore.shared.reload(using: model.itemsService)
        model.contentStore.invalidateBookmarkMembership()
        model.presentHud(systemImage: "bookmark.fill", title: "Bookmarked")
      } catch {
        model.errorHandler.setError(error)
      }
    }
  }

  private func presentWatchedHud(nowWatched: Bool) {
    if nowWatched {
      presentHud(systemImage: "checkmark", title: "Watched")
    } else {
      // Never the eye (Sasha, 2026-12-13): watched is Apple's checkmark, undoing it the undo arrow.
      hudToast = HudToast(systemImage: MediaCardContextMenus.unwatchedGlyph,
                          title: "Hud_MarkedUnwatched".localized)
    }
  }

  private func presentHud(systemImage: String, title: String) {
    hudToast = HudToast(systemImage: systemImage, title: title.localized)
  }

  /// kino.pub exposes aggregate as `rating` + `rating_votes` (+ percentage); derive like/dislike
  /// from them and add the viewer's own thumb on top.
  private func seedVoteCounts() {
    switch libraryState.userVote(itemId: mediaItemId) {
    case true: myVote = .up
    case false: myVote = .down
    case nil: myVote = .none
    }
    if let votes = mediaItem.communityVotes {
      likeCount = votes.likes
      dislikeCount = votes.dislikes
    } else {
      likeCount = 0
      dislikeCount = 0
    }
    // The item's `rating`/`rating_votes` never include the viewer's own thumb; kino.pub's
    // site adds it on top, to the count, the total and so the percentage (Sasha,
    // 2026-11-29: site «5.6 / 9» = API 4 up / 4 down + his like). Do the same.
    switch myVote {
    case .up: likeCount += 1
    case .down: dislikeCount += 1
    case .none: break
    }
  }

  /// Opens the chooser, or — once a thumb is already cast — the reminder that
  /// kino.pub will not take it back.
  func askToVote() {
    guard external == nil else { return }  // nothing of kino.pub's on that page
    if myVote == .none {
      showsVoteChoice = true
    } else {
      showsVoteLockedNotice = true
    }
  }

  /// Confirm a specific thumb before casting (pointer platforms' ratings tile).
  func askToConfirmVote(up: Bool) {
    if myVote != .none {
      showsVoteLockedNotice = true
      return
    }
    pendingVoteUp = up
    showsVoteConfirm = true
  }

  /// Commit the thumb waiting on `showsVoteConfirm`.
  func confirmPendingVote() {
    let up = pendingVoteUp
    showsVoteConfirm = false
    vote(up: up)
  }

  /// Cast a like (`up: true` → `like=1`) or dislike. One-shot — can't switch or re-cast.
  func vote(up: Bool) {
    guard external == nil else { return }  // nothing of kino.pub's on that page
    let target: MediaItemUserVote = up ? .up : .down
    if myVote == target { return }
    if myVote != .none { return }

    myVote = target
    libraryState.setUserVote(itemId: mediaItemId, up: up)
    if up { likeCount += 1 } else { dislikeCount += 1 }
    hudToast = HudToast(systemImage: up ? "hand.thumbsup.fill" : "hand.thumbsdown.fill",
                        title: (up ? "Like" : "Dislike").localized)
    runUserAction { model in
      do {
        _ = try await model.actionsService.vote(id: model.mediaItemId, like: up ? 1 : 0)
        // The optimistic +1 is the viewer's own thumb on top of the item tally, the way
        // `seedVoteCounts` counts it on the next open; the reply's counts are not taken,
        // so the number does not jump between now and then. `voted == false` means it was
        // already cast elsewhere: still the viewer's thumb, still counted.
      } catch {
        model.myVote = .none
        model.libraryState.clearUserVote(itemId: model.mediaItemId)
        if up { model.likeCount = max(0, model.likeCount - 1) } else { model.dislikeCount = max(0, model.dislikeCount - 1) }
        model.errorHandler.setError(error)
      }
    }
  }
  
  /// Hands one playable to `DownloadsCenter` (HLS where the platform has it, else mp4)
  /// through `DownloadStarter`: the quality from Settings › Downloads (or the one picked
  /// when it asks), skip timings while online, the space check and the cellular rule.
  /// Returns whether the download was handed to the center.
  private func prepareAndStartDownload(item: DownloadableMediaItem) async -> Bool {
    guard FeatureFlags.downloadsEnabled else { return false }
    var quality: String?
    if DownloadAsk.quality {
      let duration = Self.durationSeconds(of: item)
      let options = await DownloadQualityOption.options(for: item.files, durationSeconds: duration)
      if options.count > 1 {
        guard let picked = await ask(.quality(options)) else { return false }
        quality = picked
      }
    }
    switch await DownloadStarter.start(item: item, quality: quality, confirm: { [weak self] bytes in
      await self?.ask(.cellular(bytes: bytes)) != nil
    }) {
    case .started: return true
    case .skipped, .declined: return false
    case .notEnoughSpace(let shortage):
      downloadShortage = shortage
      return false
    }
  }

  /// Puts a question about a download in front of the viewer (`DownloadPrompts`) and
  /// waits for the answer: the picked quality's label, «yes» for cellular, nil for Cancel.
  func ask(_ kind: DownloadPrompt.Kind) async -> String? {
    downloadPrompt?.answer(nil)
    let once = DownloadPrompt.Once()
    return await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
      downloadPrompt = DownloadPrompt(kind: kind) { [weak self] answer in
        guard once.take() else { return }
        self?.downloadPrompt = nil
        done.resume(returning: answer)
      }
    }
  }

  /// Runtime of what `item` downloads: the episode's, else the film's.
  static func durationSeconds(of item: DownloadableMediaItem) -> Int {
    let title = item.mediaItem
    if let season = item.watchingMetadata.season, let video = item.watchingMetadata.video,
       let episode = title.seasons?.first(where: { $0.number == season })?
        .episodes.first(where: { $0.number == video }) {
      return episode.duration
    }
    if let video = item.watchingMetadata.video,
       let film = title.videos?.first(where: { $0.number == video }) {
      return film.duration
    }
    return Int(title.mediaEntity.runtime ?? 0)
  }

  /// SkipDB / TheIntroDB while the download is enqueued — stored on the meta for offline play.
  static func fetchSkipSegmentsForDownload(
    item: DownloadableMediaItem,
    service: MetadataService
  ) async -> (SkipSegments?, Bool) {
    guard SkipSegmentsPreview.isAvailable(for: item.mediaItem) else { return (nil, false) }
    var playing: any PlayableItem = item.mediaItem
    var duration = item.mediaItem.mediaEntity.runtime ?? 0
    if let season = item.watchingMetadata.season,
       let video = item.watchingMetadata.video,
       let ep = item.mediaItem.seasons?
        .first(where: { $0.number == season })?
        .episodes.first(where: { $0.number == video }) {
      playing = ep.stamped(season: season, mediaId: item.mediaItem.id,
                           seriesTitle: item.mediaItem.localizedTitle)
      duration = Double(ep.duration)
    }
    guard let enrichment = PlaybackMediaContext.enrichment(
      playing: playing, title: item.mediaItem, isTrailer: false
    ) else { return (nil, true) }
    let segments = await PlaybackMediaContext.skipSegments(
      for: enrichment, durationSeconds: duration, service: service)
    return (segments, true)
  }

  /// Downloads every episode of a season (links resolved first). Non-TV only.
  func startSeasonDownload(mediaId: Int, seriesTitle: String, season: Season, quality: String?) {
    startSeasonsDownload(mediaId: mediaId, seriesTitle: seriesTitle, seasons: [season], quality: quality)
  }

  /// Several seasons as one request, so they are measured against free space together
  /// and a shortage is asked about once.
  func startSeasonsDownload(mediaId: Int, seriesTitle: String, seasons: [Season], quality: String?) {
#if !os(tvOS)
    guard FeatureFlags.downloadsEnabled else { return }
    let numbers = Set(seasons.map(\.number))
    guard preparingSeasonDownloads.isDisjoint(with: numbers) else { return }
    NotificationPermission.shared.requestInContext()
    // Every episode still to fetch spins at once, until its transfer is handed over.
    let center = AppContext.shared.downloadsCenter
    let keys = Set(seasons.flatMap { season in
      season.episodes.filter {
        center.activity(itemID: mediaId, season: season.number, video: $0.number) == nil
          && center.downloadedTitle(itemID: mediaId, season: season.number, video: $0.number) == nil
      }.map { Self.episodeDownloadKey(season: season.number, episode: $0.number) }
    })
    preparingSeasonDownloads.formUnion(numbers)
    preparingEpisodeDownloads.formUnion(keys)
    let service = itemsService
    let title = mediaItem
    runUserAction { model in
      defer {
        model.preparingSeasonDownloads.subtract(numbers)
        model.preparingEpisodeDownloads.subtract(keys)
      }
      var quality = quality
      if quality == nil, DownloadAsk.quality {
        let labels = SeasonDownloadManager.availableQualities(in: seasons.flatMap(\.episodes))
        if labels.count > 1 {
          guard let picked = await model.ask(.quality(labels.map { DownloadQualityOption(label: $0, bytes: nil) }))
          else { return }
          quality = picked
        }
      }
      let outcome = await AppContext.shared.seasonDownloadManager.downloadSeasons(
        mediaId: mediaId,
        seriesTitle: seriesTitle,
        seasons: seasons,
        quality: quality,
        using: service,
        title: title,
        confirmCellular: { bytes in await model.ask(.cellular(bytes: bytes)) != nil }
      )
      if case .notEnoughSpace(let shortage) = outcome {
        model.downloadShortage = shortage
      }
    }
#endif
  }

  // MARK: - Hero download / bulk mark

  /// Video + season the hero download circle speaks for (current playable).
  var currentDownloadTarget: (video: Int?, season: Int?) {
    if let (season, episode) = mediaItem.primaryEpisode {
      return (episode.number, season.number)
    }
    return (mediaItem.primaryVideo?.number, nil)
  }

  /// `nil` when downloads are off for this platform / flag.
  var downloadPhase: MediaActionDownloadPhase? {
#if os(tvOS)
    return nil
#else
    guard FeatureFlags.downloadsEnabled else { return nil }
    let target = currentDownloadTarget
    switch libraryState.downloadStatus(
      itemId: mediaItemId,
      video: target.video,
      season: target.season
    ) {
    case .none: return isPreparingDownload ? .preparing : .idle
    case .downloading(let progress): return .downloading(progress: progress)
    case .downloaded: return .downloaded
    }
#endif
  }

  /// When the episode a viewer who has watched everything is waiting for comes out: the
  /// next one in the season kino.pub is on, by TMDB — ahead, or already aired and not
  /// uploaded yet. Nil when the next episode opens another season (Sasha, 2026-10-03:
  /// "в рамках последнего просмотренного сезона") or has no date. Drives Follow as the
  /// primary action.
  ///
  /// The season's schedule answers it once it has loaded (`fetchData` asks for the last
  /// season's); until then TMDB's next-to-air episode does, when it is in that season.
  var awaitedEpisodeAirDate: Date? {
    guard let lastSeason = mediaItem.seasons?.last else { return nil }
    if !officialEpisodes.isEmpty {
      let alignment = KinoEpisodeGrid.alignment(seasons: mediaItem.seasons ?? [], official: officialEpisodes)
      if let date = alignment.firstHoleAirDate(blockID: lastSeason.id) { return date }
    }
    return Self.awaitedEpisodeAirDate(
      kinoEpisodeNumbers: lastSeason.episodes.map(\.number),
      schedule: seasonSchedules[lastSeason.number],
      nextEpisode: externalMetadata.nextEpisode,
      tmdbSeason: tmdbSeasonNumber(forKinoSeason: lastSeason.number)
    )
  }

  /// TMDB's word on the episode Play would open — its name and overview lead the hero's
  /// synopsis once the viewer is into the series (Sasha, 2026-11-08). Nil until the
  /// grid has aligned with TMDB's episodes, or for a film.
  var primaryEpisodeSchedule: EpisodeSchedule? {
    guard let (season, episode) = mediaItem.primaryEpisode else { return nil }
    return schedule(for: episode, in: season)
  }

  /// `awaitedEpisodeAirDate` without the model around it.
  static func awaitedEpisodeAirDate(kinoEpisodeNumbers: [Int],
                                    schedule: [EpisodeSchedule]?,
                                    nextEpisode: EpisodeRef?,
                                    tmdbSeason: Int?) -> Date? {
    let lastOnKino = kinoEpisodeNumbers.max() ?? 0
    if let next = schedule?
      .filter({ $0.episodeNumber > lastOnKino })
      .min(by: { $0.episodeNumber < $1.episodeNumber }),
       let date = next.airDate {
      return date
    }
    if let next = nextEpisode, let tmdbSeason,
       next.seasonNumber == tmdbSeason, next.episodeNumber > lastOnKino {
      return next.airDate
    }
    return nil
  }

  /// Start the current title / episode at the best available file. The circle spins
  /// from the press until the transfer is running, and a toast says it has started.
  func startCurrentDownload() {
    guard external == nil else { return }  // nothing of kino.pub's on that page
#if os(tvOS)
    return
#else
    guard FeatureFlags.downloadsEnabled, !isPreparingDownload else { return }
    isPreparingDownload = true
    let primaryEpisode = mediaItem.primaryEpisode
    let primaryVideo = mediaItem.primaryVideo
    let service = itemsService
    runUserAction { model in
      defer { model.isPreparingDownload = false }
      let item: DownloadableMediaItem
      if let (season, episode) = primaryEpisode {
        guard let prepared = await model.downloadableEpisode(episode, in: season, using: service) else { return }
        item = prepared.0
      } else {
        guard let video = primaryVideo, Self.preferredDownloadFile(in: video.files) != nil else { return }
        item = DownloadableMediaItem(
          name: model.mediaItem.localizedTitle,
          files: video.files,
          mediaItem: model.mediaItem,
          watchingMetadata: WatchingMetadata(id: model.mediaItemId, video: video.number, season: nil)
        )
      }
      if await model.prepareAndStartDownload(item: item) {
        model.presentHud(systemImage: "arrow.down.circle", title: "Downloading")
      }
    }
#endif
  }

  /// One episode with its links filled in, ready for `prepareAndStartDownload`. A series
  /// page comes without links (`nolinks=1`): without the resolver this found no link in
  /// the episode and quietly did nothing.
  private func downloadableEpisode(_ episode: Episode, in season: Season,
                                   using service: VideoContentService) async -> (DownloadableMediaItem, FileInfo)? {
    let episode = await MediaLinksResolver.shared.filled(episode, using: service)
    guard let best = Self.preferredDownloadFile(in: episode.files) else { return nil }
    let item = DownloadableMediaItem(
      name: "S\(season.number)E\(episode.number)",
      files: episode.files,
      mediaItem: mediaItem,
      watchingMetadata: WatchingMetadata(id: mediaItemId, video: episode.number, season: season.number)
    )
    return (item, best)
  }

  static func episodeDownloadKey(season: Int, episode: Int) -> String { "\(season)|\(episode)" }

  /// The download sheet's per-episode button: this one episode, at the best file. Its
  /// button spins until the transfer is running.
  func downloadEpisode(_ episode: Episode, in season: Season) {
#if !os(tvOS)
    guard external == nil, FeatureFlags.downloadsEnabled else { return }
    let key = Self.episodeDownloadKey(season: season.number, episode: episode.number)
    guard !preparingEpisodeDownloads.contains(key) else { return }
    preparingEpisodeDownloads.insert(key)
    let service = itemsService
    runUserAction { model in
      defer { model.preparingEpisodeDownloads.remove(key) }
      guard let prepared = await model.downloadableEpisode(episode, in: season, using: service) else { return }
      _ = await model.prepareAndStartDownload(item: prepared.0)
    }
#endif
  }

  /// Removes one episode's finished download.
  func deleteEpisodeDownload(_ episode: Episode, in season: Season) {
#if !os(tvOS)
    deleteDownload(video: episode.number, season: season.number)
#endif
  }

  func pauseCurrentDownload() {
#if os(tvOS)
    return
#else
    let target = currentDownloadTarget
    let center = AppContext.shared.downloadsCenter
    guard let activity = center.activities.first(where: {
      $0.meta.id == mediaItemId
        && $0.meta.metadata.video == target.video
        && $0.meta.metadata.season == target.season
    }) else { return }
    // A pause keeps what was fetched (HLS suspends its task, mp4 keeps resume data);
    // tapping a paused circle continues it.
    if activity.isActive {
      center.pause(activity)
    } else {
      center.resume(activity)
    }
#endif
  }

  func deleteCurrentDownload() {
#if os(tvOS)
    return
#else
    let target = currentDownloadTarget
    deleteDownload(video: target.video, season: target.season)
#endif
  }

#if !os(tvOS)
  private func deleteDownload(video: Int?, season: Int?) {
    libraryState.deleteDownload(itemId: mediaItemId, video: video, season: season)
    if let season, let video {
      let key = "\(mediaItemId)|\(season)|\(video)"
      AutomaticDownloadExclusions.shared.set(key, excluded: true)
      AutoContinueDownloads.forget(key: key)
    }
    AppContext.shared.downloadsCenter.reloadDownloaded()
  }
#endif

  func downloadSeason(_ season: Season) {
    guard !isExternal else { return }
    startSeasonDownload(
      mediaId: mediaItemId,
      seriesTitle: mediaItem.localizedTitle,
      season: season,
      quality: nil
    )
  }

  func downloadUnwatchedInSeason(_ season: Season) {
    let unwatched = season.episodes.filter { !$0.isWatched }
    guard !unwatched.isEmpty else { return }
    var filtered = Season(
      id: season.id,
      title: season.title,
      number: season.number,
      watching: season.watching,
      episodes: unwatched
    )
    filtered.mediaId = season.mediaId
    downloadSeason(filtered)
  }

  func downloadAllEpisodes() {
    guard let seasons = mediaItem.seasons, !seasons.isEmpty else { return }
    startSeasonsDownload(mediaId: mediaItemId, seriesTitle: mediaItem.localizedTitle,
                         seasons: seasons, quality: nil)
  }

  /// Marks only still-unwatched episodes in the season (no-op when already complete).
  func markUnwatchedInSeason(_ season: Season) {
    guard season.episodes.contains(where: { !$0.isWatched }) else { return }
    toggleWatched(season: season)
  }

  func markAllEpisodesWatched() {
    guard let seasons = mediaItem.seasons else { return }
    for season in seasons where season.episodes.contains(where: { !$0.isWatched }) {
      toggleWatched(season: season)
    }
  }

  /// «Все серии до»: every episode up to this one, earlier seasons too, marked watched
  /// (Sasha's menu glossary, 2026-12-06). Earlier seasons take the API's bulk toggle, which
  /// completes a part-watched season; this season goes episode by episode, since the bulk
  /// one would mark the episodes after this one too.
  func markWatched(upTo episode: Episode, in season: Season) {
    guard !isExternal, let seasons = mediaItem.seasons else { return }
    let earlier = seasons.filter { $0.number < season.number && $0.episodes.contains { !$0.isWatched } }
    let current = seasons.first { $0.id == season.id }?.episodes
      .filter { $0.number <= episode.number && !$0.showsWatched } ?? []
    guard !earlier.isEmpty || !current.isEmpty else { return }
    let marked = earlier.flatMap(\.episodes) + current
    let previous = Dictionary(marked.map { ($0.id, $0.watched) }, uniquingKeysWith: { first, _ in first })
    let resumePoints = marked.filter { $0.watchProgress.resumeFraction != nil }
    let seasonOf = Dictionary(seasons.flatMap { s in s.episodes.map { ($0.id, s.number) } },
                              uniquingKeysWith: { first, _ in first })
    // The page's payload only, as a season mark does: the episodes' own library overrides
    // would write the whole library file once per episode.
    setWatched(previous.mapValues { _ in 1 })
    presentWatchedHud(nowWatched: true)
    let finish = recordLocalFinished(season: season.number, episode: episode.number,
                                     durationSeconds: episode.duration)
    runUserAction { model in
      do {
        for one in earlier {
          _ = try await model.actionsService.toggleWatching(id: model.mediaItemId, video: nil, season: one.number)
        }
        for one in current where one.watched <= 0 {
          _ = try await model.actionsService.toggleWatching(id: model.mediaItemId, video: one.number,
                                                      season: season.number)
        }
        for resume in resumePoints {
          try await model.actionsService.markWatch(id: model.mediaItemId, time: resume.duration,
                                             video: resume.number, season: seasonOf[resume.id])
        }
        model.markOnServers(watched: true, episodes: marked.compactMap { one in seasonOf[one.id].map { ($0, one.number) } })
        HomeCatalog.forgetTitleDetails(model.mediaItemId)
        model.contentStore.invalidate(family: .watch)
        var refreshed = try await model.itemsService.fetchDetails(for: "\(model.mediaItemId)").item
        refreshed.stampSeasons()
        model.mediaItem = refreshed
        AppContext.shared.localProgressStore.cacheItem(refreshed)
        model.isWatched = model.mediaItem.playbackAction == .playAgain
      } catch {
        // Some toggles may have landed: kino.pub's own flags, not the old ones, or a retry
        // would flip those back. Without them the marks stay as shown (the next load
        // corrects them), never the old flags.
        if var refreshed = try? await model.itemsService.fetchDetails(for: "\(model.mediaItemId)").item {
          refreshed.stampSeasons()
          // The last mark did not land: its local finish goes, or the next copy opened
          // here or on another device would start past it.
          let landed = refreshed.seasons?.first { $0.number == season.number }?.episodes
            .first { $0.number == episode.number }?.isWatched ?? true
          if !landed { model.revertLocalFinish(finish) }
          model.mediaItem = refreshed
          AppContext.shared.localProgressStore.cacheItem(refreshed)
          model.isWatched = model.mediaItem.playbackAction == .playAgain
        }
        model.errorHandler.setError(error)
      }
    }
  }

  private static func preferredDownloadFile(in files: [FileInfo]) -> FileInfo? {
    files.max(by: { $0.downloadRank < $1.downloadRank })
  }

}

extension MediaIdentity {
  init(mediaItem: MediaItem) {
    self.init(
      kinopubId: mediaItem.id,
      // kino.pub sends 0 for "no id" on some titles.
      imdb: mediaItem.imdb.flatMap { $0 > 0 ? TMDBIDFormatter.imdbString(from: $0) : nil },
      kinopoisk: mediaItem.kinopoisk,
      title: mediaItem.localizedTitle,
      originalTitle: mediaItem.originalTitle,
      year: mediaItem.year,
      isSeries: mediaItem.isSeries,
      runtimeMinutes: mediaItem.duration.average > 0
        ? Int((mediaItem.duration.average / 60).rounded())
        : nil,
      isAnime: mediaItem.presentation.isAnime
    )
  }
}

// MARK: - A title kino.pub does not have

extension MediaItem {
  /// Whether this is a series, on a page Кинопаб has nothing for too: `isSeries` goes by the
  /// seasons Кинопаб sent, and a stand-in item has none.
  var isSeriesTitle: Bool { ExternalTitle(itemID: id)?.isSeries ?? isSeries }
}

/// A title opened from its TMDB id alone: not on kino.pub, in an actor's filmography (Sasha,
/// 2026-11-29: «можем открывать полностью тайтлы которые недоступны на кинопабе»). The page
/// is the usual one, drawn from TMDB and the sources after it; Play is «Где смотреть».
///
/// It travels as an ordinary `Route.details` with a stand-in `MediaItem` whose id says
/// which TMDB title it is, so the stacks, the model cache and the backdrop key need nothing
/// of their own. Those ids sit far below kino.pub's (positive) and the filmography's.
struct ExternalTitle: Hashable, Sendable {
  let tmdbID: Int
  let isSeries: Bool

  static let idBase = 1_000_000_000

  init(tmdbID: Int, isSeries: Bool) {
    self.tmdbID = tmdbID
    self.isSeries = isSeries
  }

  /// The title a stand-in item's id names; nil for every kino.pub id.
  init?(itemID: Int) {
    guard itemID <= -Self.idBase else { return nil }
    let packed = -itemID - Self.idBase
    guard packed / 2 > 0 else { return nil }
    tmdbID = packed / 2
    isSeries = packed % 2 == 1
  }

  /// `movie/603`, `tv/1399`: how the worker and `MediaIdentity.linkedTMDB` name it.
  var tmdbKey: String { "\(isSeries ? "tv" : "movie")/\(tmdbID)" }

  var itemID: Int { -(Self.idBase + tmdbID * 2 + (isSeries ? 1 : 0)) }

  /// Out or not, as the list the title was opened from dated it (TMDB's release day), by
  /// stand-in item id. The page decides «Где смотреть» or «Открыть на TMDB» from it at
  /// once, instead of swapping the button when TMDB's details answer (Sasha, 2026-12-04).
  @MainActor static var releasedHints: [Int: Bool] = [:]

  /// The day the opener named for a title still to come, by stand-in item id: the hero
  /// writes it in place of the year from the first frame («18 декабря 2027»).
  @MainActor static var releaseDayHints: [Int: Date] = [:]

  /// TMDB's score and votes as the opener's card showed them, by stand-in item id: the
  /// page's TMDB score from the first frame, not after its TMDB call (Sasha, 2026-12-14).
  @MainActor static var tmdbScoreHints: [Int: (rating: Double, votes: Int?)] = [:]

  /// Opened from a list that knew no day and no year for it (a person's credit of a film
  /// only announced: Fortune, Counting Miracles): not out, «Скоро», from the first frame —
  /// TMDB's details may still say otherwise, unlike a dated hint (Sasha, 2026-12-05).
  @MainActor static var undatedHints: Set<Int> = []

  /// Records how the opener dated the title: by its day when it had one, else as undated.
  @MainActor static func noteRelease(itemID: Int, day: Date?, now: Date = Date()) {
    if let day {
      releasedHints[itemID] = day <= now
      releaseDayHints[itemID] = day
      undatedHints.remove(itemID)
    } else {
      undatedHints.insert(itemID)
    }
  }

  /// The seasons a series' rail is drawn from: TMDB's numbered ones with episodes (specials
  /// left out, as kino.pub leaves them), each empty — every episode comes from TMDB's grid
  /// as one there is nothing to play for. Ids are the season numbers, outside kino.pub's.
  static func seasons(_ summaries: [SeasonSummary]) -> [Season]? {
    let numbered = summaries
      .filter { $0.seasonNumber > 0 && ($0.episodeCount ?? 0) > 0 }
      .sorted { $0.seasonNumber < $1.seasonNumber }
    guard !numbered.isEmpty, let watching = unwatchedSeason else { return nil }
    return numbered.map {
      Season(id: $0.seasonNumber, title: "", number: $0.seasonNumber, watching: watching, episodes: [])
    }
  }

  /// Stands over TMDB's specials in the episode list. Its id is outside kino.pub's, TMDB's
  /// and the rail's own stand-ins (`SeasonsRailView.gapSeasons`).
  static let specialsSeason: Season? = unwatchedSeason.map {
    Season(id: -1_900_000_000, title: "", number: 0, watching: $0, episodes: [])
  }

  /// `SeasonWatching`'s memberwise init is internal to `KinoPubBackend`.
  private static let unwatchedSeason: SeasonWatching? =
    try? JSONDecoder().decode(SeasonWatching.self, from: Data(#"{"status":-1}"#.utf8))

  /// TMDB's page of the title, for Play on one not out yet and for «Перейти в».
  var tmdbPageURL: URL? { URL(string: "https://www.themoviedb.org/\(tmdbKey)") }

  /// Sources not asked for such a title: skip times and Plex's files are for playing, AniLibria's releases for playing anime (kino.pub's files, never here).
  static let unaskedSources: Set<MetadataSourceID> = [
    .skipDB, .introdb, .introDBApp, .aniSkip, .animeSkip, .aniLibria, .yummyAnime, .plex,
  ]

  /// …and for one not out yet, every source that rates, reviews or sells it: nobody has seen
  /// it, and those that find a title by its name matched the wrong film.
  static let unreleasedUnaskedSources: Set<MetadataSourceID> = [
    .soap4me, .trakt, .omdb, .douban, .myShows, .must, .yandex, .ivi, .okko, .kion, .wink, .amediateka, .simkl, .wetrakr, .kinoMail, .myAnimeList,
    .kinopoiskLive, .criticsLive, .advisory,
  ]

  /// Not out yet: TMDB's status says so («Planned», «In Production», «Post Production»,
  /// «Rumored»), or its first date is still ahead; with neither, a year ahead of this one.
  static func isUnreleased(_ meta: TitleMetadata, year: Int, now: Date = Date()) -> Bool {
    if let status = meta.status?.lowercased() {
      if ["planned", "in production", "post production", "rumored", "announced", "pilot"].contains(status) {
        return true
      }
      // Out somewhere, whatever the date TMDB names in Russia (Sandiwara: «Released» in
      // February, «31 марта 2027» here).
      if ["released", "ended", "canceled"].contains(status) { return false }
      // «Returning Series» is also what TMDB says of a renewed show whose first episode is
      // still ahead (Noorzai, «с 2027 · продлён»): its first air day decides.
      if status == "returning series" {
        guard let first = meta.firstAirDate else { return false }
        return first > now
      }
    }
    if let date = meta.releaseDate ?? meta.firstAirDate { return date > now }
    // No day and no year anywhere: only announced.
    guard year > 0 else { return true }
    return year > Calendar.current.component(.year, from: now)
  }

  /// What the hero writes in place of the year for a title not out yet: its day, else its
  /// year, else «Скоро» (Sasha, 2026-12-05: «неизвестно когда… показать как дату «Скоро»»).
  static func upcomingLabel(day: Date?, year: Int) -> String {
    if let day { return ReleaseDayText(day).formatted() }
    if year > 0 { return String(year) }
    return "Coming soon".localized
  }

  /// The year TMDB dates the title by: a series' first air day, a film's release day.
  static func year(_ meta: TitleMetadata, isSeries: Bool) -> Int? {
    guard let day = isSeries ? (meta.firstAirDate ?? meta.releaseDate) : (meta.releaseDate ?? meta.firstAirDate) else {
      return nil
    }
    // TMDB's dates are days, parsed at UTC midnight: read the year there, not in the device's
    // zone (1 January would be the year before west of UTC).
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    return utc.component(.year, from: day)
  }

  /// TMDB's genres, written as kino.pub would file them, so the stand-in is presented by its
  /// kind like any kino.pub title (`MediaPresentationProfile`): without them every one was a
  /// film, and an anime showed its voice actors as the cast instead of its characters (Sasha,
  /// 2026-12-04). A Japanese animation is anime. A cast that is mostly voices is drawn
  /// whatever TMDB files it under — a documentary's voice is its narrator, so not there:
  /// «если там так много войсов то это не актерский состав а персонажи по умолчанию».
  static func genres(_ meta: TitleMetadata) -> [TypeClass] {
    var ids = meta.genres.filter(\.isMapped).map(\.id)
    let isDocumentary = ids.contains("documentary")
    if !isDocumentary, !ids.contains("animation"), TitleCharacter.isMostlyVoices(meta.cast) {
      ids.append("animation")
    }
    if ids.contains("animation"), !ids.contains("anime"), meta.originalLanguage?.lowercased() == "ja" {
      ids.insert("anime", at: 0)
    }
    var seen = Set<String>()
    return ids.compactMap { id -> TypeClass? in
      guard seen.insert(id).inserted, let genre = GenreVocabulary.genre(id: id) else { return nil }
      let kinopub = GenreVocabulary.kinopubIDs(ofGenre: id).first ?? 0
      return TypeClass(id: kinopub, title: genre.name.ru)
    }
  }

  /// The page's two names: the opener's, with TMDB's original where the opener had only
  /// one name, and TMDB's own name in the app's language where the opener's was that
  /// original — unless TMDB left it in a script neither Latin nor Cyrillic.
  static func names(seeded: (localized: String, original: String),
                    localized: String?, original: String?) -> (localized: String, original: String) {
    let seededPair = !seeded.original.isEmpty && seeded.original != seeded.localized
    let original = seededPair ? seeded.original : (original ?? seeded.original)
    var name = seeded.localized
    if name.isEmpty || name == original, let localized, !localized.isEmpty, !isUntranslatedScript(localized) {
      name = localized
    }
    return (name.isEmpty ? original : name, original)
  }

  static func isUntranslatedScript(_ name: String) -> Bool {
    name.unicodeScalars.contains { scalar in
      scalar.properties.isAlphabetic && !(scalar.value < 0x0250 || (0x0400...0x052F).contains(scalar.value))
    }
  }

  /// The stand-in the page draws until TMDB answers, and with TMDB's text after.
  /// - Parameter scores: the card's IMDb and Kinopoisk numbers (our rows carry them), so the
  ///   page shows what the card it opened from showed instead of «Оценок нет» until the
  ///   other sources answer (Sasha, 2026-12-14).
  func item(title: String, originalTitle: String?, year: Int?, posterURL: String?,
            plot: String = "", imdb: String? = nil, runtimeMinutes: Int? = nil,
            countryCodes: [String] = [], genres: [TypeClass] = [],
            scores: CardScores = CardScores()) -> MediaItem {
    let original = originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let full = original.isEmpty || original == title ? title : "\(title) / \(original)"
    let poster = posterURL ?? ""
    let seconds = TimeInterval((runtimeMinutes ?? 0) * 60)
    // Short names as kino.pub writes them («США», not «Соединенные Штаты Америки»): the same
    // table «Где смотреть» uses (WhereToWatchPreferences.countryName).
    let countries = countryCodes.enumerated().compactMap { index, code -> Country? in
      let name = WhereToWatchPreferences.countryName(code.uppercased())
      guard name != code.uppercased() else { return nil }
      return Country(id: -(index + 1), title: name)
    }
    return MediaItem(
      id: itemID, type: isSeries ? "serial" : "movie", subtype: "", title: full, year: year ?? 0,
      cast: "", director: "", genres: genres, countries: countries, voice: nil,
      duration: Duration(average: seconds, total: seconds), langs: 0, quality: 0, plot: plot,
      imdb: imdb.flatMap { Int($0.dropFirst(2)) } ?? scores.imdb,
      imdbRating: scores.imdbRating, imdbVotes: scores.imdbVotes,
      kinopoisk: scores.kinopoisk, kinopoiskRating: scores.kinopoiskRating,
      kinopoiskVotes: scores.kinopoiskVotes,
      rating: 0, ratingVotes: 0, ratingPercentage: 0, views: 0, comments: 0,
      posters: Posters(small: poster, medium: poster, big: poster),
      trailer: nil, finished: false, advert: false, poorQuality: false,
      createdAt: 0, updatedAt: 0, inWatchlist: nil, subscribed: nil, ac3: nil,
      bookmarks: nil, seasons: nil, videos: nil)
  }

  /// What a card already says of a title kino.pub does not have: the ids and scores its
  /// row brought, carried into the item its page opens with and kept through every
  /// TMDB step (`showExternalTitle`).
  struct CardScores: Equatable {
    var imdb: Int?
    var imdbRating: Double?
    var imdbVotes: Int?
    var kinopoisk: Int?
    var kinopoiskRating: Double?
    var kinopoiskVotes: Int?

    init(imdb: Int? = nil, imdbRating: Double? = nil, imdbVotes: Int? = nil,
         kinopoisk: Int? = nil, kinopoiskRating: Double? = nil, kinopoiskVotes: Int? = nil) {
      self.imdb = imdb
      self.imdbRating = imdbRating
      self.imdbVotes = imdbVotes
      self.kinopoisk = kinopoisk
      self.kinopoiskRating = kinopoiskRating
      self.kinopoiskVotes = kinopoiskVotes
    }

    /// The ones `item` holds now — what the next step's item keeps.
    init(_ item: MediaItem) {
      self.init(imdb: item.imdb, imdbRating: item.imdbRating, imdbVotes: item.imdbVotes,
                kinopoisk: item.kinopoisk, kinopoiskRating: item.kinopoiskRating,
                kinopoiskVotes: item.kinopoiskVotes)
    }
  }
}

/// A video Lampac found for a «Где смотреть» service, and the source that found it.
struct LampacOffer {
  let balancer: LampacBalancer
  let file: LampacFile
}

#if os(iOS) || os(visionOS)
/// Title pages ready before they are opened (Sasha, 2026-12-14: «Подгружать для видимых
/// карточек» — the page should arrive whole, as the Apple TV app's does). When the cards on
/// screen stop changing — the scroll stopped — the newest ~6 titles among them get, through
/// our worker only:
/// - the hero's backdrop, decoded at the size the hero last decoded one
///   (`TitleHeroDecode`) — the same memory-cache entry the page asks for, so it opens on
///   its picture; before any title page this session, the bytes only;
/// - the hero's logo, at its own decode;
/// - TMDB's step of the page's metadata (`MetadataService`, cached and de-duplicated by
///   TMDB id), which is what the page draws first.
///
/// Never kino.pub: no `/v1/items/{id}` for a card that may never be opened. Nothing runs
/// per frame: lazy stacks report a card only as it enters and leaves (`ZoomSourceRegistry`),
/// and any change cancels the pending pass, so a scroll in progress asks for nothing.
@MainActor
enum TitlePagePrefetch {
  static let batch = 6
  static let settle: Swift.Duration = .milliseconds(350)

  /// Titles with a card on screen, newest last.
  private static var shown: [Int] = []
  /// The cards on screen, each with its title: a title stays shown while any of its
  /// cards is (Home's copy leaves as a grid over it brings its own).
  private static var cards: [String: Int] = [:]
  /// Titles already warmed this session (bounded).
  private static var warmed: Set<Int> = []
  private static var pending: Task<Void, Never>?

  /// A memory warning emptied the picture cache: what was warmed is warmed again when its
  /// card is next on screen.
  static func forgetPictures() { warmed = [] }

  /// Something covers every card — What's New over a fresh launch: the cards under it are
  /// not seen, so nothing is warmed until it goes (Sasha, 2026-12-20: «Лол префетч… не было
  /// на экране нихуя кроме… попапа новинок»).
  static var isCovered = false {
    didSet { if oldValue, !isCovered { schedule() } }
  }

  static func install() {
    ZoomSourceRegistry.onVisibleChange = { id, card, isVisible in note(id, card: card, isVisible: isVisible) }
    // The long-press peek names the country and genres a card lacks from the same TMDB
    // answer this prefetch warmed for it (Sasha 2026-12-18).
    MediaCardPeekFacts.fetch = { card in await peekFacts(card) }
  }

  /// TMDB's country and genres for a card's peek: cached when the card was on screen long
  /// enough to be warmed, one small TMDB answer otherwise. Nothing from Кинопаб.
  private static func peekFacts(_ card: MediaCard) async -> MediaCardPeekFacts.Facts? {
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled,
          let identity = identity(card.itemID, item: item(card.itemID), card: card) else { return nil }
    let meta = await AppContext.shared.metadataService.metadata(for: identity, only: [.tmdb], excluding: [], base: nil)
    let country = meta.productionCountries.first.map { WhereToWatchPreferences.countryName($0.uppercased()) }
    let genres = meta.genres.filter(\.isMapped)
    guard country != nil || !genres.isEmpty else { return nil }
    return MediaCardPeekFacts.Facts(country: country, genres: genres)
  }

  /// How TMDB is asked of a title: a TMDB-only card by its TMDB id, a Кинопаб one by its IMDb id.
  private static func identity(_ id: Int, item: MediaItem?, card: MediaCard? = nil) -> MediaIdentity? {
    if let external = ExternalTitle(itemID: id) {
      return MediaIdentity(kinopubId: id, imdb: nil, kinopoisk: nil,
                           title: item?.localizedTitle ?? card?.title ?? "",
                           originalTitle: item?.originalTitle ?? card?.originalTitle ?? "",
                           year: item?.year ?? card?.year ?? 0, isSeries: external.isSeries,
                           linkedTMDB: external.tmdbKey)
    }
    if let item, (item.imdb ?? 0) > 0 { return MediaIdentity(mediaItem: item) }
    if let card, let imdb = card.imdbID, imdb > 0 {
      return MediaIdentity(kinopubId: id, imdb: TMDBIDFormatter.imdbString(from: imdb),
                           kinopoisk: card.kinopoiskID, title: card.title,
                           originalTitle: card.originalTitle ?? "", year: card.year ?? 0,
                           isSeries: card.isSeries)
    }
    return nil
  }

  private static func note(_ id: String, card: String, isVisible: Bool) {
    guard id.hasPrefix("media-"), let itemID = Int(id.dropFirst("media-".count)) else { return }
    if isVisible {
      guard cards.updateValue(itemID, forKey: card) == nil else { return }
      shown.removeAll { $0 == itemID }
      shown.append(itemID)
    } else {
      guard cards.removeValue(forKey: card) != nil else { return }
      if !cards.values.contains(itemID) { shown.removeAll { $0 == itemID } }
    }
    schedule()
  }

  private static func schedule() {
    pending?.cancel()
    pending = Task {
      try? await Task.sleep(for: settle)
      guard !Task.isCancelled else { return }
      await run()
    }
  }

  /// Whether the device can spare it now (Sasha, 2026-12-14: «выключишь там когда
  /// нагрузка… или на слабых… короче умнее»). Nothing in Low Power Mode, when the device
  /// is hot (thermal `.serious` or worse), on Low Data Mode or under 4 GB of memory —
  /// the page then loads when opened, as it always did. On cellular / a hotspot only the
  /// small TMDB answer, no pictures.
  private enum Budget { case none, metadataOnly, full }

  private static var budget: Budget {
    let process = ProcessInfo.processInfo
    if process.isLowPowerModeEnabled
        || process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        || process.physicalMemory < 4 << 30
        || AmbientVideoPolicy.shared.isConstrainedNetwork {
      return .none
    }
    return AmbientVideoPolicy.shared.isCheapNetwork ? .full : .metadataOnly
  }

  private static func run() async {
    guard !isCovered else { return }
    let budget = budget
    guard budget != .none else { return }
    let ids = Array(shown.reversed().filter { !warmed.contains($0) }.prefix(batch))
    guard !ids.isEmpty else { return }
    Logger.metadata.debug("title prefetch \(ids.map(String.init).joined(separator: ","), privacy: .public)")
    // Side by side; a new scroll cancels the pass and every warm in it.
    let tasks = ids.map { id in Task(priority: .utility) { await warm(id, pictures: budget == .full) } }
    await withTaskCancellationHandler {
      for (id, task) in zip(ids, tasks) where await task.value && !Task.isCancelled {
        if warmed.count > 400 { warmed.removeAll() }
        warmed.insert(id)
      }
    } onCancel: {
      tasks.forEach { $0.cancel() }
    }
  }

  /// The page's own sources of truth, in its own order (`RouteDestination.detailsView`).
  private static func item(_ id: Int) -> MediaItem? {
    AppContext.shared.localProgressStore.snapshot(for: id) ?? ListedItemCache.shared.item(id: id)
  }

  private static func warm(_ id: Int, pictures: Bool) async -> Bool {
    let item = item(id)
    async let picture: Void = warmPictures(id, item: item, enabled: pictures)
    async let metadata: Void = warmMetadata(id, item: item, liveScores: pictures)
    let started = ContinuousClock.now
    _ = await (picture, metadata)
    Logger.metadata.debug("title prefetch \(id) ms=\(MetadataTiming.milliseconds(since: started)) decode=\(TitleHeroDecode.size.map { "\(Int($0.width))x\(Int($0.height))" } ?? "bytes", privacy: .public)")
    return !Task.isCancelled
  }

  private static func warmPictures(_ id: Int, item: MediaItem?, enabled: Bool) async {
    guard enabled else { return }
    let images = AppContext.shared.metadataService.images
    guard images.isConfigured else { return }
    if let url = MediaItemModel.heroArtworkURL(.backdrop, itemID: id, item: item, images: images) {
      if let size = TitleHeroDecode.size {
        if Artwork.cachedImage(for: url, size: size, mode: .fillTop) == nil {
          _ = try? await Artwork.image(for: url, size: size, mode: .fillTop)
        }
      } else {
        Artwork.prefetch([url])
      }
    }
    if let url = MediaItemModel.heroArtworkURL(.logo, itemID: id, item: item, images: images),
       Artwork.cachedLogo(for: url) == nil {
      _ = try? await Artwork.logoImage(for: url)
    }
  }

  /// TMDB's step and the live Kinopoisk / IMDb scores (two small worker reads, held in its
  /// KV): the page then draws them at once from the metadata cache instead of asking when
  /// it opens (Sasha 2026-12-20: «мы даже предзапрашиваем тайтлы»). The rest (critics,
  /// douban…) waits for the page to open.
  /// `liveScores`: on a cheap network only; cellular and a hotspot keep the TMDB answer alone.
  private static func warmMetadata(_ id: Int, item: MediaItem?, liveScores: Bool) async {
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled else { return }
    guard let identity = identity(id, item: item) else { return }
    // A TMDB-only title has no IMDb id until TMDB answers: its live scores wait for the page.
    let sources: Set<MetadataSourceID> = liveScores && identity.imdb != nil ? [.tmdb, .kinopoiskLive] : [.tmdb]
    _ = await AppContext.shared.metadataService.metadata(for: identity, only: sources,
                                                         excluding: [], base: nil)
  }
}
#endif

// MARK: - TitleVideosPlace

/// Whether the title page has a «Трейлеры и видео» rail, before the rail itself can be
/// drawn: the rows under it show once this is settled, already where they stay.
enum TitleVideosPlace: Equatable {
  /// Not known yet: the rows under the rail are laid out but not drawn.
  case unknown
  /// Not known in time: held as if there were videos, the rows drawn under it.
  case assumed
  /// There are videos: the rail, or its empty cards, holds its height.
  case coming
  /// No videos: nothing stands above the rows.
  case absent

  /// - Parameters:
  ///   - hasVideos: a trailer, or a video not found removed.
  ///   - allAnswered: every source that names videos has answered.
  ///   - waitOver: the rows show now (`MediaItemModel.videosWaitLimit`).
  static func resolve(hasVideos: Bool, allAnswered: Bool, waitOver: Bool,
                      from current: TitleVideosPlace) -> TitleVideosPlace {
    if hasVideos { return .coming }
    if allAnswered { return .absent }
    // A reload asks everything again; rows already drawn stay drawn.
    return current == .unknown && waitOver ? .assumed : current
  }

  /// The rail, or its empty cards, stands on the page.
  var isHeld: Bool { self == .coming || self == .assumed }
}

// MARK: - TitlePageMemory

/// What a title page showed when it was last left, whole enough to draw it again at once.
struct TitlePageCopy {
  struct Context: Equatable {
    let sources: Set<MetadataSourceID>
    let usesTitleCard: Bool
  }

  struct Shelves {
    let similar: [MediaItem]
    let director: [MediaItem]
    let actor: [MediaItem]
    let collections: [MediaItemModel.CollectionShelf]
    let awards: [Award]
    let genre: [MediaItem]
    let genreTitle: String?
    let genreIDs: [Int]
  }

  let context: Context
  let metadata: TitleMetadata
  var keptAt = Date()
  var catalogIDs: [String: String] = [:]
  var catalogRejected: Set<String> = []
  var officialEpisodes: [EpisodeSchedule] = []
  var officialSeasons = Set<Int>()
  var seasonLabels: [Int: Int] = [:]
  var seasonSchedules: [Int: [EpisodeSchedule]] = [:]
  var episodeGridSettled = false
  var heroEpisodeScores: HeroEpisodeScores?
  var sourceTrailers: [TrailerRef] = []
  var videosPlace = TitleVideosPlace.unknown
  var videoCandidates: [TrailerRef] = []
  var videoChecked = 0
  var videoAvailable: [TrailerRef] = []
  var videoTVOE: [TrailerRef] = []
  var characters: [TitleCharacter] = []
  var titleLists: [CatalogTitlesClient.ListEntry] = []
  var concertMusic: ConcertMusic?
  var concertMusicSettled = false
  var albumRating: ExternalRating?
  var skipPreview: SkipSegmentsPreview?
  var watchOffers: [WatchOffer]?
  var watchOffersAsked: MediaItemModel.WatchOffersAsked?
  var watchCountry = ""
  var kinoPubCatalogID: Int?
  var soap4meFiles: [String: [Soap4mePlayback.File]] = [:]
  var likeCount = 0
  var dislikeCount = 0
  var shelves: Shelves?

  init(context: Context, metadata: TitleMetadata) {
    self.context = context
    self.metadata = metadata
  }
}

/// The last titles' pages of this session, in memory only: the answers themselves are on
/// disk in `MetadataCache`, this is the page already put together from them.
@MainActor
final class TitlePageMemory {
  static let shared = TitlePageMemory()

  /// How long what is not refreshed on every visit (shelves, episode dates) is reused.
  static let recent: TimeInterval = 15 * 60
  static let limit = 24
  /// How many stay through a memory warning.
  static let kept = 8

  private var copies: [Int: TitlePageCopy] = [:]
  /// Oldest first.
  private var order: [Int] = []

  init() {
#if canImport(UIKit)
    NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                           object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.trim()
#if os(iOS) || os(visionOS)
        TitlePagePrefetch.forgetPictures()
#endif
      }
    }
#endif
  }

  func copy(id: Int) -> TitlePageCopy? { copies[id] }

  func keep(_ copy: TitlePageCopy, id: Int) {
    copies[id] = copy
    order.removeAll { $0 == id }
    order.append(id)
    if order.count > Self.limit { copies[order.removeFirst()] = nil }
  }

  /// Low on memory: the titles just left stay, small beside the pictures the same warning
  /// drops. Emptied whole, a page closed a second ago opened as an unknown one.
  func trim() {
    while order.count > Self.kept { copies[order.removeFirst()] = nil }
  }

  func clear() {
    copies = [:]
    order = []
  }
}
