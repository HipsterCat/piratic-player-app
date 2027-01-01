//
//  HeroTrailer.swift
//  Piratic
//
//  Trailers in the heroes, as the Apple TV app's banners play them (Sasha, 2026-12-02):
//  where the stream comes from, the Home banner's trailer, the bar's sound and expand
//  buttons over it, and — on the Mac — the trailer carrying on in the player window on
//  the very same `AVPlayer`, whose green button is real full screen.
//
//  The player itself is `TrailerPreviewModel` (MediaItemHeroView.swift): one `AVPlayer`
//  in the whole app, handed between the title page and the Home banner.
//

import AVFoundation
import AVKit
import Combine
import KinoPubBackend
import Observation
import PiraticMetadata
import PiraticUI
import SwiftUI

/// Which stream a hero plays for a title: TVOE's trailer (plain HLS on its CDN, Russian
/// audio, from the worker by kino.pub id) first, kino.pub's own trailer when TVOE has
/// none. Sasha, 2026-12-02: «тут как раз подошел бы хлс поток твое».
enum HeroTrailerSource {

  /// The worker's best (`/v1/trailers`: TVOE → ivi → START → Kinopoisk HD → Apple TV), else
  /// kino.pub's own trailer (Sasha, 2026-12-10: Apple ≈ kino.pub, both often not Russian).
  static func stream(kinopubID: Int, kinopubTrailer: URL?, metadata: MetadataService) async -> HeroTrailerStream? {
    let own = kinopubTrailer.map { HeroTrailerStream(url: $0) }
    if kinopubID > 0, let client = metadata.tvoeTrailers,
       let options = await client.trailerOptions(kinopub: kinopubID) {
      // Turned off by hand (the hero's «…» › Trailer): not kino.pub's either.
      if options.choice == .off { return nil }
      if let best = pick(options, last: own) { return best }
    }
    return own
  }

  /// Where a muted preview of `url` starts: TVOE's trailers all open on the TVOE logo, so
  /// past it and a couple of seconds more (Sasha, 2026-12-10). Nil = from the top.
  /// TVOE's come from its CDN or through our worker (`/v1/trailers/hls/…`, its playlists
  /// with honest bit rates); known by the CDN's host alone, the worker's opened on the logo
  /// whenever a trailer restarted by itself (Sasha, 2026-12-25).
  static func introSkip(for url: URL) -> CMTime? {
    guard url.host() == "hls.cdn.tvoe.live" || url.path().hasPrefix("/v1/trailers/hls/") else { return nil }
    return CMTime(seconds: tvoeIntro, preferredTimescale: 600)
  }

  /// The preview's first second for `url`: the source's own `start`, never before the end of
  /// TVOE's logo (`introSkip`), or where an earlier preview found the trailer's own picture
  /// (`TrailerIntroMemory`) when that is later. For a start, not a resume mid-way.
  @MainActor static func start(for url: URL, from start: CMTime?) -> CMTime? {
    let start = [start, introSkip(for: url)].compactMap { $0 }.filter(\.isValid).max()
    let from = start?.seconds ?? 0
    guard from <= 12, let measured = TrailerIntroMemory.seconds(for: url), measured > from + 0.25 else { return start }
    return CMTime(seconds: measured, preferredTimescale: 600)
  }

  /// TVOE's logo sting (0–5 s on every trailer measured) plus two seconds.
  static let tvoeIntro: Double = 7
  /// ivi's «ПРЕМЬЕРА» card (~3 s) plus one.
  static let iviIntro: Double = 4

  /// The worker's order, ivi's silent background cut first where there is one: it is made
  /// for a background (Sasha, 2026-12-26: «немой ок для фона, оптимизирован»). The rest
  /// follow as `alternatives`, `last` after them all, for a server that does not deliver.
  static func pick(_ options: TrailerOptions, last: HeroTrailerStream? = nil) -> HeroTrailerStream? {
    let streams = options.play.map(HeroTrailerStream.init)
    guard var best = streams.first else { return nil }
    best.alternatives = Array(streams.dropFirst()) + [last].compactMap { $0 }
    return best
  }

