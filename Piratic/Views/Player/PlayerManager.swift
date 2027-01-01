import FeatureLiveTVCore
import Foundation
import SwiftUI
import Combine
import KinoPubBackend
import KinoPubCards
import PiraticKit
import PiraticMedia
import PiraticMetadata
import PiraticUI
import AVFoundation
import PiraticLogging
import OSLog
import os
#if os(tvOS)
import AVKit
import UIKit
#endif

enum WatchMode: Hashable {
  case media
  case trailer
  /// A TV channel's live stream. Like a trailer it teaches and reports nothing — no resume
  /// point, no watching history, no remembered tracks — and it has no episodes, no Up Next
  /// and no end to play on from: every `watchMode == .media` gate keeps it out.
  case live
}

/// What the player screen shows besides video: a spinner (with a way out) while the
/// stream is prepared, nothing once it's ready, the reason when it failed. The player
/// must never sit on a silent black screen.
enum PlaybackState: Equatable {
  case preparing
  case ready
  case failed(String)
}

@MainActor
class PlayerManager: ObservableObject {

  @Published var isPlaying: Bool = false
  @Published var watchMark: WatchData?
  @Published var activeCue: SubtitleCue?
  @Published var activeSecondaryCue: SubtitleCue?
  @Published var lastCue: SubtitleCue?
  @Published var subtitlesEnabled: Bool = false
  @Published var currentPlaybackTime: TimeInterval = 0
  @Published private(set) var sourceStatus: String?
  private(set) var externalOption: (player: ExternalPlayer, url: URL, source: String)?
  /// Why the viewer's own server's stream (or a Lampac source's) failed, while `playbackState` is that failure.
  private(set) var serverFailure: ServerPlayFailure?
  @Published private(set) var playbackState: PlaybackState = .preparing
  /// The downloaded copy that would not open, while `playbackState` is the failure it
  /// caused. A download made under another Кинопаб account, or one AVFoundation can no
  /// longer read, fails with «У Вас нет разрешения…» and nothing the viewer can act on
  /// (Sasha, 2026-12-06): the failure alert offers to stream the title instead
  /// (`playOnlineAfterDownloadFailure`) or to delete the copy (`deleteFailedDownload`).
  @Published private(set) var failedDownloadURL: URL?
  /// Live: what the channel has on air now, from the guide (`EPGService`) — the Mac
  /// window's title and the info panel's (Sasha, 2026-12-02: no channel, no programme).
  @Published private(set) var liveProgram: EPGProgram?
  /// Live: what follows `liveProgram` in the guide — the Mac's own live controls show it
  /// at the end of the bar.
  @Published private(set) var liveNextProgram: EPGProgram?
  /// Live: the channel's whole schedule as the guide has it — the Mac's «Телепрограмма».
  @Published private(set) var liveSchedule: [EPGProgram] = []
  private var liveGuideTask: Task<Void, Never>?
  /// True while the system is showing this stream in Picture in Picture. Leaving the
  /// player screen ends playback — except this: a PiP window is the viewer deliberately
  /// keeping the film on screen, and killing it would be the same bug from the other side.
  @Published private(set) var isPictureInPictureActive = false

  /// **What this is going to play**, as the surfaces before the player already described
  /// it. Handed in rather than derived here, then refreshed once the asset publishes its
  /// real renditions — at which point it stops being provisional.
  @Published private(set) var plan: PlaybackPlan

  /// Every subtitle track this item offers, and the two that are showing.
  @Published private(set) var subtitleTracks: [SubtitleTrack] = []
  @Published private(set) var primaryTrack: SubtitleTrack?
  @Published private(set) var secondaryTrack: SubtitleTrack?

  let player = AVPlayer()
  private var playerTimeObserver: PlayerTimeObserver?
  /// Playback position of the time observer's previous fire, to tell a regular tick from a
  /// fire for a seek (see the observer in `init`).
  private var lastTickTime: TimeInterval?
  private var cueObserverToken: Any?
  /// Watch time and time saved for the profile's stats (`WatchStats.swift`). Readable from
  /// `PlaybackSkip.swift`, which tells it about skips.
  var watchMeter = WatchTimeMeter()
  private var watchMeterToken: Any?
  private(set) var playItem: any PlayableItem {
    didSet { downloadAudioRows = nil }
  }
  private(set) var watchMode: WatchMode
  /// The film or episode last handed to Siri (`donatePlayIfNew`).
  private var lastDonatedPlay: String?

  /// The film or an episode itself from another source (soap4.me, Filmix, Lampac). It comes
  /// through the trailer route — no kino.pub links to build — but it is the title, not a
  /// video about it.
  var externalTitle: ExternalVideo? {
    guard watchMode == .trailer, let video = playItem as? ExternalVideo, video.isTitle else { return nil }
    return video
  }

  /// A film or an episode, whoever streams it (Sasha, 2026-12-13: «почему разные плееры
  /// такие?»): the dub and subtitles are decided and remembered, skip times are asked for.
  var playsTitle: Bool { watchMode == .media || externalTitle != nil }

  /// The resume point, Continue Watching and the watched mark are kept in kino.pub's place
  /// for it: kino.pub's own stream, or another source's copy of a film or an episode
  /// kino.pub carries (`ExternalVideo.kinoPubMark`).
  private var marksTitle: Bool { watchMode == .media || externalTitle?.kinoPubMark != nil }
  /// What a server's stream lets the viewer choose (`ExternalVideo.Choice`), in the order the
  /// player lists it: our own list on every platform, AVKit's menus show only what is in the
  /// stream.
  var playerChoices: [PlayerChoice] {
    guard let video = externalTitle else { return [] }
    return [(PlayerChoice.Kind.file, video.fileChoice), (.quality, video.qualities), (.voice, video.voices)]
      .compactMap { kind, choice in choice.map { PlayerChoice(kind: kind, choice: $0) } }
  }

  /// A host for the log. The viewer's own server is never named there.
  private func logHost(_ url: URL?) -> String? {
    guard let host = url?.host else { return nil }
    if externalTitle?.session != nil { return "own-server" }
    if let channel = playItem as? TVChannel, TVSourceStore.isOwn(channel) { return "own-source" }
    return host
  }

  // Readable from PlayerManager extensions in other files (e.g. PlaybackSkip).
  private(set) var downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>
  private var rateObservation: NSKeyValueObservation?
  /// The app going to the background (UIKit) / quitting (AppKit): the position is marked then.
  private var leavingObserver: NSObjectProtocol?
  /// A YouTube stream that failed is resolved afresh once (`reResolveYouTubeOnce`).
  private var didReResolveYouTube = false
  /// AVPlayer waiting on a refused googlevideo URL (`watchYouTubeStall`).
  private var youtubeStallTask: Task<Void, Never>?
  /// Set once this item's links were fetched afresh after the CDN refused them.
  private var didRefreshLinks = false
  /// Links from kino.pub's other server were tried for this item (`tryOtherServerOnce`).
  private var didTryOtherServer = false
  private var actionsService: UserActionsService
  /// Only for resolving missing stream links — see `resolveStreamLinksIfNeeded`.
  let contentService: VideoContentService
  private var cardLookup: Task<any PlayableItem & Sendable, Error>?
  /// Skip times of the stream playing (`PlaybackSkip.swift`), the clock that watches
  /// them, and the skip on offer now: AVKit's button on tvOS, ours on iOS and the Mac.
  var skipSegments: SkipSegments?
  var skipDurationSeconds: Double = 0
  var skipSegmentsTask: Task<Void, Never>?
  var skipObserverToken: Any?
  @Published var skipOffer: PlaybackSkip.Offer?
  /// A concert's songs in the video playing, for our Chapters button on iPhone and iPad,
  /// where AVKit shows none (`PlayerChaptersButton`). Empty for anything else.
  @Published private(set) var playerChapters: [HLSChapters.Chapter] = []
  /// The skip just taken, until the clock has passed it.
  var skippedOffer: PlaybackSkip.Offer?
  /// Share of the countdown left before the skip takes itself, 1 → 0.
  @Published var skipCountdownLeft: Double = 1
  /// An automatic skip is counting down (style auto-skips and it has not been cancelled).
  @Published var skipCountdownActive = false
  /// The stream time the offer on screen appeared at. Nil once auto-skip is cancelled
  /// (a pause or seek) or the kind was already skipped in this stream.
  var skipOfferShownAt: Double?
  /// Playback time already counted toward an automatic skip. Hidden chrome and an open
  /// menu do not add to it — the skip must not fire while the chip is off screen.
  var skipCountdownElapsed: Double = 0
  var skipCountdownAnchor: Double?
  /// Last playhead the skip clock saw: a jump from here is a seek, which cancels auto-skip.
  var skipLastTickSeconds: Double?
  /// Paused while Skip would not be on screen (chrome / transport menus). iOS and
  /// macOS set this from `PlayerChromeMonitor`; tvOS from the transport-bar
  /// delegate plus a menu poll (`refreshTVSkipGate`).
  var skipCountdownSuspended = false
  /// The viewer chose to keep watching this segment (the X, or «Смотреть титры»).
  var dismissedOffer: PlaybackSkip.Offer?
  /// Kinds already skipped in this stream: going back into one shows the button again,
  /// but it does not take itself a second time.
  var skippedKinds: Set<SkipSegments.Kind> = []
  /// Pause cancels an armed auto-skip; buffering (`waitingToPlay`) does not.
  var skipRateObservation: NSKeyValueObservation?
  var skipTimeJumpedObserver: NSObjectProtocol?
#if os(tvOS)
  /// AVKit's Skip action, kept so its ring or countdown title can be redrawn in place.
  var skipAction: UIAction?
  /// AVKit only presents Skip while the transport bar is down. Starts `true` so
  /// auto-Skip cannot fire before the first visibility callback.
  var transportBarVisible = true
  /// Speed / Subtitles / Audio / similar menus over the player.
  var transportMenuActive = false
#endif
  /// What the info panel is enriched from, beyond kino.pub — see `PlaybackMediaContext`.
  private let metadataService: MetadataService
  private var cues: [SubtitleCue] = []
  private var secondaryCues: [SubtitleCue] = []
  private var cueLoadTasks: [Task<Void, Never>] = []
  private var didPreparePlayback = false
  /// Playback position of the last successful `/v1/watching/marktime` tick.
  private var lastServerMarkPosition: TimeInterval = 0
  /// kino.pub `marktime` calls of this manager, in order: a 30 s tick queued before the
  /// end must not land after it (the server would unwatch the title from the older play head).
  private var watchMarkChain: Task<Void, Never>?
  /// The same for an external video's provider (`reportExternalProgress`), kept apart: a
  /// film or an episode kino.pub carries is reported to both on their own cadence.
  private var lastExternalMarkPosition: TimeInterval = 0
  /// This stream has been reported finished (`markFinished`). No position after that may
  /// overwrite it: a Skip that finishes the title leaves the playhead at the credits, and
  /// the closing mark from `finalizeCurrentPlayback` would put the episode back to ~80 %
  /// locally and on kino.pub, which derives watched from the last marktime.
  private var reportedFinished = false
  /// An external video's provider (soap4.me) was told the episode is seen; once is enough.
  private var reportedExternalWatched = false
  /// Server marktime cadence — local resume stays on the observer's 10s period.
  private static let serverMarkInterval: TimeInterval = 30
  /// Held strongly: `AVAssetResourceLoader` only keeps a weak reference to its delegate.
  private var masterLoader: HLSMasterResourceLoader?
  /// The `selectionGeneration` whose audio rows are being read again before a reload
  /// already decided on; set before the read starts, so no second report slips in.
  private var rereadingRowsGeneration: Int?
  /// Set once a stream failed through the master rewrite; this session plays the plain
  /// URL from then on (`fallBackWithoutMasterRewrite`).
  private var bypassesMasterRewrite = false
  /// The MP4 playing has subtitle files joined to it (`SidecarSubtitleComposition`).
  private var joinsSubtitles = false
#if os(iOS) || os(visionOS)
  /// Route changes while a master plays through our loader: AirPlay video needs the plain
  /// URL (`airPlayNeedsPlainMaster`).
  private var airPlayRouteObserver: NSObjectProtocol?
#endif
  /// What this playback may still try without asking the viewer, so a stream that keeps
  /// dying ends in the alert instead of a reload loop.
  private var recovery = StreamRecoveryBudget()
  /// The title has shown a picture since the viewer opened it, across reloads (unlike
  /// `sawFirstFrame`): from then on no other source takes over by itself.
  private var hasPlayed = false
  /// Where the stream stood when it died, for the reload to open at. More exact than the
  /// local store's ten-second tick, and there for modes the store does not cover.
  private var recoveryResumeTime: TimeInterval?
  private var statusObservation: NSKeyValueObservation?
  private var seekObservation: NSKeyValueObservation?
  private var playbackFailureObserver: NSObjectProtocol?
  private var endOfPlaybackObserver: NSObjectProtocol?
  /// Set once the resume point has been asked for, so a re-entering view cannot ask twice.
  private var didFetchWatchMark = false
  /// Bumped whenever the viewer moves the playhead themselves (a chapter, a setlist song):
  /// a resume point that arrives after that must not drag playback back.
  private var viewerSeekGeneration = 0
  /// «Начать сначала» from Play's long press: no resume point, local or the server's, for
  /// the first run (`PlaybackSession.startFromBeginning`).
  var startsFromBeginning = false
  /// A setlist song's start (`PlaybackSession.start(itemID:at:)`): the stream opens here, and
  /// no resume point, local or the server's, moves it.
  private var startsAt: TimeInterval?
  private var resolvingFallback: Task<Void, Never>?
  /// Arms when a stream starts preparing. AVFoundation reports a stalled master or
  /// variant fetch as *nothing* — no failure, no log line — so without a timeout a hung
  /// load is an infinite spinner with no way out and no answer for the viewer.
  private var prepareWatchdog: Task<Void, Never>?
  /// Arms after `play()`, waiting for the picture to move. `readyToPlay` is not enough:
  /// a host can accept TCP and never deliver a frame.
  private var firstFrameWatchdog: Task<Void, Never>?
  /// Looks after a stream that has shown its picture: AVPlayer waits for minutes on a CDN
  /// that refuses the next segments before it fails the item (`watchForStall`).
  private var stallWatch: Task<Void, Never>?
  /// Duration of the item being prepared: a Flex-style stub is a 5–20 s clip that
  /// becomes numeric only after the playlists (or the MP4 header) are read.
  private var durationObservation: NSKeyValueObservation?
  /// The resume this start meant to open at, kept through a stub-clip fallback so the
  /// next source does not inherit the stub's playhead.
  private var intendedResumeTime: TimeInterval?
  /// Stub check already ran for this `AVPlayerItem` (duration can fire more than once).
  private var stubCheckedItem: ObjectIdentifier?
  /// Set the moment `timeControlStatus` becomes `.playing` for this item.
  private var sawFirstFrame = false
  private var awaitsFirstFrameForSubtitles = false
  /// Sources already tried this start, so a silent host does not loop Filmix → kino.pub → Filmix.
  private var triedAlternativeIDs: Set<String> = []
  /// Set while the stream is prepared before any player screen shows it — the card's
  /// spinner (`PlaybackLauncher`). Ready then means ready and positioned, not playing:
  /// `releaseHold` starts it once the screen is up.
  private(set) var holdsAtReady = false
  /// When this item's prepare began, for the `play timing` log lines: how long the start
  /// took, link by link, written at notice level so a device's log keeps it.
  private var prepareStartedAt: Date?
  /// When the viewer began to wait: `prepareStartedAt` of the first link tried, kept through
  /// reloads, so the log names the whole wait and not the last link's share of it.
  private var waitStartedAt: Date?
  private var waitElapsed: String {
    waitStartedAt.map { String(format: "%.2f", Date().timeIntervalSince($0)) } ?? "-"
  }
  private var firstPlayObservation: NSKeyValueObservation?
  /// The resume point handed to the item before it loaded, so the ready-time seek can see
  /// it is already there.
  private var preSeekedResumeTime: TimeInterval?
  /// The `AVPlayerItem` made for `playItem`, and which film or episode that is: a watch mark
  /// is written only while the two still belong together (`saveWatchMark`).
  private weak var preparedItem: AVPlayerItem?
  private var preparedItemPlace: String?
  private var prepareElapsed: String {
    prepareStartedAt.map { String(format: "%.2f", Date().timeIntervalSince($0)) } ?? "-"
  }

  /// Prepared ahead of its screen: ready stops short of playing until `releaseHold`.
  func holdAtReady() { holdsAtReady = true }

  /// Prepared for a row of «Выберите версию»: the viewer picked this source, so a start
  /// that fails is told on the row, not replaced by another source. Until the player is up.
  private(set) var staysOnPickedSource = false
  func stayOnPickedSource() { staysOnPickedSource = true }

  /// The player screen has taken this stream: play if it is ready, or as soon as it is.
  func releaseHold() {
    guard holdsAtReady else { return }
    holdsAtReady = false
    staysOnPickedSource = false
    if playbackState == .ready {
      player.play()
      armFirstFrameWatchdog()
    }
  }

  /// Every link this item can be played from, in order (`BestVideoQualityFinder.deliveryChain`):
  /// built once per item on prepare and kept across reloads, so a reload replays the link
  /// that was playing. `nil` until the first prepare, and again after `retarget` / Try Again.
  private var sourceChain: [URL]?
  /// Which link of `sourceChain` is playing or being prepared.
  private var sourceIndex = 0
  /// «Смотреть онлайн» after a download failed: this playback takes the stream links and
  /// passes the copy on disk by. Cleared when the manager is retargeted to another item.
  private var skipsDownloads = false
  /// Resume point waiting for the item to become `readyToPlay` (fetch often races prepare).
  private var pendingResumeTime: TimeInterval?
  /// What this title is, for track selection: anime, and its original language. Derived
  /// outside the player — the item payload knows its genres and countries, an `Episode`
  /// does not. See `PlaybackSession.trackProfile(for:)`.
  private var trackProfile: TitleTrackProfile
  /// What every scope has learned about dubs and subtitles. Read on open, written on a
  /// pick and once a play counts.
  private let trackPreferences: TrackPreferenceStore
  /// Who answers "what will this play" — the same object a card or a Play button asks, so
  /// the two cannot disagree. Injectable so the wiring can be tested without the app's
  /// shared context behind it.
  private let preflight: PlaybackPreflight
  /// One play is worth one unit of weight, so a session records at most one audio
  /// signature: the explicit pick if there is one, otherwise what it opened with, once
  /// the episode has been watched far enough to count.
  private var recordedAudioSignature: AudioTrackSignature?
  /// Set once this session's subtitle choice has been written down.
  private var recordedSubtitleSignature: SubtitleChoiceSignature?
  /// What this playback asked the system player for, and the viewer's picks since — the
  /// line a pick of their own is told apart by (`noteViewerPicks`, `PickWatch`).
  private var audioPicks = PickWatch<AudioTrackSignature>()
  /// The API row playing now, codec and all: what a move between two copies of one dub is
  /// told by (`noteDolbyChoice`).
  private var openedAudioRow: AudioTrackInfo?
  /// It has been seen playing: until then another row is the selection still on its way.
  private var sawOpenedAudioRow = false
  /// The dubs a playing download holds (`playableOptions`); nil for a stream.
  private var downloadedAudio: [AVMediaSelectionOption]?
  private var subtitlePicks = PickWatch<SubtitleChoiceSignature>()
  /// `AVPlayerItemMediaSelectionDidChange` for the item playing: a pick in the system
  /// Audio / Subtitles menu is written down the moment it is made, not on the next tick —
  /// switching episodes seconds after a pick used to lose it.
  private var mediaSelectionObserver: NSObjectProtocol?
  private static let loaderQueue = DispatchQueue(label: "com.soda.kinopub.hls-master-loader")

  /// Fires once the asset has published its audio renditions, which is when a sensible
  /// default track can be chosen.
  private var audioReadyObservation: NSKeyValueObservation?
  /// The `.audible` group and its options, cached once the item is ready so the menu and
  /// the checkmarks don't have to re-read the asset on every rebuild.
  private var audibleGroup: AVMediaSelectionGroup?
  /// Set once we've auto-picked a default, so a later readiness callback can't stomp a
  /// manual choice the user made in the meantime.
  private var didChooseDefaultAudio = false
  /// The `.legible` group, kept for the same reason as the audible one: it is where the
  /// resolver's subtitle decision is applied, and where a pick made in the system player's
  /// own menu is read back from.
  private var legibleGroup: AVMediaSelectionGroup?
  /// Bumped when a playback is torn down. `retarget` keeps the old item attached until the
  /// new one is ready (no black flash), so `player.currentItem === item` alone cannot tell
  /// a track-selection task of the old playback from one of the new; this can.
  private var selectionGeneration = 0
  /// The renditions the subtitles are chosen among: the group's, or only those on disk
  /// when the stream is a download (`playableOptions`).
  private var legibleOptions: [AVMediaSelectionOption] = []
#if os(iOS) || os(visionOS) || os(tvOS)
  /// What the info panel currently shows and the picture already fetched for it, kept
  /// apart so a late enrichment re-stamp doesn't drop the artwork and vice versa.
  private var externalMetadataContext: MediaContext?
  private var externalMetadataArtwork: AVMetadataItem?
  /// The candidate the artwork above was asked for, so a re-stamp only downloads again
  /// when it now has a better one.
  private var externalMetadataArtworkURL: URL?
  /// The best picture a download was already started for: a later stamp with the same one
  /// must not start a second.
  private var externalMetadataArtworkRequested: URL?
  private var metadataEnrichmentTask: Task<Void, Never>?
#endif
#if os(tvOS)
  /// The system player screen we drive on tvOS. Held weakly: AVKit owns it, we only
  /// reach in to hang metadata and the transport-bar menus off it.
  private(set) weak var playerViewController: AVPlayerViewController?
  /// The episode the system Up Next panel offers, resolved when the stream was
  /// prepared. The player controller's delegate reads it when the panel is accepted —
  /// the proposal object itself is AVKit's and carries none of our model.
  private(set) var pendingNextEpisode: Episode?
  /// What the Info tab's buttons do. The screen hosting this manager's controller owns
  /// both answers — swapping the stream in place, leaving for a page — so it installs
  /// them; the manager only decides which buttons exist (`rebuildInfoViewActions`).
  var onPlay: ((any PlayableItem) -> Void)?
  var onGoToTitle: ((_ itemID: Int) -> Void)?
  /// The system's own Info buttons (*From Beginning*), read by the screen before anything
  /// set the list — the getter answers empty once it has been set (tvOS 27.2).
  var systemInfoActions: [UIAction] = []
  /// What the Up Next tab was last built from — ids, names, stills — so a rebuild with the
  /// same facts does not replace a tab the viewer may be standing in, and one with better
  /// facts (TMDB's name for «Эпизод 3») does.
  private var upNextSignature: [String] = []
  /// The Season tab's seasons/ids, so an Up Next enrichment does not rebuild it under
  /// the remote.
  private var episodesSignature: [String] = []
  /// Held so a rebuild of one tab can keep the other instance (`customInfoViewControllers`
  /// is replaced as a whole array).
  private var episodesTab: UIViewController?
  private var upNextTab: UIViewController?
  /// The series of another source's episode (`currentSourceEpisodes`).
  private var sourceEpisodes: SourceEpisodes?
  /// One details fetch when the snapshot has no seasons (Continue Watching already
  /// caches them; the detail page does too).
  private var episodesFetchStarted = false
  /// The item's facts have reached `externalMetadata` (or there were none to give): until
  /// then the custom tabs wait, so AVKit builds the strip once, with Info in it.
  private var hasStampedInfo = false
  /// TMDB's episodes of the season playing, once asked (`loadEpisodesSchedule`).
  /// Holes — official episodes kino.pub has not uploaded — stand in the rail.
  private var episodesSchedule: [EpisodeSchedule]?
  /// Official rows keyed by kino.pub episode number, so the player's Episodes tab
  /// uses the same stills and names as the title page's season rail.
  private var episodesMatchedSchedule: [Int: EpisodeSchedule] = [:]
  private var episodesScheduleAsked = false
  /// The model's facts per upcoming episode once the enrichment sources answered.
  private var upNextEnriched: [Int: MediaContext] = [:]
  private var upNextAsked: Set<Int> = []
  /// The live player's tabs (`rebuildLiveTabs`) — Schedule and Channels — and what each
  /// was last built from, so a rebuild with the same facts keeps the tab under the remote.
  private var scheduleTab: UIViewController?
  private var channelsTab: UIViewController?
  private var scheduleSignature: [String] = []
  private var channelsSignature: [String] = []
  /// Every channel's guide, for both live tabs: asked once per player, kept across
  /// channel switches (it is keyed by channel).
  private var liveTabsGuide: [Int: [EPGProgram]] = [:]
  /// Channels whose guide the live tabs already asked for: a switch to another source's
  /// channel asks again for that source's set.
  private var liveTabsGuideAsked = Set<Int>()
#endif
  /// A download's audio rows from the series' payload (`apiAudioTracks`), once read.
  private var downloadAudioRows: [AudioTrackInfo]?
  /// After the stream reaches the end: dismiss, or play the next episode in place.
  var onPlaybackEnded: ((PlaybackEndAction) -> Void)?

  /// Every link this item can play from right now, best first: one for a download, a
  /// trailer or a channel, the delivery fallbacks for a stream (`deliveryChain`). Empty
  /// when there is none — `URL(string: "")` is nil, and an item without a trailer link
  /// used to crash the app on open.
  @MainActor
  private var playbackSources: [URL] {
    switch watchMode {
    case .media:
      if !skipsDownloads, let download = downloadedSource { return [download] }
      let chain = BestVideoQualityFinder.demoting(
        BestVideoQualityFinder.deliveryChain(for: playItem.files),
        hosts: StreamHostHealth.recentlyFailed())
#if DEBUG
      // `-PIRATICBlackholeStreamHost <host>` sends that host's links to an address that
      // never answers — an SNI-blocked host as the player sees it — so the switch to the
      // next link can be watched without a blocking ISP.
      if let blocked = UserDefaults.standard.string(forKey: "PIRATICBlackholeStreamHost") {
        return chain.map { url in
          guard url.host?.hasSuffix(blocked) == true,
                var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
          parts.host = "10.255.255.1"
          return parts.url ?? url
        }
      }
#endif
      return chain
    case .trailer:
      return playItem.trailerURL.map { [$0] } ?? []
    case .live:
      return playItem.files.first.flatMap { URL(string: $0.url.hls) }.map { [$0] } ?? []
    }
  }

  /// The copy of this item on disk, HLS package or MP4, when there is one.
  @MainActor
  private var downloadedSource: URL? {
    // DownloadMeta.id is the series/content id; Episode.id is the episode id while
    // metadata.id is the series. Match either so a downloaded item opened from detail
    // plays locally instead of streaming.
    let contentIds: Set<Int> = [playItem.id, playItem.metadata.id]
    for contentId in contentIds {
      if let hls = AppContext.shared.hlsDownloadsStore.asset(
        forId: contentId,
        video: playItem.metadata.video,
        season: playItem.metadata.season
      ) {
        return hls.localFileURL
      }
    }
    // A film opened offline: its page is painted from the listing (the details call
    // failed), which has no videos, so `video` is nil while the download says 1.
    // That lookup found nothing and the player said "no playable link" in airplane
    // mode (Sasha, 2026-11-16). A film has one download per title: take it.
    if playItem.metadata.season == nil {
      for contentId in contentIds {
        if let hls = AppContext.shared.hlsDownloadsStore.filmAsset(forId: contentId,
                                                                   video: playItem.metadata.video) {
          return hls.localFileURL
        }
      }
    }
    let downloadedFiles = downloadedFilesDatabase.readData() ?? []
    // This very episode: any file of the series used to do (found 2026-12-25).
    let sameItem = downloadedFiles.filter {
      contentIds.contains($0.metadata.id) && $0.metadata.metadata.season == playItem.metadata.season
        && (playItem.metadata.season == nil || $0.metadata.metadata.video == playItem.metadata.video)
    }
    let playURLs = Set(playItem.files.map(\.url.http))
    let chosen = sameItem.first(where: { playURLs.contains($0.originalURL.absoluteString) })
      ?? sameItem.first
    if let chosen, FileManager.default.fileExists(atPath: chosen.localFileURL.path) {
      return chosen.localFileURL
    }
    return nil
  }

  /// The link being played or prepared, from the chain built on the first prepare.
  @MainActor
  private var fileURL: URL? {
    guard let sourceChain, sourceChain.indices.contains(sourceIndex) else { return nil }
    return sourceChain[sourceIndex]
  }

  /// The CDN's `hls` link, the last of the chain, carries one dub, and the link says which:
  /// the one this title opens with rather than the first. Asked again on every prepare, so a
  /// dub picked meanwhile is the one a reload brings. Other links come back as they are.
  private func voiced(_ link: URL) -> URL {
    guard watchMode == .media, !(playItem is ExternalVideo), SingleVoiceStream.isLink(link) else { return link }
    let rows = playItem.audioTracks
    let dub = preflight.plan(for: playItem, profile: trackProfile).decision.audio
      .map { DolbyPreference.track(for: $0, in: rows) }
    let voiced = SingleVoiceStream.link(link, audio: dub?.index)
    Logger.app.notice("tracks · one-dub link: item=\(self.playItem.id) audio=\(dub?.index ?? 0) of \(rows.count)")
    return voiced
  }

  /// The scopes this playback teaches and reads. A trailer teaches nothing; the rest is
  /// `PlaybackPreflight`'s to decide, so a card and the player read the same history.
  private var trackScopes: [TrackMemoryScope] {
    guard playsTitle else { return [] }
    return preflight.scopes(for: playItem, profile: trackProfile)
  }

