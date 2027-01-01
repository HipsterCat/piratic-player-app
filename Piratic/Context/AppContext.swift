import Foundation
import OSLog
import PiraticLogging
import SwiftUI
import KinoPubBackend
import PiraticMedia
import PiraticKit
import PiraticMetadata
import PiraticUI

// MARK: - Env key

/// Never set at a window's root (`.environment(\.appContext, AppContext.shared)`): the
/// default is already that. `AppContextProtocol` is not `Equatable`, so SwiftUI cannot
/// tell a write of the same context from a new one. The window's root is evaluated
/// again often (the App's `@AppStorage` re-runs its body on defaults writes); each time
/// it re-set the context, and every view holding `appContext` — the root, the shell,
/// each Home page and the tab stacks they build — ran again, several times in one launch
/// frame: SwiftUI warned `Update NavigationAuthority bound path tried to update multiple
/// times per frame` (Sasha's Mac, 2026-12-07). Measured on a guest launch with his
/// settings: the shell ran eight times, three without the write.
///
/// Read from any thread, so not `@MainActor`: SwiftUI's async renderer asks for the default
/// on its own thread, and the actor check in a `@preconcurrency` conformance stopped the app
/// there (Apple TV, 2026-12-25: scrolling the title page, whose hosted rows each write
/// `appContext`; a write reads the old value first).
private struct AppContextKey: EnvironmentKey {
  static var defaultValue: AppContextProtocol { AppContext.environmentDefault.context }
}

extension EnvironmentValues {
  var appContext: AppContextProtocol {
    get { self[AppContextKey.self] }
    set { self[AppContextKey.self] = newValue }
  }
}

// MARK: - AppContextProtocol

protocol MetadataServiceProvider {
  var metadataService: MetadataService { get }
}

protocol TrackPreferencesProvider {
  var trackPreferences: TrackPreferenceStore { get }
}

protocol ContentStoreProvider {
  var contentStore: ContentStore { get }
}

protocol DownloadsCenterProvider {
  var downloadsCenter: DownloadsCenter { get }
}

protocol KinopoiskKeyProviderProvider {
  var kinopoiskKeyProvider: IntegrationKeyProvider { get }
}

protocol AppContextProtocol: AuthorizationServiceProvider
& VideoContentServiceProvider
& ConfigurationProvider
& KeychainStorageProvider
& AccessTokenServiceProvider
& DownloadManagerProvider
& DownloadedFilesDatabaseProvider
& FileSaverProvider
& UserServiceProvider
& UserActionsServiceProvider
& MetadataServiceProvider
& KinopoiskKeyProviderProvider
& ContentStoreProvider
& CollectionsServiceProvider
& DeviceServiceProvider
& LocalWatchProgressProvider
& MediaLibraryProvider
& ViewerStateProvider
& TrackPreferencesProvider
& DownloadsCenterProvider {
  var traktRepliesService: any TraktRepliesService { get }
  /// The next pages of a source's reviews (the reviews list's infinite scroll).
  var reviewPager: ReviewPager? { get }
}

// MARK: - AppContext

struct AppContext: AppContextProtocol {

  var configuration: Configuration
  var authService: AuthorizationService
  var contentService: VideoContentService
  var accessTokenService: AccessTokenService
  var userService: UserService
  var keychainStorage: KeychainStorage
  var fileSaver: FileSaving
  var downloadManager: DownloadManager<DownloadMeta>
  var downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>
  var downloadNotificationManager: DownloadNotificationManager
  var seasonDownloadManager: SeasonDownloadManager
  /// Every download screen's one source: in flight and on disk, both engines.
  var downloadsCenter: DownloadsCenter
  var hlsDownloadsStore: HLSDownloadsStore
  var hlsDownloadManager: HLSAssetDownloadManager
  var actionsService: UserActionsService
  var metadataService: MetadataService
  var traktRepliesService: any TraktRepliesService
  var reviewPager: ReviewPager?
  var kinopoiskKeyProvider: IntegrationKeyProvider
  var contentStore: ContentStore
  var collectionsService: CollectionsService
  var deviceService: DeviceService
  var localProgressStore: LocalWatchProgressStore
  var libraryState: MediaLibraryStore
  /// Which dub and which subtitles each title opens with. Local-only knowledge the
  /// server has no concept of, which is why it does not live on `MediaLibraryStore`.
  var trackPreferences = TrackPreferenceStore.shared