  /// A guest's TMDB title: TVOE's trailer through the worker, no account needed.
  /// `season`: that season's trailer, never an older one.
  static func stream(tmdbKey: String, season: Int? = nil, metadata: MetadataService) async -> HeroTrailerStream? {
    guard let client = metadata.tvoeTrailers else { return nil }
    if season == nil {
      return await client.trailerOptions(tmdb: tmdbKey).flatMap { pick($0) }
    }
    return await client.heroTrailers(tmdb: tmdbKey, season: season).first.map(HeroTrailerStream.init)
  }
}

/// What a hero plays, and whether it has sound: a source says so with its URL (ivi's
/// background cut has no sound track), and a silent one gets no speaker
/// (Sasha, 2026-12-10); full screen stays (2026-12-26).
struct HeroTrailerStream: Hashable, Sendable {
  let url: URL
  var hasSound = true
  /// Where the preview starts, when the source knows better than `introSkip`.
  var startSeconds: Double?
  /// Its link stops working within hours (ivi's): not kept for the whole launch.
  var expires = false
  /// The title's other trailers, tried in turn when this one's server does not deliver.
  var alternatives: [HeroTrailerStream] = []

  init(url: URL, hasSound: Bool = true, startSeconds: Double? = nil, expires: Bool = false) {
    self.url = url
    self.hasSound = hasSound
    self.startSeconds = startSeconds
    self.expires = expires
  }

  var startAt: CMTime? { startSeconds.map { CMTime(seconds: $0, preferredTimescale: 600) } }

  /// The worker's entry: it says the sound, the start and whether the link expires.
  init(_ ref: HeroTrailerRef) {
    self.init(url: ref.url, hasSound: ref.hasSound,
              startSeconds: ref.startSeconds > 1 ? ref.startSeconds : nil, expires: ref.expires != nil)
  }

  /// ivi: its background cut starts on the picture; the full trailer may open on a
  /// «ПРЕМЬЕРА» or studio card (~2–3 s). Its CDN host differs by who asks, so this is
  /// decided here, not by host.
  init(_ ivi: IviTrailerStream) {
    self.init(url: ivi.url, hasSound: ivi.hasSound,
              startSeconds: ivi.hasSound ? HeroTrailerSource.iviIntro : nil,
              expires: true)
  }
}

/// The trailers the viewer has come across outside a title's page: the Home banner's, a card of
/// the trailers' row, one played from a card's menu. The page opened next has the trailer's
/// button and its place among the rows from the first frame, instead of finding out again
/// (Sasha, 2027-01-01). Kept for the launch.
@MainActor
final class KnownTrailers {
  struct Trailer {
    /// The card's title: a TMDB card may open Кинопаб's page of it, under another id.
    let itemID: Int
    /// The title by TMDB and the season, as the trailers' row asks for it.
    var tmdbKey: String?
    var season: Int?
    var youTube: TrailerRef?
    /// The one found, with sound: a silent background cut is no answer to a press.
    var stream: HeroTrailerStream?

    /// What the page's Trailer plays; nil: known, but nothing with sound to press for.
    var video: TrailerRef? {
      if let stream, !AmbientTrailerURL.isExpired(stream.url) {
        return TrailerRef(site: "", key: stream.url.absoluteString, type: "Trailer", official: true, language: nil,
                          streamURL: stream.url, isHLS: stream.url.pathExtension.lowercased() != "mp4")
      }
      return youTube
    }
  }

  static let shared = KnownTrailers()
  private var trailers: [Int: Trailer] = [:]

  func note(_ stream: HeroTrailerStream, itemID: Int) {
    var known = trailers[itemID] ?? Trailer(itemID: itemID)
    known.stream = ([stream] + stream.alternatives).first(where: \.hasSound) ?? known.stream
    trailers[itemID] = known
  }

  /// A card of the trailers' row: the worker lists only titles with a trailer.
  func note(_ trailer: MediaCardTrailer, itemID: Int) {
    var known = trailers[itemID] ?? Trailer(itemID: itemID)
    known.tmdbKey = trailer.tmdbKey
    known.season = trailer.season
    known.youTube = trailer.youTubeKey.map {
      TrailerRef(site: "YouTube", key: $0, type: "Trailer", official: true, language: nil, name: trailer.youTubeName)
    }
    trailers[itemID] = known
  }

  /// For the page `pageID`, whichever of the title's two cards it was opened from.
  func trailer(forPage pageID: Int) -> Trailer? {
    if let own = trailers[pageID] { return own }
    return trailers.values.first {
      TitlePageTwins.shared.pageID($0.itemID) == pageID || ExternalTitle.kinoPubHints[$0.itemID] == pageID
    }
  }