  @MainActor
  init(playItem: any PlayableItem,
       watchMode: WatchMode,
       downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>,
       actionsService: UserActionsService,
       contentService: VideoContentService = AppContext.shared.contentService,
       metadataService: MetadataService = AppContext.shared.metadataService,
       trackProfile: TitleTrackProfile = TitleTrackProfile(),
       trackPreferences: TrackPreferenceStore = .shared,
       preflight: PlaybackPreflight = .shared,
       plan: PlaybackPlan? = nil) {
    self.plan = plan ?? .unknown(itemID: playItem.id)
    self.playItem = playItem
    self.watchMode = watchMode
    self.actionsService = actionsService
    self.downloadedFilesDatabase = downloadedFilesDatabase
    self.contentService = contentService
    self.metadataService = metadataService
    self.trackProfile = trackProfile
    self.trackPreferences = trackPreferences
    self.preflight = preflight
#if DEBUG
    // `-PIRATICMuted YES`: a probe run (screenshots, `-PIRATICPlayEpisode`) makes no sound
    // on a Mac someone is using.
    if UserDefaults.standard.bool(forKey: "PIRATICMuted") { player.isMuted = true }
#endif
    // KVO handlers here are `@Sendable`: a change may be reported from any thread, so they
    // touch nothing of the main actor's and go to the main queue, in order.
    rateObservation = player.observe(\.rate, options: [.new]) { @Sendable [weak self] player, _ in
      DispatchQueue.main.async {
        guard let self else { return }
        let wasPlaying = self.isPlaying
        self.isPlaying = player.rate > 0
        // A pause marks the position now rather than at the next 30 s tick: a viewer who
        // pauses and switches device finds the same spot there.
        if wasPlaying, !self.isPlaying { self.markWatchPositionNow() }
        // Trakt / WeTrakr / MyShows: «смотрит сейчас» on play, held on pause.
        if wasPlaying != self.isPlaying { self.scrobble(self.isPlaying ? .start : .pause) }
      }
    }
#if canImport(UIKit)
    let leaving = UIApplication.didEnterBackgroundNotification
#elseif canImport(AppKit)
    let leaving = NSApplication.willTerminateNotification
#endif
    leavingObserver = NotificationCenter.default.addObserver(forName: leaving, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.markWatchPositionNow() }
    }

    // Local resume every ~10s; server marktime every ~30s (see `saveWatchMark`).
    playerTimeObserver = PlayerTimeObserver(player: player, period: 10.0, timeUpdateHandler: { [weak self] time in
      guard let self else { return }
      self.saveWatchMark(time: time)
      self.recordWatchStats()
      self.warmNextEpisodeIfNear(time)
      // AVFoundation also fires this observer on every time jump — the resume seek right
      // after the player opens, a scrub — and reading `currentMediaSelection` then waits
      // (dispatch_sync) on the item's queue while it is still busy: a 0.5 s main-thread
      // hang on iPhone (hang report 2026-12-02). The selection is read only on a regular
      // tick: about one period of playback since the previous fire.
      let previous = self.lastTickTime
      self.lastTickTime = time
      guard let previous, abs(time - previous - 10.0) < 2.0 else { return }
      // The pick first, so a pick the selection-change notification missed is recorded as
      // one and not as a play. Subtitles have no plays to count — they are the mode plus
      // the latest pick (docs/product/playback-tracks.md). Ten seconds into a playing
      // stream the selection has settled whatever the system reported on the way there.
      self.noteViewerPicks(settling: true)
      self.persistAudioSelectionIfNeeded(at: time)
    })

    addCueTimeObserver()
    addWatchMeterObserver()
    configureSubtitles()
    followLiveGuide()
  }

  /// Loads the playable URL into `player`. Safe to call more than once; only the first
  /// run does work. Playback starts itself once the item is ready **and the resume point
  /// has been applied** — the local store knows it synchronously, so the first frame is
  /// the position the viewer left off at, not 0:00 with a visible jump a beat later.
  /// The audio-name rewrite happens inside the resource loader while the master is being
  /// fetched, never as a step before it.
  @MainActor
  func preparePlayback() async {
    guard !didPreparePlayback else { return }
    didPreparePlayback = true
    let started = Date()
    prepareStartedAt = started
    if waitStartedAt == nil { waitStartedAt = started }
    recovery.beginStart()

    // Armed before the links are asked for: a hung `media-links` call is a spinner too.
    // Re-armed for the link itself once it is known.
    armPrepareWatchdog(hasBackup: false)

#if os(iOS) || os(visionOS) || os(tvOS)
    // Before the first frame: without this the iPhone plays a film through the ringer
    // switch, which means no sound at all and no volume key that can bring it back.
    PlaybackAudioSession.activate()
#endif

    let generation = selectionGeneration
    if let deferred = playItem as? DeferredCardPlayback {
      let lookup = deferred.takeLookup(using: contentService)
      cardLookup = lookup
      do {
        let resolved = try await lookup.value
        guard generation == selectionGeneration, playbackState == .preparing else { return }
        cardLookup = nil
        playItem = resolved
        watchMode = resolved.titleWatchMode
        trackProfile = PlaybackSession.trackProfile(for: resolved)
        plan = PlaybackPreflight.shared.plan(for: resolved, profile: trackProfile)
        configureSubtitles()
        if !startsFromBeginning, startsAt == nil,
           let watched = PlaybackLauncher.watchedPlace(of: resolved) {
          if watched.atEnd || WatchProgress(position: watched.place, duration: watched.runtime).isFinished {
            startsFromBeginning = true
          } else {
            startsAt = watched.place
          }
        }
#if os(macOS)
        RecentPlaybacks.shared.record(resolved, mode: watchMode)
#endif
      } catch {
        guard generation == selectionGeneration, playbackState == .preparing else { return }
        cardLookup = nil
        prepareWatchdog?.cancel()
        playbackState = .failed(error.userFacingMessage)
        return
      }
    }
    await resolveStreamLinksIfNeeded()
    guard generation == selectionGeneration, playbackState == .preparing else { return }
    if sourceChain == nil {
      sourceChain = playbackSources
      sourceIndex = 0
    }

    guard let source = fileURL.map(voiced) else {
      Logger.app.error("No playable URL for item \(self.playItem.id) in \(String(describing: self.watchMode)) mode")
      playbackState = .failed("No playable link for this item".localized)
      return
    }
    // A hover-prefetch that sat until the signature was about to die: AVPlayer would
    // wait forever on the 403 instead of failing. Fresh URLs before the first request.
    if isYouTubeTrailerStream, YouTubeStream.needsRefresh(source),
       reResolveYouTubeOnce(message: "Couldn't Load".localized) {
      return
    }

    // The stream we are about to open, by host and kind — a TLS / reset failure from the
    // CDN and "we picked the wrong link" look identical on screen otherwise.
    let chainCount = sourceChain?.count ?? 1
    Logger.app.notice(
      "play mode=\(String(describing: self.watchMode), privacy: .public) item=\(self.playItem.id) files=\(self.playItem.files.count) host=\(self.logHost(source) ?? "local", privacy: .public) kind=\(source.pathExtension, privacy: .public) link=\(self.sourceIndex + 1)/\(chainCount) after=\(self.prepareElapsed, privacy: .public)s"
    )
    // A copy on disk opens in well under a second. One that is still loading after the
    // short timeout is reaching for the network — a package that is not complete, or
    // whose links belong to another account — and the viewer hears why at once rather
    // than after the full wait.
    let hasAlternative = (playItem as? ExternalVideo)?.fallback != nil
    armPrepareWatchdog(hasBackup: hasAlternative || sourceIndex + 1 < chainCount || source.isFileURL,
                       progressive: !source.isFileURL && source.pathExtension.lowercased() == "mp4")
    if source.isFileURL {
      let offline = AVURLAsset(url: source).assetCache.map { $0.isPlayableOffline ? "yes" : "no" } ?? "-"
      Logger.app.info("play download item=\(self.playItem.id) playableOffline=\(offline, privacy: .public)")
    }
    if let video = lampacVideo {
      if source.pathExtension.lowercased() == "mpd" {
        prepareWatchdog?.cancel()
        _ = handleLampacStartup(error: nil, status: nil, message: "")
        return
      }
      sourceStatus = String(format: String(localized: "Lampac_Opening"), video.name ?? "Lampac")
    }
    let asset = playbackAsset(for: source)
#if !os(tvOS)
    // Chapters are read once, by whoever loads the asset first: an item made at once left
    // `availableChapterLocales` empty for good and AVKit's Chapters hidden, though the
    // loader served the JSON (Mac probe, 2026-12-06). Loading them first is the master
    // fetch the item would make anyway, then the item reuses it.
    if let loader = masterLoader, loader.carriesChapters, asset.resourceLoader.delegate === loader {
      let locales = try? await asset.load(.availableChapterLocales)
      // Another play started meanwhile: it owns the player now.
      guard masterLoader === loader else { return }
      Logger.app.info("Setlist chapters: \(locales?.count ?? 0) chapter locales before the item")
    }
#endif
    var playable: AVAsset = asset
    // A source's subtitle files beside its MP4 (soap4.me): joined as the video's own tracks.
    // Languages they leave out come from the other connected sources (`SubtitlePool`).
    joinsSubtitles = false
    if let video = externalTitle, !video.isHLS, !bypassesMasterRewrite, !airPlayNeedsPlainMaster {
      let generation = selectionGeneration
      let own = Set(video.subtitleFiles.map { SubtitleTracks.languageKey($0.lang) })
      let missing = SubtitlePool.languages.filter { !own.contains($0) }
      let service = contentService
      // A composition reads the file without the headers its source wants.
      let pool: Task<[PooledSubtitle], Never>? = missing.isEmpty || !video.httpHeaders.isEmpty ? nil : Task {
        await SubtitlePool.shared.files(for: video, using: service)
      }
      // A service's file is downloaded before the picture: only the viewer's first language,
      // and only where Settings say subtitles always open.
      let first = SubtitlePool.languages.first
      let wantsServices = pool != nil && ExternalSubtitlesAccess.isConfigured
        && PlaybackLanguagePreferences.subtitleMode == .always && missing.first == first
      var fromServices: (@Sendable () -> Task<ExternalSubtitleInjection.Offer?, Never>)?
      if wantsServices, let first {
        fromServices = { [weak self] in
          Task {
            guard let target = await self?.externalSubtitleTarget() else { return nil }
            return await ExternalSubtitleInjection.search([first], target: target,
                                                          enabled: ExternalSubtitlesAccess.enabled).first
          }
        }
      }
      let joined = await SidecarSubtitleComposition.asset(remote: asset, subtitles: video.subtitleFiles,
                                                          languages: missing, pool: pool, service: fromServices)
      // Another play started meanwhile: it owns the player now.
      guard generation == selectionGeneration, (playItem as? ExternalVideo)?.sourceKey == video.sourceKey else { return }
      // AirPlay may have been picked while the files were joined.
      if let joined, !airPlayNeedsPlainMaster {
        playable = joined
        joinsSubtitles = true
#if os(iOS) || os(visionOS)
        watchForAirPlay()
#endif
      }
    }
    let item = AVPlayerItem(asset: playable)
    // Cap adaptive HLS to the user's chosen quality. Harmless for local/trailer playback.
    if watchMode == .media, let maxResolution = StreamQuality.current.maxResolution {
      item.preferredMaximumResolution = maxResolution
    }
    // The resume point we already have, before any network: the local store is written
    // every ten seconds of playback and answered synchronously. The server's mark is
    // still fetched on ready and can move the position forward (see `fetchWatchMark`).
    // A watched one starts over: what is left past 85 % is credits, and opening there
    // sent the next episode straight to its own end (Sasha, 2026-11-10).
    if marksTitle, canReportWatching, let place = knownResumePosition {
      pendingResumeTime = place
    }
    // The provider's own resume point (soap4.me's `start_from`), for a video it keeps —
    // unless kino.pub's place for the same film or episode is further on.
    if let video = playItem as? ExternalVideo, let resume = video.resumeAt, resume > 5 {
      pendingResumeTime = max(resume, pendingResumeTime ?? 0)
    }
    // Another source's film or episode kino.pub doesn't carry: this device's own place.
    if let video = externalTitle, video.kinoPubMark == nil, let local = ExternalTitleProgress.position(of: video) {
      pendingResumeTime = max(local, pendingResumeTime ?? 0)
    }
    if startsFromBeginning {
      pendingResumeTime = nil
    }
    if let startsAt {
      pendingResumeTime = startsAt
    }
    if watchMode != .live, let recovery = recoveryResumeTime {
      pendingResumeTime = recovery
    }
    recoveryResumeTime = nil
    // The resume point goes to the item before it loads: AVFoundation then fetches the
    // segments at that point first, instead of buffering 0:00, getting ready there and
    // only then seeking — which cost another ~2.5 s of segment fetches from Dubai
    // (probe on Sasha's Mac 2026-12-10: 8.5 s → 6.5 s to the first frame at 30:00).
    // Not exact: it lands on the segment's start, a few seconds before the mark.
    if let resume = pendingResumeTime, resume > 0 {
      intendedResumeTime = resume
      Self.queueSeekBeforeReady(item, to: resume)
      preSeekedResumeTime = resume
    } else {
      preSeekedResumeTime = nil
    }
    observePlaybackState(of: item)
    announceKinopubPlayback()
    observeEndOfPlayback(of: item)
    observeMediaSelection(of: item)
    // Set before the item is handed over: automatic criteria are applied as it loads.
    player.appliesMediaSelectionCriteriaAutomatically = false
    player.replaceCurrentItem(with: item)
    preparedItem = item
    preparedItemPlace = placeKey
#if os(tvOS)
    // In sidecar mode the legible group stays unselected — the overlay draws instead.
    if !FeatureFlags.tvOSSidecarSubtitles {
      pinMediaSelection(on: item)
    }
    installNextEpisodeProposal(on: item)
#else
    pinMediaSelection(on: item)
#endif
#if os(iOS) || os(visionOS) || os(tvOS)
    // AVPlayerItem.externalMetadata is absent on macOS (AVPlayerView / the window title
    // bar carry the name there instead) — see the customization-surface table in
    // player-and-media.md.
    configureExternalMetadata()
#endif
    audibleGroup = nil
    openedAudioRow = nil
    sawOpenedAudioRow = false
    didChooseDefaultAudio = false
    configureDefaultAudioWhenReady()
#if os(tvOS)
    rebuildTransportBarMenus()
#endif
  }

  /// An episode that came from a `nolinks=1` details call has no files until now. One
  /// `/v1/items/media-links` call brings them, and the subtitle tracks — configured at
  /// init, when the episode still had none — are rebuilt from what arrived.
  @MainActor
  private func resolveStreamLinksIfNeeded() async {
    // "Nothing to play from" rather than "files are empty": a downloaded episode plays
    // from disk without any links, and must not spend a request to learn that.
    guard watchMode == .media,
          sourceChain == nil,
          playbackSources.isEmpty,
          let episode = playItem as? Episode else { return }
    let generation = selectionGeneration
    let filled = await MediaLinksResolver.shared.filled(episode, using: contentService)
    // Retargeted while the links were on their way: these are not what it plays now.
    guard generation == selectionGeneration else { return }
    playItem = filled
    configureSubtitles()
  }

  /// kino.pub masters route through `HLSMasterResourceLoader` so the Audio picker gets our
  /// dub names (`FeatureFlags.namesStreamAudioTracks`, or the full
  /// `rewritesStreamTrackMenus`). Trailers, downloaded files, MP4 and AirPlay get the URL
  /// as it is.
  private func playbackAsset(for source: URL) -> AVURLAsset {
    if let video = playItem as? ExternalVideo {
      return externalVideoAsset(video, source: source)
    }
    // External subtitles ride on the same loader: a connected service routes the master
    // through it even with the relabel off.
    let wantsSubtitles = !bypassesMasterRewrite
      && (ExternalSubtitlesAccess.isConfigured || SubtitlePool.canAsk(for: playItem)
          || playItem.subtitles.contains { !$0.url.isEmpty })
    // A concert's songs as chapters ride on it too (`HLSChapters`; tvOS has its own API).
#if os(tvOS)
    let chapters: HLSChapters? = nil
#else
    let setlist = setlistStreamChapters()
    // iPhone and iPad: AVKit there draws no chapters at all, so our own button lists them
    // (`PlayerChaptersButton`) — from the setlist, whatever stream plays, MP4 too.
    if (setlist?.chapters ?? []) != playerChapters {
      playerChapters = setlist?.chapters ?? []
    }
    let chapters = bypassesMasterRewrite ? nil : setlist
#endif
    let relabel = trackRelabel
    guard relabel != .none || wantsSubtitles || chapters != nil,
          !bypassesMasterRewrite,
          !airPlayNeedsPlainMaster,
          watchMode == .media,
          let scheme = source.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          // The progressive `http` fallback is an MP4, not a master to rewrite.
          source.pathExtension.lowercased() != "mp4",
          let masked = HLSMasterResourceLoader.maskedURL(for: source) else {
      return AVURLAsset(url: source)
    }
    let subtitles = wantsSubtitles ? makeExternalSubtitleInjection() : nil
    guard relabel != .none || subtitles != nil || chapters != nil else {
      return AVURLAsset(url: source)
    }
    let loader = HLSMasterResourceLoader(remote: source, tracks: playItem.audioTracks,
                                         relabel: relabel,
                                         subtitles: subtitles,
                                         chapters: chapters)
    masterLoader = loader
#if os(iOS) || os(visionOS)
    watchForAirPlay()
#endif
    let asset = AVURLAsset(url: masked)
    asset.resourceLoader.setDelegate(loader, queue: Self.loaderQueue)
    return asset
  }

  /// AirPlay video is the route: the receiver fetches the stream itself and can't reach a
  /// custom-scheme master — Apple: «Video AirPlay is not supported when using a custom
  /// resource loader» (developer.apple.com/forums/thread/28101). So the player opens the
  /// CDN's URL as it is then, CDN track names and all. The Mac has no route to read here
  /// (no `AVAudioSession`); its AirPlay stays as it was with the loader.
  private var airPlayNeedsPlainMaster: Bool {
#if os(iOS) || os(visionOS)
    AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
#else
    false
#endif
  }

#if os(iOS) || os(visionOS)
  private func watchForAirPlay() {
    guard airPlayRouteObserver == nil else { return }
    airPlayRouteObserver = NotificationCenter.default.addObserver(
      forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.reopenPlainForAirPlay() }
    }
  }

  /// AirPlay picked mid-play: the same spot again on the plain URL (`airPlayNeedsPlainMaster`).
  private func reopenPlainForAirPlay() {
    guard masterLoader != nil || joinsSubtitles, !bypassesMasterRewrite, airPlayNeedsPlainMaster,
          player.currentItem != nil else { return }
    let position = player.currentTime().seconds
    if position.isFinite, position > 0 { recoveryResumeTime = position }
    Logger.app.info("tracks · AirPlay route: reopening on the plain master")
    bypassesMasterRewrite = true
    reload()
  }
#endif

#if !os(tvOS)
  /// A concert's timecoded setlist as the stream's own chapters on iPhone, iPad and the Mac
  /// (`HLSChapters`): the songs of the video playing, each with kino.pub's frame a few
  /// seconds in, past a cut or a fade-in at the song's very start — the same songs and
  /// frames tvOS hands to `navigationMarkerGroups` (`applySetlistChapters`).
  private func setlistStreamChapters() -> HLSChapters? {
    // `titleContext`'s lookup, which is fenced away from the Mac.
    guard watchMode == .media,
          let title = (playItem as? MediaItem)
            ?? AppContext.shared.localProgressStore.snapshot(for: playItem.metadata.id) else { return nil }
    let number = playItem.metadata.video ?? 1
    let songs = SetlistTrack.chapters(of: title, video: number)
    guard !songs.isEmpty else { return nil }
    let thumbnail = title.videos?.first(where: { $0.number == number })?.thumbnail
      ?? title.videos?.first?.thumbnail
    var chapters: [HLSChapters.Chapter] = []
    for index in songs.indices {
      guard let start = songs[index].startTime else { continue }
      var at: TimeInterval = start + 5
      if index + 1 < songs.count, let next = songs[index + 1].startTime {
        at = min(at, (start + next) / 2)
      }
      var image: URL?
      if let thumbnail {
        image = KinoPubFrame.url(thumbnail: thumbnail, at: at, width: HLSChapters.imageWidth)
      }
      chapters.append(HLSChapters.Chapter(title: songs[index].title, start: start, image: image))
    }
    let result = HLSChapters(chapters: chapters)
    if let result {
      Logger.app.info("Setlist chapters: \(result.chapters.count) in the master of item \(self.playItem.id) video \(number)")
    }
    return result
  }