  /// What the viewer has done with a thing — one read over the stores above.
  @MainActor var viewerState: ViewerStateReading {
    ViewerStateReader(library: libraryState, progress: localProgressStore)
  }

#if os(macOS)
  /// mp4 downloads left from before the Mac downloaded HLS could never finish (the CDN
  /// cuts each response at ~60 s): each starts over as HLS, a few seconds after launch,
  /// once the background session has reported what it still runs.
  @MainActor private static func moveFileDownloadsToStreams(center: DownloadsCenter,
                                                            contentService: VideoContentService) {
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(5))
      await center.moveFileDownloadsToStreams { old, meta in
        await MediaLinksResolver.shared.freshFile(for: meta, replacing: old, using: contentService)
      }
    }
  }
#endif

  /// Its own function: a `Task` written inside `shared`'s initializer that crosses to another
  /// actor does not compile ("cannot be both main actor-isolated and actor-isolated").
  private nonisolated static func tellYouTubeFacts(worker base: URL?) {
    Task { await YouTubeVideoFactsStore.shared.configure(base: base) }
  }

  @preconcurrency @MainActor static let shared: AppContext = {
    let configuration = BundleConfiguration()
    // kino.pub session stays on this device: one shared token = one kino.pub device at many addresses.
    let keychainStorage = KeychainStorageImpl(syncsAcrossDevices: false)
    let accessTokenService = AccessTokenServiceImpl(storage: keychainStorage)

    // Downloads (mp4 + resume control + iOS HLS). Non-TV only in the UI; Kit stays available.
    let fileSaver = FileSaver()
    let downloadedFilesDatabase = DownloadedFilesDatabase<DownloadMeta>(fileSaver: fileSaver)
#if DEBUG
    let downloadsControlDatabase = MainActor.assumeIsolated { UnfinishedDownloadsFixture.database }
      ?? DownloadsControlDatabase<DownloadMeta>(fileSaver: fileSaver)
#else
    let downloadsControlDatabase = DownloadsControlDatabase<DownloadMeta>(fileSaver: fileSaver)
#endif
    let downloadManager = DownloadManager<DownloadMeta>(
      fileSaver: fileSaver,
      database: downloadedFilesDatabase,
      controlDatabase: downloadsControlDatabase
    )
    let downloadNotificationManager = DownloadNotificationManager()
#if !os(tvOS)
    // After the download notifications' manager, which makes itself the delegate: one
    // delegate routes every tap (new-episode notifications open their title).
    MainActor.assumeIsolated { AppNotificationDelegate.install() }
#endif
    let seasonDownloadManager = SeasonDownloadManager(notifications: downloadNotificationManager)
    let hlsDownloadsStore = HLSDownloadsStore()
    let hlsDownloadManager = HLSAssetDownloadManager(
      store: hlsDownloadsStore,
      maxResolutionProvider: { meta in DownloadQuality.hlsFrame(for: meta) }
    )
    hlsDownloadManager.onDownloadFinished = { meta in
      DownloadFailureNotices.clear(meta)
      if !seasonDownloadManager.handleFinished(meta: meta) {
        downloadNotificationManager.notifyFinished(title: meta.notificationTitle, identifier: "\(meta.id)")
      }
      // A new episode in: older ones past «хранить» go, once the list holds it.
      DownloadsCleanup.trimNewEpisodes(after: 2)
    }
    hlsDownloadManager.onNeedsFreshLink = { meta in
      _ = AppContext.shared.downloadsCenter.restartSource(meta)
    }
    hlsDownloadManager.freshFile = { meta in
      await MediaLinksResolver.shared.freshFile(
        for: meta, replacing: meta.files.first.flatMap { URL(string: $0.url.http) } ?? URL(fileURLWithPath: "/"),
        using: AppContext.shared.contentService)
    }
    hlsDownloadManager.onDownloadFailed = { meta, error in
      let reason = DownloadFailureReason(error)
      Logger.app.notice("[DOWNLOADS] stream of \(meta.source?.id ?? "kinopub", privacy: .public) failed: \(DownloadFailureReason.codes(of: error), privacy: .public)")
      if AppContext.shared.downloadsCenter.restartSource(meta, reason: reason) { return }
      // Before the automation forgets it: it stays on the Downloads page, with why.
      AppContext.shared.downloadsCenter.noteFailure(of: meta, reason: reason)
      AutoContinueDownloads.failed(meta)
      seasonDownloadManager.handleFailed(meta: meta)
      // Once per download, not at every attempt (`DownloadFailureNotices`).
      if DownloadFailureNotices.shouldNotify(meta) {
        downloadNotificationManager.notifyFailed(title: "\(meta.notificationTitle)\n\(reason.message(source: meta.sourceName))",
                                                 identifier: "\(meta.id)")
      }
    }
    // Deferred a tick: reattaching to a background AVAssetDownloadURLSession is an XPC round
    // trip to nsurlsessiond (~20-25ms measured, main-thread-only work since AVAssetDownloadURLSession
    // requires a main delegate queue here). Called synchronously this sat directly in front of
    // RootView's first frame, since `AppContext.shared` is resolved on the main thread before
    // any view renders. A paused/interrupted HLS download reattaching a few hundred ms later is
    // imperceptible; blocking every cold launch on it (even with zero downloads to restore) is not.
    let hlsToRestore = hlsDownloadManager
    let filesToReattach = downloadManager
    Task { @MainActor in
      hlsToRestore.restorePendingDownloads()
      // Same for the mp4 session: reconnect, adopt the transfers it kept running, and
      // continue the ones that were running when the app went away.
      filesToReattach.reattachBackgroundTasks()
    }
    downloadManager.onDownloadFinished = { _, meta in
      DownloadFailureNotices.clear(meta)
      if !seasonDownloadManager.handleFinished(meta: meta) {
        downloadNotificationManager.notifyFinished(title: meta.notificationTitle, identifier: "\(meta.id)")
      }
    }
    downloadManager.onDownloadFailed = { _, meta, error in
      let reason = DownloadFailureReason(error as NSError)
      Logger.app.notice("[DOWNLOADS] file of \(meta.source?.id ?? "kinopub", privacy: .public) failed: \(DownloadFailureReason.codes(of: error as NSError), privacy: .public)")
      AppContext.shared.downloadsCenter.noteFailure(of: meta, reason: reason)
      AutoContinueDownloads.failed(meta)
      seasonDownloadManager.handleFailed(meta: meta)
      // Once per download, not at every attempt (`DownloadFailureNotices`).
      if DownloadFailureNotices.shouldNotify(meta) {
        downloadNotificationManager.notifyFailed(title: "\(meta.notificationTitle)\n\(reason.message(source: meta.sourceName))",
                                                 identifier: "\(meta.id)")
      }
    }

    let apiClient = makeApiClient(with: configuration.baseURL, accessTokenService: accessTokenService)

    let authService = AuthorizationServiceImpl(
      apiClient: apiClient,
      configuration: configuration,
      accessTokenService: accessTokenService
    )

    let metadataConfig = MetadataConfiguration(
      proxyBaseURL: configuration.tmdbProxyBaseURL.flatMap(URL.init(string:))
    )
    // People's faces through the worker's /img/person (md5 of the Russian name, else TMDB).
    ActorImageProvider.workerBase = metadataConfig.proxyBaseURL
    // Every vertical cover goes through the worker's poster route, not kino.pub's CDN.
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: metadataConfig.proxyBaseURL),
                                 pixelWidth: ArtworkPixelWidth.poster,
                                 widePixelWidth: ArtworkPixelWidth.wideCard)
    let kinopoiskKeyProvider = IntegrationKeyProvider.kinopoisk
    let traktAccess = TraktMetadataAccess()
    // One season walk (AniList sequels) shared by both anime skip sources.
    let animeSeasons = AnimeSeasonIDs()
    let metadataService = MetadataService(sources: [
      TMDBSource(configuration: metadataConfig, directAccess: IntegrationKeyProvider.tmdb),
      KinopoiskSource(keyProvider: kinopoiskKeyProvider),
      // Staff stays on this path. The v2 comparison calls the same source with it off.
      KinopoiskProxySource(includeStaff: true, reviewsWorker: metadataConfig.proxyBaseURL),
      // Rotten Tomatoes, Metacritic, Letterboxd from their own pages (worker). Before Trakt
      // and OMDb, whose relayed copies only fill what these did not answer.
      CriticsLiveRatingsSource(configuration: metadataConfig),
      // Ratings it relays (Rotten Tomatoes, Metacritic, Letterboxd…) and its reviews.
      // MAL votes here are a fallback — MyAnimeListSource refreshes them from the official API.
      TraktSource(access: traktAccess, language: Bundle.main.preferredLocalizations.first ?? "ru"),
      // MAL mean + num_scoring_users through the worker (MAL API / Jikan / Shikimori, 12 h there).
      MyAnimeListSource(access: MyAnimeListMetadataAccess(), worker: metadataConfig),
      // Kinopoisk's and IMDb's scores as Kinopoisk shows them now (worker, Kinopoisk GraphQL).
      KinopoiskLiveRatingsSource(configuration: metadataConfig),
      // The viewer's own OMDb key: box office, awards, and the scores Trakt did not have.
      // After Trakt, which outranks it where both answer.
      OMDbSource(keys: IntegrationKeyProvider.omdb),
      // Douban's score, star breakdown and genre ranks, signed and cached by our worker.
      DoubanSource(configuration: metadataConfig, access: DoubanMetadataAccess()),
      // Last: ids on other sites, Wikipedia, box office — only what the others left empty.
      MyShowsSource(access: MyShowsMetadataAccess()),
      // Must's score, rates and viewers' reviews (worker: the cron's match, else a name search).
      MustSource(configuration: metadataConfig, access: MustMetadataAccess()),
      YandexReviewsSource(configuration: metadataConfig, access: YandexMetadataAccess()),
      // soap4.me's score, reviews and episode scores (worker, by IMDb / Kinopoisk id). Series only.
      Soap4meSource(configuration: metadataConfig, access: Soap4meMetadataAccess()),
      // Иви's viewers' score (worker, found by Kinopoisk id).
      IviSource(configuration: metadataConfig, access: IviMetadataAccess()),
      // Okko's viewers' average and reviews (worker through its Russian proxy, by Kinopoisk id).
      OkkoSource(configuration: metadataConfig, access: OkkoMetadataAccess()),
      // KION's viewers' score (worker, kion.ru's own page by Kinopoisk's link or the name).
      KionSource(configuration: metadataConfig, access: KionMetadataAccess()),
      // Wink's viewers' score (worker, wink.ru through the Russian exit, by Kinopoisk's link or the name).
      WinkSource(configuration: metadataConfig, access: WinkMetadataAccess()),
      // Амедиатека's viewers' score and votes (worker, its API through the Russian exit, by Kinopoisk's link or the name).
      AmediatekaSource(configuration: metadataConfig, access: AmediatekaMetadataAccess()),
      SimklSource(configuration: metadataConfig),
      // WeTrakr's community score and its ten bars (worker, by IMDb / TMDB id).
      WetrakrSource(configuration: metadataConfig),
      KinoMailSource(configuration: metadataConfig),
      // Episode air times to the minute (worker, keyless). After TMDB and Kinopoisk: in the
      // schedule it only answers a season nobody else has; otherwise it is laid over them.
      TVmazeSource(configuration: metadataConfig, access: TVmazeMetadataAccess()),
      // Russian episode names and synopses TMDB lacks, and episodes dated further ahead.
      TVDBSource(configuration: metadataConfig),
      // Awards (Kinopoisk with the worker's keys), IMDb's Parents Guide, Does the Dog Die?.
      AdvisorySource(configuration: metadataConfig),
      PlexSource(access: PlexMetadataAccess()),
      WikidataSource(access: WikidataMetadataAccess(), configuration: metadataConfig, language: Bundle.main.preferredLocalizations.first ?? "ru"),
      // Skip times for the player, in the order a kind is won: SkipDB's open data first,
      // TheIntroDB (fitted to the runtime) next, then IntroDB, then the anime-only ones.
      SkipDBSource(access: SkipTimesMetadataAccess()),
      TheIntroDBSource(access: SkipTimesMetadataAccess()),
      IntroDBAppSource(access: SkipTimesMetadataAccess(), mirrorHost: { AppContext.apiHosts.current.url }),
      // AniSkip through the worker's KV copy, AniSkip itself when the worker cannot answer.
      AniSkipSource(access: SkipTimesMetadataAccess(), seasons: animeSeasons, worker: metadataConfig),
      AnimeSkipSource(access: SkipTimesMetadataAccess(), seasons: animeSeasons),
      AniLibriaSkipSource(access: SkipTimesMetadataAccess(), seasons: animeSeasons),
      YummyAnimeSkipSource(access: SkipTimesMetadataAccess(), seasons: animeSeasons, worker: metadataConfig)
    ], images: TitleImageRoute(baseURL: metadataConfig.proxyBaseURL),
      titleCard: TitleCardSource(configuration: metadataConfig),
      whereToWatch: metadataConfig.isConfigured ? WhereToWatchClient(configuration: metadataConfig) : nil,
      catalogTitles: metadataConfig.isConfigured ? CatalogTitlesClient(configuration: metadataConfig) : nil,
      characters: metadataConfig.isConfigured ? CharactersClient(configuration: metadataConfig) : nil,
      contentTopics: metadataConfig.isConfigured ? ContentTopicsClient(configuration: metadataConfig) : nil,
      tvoeTrailers: metadataConfig.isConfigured ? TVOETrailersClient(configuration: metadataConfig) : nil,
      concertMusic: metadataConfig.isConfigured ? ConcertMusicClient(configuration: metadataConfig) : nil,
      waiting: metadataConfig.isConfigured ? TitleWaitingClient(configuration: metadataConfig) : nil,
      // Every worker-side score in one call (`/v1/ratings/all`) instead of one per source
      // (Sasha 2026-12-20: «ддосим» our own worker); its members are asked one by one only
      // when the call fails (a worker without the route).
      ratingsBundle: metadataConfig.isConfigured ? RatingsBundleClient(configuration: metadataConfig) : nil)
    // YouTube's own word on trailers by id (length, date, still), through the worker.
    tellYouTubeFacts(worker: metadataConfig.proxyBaseURL)