  func forget(itemID: Int) { trailers[itemID] = nil }
}

/// The Home banner's trailer: the settled title's, muted over its picture, after a short
/// lead-in, holding the banner on that title until it ends (`HeroVideoSource`).
///
/// One per Home page; all of them and every title page share the app's one trailer
/// player (`TrailerPreviewModel`'s holder), so only one plays at a time.
@MainActor
@Observable
final class HomeHeroTrailer: HeroVideoSource {

  /// The player the banner, the bar's buttons and the expanded presentation share.
  @ObservationIgnored let model = TrailerPreviewModel()

  private(set) var playing: HeroVideoPlayback?
  /// The loaded title's video, wanted or paused: on the Mac `playing` is nil while the banner
  /// is scrolled half out, and its view stays on the frame it was paused at.
  private(set) var mounted: HeroVideoPlayback?
  /// The player whose frame the banner has shown: only a trailer already seen stays up paused,
  /// one that became ready meanwhile waits behind the still.
  @ObservationIgnored private weak var seenPlayer: AVPlayer?
  /// `playing` has a frame on screen: the bar's buttons are for a trailer someone sees.
  private(set) var isShowing = false
  /// The wanted title's trailer stopped while it was watched (`TrailerPreviewModel.isReloading`).
  private(set) var isReloading = false
  private(set) var holdingID: Int?
  private(set) var isWanted = false

  /// The stream for a banner title, nil when it has none (set by the page).
  @ObservationIgnored var resolve: @MainActor (Int) async -> HeroTrailerStream? = { _ in nil }
  /// The banner title's name, for the Mac player window.
  @ObservationIgnored var titleFor: @MainActor (Int) -> String = { _ in "" }

  /// What the banner last asked for.
  @ObservationIgnored private var wantedID: Int?
  /// Whose trailer the model holds (or is fetching).
  @ObservationIgnored private var loadedID: Int?
  @ObservationIgnored private var leadIn: Task<Void, Never>?
  @ObservationIgnored private var patienceTimer: Task<Void, Never>?
  @ObservationIgnored private var observations: Set<AnyCancellable> = []
  /// The model was expanded at the last refresh: coming back applies what the banner
  /// asked for meanwhile.
  @ObservationIgnored private var wasExpanded = false

  /// A beat on the picture before the video, as the Apple TV app's banner leaves.
  static let leadInDelay: Swift.Duration = .seconds(2)
  /// The rail of trailers waits for its card to settle by itself (`RailTrailers.settle`).
  @ObservationIgnored private let leadInDelay: Swift.Duration
  /// A video not ready by then lets the banner turn on.
  static let patience: Swift.Duration = .seconds(8)

  init(leadIn: Swift.Duration = HomeHeroTrailer.leadInDelay) {
    leadInDelay = leadIn
    model.surface = .home
    model.objectWillChange
      .sink { [weak self] _ in
        // `@Published` sends before it sets: read the model on the next turn.
        Task { @MainActor in self?.refresh() }
      }
      .store(in: &observations)
  }