#endif

  /// A YouTube master goes through the loader for its codec filter (H.264 up to 1080p,
  /// audio renditions kept — `YouTubeHLSMaster`), with the User-Agent of the client it was
  /// issued to on every request. After a failure through the loader, the plain URL.
  private func externalVideoAsset(_ video: ExternalVideo, source: URL) -> AVURLAsset {
    var options: [String: Any] = [:]
    if let userAgent = video.userAgent { options[AVURLAssetHTTPUserAgentKey] = userAgent }
    // VK Видео's files want its Referer on every request. The key is not public API, but
    // AVFoundation has honoured it since iOS 8 and there is no other way to set headers.
    if !video.httpHeaders.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = video.httpHeaders }
    // Lampac can hand out a media playlist directly. Leave its relative segments
    // and redirects to AVPlayer, outside the YouTube codec filter; VK and Rutube too.
    // A film or an episode goes through the loader only to get other sources' subtitles.
    if video.isHLS, video.isTitle, !bypassesMasterRewrite, !airPlayNeedsPlainMaster,
       source.path.lowercased().contains(".m3u8"),
       let subtitles = makeExternalSubtitleInjection(
        own: video.subtitleFiles,
        ownName: video.sourceKey.hasPrefix("soap4me") ? "soap4.me" : video.name ?? ""),
       let masked = HLSMasterResourceLoader.maskedURL(for: source) {
      let loader = HLSMasterResourceLoader(remote: source, tracks: [], userAgent: video.userAgent,
                                           subtitles: subtitles, httpHeaders: video.httpHeaders)
      masterLoader = loader
#if os(iOS) || os(visionOS)
      watchForAirPlay()
#endif
      let asset = AVURLAsset(url: masked, options: options)
      asset.resourceLoader.setDelegate(loader, queue: Self.loaderQueue)
      return asset
    }
    guard video.isHLS, !video.isTitle, !video.sourceKey.hasPrefix("lampac-"), !video.sourceKey.hasPrefix("online-"),
          !bypassesMasterRewrite,
          let masked = HLSMasterResourceLoader.maskedURL(for: source) else {
      return AVURLAsset(url: source, options: options)
    }
    let loader = HLSMasterResourceLoader(remote: source, tracks: [], userAgent: video.userAgent) { text, base in
      YouTubeHLSMaster.playable(text, baseURL: base)
    }
    masterLoader = loader
    let asset = AVURLAsset(url: masked, options: options)
    asset.resourceLoader.setDelegate(loader, queue: Self.loaderQueue)
    return asset
  }

  /// Siri Suggestions learn «Продолжить …» from here, the one place every film or episode
  /// passes once its picture moves — a card, the title page, «Загружено», another source,
  /// the next episode in the same window. Once per film or episode: a reload or a fresh
  /// link for the same one says nothing new.
  private func donatePlayIfNew() {
    guard playsTitle else { return }
    let mark = playItem.metadata
    let key = "\(mark.id)/\(mark.season ?? -1)/\(mark.video ?? -1)/\(playItem.id)"
    guard key != lastDonatedPlay else { return }
    lastDonatedPlay = key
    let title = (playItem as? MediaItem) ?? (playItem as? ExternalVideo)?.title
      ?? AppContext.shared.localProgressStore.snapshot(for: mark.id)
    TitleIntentDonation.donatePlay(of: playItem, title: title)
  }

  /// Tells the viewer's other devices that Kinopub plays here, so their downloads wait
  /// (`PlayingDevices`). Another source or a file on disk takes nothing from Kinopub.
  private func announceKinopubPlayback() {
    guard watchMode == .media, !(playItem is ExternalVideo), !(fileURL?.isFileURL ?? false) else {
      PlayingDevices.shared.end()
      return
    }
    PlayingDevices.shared.begin { [weak self] in
      guard let self else { return false }
      return self.player.currentItem != nil && self.player.timeControlStatus != .paused
    }
  }

  /// Keeps `playbackState` honest: ready when the item is, failed — with the reason —
  /// when it dies, either before the first frame or mid-stream.
  private func observePlaybackState(of item: AVPlayerItem) {
    playbackState = .preparing
    awaitsFirstFrameForSubtitles = false
    stubCheckedItem = nil
    durationObservation?.invalidate()
    durationObservation = item.observe(\.duration, options: [.new]) { @Sendable [weak self] item, _ in
      DispatchQueue.main.async {
        guard let self, item === self.player.currentItem else { return }
        _ = self.rejectStubClipIfNeeded(of: item)
      }
    }
    // The moment the picture moves, once per item: what the viewer waited, all in.
    firstPlayObservation = player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] player, _ in
      let status = player.timeControlStatus
      DispatchQueue.main.async {
        guard let self, self.player.currentItem === item else { return }
        switch status {
        case .playing:
          self.youtubeStallTask?.cancel()
          self.youtubeStallTask = nil
          guard self.firstPlayObservation != nil else { return }
          if self.rejectStubClipIfNeeded(of: item) { return }
          if let video = self.lampacVideo {
            LampacPlaybackHistory.shared.record(.played, key: video.sourceKey)
          }
          self.firstPlayObservation = nil
          self.sawFirstFrame = true
          if self.awaitsFirstFrameForSubtitles {
            self.redecideSubtitlesAfterAudio(on: item)
          }
          self.hasPlayed = true
          self.recovery.notePlaying()
          self.firstFrameWatchdog?.cancel()
          self.firstFrameWatchdog = nil
          self.watchForStall(of: item)
          StreamHostHealth.noteSuccess(self.fileURL)
          self.recordPlayedSource()
          self.donatePlayIfNew()
          self.startSessionReports()
          Logger.app.notice("play timing: item \(self.playItem.id) playing after \(self.prepareElapsed, privacy: .public)s at \(Int(self.player.currentTime().seconds))s total=\(self.waitElapsed, privacy: .public)s")
          self.waitStartedAt = nil
        case .waitingToPlayAtSpecifiedRate:
          self.watchYouTubeStall(of: item)
        default:
          self.youtubeStallTask?.cancel()
          self.youtubeStallTask = nil
        }
      }
    }
    statusObservation = item.observe(\.status, options: [.new, .initial]) { @Sendable [weak self] item, _ in
      DispatchQueue.main.async {
        // A change queued by an item that has since been torn down (a reload already
        // replaced it) says nothing about what is playing now.
        guard let self, item === self.player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
          self.prepareWatchdog?.cancel()
          Logger.app.notice("play timing: item \(self.playItem.id) ready after \(self.prepareElapsed, privacy: .public)s link=\(self.sourceIndex + 1) host=\(self.logHost(self.fileURL) ?? "-", privacy: .public) kind=\(self.fileURL?.pathExtension ?? "-", privacy: .public) resume=\(Int(self.pendingResumeTime ?? 0)) held=\(self.holdsAtReady)")
          // A Flex-style stub is a playable 10 s clip of a two-hour film: treat it as a
          // failed start *before* seeking (a seek to 30:00 on a 10 s clip lands at the
          // end and looks watched) and before recording the source as the one that played.
          if self.rejectStubClipIfNeeded(of: item) { return }
          self.externalOption = nil
          self.serverFailure = nil
          self.sourceStatus = nil
          self.playbackState = .ready
          // The resume seek is issued before the play call so the stream opens at the
          // remembered position — AVFoundation applies a queued seek before the first
          // frame it renders.
          self.applyPendingSeekIfPossible()
          // Prepared behind a card's spinner (`PlaybackLauncher`): it starts when the
          // player screen takes it (`releaseHold`), not while nothing shows it.
          // First-frame is a separate watchdog: ready is not a picture.
          if !self.holdsAtReady {
            self.player.play()
            self.armFirstFrameWatchdog()
          }
          // Runtime known now: the skip-times sources fit their times to it.
          self.loadSkipSegments(on: item)
#if os(tvOS)
          // The second thing the custom tabs wait for (`rebuildContentTabs`).
          // Re-stamp Info's buttons too: a stamp that raced `attach` left the strip
          // without *Go to Show* until the next rebuild (early-Down UITest, CI 2026-11-24).
          self.rebuildInfoViewActions()
          self.rebuildContentTabs()
#endif
          // Nothing is said to the server until there is something to play. The view
          // used to ask on appear — before the player had an item, on a title the
          // viewer had not started.
          Task { await self.fetchWatchMark() }
        case .failed:
          self.prepareWatchdog?.cancel()
          let error = item.error
          let message = Self.failureMessage(for: item)
          self.handleStreamFailure(error: error, message: message)
        default:
          break
        }
      }
    }
    playbackFailureObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
    ) { [weak self] note in
      let failed = note.object as? AVPlayerItem
      let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
      let message = error?.localizedDescription ?? "Couldn't Load".localized
      MainActor.assumeIsolated {
        // Same rule as the status change above: a torn-down item's failure is not news.
        guard let self, failed === self.player.currentItem else { return }
        self.handleStreamFailure(error: error, message: message)
      }
    }
  }

  /// What the viewer's own server failed with, for the alert at the end of the line.
  @MainActor
  private func noteServerFailure(error: NSError?) {
    serverFailure = externalTitle.flatMap { video in
      guard video.session != nil else { return nil }
      let event = player.currentItem?.errorLog()?.events.last
      return ServerPlayFailure(source: video.name ?? "", reason: .stream(error: error, event: event), file: video.originalFile)
    }
  }

  /// Every way a stream dies ends here: a silent reload of a stream that was already
  /// playing, a retry without the master rewrite, and only then the alert. The cause goes
  /// to the log by domain and code — the alert's text alone never named it.
  @MainActor
  private func handleStreamFailure(error: Error?, message: String) {
    let ns = error as NSError?
    let event = player.currentItem?.errorLog()?.events.last
    let cause = "\(ns?.domain ?? "-")/\(ns?.code ?? 0)"
    let logged = "\(event?.errorDomain ?? "-")/\(event?.errorStatusCode ?? 0)"
    let host = event?.uri.flatMap { logHost(URL(string: $0)) } ?? "-"
    let comment = event?.errorComment ?? ""
    // The rows are being read again before a reload already decided on: a second report
    // of the same failure must not walk links, drop our names or raise the alert meanwhile.
    if let rereading = rereadingRowsGeneration, rereading == selectionGeneration { return }
    let state = String(describing: playbackState)
    Logger.app.error(
      "stream failed item=\(self.playItem.id) state=\(state, privacy: .public) error=\(cause, privacy: .public) log=\(logged, privacy: .public) host=\(host, privacy: .public) \(comment, privacy: .public)"
    )
    noteServerFailure(error: ns)
    if playbackState == .ready, recovery.noteFailureWhilePlaying() {
      didRefreshLinks = false
      didTryOtherServer = false
    }
    if handleLampacStartup(error: ns, status: event?.errorStatusCode, message: message) { return }
    if reResolveYouTubeOnce(message: message) { return }
    // The CDN refused the link («У Вас нет разрешения…»): kino.pub signs every link for
    // the IP that asked for it (`id=…;<IPv4 as a number>;<device>;…`, valid a day), so a
    // phone that moved between Wi-Fi and cellular, or a VPN switched on, holds links the
    // CDN now answers 403. Fresh links, once, from where it stood (Sasha, 2026-12-10).
    if Self.isAccessDenied(ns, event: event) {
      if refreshLinksOnce(reason: "refused \(logged) \(cause)", refused: true) { return }
      // Links signed a moment ago are refused too: the account is, not the link. The other
      // links of the set get the same answer, so only the other server is still worth
      // asking, and then the viewer is told (Sasha's iPad, 2026-12-23: ten reloads a press
      // while his Mac was downloading).
      if didRefreshLinks {
        if tryOtherServerOnce(reason: "fresh links refused \(cause)", refused: true) { return }
        fail("Playback_Refused".localized)
        return
      }
    }
    // A stream that played for a while did not die of the rewrite: reload it as it was
    // first, and keep the dub names. The rewrite fallback is for what never got going.
    if recoverAfterMidStreamFailure() { return }
    // A link that could not be reached is the host's doing, not the rewrite's: the next
    // link straight away, rather than the same unreachable master once more without it.
    let unreachable = masterLoader?.lastFailure != nil
      || Self.isNetworkFailure(ns)
      || event?.errorDomain == NSURLErrorDomain
    if unreachable, tryNextSource(reason: cause) { return }
    if fallBackWithoutMasterRewrite(reason: ns?.localizedDescription ?? "item failed") { return }
    if tryNextSource(reason: cause) { return }
    if recovery.isStartSpent() {
      fail(message)
      return
    }
    // Every link is spent: ask for the whole set again rather than give up on a bad
    // minute of one CDN host (Sasha, 2026-12-10: «перезапросить ссылку надо полностью
    // тогда а не дропаться»).
    if refreshLinksOnce(reason: "all links failed \(cause)") { return }
    if tryOtherServerOnce(reason: "fresh links failed \(cause)") { return }
    fail(message)
  }

  /// The end of the line for this attempt. A download that would not open says so in our
  /// words — AVFoundation's («У Вас нет разрешения на доступ к запрошенному ресурсу»)
  /// names nothing the viewer can act on — and remembers which copy it was, for the
  /// alert's «Смотреть онлайн» and «Удалить загрузку».
  @MainActor
  private func fail(_ message: String) {
    // A copy on disk that would not open is not a stalled host: offer Watch Online, do
    // not silently start Filmix.
    if fileURL?.isFileURL != true, tryNextAlternative(reason: message) { return }
    sourceStatus = nil
    if let source = fileURL, source.isFileURL {
      Logger.app.error("download failed to play item=\(self.playItem.id): \(message, privacy: .public)")
      failedDownloadURL = source
      playbackState = .failed("This download can't be played. You can watch online or delete the download.".localized)
    } else {
      failedDownloadURL = nil
      if let failure = serverFailure {
        if let player = failure.players.first, let file = failure.file {
          externalOption = (player, file.url, failure.source)
        }
        playbackState = .failed(failure.message)
      } else {
        playbackState = .failed(message)
      }
    }
  }

  /// The failure alert's «Смотреть онлайн»: the same item from the stream links, past the
  /// copy on disk. An episode that came without links asks for them first
  /// (`resolveStreamLinksIfNeeded`), the way a stream with no download does. Opened from
  /// the Downloads page the item is the download's own record, whose links were signed
  /// when it was downloaded and have long expired: the title is fetched afresh and its
  /// episode or version played instead.
  @MainActor
  func playOnlineAfterDownloadFailure() {
    skipsDownloads = true
    failedDownloadURL = nil
    guard let meta = playItem as? DownloadMeta else {
      retryAfterFailure()
      return
    }
    playbackState = .preparing
    Task { @MainActor [weak self] in
      guard let self else { return }
      let fresh = await Self.onlinePlayable(for: meta, using: self.contentService)
      // Retargeted while the title was on its way: not ours to replace any more.
      guard (self.playItem as? DownloadMeta) == meta else { return }
      if let fresh {
        self.playItem = fresh
        self.configureSubtitles()
      }
      self.retryAfterFailure()
    }
  }

  /// The download's episode, or the film's version, from a fresh details call with links.
  @MainActor
  private static func onlinePlayable(for meta: DownloadMeta,
                                     using service: VideoContentService) async -> (any PlayableItem)? {
    do {
      SharedContentRequests.shared.forget(meta.id)
      var item = try await service.fetchDetails(for: "\(meta.id)", excludeLinks: false).item
      item.stampSeasons()
      if let seasonNumber = meta.metadata.season, let number = meta.metadata.video {
        guard let season = item.seasons?.first(where: { $0.number == seasonNumber }),
              let episode = season.episodes.first(where: { $0.number == number }) else { return nil }
        return episode.stamped(season: season.number, mediaId: item.id, seriesTitle: item.localizedTitle)
      }
      if let number = meta.metadata.video,
         let variant = item.playbackVariants.first(where: { $0.number == number }) {
        return variant
      }
      return item
    } catch {
      Logger.app.error("Watch Online: details for \(meta.id) failed: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// The failure alert's «Удалить загрузку»: the copy that would not open goes, the way the
  /// Downloads page deletes it (files, library entry, Automatic Downloads' record).
  @MainActor
  func deleteFailedDownload() {
    guard let url = failedDownloadURL?.standardizedFileURL else { return }
    failedDownloadURL = nil
    let center = AppContext.shared.downloadsCenter
    center.reloadDownloaded()
    guard let title = center.downloaded.first(where: { $0.localURL.standardizedFileURL == url }) else {
      Logger.app.error("download to delete not found: \(url.lastPathComponent, privacy: .public)")
      return
    }
    center.delete(title)
  }

  private var lampacVideo: ExternalVideo? {
    guard let video = playItem as? ExternalVideo, video.sourceKey.hasPrefix("lampac-") else { return nil }
    return video
  }

  static func incompatibleStream(_ error: NSError?) -> Bool {
    guard let error, error.domain == AVFoundationErrorDomain else { return false }
    return [AVError.Code.incompatibleAsset, .fileFormatNotRecognized, .decoderNotFound]
      .contains { $0.rawValue == error.code }
  }

  /// Remember only actual startup outcomes. The same server proxies unrelated
  /// sources, so neither a timeout nor an unsupported codec condemns its host.
  private func handleLampacStartup(error: NSError?, status: Int?, message: String) -> Bool {
    guard playbackState == .preparing, let video = lampacVideo else { return false }
    guard resolvingFallback == nil else { return true }
    // The subtitles we added must not cost the source: once more as Lampac gave it.
    if fallBackWithoutMasterRewrite(reason: message) { return true }
    let incompatible = video.streamURL.pathExtension.lowercased() == "mpd" || Self.incompatibleStream(error)
    LampacPlaybackHistory.shared.record(incompatible ? .incompatible : .failed, key: video.sourceKey)
    let name = video.name ?? "Lampac"
    let reason: String
    if incompatible {
      reason = String(format: String(localized: "Lampac_Unsupported"), name)
    } else if let status, (400...599).contains(status) {
      reason = String(format: String(localized: "Lampac_HTTP"), name, String(status))
    } else if error == nil || error?.domain == NSURLErrorDomain {
      reason = name + " — " + message
    } else {
      let code = status.flatMap { $0 == 0 ? nil : $0 } ?? error?.code ?? 0
      reason = String(format: String(localized: "Lampac_PlayerError"), name, String(code))
    }
    // The user must choose the handoff. A private proxy URL can carry a uid.
    if incompatible, ["http", "https"].contains(video.streamURL.scheme?.lowercased() ?? ""),
       let player = ExternalPlayer.playingAnyStream.first {
      externalOption = (player, video.streamURL, name)
    }
    guard let fallback = video.fallback else {
      finishLampacFailure(reason)
      return true
    }
    prepareWatchdog?.cancel()
    player.replaceCurrentItem(with: nil)
    resolvingFallback = Task { @MainActor [weak self] in
      let next = await fallback.resolve { [weak self] candidate in
        guard !Task.isCancelled else { return }
        self?.sourceStatus = String(format: String(localized: "Lampac_Switching"), reason, candidate)
      }
      guard !Task.isCancelled, let self else { return }
      self.resolvingFallback = nil
      guard let next else {
        self.finishLampacFailure(reason)
        return
      }
      // Another source for the same film or episode: still the title, with its place.
      self.playItem = next.with(content: video.content, kinoPubMark: video.kinoPubMark, title: video.title,
                                episodeLine: video.episodeLine)
      self.sourceChain = nil
      self.bypassesMasterRewrite = false
      self.reload()
    }
    return true
  }

  private func finishLampacFailure(_ reason: String) {
    // Kept as a failure with its stream, so a list that waits on its row can offer the other
    // players too: the words alone left «Выберите версию» with no button.
    if let option = externalOption {
      serverFailure = ServerPlayFailure(source: option.source, reason: .sourceStream(reason),
                                        file: .init(url: option.url, format: ""))
    }
    fail(reason)
  }

  /// A YouTube master is signed for the address that resolved it and for a few hours: after
  /// a network change (VPN, hotel Wi-Fi) or from a stale cache entry it fails with 403s,
  /// and reloading the same URL fails again. AVPlayer often stays in
  /// `.waitingToPlayAtSpecifiedRate` instead of `.failed` (Unwatched `bd3d39a6` /
  /// `c2ffe396`), so `watchYouTubeStall` also lands here. Once per video: forget the
  /// cached stream, resolve afresh and play that (scout finding #82).
  @MainActor
  private func reResolveYouTubeOnce(message: String) -> Bool {
    guard !didReResolveYouTube, isYouTubeTrailerStream else { return false }
    guard let video = playItem as? ExternalVideo else { return false }
    didReResolveYouTube = true
    youtubeStallTask?.cancel()
    youtubeStallTask = nil
    prepareWatchdog?.cancel()
    firstFrameWatchdog?.cancel()
    firstFrameWatchdog = nil
    let key = video.sourceKey
    let position = player.currentTime().seconds
    if position.isFinite, position > 1 { recoveryResumeTime = position }
    Logger.app.info("YouTube \(key, privacy: .public): stream failed in the player, resolving again")
    playbackState = .preparing
    Task { @MainActor [weak self] in
      await YouTubeStreamResolver.shared.invalidate(key)
      let stream = try? await YouTubeStreamResolver.shared.stream(for: key)
      guard let self, (self.playItem as? ExternalVideo)?.sourceKey == key else { return }
      guard let stream, stream.masterURL != video.streamURL else {
        self.playbackState = .failed(message)
        return
      }
      self.playItem = ExternalVideo(titleID: video.titleID, titleName: video.titleName, name: video.name,
                                    streamURL: stream.masterURL, userAgent: stream.userAgent,
                                    sourceKey: key, isHLS: stream.isHLS,
                                    resumeAt: video.resumeAt, pageURL: video.pageURL)
      self.bypassesMasterRewrite = false
      self.reload()
    }
    return true
  }

  /// A kino.pub trailer this is not: YouTube HLS or a muxed googlevideo file, no soap4.me
  /// progress key.
  private var isYouTubeTrailerStream: Bool {
    guard let video = playItem as? ExternalVideo, video.progressKey == nil else { return false }
    return video.streamURL.host?.hasSuffix("googlevideo.com") == true
  }

  /// AVPlayer does not fail the item when googlevideo answers 403/410 — it waits. After
  /// `stallGrace` still waiting, a new 403/410 in the error log (or a URL that expires
  /// in under two minutes) is a refused stream: resolve again.
  private static let youtubeStallGrace: TimeInterval = 8

  @MainActor
  private func watchYouTubeStall(of item: AVPlayerItem) {
    guard youtubeStallTask == nil, isYouTubeTrailerStream else { return }
    let seenEvents = item.errorLog()?.events.count ?? 0
    youtubeStallTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(Self.youtubeStallGrace))
        guard let self, !Task.isCancelled else { return }
        guard self.player.currentItem === item,
              self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
          self.youtubeStallTask = nil
          return
        }
        if self.refetchYouTubeIfRefused(item, ignoringFirst: seenEvents) { return }
      }
    }
  }

  @MainActor
  private func refetchYouTubeIfRefused(_ item: AVPlayerItem, ignoringFirst seenEvents: Int) -> Bool {
    guard isYouTubeTrailerStream, let video = playItem as? ExternalVideo else { return false }
    if YouTubeStream.needsRefresh(video.streamURL) {
      Logger.app.info("YouTube \(video.sourceKey, privacy: .public): stream URL expired while waiting, resolving again")
      return reResolveYouTubeOnce(message: Self.failureMessage(for: item))
    }
    let refused = item.errorLog()?.events.dropFirst(seenEvents)
      .contains(where: { [403, 410].contains($0.errorStatusCode) }) ?? false
    guard refused else { return false }
    Logger.app.info("YouTube \(video.sourceKey, privacy: .public): stream refused while waiting, resolving again")
    return reResolveYouTubeOnce(message: Self.failureMessage(for: item))
  }

  /// Starts the watchdog for the link about to load. With a backup behind it an HLS link
  /// gets `PlaybackStartup.backupReady` and the MP4 `progressiveReady`; the last link the
  /// full `lastLinkReady`. AVFoundation reports a
  /// hung master or variant fetch as nothing at all, so without it a blocked host is an
  /// endless spinner.
  @MainActor
  private func armPrepareWatchdog(hasBackup: Bool, progressive: Bool = false) {
    prepareWatchdog?.cancel()
    // On the fresh set of links every link gets the full time: the quick hand-over already
    // ran the whole chain dry once, so a slow link now is better than another round of it.
    let lastChance = !hasBackup || didRefreshLinks
    let timeout = PlaybackStartup.readyTimeout(hasBackup: hasBackup, progressive: progressive,
                                               lastChance: lastChance)
    prepareWatchdog = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      // Time spent away from the app is not the link's fault: in the background (or behind
      // a system sheet) the audio session cannot go active and AVFoundation stops loading,
      // so every link "timed out" and the chain ran dry while the viewer was elsewhere
      // (Sasha's log, 2026-12-05: three links in a row, `Session activation failed`). The
      // link gets its full time again once the app is back in front.
      while !Task.isCancelled, !Self.appIsActive {
        await Self.waitUntilAppIsActive()
        self?.recovery.restartClock()
        try? await Task.sleep(for: .seconds(timeout))
      }
      guard !Task.isCancelled, let self, self.playbackState == .preparing else { return }
      // A link that answered is slow, not blocked: its master and playlists came back
      // (the item knows its duration), so the next link would only start the wait over —
      // and the next one is the MP4, which opens slower still. From Dubai a working hls4
      // is ready in ~6 s with every CDN host a fresh TLS handshake to Amsterdam, and the
      // resume seek adds a segment more; past 8 s it used to be dropped for the MP4, and
      // the host was demoted for 15 min, so every episode after it opened on the MP4 too
      // (Sasha, 2026-12-10: «по 20 сек жду»). It gets the full time instead.
      if timeout < PlaybackStartup.lastLinkReady, self.currentItemAnswered {
        Logger.app.notice("Prepare watchdog: item \(self.playItem.id) slow but answering after \(Int(timeout))s; waiting on")
        try? await Task.sleep(for: .seconds(PlaybackStartup.lastLinkReady - timeout))
        guard !Task.isCancelled, self.playbackState == .preparing else { return }
      }
      let waitedOn = await self.waitWhileOwnServerSends { self.playbackState != .preparing }
      guard !Task.isCancelled, self.playbackState == .preparing else { return }
      Logger.app.error("Prepare watchdog fired: item \(self.playItem.id) not ready in \(Int(timeout))s")
      self.noteServerFailure(error: nil)
      if self.handleLampacStartup(error: nil, status: nil, message: "The stream took too long to respond".localized) { return }
      if waitedOn || self.recovery.isStartSpent() {
        self.fail("The stream took too long to respond".localized)
        return
      }
      if self.tryNextSource(reason: "not ready in \(Int(timeout))s") { return }
      if self.fallBackWithoutMasterRewrite(reason: "prepare timed out") { return }
      if self.refreshLinksOnce(reason: "all links timed out") { return }
      if self.tryOtherServerOnce(reason: "fresh links timed out") { return }
      self.fail("The stream took too long to respond".localized)
    }
  }

  /// The viewer's own server is one link: while pieces of the stream keep coming a slow start
  /// is waited out (`PlaybackStartup.ownServerExtra`). Cut at 25 s and begun again, Sasha's
  /// Jellyfin failed with the third piece on its way (2026-12-25). A server that has sent
  /// nothing gets no more time.
  ///
  /// On a network slower than the stream AVPlayer never calls the item ready, not with 12 s
  /// loaded and the picture up, and `play()` waits just as long (measured on a 300 KB/s
  /// server, macOS 27). `playImmediately` with the first piece in makes it ready and plays.
  /// Says whether it waited.
  @MainActor @discardableResult
  private func waitWhileOwnServerSends(until isDone: () -> Bool) async -> Bool {
    guard externalTitle?.session != nil, let item = player.currentItem else { return false }
    let started = Date()
    var arrived = Self.arrivedBytes(of: item)
    guard arrived > 0 else { return false }
    var arrivedAt = started
    Logger.app.notice("own server slow but sending (\(arrived / 1024) KB): item \(self.playItem.id), waiting on")
    while !isDone(), Date().timeIntervalSince(started) < PlaybackStartup.ownServerExtra,
          Date().timeIntervalSince(arrivedAt) < PlaybackStartup.ownServerProgress {
      // Ready and still waiting: the resume seek threw the first piece away. Paused is the viewer's.
      let waits = item.status == .unknown || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
      if waits, !holdsAtReady, player.timeControlStatus != .playing, Self.hasLoadedStart(of: item) {
        Logger.app.notice("own server slow: starting item \(self.playItem.id) on what has loaded")
        player.playImmediately(atRate: 1)
      }
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled, player.currentItem === item, item.status != .failed else { break }
      let now = Self.arrivedBytes(of: item)
      if now > arrived { (arrived, arrivedAt) = (now, Date()) }
    }
    return true
  }

  /// A second or more of the stream lies loaded where it is to start.
  private static func hasLoadedStart(of item: AVPlayerItem) -> Bool {
    let here = item.currentTime().seconds
    return item.loadedTimeRanges.contains {
      let range = $0.timeRangeValue
      return range.start.seconds <= here + 0.5 && range.end.seconds >= here + 1
    }
  }

  private static func arrivedBytes(of item: AVPlayerItem) -> Int64 {
    item.accessLog()?.events.reduce(0) { $0 + max($1.numberOfBytesTransferred, 0) } ?? 0
  }

  /// After `play()`, wait for the picture. Ready-to-play is cancelled separately; this
  /// is the silent-host case (TCP up, no frame). Not armed while `holdsAtReady`.
  @MainActor
  private func armFirstFrameWatchdog() {
    firstFrameWatchdog?.cancel()
    // YouTube trailers have their own stall recovery (`watchYouTubeStall`); a 10s
    // first-frame cut would fail them while googlevideo is still waiting.
    guard !sawFirstFrame, !holdsAtReady, watchMode != .live, !isYouTubeTrailerStream else { return }
    let timeout = PlaybackStartup.firstFrame
    firstFrameWatchdog = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      while !Task.isCancelled, !Self.appIsActive {
        await Self.waitUntilAppIsActive()
        self?.recovery.restartClock()
        try? await Task.sleep(for: .seconds(timeout))
      }
      guard !Task.isCancelled, let self, !self.sawFirstFrame else { return }
      await self.waitWhileOwnServerSends { self.sawFirstFrame }
      guard !Task.isCancelled, !self.sawFirstFrame else { return }
      Logger.app.error("First-frame watchdog fired: item \(self.playItem.id) silent for \(Int(timeout))s")
      // Still "never started": the item may already be `.ready` with a black screen.
      self.playbackState = .preparing
      self.noteServerFailure(error: nil)
      if self.handleLampacStartup(error: nil, status: nil, message: "The stream took too long to respond".localized) { return }
      if !self.recovery.isStartSpent(),
         self.tryNextSource(reason: "no first frame in \(Int(timeout))s") { return }
      if self.tryNextAlternative(reason: "no first frame in \(Int(timeout))s") { return }
      self.fail("The stream took too long to respond".localized)
    }
  }

  /// A stream that played and now only waits. On Sasha's iPad (2026-12-23) the picture
  /// froze for two and a half minutes behind a spinner before AVPlayer failed the item,
  /// while the CDN was refusing every segment. A refusal logged since the wait began is
  /// acted on after `StreamStall.refusedGrace`; silence, only when nothing at all has arrived for
  /// `StreamStall.silentLimit`. Away from the app, on AirPlay or offline the wait is left alone.
  @MainActor
  private func watchForStall(of item: AVPlayerItem) {
    stallWatch?.cancel()
    guard playsTitle, !(fileURL?.isFileURL ?? false), !isYouTubeTrailerStream else { return }
    stallWatch = Task { @MainActor [weak self] in
      var stall = StreamStall()
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(StreamStall.checkInterval))
        guard let self, !Task.isCancelled, self.player.currentItem === item else { return }
        let waits = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
          && self.player.reasonForWaitingToPlay == .toMinimizeStalls
          && self.playbackState == .ready && Self.appIsActive
          && !self.playsOverAirPlay && !DownloadNetwork.isOffline
        let refusals = waits ? item.errorLog()?.events.filter {
          [403, 410, -12660].contains($0.errorStatusCode)
        }.count ?? 0 : 0
        let buffered = waits ? item.loadedTimeRanges.map { $0.timeRangeValue.end.seconds }.max() ?? 0 : 0
        guard stall.isStuck(waiting: waits, buffered: buffered, refusals: refusals) else { continue }
        Logger.app.error("stalled mid-play: item \(self.playItem.id) at \(Int(self.player.currentTime().seconds))s refusals=\(refusals)")
        self.handleStreamFailure(error: nil, message: "The stream took too long to respond".localized)
        return
      }
    }
  }

  /// visionOS has no external playback.
  private var playsOverAirPlay: Bool {
#if os(visionOS)
    false
#else
    player.isExternalPlaybackActive
#endif
  }

  /// The «Выберите версию» id of what is playing, so a stall can skip it and try another.
  private var currentAlternativeID: String {
    if let video = playItem as? ExternalVideo {
      return VersionSourceMemory.id(forSourceKey: video.sourceKey) ?? VersionSourceMemory.kinoPub
    }
    return VersionSourceMemory.kinoPub
  }

  /// Another source for a start that never showed a frame, or for a stub clip that is
  /// not the title. Mid-play of the real work does not come here.
  @MainActor
  private func tryNextAlternative(reason: String, isStubClip: Bool = false) -> Bool {
    guard PlaybackStartup.shouldFallbackToNextCandidate(
      isPreparing: playbackState == .preparing, sawFirstFrame: hasPlayed, isStubClip: isStubClip
    ), playsTitle, !staysOnPickedSource else { return false }
    triedAlternativeIDs.insert(currentAlternativeID)
    let candidates = failureAlternatives.filter { !$0.needsPick }
    guard let nextID = PlaybackStartup.nextCandidate(tried: triedAlternativeIDs, among: candidates.map(\.id)),
          let alternative = candidates.first(where: { $0.id == nextID }) else { return false }
    Logger.app.notice(
      "startup stall: \(reason, privacy: .public); trying \(alternative.id, privacy: .public) instead of \(self.currentAlternativeID, privacy: .public)"
    )
    // A stub's playhead is not the film's: keep the resume this start meant to open at.
    let keep = isStubClip ? (intendedResumeTime ?? recoveryResumeTime) : nil
    // Nobody picked it: the remembered source stays the title's.
    VersionSourceStore.shared.noteStandIn(alternative.id, for: (playItem as? ExternalVideo)?.titleID ?? playItem.metadata.id)
    playAlternative(alternative, at: keep)
    return true
  }

  /// A playable HTTP 200 whose duration is a tiny error clip (Flex and similar), not the
  /// movie or episode. Duration not yet numeric: wait. Trailers, live, and unknown or
  /// short expected runtimes are left alone.
  @MainActor
  private func rejectStubClipIfNeeded(of item: AVPlayerItem) -> Bool {
    let token = ObjectIdentifier(item)
    guard stubCheckedItem != token else { return false }
    // Duration can tick in while the playlists load; only the ready item's length counts.
    guard item.status == .readyToPlay else { return false }
    let duration = item.duration
    guard duration.isNumeric, !duration.isIndefinite else { return false }
    let loaded = duration.seconds
    guard loaded.isFinite, loaded > 0 else { return false }
    stubCheckedItem = token
    let isTrailer = watchMode == .trailer && externalTitle == nil
    let isLive = watchMode == .live
    let expected = PlaybackStartup.expectedRuntime(of: playItem)
    guard PlaybackStartup.isStubClip(
      loadedSeconds: loaded, expectedSeconds: expected, isTrailer: isTrailer, isLive: isLive
    ) else { return false }
    Logger.app.error(
      "stub clip: item \(self.playItem.id) loaded \(Int(loaded))s expected \(Int(expected ?? 0))s host=\(self.logHost(self.fileURL) ?? "-", privacy: .public)"
    )
    StreamHostHealth.noteFailure(fileURL)
    firstFrameWatchdog?.cancel()
    firstFrameWatchdog = nil
    firstPlayObservation?.invalidate()
    firstPlayObservation = nil
    sawFirstFrame = false
    hasPlayed = false
    playbackState = .preparing
    if let keep = intendedResumeTime ?? pendingResumeTime ?? preSeekedResumeTime, keep > 0 {
      recoveryResumeTime = keep
    }
    if fileURL?.isFileURL == true {
      fail("Couldn't Load".localized)
      return true
    }
    if tryNextSource(reason: "stub clip \(Int(loaded))s") { return true }
    if tryNextAlternative(reason: "stub clip \(Int(loaded))s", isStubClip: true) { return true }
    fail("Couldn't Load".localized)
    return true
  }

  /// Continue and the next episode open the copy that actually played, not only the picker.
  private func recordPlayedSource() {
    guard playsTitle else { return }
    let titleID = (playItem as? ExternalVideo)?.titleID ?? playItem.metadata.id
    guard titleID != 0 else { return }
    VersionSourceStore.shared.recordPlayed(currentAlternativeID, for: titleID)
  }

  /// The link being prepared has answered: its playlists (or the MP4's header) were read
  /// far enough for AVFoundation to know the length. A blocked host never gets here.
  @MainActor
  private var currentItemAnswered: Bool {
    guard let item = player.currentItem else { return false }
    let duration = item.duration
    return duration.isNumeric && duration.seconds > 0
  }

#if canImport(UIKit)
  @MainActor
  private static var appIsActive: Bool { UIApplication.shared.applicationState == .active }

  @MainActor
  private static func waitUntilAppIsActive() async {
    for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
      return
    }
  }
#else
  @MainActor
  private static var appIsActive: Bool { true }

  @MainActor
  private static func waitUntilAppIsActive() async {}