#if DEBUG && os(tvOS)
    // A fixture swaps the API for stand-ins but keeps the real stores, and the real player
    // records what it plays: the seasonStrip series a UI test played turned up in Continue
    // Watching on the next ordinary launch (2026-10-25). A fixture run's progress stays in
    // memory.
    let isFixtureRun = DetailFixture.isActive || LibraryFixture.isActive || TVChannelsFixture.isActive
    let localProgressStore = isFixtureRun
      ? LocalWatchProgressStore(container: WatchLibrary.makeInMemoryContainer())
      : LocalWatchProgressStore(tombstones: .standard)
    // What fixture runs wrote before they kept to memory: on a simulator that ran the UI
    // tests, the stand-in series still sits in the store.
    if !isFixtureRun {
      DetailFixture.allCases.forEach { localProgressStore.clear(id: $0.itemID, publish: false) }
    }
#else
#if DEBUG && os(iOS)
    let isFixtureRun = DetailFixture.isActive || LibraryFixture.isActive
#elseif DEBUG
    let isFixtureRun = DetailFixture.isActive
#else
    let isFixtureRun = false
#endif
    let localProgressStore = isFixtureRun
      ? LocalWatchProgressStore(container: WatchLibrary.makeInMemoryContainer())
      : LocalWatchProgressStore(tombstones: .standard)