  private func refresh() {
    let shown: HeroVideoPlayback? = {
      // Expanded, the trailer is on the full screen alone: the banner shows the still
      // under it, never a second picture of the same video (Sasha, 2026-12-02).
      guard let id = loadedID, let player = model.player, model.isReady else { return nil }
#if os(macOS)
      // The hero's own view is what is full screen, and keeps AVKit's placeholder.
      guard id == wantedID || model.isExpanded else { return nil }
#else
      guard !model.isExpanded else { return nil }
#endif
      // Keep the layer while paused (overlay, focus, slide-exit hold) so the frame
      // stays up; `wantedID` only gates starting a different title.
      return HeroVideoPlayback(cardID: id, player: player)
    }()
    // Stopped mid-way: the banner waits for it no longer than for a new one.
    if playing != nil, shown == nil, let loadedID, loadedID == wantedID, model.isPreparing {
      letGoIfLate(loadedID)
    }
    if playing != shown { playing = shown }
#if os(macOS)
    var kept = shown
    if kept == nil, let loadedID, let player = model.player, model.isReady, player === seenPlayer {
      kept = HeroVideoPlayback(cardID: loadedID, player: player)
    }
#else
    let kept = shown
#endif
    if mounted != kept { mounted = kept }
    let isReloading = loadedID != nil && loadedID == wantedID && model.isReloading
    if self.isReloading != isReloading { self.isReloading = isReloading }
    // Taken back live from the title's page: the buttons do not wait for this layer's frame.
    let isShowing = kept != nil && (model.isShowing || model.arrivedShowing)
    if self.isShowing != isShowing { self.isShowing = isShowing }
    // A trailer that came in after the patience ran out still keeps the banner on it
    // until it ends, rather than being cut off at the next turn.
    if let shown, holdingID == nil { holdingID = shown.cardID }
    // Back from full screen: what the banner asked for meanwhile applies now.
    if wasExpanded, !model.isExpanded {
      wasExpanded = false
      let wanted = wantedID
      wantedID = loadedID
      want(wanted)
    }
    wasExpanded = model.isExpanded
    // The trailer ran out (or failed): the banner moves on.
    if holdingID != nil, holdingID == loadedID, model.player == nil, leadIn == nil {
      holdingID = nil
    }
  }

  func noteFrameShown(_ shown: Bool, of player: AVPlayer) {
    if shown { seenPlayer = player }
    model.noteFrameShown(shown, of: player)
  }

  func want(_ cardID: Int?) {
    want(cardID, reason: cardID == nil ? .unfocusedOrScrolled : .settled)
  }

  func want(_ cardID: Int?, reason: AmbientTrailerWantReason) {
    guard cardID != wantedID else { return }
    let previous = wantedID
    wantedID = cardID
    if isWanted != (cardID != nil) { isWanted = cardID != nil }
    // Expanded, the trailer is what someone chose to watch: the banner under it changes
    // nothing until it comes back.
    guard !model.isExpanded else { return }
    leadIn?.cancel()
    leadIn = nil
    guard let cardID else {
      switch reason {
      case .pageCovered:
        // Details will adopt the live player. Keep it running.
        model.becomePassenger()
      case .slideExit:
        model.pauseAndHold()
      case .overlay, .unfocusedOrScrolled, .settled:
        model.setActive(false)
      }
      if holdingID != loadedID { holdingID = nil }
      refresh()
      return
    }
    // The same title again: resumed where it was — paused, taken back from Details,
    // or a slide-exit hold that has not elapsed.
    if cardID == loadedID, model.currentURL != nil || model.player != nil || model.hasYielded {
      if !model.adoptLiveIfPossible(itemID: cardID) {
        model.cancelHoldAndResume()
      }
      model.setActive(true)
      refresh()
      return
    }
    // Another title: pause-and-hold the leaving frame rather than fading a live layer.
    if previous != nil || reason == .slideExit {
      model.pauseAndHold()
    } else if model.player != nil {
      model.stop()
    }
    loadedID = nil
    holdingID = nil
    refresh()
#if os(iOS) || os(visionOS)
    // Low Power, Low Data / cellular, Auto-Play Previews off: not even the lookup.
    guard AmbientVideoPolicy.shared.allowsAutoplay else { return }
#endif
    holdingID = cardID
    // One patience budget from here, the lookup and the player's start together.
    letGoIfLate(cardID)
    leadIn = Task { [weak self] in
      guard let self else { return }
      let start = ContinuousClock.now
      let url = await self.resolve(cardID)
      guard !Task.isCancelled, self.wantedID == cardID else { return }
      guard let url else {
        // No trailer (or the lookup failed — asked again next time round): the banner
        // turns on at once rather than wait out the lead-in.
        self.leadIn = nil
        if self.holdingID == cardID { self.holdingID = nil }
        return
      }
      if AmbientTrailerURL.isExpired(url.url) {
        self.leadIn = nil
        if self.holdingID == cardID { self.holdingID = nil }
        return
      }
      try? await Task.sleep(until: start + self.leadInDelay)
      guard !Task.isCancelled, self.wantedID == cardID else { return }
      self.leadIn = nil
      self.loadedID = cardID
      self.model.displayTitle = self.titleFor(cardID)
      self.model.setActive(true)
      self.model.start(url: url.url, itemID: cardID, hasSound: url.hasSound, resumeAt: url.startAt,
                       alternatives: url.alternatives)
      self.refresh()
    }
  }