#endif

  /// A link that never got going hands over to the next one in `sourceChain` — another
  /// kind from another host (`deliveryChain`, scout finding #57). Only before the first
  /// frame: a stream that played and died is `recoverAfterMidStreamFailure`'s, on the link
  /// it was playing. The resume point is applied again by the new prepare, so the viewer
  /// lands where they would have on the first link. Returns whether a switch was started.
  @MainActor
  private func tryNextSource(reason: String) -> Bool {
    guard playbackState == .preparing,
          let sourceChain, sourceIndex + 1 < sourceChain.count else { return false }
    let failed = sourceChain[sourceIndex]
    StreamHostHealth.noteFailure(failed)
    sourceIndex += 1
    let next = sourceChain[sourceIndex]
    Logger.app.error(
      "stream link \(self.sourceIndex)/\(sourceChain.count) failed (\(reason, privacy: .public)) host=\(self.logHost(failed) ?? "-", privacy: .public); trying \(self.logHost(next) ?? "-", privacy: .public) kind=\(next.pathExtension, privacy: .public)"
    )
    reload()
    return true
  }

  /// Error, or the one under it, from the URL loading system: the host could not be
  /// reached or answered with a transport error, so another host may well work.
  private static func isNetworkFailure(_ error: NSError?) -> Bool {
    guard let error else { return false }
    if error.domain == NSURLErrorDomain { return true }
    let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
    return underlying?.domain == NSURLErrorDomain
  }

  /// A stream that already played and then died gets reloaded once at the same position,
  /// without the alert. The case it is for (Sasha, 2026-11-07): a film paused for hours
  /// while the app sat in the background fails on Play, and the alert's "Try Again" — the
  /// same reload — plays it on fine. A stream that fails while still preparing is not
  /// retried here: a fresh load that cannot open is a real failure, and the viewer is told.
  @MainActor
  private func recoverAfterMidStreamFailure() -> Bool {
    guard playbackState == .ready, recovery.takeSilentReload() else { return false }
    let position = player.currentTime().seconds
    Logger.app.info("stream failed mid-play; reloading at \(position.isFinite ? Int(position) : -1)s")
    if position.isFinite, position > 0 { recoveryResumeTime = position }
    // The usual cause is a long stay in the background, and the master fetched again may be
    // a re-upload of the audio: the rows are read again first, or its renditions get the old
    // upload's names (Dexter: Resurrection S2E8, 2026-12-21). One series read; any failure
    // reloads with the rows it has.
    guard let episode = playItem as? Episode, episode.mediaId != nil else {
      reload()
      return true
    }
    let generation = selectionGeneration
    playbackState = .preparing
    rereadingRowsGeneration = generation
    Task { @MainActor [weak self] in
      guard let self else { return }
      let fresh = await self.currentEpisodeRow(episode)
      self.endRowsReread(generation)
      guard generation == self.selectionGeneration else { return }
      if var fresh {
        fresh.files = episode.files
        self.playItem = fresh
        self.configureSubtitles()
      }
      self.reload()
    }
    return true
  }

  private static func failureMessage(for item: AVPlayerItem) -> String {
    if let error = item.error {
      return error.localizedDescription
    }
    if let comment = item.errorLog()?.events.last?.errorComment {
      return comment
    }
    return "Couldn't Load".localized
  }

  isolated deinit {
    cueLoadTasks.forEach { $0.cancel() }
    sessionReports?.cancel()
    liveGuideTask?.cancel()
    if let cueObserverToken {
      player.removeTimeObserver(cueObserverToken)
    }
    if let watchMeterToken {
      player.removeTimeObserver(watchMeterToken)
    }
    if let playbackFailureObserver {
      NotificationCenter.default.removeObserver(playbackFailureObserver)
    }
#if os(iOS) || os(visionOS)
    if let airPlayRouteObserver {
      NotificationCenter.default.removeObserver(airPlayRouteObserver)
    }
#endif
    if let endOfPlaybackObserver {
      NotificationCenter.default.removeObserver(endOfPlaybackObserver)
    }
    if let mediaSelectionObserver {
      NotificationCenter.default.removeObserver(mediaSelectionObserver)
    }
    if let leavingObserver {
      NotificationCenter.default.removeObserver(leavingObserver)
    }
    audioReadyObservation?.invalidate()
  }

  /// Swap what this manager is playing **without** blanking the player first.
  ///
  /// The macOS player window reuses one surface when the next concert part / episode
  /// starts (KP-35): `tearDownForReplacement`'s `replaceCurrentItem(with: nil)` was the
  /// black flash, and rebuilding `PlayerView` on every request made it worse. The new
  /// item replaces the old one in `preparePlayback` once its URL is ready.
  @MainActor
  func retarget(playItem: any PlayableItem,
                watchMode: WatchMode,
                trackProfile: TitleTrackProfile,
                plan: PlaybackPlan,
                resumeAt: TimeInterval? = nil) {
    finalizeCurrentPlayback(clearItem: false)
    // The guide followed the previous channel; the next item starts from nothing.
    liveGuideTask?.cancel()
    liveGuideTask = nil
    liveProgram = nil
    liveNextProgram = nil
    liveSchedule = []
    self.playItem = playItem
    self.watchMode = watchMode
    self.trackProfile = trackProfile
    self.plan = plan
    startsFromBeginning = false
    startsAt = resumeAt
    intendedResumeTime = (resumeAt ?? 0) > 0 ? resumeAt : nil
    reportedFinished = false
    bypassesMasterRewrite = false
    didReResolveYouTube = false
    skipsDownloads = false
    failedDownloadURL = nil
    didRefreshLinks = false
    didTryOtherServer = false
    sourceChain = nil
    sourceIndex = 0
    recovery = StreamRecoveryBudget()
    waitStartedAt = nil
    didWarmNextEpisode = false
    recoveryResumeTime = nil
    sawFirstFrame = false
    hasPlayed = false
    firstFrameWatchdog?.cancel()
    firstFrameWatchdog = nil
    didPreparePlayback = false
    didFetchWatchMark = false
    recordedAudioSignature = nil
    recordedSubtitleSignature = nil
    audioPicks = PickWatch<AudioTrackSignature>()
    subtitlePicks = PickWatch<SubtitleChoiceSignature>()
    configureSubtitles()
    objectWillChange.send()
    Task { await preparePlayback() }
    followLiveGuide()
  }

  /// Saves the watch mark and tears observers down. Pass `clearItem: true` when leaving
  /// the player for good; `false` when the next item will replace the current one in place.
  private func finalizeCurrentPlayback(clearItem: Bool, keepsLiveSession: Bool = false) {
    sourceStatus = nil
    if !keepsLiveSession {
      externalOption = nil
      serverFailure = nil
      endSessionReports()
    }
    resolvingFallback?.cancel()
    resolvingFallback = nil
    cardLookup?.cancel()
    cardLookup = nil
    // A Plex / Jellyfin channel holds a tuner on the viewer's server until it is closed.
    // A reload of the same stream still needs it (Plex's URL carries that transcode).
    if !keepsLiveSession, watchMode == .live, let channel = playItem as? TVChannel, TVSourceStore.isOwn(channel) {
      let id = channel.id
      let stream = channel.stream
      Task { @MainActor in TVSourceStore.shared.endSession(channelID: id, stream: stream) }
    }
    let stoppedAt = player.currentTime().seconds
    if stoppedAt.isFinite, stoppedAt > 0 {
      lastServerMarkPosition = 0
      lastExternalMarkPosition = 0
      saveWatchMark(time: stoppedAt)
    }
    countWatchedEpisode()
    // Leaving the stream ends the scrobble where the viewer stopped (a pause below 80 %).
    scrobble(.stop)
    noteViewerPicks()
    // Counted for the item that was playing, before `retarget` swaps it; the meter starts
    // the next stream from scratch so the jump between the two is not a seek.
    recordWatchStats()
    watchMeter.reset()
    WatchStatsStore.shared.flush()
    if let mediaSelectionObserver {
      NotificationCenter.default.removeObserver(mediaSelectionObserver)
      self.mediaSelectionObserver = nil
    }
    player.pause()
    if clearItem {
      player.replaceCurrentItem(with: nil)
      // Leaving the player: the guide has nobody to tell.
      liveGuideTask?.cancel()
      liveGuideTask = nil
    }
    isPictureInPictureActive = false
    youtubeStallTask?.cancel()
    youtubeStallTask = nil
    firstPlayObservation?.invalidate()
    firstPlayObservation = nil
    durationObservation?.invalidate()
    durationObservation = nil
    stubCheckedItem = nil
    statusObservation?.invalidate()
    statusObservation = nil
    seekObservation?.invalidate()
    seekObservation = nil
    masterLoader = nil
    joinsSubtitles = false
    cueLoadTasks.forEach { $0.cancel() }
    cueLoadTasks = []
#if os(iOS) || os(visionOS) || os(tvOS)
    metadataEnrichmentTask?.cancel()
    metadataEnrichmentTask = nil
#endif
    clearSkipSegments()
    if let cueObserverToken {
      player.removeTimeObserver(cueObserverToken)
      self.cueObserverToken = nil
    }
    if let playbackFailureObserver {
      NotificationCenter.default.removeObserver(playbackFailureObserver)
      self.playbackFailureObserver = nil
    }
    if let endOfPlaybackObserver {
      NotificationCenter.default.removeObserver(endOfPlaybackObserver)
      self.endOfPlaybackObserver = nil
    }
    audioReadyObservation?.invalidate()
    audioReadyObservation = nil
    legibleGroup = nil
    legibleOptions = []
    selectionGeneration &+= 1
    alternativeTask?.cancel()
    alternativeTask = nil
    prepareWatchdog?.cancel()
    prepareWatchdog = nil
    firstFrameWatchdog?.cancel()
    firstFrameWatchdog = nil
    stallWatch?.cancel()
    stallWatch = nil
#if os(tvOS)
    pendingNextEpisode = nil
#endif
#if os(iOS) || os(visionOS) || os(tvOS)
    if clearItem {
      PlaybackAudioSession.deactivate()
    }
#endif
    if clearItem { PlayingDevices.shared.end() }
    isPlaying = false
    playbackState = .preparing
  }

  /// Stops the current stream so a new `PlaybackSession` request can take over the
  /// single shared player without two AVPlayers competing — and so leaving the player
  /// screen actually ends the film instead of playing it on with nothing to look at.
  ///
  /// `replaceCurrentItem(with: nil)` is the part that matters: pausing alone leaves a
  /// loaded item, a live resource loader and an active audio session behind.
  func tearDownForReplacement(keepsLiveSession: Bool = false) {
    // The last tick can be ten seconds behind and the server's mark thirty, and this
    // stream is about to stop existing — so where the viewer actually left off is
    // written down first. Clearing the cadence is what lets that final mark reach the
    // server instead of being dropped as "too soon after the last one".
    let leavesExternalTitle = externalTitle != nil
    finalizeCurrentPlayback(clearItem: true, keepsLiveSession: keepsLiveSession)
    if leavesExternalTitle { ExternalPlaybackChanges.shared.note() }
  }

  /// A stream that failed *through our master rewrite* gets one more try without it,
  /// before the viewer sees an error: a custom-scheme asset has no loader of last resort,
  /// so whatever broke in the rewrite path would otherwise cost the whole title. Returns
  /// whether a retry was started. The reason goes to the log so the next occurrence names
  /// its own cause.
  @MainActor
  private func fallBackWithoutMasterRewrite(reason: String) -> Bool {
    guard masterLoader != nil || joinsSubtitles, !bypassesMasterRewrite else { return false }
    let cause = masterLoader?.lastFailure ?? reason
    Logger.app.error("tracks · master rewrite failed (\(cause, privacy: .public)); retrying on the plain URL")
    bypassesMasterRewrite = true
    reload()
    return true
  }

  /// The failure alert's other sources for what failed (`PlaybackAlternatives`): «Смотреть
  /// на Filmix», «Смотреть на Кинопабе»… A download, a channel or a trailer offers none.
  var failureAlternatives: [PlaybackAlternatives.Alternative] {
    // The film or an episode itself only: a trailer's failure offers no other films.
    guard failedDownloadURL == nil, playsTitle else { return [] }
    return PlaybackAlternatives.shared.alternatives(for: playItem)
  }

  /// Where the viewer is, told to the Plex or Jellyfin server whose stream this is, every
  /// ten seconds: it keeps the stream open, resumes there on the viewer's other apps and
  /// marks the title watched by its own rule.
  private var sessionReports: Task<Void, Never>?

  private func startSessionReports() {
    guard sessionReports == nil, let session = externalTitle?.session else { return }
    sessionReports = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard let place = self?.sessionPlace() else { return }
        await session.report(place.state, place.position, place.duration)
        try? await Task.sleep(for: .seconds(10))
      }
    }
  }

  private func sessionPlace() -> (state: ExternalVideo.Session.State, position: TimeInterval?, duration: TimeInterval?) {
    let position = player.currentTime().seconds
    let duration = player.currentItem?.duration.seconds ?? .nan
    return (player.timeControlStatus == .paused ? .paused : .playing,
            sawFirstFrame && position.isFinite ? position : nil,
            duration.isFinite && duration > 0 ? duration : nil)
  }

  /// The stream is being left: the server hears where, and lets go of it. Without a picture
  /// shown no place is named, so its own stays.
  private func endSessionReports() {
    let last = sessionReports
    last?.cancel()
    sessionReports = nil
    guard let session = externalTitle?.session else { return }
    let place = sessionPlace()
    Task {
      // A report still on its way would arrive after the stop.
      await last?.value
      await session.report(.stopped, place.position, place.duration)
    }
  }

  /// Another file, quality or voice of the server's, in place: the stream is opened again and
  /// goes on from where it stood. The old one plays on until the new one is there.
  @MainActor
  func pick(_ id: String, of kind: PlayerChoice.Kind) {
    guard let choice = playerChoices.first(where: { $0.kind == kind })?.choice, choice.current != id else { return }
    let generation = selectionGeneration
    alternativeTask?.cancel()
    alternativeTask = Task { @MainActor [weak self] in
      let video = await choice.open(id)
      guard let self, !Task.isCancelled, generation == self.selectionGeneration,
            let current = self.externalTitle else { return }
      guard let video else {
        Logger.app.info("player choice: the server did not open it")
        return
      }
      let position = self.player.currentTime().seconds
      self.retarget(playItem: video.with(content: current.content, kinoPubMark: current.kinoPubMark, title: current.title,
                                         episodeLine: current.episodeLine),
                    watchMode: self.watchMode, trackProfile: self.trackProfile, plan: self.plan,
                    resumeAt: position.isFinite && position > 0 ? position : nil)
    }
  }

  /// The failure alert's pick being resolved; the player's teardown cancels it.
  private var alternativeTask: Task<Void, Never>?

  /// Another source for the same film or episode, in this player. The failure alert
  /// calls this from a tap; a start that never showed a frame calls it itself; a
  /// mid-play pick from «Где смотреть» / the version list keeps `at` (or the current
  /// playhead) so the new stream opens in the same place.
  @MainActor
  func playAlternative(_ alternative: PlaybackAlternatives.Alternative, at position: TimeInterval? = nil) {
    let current = player.currentTime().seconds
    let captured: TimeInterval
    if let position, position.isFinite, position > 0 {
      captured = position
    } else if current.isFinite, current > 0 {
      captured = current
    } else {
      captured = intendedResumeTime ?? preSeekedResumeTime ?? pendingResumeTime ?? 0
    }
    let resume = PlaybackStartup.clampedPosition(captured, durationSeconds: nil)
    let failedItemID = playItem.id
    let generation = selectionGeneration
    triedAlternativeIDs.insert(currentAlternativeID)
    triedAlternativeIDs.insert(alternative.id)
    playbackState = .preparing
    Logger.app.info("other source: \(alternative.id, privacy: .public) instead of item \(failedItemID) at \(Int(resume))s")
    alternativeTask?.cancel()
    alternativeTask = Task { @MainActor [weak self] in
      let outcome = await alternative.resolve()
      // The viewer closed the player or started something else meanwhile.
      guard let self, generation == self.selectionGeneration, self.playItem.id == failedItemID,
            self.playbackState == .preparing else { return }
      switch outcome {
      case let .play(item, mode):
        self.retarget(playItem: item, watchMode: mode, trackProfile: self.trackProfile, plan: self.plan,
                      resumeAt: resume > 0 ? resume : nil)
      case let .failed(message):
        self.serverFailure = nil
        self.fail(message)
      case let .serverFailed(failure):
        self.serverFailure = failure
        self.fail(failure.text)
      }
    }
  }

  /// The failure alert's "Try Again": every link has failed by now, so the chain is
  /// built afresh and walked from the best link again — the network may be back.
  @MainActor
  func retryAfterFailure() {
    externalOption = nil
    serverFailure = nil
    triedAlternativeIDs = []
    sawFirstFrame = false
    hasPlayed = false
    recovery = StreamRecoveryBudget()
    // «Попробовать снова» with the same signed links only repeats a refused answer: an
    // episode asks kino.pub for fresh ones first.
    didRefreshLinks = false
    didTryOtherServer = false
    if refreshLinksOnce(reason: "try again") { return }
    sourceChain = nil
    sourceIndex = 0
    reload()
  }

  /// HTTP 403/410 from the CDN, however AVFoundation wraps it.
  private static func isAccessDenied(_ error: NSError?, event: AVPlayerItemErrorLogEvent?) -> Bool {
    if let status = event?.errorStatusCode, status == 403 || status == 410 || status == -12660 { return true }
    var current = error
    while let ns = current {
      if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorNoPermissionsToReadFile { return true }
      if ns.code == -12660 || ns.code == 403 { return true }
      current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return false
  }

  /// Asks kino.pub for fresh links to the current video and replays from where it stood.
  /// Once per item. Downloads and sources without a kino.pub video ID keep their own recovery.
  @MainActor
  private func refreshLinksOnce(reason: String, refused: Bool = false) -> Bool {
    guard !didRefreshLinks, watchMode == .media, !(fileURL?.isFileURL ?? false) else { return false }
    let episode = playItem as? Episode
    let film = playItem as? MediaItem
    guard let videoID = episode?.id ?? film?.primaryVideo?.id, videoID > 0 else { return false }
    didRefreshLinks = true
    let position = player.currentTime().seconds
    if position.isFinite, position > 5 { recoveryResumeTime = position }
    let generation = selectionGeneration
    Logger.app.notice("stream links refetch video=\(videoID) (\(reason, privacy: .public)) host=\(self.logHost(self.fileURL) ?? "-", privacy: .public); fetching fresh links")
    playbackState = .preparing
    if episode != nil { rereadingRowsGeneration = generation }
    Task { @MainActor [weak self] in
      let resolver = MediaLinksResolver.shared
      resolver.invalidate(videoID)
      guard let self else { return }
      // The links bring kino.pub's current master; the audio rows have to be as current,
      // or a re-upload's renditions get the old upload's names and studios (Dexter:
      // Resurrection S2E8, 2026-12-21: the English original named «Russian ∙ 18+» after a
      // reload from the background). One series read, only on this rare path.
      async let freshEpisode = self.currentEpisodeRow(episode)
      let links = await resolver.links(forMediaId: videoID, using: self.contentService)
      let fresh = await freshEpisode
      self.endRowsReread(generation)
      guard generation == self.selectionGeneration else { return }
      guard let links, links.files.hasPlayableURLs else {
        self.fail((refused ? "Playback_Refused" : "Couldn't Load").localized)
        return
      }
      if var episode = fresh ?? episode {
        episode.files = links.files
        if episode.subtitles.isEmpty { episode.subtitles = links.subtitles }
        self.playItem = episode
      } else if var film, let index = film.videos?.firstIndex(where: { $0.id == videoID }) {
        film.videos?[index].applyPlaybackLinks(links)
        self.playItem = film
      }
      self.configureSubtitles()
      self.sourceChain = nil
      self.sourceIndex = 0
      self.reload()
    }
    return true
  }

  /// This episode as kino.pub lists it now — its audio rows above all — stamped like the
  /// one playing; also cached for the series, so what auto-play reads next is current.
  /// `nil` for a film, or when the read fails (the old rows stay).
  private func currentEpisodeRow(_ episode: Episode?) async -> Episode? {
    guard let episode, let seriesID = episode.mediaId else { return nil }
    let service = contentService
    // At most a few seconds: the reload waits on it, and the old rows still play. Whichever
    // comes first — a task group would wait for the read anyway, as it ignores cancelling.
    let series = await withCheckedContinuation { (done: CheckedContinuation<MediaItem?, Never>) in
      let resumed = OSAllocatedUnfairLock(initialState: false)
      let finish: @Sendable (MediaItem?) -> Void = { item in
        if resumed.withLock({ was in defer { was = true }; return !was }) { done.resume(returning: item) }
      }
      Task(priority: .userInitiated) {
        finish(try? await service.fetchDetails(for: String(seriesID), excludeLinks: true).item)
      }
      Task {
        try? await Task.sleep(for: .seconds(4))
        finish(nil)
      }
    }
    guard let season = episode.seasonNumber, let series,
          let row = series.seasons?.first(where: { $0.number == season })?
            .episodes.first(where: { $0.number == episode.number })
    else { return nil }
    AppContext.shared.localProgressStore.cacheItem(series)
    var fresh = row.stamped(season: season, mediaId: seriesID, seriesTitle: episode.seriesTitle ?? series.localizedTitle)
    if fresh.subtitles.isEmpty { fresh.subtitles = episode.subtitles }
    return fresh
  }

  private func endRowsReread(_ generation: Int) {
    if rereadingRowsGeneration == generation { rereadingRowsGeneration = nil }
  }

  /// Fresh links from the usual server failed too: the same episode from kino.pub's other
  /// server (`MediaLinksResolver.filledFromOtherServer`), once, from where it stood —
  /// another CDN host altogether, rather than the error.
  @MainActor
  private func tryOtherServerOnce(reason: String, refused: Bool = false) -> Bool {
    guard !didTryOtherServer, watchMode == .media,
          let episode = playItem as? Episode, !(fileURL?.isFileURL ?? false) else { return false }
    didTryOtherServer = true
    let position = player.currentTime().seconds
    if position.isFinite, position > 5 { recoveryResumeTime = position }
    Logger.app.notice("stream links from the other server item=\(episode.id) (\(reason, privacy: .public)) host=\(self.logHost(self.fileURL) ?? "-", privacy: .public)")
    playbackState = .preparing
    Task { @MainActor [weak self] in
      guard let self else { return }
      let other = await MediaLinksResolver.shared.filledFromOtherServer(
        episode, using: self.contentService, devices: AppContext.shared.deviceService)
      guard (self.playItem as? Episode)?.id == episode.id else { return }
      guard let other else {
        self.fail((refused ? "Playback_Refused" : "Couldn't Load").localized)
        return
      }
      self.playItem = other
      self.configureSubtitles()
      self.sourceChain = nil
      self.sourceIndex = 0
      self.reload()
    }
    return true
  }

  /// Tear the stalled attempt down and prepare once more, on the same link of
  /// `sourceChain`. The two `did…` flags re-arm so the new run does the full dance,
  /// resume point included; playback starts itself when the stream is ready.
  @MainActor
  private func reload() {
    // What just failed is asked again, not replayed from memory.
    if let sourceChain { sourceChain.forEach(MediaLinksResolver.masters.drop) }
    tearDownForReplacement(keepsLiveSession: true)
    didPreparePlayback = false
    didFetchWatchMark = false
    // The reloaded stream has to show a picture of its own: ready but silent used to spin
    // for ever, as the first-frame watchdog saw the frame of the one before it.
    sawFirstFrame = false
    // The new item settles its own selection before anything counts as a pick; a stale
    // settled watch would read its brief "nothing selected" as the viewer turning subtitles
    // off. Picks made earlier are already in the ledger, so the decision still honours them.
    audioPicks = PickWatch<AudioTrackSignature>()
    subtitlePicks = PickWatch<SubtitleChoiceSignature>()
    Task { await preparePlayback() }
  }

  /// Playing to the very end marks the title watched, then dismisses or auto-plays
  /// the next episode (`PlaybackEnd`). A trailer that ends just closes: AVKit leaves the
  /// last frame on screen with the transport bar up otherwise (Sasha, 2026-11-03).
  private func observeEndOfPlayback(of item: AVPlayerItem) {
    guard watchMode != .live else { return }
    if let endOfPlaybackObserver {
      NotificationCenter.default.removeObserver(endOfPlaybackObserver)
    }
    endOfPlaybackObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.handleEndOfPlayback()
      }
    }
  }

  /// Mark this title finished, then tell the screen to dismiss or swap in the next
  /// episode. Movies always dismiss; a series follows Settings.
  private func handleEndOfPlayback() {
    if watchMode == .trailer {
      if let video = playItem as? ExternalVideo, video.progressKey != nil {
        reportExternalProgress(video, time: player.currentItem?.duration.seconds ?? 0, finished: true)
      }
      if let video = externalTitle, video.kinoPubMark == nil {
        ExternalTitleProgress.finish(video)
      }
      // Another source's film or episode: watched on kino.pub too, like its own stream.
      if marksTitle {
        if !reportedFinished { watchMeter.addFinished() }
        markFinished()
      }
      if let video = externalTitle, case .title(let season, let episode) = video.content,
         season != nil, episode != nil, continueRememberedSource() {
        return
      }
      onPlaybackEnded?(.dismiss)
      return
    }
    guard watchMode == .media else { return }
    if !reportedFinished { watchMeter.addFinished() }
    markFinished()
    onPlaybackEnded?(endAction())
  }

  private var didWarmNextEpisode = false
  /// Near enough to the end that the links are still fresh when the next episode opens.
  private static let nextEpisodeWarmth: TimeInterval = 5 * 60

  /// The next episode's links and master, asked while this one still plays: the same two
  /// requests its start would make, only before it. Nothing when it won't follow by itself.
  @MainActor
  private func warmNextEpisodeIfNear(_ time: TimeInterval) {
    guard !didWarmNextEpisode, watchMode == .media, playsEpisode,
          let duration = player.currentItem?.duration, duration.isNumeric,
          duration.seconds > 0, duration.seconds - time < Self.nextEpisodeWarmth else { return }
    didWarmNextEpisode = true
    guard !DownloadNetwork.isOffline, case .playNext(let next) = endAction() else { return }
    Task { [preflight] in await preflight.warm(next) }
  }

  /// What the end of this stream leads to (`PlaybackEnd`). A download plays as its
  /// episode of the series' last known payload, so the next episode follows it as it
  /// follows a stream — the 8th, downloaded too, did not come after the 7th (Sasha,
  /// 2026-12-17). The next one plays from the device when it is downloaded
  /// (`downloadedSource`); with no network and no copy of it, the player leaves.
  func endAction() -> PlaybackEndAction {
    let series = AppContext.shared.localProgressStore.snapshot(for: playItem.metadata.id)
    let action = PlaybackEnd.action(playing: endEpisode(in: series) ?? playItem, series: series,
                                    policy: PlaybackPreferences.policy)
    if playItem is DownloadMeta, case .playNext(let next) = action, DownloadNetwork.isOffline,
       AppContext.shared.downloadsCenter.downloadedTitle(itemID: playItem.metadata.id,
                                                         season: next.seasonNumber,
                                                         video: next.number) == nil {
      return .dismiss
    }
    return action
  }

  /// Next official episode of a series, in the source last picked. Films, Settings off,
  /// and a missing next episode dismiss. kino.pub's own stream uses `PlaybackEnd`.
  @MainActor
  private func continueRememberedSource() -> Bool {
    guard PlaybackPreferences.policy.autoPlayNextEpisode else { return false }
    let finished = playItem
    let generation = selectionGeneration
    playbackState = .preparing
    alternativeTask?.cancel()
    alternativeTask = Task { @MainActor [weak self] in
      let outcome = await PlaybackAlternatives.shared.nextEpisode(after: finished)
      guard let self, generation == self.selectionGeneration else { return }
      guard case let .play(item, mode) = outcome else {
        self.onPlaybackEnded?(.dismiss)
        return
      }
      self.triedAlternativeIDs = []
      self.retarget(playItem: item, watchMode: mode, trackProfile: self.trackProfile, plan: self.plan)
    }
    return true
  }

  /// Tells one playback from the next: another source's episodes share their title's id.
  var playingKey: String {
    let numbers = externalTitle?.officialEpisode
    return "\(playItem.id)/\(externalTitle?.sourceKey ?? "")/\(numbers?.season ?? 0)/\(numbers?.episode ?? 0)"
  }

  /// What a watch mark belongs to. The id alone let one episode's place land under the next
  /// one picked from Rutube, which then opened there.
  private var placeKey: String {
    let numbers = externalTitle?.officialEpisode
    return "\(playItem.id)/\(numbers?.season ?? 0)/\(numbers?.episode ?? 0)"
  }

  /// An episode picked in the player's list while another source plays: from that source, in
  /// this player. What plays goes on until the new stream is there, and stays when the source
  /// does not give it.
  @MainActor
  func playFromSource(season: Int, episode: Int) {
    guard let video = externalTitle, video.officialEpisode.map({ $0 != (season, episode) }) ?? false,
          let series = PlaybackAlternatives.shared.series(of: video) else { return }
    let generation = selectionGeneration
    let source = VersionSourceMemory.id(forSourceKey: video.sourceKey).map(VersionSourceMemory.name)
    sourceStatus = String(format: String(localized: "Lampac_Opening"), source ?? video.name ?? "")
    alternativeTask?.cancel()
    alternativeTask = Task { @MainActor [weak self] in
      let outcome = await series.open(video, season, episode)
      guard let self, !Task.isCancelled, generation == self.selectionGeneration else { return }
      switch outcome {
      case let .play(item, mode):
        self.triedAlternativeIDs = []
        self.retarget(playItem: item, watchMode: mode, trackProfile: self.trackProfile, plan: self.plan)
        return
      case let .failed(message): self.sourceStatus = message
      case let .serverFailed(failure): self.sourceStatus = failure.text
      }
      try? await Task.sleep(for: .seconds(5))
      guard !Task.isCancelled else { return }
      self.sourceStatus = nil
    }
  }

  /// A downloaded episode as the series' own `Episode`, for what follows it.
  private func endEpisode(in series: MediaItem?) -> Episode? {
    guard let download = playItem as? DownloadMeta,
          let seasonNumber = download.metadata.season, let number = download.metadata.video,
          let series,
          let season = series.seasons?.first(where: { $0.number == seasonNumber }),
          let episode = season.episodes.first(where: { $0.number == number }) else { return nil }
    return episode.stamped(season: seasonNumber, mediaId: series.id, seriesTitle: series.localizedTitle)
  }

  /// An episode, streamed or downloaded: its credits are skipped, not the title finished.
  var playsEpisode: Bool {
    playItem is Episode || (playItem is DownloadMeta && playItem.metadata.season != nil)
  }

  /// Last-piece Skip: report watched at the full duration and leave, without seeking
  /// the playhead to the end first (`performSkip` in `PlaybackSkip.swift`).
  func finishTitleFromSkip() {
    // The credits stop here: nothing plays on while the screen leaves.
    player.pause()
    handleEndOfPlayback()
  }

  // MARK: - Subtitles

  /// Nothing to pick from on a trailer, or on an item the API gave no tracks for.
  var canChooseSubtitles: Bool {
    playsTitle && !subtitleTracks.isEmpty
  }

  /// **Which dub and which subtitles this opens with.** Asked at both the points that need
  /// it — subtitles at init, audio once the renditions publish — so the two can never
  /// disagree about what is playing.
  ///
  /// Through `PlaybackPreflight`, deliberately: the same question is asked from outside the
  /// player, by a card or a Play button, and two ways of assembling the inputs would be two
  /// answers. The player only contributes the one thing it can see and nobody else can —
  /// the real renditions, when the API gave no track metadata.
  ///
  /// Rules: docs/product/playback-tracks.md
  @discardableResult
  private func refreshPlan(audioMenu: [AudioTrackInfo]? = nil,
                           subtitleMenu: [SubtitleTrack]? = nil) -> PlaybackPlan {
    let refreshed = preflight.plan(for: playItem,
                                   profile: trackProfile,
                                   audioMenu: audioMenu,
                                   subtitles: subtitleMenu ?? subtitleTracks)
    plan = refreshed
    return refreshed
  }

  /// The menu the resolver reasons about. The API's list when we have it — that one
  /// carries kind, studio and channels — otherwise one synthesised from the renditions,
  /// so a downloaded file or an unlabelled master still gets a considered pick instead of
  /// AVFoundation's "first rendition in the system language".
  private func audioMenu(from group: AVMediaSelectionGroup?) -> [AudioTrackInfo] {
    let api = apiAudioTracks
    if playItem is DownloadMeta, !api.isEmpty, let group {
      // A download holds one dub, or those in the viewer's languages, while its master lists
      // them all: only the rows on disk, so nothing absent is picked. Paired over the whole
      // master, which the pairing counts by.
      let playable = player.currentItem.map { playableOptions(in: group, of: $0) } ?? group.options
      let present = zip(group.options, AudioRenditions.pairing(group.options, apiTracks: api, naming: renditionNaming))
        .compactMap { option, row in playable.contains { $0 == option } ? row : nil }
      if !present.isEmpty { return present }
    }
    if !api.isEmpty, !(playItem is DownloadMeta) { return api }
    guard let group else { return [] }
    let menu = AudioRenditions.menu(from: group.options)
    guard playItem is DownloadMeta, let item = player.currentItem else { return menu }
    let playable = playableOptions(in: group, of: item)
    return menu.filter { row in playable.contains { $0 == group.options[row.index] } }
  }

  /// kino.pub's audio rows for what is playing. A download made before it kept its own
  /// (`DownloadMeta.episodeAudios`) borrows them from the series' last known payload, so
  /// its renditions are named as a stream's are and a remembered studio is found: read
  /// back from the bare rendition names it was not, and an English entry lower in the
  /// title's memory matched instead (Sasha, 2026-12-17, Dexter offline in English).
  private var apiAudioTracks: [AudioTrackInfo] {
    // The rows the menu was named from: the master's own when the API's belong to another
    // upload of this episode's audio (`HLSMasterResourceLoader.audioNamedRows`).
    if isMasterRelabeled, let named = masterLoader?.audioNamedRows { return named }
    let own = playItem.audioTracks
    guard own.isEmpty, let download = playItem as? DownloadMeta else { return own }
    if let cached = downloadAudioRows { return cached }
    let series = AppContext.shared.localProgressStore.snapshot(for: download.metadata.id)
    let rows: [AudioTrackInfo]
    if let seasonNumber = download.metadata.season {
      let episode = series?.seasons?.first(where: { $0.number == seasonNumber })?
        .episodes.first(where: { $0.number == download.metadata.video })
      rows = episode?.audioTracks ?? []
    } else {
      let film = series?.videos?.first(where: { $0.number == download.metadata.video }) ?? series?.primaryVideo
      rows = AudioTracks.catalog(film?.audios ?? [])
    }
    downloadAudioRows = rows
    return rows
  }

  /// The tracks to open with.
  ///
  /// **The decision is asked for on every platform, and the rendering is the system's
  /// on every platform.** The master lists WebVTT renditions of the API's SRT files;
  /// the system player renders the one the resolver selects (`pinMediaSelection`
  /// carries it to the legible group). The sidecar-SRT overlay — the dual-subtitle
  /// stage — stays compiled behind `FeatureFlags.tvOSSidecarSubtitles`, off.
  private func configureSubtitles() {
    guard playsTitle else { return }
    subtitleTracks = SubtitleSelector.tracks(in: playItem.subtitles)
#if os(tvOS)
    if FeatureFlags.tvOSSidecarSubtitles {
      let primary = refreshPlan().decision.subtitle
      // Dual subtitles stay a Settings choice rather than something the resolver decides:
      // a second line is a deliberate extra, not part of what a title opens with.
      var secondary = SubtitlePreferences.dualSubtitlesEnabled
        ? SubtitleTracks.preferred(language: SubtitlePreferences.secondSubtitleLanguage,
                                   in: subtitleTracks,
                                   preferNonCC: SubtitlePreferences.preferNonCCSubtitles)
        : nil
      if secondary == primary { secondary = nil }
      apply(SubtitleSelector.Selection(primary: primary, secondary: secondary), remember: false)
      return
    }
#endif
    primaryTrack = refreshPlan().decision.subtitle
  }

  /// Picking a track is also a statement about the next episode, so every change from
  /// the picker is written down.
  ///
  /// Turning the first line off turns the pair off: a second line on its own, with the
  /// first row reading "Off", is a screen that lies about what it is showing.
  func select(primary track: SubtitleTrack?) {
    guard let track else {
      apply(SubtitleSelector.Selection(primary: nil, secondary: nil), remember: true)
      return
    }
    var selection = SubtitleSelector.Selection(primary: track, secondary: secondaryTrack)
    if selection.secondary == track { selection.secondary = nil }
    apply(selection, remember: true)
  }

  func select(secondary track: SubtitleTrack?) {
    var selection = SubtitleSelector.Selection(primary: primaryTrack, secondary: track)
    if selection.primary == track { selection.primary = nil }
    if selection.primary == nil {
      selection.primary = selection.secondary
      selection.secondary = nil
    }
    apply(selection, remember: true)
  }

  private func apply(_ selection: SubtitleSelector.Selection, remember: Bool) {
    cueLoadTasks.forEach { $0.cancel() }
    cueLoadTasks = []

    primaryTrack = selection.primary
    secondaryTrack = selection.secondary
    cues = []
    secondaryCues = []
    activeCue = nil
    activeSecondaryCue = nil
    lastCue = nil
    subtitlesEnabled = false

    if remember {
      let scopes = trackScopes
      // An item that offered nothing to choose teaches nothing. Writing "off" from a menu
      // that only ever said "Off" would turn subtitles off for the whole series.
      if !scopes.isEmpty, !subtitleTracks.isEmpty {
        // Turning them off is a choice too — without storing it, the default turns
        // subtitles back on every episode.
        let signature = selection.primary.map(SubtitleChoiceSignature.init) ?? .off
        recordedSubtitleSignature = signature
        trackPreferences.recordSubtitle(signature, in: scopes, picked: true)
      }
    }

    // The menu's checkmarks have to move the instant the selection does.
#if os(tvOS)
    rebuildTransportBarMenus()
#endif

    guard let primary = selection.primary else {
      disableSystemLegibleSelection()
      return
    }

    if let url = sidecarURL(for: primary) {
      cueLoadTasks.append(Task { [weak self] in
        await self?.loadSidecarSubtitles(from: url, shift: primary.subtitle.shift, isPrimary: true)
      })
    } else {
      // Stream survey: every kino.pub subtitle is a sidecar SRT (embed × 0). No HLS
      // legible fallback — selecting an embedded track would only mis-fire.
      Logger.app.debug("Primary subtitle has no sidecar URL; overlay stays empty")
    }

    if let secondary = selection.secondary, let url = sidecarURL(for: secondary) {
      cueLoadTasks.append(Task { [weak self] in
        await self?.loadSidecarSubtitles(from: url, shift: secondary.subtitle.shift, isPrimary: false)
      })
    }
  }

  private func sidecarURL(for track: SubtitleTrack) -> URL? {
    guard track.hasSidecar else { return nil }
    return URL(string: track.url)
  }

  private func loadSidecarSubtitles(from url: URL, shift: Int, isPrimary: Bool) async {
    do {
      let (data, _) = try await URLSession.shared.data(from: url)
      guard let content = String(data: data, encoding: .utf8)
              ?? String(data: data, encoding: .isoLatin1) else {
        Logger.app.error("Failed to decode subtitle file at \(url.absoluteString)")
        return
      }
      let parsed = SubtitleCueParser.parse(content, shiftMilliseconds: shift)
      guard !Task.isCancelled else { return }
      await MainActor.run {
        if isPrimary {
          self.cues = parsed
          self.subtitlesEnabled = !parsed.isEmpty
          // Avoid double captions if the stream also has embedded tracks.
          self.disableSystemLegibleSelection()
        } else {
          self.secondaryCues = parsed
        }
        Logger.app.debug("Loaded \(parsed.count) subtitle cues (primary: \(isPrimary))")
      }
    } catch {
      Logger.app.error("Failed to load subtitles: \(error)")
    }
  }

  /// **One authority decides the tracks, and it is `TrackResolver` — on every platform.**
  ///
  /// AVFoundation applies media-selection criteria automatically by default, which off tvOS
  /// means the system's caption settings pick the legible track. Two of those settings
  /// disagree with us: *Automatic*, the stock value, exists to put captions up when the
  /// media is **muted** — that is the transcription that appeared over a film on macOS —
  /// and neither value knows anything about what this viewer chose on the last episode.
  ///
  /// So automatic criteria are off and the answer comes from the resolver instead. That is
  /// not the same as "off": the resolver **reads the system setting** — `.alwaysOn` in
  /// Settings › Accessibility › Subtitles & Captioning means on, and the system caption
  /// languages seed the language order — on top of the remembered per-season choice and the
  /// "audio in a language the viewer does not read" rule. Rules and reasons:
  /// docs/product/playback-tracks.md. Picking something else in the system menu still wins;
  /// only the muted-transcription reflex is gone.
  ///
  /// Only the legible half is here: the dub is chosen by `applyAudibleGroup`, which runs on
  /// every platform now and knows the ledger.
  private func pinMediaSelection(on item: AVPlayerItem) {
    let generation = selectionGeneration
    Task { @MainActor in
      let legible = try? await item.asset.loadMediaSelectionGroup(for: .legible)
      if let legible { await RenditionNames.load(legible) }
      // The await outlives a stream that was left in the meantime.
      guard self.player.currentItem === item, self.selectionGeneration == generation else { return }
      guard let legible else {
        self.subtitleTracks = []
        self.primaryTrack = nil
        if self.playsTitle {
          self.refreshPlan(audioMenu: self.audibleGroup.map { self.audioMenu(from: $0) })
          Logger.app.info("tracks · subtitles item=\(self.playItem.id) has no legible group")
        }
        return
      }
      // **Not before `readyToPlay`.** A selection made while the item loads does not
      // survive it: AVFoundation drops it to nothing when the item becomes ready (probe on
      // Sasha's Mac, 2026-12-01), so subtitles decided "on" opened off — and the drop then
      // read as the viewer turning them off, which was remembered for the whole title.
      // Until then the group is only kept; the audio step, which runs at `readyToPlay`,
      // applies it (`redecideSubtitlesAfterAudio`).
      guard item.status == .readyToPlay else {
        self.legibleGroup = legible
        self.legibleOptions = self.playableOptions(in: legible, of: item)
        return
      }
      self.applyLegibleGroup(from: item, group: legible)
    }
  }

  /// Told by the player screen's delegate, on every platform that has one.
  func setPictureInPictureActive(_ active: Bool) {
    isPictureInPictureActive = active
  }