#endif
    // Stand-in titles' payloads stay in memory too.
    if isFixtureRun { ContinueWatchingDetailCache.keepToMemoryForFixture() }
    // Resume points follow the viewer to their other devices (and a new one) through iCloud.
    if !isFixtureRun { WatchProgressCloudSync.shared.start(store: localProgressStore) }
    let libraryState = MediaLibraryStore(
      downloadManager: downloadManager,
      hlsDownloadManager: hlsDownloadManager,
      hlsStore: hlsDownloadsStore,
      downloadedFilesDatabase: downloadedFilesDatabase
    )
    // Rows read the viewer's state at paint time, not from the cached cards.
    let viewerState = ViewerStateReader(library: libraryState, progress: localProgressStore)
    let contentStore = MainActor.assumeIsolated {
      ContentStore(viewer: viewerState, savedRefs: { SavedTitles.refs() })
    }
    // Before the downloads list, which sorts by the records' names.
    MainActor.assumeIsolated { SavedTitles.use(contentStore) }
    let downloadsCenter = DownloadsCenter(
      downloadManager: downloadManager,
      hlsManager: hlsDownloadManager,
      hlsStore: hlsDownloadsStore,
      filesDatabase: downloadedFilesDatabase,
      library: libraryState
    )
    seasonDownloadManager.center = downloadsCenter
    MainActor.assumeIsolated { SavedTitles.use(downloadsCenter) }
    // Every title on the server's followed list is followed: a local mark saying otherwise
    // is stale unless toggled since the request left. Not for fixtures (stand-in ids must
    // not land in the real store) nor unit tests (they own the shared cache).
    let isUnitTestRun = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    if !isFixtureRun, !isUnitTestRun {
      MainActor.assumeIsolated {
        WatchingListCache.shared.onFollowedListFetched = { [libraryState] items in
          FollowedSeriesStore.shared.observe(items) { libraryState.inWatchlist(itemId: $0) ?? true }
          NewEpisodesNotifier.shared.observe(items)
          Task { await Soap4meFollowCheck.run() }
          // Every fetch of the list, not only the sidebar's sync: following a series or
          // a background check moves the app icon number too.
          AppIconBadgeController.refresh()
#if os(iOS) || os(macOS)
          WidgetPublisher.setNeedsUpdate()
#endif
        }
        WatchingListCache.shared.onUnfinishedCounted = { KinoPubKeptLibrary.shared.noteUnfinished($0) }
        WatchingListCache.shared.onFollowedSerialsFetched = { [libraryState] ids, requestedAt in
          libraryState.reconcileWatchlist(Dictionary(ids.map { ($0, true) }, uniquingKeysWith: { a, _ in a }),
                                          requestedAt: requestedAt, onlyKnown: true)
        }
      }
    }

    let context = AppContext(
      configuration: configuration,
      authService: authService,
      contentService: VideoContentServiceImpl(apiClient: apiClient,
                                              catalogTitles: metadataService.catalogTitles),
      accessTokenService: accessTokenService,
      userService: UserServiceImpl(apiClient: apiClient),
      keychainStorage: keychainStorage,
      fileSaver: fileSaver,
      downloadManager: downloadManager,
      downloadedFilesDatabase: downloadedFilesDatabase,
      downloadNotificationManager: downloadNotificationManager,
      seasonDownloadManager: seasonDownloadManager,
      downloadsCenter: downloadsCenter,
      hlsDownloadsStore: hlsDownloadsStore,
      hlsDownloadManager: hlsDownloadManager,
      actionsService: UserActionsServiceImpl(apiClient: apiClient),
      metadataService: metadataService,
      traktRepliesService: TraktRepliesServiceImpl(clientID: { traktAccess.traktClientID() }),
      reviewPager: ReviewPager(kinopoisk: KinopoiskProxySource(reviewsWorker: metadataConfig.proxyBaseURL),
                               trakt: TraktSource(access: traktAccess),
                               must: MustSource(configuration: metadataConfig, access: MustMetadataAccess()),
                               myShows: MyShowsSource(access: MyShowsMetadataAccess()),
                               critics: CriticsLiveRatingsSource(configuration: metadataConfig),
                               shikimori: ShikimoriReviewsSource(configuration: metadataConfig)),
      kinopoiskKeyProvider: kinopoiskKeyProvider,
      contentStore: contentStore,
      collectionsService: CollectionsServiceImpl(apiClient: apiClient, catalogTitles: metadataService.catalogTitles),
      deviceService: DeviceServiceImpl(apiClient: apiClient),
      localProgressStore: localProgressStore,
      libraryState: libraryState
    )
    // A file link refused after a long pause (kino.pub's expire in about a day): the
    // download asks kino.pub for the same file again instead of failing.
    // The shared context's service, not this one's: a DEBUG fixture swaps it below, and a
    // refused fixture download asked the real API for a made-up title.
    downloadManager.refreshLink = { old, meta in
      if meta.source != nil {
        guard case .success(let link) = await SourceDownloads.shared.link(for: meta), !link.isHLS else { return nil }
        return link.url
      }
      return await MediaLinksResolver.shared.freshFileURL(for: meta, replacing: old,
                                                   using: AppContext.shared.contentService)
    }
    downloadManager.requestHeaders = { url, meta in SourceDownloads.headers(for: url, meta) }