  /// The switch went off: nothing plays, nothing is held, nothing comes back.
  func stopAll() {
    leadIn?.cancel()
    leadIn = nil
    wantedID = nil
    isWanted = false
    loadedID = nil
    holdingID = nil
    model.stop()
    refresh()
  }

  /// A stream that takes too long: the banner turns on rather than sit on the still.
  private func letGoIfLate(_ cardID: Int) {
    // One budget per request: an earlier request's timer must not cut a newer one short.
    patienceTimer?.cancel()
    patienceTimer = Task { [weak self] in
      try? await Task.sleep(for: Self.patience)
      guard !Task.isCancelled, let self, self.holdingID == cardID, self.playing == nil, !self.model.isExpanded else { return }
      self.holdingID = nil
    }
  }
}

#if !os(tvOS)
/// The Home page's bar while its banner plays a trailer: the same pair the title page
/// shows (`HeroTrailerButtons`). Its own modifier, reading the banner's trailer, so the
/// page never re-runs for it.
struct HomeHeroTrailerToolbar: ViewModifier {
  /// iOS: the gear's own placement, so the pair sits to its left and the gear keeps the
  /// trailing end.
#if os(iOS) || os(visionOS)
  static var placement: ToolbarItemPlacement { .topBarTrailing }
#else
  static var placement: ToolbarItemPlacement { .primaryAction }
#endif
  let source: HomeHeroTrailer?
  let phase: HomeHeroPhase
  var showsSound: Bool
#if os(iOS) || os(visionOS)
  @Environment(\.verticalSizeClass) private var verticalSizeClass
#endif

  func body(content: Content) -> some View {
#if os(iOS) || os(visionOS)
    let showsSound = showsSound || verticalSizeClass == .compact
#endif
    return content.toolbar {
      // Gone with the banner, as on the title page: iOS keeps the paused trailer's layer, and
      // `isShowing` with it, until the lazy stack lets the banner go, well after the scroll
      // has passed it (Sasha, 2027-01-01).
      if let source, phase.isUnderBar, source.isShowing || source.isReloading {
#if os(macOS)
        HeroTrailerButtons(trailer: source.model, showsSound: showsSound, placement: Self.placement,
                           isOverDarkGlass: phase.isToolbarGlassDark)
#else
        HeroTrailerButtons(trailer: source.model, showsSound: showsSound, placement: Self.placement)
#endif
      }
    }
  }
}
#endif

#if os(macOS)
/// The Mac's expand: the hero's trailer carries on in the player window, on the same
/// `AVPlayer` and from the same frame, under `AVPlayerView`'s own controls — what the
/// player window has by default — with its sound. The window's green button takes it to
/// real full screen. Closing the window hands it back to the hero where it was,
/// heard or muted as it was there.
@MainActor
enum TrailerFullScreenPresenter {
  /// AVKit's own full screen from the hero's `AVPlayerView` (`HeroVideoFullScreen`):
  /// the hero keeps the system's «playing in full screen» placeholder, as the Apple TV
  /// app's banner does (Sasha, 2026-12-02). With sound there; back in the hero, heard
  /// or muted as it was before. The player window is only the fallback when no hero view
  /// shows the player.
  static func present(_ trailer: TrailerPreviewModel) {
    guard let player = trailer.player else { return }
    let entered = HeroVideoFullScreen.enter(player: player) { [weak trailer] fullScreen in
      trailer?.setFullScreen(fullScreen)
      if !fullScreen {
        // AVKit may pause the player on its way back into the hero.
        Task { @MainActor in trailer?.reapplyPlayback() }
      }
    }
    if !entered { PlaybackWindowState.shared.openTrailer(trailer) }
  }
}

/// The player window's content while it shows a hero's trailer.
struct MacTrailerWindowPlayer: View {
  @ObservedObject var trailer: TrailerPreviewModel
  @Environment(\.dismissWindow) private var dismissWindow

  var body: some View {
    ZStack {
      Color.black
      if let player = trailer.player {
        MacTrailerPlayerView(player: player)
      }
    }
    .frame(minWidth: 480, minHeight: 270)
    .navigationTitle(trailer.displayTitle)
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .preferredColorScheme(.dark)
    .onExitCommand {
      if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
        window.toggleFullScreen(nil)
        return
      }
      dismissWindow(id: PlaybackWindowState.windowID)
    }
    .onDisappear { PlaybackWindowState.shared.closeTrailer(trailer) }
  }
}