#if os(tvOS) || os(iOS) || os(visionOS)
  /// The route that shows this stream full screen again, coming back from Picture in
  /// Picture (`PictureInPictureKeeper`).
  func pictureInPictureRoute(token: UUID) -> Route? {
    switch watchMode {
    case .media: .player(playItem, token: token)
    case .trailer: .trailerPlayer(playItem, token: token)
    case .live: (playItem as? TVChannel).map { .livePlayer($0, token: token) }
    }
  }

  var pictureInPictureLogID: String {
    "\(playItem.metadata.id) s\(playItem.metadata.season ?? 0) e\(playItem.metadata.video ?? 0) \(watchMode)"
  }
#endif

  private func disableSystemLegibleSelection() {
    guard let item = player.currentItem else { return }
    Task { @MainActor in
      guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
      item.select(nil, in: group)
    }
  }

  private func addCueTimeObserver() {
    let interval = CMTime(seconds: 0.25, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
    cueObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
      MainActor.assumeIsolated {
        guard let self else { return }
        let seconds = time.seconds.isFinite ? time.seconds : 0
        self.currentPlaybackTime = seconds
        guard self.subtitlesEnabled, !self.cues.isEmpty else {
          if self.activeCue != nil { self.activeCue = nil }
          if self.activeSecondaryCue != nil { self.activeSecondaryCue = nil }
          return
        }
        let cue = SubtitleCueParser.cue(at: seconds, in: self.cues)
        if cue != self.activeCue {
          self.activeCue = cue
          if let cue {
            self.lastCue = cue
          }
        }
        guard !self.secondaryCues.isEmpty else {
          if self.activeSecondaryCue != nil { self.activeSecondaryCue = nil }
          return
        }
        // The two tracks have their own timings, so the second line is looked up on its
        // own rather than paired with the first.
        let secondary = SubtitleCueParser.cue(at: seconds, in: self.secondaryCues)
        if secondary != self.activeSecondaryCue {
          self.activeSecondaryCue = secondary
        }
      }
    }
  }

  // MARK: - Watch stats

  /// One tick a second, and one on every seek and rate change (AVFoundation fires periodic
  /// observers on discontinuities too), for the whole life of this manager: `retarget`
  /// keeps the player, and `finalizeCurrentPlayback` resets the meter between streams.
  private func addWatchMeterObserver() {
    let interval = CMTime(seconds: 1, preferredTimescale: 600)
    watchMeterToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.watchMeter.tick(media: time.seconds,
                             rate: self.player.rate,
                             clock: ProcessInfo.processInfo.systemUptime)
      }
    }
  }

  /// Hands what the meter gathered to the stats store (in memory; it writes in batches).
  func recordWatchStats() {
    let gathered = watchMeter.drain()
    guard !gathered.isEmpty else { return }
    if externalTitle != nil {
      WatchStatsStore.shared.add(gathered, itemID: playItem.metadata.id)
      return
    }
    switch watchMode {
    case .media: WatchStatsStore.shared.add(gathered, itemID: playItem.metadata.id)
    // Counted apart, so a night of football does not swell the films-and-series total.
    case .live: WatchStatsStore.shared.addAside(gathered, live: true)
    case .trailer: WatchStatsStore.shared.addAside(gathered, live: false)
    }
  }

  // MARK: - Watch marks

  /// Local resume on every observer tick (~10s); server `marktime` every ~30s of progress.
  func saveWatchMark(time: TimeInterval) {
    // Only the item playing now speaks for `playItem`. Between `retarget` and the next
    // item's `replaceCurrentItem` (a links request away) the old episode's stream is still
    // the player's, and the pause in `finalizeCurrentPlayback` reports its time a turn
    // later — which used to land under the NEW episode, locally and on kino.pub, so the
    // next episode opened at the previous one's position (Mac run 2026-12-10: 1x01 at
    // 163 s → 1x06 «resume=163»).
    guard let current = player.currentItem, current === preparedItem,
          preparedItemPlace == placeKey else { return }
    if let video = externalTitle, video.kinoPubMark == nil {
      ExternalTitleProgress.record(video, position: time, duration: player.currentItem?.duration.seconds ?? 0)
    }
    if let video = playItem as? ExternalVideo, video.progressKey != nil {
      reportExternalProgress(video, time: time, finished: false)
      // Its kino.pub place (a film or an episode kino.pub carries) is kept as well.
      guard marksTitle else { return }
    }
    guard marksTitle, canReportWatching, !reportedFinished else { return }

    let duration = player.currentItem?.duration.seconds ?? 0
    AppContext.shared.localProgressStore.recordProgress(
      mediaId: playItem.metadata.id,
      position: time,
      duration: duration,
      season: playItem.metadata.season,
      episode: playItem.metadata.video
    )

    // Position-based cadence so a scrub still re-marks after ~30s of movement.
    let due = lastServerMarkPosition == 0
      ? time >= Self.serverMarkInterval
      : abs(time - lastServerMarkPosition) >= Self.serverMarkInterval
    guard due else { return }
    lastServerMarkPosition = time

    enqueueWatchMark(id: playItem.metadata.id, time: Int(time),
                     video: playItem.metadata.video, season: playItem.metadata.season,
                     using: actionsService)
  }

  /// Pause, or the app leaving: the current position to the server now (same rules as
  /// the 30 s tick otherwise — kino.pub media only, the first 30 s never marked).
  private func markWatchPositionNow() {
    let time = player.currentTime().seconds
    guard time.isFinite, time > 0, abs(time - lastServerMarkPosition) >= 2 else { return }
    lastServerMarkPosition = 0
    lastExternalMarkPosition = 0
    saveWatchMark(time: time)
  }

  /// An external video's progress to its provider (soap4.me, `ExternalVideo.progressKey`), on
  /// the same ~30 s cadence as kino.pub's marktime, on close and at the end. Past 90 % — or
  /// at the end — the episode is reported seen, once. Values are read out before the task,
  /// as for marktime: the last report is sent while this manager is going away.
  private func reportExternalProgress(_ video: ExternalVideo, time: TimeInterval, finished: Bool) {
    guard let key = video.progressKey, time.isFinite, time > 0 else { return }
    if !finished {
      let due = lastExternalMarkPosition == 0
        ? time >= Self.serverMarkInterval
        : abs(time - lastExternalMarkPosition) >= Self.serverMarkInterval
      guard due else { return }
      lastExternalMarkPosition = time
    }
    let duration = player.currentItem?.duration.seconds ?? 0
    let nearEnd = duration.isFinite && duration > 0 && time / duration >= 0.9
    let watched = (finished || nearEnd) && !reportedExternalWatched
    if watched { reportedExternalWatched = true }
    // The viewer's own soap4.me account played it when one is signed in (as
    // `MediaItemModel.soap4mePlay` chose), else the worker's on the owner's devices.
    if let own = Soap4meAccount.client {
      Task.detached(priority: .utility) {
        if let movie = Soap4meSource.parseMovieProgressKey(key) {
          try? await own.saveMovieProgress(id: movie, time: time, watched: watched)
        } else if let ref = Soap4meSource.parseProgressKey(key) {
          try? await own.saveProgress(sid: ref.sid, season: ref.season, episode: ref.episode, eid: ref.eid,
                                      time: time, watched: watched)
        }
      }
      return
    }
    guard let token = WorkerImageAdminTokenStore.token else { return }
    let service = metadataService
    Task.detached(priority: .utility) {
      await service.saveExternalProgress(key: key, time: time, watched: watched, adminToken: token)
    }
  }

  /// What plays, told to Trakt, WeTrakr and MyShows when the viewer is signed in there
  /// and keeps it on (`TrackerScrobbler`). The end goes through `markFinished` instead.
  private func scrobble(_ action: TrackerScrobbler.Action) {
    guard marksTitle, !reportedFinished,
          !TrackerSync.scrobbling.isEmpty,
          canReportWatching else { return }
    let duration = player.currentItem?.duration.seconds ?? 0
    let position = player.currentTime().seconds
    guard duration.isFinite, duration > 0, position.isFinite else { return }
    let meta = playItem.metadata
    let item = TrackerScrobbler.Item(kinopubID: meta.id, season: meta.season,
                                     episode: meta.season == nil ? nil : meta.video, duration: duration)
    TrackerScrobbler.shared.report(action, item: item, progress: position / duration * 100)
  }

  /// Reaching the end marks the title watched. kino.pub derives watched status from the position
  /// reported via `marktime`, so we send one final marktime at the full duration. Locally we
  /// keep a finished tombstone (not a clear) so Home can hide a film / step a series without
  /// invalidating the rest of the Home cache.
  private func markFinished() {
    guard marksTitle, canReportWatching else { return }
    let duration = player.currentItem?.duration.seconds ?? 0
    guard duration.isFinite, duration > 0 else { return }
    reportedFinished = true
    AppContext.shared.localProgressStore.recordFinished(
      mediaId: playItem.metadata.id,
      duration: duration,
      season: playItem.metadata.season,
      episode: playItem.metadata.video
    )
    let id = playItem.metadata.id
    let video = playItem.metadata.video
    let season = playItem.metadata.season
    // Simkl, Shikimori, AniList (queued), Trakt, WeTrakr and MyShows (the scrobble's end).
    let isSeries = season != nil
    Task { await TrackerSync.markWatched(kinopubID: id, season: season, episode: video, isSeries: isSeries,
                                             duration: duration) }
    // Same outbox as the 30 s ticks: a finish the server does not take is kept and
    // sent again, and it replaces a pending earlier position for this item.
    enqueueWatchMark(id: id, time: Int(duration), video: video, season: season,
                     using: actionsService)
  }

  /// An episode left watched leaves the count of new ones in «Подписки» now: the page, the menu
  /// and the icon kept it after the player closed (Sasha, 2027-01-01: «осталось так же»).
  private func countWatchedEpisode() {
    if let video = externalTitle, video.kinoPubMark == nil {
      // Кинопаб does not carry it: the device's own mark is what says it was watched.
      Task { @MainActor in EpisodeMarkStore.shared.takeUp(ExternalTitleProgress.finished(titleID: video.titleID)) }
      return
    }
    guard marksTitle, canReportWatching, let season = playItem.metadata.season else { return }
    let id = playItem.metadata.id
    let watch = AppContext.shared.localProgressStore.savedWatch(forId: id, season: season, episode: playItem.metadata.video)
    guard watch?.isFinished == true else { return }
    let sent = watchMarkChain
    let service = contentService
    Task { @MainActor in
      await WatchingListCache.shared.episodeWatched(of: id, store: AppContext.shared.contentStore,
                                                    using: service, after: sent)
    }
  }

  /// Through `WatchMarkOutbox`, in call order. Values are read out before the task: the
  /// last mark is sent from `tearDownForReplacement`, moments before this manager is
  /// released, and an `unowned self` reaching into a freed player is a crash on the way
  /// out of a film.
  private func enqueueWatchMark(id: Int, time: Int, video: Int?, season: Int?,
                                using service: UserActionsService) {
    let previous = watchMarkChain
    watchMarkChain = Task.detached(priority: .utility) {
      await previous?.value
      await WatchMarkOutbox.shared.send(id: id, time: time, video: video, season: season, using: service)
    }
  }

  /// Pick up where the title was left off. There is no prompt any more: the remembered
  /// time is where playback resumes, and the transport bar's own scrubber is right there
  /// for anyone who meant to start over.
  /// True when we know which **item** is playing. An episode that reached the player
  /// without its series id would otherwise be reported under its media id, which the
  /// API answers 404 to — and would silently write onto a different title if that
  /// number happened to be a real item id.
  private var canReportWatching: Bool {
#if DEBUG
    // `-PIRATICNoWatchReports YES`: a probe run on the real account leaves no progress,
    // local or on the server (`-PIRATICPlayEpisode`).
    if UserDefaults.standard.bool(forKey: "PIRATICNoWatchReports") { return false }
#endif
    guard playItem.metadata.isResolved else {
      Logger.app.error(
        "watching skipped: unresolved item id for video=\(self.playItem.metadata.video ?? -1) season=\(self.playItem.metadata.season ?? -1)"
      )
      return false
    }
    return true
  }

  /// The place known without asking the server. A download opens where its row shows it.
  private var knownResumePosition: TimeInterval? {
    if let download = playItem as? DownloadMeta { return DownloadWatched.resumePosition(of: download) }
    return AppContext.shared.localProgressStore
      .resumePosition(forId: playItem.metadata.id,
                      season: playItem.metadata.season,
                      episode: playItem.metadata.video)
  }

  /// The server's resume point, asked for **once playback has actually started**. It used
  /// to be requested from `onAppear`, which asked the server about a title the viewer had
  /// not begun watching and often before the player had an item at all. The local half of
  /// the answer is already applied — `preparePlayback` seeds it before the first frame —
  /// so this fetch only moves the playhead when the server knows a *further* position.
  @MainActor
  func fetchWatchMark() async {
    guard marksTitle, canReportWatching, !didFetchWatchMark else { return }
    didFetchWatchMark = true
    // Asked to start over: the server's mark is not applied either — once. A later reload
    // resumes from what this run saved.
    guard !startsFromBeginning else {
      startsFromBeginning = false
      return
    }
    guard startsAt == nil else {
      startsAt = nil
      return
    }

    let seekGeneration = viewerSeekGeneration
    var remoteContinueTime: TimeInterval = 0
    do {
      watchMark = try await actionsService.fetchWatchMark(id: playItem.metadata.id,
                                                          video: playItem.metadata.video,
                                                          season: playItem.metadata.season)
      if let watchMark {
        remoteContinueTime = watchMark.item.videos?.first?.time
          ?? watchMark.item.seasons?.first?.episodes.first?.time
          ?? 0
      }
    } catch {
      Logger.app.error("Failed to fetch watch mark: \(error)")
    }
    // The viewer picked a place while the server was answering: theirs wins.
    guard seekGeneration == viewerSeekGeneration else { return }

    let localContinueTime = AppContext.shared.localProgressStore
      .resumePosition(forId: playItem.metadata.id,
                      season: playItem.metadata.season,
                      episode: playItem.metadata.video) ?? 0

    let best = max(remoteContinueTime, localContinueTime)
    // Watched (kino.pub's 85 %, the same rule its site marks with a tick): start over,
    // not in the credits. The runtime is the stream's now that it is ready.
    let itemDuration = player.currentItem?.duration.seconds ?? 0
    let runtime = itemDuration.isFinite && itemDuration > 0
      ? itemDuration : Double((playItem as? Episode)?.duration ?? 0)
    if WatchProgress(position: best, duration: runtime).isFinished {
      Logger.app.info("Resume at \(best)s of \(runtime)s is watched: starting from the beginning")
      return
    }
    // Re-seeking to the position playback already opened at is a visible stutter, so
    // only a genuinely different answer moves the playhead.
    let current = player.currentTime().seconds
    if best > 0, abs(best - current) > 5 {
      seek(to: best)
    }
  }

  /// Open at `seconds` — a setlist song (`PlaybackSession.start(itemID:at:)`): where
  /// `preparePlayback` opens the stream. `jump` is for this item's stream already running:
  /// it moves there now, and the server's resume point, if still to come, does not move it
  /// back. (Not on a retarget: until the new stream is prepared the old one is current.)
  func start(at seconds: TimeInterval, jump: Bool) {
    if jump {
      viewerSeekGeneration &+= 1
      if !didFetchWatchMark { startsAt = seconds }
      // Still loading (the resume question answered while the stream prepares): the item
      // fetches the new place first instead of getting ready at the old one.
      if let item = player.currentItem, item.status != .readyToPlay {
        Self.queueSeekBeforeReady(item, to: seconds)
        preSeekedResumeTime = seconds
      }
      seek(to: seconds)
    } else {
      startsAt = seconds
    }
  }

  /// A chapter picked from our Chapters list: to its start, playing.
  func playChapter(_ chapter: HLSChapters.Chapter) {
    Logger.app.info("Chapter picked at \(chapter.start)s")
    viewerSeekGeneration &+= 1
    if !didFetchWatchMark { startsAt = chapter.start }
    seek(to: chapter.start)
    player.play()
  }

  /// The chapter the playhead is in now, by its start.
  var currentChapterStart: TimeInterval? {
    let now = player.currentTime().seconds
    guard now.isFinite else { return nil }
    return playerChapters.last(where: { $0.start <= now + 0.5 })?.start
  }

  /// Seek now if the item is ready; otherwise remember the time until `readyToPlay`.
  /// Seeking a not-yet-ready (or not-yet-set) item is silently dropped.
  private func seek(to time: TimeInterval) {
    pendingResumeTime = time
    applyPendingSeekIfPossible()
  }

  /// The one seek an item takes before it is ready: a `nil` completion (a non-nil one throws
  /// until `readyToPlay`). Apple's replacement for the deprecated `seek(to:)`, same behaviour.
  private static func queueSeekBeforeReady(_ item: AVPlayerItem, to seconds: TimeInterval) {
    item.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), completionHandler: nil)
  }

  private func applyPendingSeekIfPossible() {
    guard let time = pendingResumeTime else { return }
    let duration = player.currentItem?.duration
    let durationSeconds = duration?.isNumeric == true ? duration?.seconds : nil
    let clamped = PlaybackStartup.clampedPosition(time, durationSeconds: durationSeconds)
    // Already where it opened (`queueSeekBeforeReady`): a second, exact seek would refetch
    // the segment for a few seconds' difference.
    if let queued = preSeekedResumeTime, queued == time || queued == clamped,
       let current = player.currentItem?.currentTime().seconds, current.isFinite,
       abs(current - clamped) < 15 {
      pendingResumeTime = nil
      preSeekedResumeTime = nil
      return
    }
    let seekTime = CMTime(seconds: clamped, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
    if player.currentItem?.status == .readyToPlay {
      player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero)
      pendingResumeTime = nil
      seekObservation?.invalidate()
      seekObservation = nil
      return
    }
    guard player.currentItem != nil, seekObservation == nil else { return }
    seekObservation = player.currentItem?.observe(\.status, options: [.new]) { @Sendable [weak self] item, _ in
      guard item.status == .readyToPlay else { return }
      DispatchQueue.main.async {
        self?.applyPendingSeekIfPossible()
      }
    }
  }

  // MARK: - Title / subtitle

  /// The film or series name for the transport bar's info panel. The `PlayableItem`
  /// protocol doesn't carry a display name, so we recover it from the concrete type —
  /// the only place the name actually lives.
  var displayTitle: String? {
    if let deferred = playItem as? DeferredCardPlayback { return deferred.card.title }
    if let video = playItem as? ExternalVideo {
      return video.displayTitle.isEmpty ? nil : video.displayTitle
    }
    if let variant = playItem as? PlaybackVariant {
      // Concert / multi-video parts: show line + part title (KP-35). Empty here was the
      // blank macOS window title when Play handed the player a `PlaybackVariant`.
      let show = variant.movieTitle.trimmingCharacters(in: .whitespacesAndNewlines)
      let part = variant.name
      switch (show.isEmpty, part) {
      case (false, let part?):
        return part.caseInsensitiveCompare(show) == .orderedSame ? show : "\(show) — \(part)"
      case (false, nil):
        return show
      case (true, let part?):
        return part
      case (true, nil):
        return nil
      }
    }
    if let media = playItem as? MediaItem {
      let name = media.localizedTitle
      return name.isEmpty ? nil : name
    }
    if let download = playItem as? DownloadMeta {
      // A downloaded episode says what the same episode says played online: «1 сезон,
      // 1 серия: Name», not the bare series (Sasha 2026-12-07).
      if let line = download.episodeLabel, !line.isEmpty { return line }
      return download.localizedTitle.isEmpty ? nil : download.localizedTitle
    }
    if let channel = playItem as? TVChannel {
      return liveProgram?.displayTitle ?? (channel.title.isEmpty ? nil : channel.title)
    }
    if let episode = playItem as? Episode {
      // macOS window title / transport: S/E + name, not the bare series title (KP-35).
      let line = EpisodeText(season: episode.seasonNumber,
                             number: episode.number,
                             name: episode.displayName,
                             noun: .of(episode.mediaId))
        .formatted(.medium)
      if !line.isEmpty { return line }
      if let seriesTitle = episode.seriesTitle, !seriesTitle.isEmpty { return seriesTitle }
      return episode.fixedTitle
    }
    return nil
  }

}

#if os(iOS) || os(visionOS) || os(tvOS)

// MARK: - Now Playing metadata

/// `AVPlayerItem.externalMetadata` feeds the system player's info panel (tvOS), the
/// iOS 12.2+ system player / Control Center / lock screen, and AirPlay — everywhere but
/// macOS, which has no `externalMetadata` and carries the title on the window title bar
/// instead (see the customization-surface table in player-and-media.md).
///
/// **What goes in is decided elsewhere.** `PlaybackMediaContext` gathers the sources,
/// `MediaAggregator` merges them, `MediaContext` decides what an episode borrows from its
/// show, `PlayerInfo` projects that onto Apple's fields. This only stamps the result:
/// first with what kino.pub already told us, again as each enrichment answers.
@MainActor
extension PlayerManager {