#if os(macOS)
    if !isFixtureRun, !isUnitTestRun {
      moveFileDownloadsToStreams(center: downloadsCenter, contentService: context.contentService)
    }
#endif
#if DEBUG
    // `-PIRATICDetailFixture`: the detail page against local stand-ins (UI tests).
    if DetailFixture.isActive {
      return DetailFixture.context(replacingServicesOf: context)
    }
#endif
#if DEBUG && (os(tvOS) || os(iOS))
    // `-PIRATICLibraryFixture`: the Library against a stand-in API (on iPhone / iPad also
    // signed in on a stand-in token).
    if LibraryFixture.isActive {
      return LibraryFixture.context(replacingServicesOf: context)
    }
#endif
#if DEBUG && os(tvOS)
    // `-PIRATICTVChannelsFixture`: the TV tab against a stand-in API.
    if TVChannelsFixture.isActive {
      return TVChannelsFixture.context(replacingServicesOf: context)
    }
#endif
    return context
  }()

  // MARK: - Environment default

  /// Carries the context across threads. Only the reference to it is read off the main
  /// thread; its stores keep their own isolation.
  struct EnvironmentDefault: @unchecked Sendable {
    let context: AppContextProtocol
  }

  /// `shared` for `EnvironmentValues.appContext`. `shared` can only be built on the main
  /// thread, so `PiraticApp.init` touches this before any view exists. Never hop to the main
  /// thread here instead: it may be waiting for the very render that asks.
  static let environmentDefault = MainActor.assumeIsolated { EnvironmentDefault(context: shared) }

  // MARK: - API Client building

  /// kino.pub's API hosts and the one in use (Settings › Network shows them), chosen once per
  /// network; `BaseURL` from Info.plist is first.
  static let apiHosts = APIHostPool(primary: URL(string: BundleConfiguration().baseURL))
  private static let watchesNetwork: Void = NetworkWatch.shared.onSettled { apiHosts.noteNetwork($0) }

  private static func makeApiClient(with baseURL: String, accessTokenService: AccessTokenService) -> APIClient {
    _ = watchesNetwork
    var session: URLSessionProtocol = URLSessionImpl(session: .shared)
#if DEBUG
    // `-PIRATICFailAPIHost api.service-kp.com` (`:502` for a gateway answer instead of an
    // unreachable host): exercises the fallback without waiting for a real outage.
    if let spec = UserDefaults.standard.string(forKey: "PIRATICFailAPIHost"), !spec.isEmpty {
      session = FailingAPIHostSession(spec: spec, wrapped: session)
    }
#endif
    return APIClient(
      baseUrl: baseURL,
      plugins: [
        // `CURLLoggingPlugin` is deliberately not here: it printed every request's
        // headers — `Authorization: Bearer …` included — into the system log, and the
        // Network log now renders cURL with the token redacted. The type is kept for
        // one-off local debugging, not for the default stack.
        ResponseLoggingPlugin(),
        UnauthorizedResponsePlugin(),
        AccessTokenPlugin(accessTokenService: accessTokenService)
      ],
      session: session,
      // Genres/countries only (see CacheableRequest). Personalized rows stay on ContentStore.
      cache: ResponseCache(),
      hosts: apiHosts,
      nameRecovery: { await EncryptedDNS.shared.helps(host: $0, error: $1, since: $2) }
    )
  }
}

#if DEBUG
/// `-PIRATICFailAPIHost <host>[,<host>…][:502|:hang]`: those hosts are unreachable, or answer
/// with that status, or never answer (a blocked network; the request's own timeout ends it).
/// `kino.watch` matches `kino.watch/api`.
private final class FailingAPIHostSession: URLSessionProtocol {
  private let hosts: Set<String>
  private let status: Int?
  private let hangs: Bool
  private let wrapped: URLSessionProtocol

  init(spec: String, wrapped: URLSessionProtocol) {
    let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
    hosts = Set(parts[0].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    status = parts.count > 1 ? Int(parts[1]) : nil
    hangs = parts.last == "hang"
    self.wrapped = wrapped
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    guard let url = request.url, let host = url.host, hosts.contains(host) else {
      return try await wrapped.data(for: request)
    }
    if hangs {
      try await Task.sleep(for: .seconds(request.timeoutInterval))
      throw APIClientError.networkError(URLError(.timedOut))
    }
    try await Task.sleep(for: .milliseconds(150))
    if let status, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) {
      return (Data("<html>\(status)</html>".utf8), response)
    }
    throw APIClientError.networkError(URLError(.cannotFindHost))
  }
}
#endif