/// `AVPlayerView` on the hero's player: the system's controls, PiP off (the trailer is
/// not worth a floating window). **Expand is full screen** (Sasha, 2026-12-02): the
/// window goes to real full screen — the green button's — as soon as it is up, and
/// leaving full screen closes it, handing the trailer back to the hero.
private struct MacTrailerPlayerView: NSViewRepresentable {
  let player: AVPlayer

  func makeNSView(context: Context) -> AVPlayerView {
    let view = MacTrailerHostView()
    view.player = player
    view.controlsStyle = .default
    view.allowsPictureInPicturePlayback = false
    view.showsFullScreenToggleButton = false
    view.updatesNowPlayingInfoCenter = false
    return view
  }

  func updateNSView(_ view: AVPlayerView, context: Context) {
    if view.player !== player { view.player = player }
  }

  static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
    // AVKit pauses a player its view lets go of; the hero carries on with it.
    let player = view.player
    let wasPlaying = (player?.rate ?? 0) > 0
    view.player = nil
    if wasPlaying { player?.play() }
  }
}
/// Takes its window to full screen once, as it lands in it, and closes the window when
/// full screen is left.
private final class MacTrailerHostView: AVPlayerView {
  private var enteredFullScreen = false
  // Read once more in `deinit`, which is nonisolated.
  nonisolated(unsafe) private var exitToken: NSObjectProtocol?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window, !enteredFullScreen else { return }
    enteredFullScreen = true
    // SwiftUI's `Window` scene opens auxiliary, which full screen refuses (the film
    // window's chrome does the same, `MacPlayerWindowChrome`).
    window.collectionBehavior.remove(.auxiliary)
    window.collectionBehavior.insert(.fullScreenPrimary)
    exitToken = NotificationCenter.default.addObserver(
      forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
    ) { [weak window] _ in
      MainActor.assumeIsolated { window?.close() }
    }
    DispatchQueue.main.async { [weak window] in
      guard let window, !window.styleMask.contains(.fullScreen) else { return }
      window.toggleFullScreen(nil)
    }
  }

  deinit {
    if let exitToken { NotificationCenter.default.removeObserver(exitToken) }
  }
}
#endif


/// Where trailers' own pictures begin past their opening logos, as the heroes measured
/// them (`TrailerLetterboxDetector.isIntro`; Sasha, 2026-12-10). Kept on the device by the
/// stream's host and path (signed links change their query, not their file), the newest
/// 300, and sent to the worker so every device starts there.
@MainActor
enum TrailerIntroMemory {
  private static let defaultsKey = "TrailerIntroStarts"
  private static let limit = 300

  static func key(for url: URL) -> String { (url.host() ?? "") + url.path() }

  static func seconds(for url: URL) -> Double? {
    (UserDefaults.standard.dictionary(forKey: defaultsKey)?[key(for: url)] as? [Double])?.first
  }

  /// Hooks the detector up: at launch, once.
  static func start(metadata: @escaping @MainActor () -> TVOETrailersClient?) {
    TrailerIntroReport.onMeasured = { url, seconds in
      guard TVOETrailersClient.sharesIntro(of: url) else { return }
      remember(url: url, seconds: seconds)
      guard let client = metadata() else { return }
      Task.detached(priority: .utility) { await client.reportIntro(url: url, seconds: seconds) }
    }
  }

  private static func remember(url: URL, seconds: Double) {
    var all = UserDefaults.standard.dictionary(forKey: defaultsKey) ?? [:]
    // The earlier of two answers, as the worker keeps: a preview that started at the kept
    // second and met a dark shot must not push the start further into the film.
    let kept = (all[key(for: url)] as? [Double])?.first.map { min($0, seconds) } ?? seconds
    // [seconds, when]: the oldest go first past the limit.
    all[key(for: url)] = [kept, Date().timeIntervalSince1970]
    if all.count > limit {
      let oldest = all.sorted { (($0.value as? [Double])?.last ?? 0) < (($1.value as? [Double])?.last ?? 0) }
      for (key, _) in oldest.prefix(all.count - limit) { all[key] = nil }
    }
    UserDefaults.standard.set(all, forKey: defaultsKey)
  }
}