  func configureExternalMetadata() {
    guard let item = player.currentItem else {
      Logger.app.warning("Info panel skipped: no current item when metadata was configured")
      return
    }
    metadataEnrichmentTask?.cancel()
    externalMetadataContext = nil
    externalMetadataArtwork = nil
    externalMetadataArtworkURL = nil
    externalMetadataArtworkRequested = nil
    // A channel is its name and nothing else. Its id is not a title's id, so asking the
    // title sources (or the progress store) about it would describe some other item.
    if watchMode == .live {
      item.externalMetadata = liveChannelMetadata()
#if os(tvOS)
      releaseContentTabs()
#endif
      return
    }
    let title = titleContext
    // Another source's film or episode is described as the title, not as its trailer.
    let isTrailer = watchMode == .trailer && externalTitle == nil
#if DEBUG
    if let delay = DebugLaunch.slowInfo {
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(delay))
        guard let self, self.player.currentItem === item else { return }
        self.stamp(PlaybackMediaContext.draft(playing: self.playItem, title: title, isTrailer: isTrailer),
                   on: item)
      }
      return
    }
#endif
    stamp(PlaybackMediaContext.draft(playing: playItem, title: title, isTrailer: isTrailer),
          on: item)
    enrichExternalMetadata(title: title, isTrailer: isTrailer, on: item)
  }

  /// The info panel of a live channel: its name as the title.
  private func liveChannelMetadata() -> [AVMetadataItem] {
    let name = (playItem as? TVChannel)?.title ?? ""
    guard !name.isEmpty else { return [] }
    func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
      let item = AVMutableMetadataItem()
      item.identifier = identifier
      item.value = value as NSString
      item.extendedLanguageTag = "und"
      return item
    }
    guard let program = liveProgram else { return [item(.commonIdentifierTitle, name)] }
    // The programme is the title, the channel and its hours the line under it.
    var items = [item(.commonIdentifierTitle, program.displayTitle),
                 item(.iTunesMetadataTrackSubTitle, liveSubtitle ?? name)]
    // The guide's synopsis fills Info's description, as a film's plot does.
    if let summary = program.summary {
      items.append(item(.commonIdentifierDescription, summary))
    }
#if os(tvOS)
    // The transport bar's live time span. Without it tvOS guesses the span from the
    // stream's own clock, and the times jump as the window slides. Public AVKit, tvOS only:
    // https://developer.apple.com/documentation/avkit/avkit-metadata-identifiers
    func date(_ identifier: String, _ value: Date) -> AVMetadataItem {
      let item = AVMutableMetadataItem()
      item.identifier = AVMetadataIdentifier(rawValue: identifier)
      item.value = value as NSDate
      item.extendedLanguageTag = "und"
      return item
    }
    items.append(date(AVKitMetadataIdentifierExactStartDate, program.start))
    items.append(date(AVKitMetadataIdentifierExactEndDate, program.stop))
#endif
    return items
  }

  private func stamp(_ draft: MediaContextDraft, on item: AVPlayerItem) {
    guard let context = MediaAggregator.merge(draft) else {
      Logger.app.warning("Info panel skipped: nothing is known about item \(self.playItem.id)")
#if os(tvOS)
      releaseContentTabs()
#endif
      return
    }
    externalMetadataContext = context
    attachCachedArtwork()
    restampExternalMetadata(on: item)
#if os(tvOS)
    releaseContentTabs()
#endif
#if os(tvOS)
    // Go to *Show* or *Movie* is the context's answer, so the buttons follow it.
    rebuildInfoViewActions()
#endif
    attachArtworkIfNeeded(to: item)
  }

  private func restampExternalMetadata(on item: AVPlayerItem) {
    guard let context = externalMetadataContext else { return }
    let info = PlayerInfo(context: context)
    var metadata = info.metadataItems()
    if let externalMetadataArtwork {
      metadata.append(externalMetadataArtwork)
    }
    item.externalMetadata = metadata
    // An unmapped genre still shows under the source's own name; the log is how the
    // genre table learns about it.
    let unmapped = context.genres.filter { !$0.isMapped }.map(\.id).joined(separator: ",")
    Logger.app.info(
      "Info panel stamped: title=\(info.title ?? "nil", privacy: .public) subtitle=\(info.subtitle ?? "nil", privacy: .public) genre=\(info.genre ?? "nil", privacy: .public) rating=\(info.contentRating ?? "nil", privacy: .public) date=\(info.creationDate ?? "nil", privacy: .public) items=\(metadata.count) unmappedGenres=\(unmapped, privacy: .public)"
    )
  }

  /// The lists a playback can start from (Continue Watching, search, bookmarks) carry a
  /// title and posters and nothing else, so a thin title is filled first from one light
  /// `nolinks` details call; then the enrichment sources are asked about the title, the
  /// season and the episode. Each answer re-stamps in place; the title never flickers.
  private func enrichExternalMetadata(title: MediaItem?, isTrailer: Bool, on item: AVPlayerItem) {
    let id = playItem.metadata.id
    let needsDetails = watchMode == .media && title?.plot.isEmpty != false
    metadataEnrichmentTask = Task { [weak self] in
      guard let self else { return }
      var title = title
      if needsDetails {
        do {
          title = try await self.contentService.fetchDetails(for: String(id),
                                                             excludeLinks: true).item
        } catch {
          guard !Task.isCancelled else { return }
          Logger.app.debug("Info panel details skipped: \(error.localizedDescription)")
        }
      }
      guard !Task.isCancelled else { return }
      let known = title
      let (draft, enrichment) = await MainActor.run {
        (PlaybackMediaContext.draft(playing: self.playItem, title: known, isTrailer: isTrailer),
         PlaybackMediaContext.enrichment(playing: self.playItem, title: known, isTrailer: isTrailer))
      }
      if needsDetails, known != nil {
        await MainActor.run {
          guard self.player.currentItem === item else { return }
          self.stamp(draft, on: item)
        }
      }
      guard let enrichment else { return }
      let enriched = await PlaybackMediaContext.enrich(draft, with: enrichment,
                                                       service: self.metadataService)
      guard !Task.isCancelled else { return }
      await MainActor.run {
        guard self.player.currentItem === item else { return }
        self.stamp(enriched, on: item)
        if let episode = self.playItem as? Episode, let name = self.externalMetadataContext?.item.title {
          EpisodeNames.shared.remember([.init(id: episode.id, supplied: episode.title, shown: name)])
        }
      }
    }
  }

  /// **The item this playback belongs to** — the film itself, or the series an episode
  /// came from. An `Episode` carries none of its parent's facts, so reading only
  /// `playItem as? MediaItem` left every series with a title, a "Season 2, Episode 5" line
  /// and an otherwise empty panel: no description, no genres, no artwork.
  ///
  /// The series is already on hand: the page the viewer came through cached it, which is
  /// the same snapshot `PlaybackSession` reads to decide which dub to open with.
  private var titleContext: MediaItem? {
    (playItem as? MediaItem)
      ?? (playItem as? ExternalVideo)?.title
      ?? AppContext.shared.localProgressStore.snapshot(for: playItem.metadata.id)
  }

  /// The same poster ladder as cards and Details (`PlayerInfoArtwork`). A JPEG or PNG
  /// already on disk is stamped before the panel draws; anything that has to be
  /// re-encoded follows from `attachArtworkIfNeeded`, off the main actor.
  private func attachCachedArtwork() {
    guard let context = externalMetadataContext else { return }
    let candidates = PlayerInfoArtwork.candidates(from: context, still: playingStills(in: context))
    guard let best = candidates.first else { return }
    if best != externalMetadataArtworkURL {
      externalMetadataArtworkURL = best
      externalMetadataArtwork = nil
    }
    guard externalMetadataArtwork == nil,
          let data = PlayerInfoArtwork.readyData(for: best) else { return }
    externalMetadataArtwork = PlayerInfo.artworkItem(data)
  }

  /// The frame of the episode on screen, exactly as its tile in the Episodes tab asks for it:
  /// the worker's still, then Кинопаб's own. The guides' still in `context` may be another
  /// frame, and the two tabs then show different pictures (Sasha, 2026-12-25).
  private func playingStills(in context: MediaContext) -> [URL] {
#if os(tvOS)
    let width = tabStillPixelWidth
#else
    let width = 1280
#endif
    if let video = externalTitle {
#if os(tvOS)
      let list = currentSourceEpisodes()
#else
      let list = SourceEpisodes(video: video)
#endif
      return list?.playingStills(pixelWidth: width) ?? []
    }
    guard let episode = playItem as? Episode else { return [] }
    let title = titleContext
    let thumbnail = episode.thumbnail.isEmpty ? nil : episode.thumbnail
#if os(tvOS)
    let guideStill = episodesMatchedSchedule[episode.number]?.still
#else
    let guideStill = context.item.artwork.still
#endif
    let season = title.flatMap { KinoPubMediaMapping.seasonContaining(episode, in: $0)?.number } ?? episode.seasonNumber
    let still = season.flatMap {
      metadataService.images.episodeStill(kinopubID: title?.id ?? episode.metadata.id, imdb: title?.imdb, season: $0,
                                          episode: episode.number, pixelWidth: width, kinopubThumb: thumbnail,
                                          tmdbStill: guideStill)
    }
    return [still, thumbnail.flatMap(URL.init(string:))].compactMap { $0 }
  }

#if os(tvOS)
  /// The Episodes tab learned more about its stills: Info's picture follows.
  private func refreshPlayingStill() {
    guard let item = player.currentItem, externalMetadataContext != nil else { return }
    let shown = externalMetadataArtworkURL
    attachCachedArtwork()
    if externalMetadataArtworkURL != shown, externalMetadataArtwork != nil { restampExternalMetadata(on: item) }
    attachArtworkIfNeeded(to: item)
  }
#endif

  /// Downloads the best picture the context offers — and again only when a later stamp
  /// offers a better one, such as TMDB's still for an episode kino.pub had no frame for.
  private func attachArtworkIfNeeded(to item: AVPlayerItem) {
    guard let context = externalMetadataContext else { return }
    let candidates = PlayerInfoArtwork.candidates(from: context, still: playingStills(in: context))
    guard let best = candidates.first else { return }
    if best != externalMetadataArtworkURL {
      externalMetadataArtworkURL = best
      externalMetadataArtwork = nil
    }
    guard externalMetadataArtwork == nil, externalMetadataArtworkRequested != best else { return }
    externalMetadataArtworkRequested = best
    Task { [weak self] in
      await self?.attachArtwork(from: candidates, to: item)
    }
  }

  /// Walks the candidates until one loads, through the artwork pipeline (WebP → JPEG).
  private func attachArtwork(from candidates: [URL], to item: AVPlayerItem) async {
    let wanted = candidates.first
    for url in candidates {
      guard let data = await PlayerInfoArtwork.imageData(for: url), !data.isEmpty else {
        Logger.app.debug("Player artwork skipped: \(url.absoluteString, privacy: .public)")
        continue
      }
      let artwork = PlayerInfo.artworkItem(data)
      await MainActor.run {
        // The stream may have been left, or a better picture asked for, meanwhile.
        guard self.player.currentItem === item,
              self.externalMetadataArtworkURL == wanted else { return }
        self.externalMetadataArtwork = artwork
        self.restampExternalMetadata(on: item)
      }
      return
    }
  }
}

#endif

// MARK: - Track selection

/// **The tracks are chosen the same way on every platform**, and rendered by the system
/// player on every platform too. tvOS keeps its sidecar overlay and transport-bar menu
/// compiled — parked behind `FeatureFlags.tvOSSidecarSubtitles` for the dual-subtitle
/// stage they were built for.
@MainActor
extension PlayerManager {

  // MARK: Audio

  /// AVFoundation's own default is "first rendition in the system language", which on a
  /// kino.pub HLS stream lands on an arbitrary Russian dub. We wait for the renditions to
  /// publish, then pick a good one — or the user's remembered pick — instead.
  ///
  /// **On every platform.** This was tvOS-only, which left the iPhone and the Mac with
  /// whatever the master marked `DEFAULT` and a per-season memory that never applied.
  private func configureDefaultAudioWhenReady() {
    guard playsTitle, let item = player.currentItem else { return }
    if item.status == .readyToPlay {
      applyAudibleGroup(from: item)
      return
    }
    audioReadyObservation?.invalidate()
    let generation = selectionGeneration
    audioReadyObservation = item.observe(\.status, options: [.new]) { @Sendable [weak self] item, _ in
      guard item.status == .readyToPlay else { return }
      DispatchQueue.main.async {
        // Invalidating the observation does not cancel a block already queued.
        guard let self, self.selectionGeneration == generation else { return }
        self.applyAudibleGroup(from: item)
      }
    }
  }

  private func applyAudibleGroup(from item: AVPlayerItem) {
    guard audibleGroup == nil else { return }
    let generation = selectionGeneration
    Task { @MainActor in
      guard self.audibleGroup == nil else { return }
      guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else {
        // No audio renditions to choose among: the subtitles kept while the item loaded
        // still have to be applied now that it is ready.
        guard self.selectionGeneration == generation else { return }
        self.applyPendingLegibleGroup(on: item)
        return
      }
      // Before anything ranks or logs a dub by name.
      await RenditionNames.load(group)
      // The awaits outlive a stream that was replaced meanwhile.
      guard self.player.currentItem === item,
            self.selectionGeneration == generation,
            self.audibleGroup == nil else { return }
      self.audibleGroup = group
      self.downloadedAudio = self.playItem is DownloadMeta ? self.playableOptions(in: group, of: item) : nil

      if !self.didChooseDefaultAudio {
        self.didChooseDefaultAudio = true
        let menu = self.audioMenu(from: group)
        // What this episode offered, recorded whether or not anything is chosen: a dub
        // that shows up later is only distinguishable from one being declined if we know
        // which menus have already been seen.
        self.trackPreferences.noteMenu(menu, in: self.trackScopes)

        let refreshed = self.refreshPlan(audioMenu: menu)
        // The dub is decided; AC-3 or AAC of it is the output's question.
        let opened = refreshed.decision.audio.map { DolbyPreference.track(for: $0, in: menu) }
        self.openedAudioRow = opened
        let chosen = opened.flatMap { self.option(for: $0, in: group) }
        if let chosen {
          item.select(chosen, in: group)
        }
        self.audioPicks.request(chosen.flatMap { self.audioSignature(for: $0, in: group) })
        self.logAudioMenu(group, chosen: chosen, decision: refreshed.decision)
        // The subtitles may have been decided before the dub was — the legible group often
        // loads first — and "with foreign audio" depends on which dub won. This is the
        // item's first apply (a pick from before a reload is in the ledger, which the plan
        // reads), so it does not wait on `latestPick`.
        self.applyPendingLegibleGroup(on: item)
      }
#if os(tvOS)
      // The transport-bar checkmarks are tvOS chrome; the selection above is not.
      self.rebuildTransportBarMenus()
#endif
    }
  }

  /// How the renditions in front of the player are named: ours when the master went
  /// through the relabelling loader, the CDN's otherwise.
  /// The relabel ran only with the flag on: a master that goes through the loader just for
  /// external subtitles keeps the names it was delivered with.
  private var isMasterRelabeled: Bool {
    masterLoader?.audioRelabeled ?? false
  }

  /// What the master loader does to the track names for the next item: the full rewrite,
  /// the audio and subtitle names alone (`FeatureFlags.namesStreamAudioTracks`, on), or nothing — also
  /// nothing while AirPlay video is the route (`airPlayNeedsPlainMaster`).
  private var trackRelabel: HLSMasterResourceLoader.Relabel {
    if FeatureFlags.rewritesStreamTrackMenus { return .full }
    if FeatureFlags.namesStreamAudioTracks { return .names }
    return .none
  }

  private var renditionNaming: AudioRenditions.Naming {
    isMasterRelabeled ? .apiLabels : .asDelivered
  }

  /// Matching rules and their reasons live in `AudioRenditions`, where they are covered by
  /// tests that need no asset.
  private func option(for track: AudioTrackInfo,
                      in group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
    AudioRenditions.rendition(for: track, in: group.options, apiTracks: apiAudioTracks,
                              naming: renditionNaming)
  }

  private func audioSignature(for option: AVMediaSelectionOption,
                              in group: AVMediaSelectionGroup) -> AudioTrackSignature? {
    guard let index = group.options.firstIndex(where: { $0 == option }) else { return nil }
    return AudioRenditions.signature(forRenditionAt: index, in: group.options,
                                     apiTracks: apiAudioTracks, naming: renditionNaming)
  }

  /// The audio track showing right now, whether we auto-picked it or the user chose it in
  /// the system picker. Read off the item's live selection rather than tracked by us.
  private var currentAudioOption: AVMediaSelectionOption? {
    guard let item = player.currentItem, let group = audibleGroup else { return nil }
    return item.currentMediaSelection.selectedMediaOption(in: group)
  }

  private var currentAudioSignature: AudioTrackSignature? {
    guard let option = currentAudioOption, let group = audibleGroup else { return nil }
    return audioSignature(for: option, in: group)
  }

  /// What the episode opened with, counted as a play once it has been watched long enough.
  /// A pick of the viewer's own is not counted here — `noteViewerPicks` records it the
  /// moment it is made.
  ///
  /// **Weight is episodes watched, not picker opens**, so nothing is written until the
  /// episode passes the same floor Continue Watching uses to admit a card — a title
  /// sampled for a minute has not taught us anything. Switching dubs mid-episode writes
  /// the new one too; one episode can therefore contribute a unit to two dubs, which
  /// costs a little precision and keeps the switch meaningful for the next episode.
  func persistAudioSelectionIfNeeded(at position: TimeInterval) {
    guard playsTitle,
          position >= WatchProgress.enterContinueWatchingSeconds,
          let option = currentAudioOption,
          let group = audibleGroup else { return }
    let scopes = trackScopes
    guard !scopes.isEmpty,
          let signature = audioSignature(for: option, in: group),
          signature != recordedAudioSignature else { return }
    // A stand-in the episode opened with because the remembered studio was missing is not
    // a habit: counted as a play, it ranked level with the real dub and, being newer, ahead
    // of it (Dexter: Resurrection S2E8, 2026-12-21). The viewer's own pick of it still
    // counts — `viewerPicked` writes that one.
    if plan.decision.audioReason == .rememberedLanguage, audioPicks.latestPick == nil { return }
    // Nothing to choose from teaches nothing: a soap4.me copy carries the original alone,
    // and its plays filed Korean under the kino.pub title, which then opened its own copy
    // of «Надежда» in Korean over the Russian dubs (Sasha, 2026-12-21).
    guard group.options.count > 1 else { return }
    recordedAudioSignature = signature
    trackPreferences.recordAudio(signature, in: scopes)
  }


  // MARK: Subtitles the system player renders

  /// Carry the resolver's subtitle answer to the master's own renditions, and remember the
  /// group so a later pick can be read back.
  ///
  /// `nil` selects nothing, which is what a remembered "off" means and also the honest
  /// answer when this master carries no rendition of the decided language.
  func applyLegibleGroup(from item: AVPlayerItem, group: AVMediaSelectionGroup) {
    awaitsFirstFrameForSubtitles = false
    legibleGroup = group
    let options = playableOptions(in: group, of: item)
    legibleOptions = options
    guard playsTitle else {
      item.select(nil, in: group)
      return
    }
    // The master's renditions are the menu, not the API's list, which can be short or
    // empty (`SubtitleRenditions.catalog`). Decided again from them — with the audio menu
    // the dub was chosen from, when it is known already.
    let fromMaster = SubtitleRenditions.catalog(options)
    if fromMaster.count != subtitleTracks.count {
      Logger.app.info(
        "tracks · subtitles item=\(self.playItem.id) api=\(self.subtitleTracks.count) master=\(fromMaster.count) — deciding from the master"
      )
    }
    subtitleTracks = fromMaster
    let searchIndices = Set(options.indices.filter { isSubtitleSearch(options[$0]) })
    let dialogueLanguages = Set(fromMaster.filter { !$0.isForced && !searchIndices.contains($0.index) }
      .map { SubtitleTracks.languageKey($0.lang) })
    // Searching again for a language the stream carries is a deliberate menu action.
    let automaticTracks = fromMaster.filter {
      !searchIndices.contains($0.index) || !dialogueLanguages.contains(SubtitleTracks.languageKey($0.lang))
    }
    primaryTrack = refreshPlan(audioMenu: audibleGroup.map { audioMenu(from: $0) },
                               subtitleMenu: automaticTracks).decision.subtitle
    let match = primaryTrack.flatMap {
      SubtitleRenditions.renditionIndex(for: $0, among: subtitleTracks, in: options)
    }
    if primaryTrack != nil, match == nil {
      Logger.app.debug("No rendition for the decided subtitle track; opening without subtitles")
    }
    awaitsFirstFrameForSubtitles = !sawFirstFrame && (match.map(searchIndices.contains) ?? false)
    let index = awaitsFirstFrameForSubtitles ? nil : match
    item.select(index.map { options[$0] }, in: group)
    subtitlePicks.request(index.flatMap {
      SubtitleRenditions.track(forRenditionAt: $0, among: options, in: subtitleTracks)
    }.map(SubtitleChoiceSignature.init) ?? .off)
    logSubtitleMenu(group, chosenIndex: index.flatMap { chosen in
      group.options.firstIndex { $0 === options[chosen] }
    })
  }

  private func isSubtitleSearch(_ option: AVMediaSelectionOption) -> Bool {
    guard masterLoader != nil else { return false }
    let language = SubtitleTracks.languageKey(option.renditionLanguageCode)
    return option.kinopubTrackName == ExternalSubtitleInjection.searchName(for: language)
  }

  func externalSubtitleUnavailable(token: String, language: String) {
    guard let loader = masterLoader, let item = player.currentItem, let group = legibleGroup,
          let option = item.currentMediaSelection.selectedMediaOption(in: group),
          SubtitleTracks.languageKey(option.renditionLanguageCode) == language,
          loader.matchesInjectedSubtitle(option.kinopubTrackName, language: language, token: token) else { return }
    subtitlePicks.picked(.off)
    subtitlePicks.request(.off)
    item.select(nil, in: group)
    primaryTrack = nil
#if os(tvOS)
    TVCornerToast.shared.show(systemImage: "captions.bubble", message: "Subtitles unavailable".localized)
#endif
  }

  /// **A download plays only what was downloaded.** The master inside a `.movpkg` still
  /// lists every rendition the stream had, and selecting one that is not on disk does
  /// nothing visible: the menu reads Off while AVFoundation falls back to the forced
  /// track of the dub (Russian signage over a film, 2026-11-16). On a download the
  /// choice is made among `AVAssetCache`'s options; a stream from the network keeps all.
  private func playableOptions(in group: AVMediaSelectionGroup,
                               of item: AVPlayerItem) -> [AVMediaSelectionOption] {
    guard let cache = (item.asset as? AVURLAsset)?.assetCache else { return group.options }
    let cached = cache.mediaSelectionOptions(in: group)
    guard !cached.isEmpty else { return group.options }
    // Keep the group's order, which is what the menu and the logs count by.
    return group.options.filter { option in cached.contains { $0 == option } }
  }

  // MARK: What the menus hold

  /// Both menus as AVFoundation hands them over, one line per option — what the system
  /// picker is built from, what each option paired with, and which one we selected. The
  /// check for `FeatureFlags.rewritesStreamTrackMenus`: whether the CDN's master lists a
  /// dub once per quality, and how AVKit names what the CDN wrote. `.public` because a
  /// TestFlight build on a TV is where this gets read, and track names are not private.
  private func logAudioMenu(_ group: AVMediaSelectionGroup,
                            chosen: AVMediaSelectionOption?,
                            decision: TrackDecision) {
    let options = group.options
    let paired = apiAudioTracks.isEmpty
      ? [AudioTrackInfo?](repeating: nil, count: options.count)
      : AudioRenditions.pairing(options, apiTracks: apiAudioTracks, naming: renditionNaming)
    let naming = isMasterRelabeled ? "relabelled" : "as delivered"
    let picked = chosen.flatMap { option in options.firstIndex { $0 === option } }.map { "#\($0)" } ?? "none"
    Logger.app.info(
      "tracks · audio item=\(self.playItem.id) master=\(naming, privacy: .public) api=\(self.apiAudioTracks.count) options=\(options.count) picked=\(picked, privacy: .public) reason=\(decision.audioReason.rawValue, privacy: .public)"
    )
    for (index, option) in options.enumerated() {
      let row = paired[index].map(AudioTracks.baseLabel) ?? "—"
      Logger.app.info(
        "tracks · audio #\(index) name=\"\(option.kinopubTrackName, privacy: .public)\" display=\"\(option.displayName, privacy: .public)\" lang=\(option.renditionLanguageCode, privacy: .public) ↔ \(row, privacy: .public)"
      )
    }
  }

  private func logSubtitleMenu(_ group: AVMediaSelectionGroup, chosenIndex: Int?) {
    let picked = chosenIndex.map { "#\($0)" } ?? "none"
    Logger.app.info(
      "tracks · subtitles item=\(self.playItem.id) options=\(group.options.count) picked=\(picked, privacy: .public) decided=\(self.primaryTrack?.displayName ?? "off", privacy: .public) reason=\(self.plan.decision.subtitleReason.rawValue, privacy: .public) mode=\(PlaybackLanguagePreferences.subtitleMode.rawValue, privacy: .public)"
    )
    for (index, option) in group.options.enumerated() {
      Logger.app.info(
        "tracks · subtitles #\(index) name=\"\(option.kinopubTrackName, privacy: .public)\" display=\"\(option.displayName, privacy: .public)\" lang=\(option.renditionLanguageCode, privacy: .public) forced=\(option.isForcedRendition) sdh=\(option.isCaptioningRendition)"
      )
    }
  }

  /// The subtitle the system player shows now, in our terms. `nil` when there is nothing
  /// to read: an item that offered no subtitles (it teaches nothing), the sidecar mode
  /// (its pick is recorded in our own menu), or a rendition we cannot name.
  private var currentSubtitleSignature: SubtitleChoiceSignature? {
#if os(tvOS)
    if FeatureFlags.tvOSSidecarSubtitles { return nil }
#endif
    guard !subtitleTracks.isEmpty,
          let item = player.currentItem,
          let group = legibleGroup else { return nil }
    let options = legibleOptions.isEmpty ? group.options : legibleOptions
    guard let selected = item.currentMediaSelection.selectedMediaOption(in: group) else {
      return .off
    }
    // `==` (isEqual), not identity: each load of the group hands out new option objects,
    // and a download's options come from its asset cache.
    guard let index = options.firstIndex(where: { $0 == selected }),
          let track = SubtitleRenditions.track(forRenditionAt: index,
                                               among: options,
                                               in: subtitleTracks) else { return nil }
    return SubtitleChoiceSignature(track)
  }

  // MARK: The viewer's own picks

  private func observeMediaSelection(of item: AVPlayerItem) {
    if let mediaSelectionObserver {
      NotificationCenter.default.removeObserver(mediaSelectionObserver)
    }
    mediaSelectionObserver = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.noteViewerPicks()
      }
    }
  }

  /// **A pick in the system menu is what the next episode opens with.** Whatever the
  /// player shows that is not what it opened with — and not the pick already written — is
  /// the viewer's choice, recorded at once as one (`TrackPreferenceLedger.audioLadder`).
  ///
  /// Called from the selection-change notification, from the tick as a fallback, and on
  /// tear-down, so a pick made seconds before *Episodes* or Up Next still counts.
  func noteViewerPicks(settling: Bool = false) {
    // While the item loads, AVFoundation selects and drops renditions by itself, with
    // automatic criteria off or not; none of that is the viewer.
    guard playsTitle, player.currentItem?.status == .readyToPlay else { return }
    if returnToDownloadedAudio() { return }
    if let pick = audioPicks.observe(currentAudioSignature, settling: settling) {
      viewerPicked(audio: pick)
    }
    noteDolbyChoice()
    if let pick = subtitlePicks.observe(currentSubtitleSignature, settling: settling) {
      viewerPicked(subtitle: pick)
    }
  }

  /// The same dub in its other codec is no new dub, so the history has nothing to write; that
  /// this device is better off without AC-3, or with it again, is kept apart.
  private func noteDolbyChoice() {
    guard audioPicks.isSettled, let opened = openedAudioRow, let group = audibleGroup,
          let option = currentAudioOption,
          let index = group.options.firstIndex(where: { $0 == option }),
          let row = AudioRenditions.pairing(group.options, apiTracks: apiAudioTracks, naming: renditionNaming)[index] else { return }
    if row == opened {
      sawOpenedAudioRow = true
      return
    }
    guard sawOpenedAudioRow else { return }
    openedAudioRow = row
    guard let avoids = DolbyTwin.avoidsDolby(after: opened, picked: row) else { return }
    DolbyPreference.avoidsDolby = avoids
    Logger.app.notice("tracks · the viewer picked \(avoids ? "AAC over AC-3" : "AC-3 over AAC", privacy: .public)")
  }

  /// The system's menu may list every dub of the stream a download was made from. One that
  /// is not on disk stops the picture without an error, so the choice goes back to one that is.
  private func returnToDownloadedAudio() -> Bool {
    guard let downloadedAudio, let item = player.currentItem, let group = audibleGroup,
          let selected = item.currentMediaSelection.selectedMediaOption(in: group),
          !downloadedAudio.contains(where: { $0 == selected }) else { return false }
    let decided = plan.decision.audio.flatMap { option(for: $0, in: group) }
    guard let kept = downloadedAudio.first(where: { $0 == decided }) ?? downloadedAudio.first else { return false }
    Logger.app.info("tracks · the picked audio is not in the download, back to the one that is")
    item.select(kept, in: group)
    return true
  }

  /// Written to every scope at once, and it also stands for this playback's one play, so
  /// the tick does not count it again.
  func viewerPicked(audio signature: AudioTrackSignature) {
    let scopes = trackScopes
    guard !scopes.isEmpty else { return }
    audioPicks.picked(signature)
    recordedAudioSignature = signature
    trackPreferences.recordAudio(signature, in: scopes, picked: true)
    Logger.app.info("tracks · picked audio item=\(self.playItem.id) \(signature.displayLabel, privacy: .public)")
    // Switching from the dub to the original is when "with foreign audio" should bring
    // the subtitles up — unless the viewer already chose subtitles in this playback.
    if let item = player.currentItem {
      redecideSubtitlesAfterAudio(on: item)
    }
  }

  /// The legible group kept while the item loaded (`pinMediaSelection`), applied now that
  /// it is ready.
  private func applyPendingLegibleGroup(on item: AVPlayerItem) {
    guard playsTitle, player.currentItem === item, let group = legibleGroup else { return }
#if os(tvOS)
    if FeatureFlags.tvOSSidecarSubtitles { return }
#endif
    applyLegibleGroup(from: item, group: group)
  }

  /// Apply the subtitle decision again now that the dub is known, as long as the viewer
  /// has not picked subtitles themselves in this playback (their pick always stands).
  private func redecideSubtitlesAfterAudio(on item: AVPlayerItem) {
    guard playsTitle,
          player.currentItem === item,
          subtitlePicks.latestPick == nil,
          let group = legibleGroup else { return }
#if os(tvOS)
    if FeatureFlags.tvOSSidecarSubtitles { return }
#endif
    applyLegibleGroup(from: item, group: group)
  }

  func viewerPicked(subtitle signature: SubtitleChoiceSignature) {
    let scopes = trackScopes
    guard !scopes.isEmpty else { return }
    subtitlePicks.picked(signature)
    recordedSubtitleSignature = signature
    trackPreferences.recordSubtitle(signature, in: scopes, picked: true)
    Logger.app.info("tracks · picked subtitles item=\(self.playItem.id) \(signature.displayLabel, privacy: .public)")
  }
}

#if os(tvOS)

// MARK: - tvOS transport bar

@MainActor
extension PlayerManager {

  /// Hand the system player screen everything it needs: the title/subtitle for the info
  /// panel. Called from the `UIViewControllerRepresentable` once AVKit has made the
  /// controller.
  func attach(to controller: AVPlayerViewController) {
    playerViewController = controller
    // Assume chrome is up until the transport-bar delegate says otherwise — auto-Skip
    // must not fire before Skip itself can be on screen.
    transportBarVisible = true
    transportMenuActive = false
    skipCountdownSuspended = true
    // A trailer's Info shows its running time, which says nothing useful about the title
    // and reads as the film's own length. AVKit has no switch for that one line, so the
    // Info panel goes for trailers (Sasha, 2026-11-03) until there is a way to hide it;
    // Settings > Diagnostics «Info panel on trailers» brings it back.
    controller.playbackControlsIncludeInfoViews =
      playsTitle || watchMode == .live || FeatureFlags.trailerInfoPanel
    configureExternalMetadata()
    if FeatureFlags.tvOSSidecarSubtitles {
      hideSystemSubtitlePicker(on: controller)
    }
    if player.currentItem != nil {
      configureDefaultAudioWhenReady()
    }
    rebuildTransportBarMenus()
    rebuildInfoViewActions()
    rebuildContentTabs()
  }

  /// The HLS legible group makes AVKit draw its own Subtitles control, so in sidecar mode
  /// the transport bar would show two — ours (dual tracks + sidecar SRT) and the system's.
  /// Emptying the allowed-languages list removes the system one. Only called with
  /// `FeatureFlags.tvOSSidecarSubtitles` on; off, the system picker is the picker.
  private func hideSystemSubtitlePicker(on controller: AVPlayerViewController) {
    controller.allowedSubtitleOptionLanguages = []
  }

  // MARK: Menus

  /// The dual-subtitle menu — parked with the rest of the sidecar machinery: with
  /// `FeatureFlags.tvOSSidecarSubtitles` off there is no custom menu, and the system's
  /// own Subtitles control is the only one.
  ///
  /// `UIMenu` is immutable, so tracking the current pick means handing AVKit a
  /// freshly-built array every time anything changes.
  func rebuildTransportBarMenus() {
    guard let controller = playerViewController else { return }
    var items: [UIMenuElement] = []
    items += playerChoices.map(choiceMenu)
    if FeatureFlags.tvOSSidecarSubtitles, let subtitles = subtitlesMenu() { items.append(subtitles) }
    controller.transportBarCustomMenuItems = items
  }

  /// The file, the quality and the voice of a server's stream, a button each. The stream
  /// carries one voice, so AVKit's own Audio list has nothing to choose; its button stays
  /// beside ours with the waveform, hence another symbol here.
  private func choiceMenu(_ item: PlayerChoice) -> UIMenu {
    UIMenu(title: item.kind.title, image: UIImage(systemName: item.kind.symbol), options: .singleSelection,
           children: item.choice.all.map { option in
             UIAction(title: option.title, state: option.id == item.choice.current ? .on : .off) { [weak self] _ in
               self?.pick(option.id, of: item.kind)
             }
           })
  }

  private func subtitlesMenu() -> UIMenu? {
    guard canChooseSubtitles else { return nil }
    let first = UIMenu(title: "First subtitles".localized,
                       options: .singleSelection,
                       children: subtitleActions(current: primaryTrack) { [weak self] track in
                         self?.select(primary: track)
                       })
    let second = UIMenu(title: "Second subtitles".localized,
                        options: .singleSelection,
                        children: subtitleActions(current: secondaryTrack) { [weak self] track in
                          self?.select(secondary: track)
                        })
    return UIMenu(title: "Subtitles".localized,
                  image: UIImage(systemName: "captions.bubble"),
                  children: [first, second])
  }

  private func subtitleActions(current: SubtitleTrack?,
                               pick: @escaping @MainActor (SubtitleTrack?) -> Void) -> [UIAction] {
    let off = UIAction(title: "Off".localized,
                       state: current == nil ? .on : .off) { _ in pick(nil) }
    let tracks = subtitleTracks.map { track in
      UIAction(title: track.displayName,
               state: current == track ? .on : .off) { _ in pick(track) }
    }
    return [off] + tracks
  }

}

#endif

#if os(tvOS)

// MARK: - Up Next (system content proposal)

@MainActor
extension PlayerManager {

  /// System Up Next: near the credits AVKit presents its own panel offering the next
  /// episode — title, the episode's still, a countdown. Accepting it is answered by the
  /// player controller's delegate (`TVVideoPlayer`), which swaps the stream in place;
  /// rejecting pops the player. No `AVContentProposalViewController` of ours — the
  /// stock panel draws everything.
  ///
  /// Only installed when Settings would auto-play (`PlaybackEnd`); a movie, a season
  /// finale (unless "continue to next season" is on), or auto-play off means no
  /// proposal — the stream ending dismisses instead.
  func installNextEpisodeProposal(on item: AVPlayerItem) {
    guard watchMode == .media else { return }
    guard case .playNext(let next) = endAction() else { return }
    pendingNextEpisode = next
    rebuildContentTabs()

    // Credits that run to the end, when the skip times know them, get a Skip that waits for
    // a press and goes to the next episode; no panel then, so no countdown switches the
    // episode by itself (Sasha, 2026-12-21; on 2026-11-10 the panel came at their start).
    // The stream's own end still follows `PlaybackEnd`.
    guard !closingCreditsKnown else {
      item.nextContentProposal = nil
      return
    }

    // The panel appears near the credits (`upNextLeadTime`) — later than the point the
    // episode already counts as watched. An unknown runtime leaves the API default: the
    // very end of the item.
    let duration = Double((playItem as? Episode)?.duration ?? 0)
    let transition: CMTime
    if duration > 0 {
      transition = CMTime(seconds: duration - WatchProgress.upNextLeadTime(forDuration: duration),
                          preferredTimescale: 600)
    } else {
      transition = .indefinite
    }

    let copy = EpisodeSpoilers.upNext(
      episode: next,
      name: next.title,
      episodeStill: next.thumbnail,
      seriesArtwork: titleContext?.posters.wideURL,
      seasonCount: titleContext?.seasons?.count,
      seriesTitle: next.seriesTitle)
    let title = copy.proposalTitle
    let imageURL = copy.imageURL

    Task { [weak self, player] in
      // The still rides along when it loads in time; the panel must not wait on it.
      // Settings › Spoilers: an unwatched next episode has no frame here.
      var image: UIImage?
      if let imageURL,
         let (data, _) = try? await URLSession.shared.data(from: imageURL) {
        image = UIImage(data: data)
      }
      let proposal = AVContentProposal(contentTimeForTransition: transition,
                                       title: title,
                                       previewImage: image)
      // A visible countdown then auto-accept, as the stock kino.pub app behaves.
      proposal.automaticAcceptanceInterval = 10
      // The stream may have ended (or been replaced) while the still was loading, or the
      // closing credits may have become known and taken over.
      guard player.currentItem === item, self?.closingCreditsKnown == false else { return }
      item.nextContentProposal = proposal
    }
  }

  /// Whether the skip times know credits that close this episode.
  private var closingCreditsKnown: Bool {
    skipSegments.flatMap {
      PlaybackSkip.closingCreditsStart(in: $0, durationSeconds: skipDurationSeconds)
    } != nil
  }
}

// MARK: - Tab platter

/// The platter under the player's tile tabs, matched to the one AVKit draws under Info.
///
/// **Apple API limitation:** AVKit reads none of this out — the Info platter's frame and
/// corners were measured off simulator shots: 1760 wide on the strip's margins, corners
/// ≈ 46 pt. Re-measure on the next SDK.
enum PlayerTabPlatter {
  static let cornerRadius: CGFloat = 46
  /// The panel is as tall as its tallest tab, and Info lays its own platter out in it: at
  /// this height Info's platter and ours coincide, 14 pt under the tab's top and 250 pt
  /// tall, and the strip stands still between the three tabs (tvOS 27.2 and 26.5, 2026-10-21).
  static let height: CGFloat = 263
  static let top: CGFloat = 14
  static let platterHeight: CGFloat = 250
  /// The same air on every side of the tiles, and half the page's gutter between them
  /// (Sasha, 2026-10-21). With no line under the tiles, the tile is the platter less that
  /// air above and below; past the side inset a scrolled rail shows `inset − spacing` of
  /// the tile before, and the row runs on past the trailing edge.
  static let inset: CGFloat = 40
  static let spacing: CGFloat = TVHIGGrid.gutter / 2
  static var tileRun: TVUIKitMediaItemRail.TileRun {
    .init(height: platterHeight - inset * 2, spacing: spacing, inset: inset)
  }
  /// Programme cards, picture and words, as tall as Info's platter and on the page's margins.
  static var cardRun: TVUIKitMediaItemRail.TileRun {
    .init(height: platterHeight, spacing: TVHIGGrid.gutter, inset: TVHIGGrid.sideInset, textHeight: 72)
  }
}

/// The tab `railTab` builds: the platter, and the rail centred on it. UIKit, not a SwiftUI
/// stack: the rail is `TVUIKitMediaItemRailController` as a child, not a hosted representable
/// (that sandwich sized itself to its row — a title's bottom gap included — and SwiftUI
/// centred that taller row in the frame, so the stills sat on the platter's top edge).
///
/// One fixed `preferredContentSize`, never derived from content: AVKit re-measures a tab
/// each time it shows it, and a hosted tab grew on every re-entry (`PlayerUpNextTabUITests`).
final class PlayerRailTab: UIViewController {

  /// How the tiles sit in the tab (`FeatureFlags.playerTabsPlatter`, an experiment).
  enum Style {
    /// On a glass platter matched to Info's, the same air all round (`PlayerTabPlatter.tileRun`).
    case platter
    /// Home's still row as it is, over the video: edge to edge across the screen, its
    /// first tile on the page margin — which is the tab strip's — four columns, the page
    /// gutter, no line under the tiles, no platter. The tile before the one the row opens on
    /// shows in the margin, as do the ones after the last that fits, the way the Apple TV
    /// app's own Chapters and Continue Watching run to the screen's edges (Sasha, 2026-10-21).
    case open
    /// `.open`'s row of cards that carry their own words (`PlayerTabPlatter.cardRun`).
    case cards

    static var current: Style { FeatureFlags.playerTabsPlatter ? .platter : .open }
  }

  /// Home's still row (`MainView.stillColumns`) — the same tiles, on the same margin.
  static let openColumns = 4
  static var openSideInset: CGFloat { TVHIGGrid.sideInset }

  /// Pixel width for `/img/thumbnail?w=`, the same density class the tab draws.
  static func episodeStillPixelWidth(scale: CGFloat) -> Int {
    let points: Double
    switch Style.current {
    case .platter:
      points = Double(PlayerTabPlatter.tileRun.height * 16 / 9)
    case .open, .cards:
      points = Double(TVHIGGrid.resolve(columns: openColumns,
                                        contentWidth: TVHIGGrid.referenceContentWidth).cardWidth)
    }
    return TitleImageRoute.episodeStillPixelWidth(points: points, scale: Double(scale))
  }

  private let style: Style
  private let platter = UIHostingController(rootView: AnyView(Color.clear.piraticPlayerGlass(
    in: RoundedRectangle(cornerRadius: PlayerTabPlatter.cornerRadius, style: .continuous))))
  private let rail: TVUIKitMediaItemRailController
  /// The same tiles with what the clock has moved on: a channel's programmes.
  private let itemsNow: (() -> [TVUIKitMediaItem])?
  private var clock: Task<Void, Never>?
  private var railTop: NSLayoutConstraint?
  private var railHeight: NSLayoutConstraint?
  private var railLeading: NSLayoutConstraint?
  private var railTrailing: NSLayoutConstraint?

  init(rail: TVUIKitMediaItemRailController, style: Style,
       itemsNow: (() -> [TVUIKitMediaItem])? = nil) {
    self.style = style
    self.rail = rail
    self.itemsNow = itemsNow
    super.init(nibName: nil, bundle: nil)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    guard let itemsNow else { return }
    clock?.cancel()
    clock = Task { [weak self] in
      while !Task.isCancelled {
        self?.rail.refresh(items: itemsNow())
        try? await Task.sleep(for: .seconds(60))
      }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    clock?.cancel()
    clock = nil
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var preferredContentSize: CGSize {
    get { CGSize(width: 0, height: PlayerTabPlatter.height) }
    set {}
  }

  /// The platter: Info's frame inside the tab, and the shape that clips the rail — a tile
  /// scrolled past the side shows a sliver.
  private let box = UIView()

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    box.translatesAutoresizingMaskIntoConstraints = false
    box.layer.cornerRadius = style == .platter ? PlayerTabPlatter.cornerRadius : 0
    box.layer.cornerCurve = .continuous
    // `.open` runs past the tab's sides, to the screen's.
    box.clipsToBounds = style == .platter
    view.clipsToBounds = style == .platter
    view.addSubview(box)
    let children: [UIViewController] = style == .platter ? [platter, rail] : [rail]
    for child in children {
      addChild(child)
      child.view.translatesAutoresizingMaskIntoConstraints = false
      child.view.backgroundColor = .clear
      box.addSubview(child.view)
      child.didMove(toParent: self)
    }
    platter.sizingOptions = []
    // The panel reaches into the screen's bottom safe area; hosted content left it out and
    // the glass stopped 10 pt short of Info's.
    platter.safeAreaRegions = []
    rail.view.insetsLayoutMarginsFromSafeArea = false
    let top = rail.view.topAnchor.constraint(equalTo: box.topAnchor)
    let height = rail.view.heightAnchor.constraint(equalToConstant: 1)
    let leading = rail.view.leadingAnchor.constraint(equalTo: box.leadingAnchor)
    let trailing = rail.view.trailingAnchor.constraint(equalTo: box.trailingAnchor)
    NSLayoutConstraint.activate([
      box.topAnchor.constraint(equalTo: view.topAnchor, constant: PlayerTabPlatter.top),
      box.heightAnchor.constraint(equalToConstant: PlayerTabPlatter.platterHeight),
      box.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      box.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      leading, trailing, top, height,
    ])
    if style == .platter {
      NSLayoutConstraint.activate([
        platter.view.topAnchor.constraint(equalTo: box.topAnchor),
        platter.view.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        platter.view.leadingAnchor.constraint(equalTo: box.leadingAnchor),
        platter.view.trailingAnchor.constraint(equalTo: box.trailingAnchor),
      ])
    }
    railTop = top
    railHeight = height
    railLeading = leading
    railTrailing = trailing
  }

  /// The tiles in the middle of Info's frame, whichever the style.
  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    let frame = PlayerTabPlatter.platterHeight
    switch style {
    case .platter:
      let run = PlayerTabPlatter.tileRun
      railTop?.constant = (frame - run.height) / 2
      railHeight?.constant = run.height
    case .open, .cards:
      // The row is the screen's width, wherever AVKit put the tab in it.
      guard let window = view.window, view.bounds.width > 1 else { return }
      let tab = view.convert(view.bounds, to: window)
      railLeading?.constant = -tab.minX
      railTrailing?.constant = window.bounds.width - tab.maxX
      if style == .cards {
        railTop?.constant = 0
        railHeight?.constant = PlayerTabPlatter.cardRun.height
        return
      }
      let width = window.bounds.width
      // The still run's own top inset is the focus room; the still sits under it.
      let card = TVHIGGrid.resolve(columns: Self.openColumns,
                                   contentWidth: width - Self.openSideInset * 2).cardWidth
      let still = (card * 9 / 16).rounded()
      let focusRoom = TVHIGGrid.focusRoom(cardHeight: still)
      let air = ((frame - still) / 2).rounded()
      railTop?.constant = air - focusRoom
      railHeight?.constant = focusRoom + still + air
    }
  }
}

// MARK: - Info tab buttons

extension PlayerManager {

  /// Info-strip tabs AVKit draws beside Info (`customInfoViewControllers`):
  /// **Season N** — the season playing, a series only — then **Up Next** (Sasha, 2026-10-21).
  /// A film keeps Up Next alone.
  ///
  /// **Apple API limitation:** AVKit draws the tab strip but nothing native fills a tab
  /// with cards, so the content is ours — both tabs are one `TVUIKitMediaItemRail` in
  /// `railTab`, so they are the same height and the strip does not move between them.
  func rebuildContentTabs() {
    guard let controller = playerViewController else { return }
    guard playsTitle else {
      episodesSignature = []
      upNextSignature = []
      episodesTab = nil
      upNextTab = nil
      episodesMatchedSchedule = [:]
      if watchMode == .live {
        rebuildLiveTabs(on: controller)
      } else {
        clearLiveTabs()
        controller.customInfoViewControllers = []
      }
      return
    }
    clearLiveTabs()
    // **Apple API limitation:** AVKit decides whether there is an Info tab when the custom
    // tabs are handed over, and does not look again later. It needs two things then: the
    // item's `externalMetadata`, and an item that is ready to play. Tabs handed over earlier
    // gave a strip of Episodes and Up Next alone, for good, until a key press rebuilt it:
    // - metadata late — a thin card (Home's banner) starts the stream before the details
    //   call answers (Sasha, 2026-10-23; `-PIRATICSlowInfo`,
    //   `PlayerTabsUITests.testInfoTabArrivesWithLateMetadata`);
    // - stream late — Down pressed while the stream was still opening, from almost
    //   anywhere (Sasha, 2026-10-25; a playlist held back by a local server,
    //   `PlayerTabsUITests.testInfoLeadsTheStripOnAnEarlyDown`).
    // So the tabs wait for both: the first stamp (`releaseContentTabs`) and `readyToPlay`
    // (`observePlaybackState`). Until then the strip is not there at all.
    guard hasStampedInfo, player.currentItem?.status == .readyToPlay else { return }
    applySetlistChapters()
    ensureSeriesForEpisodesTab()
    let episodes = MainActor.assumeIsolated {
      externalTitle == nil ? makeEpisodesTab() : makeSourceEpisodesTab()
    }
    let upNext = MainActor.assumeIsolated { makeUpNextTab() }
    controller.customInfoViewControllers = [episodes, upNext].compactMap { $0 }
  }

  /// A concert's timecoded setlist as the player's own Chapters
  /// (`AVPlayerItem.navigationMarkerGroups`, tvOS only): one marker per song of the video
  /// playing, from its start to the next song's, the last one to the end. Set once, when
  /// the item is ready and its duration is known — first with names, then again with each
  /// song's own frame from kino.pub's CDN (`KinoPubFrame`) once those arrive.
  private func applySetlistChapters() {
    guard watchMode == .media, let item = player.currentItem,
          item.navigationMarkerGroups.isEmpty,
          let title = titleContext else { return }
    let number = playItem.metadata.video ?? 1
    let chapters = SetlistTrack.chapters(of: title, video: number)
    let end = item.duration.seconds
    guard !chapters.isEmpty, end.isFinite, end > 0 else { return }
    let ranges: [CMTimeRange] = chapters.indices.compactMap { index in
      let start = chapters[index].startTime!
      let next = index + 1 < chapters.count ? chapters[index + 1].startTime! : end
      guard start < end else { return nil }
      return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                         end: CMTime(seconds: min(next, end), preferredTimescale: 600))
    }
    let songs = Array(chapters.prefix(ranges.count))
    guard !songs.isEmpty else { return }

    func markers(_ artwork: [Int: Data]) -> [AVNavigationMarkersGroup] {
      let groups = zip(songs, ranges).map { song, range in
        let name = AVMutableMetadataItem()
        name.identifier = .commonIdentifierTitle
        name.value = song.title as NSString
        name.extendedLanguageTag = "und"
        let items: [AVMetadataItem] = [name] + (artwork[song.id].map { [PlayerInfo.artworkItem($0)] } ?? [])
        return AVTimedMetadataGroup(items: items, timeRange: range)
      }
      return [AVNavigationMarkersGroup(title: nil, timedNavigationMarkers: groups)]
    }
    item.navigationMarkerGroups = markers([:])
    Logger.app.info("Setlist chapters: \(songs.count) on item \(self.playItem.id) video \(number)")

    guard let thumbnail = title.videos?.first(where: { $0.number == number })?.thumbnail
            ?? title.videos?.first?.thumbnail else { return }
    // As wide in pixels as a tile of the player's own four-across rails on this screen.
    guard let screen = playerViewController?.view.window?.screen else { return }
    let width = Int(screen.bounds.width * screen.scale / CGFloat(PlayerRailTab.openColumns))
    // A few seconds in, past a cut or a fade-in at the song's very start.
    let frames = zip(songs, ranges).compactMap { song, range -> (Int, URL)? in
      let at = min(range.start.seconds + 5, (range.start.seconds + range.end.seconds) / 2)
      return KinoPubFrame.url(thumbnail: thumbnail, at: at, width: width).map { (song.id, $0) }
    }
    Task { [weak self] in
      var artwork: [Int: Data] = [:]
      await withTaskGroup(of: (Int, Data?).self) { group in
        for (id, url) in frames {
          group.addTask { (id, try? await URLSession.shared.data(from: url).0) }
        }
        for await (id, data) in group where data?.isEmpty == false { artwork[id] = data }
      }
      guard !artwork.isEmpty else { return }
      await MainActor.run {
        guard let self, self.player.currentItem === item else { return }
        item.navigationMarkerGroups = markers(artwork)
      }
    }
  }

  /// The first stamp of the item's facts — or the news that there are none — lets the
  /// custom tabs in, after Info.
  private func releaseContentTabs() {
    guard !hasStampedInfo else { return }
    hasStampedInfo = true
    rebuildContentTabs()
  }

  /// TMDB's schedule for the season playing, asked once: the Episodes tab shows the episodes
  /// kino.pub has not uploaded yet, as the title page does (`MediaItemModel.ensureSeasonSchedule`
  /// — same season match, same cached `MetadataService`).
  @MainActor
  private func loadEpisodesSchedule(for list: PlaybackEpisodes) {
    guard !episodesScheduleAsked, let series = titleContext, (series.imdb ?? 0) > 0,
          let kinoNumber = list.selectedSeasonNumber,
          let kinoSeason = series.seasons?.first(where: { $0.number == kinoNumber }) else { return }
    episodesScheduleAsked = true
    let service = metadataService
    Task { [weak self] in
      let identity = MediaIdentity(mediaItem: series)
      let meta = await service.metadata(for: identity)
      var numbers = meta.seasonSummaries.map(\.seasonNumber)
      if numbers.isEmpty,
         let one = TMDBSeasonMatch.tmdbSeason(
           kinoNumber: kinoNumber,
           titleNumber: kinoSeason.titleSeasonNumber,
           tmdbSeasons: []) {
        numbers = [one]
      }
      let grid = await service.episodeGrid(for: identity, seasons: numbers)
      guard !grid.isEmpty else { return }
      let alignment = KinoEpisodeGrid.alignment(seasons: series.seasons ?? [], official: grid)
      var holes: [EpisodeSchedule] = []
      var matched: [Int: EpisodeSchedule] = [:]
      for row in alignment.rows(for: kinoSeason.id) {
        switch row {
        case .matched(let hit):
          matched[hit.kino.number] = KinoEpisodeGrid.schedule(hit.official)
        case .hole(let episode):
          holes.append(KinoEpisodeGrid.schedule(episode))
        case .extra:
          break
        }
      }
      await MainActor.run {
        guard let self else { return }
        self.episodesSchedule = holes
        self.episodesMatchedSchedule = matched
        self.rebuildContentTabs()
        self.refreshPlayingStill()
      }
    }
  }

  /// Fetch the title with seasons when the snapshot has none — playing from the
  /// detail page or Continue Watching already cached them.
  private func ensureSeriesForEpisodesTab() {
    guard playItem is Episode else { return }
    if titleContext?.seasons?.isEmpty == false { return }
    guard !episodesFetchStarted else { return }
    episodesFetchStarted = true
    let id = playItem.metadata.id
    let excludeLinks = FeatureFlags.seriesDetailsWithoutLinks
    Task { [weak self, contentService] in
      guard var item = try? await contentService.fetchDetails(for: String(id),
                                                              excludeLinks: excludeLinks).item
      else { return }
      item.stampSeasons()
      AppContext.shared.localProgressStore.cacheItem(item)
      self?.rebuildContentTabs()
    }
  }

  /// Series only: the season playing, the same episode cells as the title page, the rail
  /// parked on the episode on screen.
  @MainActor
  private func makeEpisodesTab() -> UIViewController? {
    guard let list = PlaybackEpisodes(playing: playItem, series: titleContext) else {
      episodesSignature = []
      episodesTab = nil
      episodesMatchedSchedule = [:]
      return nil
    }
    let signature = list.signature
      + (episodesSchedule ?? []).map { "h\($0.episodeNumber)|\($0.still?.absoluteString ?? "")" }
      + episodesMatchedSchedule.keys.sorted().map { number in
        let row = episodesMatchedSchedule[number]
        return "m\(number)|\(row?.still?.absoluteString ?? "")|\(row?.name ?? "")"
      }
    if signature == episodesSignature, let episodesTab { return episodesTab }
    episodesSignature = signature

    let episodes = list.episodeByID
    loadEpisodesSchedule(for: list)
    let stills: PlaybackEpisodes.StillSource? = {
      guard let group = list.seasons.first(where: { $0.id == list.selectedSeasonID }) else { return nil }
      let series = titleContext
      return PlaybackEpisodes.StillSource(
        images: metadataService.images,
        kinopubID: list.seriesID,
        imdb: series?.imdb,
        seasonNumber: group.number,
        pixelWidth: PlayerRailTab.episodeStillPixelWidth(scale: playerViewController?.view.window?.screen.scale ?? 2),
        backdrop: series.flatMap { $0.posters.wide }.flatMap(URL.init(string:)))
    }()
    let tab = Self.railTab(items: list.seasonItems(viewer: AppContext.shared.viewerState,
                                                   schedule: episodesSchedule ?? [],
                                                   matched: episodesMatchedSchedule,
                                                   stills: stills),
                           entryItemID: list.openingEpisodeID) { [weak self] id in
      guard let episode = episodes[id] else { return }
      self?.onPlay?(episode)
    }
    tab.title = list.seasonTitle
    episodesTab = tab
    return tab
  }

  /// The series of another source's episode; nil for anything else. Kept per episode, its
  /// other seasons asked for once.
  @MainActor
  private func currentSourceEpisodes() -> SourceEpisodes? {
    guard let video = externalTitle else {
      sourceEpisodes = nil
      return nil
    }
    if let sourceEpisodes, sourceEpisodes.video == video { return sourceEpisodes }
    sourceEpisodes = SourceEpisodes(video: video)
    guard let list = sourceEpisodes else { return nil }
    list.watch { [weak self, weak list] in
      guard let self, let list, self.sourceEpisodes === list else { return }
      self.rebuildContentTabs()
      self.refreshPlayingStill()
    }
    Task { @MainActor [weak self] in
      await list.load()
      guard let self, self.sourceEpisodes === list else { return }
      self.rebuildContentTabs()
      self.refreshPlayingStill()
    }
    return list
  }

  private var tabStillPixelWidth: Int {
    PlayerRailTab.episodeStillPixelWidth(scale: playerViewController?.view.window?.screen.scale ?? 2)
  }

  /// The season playing from another source, in the same tiles; Select plays from it too.
  @MainActor
  private func makeSourceEpisodesTab() -> UIViewController? {
    guard let list = currentSourceEpisodes() else {
      episodesSignature = []
      episodesTab = nil
      return nil
    }
    let rows = list.rows(season: list.playing.season)
    guard !rows.isEmpty else {
      episodesSignature = []
      episodesTab = nil
      return nil
    }
    let signature = list.signature(rows)
    if signature == episodesSignature, let episodesTab { return episodesTab }
    episodesSignature = signature
    let playable = Dictionary(rows.filter(\.isPlayable).map { ($0.id, $0.number) }, uniquingKeysWith: { first, _ in first })
    let width = tabStillPixelWidth
    let tab = Self.railTab(items: rows.map { list.tile($0, pixelWidth: width) },
                           entryItemID: rows.first(where: \.isPlaying)?.id ?? rows.first?.id) { [weak self] id in
      guard let number = playable[id] else { return }
      self?.playFromSource(season: number.season, episode: number.episode)
    }
    tab.title = "Episodes".localized(.of(list.video.titleID))
    episodesTab = tab
    return tab
  }

  /// The Apple-TV-style **Up Next** tab (user's call, 2026-10-01):
  ///
  /// 1. **this show's next unwatched episode**, when there is one, flagged «Next episode» —
  ///    its name and frame from the media model (`MediaContext`), like the Info tab, so
  ///    «Эпизод 3» never shows as a name;
  /// 2. then **Continue Watching** — Home's own list (`HomeCatalog.paintedContinueWatchingCards`),
  ///    the same cards Home draws, minus the title playing now.
  ///
  /// Nothing watched, ever. Selecting a tile plays it in place: an episode directly, a
  /// Continue Watching card through the same resolution Home's Play uses
  /// (`MediaCardMenuCoordinator.resolve`).
  @MainActor
  private func makeUpNextTab() -> UIViewController? {
    let playingID = playItem.metadata.id
    let series = titleContext
    let next = (playItem as? Episode).flatMap {
      PlaybackMediaContext.nextUnwatched(after: $0, in: series,
                                         viewer: AppContext.shared.viewerState)
    }
    let nextContext = next.flatMap {
      upNextEnriched[$0.id] ?? PlaybackMediaContext.context(for: $0, in: series)
    }
    if let next { enrichUpNext(next, series: series) }
    let continueWatching = MainActor.assumeIsolated {
      HomeCatalog.paintedContinueWatchingCards(
        store: AppContext.shared.contentStore,
        localProgressStore: AppContext.shared.localProgressStore)
    }.filter { $0.itemID != playingID && !$0.isWatched }

    let sourceNext = currentSourceEpisodes().flatMap { list in
      list.next().map { (number: $0.number, tile: list.upNextTile($0, pixelWidth: tabStillPixelWidth)) }
    }

    guard next != nil || sourceNext != nil || !continueWatching.isEmpty else {
      upNextSignature = []
      upNextTab = nil
      return nil
    }

    var items: [TVUIKitMediaItem] = []
    var episodeByTile: [Int: Episode] = [:]
    var cardByTile: [Int: MediaCard] = [:]
    if let next {
      let name = nextContext?.item.title
      let episodeStill = nextContext?.item.artwork.still?.absoluteString ?? next.thumbnail
      let copy = EpisodeSpoilers.upNext(
        episode: next,
        name: name,
        episodeStill: episodeStill,
        seriesArtwork: series?.posters.wideURL,
        seasonCount: series?.seasons?.count,
        seriesTitle: next.seriesTitle)
      let card = MediaCard(episode: next, title: copy.hidesTitle ? "" : (name ?? ""),
                           stillURL: copy.hidesStill ? nil : episodeStill)
      let base = TVUIKitMediaItem(card: card)
      items.append(TVUIKitMediaItem(id: next.id,
                                    imageURL: copy.imageURL,
                                    // The next episode may open the next season, so it
                                    // says which (`MediaSurface.upNextTile`). Hidden
                                    // titles keep the number («S2 E4») and drop the name.
                                    caption: copy.caption,
                                    status: base.status,
                                    timeLabel: base.timeLabel,
                                    badgeText: "MediaItem_NextEpisode".localized(.of(next.mediaId))))
      episodeByTile[next.id] = next
    }
    if let sourceNext { items.append(sourceNext.tile) }
    for card in continueWatching
    where episodeByTile[card.id] == nil && cardByTile[card.id] == nil && card.id != sourceNext?.tile.id {
      items.append(TVUIKitMediaItem(card: card))
      cardByTile[card.id] = card
    }

    let signature = items.map { "\($0.id)|\($0.caption ?? "")|\($0.imageURL?.absoluteString ?? "")" }
    if signature == upNextSignature, let upNextTab { return upNextTab }
    upNextSignature = signature

    let contentService = self.contentService
    let onSelect: (Int) -> Void = { [weak self] id in
      if let sourceNext, id == sourceNext.tile.id {
        self?.playFromSource(season: sourceNext.number.season, episode: sourceNext.number.episode)
      } else if let episode = episodeByTile[id] {
        self?.onPlay?(episode)
      } else if let card = cardByTile[id] {
        Task { @MainActor [weak self] in
          do {
            let resolved = try await MediaCardMenuCoordinator.resolve(card, using: contentService)
            self?.onPlay?(resolved.playable)
          } catch let unavailable as SourceUnavailable {
            // The player says why and offers the other sources.
            self?.onPlay?(DeferredCardPlayback(card: card, failure: unavailable))
          } catch {
            Logger.app.error("Up Next: could not open item \(card.itemID): \(error.localizedDescription)")
          }
        }
      }
    }
    // Down from the tab lands on the first tile — the next episode when there is one.
    let tab = MainActor.assumeIsolated {
      Self.railTab(items: items, entryItemID: items.first?.id, onSelect: onSelect)
    }
    tab.title = "Up Next".localized
    upNextTab = tab
    return tab
  }

  // MARK: Live tabs

  /// A channel's Info strip: **Schedule** — what this channel has on now and next — then
  /// **Channels** — every channel, as the TV grid draws it, to switch to without leaving
  /// the player (Asana › TV player: «программа для канала из плеера», «другие каналы таб
  /// как up next»). Same rail and platter as Season and Up Next (`railTab`), same wait
  /// for the Info tab (`hasStampedInfo`, `readyToPlay`).
  private func rebuildLiveTabs(on controller: AVPlayerViewController) {
    guard hasStampedInfo, player.currentItem?.status == .readyToPlay,
          let channel = playItem as? TVChannel else { return }
    askLiveTabsGuide(playing: channel)
    let now = Date()
    let tabs = MainActor.assumeIsolated {
      [makeScheduleTab(for: channel, now: now), makeChannelsTab(playing: channel, now: now)]
    }
    controller.customInfoViewControllers = tabs.compactMap { $0 }
  }

  private func clearLiveTabs() {
    scheduleTab = nil
    channelsTab = nil
    scheduleSignature = []
    channelsSignature = []
  }

  /// One guide call for every channel the Channels tab offers (`EPGServiceImpl` caches
  /// it; the TV grid has usually asked already), then the tabs again.
  private func askLiveTabsGuide(playing: TVChannel) {
    var channels = MainActor.assumeIsolated { TVChannelsModel.playableChannels(playing: playing) }
    if !channels.contains(where: { $0.id == playing.id }) { channels.append(playing) }
    guard channels.contains(where: { !liveTabsGuideAsked.contains($0.id) }) else { return }
    liveTabsGuideAsked.formUnion(channels.map(\.id))
    Task { @MainActor [weak self] in
      let guide = await EPGServiceImpl.shared.schedules(for: channels)
      guard let self else { return }
      self.liveTabsGuide.merge(guide) { _, new in new }
      self.rebuildContentTabs()
    }
  }

  /// What the channel has on now and after it, a card each: the programme's picture when the
  /// guide has one (Yandex), else the channel's own, and on the card under it the name and the
  /// hours, with the day when it is not today; the programme on air marked as the one on
  /// screen. No bar: nothing here moves while it is looked at (Sasha, 2026-12-26). Nothing to select — a channel plays what is on air, there is no archive to open.
  @MainActor
  private func makeScheduleTab(for channel: TVChannel, now: Date) -> UIViewController? {
    let programmes = (liveTabsGuide[channel.id] ?? [])
      .filter { $0.stop > now }
      .sorted { $0.start < $1.start }
      .prefix(Self.scheduleTabLength)
    guard !programmes.isEmpty else {
      scheduleSignature = []
      scheduleTab = nil
      return nil
    }
    let channelTile = TVUIKitMediaItem(tile: TVChannelsView.tile(for: channel))
    let days = Array(programmes).dayNames(at: now)
    let itemsAt: (Date) -> [TVUIKitMediaItem] = { date in
      zip(programmes, days).map { programme, day in
        let hours = [programme.start, programme.stop]
          .map { $0.formatted(date: .omitted, time: .shortened) }.joined(separator: "–")
        var item = TVUIKitMediaItem(
          id: Int(programme.start.timeIntervalSince1970),
          imageURL: channelTile.imageURL,
          tint: channelTile.tint,
          tileStyle: channelTile.tileStyle,
          caption: programme.displayTitle,
          status: .unavailable,
          timeLabel: [day, hours].compactMap { $0 }.joined(separator: ", "),
          artworkFit: .letterbox,
          isNowPlaying: programme.isLive(at: date),
          bundledImageName: channelTile.bundledImageName,
          focusBackgroundName: channelTile.focusBackgroundName)
        item.overPictureURL = programme.image(alias: "960x540")
        let live = TVChannelsView.look(of: programme, at: date).liveText
        item.broadcast = .init(liveText: live)
        item.spokenDetail = live
        return item
      }
    }
    let items = itemsAt(now)
    let signature = [String(channel.id)] + items.map {
      "\($0.id)|\($0.caption ?? "")|\($0.timeLabel ?? "")|\($0.overPictureURL?.absoluteString ?? "")|\($0.isNowPlaying)"
    }
    if signature == scheduleSignature, let scheduleTab { return scheduleTab }
    scheduleSignature = signature
    // Down lands on what is on air.
    let tab = Self.railTab(items: items,
                           entryItemID: items.first(where: \.isNowPlaying)?.id ?? items.first?.id,
                           asCards: true,
                           itemsNow: { itemsAt(Date()) },
                           onSelect: { _ in })
    tab.title = "Schedule".localized
    scheduleTab = tab
    return tab
  }

  /// How far ahead the Schedule tab reaches: about two days of a sports channel.
  private static let scheduleTabLength = 48

  /// Every channel the TV grid offers, on the Schedule's cards: its logo, and under it what is
  /// on air and the channel's name; in focus Play and how far the programme is; the one playing
  /// marked. Selecting another switches the stream in place (`onPlay`, live), as an Up Next
  /// tile does.
  @MainActor
  private func makeChannelsTab(playing: TVChannel, now: Date) -> UIViewController? {
    var channels = TVChannelsModel.playableChannels(playing: playing)
    if !channels.contains(where: { $0.id == playing.id }) { channels.insert(playing, at: 0) }
    guard channels.count > 1 else {
      channelsSignature = []
      channelsTab = nil
      return nil
    }
    let guide = liveTabsGuide
    let playingID = playing.id
    let itemsAt: (Date) -> [TVUIKitMediaItem] = { date in
      channels.map { channel in
        var tile = TVChannelsView.gridTile(for: channel, onAir: guide[channel.id]?.live(at: date), at: date)
        // The logo, not the programme's frame: here the viewer looks for a channel.
        tile.picture = nil
        return TVUIKitMediaItem(tile: tile, isNowPlaying: channel.id == playingID)
      }
    }
    let items = itemsAt(now)
    let signature = items.map { "\($0.id)|\($0.caption ?? "")|\($0.broadcast?.liveText ?? "")|\($0.isNowPlaying)" }
    if signature == channelsSignature, let channelsTab { return channelsTab }
    channelsSignature = signature
    let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let tab = Self.railTab(items: items, entryItemID: playingID, asCards: true,
                           itemsNow: { itemsAt(Date()) }) { [weak self] id in
      guard id != playingID, let channel = byID[id] else { return }
      self?.onPlay?(channel)
    }
    tab.title = "Channels".localized
    channelsTab = tab
    return tab
  }

  /// One Info-strip tab of tiles: Episodes and Up Next are both this.
  ///
  /// **The platter** is the one AVKit draws under its own Info tab, and as tall: player
  /// glass (`piraticPlayerGlass` — an opaque fill on low-power Apple TVs and with Reduce
  /// Transparency), rounded, clipping the rail at its edges. A tab of a different height
  /// moved the strip between Info and these two (Sasha, 2026-10-20).
  ///
  /// **The rail** is the title page's episode rail — same cell, same `TVUIKitMediaItemRailController` —
  /// laid out as a `TileRun` (`PlayerTabPlatter`): the same air on every side, half the
  /// page's gutter between tiles, no line under them, the runtime and bar on the focused
  /// tile only. A scrolled rail shows a piece of the tile before and after: it reads as a
  /// list.
  ///
  /// **Where Down lands:** `entryItemID` — the episode playing, Up Next's first tile — until
  /// the remote has been in the rail; then the tile it left from.
  @MainActor
  private static func railTab(items: [TVUIKitMediaItem],
                              entryItemID: Int?,
                              asCards: Bool = false,
                              itemsNow: (() -> [TVUIKitMediaItem])? = nil,
                              onSelect: @escaping (Int) -> Void) -> UIViewController {
    let style: PlayerRailTab.Style = asCards ? .cards : .current
    let rail: TVUIKitMediaItemRail
    switch style {
    case .platter:
      rail = TVUIKitMediaItemRail(items: items,
                                  contentInset: PlayerTabPlatter.inset,
                                  entryItemID: entryItemID,
                                  animatesEntryScroll: false,
                                  onSelect: onSelect,
                                  fillsHeight: true,
                                  overlayOnFocus: true,
                                  tileRun: PlayerTabPlatter.tileRun)
    case .cards:
      rail = TVUIKitMediaItemRail(items: items,
                                  contentInset: PlayerTabPlatter.cardRun.inset,
                                  entryItemID: entryItemID,
                                  animatesEntryScroll: false,
                                  onSelect: onSelect,
                                  fillsHeight: true,
                                  tileRun: PlayerTabPlatter.cardRun)
    case .open:
      rail = TVUIKitMediaItemRail(items: items,
                                  contentInset: PlayerRailTab.openSideInset,
                                  columns: PlayerRailTab.openColumns,
                                  caption: .never,
                                  entryItemID: entryItemID,
                                  animatesEntryScroll: false,
                                  onSelect: onSelect,
                                  fillsHeight: true,
                                  overlayOnFocus: true)
    }
    return PlayerRailTab(rail: rail.makeController(), style: style, itemsNow: itemsNow)
  }

  /// Asks the enrichment sources about the next episode once, then rebuilds the tab —
  /// which replaces it only if its name or frame actually changed.
  private func enrichUpNext(_ episode: Episode, series: MediaItem?) {
    guard !upNextAsked.contains(episode.id),
          let enrichment = PlaybackMediaContext.enrichment(playing: episode, title: series,
                                                           isTrailer: false) else { return }
    upNextAsked.insert(episode.id)
    let jobs = [(id: episode.id,
                 draft: PlaybackMediaContext.draft(playing: episode, title: series, isTrailer: false),
                 enrichment: enrichment)]
    let service = metadataService
    Task { [weak self] in
      let found = await PlaybackMediaContext.enrichedContexts(jobs, service: service)
      guard !found.isEmpty else { return }
      await MainActor.run {
        guard let self else { return }
        self.upNextEnriched.merge(found) { _, new in new }
        EpisodeNames.shared.remember(found.compactMap { id, context in
          context.item.title.map { .init(id: id, supplied: episode.title, shown: $0) }
        })
        self.rebuildContentTabs()
      }
    }
  }

  /// How long the picture and transport bar take to fade once *Go to Show* has closed the
  /// Info panel.
  static let playerFadeDuration: TimeInterval = 0.2

  /// The buttons under the Info tab's description: the system's own *From Beginning* on
  /// top, then *Go to Show* / *Go to Movie* — the Apple TV app has both. *Next Episode* is
  /// not here on purpose: the **Up Next** tab carries it (user's call, 2026-09-30).
  ///
  /// **Apple API limitation:** `AVPlayerViewController.infoViewActions` shows at most two
  /// buttons — the SDK header says "up to 2", and a third set on tvOS 27.2 was dropped
  /// from the tab whatever its order. Two is exactly what this needs.
  func rebuildInfoViewActions() {
    guard let controller = playerViewController else { return }
    // Which page it goes to is the model's answer, not the Swift type of what plays: a
    // series' trailer goes to the *show*, a film's trailer to the *movie*.
    let title = externalMetadataContext?.parent ?? externalMetadataContext?.item
    let label = title?.kind == .show ? "Go to Show" : "Go to Movie"
    let goTo = UIAction(title: label.localized) { [weak self, weak controller] _ in
      guard let self else { return }
      let id = self.playItem.metadata.id
      // The Apple TV app's order: the panel goes, then the page comes. Leaving at once
      // crossfaded the page in under a panel that stayed up until the player was torn down
      // (Sasha, 2026-10-25). The Info panel is a controller AVKit presents over the player
      // (tvOS 27.2), so it is dismissed — it slides down as Menu would take it — then the
      // transport bar left behind fades with the picture, and only then is the page asked for.
      // `showsPlaybackControls = false` is no way out: it froze the panel on screen.
      guard let controller else {
        self.onGoToTitle?(id)
        return
      }
      let leave = { [weak self, weak controller] in
        UIView.animate(withDuration: Self.playerFadeDuration) {
          controller?.view.alpha = 0
        } completion: { _ in
          self?.onGoToTitle?(id)
        }
      }
      if let panel = controller.presentedViewController {
        panel.dismiss(animated: true, completion: leave)
      } else {
        leave()
      }
    }
    // A trailer is not something to start again: *From Beginning* plays the trailer's first
    // second, which nobody wants — its one button is the title (user's call, 2026-10-01).
    switch watchMode {
    case _ where playsTitle: controller.infoViewActions = Array((systemInfoActions + [goTo]).prefix(2))
    case .media, .trailer: controller.infoViewActions = [goTo]
    // Live has no beginning to go back to, and a channel has no page to go to.
    case .live: controller.infoViewActions = []
    }
  }
}

#endif

/// Witnesses to a public protocol from another module must be public, even though the
/// conformance itself is only used here.
extension AVMediaSelectionOption: @retroactive AudioRendition {

  public var renditionName: String { kinopubTrackName }

  public var describesVideoForAccessibility: Bool {
    hasMediaCharacteristic(.describesVideoForAccessibility)
  }

  /// The rendition's `NAME=` from the master playlist — the label carrying dub kind and
  /// studio, which is the whole point of `HLSAudioLabeler`.
  ///
  /// Not `displayName`: for an HLS audio rendition AVFoundation derives that from the
  /// language and throws `NAME=` away, so every Russian dub of an item comes back as
  /// plain "Russian". Verified against a kino.pub master — a rendition renamed to
  /// "ZZPROBE-ONE" still reported `displayName == "Russian"` while the common metadata
  /// title carried the new name. Ranking or remembering a track by `displayName` picks
  /// between identical strings and lands on an arbitrary dub.
  ///
  /// Read from `RenditionNames`, which the player fills when it loads the group; an
  /// option that was never loaded reads its `displayName`.
  var kinopubTrackName: String {
    RenditionNames.name(of: self) ?? displayName
  }

}

/// **Adapter:** each rendition's `NAME=`, loaded ahead. `AVMetadataItem.stringValue` is
/// deprecated (tvOS / iOS / macOS 16) for the async `load(.stringValue)`, while the track
/// rules (`AudioRenditions`) read a rendition's name synchronously and are tested with no
/// asset. The player awaits `load(_:)` right after `loadMediaSelectionGroup` — before any
/// rule or log reads a name — and the rules keep their synchronous shape.
enum RenditionNames {
  private static let lock = NSLock()
  /// Weak keys: an option goes with its asset, and so does its name.
  nonisolated(unsafe) private static let names = NSMapTable<AVMediaSelectionOption, NSString>
    .weakToStrongObjects()

  static func load(_ group: AVMediaSelectionGroup) async {
    for option in group.options {
      // With the localized names dictionary (`HLSRenditionNames`) an option carries a title
      // per language before its own NAME, which comes last (tagged with the rendition's language in
      // the probe of 2026-12-21, so an untagged title is taken only if there is one).
      // The NAME is what pairing and memory read: a translation first would match no label.
      let titles = option.commonMetadata.filter { $0.commonKey == .commonKeyTitle }
      let item = titles.first { $0.extendedLanguageTag == nil && $0.locale == nil } ?? titles.last
      let title = try? await item?.load(.stringValue)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard let title, !title.isEmpty else { continue }
      lock.withLock { names.setObject(title as NSString, forKey: option) }
    }
  }

  static func name(of option: AVMediaSelectionOption) -> String? {
    lock.withLock { names.object(forKey: option) as String? }
  }
}

/// The subtitle half of the same bridge — what the system player is told to render off
/// tvOS, and what a pick in its own menu is read back through. Rules and their tests:
/// `SubtitleRenditions` in `KinoPubBackend`.
extension AVMediaSelectionOption: @retroactive SubtitleRendition {

  /// The rendition's language, from the option's locale, then its `LANGUAGE=` tag. Falls
  /// back to the display name so a match by language at least has something to compare.
  ///
  /// Shared with `AudioRendition` above: one language reading for both halves.
  public var renditionLanguageCode: String {
    // kino.pub's AI Russian as our master rewrite tags it (`ru-x-ai`): the locale alone
    // reads «ru» and would merge it with the human Russian track.
    if let tag = extendedLanguageTag,
       LanguageNames.canonicalCode(tag) == LanguageNames.machineTranslatedRussian {
      return LanguageNames.machineTranslatedRussian
    }
    if let code = locale?.language.languageCode?.identifier, !code.isEmpty { return code }
    let tag = extendedLanguageTag ?? ""
    if !tag.isEmpty { return tag }
    return displayName
  }

  /// Signage and alien dialogue only — never what "Russian subtitles" means.
  public var isForcedRendition: Bool {
    hasMediaCharacteristic(.containsOnlyForcedSubtitles)
  }

  /// SDH: transcribed dialogue and described sound, rather than a plain translation.
  public var isCaptioningRendition: Bool {
    hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility)
      || hasMediaCharacteristic(.describesMusicAndSoundForAccessibility)
  }
}

/// **Which selection changes are the viewer's** — one per kind (dub, subtitles).
///
/// The player records what it *asked for* (`request`), not what the item reports right
/// after: on the Mac (2026-11-07, Купертино S1E2) the item reported "no subtitles" for a
/// moment while the English it had been told to select was being applied, and that blip
/// was written down as the viewer turning subtitles off — a pick that, landing last, would
/// have kept the title bare for good. So nothing counts as a pick until the selection has
/// settled: the item shows what was asked for, or the stream has played a tick
/// (`settling`), whatever it shows then becoming the baseline.
struct PickWatch<Signature: Equatable> {
  private(set) var requested: Signature?
  private(set) var isSettled = false
  private(set) var latestPick: Signature?

  /// A new stream, or a new decision for this one.
  mutating func request(_ signature: Signature?) {
    requested = signature
    isSettled = false
  }

  mutating func picked(_ signature: Signature) {
    latestPick = signature
  }

  /// What the item shows now. Returns a pick to write down, once, or nil.
  mutating func observe(_ current: Signature?, settling: Bool = false) -> Signature? {
    guard let current else { return nil }
    guard isSettled else {
      if current == requested || settling {
        isSettled = true
        requested = current
      }
      return nil
    }
    guard current != (latestPick ?? requested) else { return nil }
    latestPick = current
    return current
  }
}

// MARK: - Live guide (every platform)

@MainActor
extension PlayerManager {
  /// Live, with the guide's programme: «Setanta 1 · 16:00–18:00» under its title.
  var liveSubtitle: String? {
    guard let channel = playItem as? TVChannel else { return nil }
    guard let program = liveProgram else { return nil }
    let hours = program.start.formatted(date: .omitted, time: .shortened)
      + "–" + program.stop.formatted(date: .omitted, time: .shortened)
    return channel.title.isEmpty ? hours : "\(channel.title) · \(hours)"
  }

  /// Keeps `liveProgram` on what is on air: asks the guide (cached by `EPGServiceImpl`),
  /// then wakes as the programme ends, or every 5 min with nothing known.
  private func followLiveGuide() {
    guard watchMode == .live, let channel = playItem as? TVChannel else { return }
    TVChannelHistory.record(channel.id)
    liveGuideTask = Task { @MainActor [weak self] in
      var schedule: [EPGProgram] = []
      while !Task.isCancelled {
        if schedule.live(at: Date()) == nil {
          schedule = await EPGServiceImpl.shared.schedules(for: [channel])[channel.id] ?? []
          if !Task.isCancelled, let self, self.liveSchedule != schedule { self.liveSchedule = schedule }
#if os(tvOS)
          // The Schedule tab need not wait for every channel's guide (`askLiveTabsGuide`).
          if !schedule.isEmpty { self?.liveTabsGuide[channel.id] = schedule }
#endif
        }
        // Retargeted while the guide answered: this channel's programme is no longer wanted.
        guard !Task.isCancelled else { return }
        let now = Date()
        let program = schedule.live(at: now)
        let next = program.flatMap { onAir in
          schedule.filter { $0.start >= onAir.stop }.min { $0.start < $1.start }
        }
        if let self, self.liveNextProgram != next { self.liveNextProgram = next }
        guard self?.setLiveProgram(program) == true else { return }
        let wait = program.map { $0.stop.timeIntervalSince(now) } ?? 300
        try? await Task.sleep(for: .seconds(min(max(wait, 5), 300)))
      }
    }
  }

  /// False once the manager is gone, so the guide loop ends.
  private func setLiveProgram(_ program: EPGProgram?) -> Bool {
    guard liveProgram != program else { return true }
    liveProgram = program
#if os(iOS) || os(visionOS) || os(tvOS)
    player.currentItem?.externalMetadata = liveChannelMetadata()
#endif
#if os(tvOS)
    // The programme that ended leaves the Schedule tab; the Channels tab's lines move on.
    rebuildContentTabs()
#endif
    return true
  }
}

// MARK: - Share

extension PlayerManager {
  /// **What the player's Share hands out**: a page about what is playing, never the stream.
  /// AVKit's own button shares the asset's URL, which for us is the CDN's
  /// (`api.service-kp.com`, Sasha 2026-12-08: «это не та ссылка которую тут надо шерить»).
  var sharePageURL: URL? { Self.sharePageURL(for: playItem, mode: watchMode) }

  /// A trailer from elsewhere goes by its own page (YouTube); everything else by the title's
  /// Piratic link (`piraticWebURL`, Sasha 2026-12-18): the app opens it on the title's page,
  /// a browser shows piratic.app's. Nil for a TV channel and an episode that never learnt
  /// its series — nothing worth sharing then.
  nonisolated static func sharePageURL(for item: any PlayableItem, mode: WatchMode) -> URL? {
    guard mode != .live else { return nil }
    if mode == .trailer, let video = item as? ExternalVideo, let page = video.pageURL { return page }
    return piraticWebURL(itemID: item.metadata.id)
  }
}

/// Another source's film or episode was left: its place, and the voice or file picked in the
/// player, may differ from what an open title page read of them.
@MainActor
@Observable
final class ExternalPlaybackChanges {
  static let shared = ExternalPlaybackChanges()
  private(set) var revision = 0
  func note() { revision += 1 }
}

/// Where this device stopped in another source's film or episode that kino.pub doesn't
/// carry (Sasha, 2026-12-13: «пока хотя бы локально хотелось бы сохранить»): the next play
/// from any source opens there. A carried one keeps its place in kino.pub's progress
/// instead (`ExternalVideo.kinoPubMark`). Small on purpose: the latest 100 places, one
/// UserDefaults key.
enum ExternalTitleProgress {
  private static let key = "externalTitleProgress.v1"
  private static let limit = 100

  private static func id(_ video: ExternalVideo) -> String {
    let numbers = video.officialEpisode
    return "\(video.titleID)-\(numbers?.season ?? 0)-\(numbers?.episode ?? 0)"
  }

  /// Seconds into it, unless it was watched to the end (or nearly: past 90 %).
  static func position(of video: ExternalVideo, defaults: UserDefaults = .standard) -> TimeInterval? {
    guard let row = (defaults.dictionary(forKey: key) as? [String: [Double]])?[id(video)], row.count >= 2,
          row[0] > 5 else { return nil }
    if row[1] > 0, row[0] / row[1] >= 0.9 { return nil }
    return row[0]
  }

  static func record(_ video: ExternalVideo, position: TimeInterval, duration: TimeInterval,
                     defaults: UserDefaults = .standard) {
    guard position.isFinite, position > 5 else { return }
    var all = defaults.dictionary(forKey: key) as? [String: [Double]] ?? [:]
    all[id(video)] = [position, duration.isFinite ? duration : 0, Date().timeIntervalSince1970]
    if all.count > limit {
      for old in all.sorted(by: { ($0.value.last ?? 0) < ($1.value.last ?? 0) }).prefix(all.count - limit) {
        all[old.key] = nil
      }
    }
    defaults.set(all, forKey: key)
  }

  /// Watched to the end: no place to go back to, but still the last one watched.
  static func finish(_ video: ExternalVideo, defaults: UserDefaults = .standard) {
    var all = defaults.dictionary(forKey: key) as? [String: [Double]] ?? [:]
    guard all[id(video)] != nil else { return }
    all[id(video)] = [1, 1, Date().timeIntervalSince1970]
    defaults.set(all, forKey: key)
  }

  static func place(titleID: Int, season: Int, episode: Int, defaults: UserDefaults = .standard) -> WatchProgress? {
    guard let row = (defaults.dictionary(forKey: key) as? [String: [Double]])?["\(titleID)-\(season)-\(episode)"],
          row.count >= 2 else { return nil }
    return WatchProgress(position: row[0], duration: row[1])
  }

  /// A place kept here: the episode in the official numbering (0 and 0 for a film).
  struct Place: Equatable {
    let season: Int
    let episode: Int
    let watch: WatchProgress
    let date: Date
  }

  /// Everything of the title played on this device.
  static func places(titleID: Int, defaults: UserDefaults = .standard) -> [Place] {
    let prefix = "\(titleID)-"
    return (defaults.dictionary(forKey: key) as? [String: [Double]] ?? [:]).compactMap { name, row in
      guard name.hasPrefix(prefix), row.count >= 3 else { return nil }
      let numbers = name.dropFirst(prefix.count).split(separator: "-").compactMap { Int($0) }
      guard numbers.count == 2 else { return nil }
      return Place(season: numbers[0], episode: numbers[1], watch: WatchProgress(position: row[0], duration: row[1]),
                   date: Date(timeIntervalSince1970: row[2]))
    }
  }

  /// The episodes played to the end on this device, by title: one title's, or everyone's.
  static func finished(titleID: Int? = nil, defaults: UserDefaults = .standard) -> [Int: [Place]] {
    let names = (defaults.dictionary(forKey: key) as? [String: [Double]] ?? [:]).keys
    // «-1396-2-10»: a TMDB title's id has a minus of its own.
    let titles = Set(names.compactMap { Int($0.split(separator: "-", omittingEmptySubsequences: false).dropLast(2).joined(separator: "-")) })
    return titles.filter { titleID == nil || $0 == titleID }.reduce(into: [:]) { out, id in
      let places = places(titleID: id, defaults: defaults).filter { $0.episode > 0 && $0.watch.isFinished }
      if !places.isEmpty { out[id] = places }
    }
  }

  struct Last: Equatable {
    let season: Int
    let episode: Int
    let isFinished: Bool
  }

  /// The series' episode watched last on this device (official numbering).
  static func last(titleID: Int, defaults: UserDefaults = .standard) -> Last? {
    let prefix = "\(titleID)-"
    let rows = (defaults.dictionary(forKey: key) as? [String: [Double]] ?? [:]).filter { $0.key.hasPrefix(prefix) }
    guard let (name, row) = rows.max(by: { ($0.value.last ?? 0) < ($1.value.last ?? 0) }), row.count >= 2 else { return nil }
    let numbers = name.dropFirst(prefix.count).split(separator: "-").compactMap { Int($0) }
    guard numbers.count == 2, numbers[1] > 0 else { return nil }
    return Last(season: numbers[0], episode: numbers[1], isFinished: row[1] > 0 && row[0] / row[1] >= 0.9)
  }
}
