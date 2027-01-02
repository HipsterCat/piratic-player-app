//
//  MediaItemHeroView.swift
//  Piratic
//

import SwiftUI
import AVKit
import AVFoundation
import Combine
#if os(iOS) || os(visionOS)
import Network
#endif
#if os(tvOS)
import UIKit
#endif
import PiraticUI
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticMetadata
import PiraticLogging

/// Loads the trailer alongside the artwork and reports when it is actually ready to
/// show, so the hero only swaps once there is something to swap to.
@MainActor
final class TrailerPreviewModel: ObservableObject {

  @Published private(set) var player: AVPlayer?
  /// Loaded and past any opening logo: the video is shown (`TrailerIntroReport`).
  @Published private(set) var isReady: Bool = false
  /// The hero's layer has a frame of it on screen (`TrailerVideoLayer.onShowing`). A stream
  /// can be ready and never draw one: the still stayed, and so must what is about the still
  /// (the bar had a speaker button over a plain picture, Sasha, 2026-12-25).
  @Published private(set) var isFrameShown: Bool = false
  /// The trailer is what the hero shows now, not the still.
  var isShowing: Bool { player != nil && isReady && isFrameShown }
  /// Taken live from another surface that had it on screen (the Home banner opening into
  /// the title's page): this surface's own layer has not drawn it yet, and will within a
  /// frame or two. The bar's buttons do not wait for that — they were on the page before
  /// and are on this one from its first frame, instead of leaving and coming back half a
  /// second later (Sasha, 2026-12-30). Over once this layer draws, or never does.
  @Published private(set) var arrivedShowing = false
  /// The bar has the trailer's buttons: it shows, it is being loaded again under someone
  /// watching, or it came over from a surface that showed it.
  var holdsBarButtons: Bool { isShowing || isReloading || (player != nil && isReady && arrivedShowing) }
  /// On its way — loading its reserve, or loading again after a stall — with the still up.
  var isPreparing: Bool { player != nil && !isShowing && !isExpanded && !isFrameOverdue }
  /// Someone was watching it and it stopped: the bar's buttons stay, with a spinner. One not
  /// seen yet is only the still, no buttons and no spinner (Sasha, 2026-12-26).
  var isReloading: Bool { isStalled && isPreparing }
  /// Stopped with its picture on screen, and not back on screen since.
  @Published private(set) var isStalled = false
  /// Ready, but no frame came (`AmbientTrailerReserve.framePatience`).
  @Published private(set) var isFrameOverdue = false
  /// Loads the reserve, then watches that the picture keeps moving.
  private var reserveTask: Task<Void, Never>?
  /// The title's other trailers, best first: tried when this one's server does not deliver.
  private var alternatives: [HeroTrailerStream] = []
  /// Streams given up on lately, and when.
  private static var failures: [URL: Date] = [:]
  /// When the current reserve started loading.
  private var loadingSince = ContinuousClock.now
  private var stalls = 0
  /// Loaded and playing hidden while the frame reader looks past an opening logo.
  private var isLoaded = false
#if !os(macOS)
  /// Draws the trailer while no view does (`TrailerIntroReport.standInLayer`).
  private var standInLayer: AVPlayerLayer?
#endif
  /// Off once someone asks for the sound — the bar's speaker or full screen.
  @Published private(set) var isMuted: Bool = true
  /// What the bar's speaker was last set to, for every trailer after it until the app is
  /// closed; a launch starts silent (Sasha, 2027-01-01).
  static var isSessionSoundOn = false
  /// False for the trailers' row: its cards play on hover with no speaker to silence them.
  var followsSessionSound = true
  /// False for a cut without a sound track (ivi's background loop): no speaker for it
  /// (Sasha, 2026-12-10).
  @Published private(set) var hasSound: Bool = true
  /// Shown full screen (iOS) or in the player window (Mac) — `setFullScreen`.
  @Published private(set) var isExpanded: Bool = false
  /// The title's name, for the Mac player window the trailer continues in.
  var displayTitle: String = ""

  /// **One trailer player in the app.** The title page and every Home hero each have a
  /// model, but only the one that started last owns playback (`holder`). Pushing the
  /// same title from the Home banner into Details *adopts* the live `AVPlayer` and its
  /// item — no stop, no new buffer, no blink (`adoptLiveIfPossible`). The other model
  /// stays a passenger so its layer can keep drawing through the push. A stack of
  /// cached title pages never decodes side by side.
  private static weak var holder: TrailerPreviewModel?
  /// The surface that still draws the player after handing ownership away.
  private static weak var passenger: TrailerPreviewModel?
  /// Who should own the live player (`AmbientTrailerHandoff`).
  static var handoff = AmbientTrailerHandoff()
  /// Home banner vs title page — the handoff machine's surface.
  var surface: AmbientTrailerSurface = .details
  /// The title this player is for; handoff matches on it even before the URL resolves.
  private(set) var itemID: Int?
  private var holdTask: Task<Void, Never>?
  /// Another surface owns playback; this one may still show the same player on its layer.
  private var isPassenger = false
  /// What this model was playing when another took the player.
  private var yieldedURL: URL?
  private var yieldedTime: CMTime?
  /// `yieldedURL` was playing when another model took the player (not a start that waited).
  private var yieldedIsResume = false
  /// Where the trailer goes once its item is ready, before it shows. Kept until the seek
  /// is done, so a page that takes the live player meanwhile finishes it.
  private var pendingSeek: CMTime?
  /// The player `pendingSeek` is being carried out on.
  private var seekingPlayer: ObjectIdentifier?
  /// Where the source says `url`'s own picture begins: a trailer dropped for a film, or
  /// given away before it was ready, starts again there and not on the service's logo.
  private var sourceStart: (url: URL, time: CMTime)?

  /// The same player, presented full screen with its sound (tvOS: Up; iPhone / iPad: the
  /// a press on the picture). The page under it stops counting: its own disappearance, the
  /// hero scrolling, Low Power Mode or heat no longer pause or drop what someone asked to
  /// watch.
  private var isFullScreen = false
  /// The trailer ran out while full screen: the presentation keeps its last frame and
  /// its replay, and the artwork comes back once it closes.
  private var endedWhileFullScreen = false

  private var statusObservation: NSKeyValueObservation?
#if os(macOS)
  /// Keeps the muted trailer's output off the AirPods — `start`.
  private var muteObservation: NSKeyValueObservation?
#endif
  private var endObserver: Any?
  private var startedURL: URL?
  /// False while the hero is scrolled off screen. Playback is gated on it rather than
  /// started unconditionally, so a trailer that becomes ready after the page has been
  /// scrolled past never starts decoding in the first place.
  private var isActive = true
  /// True while the page is off screen (another section, a page pushed over it). The
  /// player is kept, paused, so coming back resumes it rather than starting over.
  private var isSuspended = false
  private var canPlay: Bool {
#if os(iOS) || os(visionOS)
    if isFullScreen { return !isBackgrounded }
    return isActive && !isSuspended && !isBackgrounded
#else
    isFullScreen || (isActive && !isSuspended)
#endif
  }

  /// Plays or pauses to match the gates above. Only the holder touches rate: a
  /// passenger's disappear / overlay must not pause the live player it handed off.
  private func applyPlayback() {
    guard Self.holder === self else {
      if player == nil, !isPassenger { reclaimIfYielded() }
      return
    }
    guard let player else {
      reclaimIfYielded()
      return
    }
    if isReady || isLoaded, canPlay {
      player.play()
    } else {
      player.pause()
    }
  }

#if !os(tvOS)
  /// While anything plays (`PlaybackSession`: the Mac player window, the iPhone's
  /// full-screen player, either one's Picture in Picture), the hero is the still
  /// artwork: the trailer is dropped, and comes back from the top once the film is
  /// closed (Sasha, 2026-11-21). The Mac page stays on screen under its player window and
  /// never suspends; on iOS the player is presented over the page, which does not
  /// disappear for it either.
  private var isPlayerActive = false
  /// iOS: Low Power Mode, Reduce Motion, Auto-Play Video Previews off, Low Data Mode or
  /// cellular — `AmbientVideoPolicy`. Held exactly like a playing film.
  private var isPolicyHeld = false
  private var isHeld: Bool { isPlayerActive || (isPolicyHeld && !isFullScreen) }
  /// The trailer asked for (or dropped) while held.
  private var deferredURL: URL?
  private var observations: Set<AnyCancellable> = []

  init() {
    PlaybackSession.shared.managerChanges
      .map { $0 != nil }
      .removeDuplicates()
      .sink { [weak self] active in
        MainActor.assumeIsolated {
          self?.isPlayerActive = active
          self?.updateHold()
        }
      }
      .store(in: &observations)
#if os(iOS) || os(visionOS)
    AmbientVideoPolicy.shared.$allowsAutoplay
      .removeDuplicates()
      .sink { [weak self] allows in
        MainActor.assumeIsolated {
          self?.isPolicyHeld = !allows
          self?.updateHold()
        }
      }
      .store(in: &observations)
    // iOS pauses a video layer's player when the app goes to the background and never
    // resumes it; this is what brings the trailer back with the app.
    NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.setBackgrounded(true) } }
      .store(in: &observations)
    NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.setBackgrounded(false) } }
      .store(in: &observations)
#endif
  }

  private func updateHold() {
    if isHeld {
      // `stop()` forgets an abandoned start; a held trailer keeps its URL to come back.
      let resume = startedURL ?? deferredURL
      if player != nil { stop() }
      deferredURL = resume
    } else if let url = deferredURL {
      deferredURL = nil
      start(url: url)
    } else {
      // A trailer that gave its player away while held comes back where it was.
      reclaimIfYielded()
    }
  }
#endif

#if os(iOS) || os(visionOS)
  private var isBackgrounded = false

  private func setBackgrounded(_ backgrounded: Bool) {
    guard isBackgrounded != backgrounded else { return }
    isBackgrounded = backgrounded
    applyPlayback()
  }
#endif

  /// Another model started a *different* trailer: let go of the player, remembering the frame.
  private func yieldPlayer() {
    guard let player, let startedURL else { return }
    yieldedURL = startedURL
    // Still behind its opening logo (hidden): taken back as a fresh start, read again.
    yieldedTime = isReady ? player.currentTime() : nil
    yieldedIsResume = isReady
    teardown()
    self.startedURL = nil
  }

  /// The live player moves to another surface without stopping. This model keeps the
  /// published player so its layer stays up through a push, but it no longer owns rate.
  /// Holder stays until `adopt(from:)` takes it — nilling it here left Details with
  /// nobody to adopt from and a 3 s lead-in restart.
  func becomePassenger() {
    guard player != nil else { return }
    isPassenger = true
    Self.passenger = self
  }

  /// Take the live `AVPlayer` (and its item) from whoever holds it, if it is this title.
  /// Used when Details opens from the Home banner, and when Home comes back.
  @discardableResult
  func adoptLiveIfPossible(itemID: Int, url: URL? = nil) -> Bool {
    if let other = liveSource(otherThan: self), matches(other, itemID: itemID, url: url) {
      adopt(from: other)
      return true
    }
    if self.player != nil, url.map({ startedURL == $0 }) ?? (self.itemID == itemID) {
      isPassenger = false
      Self.holder = self
      applyPlayback()
      return true
    }
    return false
  }

  private func liveSource(otherThan selfModel: TrailerPreviewModel) -> TrailerPreviewModel? {
    if let holder = Self.holder, holder !== selfModel, holder.player != nil { return holder }
    if let passenger = Self.passenger, passenger !== selfModel, passenger.player != nil { return passenger }
    return nil
  }

  /// What `other` is playing decides, never what this model asks for: compared with its own
  /// `itemID` it matched any live trailer, and a series opened after a film kept playing the
  /// film's (Sasha, 2026-12-22). A known stream must be that very stream.
  private func matches(_ other: TrailerPreviewModel, itemID: Int, url: URL?) -> Bool {
    url.map { other.startedURL == $0 } ?? (other.itemID == itemID)
  }

  private func adopt(from other: TrailerPreviewModel) {
    holdTask?.cancel()
    holdTask = nil
    if player != nil, player !== other.player {
      teardown()
    }
    player = other.player
    startedURL = other.startedURL
    itemID = other.itemID ?? itemID
    isReady = other.isReady
    isLoaded = other.isLoaded
    arrivedShowing = other.isShowing || other.arrivedShowing
    reserveTask?.cancel()
    isFrameOverdue = false
    alternatives = other.alternatives
    loadingSince = other.loadingSince
    stalls = other.stalls
    isStalled = other.isStalled
    isMuted = other.isMuted
    hasSound = other.hasSound
    // Not yet past the logo: this model does the seek, before anything shows.
    pendingSeek = other.pendingSeek
    seekingPlayer = nil
    other.pendingSeek = nil
    other.seekingPlayer = nil
    sourceStart = other.sourceStart
    isActive = true
    isSuspended = false
    isPassenger = false
    yieldedURL = nil
    yieldedTime = nil
    other.becomePassenger()
    Self.holder = self
    if let itemID, let startedURL {
      _ = Self.handoff.claim(surface, identity: AmbientTrailerIdentity(itemID: itemID, url: startedURL),
                             urlExpired: false)
    }
    attachItemObservers()
    if !other.isFullScreen { applySessionSound() }
    applyPlayback()
    guard let player else { return }
    if isReady || isLoaded { watchForStalls(player) } else { fillReserve(player) }
  }

  /// Back on screen after another model took the player: adopt it live when it is still
  /// this title, otherwise start the same URL from where it was left.
  private func reclaimIfYielded() {
    if let itemID, adoptLiveIfPossible(itemID: itemID) { return }
    guard let url = yieldedURL, canPlay else { return }
#if !os(tvOS)
    guard !isHeld else { return }
#endif
    let time = yieldedTime
    yieldedURL = nil
    yieldedTime = nil
    let wasPlaying = yieldedIsResume
    yieldedIsResume = false
    start(url: url, itemID: itemID, resumeAt: time, isResume: wasPlaying)
  }

  /// Plays the trailer muted behind the artwork. A repeat call for the URL already
  /// running is ignored, so a re-rendered hero doesn't restart it from the top.
  /// `resumeAt`: the frame it shows first (a trailer taken back from another model).
  /// `hasSound`: nil keeps what the trailer had (a held or reclaimed one coming back).
  /// `alternatives`: the title's other trailers, nil keeps them (`giveUp`).
  /// `isResume`: `resumeAt` is where it was left, kept as is and read for no logo.
  func start(url: URL, itemID: Int? = nil, hasSound: Bool? = nil, resumeAt: CMTime? = nil, isResume: Bool = false,
             alternatives: [HeroTrailerStream]? = nil) {
    if let alternatives { self.alternatives = alternatives }
    // Failed a moment ago, or its server did for another title: the next one first. A
    // server that failed is still tried when the title has nothing else.
    if Self.failedRecently(url) || (Self.serverFailedRecently(url) && nextAlternative(after: url) != nil) {
      if let itemID { self.itemID = itemID }
      if let next = nextAlternative(after: url) {
        start(url: next.url, itemID: itemID, hasSound: next.hasSound, resumeAt: next.startAt)
      } else {
        teardown()
        startedURL = nil
      }
      return
    }
    if let itemID { self.itemID = itemID }
    if AmbientTrailerURL.isExpired(url) {
      teardown()
      return
    }
    if let hasSound, self.hasSound != hasSound { self.hasSound = hasSound }
    // Same live player, same stream: take it without rebuilding (banner → Details).
    if let itemID, adoptLiveIfPossible(itemID: itemID, url: url) { return }
    if startedURL == url, player != nil {
      isPassenger = false
      Self.holder = self
      applyPlayback()
      return
    }
    if !isResume, let resumeAt, resumeAt.isValid { sourceStart = (url, resumeAt) }
    // A position in the first second, or on TVOE's logo, is not restored (`pendingSeek`):
    // that is a fresh start.
    let logoEnd = HeroTrailerSource.introSkip(for: url)?.seconds ?? 0
    let isResume = isResume && (resumeAt.map { $0.isValid && $0.seconds > max(1, logoEnd) } ?? false)
    // A fresh preview: past TVOE's logo, the source's card, and what an earlier preview of
    // this stream measured as its logo.
    let resumeAt = isResume ? resumeAt
      : HeroTrailerSource.start(for: url, from: sourceStart.flatMap { $0.url == url ? $0.time : nil })
#if !os(tvOS)
    if isHeld {
      deferredURL = url
      return
    }
#endif
    guard startedURL != url else { return }
    // A trailer someone expanded keeps the player: this one waits to take it back.
    if let other = Self.holder, other !== self, other.isExpanded {
      teardown()
      startedURL = nil
      yieldedURL = url
      yieldedTime = resumeAt
      yieldedIsResume = isResume
      return
    }
    teardown()
    yieldedURL = nil
    yieldedTime = nil
    startedURL = url
    pendingSeek = resumeAt.flatMap { $0.isValid && $0.seconds > 1 ? $0 : nil }
    if let other = Self.holder, other !== self { other.yieldPlayer() }
    Self.holder = self
    isPassenger = false
    if let itemID {
      _ = Self.handoff.claim(surface, identity: AmbientTrailerIdentity(itemID: itemID, url: url),
                             urlExpired: false)
    }

#if os(iOS) || os(visionOS)
    // `.ambient` before the first frame: a muted player under `.playback` (what the app
    // is left in after a film) or the default `.soloAmbient` still stops the music
    // someone has playing.
    PlaybackAudioSession.prepareAmbientPreview()
#endif
    let item = AVPlayerItem(url: url)
    // Behind a title, not a film: at most 1080p and ~12 Mbit/s peak (`AmbientTrailerChrome`).
    item.preferredMaximumResolution = AmbientTrailerChrome.maximumResolution
    item.preferredPeakBitRate = AmbientTrailerChrome.peakBitRate
    // A ladder whose 1080p rung declares less than its 720p one (TVOE) settles on 720p
    // for good: the cap leaves the sharpest rung on top.
    HLSLadderCap.apply(to: item, url: url)
    item.preferredForwardBufferDuration = AmbientTrailerReserve.forwardBuffer
    loadingSince = .now
    // No subtitles in a preview: muted, the system's «Show when muted» captions (27's
    // generated ones among them) assume English speech and run over the artwork (Sasha,
    // 2026-12-10). Criteria off before the item is handed over, as the film player does;
    // the legible group left empty once it loads. Full screen still offers them in AVKit.
    // Ambient preview never copies `preferredDisplayCriteria` onto the screen — that
    // HDMI resync blacks Apple TV for a beat (`AmbientTrailerChrome`).
    let player = AVPlayer()
    player.appliesMediaSelectionCriteriaAutomatically = false
    player.isMuted = true
#if DEBUG
    // Checks press the speaker without a sound from the machine they run on.
    if UserDefaults.standard.bool(forKey: "PIRATICMuted") { player.volume = 0 }
#endif
    player.replaceCurrentItem(with: item)
    if isResume { TrailerIntroReport.skipIntro(of: player) }
    isMuted = true
    Task { [weak item] in
      guard let asset = item?.asset,
            let legible = try? await asset.loadMediaSelectionGroup(for: .legible) else { return }
      item?.select(nil, in: legible)
    }
#if os(macOS)
    // Muted, it still starts audio output: on the Mac's own speakers, not the AirPods
    // (`MutedPreviewAudioRoute`). Heard (`setMuted`, full screen, AVKit's own volume
    // control in the player window): the system's output. Muted again: off them again.
    player.audioOutputDeviceUniqueID = MutedPreviewAudioRoute.builtInOutputUID()
    let playerID = ObjectIdentifier(player)
    muteObservation = player.observe(\.isMuted, options: [.new]) { [weak self] _, _ in
      Task { @MainActor in
        guard let self, let player = self.player, ObjectIdentifier(player) == playerID else { return }
        player.audioOutputDeviceUniqueID = player.isMuted ? MutedPreviewAudioRoute.builtInOutputUID() : nil
      }
    }
#endif
    // Nothing here is worth keeping the screen awake for — the real player is.
#if !os(visionOS)
    player.preventsDisplaySleepDuringVideoPlayback = false
#endif
    // The artwork comes back at the end rather than the trailer looping.
    player.actionAtItemEnd = .pause
    self.player = player
    attachItemObservers()
    fillReserve(player)
  }

  /// Observed on the item: `\.currentItem?.status` through the player is a key path
  /// through an optional and does not reliably deliver. Re-attached after a live
  /// handoff so the new owner sees end / failure.
  private func attachItemObservers() {
    statusObservation?.invalidate()
    statusObservation = nil
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    guard let item = player?.currentItem else { return }
    let observed = ObjectIdentifier(item)
    statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
      let status = item.status
      Task { @MainActor in
        guard let self, self.isCurrent(observed), Self.holder === self else { return }
        self.handle(status: status)
      }
    }
    endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                        object: item,
                                                        queue: .main) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.isCurrent(observed), Self.holder === self else { return }
        if self.isFullScreen {
          self.endedWhileFullScreen = true
        } else {
#if os(iOS) || os(visionOS)
          if !self.isMuted { PlaybackAudioSession.deactivate() }
#endif
          self.finishPlayback()
        }
      }
    }
  }

  /// Pauses rather than tears down when the hero scrolls away: the player stays
  /// warm so scrolling back up resumes mid-trailer, while the backdrop hides the
  /// layer and shows a blurred still. Stopping the decode is what keeps the seasons
  /// rail from stuttering under a live `AVPlayerLayer`.
  func setActive(_ active: Bool) {
    guard isActive != active else { return }
    isActive = active
    applyPlayback()
  }

#if os(tvOS)
  private static weak var heldByScreenSaver: TrailerPreviewModel?

  /// The app's one trailer waits while the screen saver covers it, wherever it plays: a banner
  /// or a title page also hears it from focus, a rail's card does not.
  static func screenSaverCovers(_ covers: Bool) {
    if covers {
      guard let holder, holder.isActive, holder.player != nil else { return }
      heldByScreenSaver = holder
      holder.setActive(false)
    } else {
      heldByScreenSaver?.setActive(true)
      heldByScreenSaver = nil
    }
  }
#endif

  /// Slide exit: pause, keep the current frame, drop the player after ~1 s unless
  /// this title is claimed again (`AmbientTrailerChrome.slideHoldDuration`).
  func pauseAndHold() {
    player?.pause()
    isActive = false
    holdTask?.cancel()
    let command = Self.handoff.release(surface, reason: .slideExit)
    guard case .pauseAndHold(let generation) = command else { return }
    let itemID = self.itemID
    holdTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(AmbientTrailerChrome.slideHoldDuration))
      guard !Task.isCancelled, let self else { return }
      let elapsed = Self.handoff.holdElapsed(generation)
      guard case .teardownHold = elapsed, self.itemID == itemID, Self.holder === self || self.player != nil else { return }
      if Self.holder === self { self.teardown() }
    }
  }

  /// Cancel a slide-exit hold and play again (the user turned back onto this title).
  func cancelHoldAndResume() {
    holdTask?.cancel()
    holdTask = nil
    isActive = true
    isPassenger = false
    // With no player of its own it is not the holder yet: `applyPlayback` takes it back,
    // and the model that has it now must be told to let go.
    if player != nil { Self.holder = self }
    applyPlayback()
  }

  private func handle(status: AVPlayerItem.Status) {
    guard Self.holder === self else { return }
    switch status {
    case .readyToPlay:
      if let time = pendingSeek, let player {
        // The status can be reported twice: one seek at a time.
        guard seekingPlayer != ObjectIdentifier(player) else { return }
        seekingPlayer = ObjectIdentifier(player)
        seekThenReveal(player, to: time)
        return
      }
      // `fillReserve` is already waiting for it.
      break
    case .failed:
      // The title's next source, or the artwork stays in place.
      giveUp()
    default:
      break
    }
  }

  /// Shown only once it is on the frame it was asked for, not from the top first. A seek cut
  /// short is tried once more; failing again leaves the artwork, never the service's logo.
  private func seekThenReveal(_ player: AVPlayer, to time: CMTime, isRetry: Bool = false) {
    let seeking = ObjectIdentifier(player)
    player.seek(to: time, toleranceBefore: .zero, toleranceAfter: CMTime(value: 1, timescale: 2)) { [weak self] finished in
      Task { @MainActor in
        // Another page that took the player meanwhile seeks it itself (`adopt`).
        guard let self, Self.holder === self, self.seekingPlayer == seeking,
              let player = self.player, ObjectIdentifier(player) == seeking else { return }
        if finished {
          self.pendingSeek = nil
          // `fillReserve` goes on from here.
          self.seekingPlayer = nil
        } else if !isRetry {
          self.seekThenReveal(player, to: time, isRetry: true)
        } else {
          self.giveUp()
        }
      }
    }
  }

  /// Hands the preview over to the full-screen presentation and back. It is the same
  /// `AVPlayer` either way — that is the whole point of the gesture, the trailer keeps
  /// running rather than starting over — so all that changes is the sound and whether
  /// it is worth keeping the screen awake for. Full screen always opens with sound; back in
  /// the hero the bar's choice holds again, and muting in full screen counts as one
  /// (Sasha, 2027-01-01).
  func setFullScreen(_ fullScreen: Bool) {
    guard isFullScreen != fullScreen else { return }
    // The player's own flag: AVKit's controls mute it without this model.
    if !fullScreen, player?.isMuted == true { Self.isSessionSoundOn = false }
    isFullScreen = fullScreen
    isExpanded = fullScreen
#if !os(macOS)
    // The hero's layer goes while expanded and reports afresh; the Mac keeps its own.
    if fullScreen { isFrameShown = false }
#endif
#if !os(visionOS)
    player?.preventsDisplaySleepDuringVideoPlayback = fullScreen
#endif
    if !fullScreen, endedWhileFullScreen {
      endedWhileFullScreen = false
      finishPlayback()
#if os(iOS) || os(visionOS)
      PlaybackAudioSession.prepareAmbientPreview()
#endif
    } else {
      setMuted(!fullScreen && !wantsSound)
      applyPlayback()
    }
#if !os(tvOS)
    // A hold that came up meanwhile (Low Power Mode, heat) applies now.
    if !fullScreen { updateHold() }
#endif
  }

  /// The bar's speaker: this trailer and every one after it.
  func chooseSound(on: Bool) {
    Self.isSessionSoundOn = on
    setMuted(!on)
  }

  private var wantsSound: Bool { Self.isSessionSoundOn && followsSessionSound && hasSound }

  /// Only for a trailer on show: one still hidden behind the picture must not be heard.
  private func applySessionSound() {
    guard isReady, !isFullScreen, let player, Self.holder === self else { return }
    let muted = !wantsSound
    if player.isMuted != muted || isMuted != muted { setMuted(muted) }
  }

  /// The sound without leaving the page. Unmuted, the trailer is media
  /// someone chose to hear: `.playback` (through the Ring/Silent switch, taking over from
  /// music); muted again, back to `.ambient`.
  private func setMuted(_ muted: Bool) {
    guard let player else { return }
#if os(macOS)
    // The system's output before the sound comes on, so none of it reaches the built-in
    // speakers; the `isMuted` observation in `start` covers AVKit's own volume control.
    if !muted { player.audioOutputDeviceUniqueID = nil }
#endif
    player.isMuted = muted
    if isMuted != muted { isMuted = muted }
#if os(iOS) || os(visionOS)
    if muted {
      PlaybackAudioSession.prepareAmbientPreview()
    } else {
      PlaybackAudioSession.activate()
    }
#endif
  }

  /// The page left the screen / came back. Unlike `stop`, the trailer resumes where it
  /// was: the page kept in its section (`MediaItemModelCache`) comes back as it was.
  /// On a pop back to the Home banner, the passenger (Home) takes the live player
  /// without a pause.
  func setSuspended(_ suspended: Bool) {
    if suspended, !isPassenger,
       let passenger = Self.passenger, passenger !== self,
       passenger.player === player || passenger.itemID == itemID {
      passenger.adopt(from: self)
      isSuspended = true
      return
    }
    guard isSuspended != suspended else { return }
    isSuspended = suspended
    applyPlayback()
  }

  /// Drops back to the artwork and forgets what was playing: the real player took over.
  func stop() {
    teardown()
    startedURL = nil
    yieldedURL = nil
    yieldedTime = nil
#if !os(tvOS)
    // A start waiting on a hold is abandoned too: it must not build its player later.
    deferredURL = nil
#endif
  }

  /// Another model has the player and this one will take it back on screen.
  var hasYielded: Bool { yieldedURL != nil }

  /// Plays or pauses to match the gates again — after AVKit paused the player on its
  /// way out of a presentation.
  func reapplyPlayback() {
    applyPlayback()
  }

  /// The URL running (or waiting on a hold), for a caller that swaps trailers.
  var currentURL: URL? { startedURL }

  /// The second a trailer not shown yet will open on.
  var pendingStart: CMTime? { pendingSeek }

  /// From the start of loading: paused behind the still until enough is loaded to play on
  /// without stopping (`AmbientTrailerReserve`). A source that cannot get there gives way
  /// to the title's next one.
  private func fillReserve(_ player: AVPlayer) {
    reserveTask?.cancel()
    reserveTask = Task { [weak self, weak player] in
      let step = 0.25
      var waited = 0.0
      var idle = 0.0
      var most = 0.0
      while !Task.isCancelled {
        guard let self, let player, self.player === player, let item = player.currentItem else { return }
        // Another surface owns it meanwhile: that one fills it. A paused page only loads.
        if Self.holder === self {
          let isOpen = item.status == .readyToPlay && self.pendingSeek == nil
          let ahead = isOpen ? Self.secondsAhead(item) : 0
          // Opened full screen: someone asked to watch it, AVKit shows its own waiting.
          if isOpen, self.isFullScreen || Self.hasReserve(item, ahead: ahead, since: self.loadingSince) {
            self.revealPastIntro(player)
            self.watchForStalls(player)
            return
          }
          if self.canPlay {
            waited += step
            idle = ahead > most + 0.1 ? 0 : idle + step
            most = max(most, ahead)
          }
          let idleLimit = isOpen ? AmbientTrailerReserve.idlePatience : AmbientTrailerReserve.openPatience
          if waited >= AmbientTrailerReserve.patience || idle >= idleLimit {
            self.giveUp()
            return
          }
        }
        try? await Task.sleep(for: .seconds(step))
      }
    }
  }

  private static func secondsAhead(_ item: AVPlayerItem) -> Double {
    let now = item.currentTime().seconds
    // Half a second of slack: after a seek the loaded range can begin just past the playhead.
    let loaded = item.loadedTimeRanges.map(\.timeRangeValue)
      .first { $0.start.seconds <= now + 0.5 && $0.end.seconds > now }
    return loaded.map { $0.end.seconds - now } ?? 0
  }

  private static func hasReserve(_ item: AVPlayerItem, ahead: Double, since start: ContinuousClock.Instant) -> Bool {
    if ahead > 0, item.isPlaybackBufferFull { return true }
    return AmbientTrailerReserve.isEnough(ahead: ahead,
                                          remaining: item.duration.seconds - item.currentTime().seconds,
                                          loadingFor: start.duration(to: .now) / .seconds(1))
  }

  /// This source does not play: the title's next one, from another server, or the still.
  private func giveUp() {
    if let startedURL { Self.failures[startedURL] = Date() }
    guard !isFullScreen, let next = nextAlternative(after: startedURL) else {
      finishPlayback()
      return
    }
    // The surface it was opened from lets the dead player go, as at a trailer's end.
    if let passenger = Self.passenger, passenger !== self, passenger.player === player {
      passenger.teardown()
    }
    let wasStalled = isStalled
    start(url: next.url, hasSound: next.hasSound, resumeAt: next.startAt, alternatives: alternatives)
    // Swapped under someone who was watching: the buttons wait for the new one too.
    if wasStalled, player != nil { isStalled = true }
  }

  private func nextAlternative(after url: URL?) -> HeroTrailerStream? {
    alternatives.first {
      $0.url.host() != url?.host() && !Self.serverFailedRecently($0.url) && !AmbientTrailerURL.isExpired($0.url)
    }
  }

  private static func serverFailedRecently(_ url: URL) -> Bool {
    failures.keys.contains { $0.host() == url.host() && failedRecently($0) }
  }

  static func failedRecently(_ url: URL) -> Bool {
    failures[url].map { Date().timeIntervalSince($0) < AmbientTrailerReserve.failureMemory } ?? false
  }

  /// A trailer that should be moving and is not — out of data, or paused by someone else —
  /// gives the picture back to the still, loads a new reserve and only then returns.
  private func watchForStalls(_ player: AVPlayer) {
    reserveTask?.cancel()
    reserveTask = Task { [weak self, weak player] in
      let step = 0.5
      var last: Double?
      var still = 0.0
      var frameless = 0.0
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(step))
        guard !Task.isCancelled, let self, let player, self.player === player,
              let item = player.currentItem else { return }
        guard Self.holder === self, self.canPlay, !self.isFullScreen else {
          last = nil
          still = 0
          continue
        }
        frameless = self.isReady && !self.isFrameShown ? frameless + step : 0
        let overdue = frameless >= AmbientTrailerReserve.framePatience
        if self.isFrameOverdue != overdue { self.isFrameOverdue = overdue }
        if overdue, self.arrivedShowing { self.arrivedShowing = false }
        if self.isStalled, self.isShowing { self.isStalled = false }
        let now = player.currentTime().seconds
        let left = item.duration.seconds - now
        // On its last frame it is over, not stalled.
        if now != last || (left.isFinite && left < step) {
          last = now
          still = 0
          continue
        }
        if player.rate == 0 { player.play() }
        still += step
        guard still >= AmbientTrailerReserve.stallAfter else { continue }
        self.stalls += 1
        if self.isShowing { self.isStalled = true }
        guard self.stalls <= AmbientTrailerReserve.maxStalls else {
          self.giveUp()
          return
        }
        player.pause()
        self.isLoaded = false
        self.isReady = false
        self.isFrameShown = false
        if self.arrivedShowing { self.arrivedShowing = false }
        self.loadingSince = .now
        self.fillReserve(player)
        return
      }
    }
  }

  /// Plays it hidden while the frame reader looks past an opening logo (Sasha, 2026-12-10),
  /// then shows it: everything that follows `isReady` (the still giving way, the shades,
  /// the banner's dots) waits for the film's own picture.
  private func revealPastIntro(_ player: AVPlayer) {
    isLoaded = true
#if !os(macOS)
    standInLayer = TrailerIntroReport.standInLayer(for: player)
#endif
    applyPlayback()
    let playerID = ObjectIdentifier(player)
    TrailerIntroReport.whenPastIntro(of: player) { [weak self] in
      guard let self, let current = self.player, ObjectIdentifier(current) == playerID,
            // Not while a stall is being refilled.
            self.isLoaded, !self.isReady else { return }
      self.isReady = true
      self.applySessionSound()
      self.applyPlayback()
    }
  }

  /// The hero's layer for `player` drew its first frame, or lost it.
  func noteFrameShown(_ shown: Bool, of player: AVPlayer) {
    guard self.player === player, isFrameShown != shown else { return }
    isFrameShown = shown
    if shown, arrivedShowing { arrivedShowing = false }
  }

  /// The trailer ran out or failed. The surface it came from lets go of it too: left with
  /// the player, it came back on the last frame, with buttons for a trailer that is over.
  private func finishPlayback() {
    if let passenger = Self.passenger, passenger !== self, passenger.player === player {
      passenger.teardown()
    }
    teardown()
  }

  private func isCurrent(_ itemID: ObjectIdentifier) -> Bool {
    player?.currentItem.map(ObjectIdentifier.init) == itemID
  }

  private func teardown() {
    holdTask?.cancel()
    holdTask = nil
    let shared = Self.holder !== self && Self.holder?.player === player && player != nil
    if Self.holder === self {
      Self.holder = nil
      _ = Self.handoff.release(surface, reason: .stop)
    }
    if Self.passenger === self { Self.passenger = nil }
    pendingSeek = nil
    seekingPlayer = nil
#if !os(macOS)
    standInLayer = nil
#endif
    if !shared { player?.pause() }
    reserveTask?.cancel()
    reserveTask = nil
    stalls = 0
    if isStalled { isStalled = false }
    if isFrameOverdue { isFrameOverdue = false }
    isReady = false
    isFrameShown = false
    if arrivedShowing { arrivedShowing = false }
    isLoaded = false
    isMuted = true
    endedWhileFullScreen = false
    isPassenger = false
    statusObservation?.invalidate()
    statusObservation = nil
#if os(macOS)
    muteObservation?.invalidate()
    muteObservation = nil
#endif
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    player = nil
  }

  isolated deinit {
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
    }
    statusObservation?.invalidate()
#if os(macOS)
    muteObservation?.invalidate()
#endif
  }
}

#if os(tvOS)
/// The corner poster gives way to the trailer playing behind the page (Sasha,
/// 2026-12-25). Reads the stage itself, so the hero is not rebuilt for it.
private struct HiddenUnderBackdropTrailer: ViewModifier {
  let key: String
  @Environment(\.pageBackdropStage) private var backdropStage

  func body(content: Content) -> some View {
    let isPlaying = backdropStage?.isVideoShowing(for: key) == true
    content
      .opacity(isPlaying ? 0 : 1)
      .animation(.easeInOut(duration: 0.6), value: isPlaying)
  }
}

/// Watches the ambient trailer without rebuilding the hero chrome. `@ObservedObject`
/// on `MediaItemHeroView` itself re-ran the action row (and an open `…` Menu) every
/// time `isReady` / `player` published.
private struct HeroTrailerBackdropBridge: View {
  @ObservedObject var trailer: TrailerPreviewModel
  let itemID: Int
  @Environment(\.pageBackdropStage) private var backdropStage

  var body: some View {
    Color.clear
      .frame(width: 0, height: 0)
      .accessibilityHidden(true)
      .onChange(of: trailer.isReady ? trailer.player.map(ObjectIdentifier.init) : nil, initial: true) { _, _ in
        backdropStage?.setVideo(trailer.isReady ? trailer.player : nil,
                                for: Route.backdropKey(itemID: itemID))
      }
  }
}
#endif

#if os(iOS) || os(visionOS)
/// Whether a video may start by itself behind the hero on this iPhone / iPad now — one
/// instance for every page, so a stack of cached title pages shares one path monitor.
///
/// Off while any of these holds, and back on (the trailer restarts from the top) once
/// none does:
/// - Settings › Accessibility › Motion › **Auto-Play Video Previews** is off
///   (`UIAccessibility.isVideoAutoplayEnabled`, the switch Apple's own apps obey), or
///   Reduce Motion is on;
/// - **Low Power Mode**, or the device is thermally serious or worse;
/// - **Low Data Mode** (`NWPath.isConstrained`) or a cellular / hotspot path
///   (`isExpensive`): a trailer is tens of megabytes nobody asked for.
@MainActor
final class AmbientVideoPolicy: ObservableObject {

  static let shared = AmbientVideoPolicy()

  @Published private(set) var allowsAutoplay = true

  /// Neither Low Data Mode nor a cellular / hotspot path; also read by the title page
  /// prefetch (`TitlePagePrefetch`).
  private(set) var isCheapNetwork = true
  /// Low Data Mode alone (`NWPath.isConstrained`).
  private(set) var isConstrainedNetwork = false
  private let monitor = NWPathMonitor()
  private var observations: Set<AnyCancellable> = []

  private init() {
    let center = NotificationCenter.default
    let names: [Notification.Name] = [
      UIAccessibility.videoAutoplayStatusDidChangeNotification,
      UIAccessibility.reduceMotionStatusDidChangeNotification,
      .NSProcessInfoPowerStateDidChange,
      ProcessInfo.thermalStateDidChangeNotification
    ]
    for name in names {
      // Power and thermal notifications arrive on an arbitrary thread.
      center.publisher(for: name)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        .store(in: &observations)
    }
    monitor.pathUpdateHandler = { [weak self] path in
      let cheap = path.status == .satisfied && !path.isConstrained && !path.isExpensive
      let constrained = path.isConstrained
      Task { @MainActor in
        guard let self else { return }
        self.isConstrainedNetwork = constrained
        guard self.isCheapNetwork != cheap else { return }
        self.isCheapNetwork = cheap
        self.refresh()
      }
    }
    monitor.start(queue: DispatchQueue(label: "piratic.ambient-video.path", qos: .utility))
    refresh()
  }

  private func refresh() {
    let process = ProcessInfo.processInfo
    let allows = UIAccessibility.isVideoAutoplayEnabled
      && !UIAccessibility.isReduceMotionEnabled
      && !process.isLowPowerModeEnabled
      && process.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
      && isCheapNetwork
    if allowsAutoplay != allows { allowsAutoplay = allows }
  }
}
#endif

// `TrailerVideoLayer` lives in PiraticUI (`HeroVideo.swift`), shared with the Home hero.

#if canImport(UIKit)
extension UIApplication {
  /// The foreground window's top-most presented controller.
  var topPresentedController: UIViewController? {
    let scenes = connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    guard var top = scene?.keyWindow?.rootViewController else { return nil }
    while let presented = top.presentedViewController, !presented.isBeingDismissed {
      top = presented
    }
    return top
  }
}
#endif

#if os(iOS) || os(visionOS)
/// The hero trailer, opened full screen by a press on the picture: the system player
/// (`AVPlayerViewController` — its own transport, scrubbing, AirPlay, swipe-down and ✕ to
/// close, and HDR / EDR output where the video has it) on the very `AVPlayer` the hero
/// plays, so it carries on with sound from the frame it was on, and back in the hero,
/// heard or muted as it was there, from wherever it was left.
enum TrailerFullScreenPresenter {

  @MainActor
  static func present(_ trailer: TrailerPreviewModel) {
    guard let player = trailer.player, let presenter = UIApplication.shared.topPresentedController else { return }
    let controller = TrailerFullScreenController()
    controller.player = player
    // The ambient player is not worth a floating window or a Now Playing card.
    controller.allowsPictureInPicturePlayback = false
    controller.updatesNowPlayingInfoCenter = false
    controller.modalPresentationStyle = .fullScreen
    controller.onDismiss = { [weak trailer] in trailer?.setFullScreen(false) }
    trailer.setFullScreen(true)
    presenter.present(controller, animated: true)
  }
}

/// Reports its own dismissal — swipe-down and ✕ both end here, which the player
/// delegate's full-screen callbacks do not cover for a modally presented controller.
final class TrailerFullScreenController: AVPlayerViewController {

  var onDismiss: (() -> Void)?

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isBeingDismissed || presentingViewController == nil else { return }
    guard let onDismiss else { return }
    self.onDismiss = nil
    // AVKit pauses the player on ✕ after this returns, which left the hero frozen on the
    // last frame (sim, 2026-11-30). Let go of the player and hand it back a turn later.
    player = nil
    Task { @MainActor in onDismiss() }
  }
}

#endif

#if !os(tvOS)
/// The playing hero trailer's sound button in the bar, a group apart from «…». A press on
/// the picture opens it full screen, so the bar has no button for that (Sasha, 2027-01-01).
///
/// A modifier of its own observing the trailer and the hero phase, so the trailer
/// becoming ready, its sound, and the hero scrolling away re-run this and not the page.
struct HeroTrailerToolbar: ViewModifier {

  @ObservedObject var trailer: TrailerPreviewModel
  var phase: MediaItemHeroPhase

  func body(content: Content) -> some View {
    content.toolbar {
      if trailer.holdsBarButtons, phase.isHeroOnScreen {
#if os(macOS)
        HeroTrailerSoundButton(trailer: trailer, isOverDarkGlass: phase.isToolbarGlassDark)
#else
        HeroTrailerSoundButton(trailer: trailer)
#endif
      }
    }
  }
}

/// The trailer's speaker, for the title page's bar and the Home page's. What it is set to
/// holds for every trailer until the app is closed (`TrailerPreviewModel.isSessionSoundOn`).
struct HeroTrailerSoundButton: ToolbarContent {
  @ObservedObject var trailer: TrailerPreviewModel
  /// Home on iOS: beside the hero's Settings gear (`.topBarTrailing`), which stays the
  /// last item in every case (Sasha, 2026-12-02); `.primaryAction` went to its right.
  var placement: ToolbarItemPlacement = .primaryAction
#if os(macOS)
  /// The page's toolbar glass is dark (`MacDarkToolbarGlass`): the glyph draws for it.
  var isOverDarkGlass = false
#endif

  private var title: LocalizedStringKey { trailer.isMuted ? "Turn Sound On" : "Turn Sound Off" }
  private var symbol: String { trailer.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill" }

  var body: some ToolbarContent {
    // A cut with no sound track has nothing to turn on.
    if trailer.hasSound {
      ToolbarItem(placement: placement) {
        Button {
          trailer.chooseSound(on: trailer.isMuted)
        } label: {
#if os(macOS)
          // The glyph keeps its place under the spinner, so the button does not move.
          Label(title, systemImage: symbol)
            .opacity(trailer.isReloading ? 0 : 1)
            .overlay {
              if trailer.isReloading { ProgressView().controlSize(.small) }
            }
            .modifier(MacGlassGlyph(isDark: isOverDarkGlass))
#else
          // iOS's bar takes only the image out of a label and drops what is drawn over it, so
          // there the spinner is the label; the bar keeps its button one size.
          if trailer.isReloading {
            ProgressView().accessibilityLabel(title)
          } else {
            Label(title, systemImage: symbol)
          }
#endif
        }
        .help(title)
        .disabled(trailer.isReloading)
      }
#if !os(visionOS)
      ToolbarSpacer(.fixed, placement: placement)
#endif
    }
  }
}
#endif

/// The item page's secondary actions, as menu content. Shared so the same list can be
/// a circle in the hero row (tvOS) or a toolbar item (iPhone / Mac) without either
/// copy drifting from the other.
struct MediaItemOverflowMenu: View {

  var isSeries: Bool
  var isWatched: Bool
  var isBookmarked: Bool
  var onWatchedToggle: () -> Void
  var onClearFromContinueWatching: () -> Void
  var onBrowseWatchlist: (() -> Void)?
  /// Only a title with something watched has anything to remove from history (Sasha,
  /// 2026-12-16: it was there on titles never watched).
  var showsRemoveFromHistory: Bool

  var body: some View {
    if showsRemoveFromHistory {
      Button(action: onClearFromContinueWatching) {
        Label("Remove from Recently Watched", systemImage: "trash")
      }
    }

    if isWatched {
      Button(action: onWatchedToggle) {
        Label("Menu_MarkUnwatched", systemImage: MediaCardContextMenus.unwatchedGlyph)
      }
    }

    if isSeries, isBookmarked, let onBrowseWatchlist {
      Button(action: onBrowseWatchlist) {
        Label("Browse My Watchlist", systemImage: "square.grid.2x2")
      }
    }
  }
}

/// Full-bleed artwork that gives way to the trailer, with the title, metadata and
/// actions laid over it — the shape the Apple TV app uses. On iPhone the picture keeps
/// its own 16:9 band and the chrome sits under it instead.
struct MediaItemHeroView: View {

  var mediaItem: MediaItem
  /// The page's focus target — the primary action claims it, so a page whose content
  /// lands late still opens at the top rather than wherever the focus engine drifted.
  @FocusState.Binding var focus: MediaItemFocusTarget?
  /// Owned by the page so the same player plays behind the artwork and in the hero's
  /// Up-to-fullscreen gesture. tvOS does not observe it on this view: `@Published`
  /// `isReady` / `player` would rebuild the action row and flicker an open `…` Menu.
  /// A tiny ``HeroTrailerBackdropBridge`` watches the player for the stack backdrop.
#if os(tvOS)
  var trailer: TrailerPreviewModel
#else
  @ObservedObject var trailer: TrailerPreviewModel
#endif
  /// iOS / macOS: pauses the ambient trailer once the hero has scrolled away. The hero
  /// never leaves the hierarchy on scroll, so this is measured rather than
  /// `onDisappear`. Read and written only inside this view. See `MediaItemHeroPhase`.
  var phase: MediaItemHeroPhase
  var linkProvider: NavigationLinkProvider
  var isWatched: Bool
  var isBookmarked: Bool
  var folders: [Bookmark]
  var folderIDsContainingItem: Set<Int>
  var onWatchedToggle: () -> Void
  /// Bulk form of the above: marks every episode of the season the primary button is
  /// pointing at. Nil collapses the checkmark back to a plain single-episode toggle.
  var onSeasonWatchedToggle: ((Season) -> Void)? = nil
  var onFolderToggle: (Bookmark) -> Void
  var onCreateFolder: ((String) -> Void)? = nil
  /// iPhone/iPad: a tap on Bookmarks adds or removes at once (`MediaItemModel.toggleBookmark`);
  /// the folder menu is the long press (Sasha, 2026-11-30). Nil keeps the menu on tap.
  var onBookmarkTap: (() -> Void)? = nil
  var onClearFromContinueWatching: () -> Void = {}
  /// Opens the Saved / watchlist tab — same destination as the CW long-press action.
  var onBrowseWatchlist: (() -> Void)? = nil
  /// Something of the title was played or marked (`MediaItemModel.isInWatchHistory`).
  var isInWatchHistory: Bool = false
  /// The viewer's own rating and its sheet, in the tvOS «…»; elsewhere the bar's has it.
  var ownScore: Int? = nil
  var onRate: (() -> Void)? = nil
  /// Series watchlist toggle for the shared context menu (not the hero checkmark).
  var isInWatchlist: Bool = false
  var onToggleWatchlist: (() -> Void)? = nil
  /// When the next episode of the season kino.pub is on comes out — ahead, or aired and
  /// not uploaded yet (`MediaItemModel.awaitedEpisodeAirDate`). Drives Follow-as-primary.
  var awaitedEpisodeAirDate: Date? = nil
  /// Nothing to play from until Кинопаб's details come (`MediaItemModel.playAwaitsDetails`):
  /// Play stands in its place with the spinner, and a press waits.
  var playAwaitsDetails: Bool = false
  /// TMDB's name and overview of the episode Play opens (`MediaItemModel.primaryEpisodeSchedule`).
  var primaryEpisodeSchedule: EpisodeSchedule? = nil
  /// `Season.id` → the number the chips show, once the episode grid has aligned.
  /// The play button uses it so it cannot say «11 сезон» while the row has no 11.
  var seasonLabels: [Int: Int] = [:]
  /// Download phase for the current playable; `nil` hides the control (flag off / TV).
  var downloadPhase: MediaActionDownloadPhase? = nil
  /// The page's bar has Download (every iPhone, landscape included): not in the row too.
  var downloadInBar = false
  var onDownload: (() -> Void)? = nil
  var onPauseDownload: (() -> Void)? = nil
  var onDeleteDownload: (() -> Void)? = nil
  /// The downloaded film's circle on iPhone: the page asks before deleting.
  var onAskDeleteDownload: (() -> Void)? = nil
  var onDownloadSeason: ((Season) -> Void)? = nil
  var onDownloadUnwatchedInSeason: ((Season) -> Void)? = nil
  var onDownloadAllEpisodes: (() -> Void)? = nil
  var onMarkUnwatchedInSeason: ((Season) -> Void)? = nil
  var onMarkAllEpisodesWatched: (() -> Void)? = nil
  /// An answer of the checkmark's menu (Apple TV).
  var onMarkWatched: ((WatchedMark) -> Void)? = nil
  /// «Убрать просмотр» in «…» (Apple TV): off the film or the whole series.
  var onRemoveWatched: (() -> Void)? = nil
  /// TMDB / Kinopoisk title logo when enrichment supplied one.
  var titleLogoURL: URL? = nil
  /// Which logo language the image route asked for (worker `lang` or default ru-first).
  var titleLogoRequestKind: TitleLogoRequestKind = .russianPreferred
  /// International / original title for the subtitle line (`heroTitlePartnerLine`).
  var titlePartnerLine: String? = nil
  /// Clean textless TMDB backdrop when enrichment supplied one.
  var preferredBackdropURL: URL? = nil
  var openingBackdropURLs: [URL] = []
  var openingPosterURL: URL? = nil
  /// The colours of the card the page was opened from (`MediaItemModel.openingColors`).
  var openingColors: ArtworkColors? = nil
  var opensFromList = false
  /// The logo blurs in when the page opens; off when the Home banner just showed it.
  var logoBlursIn: Bool = true
  /// The banner's title this page was opened from: its logo and caption fly here
  /// (`HeroFlight`). Nil when opened from anywhere else.
  var bannerItemID: Int? = nil
  /// Changes when this title's local picture cache is dropped, so the logo and
  /// backdrop load again instead of keeping the image they already decoded.
  var localCacheEpoch: Int = 0
  /// Certification from enrichment ("TV-14", "16+"). Rendered as one more capability
  /// chip in the metadata row — the item payload has no rating of its own.
  var ageRating: String? = nil
  /// TMDB's answer — air dates and status for the synopsis popup's facts line.
  var externalMetadata: TitleMetadata = TitleMetadata()
  /// The title's pages elsewhere, for the arrow in «Информация».
  var popupLinks: [InfoPopupLink] = []
  /// TMDB's leads for a title whose cast kino.pub does not list, already ranked
  /// (`MediaItemModel.externalCastNames`): ranking them here ran on every read, several
  /// times a body: up to 27 % of the main thread's busy time as such a page opened.
  var externalCastNames: [String] = []
  @Environment(\.mediaScorePlates) private var scorePlates
  @Environment(\.openURL) private var openURL
  /// False until external metadata settles. While false, the title slot stays empty
  /// (a logo is expected). Defaults to `false` so a missed flag cannot paint the
  /// lettered title and then swap it for a logo. Previews that want the name pass
  /// `true`. Text appears only after a confirmed miss.
  var externalMetadataLoaded: Bool = false
  /// The sources have answered, or were not asked: a poster missing now stays missing.
  /// (`externalMetadataLoaded` above is only about the logo.)
  var posterSettled: Bool = true
  /// «+ ещё N»: the page moves focus into the versions rail.
  var onShowMoreVersions: (() -> Void)? = nil
  /// tvOS: called whenever one of the hero's own controls takes focus, including moves
  /// between them. The page scrolls back to the top with it.
  var onFocusEntered: (() -> Void)? = nil
  /// Warm `BookmarkFoldersStore` once so a cold install is not an empty bookmark menu.
  var ensureBookmarkFoldersLoaded: (() async -> Void)? = nil
  /// TMDB proxy `/admin` panel — circle before ⋯ when a token is configured.
  /// Change Images and the worker's maintenance actions, in More; `nil` for a viewer.
  var imageAdmin: TitleImageAdminActions? = nil
  /// Opens a kino.pub episode's Info in the season rail: the synopsis, when it speaks of
  /// the episode Play opens, leads there instead of to the title's own popup.
  var onEpisodeInfo: ((Int) -> Void)? = nil
  /// No synopsis yet, but one may come: its lines keep their room.
  var awaitsSynopsis: Bool = false
  /// A title kino.pub does not have (`ExternalTitle`): Play is «Где смотреть», and it lists
  /// `watchOffers` — nil while they are asked.
  var isExternalTitle: Bool = false
  var watchOffers: [WatchOffer]? = nil
  /// The country `watchOffers` were asked for.
  var watchCountry: String = WhereToWatchPreferences.country
  /// kino.pub's card of the title when kino.pub has it (`MediaItemModel.kinoPubCatalogID`):
  /// first in «Где смотреть», to sign in or to open kino.pub's page.
  var kinoPubCatalogID: Int? = nil
  /// Signed in to kino.pub: its row opens kino.pub's page rather than the sign-in.
  var kinoPubConnected = false
  /// What the popup lists (`MediaItemModel.whereToWatchFeed`), read only inside it so its
  /// answers never redraw the hero, and what asks them as it opens.
  var whereToWatchFeed: WhereToWatchFeed? = nil
  var prepareWhereToWatch: () -> Void = {}
  /// «Где смотреть»'s soap4.me row: whether it plays here, and playing it.
  var whereToWatchPlaysInApp: ((WatchOffer) -> Bool)? = nil
  var whereToWatchPlayInApp: (WatchOffer) async -> Void = { _ in }
  /// Apple TV: the account a service needs before it plays here.
  var whereToWatchSignIn: ((WatchOffer) -> WatchSignIn?)? = nil
  /// The video such a row of the popup plays, or why not: the row loads it in place.
  var whereToWatchResolveInApp: @MainActor (WatchOffer) async -> PlaybackAlternatives.Outcome = { _ in .failed("") }
  /// The sources that play here, as the page's row lists them, and whether more may come: read
  /// only inside the popup.
  var whereToWatchSources: () -> [VersionSource] = { [] }
  var whereToWatchSourcesSearching: () -> Bool = { false }
  /// Plays such a title from a connected source that has it (soap4.me, the viewer's own
  /// server). Nil: Play is the magnifying glass and opens «Где смотреть».
  var playFromConnectedSource: (() async -> Void)? = nil
  /// What it opens: the playback line and the count of episodes speak of it.
  var connectedOpening: ConnectedOpening? = nil
  /// kino.pub's row picked: its page (signed in) or the sign-in, from the page.
  var openKinoPub: (Int) -> Void = { _ in }
  /// Кинопаб's copy, which its row of «Где смотреть» plays on a page opened without Кинопаб.
  var kinoPubCopy: () -> KinoPubCopyPlay? = { nil }
  /// Such a title not out yet: Play is its Bookmarks («Добавить в закладки») instead of «Где смотреть».
  var isUnreleasedTitle: Bool = false
  /// In place of the years for a title not out yet: «18 декабря 2027», «2027» or «Скоро».
  var upcomingReleaseText: String? = nil
  /// How many people wait for such a title, per service, the largest first: the scores' line.
  var waiting: [WaitingCount] = []
  /// …unless a festival showed it: then it has real scores, and they are the line.
  var isRatedBeforeRelease: Bool = false
  /// Trailer without a kino.pub one: TMDB's first video for the title page, or the trailer
  /// the page was opened from. kino.pub's own takes over once its details name it.
  var externalTrailer: TrailerRef? = nil
  /// Such a title's Trailer pressed: the page plays the best trailer it can find in our
  /// own player (the worker's streams, then YouTube resolved on the device), the YouTube
  /// app only when nothing plays here (Sasha, 2026-12-16: the ▶ must not leave the app).
  var playExternalTrailer: (() async -> Void)? = nil
  /// Other sources of what Play opens (soap4.me, Filmix, Lampac): with any, Play opens
  /// «Выберите версию» with kino.pub's stream first (Sasha, 2026-12-13).
  var versionSources: [VersionSource] = []
  /// «Выберите версию» opened: the page asks the sources what they have.
  var onVersionPickerOpen: (() -> Void)? = nil
  /// Lampac is still looking for more sources.
  var versionSourcesSearching = false
  /// Every vote and review behind «Оценки и рецензии» (that section's header count): the
  /// badge after the scores, which scrolls down to it (Sasha, 2026-12-01).
  var ratingsTotal: Int = 0
  var onShowRatings: (() -> Void)? = nil
  /// The phone's scores line opens the whole «Оценки и отзывы» page (Sasha, 2026-12-16:
  /// «по клику на строку с оценками редирект на все оценки и отзывы»).
  var onOpenRatingsPage: (() -> Void)? = nil
  /// MyShows' and soap4.me's scores of the episode the hero shows, as its Info has them.
  var episodeExtras: [MediaScores.Extra] = []
  /// The page's visible height: a short window gets two synopsis lines.
  var pageHeight: CGFloat = 0
  /// What covers the bottom of the page — the tab bar and the home indicator (iOS).
  var pageBottomInset: CGFloat = 0

  /// tvOS only: the Up gesture lifts the muted inline preview into a real full-screen
  /// player. Kept here so the same view that owns the preview owns its promotion.
  @State private var isTrailerFullScreen = false
  /// The people column's other scores fit with their counts (`stackedScores`).
  @State private var othersShowCounts = false
  /// Where the caption under the logo sits in the hero's band.
  @State private var captionPlace = HeroArtPlace()
  /// The hero picture's bitmap (Mac), and how light it is under the caption.
  @State private var heroArtBitmap: CGImage?
  @State private var captionArtLuminance: Double?
  /// Multi-version film: one Play opens «Choose a Version» instead of several pills.
  @State private var showsVersionPicker = false
#if !os(tvOS)
  /// The list's live sources, kept here so the Mac's page panel stays up to date. `@State`,
  /// not observed: the list draws them itself (`VersionSourceList`), and observed here each
  /// source's answer rebuilt the hero while the list was closed.
  @State private var pickerFeed = VersionPickerFeed()
  @AppStorage("versionPickerSourceList") private var versionSourceListLayout = true
#endif
#if os(macOS)
  /// On the Mac the list of sources is the page's own panel, as «Инфо» (Sasha 2026-12-14:
  /// closes by a click outside and Escape, no Dock bounce); the stills rows stay a sheet.
  private var pickerAsPanel: Bool {
    versionSourceListLayout && versionSources.contains { !$0.opensOutside }
  }
#endif
#if DEBUG
  @MainActor private static var debugOpenedVersionPicker = false
  @MainActor private static var debugOpenedWhereToWatch = false
#endif
  /// Bumped by a tap on the logo or the lines under it: the synopsis opens its Info, as
  /// «ЕЩЁ» does (Sasha, 2026-12-06: «по клику на лого и … страной и жанрами»).
  @State private var infoOpenRequest = 0
  /// «Где смотреть» on a title kino.pub does not have.
  @State private var showsWhereToWatch = false
  /// The external Trailer is being looked up: the button spins until the player opens.
  @State private var externalTrailerLoading = false
  /// Pressed: «Где смотреть» opens (`WhereToWatchPopup`).
  @State private var whereToWatchRequest = false
#if !os(tvOS)
#if os(iOS)
  @Environment(\.dynamicTypeSize) private var pageTypeSize
#endif
  /// The band's size, for the corner poster and the column the title leaves it.
  @State private var heroBandSize: CGSize = Self.initialBandSize
  /// Trailer pressed before the details call brought its stream (iOS).
  @State private var awaitsTrailer = false
  /// The words above Play on the phone, as tall as they are: the poster ends over them.
  @State private var phoneTitleHeight: CGFloat = 0
#endif
#if !os(macOS)
  @Environment(NavigationState.self) private var navigationState
#endif
#if os(macOS)
  /// Where the Mac's player window is opened from (the version panel's Кинопаб rows).
  @Environment(NavigationState.self) private var macNavigationState
#endif
  @State private var showNewFolderAlert = false
  @State private var newFolderName = ""
  /// Actions currently showing a spinner (Mark Watched, Follow, …). Cleared when the
  /// underlying flag flips, or by the control itself once the tap returns.
  @State private var loadingActions: Set<MediaActionID> = []
  /// What became of the backdrop candidates, keyed by them: the hero is a picture hero
  /// once one has loaded, whether or not kino.pub sent a `wide` (the worker often has a
  /// backdrop when it did not), and a poster hero once all have failed. Kept in `phase`
  /// (the page's model), so a page rebuilt on coming back shows the same hero.
  private var backdropOutcome: (key: String, loaded: Bool)? {
    get { phase.backdropOutcome }
    nonmutating set { phase.backdropOutcome = newValue }
  }
  /// What the shared title slot is drawing — subtitle waits until this is not `.empty`.
  private var titleLogoMark: TitleLogoMark {
    get { phase.titleLogoMark }
    nonmutating set { phase.titleLogoMark = newValue }
  }
  private var deliveredLogoLanguage: WorkerArtworkLanguageTag? {
    get { phase.deliveredLogoLanguage }
    nonmutating set { phase.deliveredLogoLanguage = newValue }
  }
  /// The version play control that last held focus — its runtime stays in the metadata
  /// row once focus moves on (`runtimeVersion`).
  @State private var lastFocusedVersionID: Int?
#if os(tvOS)
  /// The button of the row that has focus. The row is UIKit's (`TVHeroActionRow`), so
  /// `focus` cannot name it.
  @State private var rowFocus: MediaActionID?
  /// Ties the row to the guide over its band.
  @State private var rowLink = TVHeroActionRowLink()
  /// A button of the row has had focus since focus came into the hero: the synopsis may join
  /// the chain (Up from Play). Without that it would take the page's opening, and Right from
  /// the sidebar or the return from a system alert, which belong to Play.
  @State private var actionEntryClaimed = false
  /// The page is covered — the player, or another pushed page — so the next `onAppear`
  /// is a return rather than the first appearance: focus gone under a cover is no move
  /// into the sections. UIKit puts it back on the control or card that had it.
  @State private var isCovered = false
  /// Focus is in the sections below, not in the hero: the app's backdrop puts the
  /// material over the picture (`pageBackdropDetails`).
  @State private var inDetails = false
  @Environment(\.pageBackdropStage) private var backdropStage
  @Environment(\.colorScheme) private var systemColorScheme

  /// Dark only while a picture is actually behind the text. In the details the picture
  /// fades out, and a title with no picture at all (portrait poster in the corner, or a
  /// backdrop that never loaded) never had one: both sit on the system background, so
  /// the text follows the appearance — white on light grey was the bug (Sasha,
  /// 2026-10-25). While the picture is still loading, a catalogue `wide` is the guess.
  private var heroChromeColorScheme: ColorScheme {
    guard !inDetails else { return systemColorScheme }
    let key = Route.backdropKey(itemID: mediaItem.id)
    let onPicture = backdropStage?.hasPicture(for: key) ?? Self.hasHeroWide(mediaItem)
    return onPicture ? .dark : systemColorScheme
  }

  /// The page is light where the buttons stand: the details of a light picture, or no
  /// picture at all in light appearance.
  private var buttonsOnLightPage: Bool {
    guard systemColorScheme == .light else { return false }
    return inDetails || backdropStage?.hasPicture(for: Route.backdropKey(itemID: mediaItem.id)) != true
  }
#endif
  /// A series from the first frame: a listing copy names the type but carries no
  /// seasons, and «Nocturne» opened from one painted as a film — no «Series», no bell —
  /// then rebuilt its row and facts when the details came (Sasha, 2026-11-21).
  private var isSeries: Bool {
    mediaItem.isEpisodic
  }

  /// Films and series both get the checkmark, in progress or not started. It only
  /// disappears once there is nothing left to mark — a finished title reverses through
  /// «Убрать просмотр» in More instead.
  private var showsWatchedButton: Bool {
    !isWatched
  }

  var body: some View {
    let _ = PerfCounters.bump("hero.body")
    platformBody
#if !os(tvOS)
      // The window toolbar goes dark over a picture too — the page reads it from here.
      .onChange(of: hasArtBackdrop, initial: true) { _, picture in
        phase.showsPicture = picture
      }
#endif
#if os(iOS) || os(visionOS)
      .onChange(of: phoneHeroGrows && actionAppearances.first?.id == .download, initial: true) { _, inRow in
        if phase.downloadInRow != inRow { phase.downloadInRow = inRow }
      }
#endif
      // The hero is the only reader of `phase`, so the write lands here alone and the
      // page's body never re-runs for it.
      .onChange(of: phase.isHeroOnScreen) { _, onScreen in
        trailer.setActive(onScreen)
      }
#if os(tvOS)
      // Over the hero, not in the system sheet: that sheet is a fixed platter with a
      // navigation bar (the green truncated «Выберите версию»).
      .fullScreenCover(isPresented: $showsVersionPicker) {
        VersionPickerSheet(
          variants: pickerVariants,
          fallbackStillURL: mediaItem.wideCoverURL,
          kinoPubTarget: choosesKinoPubVersion ? nil : playTarget,
          kinoPubFacts: kinoPubRowFacts,
          stillURL: pickerStillURL,
          sources: versionSources,
          titleID: mediaItem.id,
          kinoPubDownloaded: downloadPhase == .downloaded,
          searching: versionSourcesSearching
        )
        .presentationBackground(.clear)
        .pageColorScheme()
      }
#else
      .sheet(isPresented: versionSheetBinding) {
        VersionPickerSheet(
          variants: pickerVariants,
          fallbackStillURL: mediaItem.wideCoverURL,
          facts: { [mediaItem, externalMetadata] version in
            TitlePlaybackFacts(mediaItem: mediaItem, version: version, metadata: externalMetadata)
          },
          kinoPubTarget: choosesKinoPubVersion ? nil : playTarget,
          kinoPubFacts: kinoPubRowFacts,
          stillURL: pickerStillURL,
          sources: versionSources,
          titleID: mediaItem.id,
          kinoPubDownloaded: downloadPhase == .downloaded,
          searching: versionSourcesSearching,
          feed: pickerFeed
        )
        // A system sheet in the window's scheme from its first frame: over the dark title
        // page it opened light and then turned dark (Sasha, 2026-12-13).
        .pageColorScheme()
      }
#if os(macOS)
      .infoPopup(Text("Choose a Version"), isPresented: versionPanelBinding) {
        // The panel's own scroll view: rows run to its bottom edge and fade under it, as
        // «Инфо» scrolls (Sasha 2026-12-14: a row cut flat over an empty strip). Tall from
        // the first frame, so sources that come in later don't grow it under the ✕.
        VersionSourceList(
          feed: pickerFeed,
          variants: pickerVariants,
          facts: { [mediaItem, externalMetadata] version in
            TitlePlaybackFacts(mediaItem: mediaItem, version: version, metadata: externalMetadata)
          },
          kinoPubTarget: choosesKinoPubVersion ? nil : playTarget,
          kinoPubFacts: kinoPubRowFacts,
          titleID: mediaItem.id,
          kinoPubDownloaded: downloadPhase == .downloaded,
          inPanel: true,
          navigation: macNavigationState,
          close: { showsVersionPicker = false },
          present: { [macNavigationState] video in
            showsVersionPicker = false
            macNavigationState.openPrepared(video)
          })
        // 12 pt into the panel's margin: the rows' own inset, so their text lines up with
        // the title (Sasha 2026-12-14: «дополнительные отступы»).
        .padding(.horizontal, -12)
        .frame(minWidth: 520, minHeight: 560, alignment: .top)
      }
#endif
      // The page keeps what the list shows, so a list that is up follows it.
      .onChange(of: VersionSource.key(versionSources), initial: true) { _, _ in
        pickerFeed.sources = versionSources
      }
      .onChange(of: versionSourcesSearching, initial: true) { _, searching in
        pickerFeed.searching = searching
      }
      .onChange(of: showsVersionPicker) { _, open in
        if !open { pickerFeed.reset() }
      }
#endif
      .onChange(of: showsVersionPicker) { _, open in
        if open { onVersionPickerOpen?() }
      }
      // Sources that turn up while the sheet is open are asked too.
      .onChange(of: versionSources.map(\.id)) { _, _ in
        if showsVersionPicker { onVersionPickerOpen?() }
      }
#if DEBUG
      // `-PIRATICOpenItem <id> -PIRATICOpenVersionPicker YES`: the sheet opens by itself
      // once another source turns up, for screenshots without a click.
      .onChange(of: versionSources.map(\.id), initial: true) { _, ids in
        guard !ids.isEmpty, !Self.debugOpenedVersionPicker,
              UserDefaults.standard.bool(forKey: "PIRATICOpenVersionPicker") else { return }
        Self.debugOpenedVersionPicker = true
        // After the page has settled: a sheet asked for while it is being built is dropped.
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(800))
          showsVersionPicker = true
        }
      }
#endif
#if os(tvOS)
      // Non-nil exactly while a hero control holds focus (or its menu is up). Read here
      // rather than on the page, so a focus move re-renders the hero and nothing else.
      // Focus on the page is the system's: the row and its cell name the entry control,
      // UIKit restores it after the player or a pushed page, and nothing here writes it.
      .onChange(of: heldFocus) { old, target in
        if let target, let id = Self.actionID(forPlay: target), let version = choice(for: id) {
          lastFocusedVersionID = version.id
        }
        guard target != nil else {
          // The synopsis has only the action row below it, so focus leaving it never
          // means the details: it is the synopsis popup, which is not a presented
          // controller and slips past the overlay probe — the picture faded and the
          // text flipped scheme behind it (Sasha, 2026-10-25).
          if old != .plot { noteFocusLeftHero() }
          return
        }
        inDetails = false
        onFocusEntered?()
      }
      .onAppear {
        isCovered = false
      }
      .onDisappear {
        isCovered = true
      }
      .pageBackdropDetails(inDetails, key: Route.backdropKey(itemID: mediaItem.id))
      // The trailer plays behind the hero on the app's backdrop, over the picture; with
      // focus in the sections it pauses there (the picture's blur is what shows).
      .background {
        HeroTrailerBackdropBridge(trailer: trailer, itemID: mediaItem.id)
      }
      .onChange(of: inDetails, initial: true) { _, _ in
        applyAmbientPlaybackGate()
      }
      .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { _ in
        applyAmbientPlaybackGate()
      }
#endif
  }

#if os(tvOS)
  /// The hero control with focus: a button of the row, or the synopsis.
  private var heldFocus: MediaItemFocusTarget? {
    rowFocus.map(MediaItemFocusTarget.init(action:)) ?? focus
  }

  /// Focus left the hero. It is the details only once something below has it and the
  /// page is still in front — not when the player or another page took it, not in
  /// the instant nothing is focused while a control is rebuilt, and not while a
  /// menu, alert or cover holds focus. Those take `@FocusState` off the row without
  /// moving into the sections, and treating them as the details faded the picture
  /// out from behind the menu (Sasha, 2026-10-25).
  /// Pause when focus is in a sheet / sidebar, without the scrolled-down wash
  /// (`pageBackdropDetails` stays off). Play only with focus on the hero and no overlay.
  private func applyAmbientPlaybackGate() {
    let overlay = TVAmbientFocus.isOverlayActive
    trailer.setActive(!inDetails && !overlay)
  }

  private func noteFocusLeftHero() {
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(120))
      guard heldFocus == nil, !isCovered, !TVFocusProbe.nothingFocused else { return }
      guard !TVFocusProbe.focusedItemIsOverlay else { return }
      inDetails = true
    }
  }

#endif

  @ViewBuilder
  private var platformBody: some View {
    Group {
#if os(tvOS)
      // The page gives the hero its height (`MediaItemLayout.heroFraction` of the screen)
      // and the chrome sits at its bottom edge. The hero draws no picture: the artwork and
      // its scrim are the navigation stack's backdrop, behind the scroll (`MediaItemView`
      // claims it), so the hero's text scrolls away over a picture that stays.
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottom) {
          // Full width of the hero, the height of the button band. Up from a card
          // to the right of the buttons hits the guide and lands on Play (or Follow
          // when it leads), not on the ellipsis and not through the row.
          HeroButtonRowGuide(link: rowLink)
          .frame(maxWidth: .infinity)
          .frame(height: 96)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
        .overlay(alignment: .topTrailing) { cornerPosterAccent }
        .clipped()
        // The same muted preview, promoted to sound and full screen without restarting.
        // Menu on the remote dismisses it — no chrome of our own over the picture.
        .fullScreenCover(isPresented: $isTrailerFullScreen, onDismiss: { trailer.setFullScreen(false) }) {
          fullScreenTrailer
        }
#else
      // 16:9 is the floor rather than the height, so a narrow window or a phone grows
      // the band instead of clipping the buttons off the top of it.
      //
      // Backdrop stays in the ambient scheme so the bottom seam still blends into the
      // page colour; only the overlay chrome is forced dark.
      let slop = Self.onScreenSlop
      let topChromeInset = phase.topChromeInset
#if os(iOS)
      let bottomChromeEdge = phase.bottomChromeEdge
      // A physical iPad hit the Debug stack limit resolving heroCanvas metadata.
      // Defer construction and keep both layout types out of the toolbar and sheet chain.
      let canvas = DetailStackBreak { AnyView(heroCanvas) }
#else
      let canvas = heroCanvas
#endif
      canvas
#if os(iOS)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .toolbar { landscapeBarActions }
        .onChange(of: landscapeVariant.logoInBar, initial: true) { _, inBar in
          if phase.heroOwnsPrincipal != inBar { phase.heroOwnsPrincipal = inBar }
        }
#endif
        .frame(maxWidth: .infinity)
        // Geometry observers, not `GeometryReader` + `onChange`: those re-ran their body on
        // every scroll frame and wrote the phase from inside the view update, so the bar
        // changed in the same frame the scroll did — `<OnScrollPhaseContextChange
        // Modifier> tried to update multiple times per frame` while scrolling a title on
        // iPhone, right as its title came into the bar (Sasha, 2026-11-23). These run
        // after layout, once per change. The hero is never removed from the page's
        // `VStack`, so its frame, not `onDisappear`, says whether it is on screen.
        .onGeometryChange(for: Bool.self) { proxy in
          proxy.frame(in: .named(MediaItemLayout.scrollSpace)).minY >= -slop
        } action: { onScreen in
          if phase.isHeroOnScreen != onScreen { phase.isHeroOnScreen = onScreen }
        }
        .onGeometryChange(for: Bool.self) { proxy in
          Self.barTakesOver(
            heroFrame: proxy.frame(in: .named(MediaItemLayout.scrollSpace)),
            topChromeInset: topChromeInset
          )
        } action: { past in
          if phase.isHeroPastToolbar != past { phase.isHeroPastToolbar = past }
        }
#if os(iOS)
        .onGeometryChange(for: Bool.self) { proxy in
          Self.reachesUnderTabBar(heroFrame: proxy.frame(in: .global),
                                  bottomChromeEdge: bottomChromeEdge)
        } action: { under in
          if phase.isHeroUnderTabBar != under { phase.isHeroUnderTabBar = under }
        }
#endif
#endif
    }
  }

#if !os(tvOS)
  /// The picture and the poster the image gallery flies out of (`HeroPictureTap`).
  @Namespace private var pictureGallery
  @Namespace private var posterGallery
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#if os(iOS)
  @Environment(\.verticalSizeClass) private var verticalSizeClass
#endif
#if os(iOS) || os(visionOS)
  @Environment(\.scenePhase) private var scenePhase
#endif
  /// The page's side margins on a bleeding page (`PageMargins`), iOS only.
  @Environment(\.pageMargins) private var pageMargins
#if os(iOS)
  /// The page's scroll view is taller than wide: an iPad in portrait, or a tall window.
  @State private var isPortraitViewport = false
  /// The bar's logo, moved from the middle of the bar's room to the screen's.
  @State private var barLogoShift: CGFloat = 0
#endif

  /// iPad portrait: at 16:9 of the narrow width the band was all words, over nearly the
  /// whole picture and its trailer (Sasha, 2026-12-13). The words start low on the
  /// picture instead and run on below it.
  private var padPortraitHero: Bool {
#if os(iOS)
    isPortraitViewport && !phoneHeroGrows
#else
    false
#endif
  }

  /// The picture's height from the top of the band, under the bars: 16:9 of the width.
  private var padPortraitPictureHeight: CGFloat {
    Self.padPortraitPictureHeight(width: heroBandSize.width)
  }

  static func padPortraitPictureHeight(width: CGFloat) -> CGFloat {
    (width * 9 / 16).rounded()
  }

  /// Where the title starts in portrait, from the top of the band; nil elsewhere.
  private var padPortraitContentTop: CGFloat? {
    // With no picture there is nothing to keep clear: the words stay at the top, or the
    // upper half of the hero was empty black.
    guard padPortraitHero, showsPicture || holdsPicturePlace, heroBandSize.width > 0 else { return nil }
    return (padPortraitPictureHeight * Self.padPortraitWordsAt).rounded()
  }

  /// The picture failed only for now (a timeout, no network), so its place is
  /// kept and it fades in there if it comes. The words went up to the top on every such
  /// failure (156 pt, 2026-12-25). The poster stays out meanwhile: its column narrows them.
  private var holdsPicturePlace: Bool {
    phase.heldBackdropKey == backdropKey
  }

  /// The logo's top in portrait, as a share of the picture: its lower part only.
  static let padPortraitWordsAt: CGFloat = 0.62

  /// Phone: the band grows with the title, plot and buttons. A fixed 16:9 clipped
  /// all of that into one short strip, and none of it was further up the scroll.
  /// Wider canvases keep the 16:9 floor.
  ///
  /// Also when the **content column** is phone-narrow while size class stays
  /// `.regular` — iPhone Duo folded, Split View, Stage Manager (Sasha, 2026-11-26).
  private var phoneHeroGrows: Bool {
#if os(iOS) || os(visionOS)
    if isPhoneOnItsSide { return false }
    if horizontalSizeClass == .compact { return true }
    if let width = pageMargins?.contentWidth, width > 0, width < 520 { return true }
    return false
#else
    false
#endif
  }

  /// An iPhone turned on its side: the wide hero, as tall as the screen
  /// (`bandHeightOnItsSide`), on every iPhone — the Home banner fills the short edge
  /// there too. The phone's centred hero grows with its width: at 874 pt wide its picture alone was twice the screen's
  /// height, Play sat 816 pt down a 402 pt screen and the trailer filled the screen
  /// zoomed in (iPhone 18 Pro sim, 2026-12-17). Read from the size class, which turns
  /// with the screen, not from the page's measured margins: those arrive a frame later,
  /// and a Pro Max turned to landscape still took the phone hero from its portrait
  /// margins for that frame.
  private var isPhoneOnItsSide: Bool {
#if os(iOS)
    UIDevice.current.userInterfaceIdiom == .phone && verticalSizeClass == .compact
#else
    false
#endif
  }

  /// The landscape hero on trial on a phone on its side (`FeatureFlags.phoneLandscapeHero`);
  /// `.standard` everywhere else.
  private var landscapeVariant: PhoneLandscapeHeroVariant {
    isPhoneOnItsSide ? FeatureFlags.phoneLandscapeHero : .standard
  }

  /// The wide band's height on a phone on its side: the screen's, the tab bar over the
  /// foot of its picture as on Home, the words above the bar (`bottomContentInset`).
  /// 16:9 of a 956 pt Pro Max is 538, the band grew to 610 with its words, and Play,
  /// the synopsis and the people sat under the tab bar or below the screen's 440
  /// (2026-12-17). Elsewhere nil: the band's aspect of its width.
  private var bandHeightOnItsSide: CGFloat? {
    guard isPhoneOnItsSide, pageHeight > 0 else { return nil }
    // The trial heroes whose words go on under the picture end it above the tab bar, by
    // what of them must show without a scroll: the synopsis under A's buttons (Sasha,
    // 2026-12-17: «описание будет под кнопками»), B's and E's lines.
    if let peek = landscapeVariant.belowFoldPeek { return max(pageHeight - peek, pageHeight / 2) }
    return pageHeight + pageBottomInset
  }

  /// A screen wider than the picture, behind its switch (`FeatureFlags.wideHeroStyle`), as
  /// the Home banner has it. Only while there is a picture: a poster hero stays as it is.
  private var stage: WideHeroStage? { stage(width: heroBandSize.width) }

  private func stage(width: CGFloat) -> WideHeroStage? {
    guard FeatureFlags.wideHeroStyle != .cropped, !phoneHeroGrows, !padPortraitHero,
          landscapeVariant == .standard, showsPicture || holdsPicturePlace,
          isPhoneOnItsSide || (pageMargins?.coveredLeading ?? 0) < Self.sidebarOverlayThreshold else { return nil }
    return WideHeroStage(width: width,
                         screen: pageHeight > 0 ? pageHeight + pageBottomInset : WideHeroStage.lastScreen,
                         isPhone: isPhoneOnItsSide)
  }

  /// The poster beside the words on that screen (`WideHeroStyle.wholeWithPoster`).
  private var stagePoster: WideHeroPoster? {
    guard FeatureFlags.wideHeroStyle == .wholeWithPoster, let stage else { return nil }
    // Its place is kept while the page loads: a late poster pushed the words aside.
    guard heroPosterURL != nil || !posterSettled else { return nil }
    return WideHeroPoster(url: heroPosterURL, size: stage.poster)
  }

  /// Under the band's words. A phone on its side: the tab bar's and the home
  /// indicator's inset, which already holds the bar's own clearance, and a line's gap.
  private var bottomContentInset: CGFloat {
    guard isPhoneOnItsSide else { return Self.bottomInset }
    // A picture that ends above the tab bar keeps only a line's gap under its words.
    return landscapeVariant.belowFoldPeek == nil ? pageBottomInset + Self.contentSpacing : Self.contentSpacing
  }

  /// Above the title, under the bars: a line's gap on a phone on its side, whose
  /// screen is the band's whole height.
  private var titleTopInset: CGFloat {
    isPhoneOnItsSide ? Self.contentSpacing : Self.bottomInset / 1.5
  }

  /// The band at its aspect, whatever the words grew it to — the poster's size and
  /// column are measured against this, so a taller band does not grow the poster.
  private var heroBaseBandSize: CGSize {
    CGSize(width: heroBandSize.width, height: heroBandSize.width / resolvedBandAspect)
  }

  /// Full-bleed / phone-closed: 16:9, as the Apple TV app's title page on an iPad with
  /// its sidebar hidden (1194 × 672 pt, the first row's header and cards peeking under
  /// it). 16:11 filled the whole landscape screen there, and nothing below the hero
  /// showed (Sasha, 2026-12-09). With an overlaying iPad sidebar, the band's
  /// height matches a 4:3 of the content column (Apple TV app shrink) so the subject
  /// stays framed beside the glass (Sasha, 2026-11-26).
  ///
  /// Mac: 16:9, the Home banner's own aspect, so the picture opened from the banner
  /// keeps its framing (and its decode) instead of growing 24 % and losing its sides
  /// (Sasha, 2026-12-01). Taller only when the words need it.
///
/// visionOS takes the Mac's: its default window is itself 16:9, so the iPad's 16:11 band
/// ran past the window's bottom and hid the actions.
  static let bandAspect: CGFloat = 16 / 9
  static let sidebarBandAspect: CGFloat = 4 / 3
  static let sidebarOverlayThreshold: CGFloat = 40

  private var resolvedBandAspect: CGFloat {
#if os(iOS) || os(visionOS)
    let covered = pageMargins?.coveredLeading ?? 0
    guard covered >= Self.sidebarOverlayThreshold,
          let margins = pageMargins, margins.contentWidth > 0 else {
      return Self.bandAspect
    }
    // Layout width is still full-bleed; pick aspect so min height = contentWidth ÷ 4:3.
    let full = margins.contentWidth + margins.coveredLeading + margins.coveredTrailing
    let targetHeight = margins.contentWidth / Self.sidebarBandAspect
    return full / max(targetHeight, 1)
#else
    Self.bandAspect
#endif
  }

  /// 16:9 band — backdrop or clear fill, portrait poster top-trailing, chrome at the bottom.
  private var heroCanvas: some View {
    Group {
      if phoneHeroGrows {
#if os(iOS) || os(visionOS)
        DetailStackBreak { phoneHero }
#endif
      } else {
        VStack(spacing: 0) {
        // At least the band's aspect, taller when the words need it — the poster hero
        // shows its whole synopsis, and nothing may run off the top (Sasha, 2026-11-08).
        HeroBandLayout(aspect: resolvedBandAspect, minHeight: bandHeightOnItsSide ?? stage?.band.height) {
          // The picture runs under the toolbar; the title starts below it — in portrait,
          // low on the picture, with the rest of the words right under it.
          DetailStackBreak { content }
            .padding(.top, max(phase.topChromeInset, padPortraitContentTop ?? 0))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity)
        .coordinateSpace(.named(HeroArtPlace.space))
        .onGeometryChange(for: CGSize.self, of: \.size) { size in
          heroBandSize = size
#if os(macOS)
          if size.width > 0 { HomeHeroCarousel.lastWidth = size.width }
#endif
        }
#if os(iOS)
        .onGeometryChange(for: Bool.self) { proxy in
          // The scroll view's own size, which the hero's height does not change.
          guard let viewport = proxy.bounds(of: .scrollView(axis: .vertical))?.size,
                viewport.width > 0 else { return false }
          return viewport.height > viewport.width
        } action: { portrait in
          if isPortraitViewport != portrait { isPortraitViewport = portrait }
        }
#endif
        .background(alignment: .top) { pictureTap(height: padPortraitHero ? padPortraitPictureHeight : nil) }
        .background(alignment: .topTrailing) {
          // Top-trailing, below the toolbar, in the band's upper half: it was centred
          // and filled the band, over the synopsis (Sasha, 2026-10-30).
          Group {
            if showsCornerPoster, let url = heroPosterURL {
              cornerPosterImage(url: url, bandSize: heroBaseBandSize)
                .imageGallerySource(index: 0, in: posterGallery, cornerRadius: Self.trailingPosterCornerRadius)
                // `pictureTap` over it takes the press.
                .allowsHitTesting(false)
                .padding(.top, phase.topChromeInset + Self.horizontalInset)
                .padding(.trailing, pageMargins?.trailing ?? Self.horizontalInset)
                // Gone while the trailer plays, as on the phone (Sasha, 2026-12-25).
                // Its column stays: the words must not reflow twice around a trailer.
                .opacity(isTrailerShowing ? 0 : 1)
                .transition(.opacity)
            }
          }
          .animation(Self.heroStateChange, value: showsPicture)
          .animation(.easeInOut(duration: 0.6), value: isTrailerShowing)
        }
        .background {
          ZStack {
#if os(iOS)
            if padPortraitHero {
              // The picture keeps its 16:9 at the top and the glass carries it on under
              // the words, as the Apple TV app's portrait iPad page does (Sasha,
              // 2026-12-13: the words covered nearly all of the trailer).
              compactBackdrop(still: { [topChromeInset = phase.topChromeInset] width in
                                Self.padPortraitPictureHeight(width: width) - topChromeInset
                              }, drawsPoster: false)
            } else {
              GeometryReader { proxy in
                wideScrollingBackdrop(size: proxy.size)
              }
              if !usesAdaptivePosterHero {
                scrollingScrim
              }
            }
#elseif os(visionOS)
            GeometryReader { proxy in
              wideScrollingBackdrop(size: proxy.size)
            }
            if !usesAdaptivePosterHero {
              scrollingScrim
            }
#else
            scrollingBackdrop
            if !usesAdaptivePosterHero {
              scrollingScrim
            }
#endif
          }
          // The portrait backdrop dissolves itself (`compactBackdrop`).
          .modifier(HeroPictureDissolve(isOn: blursIntoPage && !padPortraitHero))
          // The picture's crossfade, on the picture only. On the whole hero it also
          // animated the details landing in the same update (`showsPicture` follows the
          // payload's `wide`): old and new facts lines and buttons crossfaded over each
          // other for half a second (2026-11-30).
          .animation(Self.heroStateChange, value: showsPicture)
          .animation(Self.heroStateChange, value: showsWash)
          .modifier(HeroOverscrollStretch())
        }
        // Open at the top: the picture stretched by a pull-down shows above the hero.
        .clipShape(HeroOverscrollClip())
#if os(iOS)
        DetailStackBreak { landscapeBelowFold }
#endif
        }
      }
    }
#if os(iOS) || os(visionOS)
    .onChange(of: scenePhase) { _, phase in
      if phase == .active {
        Artwork.rememberDisplayScale()
      }
    }
#endif
  }

#endif

#if os(iOS) || os(visionOS)
  /// iPhone: the Home banner's phone hero (Sasha, 2026-11-10), reworked 2026-11-16 after
  /// a week of use. The picture runs from the top edge, sharp, taller than the banner's
  /// still, and fades into itself as blurred glass under the words — nothing blurred
  /// above it. Play sits at one place on every title, at the foot of the picture: what
  /// is above it (logo, caption, facts) grows upward from it, everything else (scores,
  /// two lines of synopsis, the playback line) follows under it. All of it centred.
  private var phoneHero: some View {
    phoneContent
      .environment(\.colorScheme, heroChromeColorScheme)
      .padding(.top, phase.topChromeInset)
      .frame(maxWidth: .infinity)
      .onGeometryChange(for: CGSize.self, of: \.size) { heroBandSize = $0 }
      .background(alignment: .top) {
        // As far as the sharp picture goes: under it, beside the buttons, a near miss of
        // Play opened the stills.
        pictureTap(height: CompactHeroPicture.fromTopPictureHeight(
          width: heroBandSize.width, topBleed: phase.topChromeInset,
          stillHeight: CompactHeroStill.height(width: heroBandSize.width, topBleed: phase.topChromeInset,
                                               wider: FeatureFlags.phoneHeroWiderPicture)))
      }
      .background(alignment: .top) {
        // On the picture only: on the whole hero it crossfaded the details landing too —
        // two facts lines and two sets of buttons at once (2026-11-30).
        phoneBackdrop
          .animation(Self.heroStateChange, value: showsPicture)
          .animation(Self.heroStateChange, value: showsWash)
          .modifier(HeroOverscrollStretch())
      }
      // A clear edge where the hero ends, at the same place on every title: fading
      // into the page went muddy grey in the light appearance (Sasha, 2026-11-16).
      // Open at the top, so the picture stretched by a pull-down shows above the hero.
      .clipShape(HeroOverscrollClip())
  }

  private var phoneContent: some View {
    VStack(spacing: Self.contentSpacing) {
      // Reserve the picture above Play, but let a tall title push the controls down.
      VStack(spacing: Self.contentSpacing) {
        // Over the logo, never between it and the facts (Sasha, 2026-11-16).
        Group {
          if !FeatureFlags.heroStatusInFactsLine, let status = titleStatus {
            TitleStatusBadge(status.text(mediaItem.episodeNoun))
              // Half the gap to the logo it would have (Sasha, 2026-11-16), and 4 pt
              // closer still (Sasha, 2026-12-15).
              .padding(.bottom, -Self.phoneBadgeGapCut - 4)
          }
        }
        .heroTextCrossfade(value: titleStatus?.text(mediaItem.episodeNoun))
        titleBlock
        factsLine
      }
      .fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGFloat.self, of: \.size.height) { phoneTitleHeight = $0 }
      // Words so tall that the poster above them would be a stamp push Play down instead.
      .padding(.top, showsCornerPoster
               ? (phoneStillHeight * Self.phonePosterMinShare).rounded() + Self.phonePosterGap : 0)
      .frame(maxWidth: .infinity)
      .frame(minHeight: phoneAbovePlayHeight, alignment: .bottom)

      actions
        .padding(.top, Self.actionsGap)
        .padding(.bottom, Self.actionsGap)

      // Under Play every line keeps its room, filled or not — one line of scores, two of
      // synopsis, one playback line — so the hero ends at one place (Sasha, 2026-11-16).
      // The slots alone give the height; what is drawn in them never changes it.
      // A title not out yet says there how many people wait for it (Sasha, 2027-01-01);
      // from 2026-12-05 until then the line went to its synopsis.
      phoneLineSlot(lines: 1, font: Self.phoneMetaFont)
        .frame(maxWidth: .infinity)
        .overlay { scoresLine }
      phoneLineSlot(lines: phoneSynopsisLines, font: MediaItemPlotView.font)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
          if hasSynopsis {
            MediaItemPlotView(
              title: mediaItem.displayTitle,
              plot: synopsis.plot,
              lead: synopsis.lead,
              maxLines: phoneSynopsisLines,
              centered: true,
              focus: $focus,
              popupSubtitle: popupOriginalTitle,
              summary: MediaItemSynopsisSummary(mediaItem: mediaItem, metadata: externalMetadata,
                                                connected: lineOpening),
              popupLinks: popupLinks,
              onOpen: episodeInfoAction,
              openRequest: infoOpenRequest
            )
          }
        }
        .heroTextCrossfade(value: synopsisText, alignment: .top)
      phoneLineSlot(lines: 1, font: Self.phoneMetaFont)
        .frame(maxWidth: .infinity)
        .overlay { playbackLine }
    }
    // Clear of the notch in landscape (`PageMargins`).
    .pageMarginPadding(fallback: Self.horizontalInset)
    .padding(.bottom, Self.bottomInset)
  }

  /// The picture's height under the bars: taller than the banner's 16:10 (Sasha,
  /// 2026-11-16: «растянуть повыше бекдропы»).
  private var phoneStillHeight: CGFloat {
    Self.phoneStillHeight(width: heroBandSize.width)
  }

  static func phoneStillHeight(width: CGFloat) -> CGFloat {
    (width * CompactHeroStill.tallness).rounded()
  }

  /// The box above Play, under the bars: Play's top lands at the same share of the
  /// picture on every title.
  private var phoneAbovePlayHeight: CGFloat {
    max(0, (phoneStillHeight * Self.phonePlayAt).rounded() - Self.actionsGap)
  }

  private var phoneBackdrop: some View {
    let topChromeInset = phase.topChromeInset
    let wider: ((CGFloat) -> CGFloat)? = FeatureFlags.phoneHeroWiderPicture
      ? { CompactHeroStill.height(width: $0, topBleed: topChromeInset, wider: true) }
      : nil
    return compactBackdrop(still: Self.phoneStillHeight(width:), picture: wider, drawsPoster: true)
  }

  /// The phone's picture: sharp from the top edge for `still` (of the width it is laid
  /// out at) under the bars, then the same picture carried on below as blurred glass
  /// (`backgroundExtensionEffect`) — or, with the page's blurred backdrop, fading into
  /// that. The iPad's portrait hero takes it too (`padPortraitHero`), with the 16:9
  /// picture as `still`.
  @ViewBuilder
  private func compactBackdrop(still: @escaping (CGFloat) -> CGFloat,
                               picture: ((CGFloat) -> CGFloat)? = nil,
                               drawsPoster: Bool) -> some View {
    // The size it is laid out at, not `heroBandSize`: that is stored a frame after the
    // band is measured, and a backdrop sized by it was the old width for that frame —
    // or for good, if the measure never came — a narrow column of picture on a
    // landscape page, an overzoomed trailer on a portrait one (Sasha, 2026-12-16).
    GeometryReader { proxy in
      compactBackdrop(size: proxy.size, still: still(proxy.size.width),
                      pictureStill: picture?(proxy.size.width), drawsPoster: drawsPoster)
    }
  }

  @ViewBuilder
  private func compactBackdrop(size: CGSize, still: CGFloat, pictureStill: CGFloat?,
                               drawsPoster: Bool) -> some View {
    let blurs = blursIntoPage
    // `pictureStill` (`phoneHeroWiderPicture`): the picture is shorter than the room the
    // layout keeps for it (`still`), so less of its width is cut, and what is under it is
    // its own blurred mirror — with the page's blurred backdrop too, which the whole hero
    // still dissolves into at its foot.
    let extends = pictureStill != nil
    let shown = pictureStill ?? still
    ZStack(alignment: .top) {
      // With the page's blurred backdrop the hero draws no blurred layer of its own: the
      // picture fades straight into the page's, and a second blur of other colours under
      // the words showed as a box (Sasha, 2026-11-30).
      if !blurs {
        MediaItemPosterWash(url: heroWashURL, onOutcome: noteWash(loaded:), seed: openingColors)
      }
      Color.black
        .opacity(!blurs && !showsPicture && showsWash ? Self.posterWashDim : 0)
      Color.Piratic.posterHeroPlate
        .opacity(!blurs && usesAdaptivePosterHero ? 1 : 0)
      if !backdropCandidates.isEmpty, size.width > 0 {
        CompactHeroPicture(urls: backdropCandidates, width: size.width, height: size.height,
                           topBleed: phase.topChromeInset, stillHeight: shown, fromTop: true,
                           // «Цвета картинки» draws no blur anywhere (Sasha, 2026-12-30): there
                           // the sharp picture melts into the page's colours instead.
                           blursBelow: !blurs || (extends && !ArtworkColorBackdropPreference.isOn),
                           // Under a playing trailer the sharp still goes: both fading
                           // out over the same run were a double exposure — the still's
                           // people showing through the video (Sasha, 2026-11-30).
                           showsSharp: !isTrailerShowing, sharpToFoot: extends,
                           gallery: pictureGallery,
                           onLoaded: { noteBackdrop(loaded: true) },
                           onFailed: { noteBackdrop(loaded: false) },
                           onMissing: { noteBackdropMissing() },
                           onGaveUp: { noteBackdropGivenUp() })
          .id(localCacheEpoch)
          .onChange(of: CGSize(width: size.width,
                               height: CompactHeroPicture.fromTopPictureHeight(
                                 width: size.width, topBleed: phase.topChromeInset, stillHeight: shown)),
                    initial: true) { _, decode in TitleHeroDecode.size = decode }
      }
      // Over the sharp part of the picture only, fading into the same blurred still
      // below: nothing blurs live video (the material-over-video cost), and the glass
      // under the words keeps sampling a still.
      if let player = trailer.player, trailer.isReady, !trailer.isExpanded, size.width > 0 {
        TrailerVideoLayer(player: player, coveredLeading: pageMargins?.leadingOverlay ?? 0,
                          onShowing: { [trailer] in trailer.noteFrameShown($0, of: player) })
          .frame(width: size.width,
                 height: CompactHeroPicture.fromTopPictureHeight(width: size.width,
                                                                 topBleed: phase.topChromeInset,
                                                                 stillHeight: shown))
          .mask {
            extends ? CompactHeroPicture.fromTopFootFade
              : blurs ? CompactHeroPicture.fromTopLongFade : CompactHeroPicture.fromTopFade
          }
          .transition(.opacity)
      }
      if drawsPoster, showsCornerPoster, let url = heroPosterURL, still > 0 {
        let posterHeight = Self.phonePosterHeight(still: still, titleHeight: phoneTitleHeight)
        CachedRemoteImage(url: url, contentMode: .fit)
          .frame(width: (posterHeight * CardAspect.poster.ratio).rounded(), height: posterHeight)
          .clipShape(RoundedRectangle(cornerRadius: Self.trailingPosterCornerRadius, style: .continuous))
          .imageGallerySource(index: 0, in: posterGallery, cornerRadius: Self.trailingPosterCornerRadius)
          .padding(.top, phase.topChromeInset)
          // A poster-only title's poster stood over the playing trailer, covering it
          // (Sasha, 2026-12-14): it fades out with the trailer's arrival and back in when
          // the trailer ends — opacity, not removal, so it stays the page's zoom target.
          .opacity(isTrailerShowing ? 0 : 1)
          .transition(.opacity)
          .accessibilityHidden(true)
      }
      if !usesAdaptivePosterHero {
        // From a little way into the picture, so its top keeps its colour.
        CompactHeroScrim(start: size.height > 0
                         ? min(Self.phoneScrimMaxStart,
                               (phase.topChromeInset + still * Self.phoneScrimStillShare) / size.height)
                         : 0.38)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .top)
    .clipped()
    .modifier(HeroPictureDissolve(isOn: blursIntoPage))
    .allowsHitTesting(false)
    .animation(.easeInOut(duration: 0.6), value: trailer.isReady)
    .animation(.easeInOut(duration: 0.6), value: trailer.isFrameShown)
  }

  /// Half of what stands between the status capsule and the logo: the stack's
  /// spacing and the title block's own top inset.
  static let phoneBadgeGapCut: CGFloat = (contentSpacing + bottomInset / 1.5) / 2
  /// Play's top, as a share of the picture under the bars.
  static let phonePlayAt: CGFloat = 0.88
  /// A poster-only title's poster, as a share of the picture's height.
  static let phonePosterShare: CGFloat = 0.5
  /// …and the least it shrinks to for a tall title (large text, a long name).
  static let phonePosterMinShare: CGFloat = 0.3
  /// The least room between the poster and the words under it.
  static let phonePosterGap: CGFloat = 12

  /// The poster's height above a title block `titleHeight` tall. The words grow upward from
  /// Play and ran onto the poster's foot at a large text size (seen 2026-12-24).
  static func phonePosterHeight(still: CGFloat, titleHeight: CGFloat) -> CGFloat {
    let room = (still * phonePlayAt).rounded() - actionsGap - titleHeight - phonePosterGap
    return min((still * phonePosterShare).rounded(), max((still * phonePosterMinShare).rounded(), room))
  }
  /// The phone hero's synopsis lines.
  private var phoneSynopsisLines: Int { tabletHeroLineLimit ?? Self.phonePlotLines }

  /// Synopsis lines under Play before «ЕЩЁ» (Sasha, 2026-11-16).
  static let phonePlotLines = 2
  /// The shade starts this far down the picture…
  static let phoneScrimStillShare: CGFloat = 0.35
  /// …and never lower than this share of the hero.
  static let phoneScrimMaxStart: CGFloat = 0.5
#endif

  /// The phone's one centred column (Sasha, 2026-11-10) instead of the leading one.
  private var centersColumn: Bool {
#if os(iOS) || os(visionOS)
    phoneHeroGrows || landscapeVariant.centersColumn
#else
    false
#endif
  }

  /// The wide hero's synopsis and subtitle cap: the Mac, iPad, and an iPhone turned on its
  /// side once it gets the wide layout (regular width, Pro Max / Plus) — there the
  /// synopsis ran five or six lines into a band only a phone's height tall (Sasha,
  /// 2026-11-29). The phone's own centred hero keeps its two-line slot.
  private var tabletHeroLineLimit: Int? {
#if os(iOS) || os(visionOS)
    if UIDevice.current.userInterfaceIdiom == .pad { return shortBandLineLimit ?? 3 }
    if isPhoneOnItsSide { return phoneOnItsSideLineLimit }
    return phoneHeroGrows ? nil : 3
#elseif os(macOS)
    // Three on the Mac too, the poster hero included (Sasha, 2026-11-29); two in a short
    // window (2026-12-02).
    shortBandLineLimit ?? 3
#else
    nil
#endif
  }

#if !os(tvOS)
  /// Two lines of synopsis in a short window: three left too much text for the room
  /// (Sasha, 2026-12-02). The window, not the band: on the Mac the band is 16:9 of the
  /// width, taller than a short window.
  private var shortBandLineLimit: Int? {
    let short = (pageHeight > 0 && pageHeight < Self.shortPageHeight)
      || (heroBandSize.height > 0 && heroBandSize.height < Self.shortBandHeight)
    return short ? 2 : nil
  }
  static let shortBandHeight: CGFloat = 560
  static let shortPageHeight: CGFloat = 720
#endif

#if !os(tvOS)
  /// The hero trailer is on screen in the picture and has drawn its first frame: the
  /// phone's still and a poster-only title's poster give way to it. Gone on readiness
  /// alone, they left the empty background for a moment (2026-12-14). Expanded, it has
  /// left the picture — but not on the Mac, whose hero keeps AVKit's placeholder.
  private var isTrailerShowing: Bool {
    guard trailer.isShowing else { return false }
#if os(macOS)
    return true
#else
    return !trailer.isExpanded
#endif
  }
#endif

#if !os(tvOS)
  /// Between the picture and the words: they keep their own presses, the rest of the
  /// picture (`height` of it from the top, nil for the whole band) is this one's.
  private func pictureTap(height: CGFloat?) -> some View {
    let isLoaded = backdropOutcome.map { $0.key == backdropKey && $0.loaded } ?? false
    return AnyView(
      HeroPictureTap(trailer: trailer, phase: phase, isTrailerShowing: isTrailerShowing,
                     candidates: isLoaded ? backdropCandidates : [],
                     poster: showsCornerPoster ? heroPosterURL : nil,
                     backdrops: externalMetadata.backdrops, stills: externalMetadata.stills,
                     title: mediaItem.displayTitle,
                     pictureSpace: pictureGallery, posterSpace: posterGallery)
        .frame(maxWidth: .infinity)
        .frame(height: height)
    )
  }
#endif

  private var columnAlignment: HorizontalAlignment { centersColumn ? .center : .leading }
  private var columnTextAlignment: TextAlignment { centersColumn ? .center : .leading }

  private func cornerPosterImage(url: URL, bandSize: CGSize) -> some View {
    let size = Self.posterAccentSize(in: bandSize)
    return CachedRemoteImage(url: url, contentMode: .fit)
      .frame(width: size.width, height: size.height)
      .clipShape(RoundedRectangle(cornerRadius: Self.trailingPosterCornerRadius, style: .continuous))
  }

#if os(tvOS)
  /// 2:3 at `trailingPosterWidth`, scaled down only when the band is too short.
  static func posterAccentSize(in bandSize: CGSize) -> CGSize {
    let width = trailingPosterWidth
    var height = width / CardAspect.poster.ratio
    let maxHeight = max(0, bandSize.height - horizontalInset * 2)
    if height > maxHeight, maxHeight > 0 {
      height = maxHeight
      return CGSize(width: height * CardAspect.poster.ratio, height: height)
    }
    return CGSize(width: width, height: height)
  }
#else
  /// 2:3, as tall as half the band — the upper half, which the title shares with it; the
  /// synopsis and the buttons below stay clear. A narrower window gets a smaller share, so
  /// the synopsis beside the poster keeps a reading width (Sasha, 2026-11-09).
  static func posterAccentSize(in bandSize: CGSize) -> CGSize {
    let share = posterAccentBandShares.first { bandSize.width >= $0.minWidth }?.share
      ?? posterAccentBandShares.last?.share ?? 0.5
    let height = max(0, bandSize.height * share)
    return CGSize(width: height * CardAspect.poster.ratio, height: height)
  }

  /// Band width breakpoints, widest first: a full Mac window or a landscape iPad Pro,
  /// a half-screen window or a portrait iPad, anything narrower.
  static let posterAccentBandShares: [(minWidth: CGFloat, share: CGFloat)] = [
    (1200, 0.5), (900, 0.42), (800, 0.34), (0, 0.3)
  ]
  /// Black over the blurred poster behind a poster hero, so the light chrome reads.
  static let posterWashDim: Double = 0.35
#endif

#if os(tvOS)
  @ViewBuilder
  private var cornerPosterAccent: some View {
    GeometryReader { band in
      if showsCornerPoster, let url = heroPosterURL {
        cornerPosterImage(url: url, bandSize: band.size)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
          .padding(.top, Self.horizontalInset)
          .padding(.trailing, Self.horizontalInset)
          .modifier(HiddenUnderBackdropTrailer(key: Route.backdropKey(itemID: mediaItem.id)))
          .accessibilityHidden(true)
      }
    }
  }

  /// The trailer with nothing on it: black surround, aspect-fit so nothing is cropped,
  /// and the preview's own player so it carries on from where the hero left it.
  @ViewBuilder
  private var fullScreenTrailer: some View {
    ZStack {
//      Color.black.ignoresSafeArea()
      if let player = trailer.player {
        TrailerVideoLayer(player: player, gravity: .resizeAspect)
          .ignoresSafeArea()
      }
    }
    .onAppear { trailer.setFullScreen(true) }
  }
#endif

  // MARK: - Background

#if !os(tvOS)
  /// Whether the hero's bottom edge has gone up under the window toolbar (Mac) or the
  /// navigation bar (iPhone, iPad). One write per crossing, read by the title page's bar
  /// alone.
  /// Everywhere once the whole hero is under the bar, nothing of it left in view: on
  /// iPhone it took over once the words above Play reached the bar, and the bar's backing
  /// and title came in over half a screen of picture (Sasha, 2026-11-29: «совсем когда
  /// все вне зоны видимости, все херо»).
  nonisolated private static func barTakesOver(
    heroFrame frame: CGRect,
    topChromeInset: CGFloat
  ) -> Bool {
    frame.maxY <= topChromeInset
  }

#if os(iOS)
  /// The hero's picture is under the floating tab bar: more of it than the bar's own
  /// rounding runs on past the page's bottom safe edge.
  nonisolated private static func reachesUnderTabBar(
    heroFrame frame: CGRect,
    bottomChromeEdge: CGFloat
  ) -> Bool {
    frame.maxY > bottomChromeEdge + 8
  }
#endif

#endif

  /// Textless enrichment first, then kino.pub's own `wide` when the payload sent one.
  /// Portrait sizes are never stretched into the hero — they sit in `trailingPosterAccent`.
  /// Nor is a `wide` too small, or with the title lettered in (``HeroStill``).
  static func backdropCandidates(for mediaItem: MediaItem, preferredBackdropURL: URL? = nil) -> [URL] {
    var seen = Set<String>()
    var urls: [URL] = []
    if let preferredBackdropURL, seen.insert(preferredBackdropURL.absoluteString).inserted {
      urls.append(preferredBackdropURL)
    }
    if mediaItem.posters.hasSpecifiedWide, let wide = mediaItem.posters.wide, !wide.isEmpty {
      let resolved = CoverArtwork.resolve(url: wide, kinopoiskID: mediaItem.kinopoisk)
      if seen.insert(resolved).inserted,
         let url = URL(string: resolved).flatMap(HeroStill.shared.candidate) {
        urls.append(url)
      }
    }
    return urls
  }

  /// kino.pub sent a `wide` the hero can use, as far as is known before it loads.
  static func hasHeroWide(_ mediaItem: MediaItem) -> Bool {
    guard mediaItem.posters.hasSpecifiedWide else { return false }
    return !hasUnfitWide(mediaItem)
  }

  /// Its `wide` is known to be a thumbnail or lettered. That file is asked for only after the worker
  /// had no backdrop, so the hero lays out for the poster until a picture does load.
  static func hasUnfitWide(_ mediaItem: MediaItem) -> Bool {
    guard let wide = mediaItem.posters.wide.flatMap(URL.init(string:)) else { return false }
    return HeroStill.shared.isUnfit(wide)
  }

  /// Nearly every title has a wide picture, so the page lays out for one until it is known
  /// that there is none: it opened with the poster on the right, which left again as the
  /// picture came (Sasha, 2026-12-26: «конечно обложка будет надо на лучшее надеяться»).
  /// Known: the candidates answered 404 a moment ago, or kino.pub's `wide` is unfit and
  /// asked for only after the worker had none.
  static func expectsPicture(candidates: [URL], item: MediaItem, lookupComplete: Bool) -> Bool {
    // No address yet: the title card names it once its metadata is in.
    guard !candidates.isEmpty else { return !lookupComplete }
    return !hasUnfitWide(item) && !FallbackRemoteImage.allMissing(candidates)
  }

  private var expectsPicture: Bool {
#if os(tvOS)
    let candidates = Self.backdropCandidates(for: mediaItem, preferredBackdropURL: preferredBackdropURL)
#else
    let candidates = backdropCandidates
#endif
    return Self.expectsPicture(candidates: candidates, item: mediaItem, lookupComplete: externalMetadataLoaded)
  }

#if os(tvOS)
  /// The corner poster only while there is no picture — from the backdrop's own load, as
  /// on the Mac and the iPad: it stayed beside a wide picture that had come in when kino.pub
  /// sent no `wide` (Sasha, 2026-12-04: «постер не пропадал после загрузки широкого»).
  /// Until the backdrop answers, one is expected (`expectsPicture`).
  private var needsPosterAccent: Bool {
    let key = Route.backdropKey(itemID: mediaItem.id)
    return !(backdropStage?.hasPicture(for: key) ?? expectsPicture)
  }
#else
  /// A picture behind the chrome — from the load, not a guess: loaded is a picture,
  /// failed is a poster. Until it answers, one is expected (`expectsPicture`).
  private var showsPicture: Bool {
    if let backdropOutcome, backdropOutcome.key == backdropKey {
      return backdropOutcome.loaded
    }
#if os(macOS)
    // The banner's picture is in hand: it is a picture hero from the first frame.
    if localCacheEpoch == 0, !openingBackdropURLs.isEmpty { return true }
#endif
    return expectsPicture
  }

  private var needsPosterAccent: Bool { !showsPicture }

  private var backdropKey: String {
    "\(localCacheEpoch)|" + backdropCandidates.map(\.absoluteString).joined(separator: "|")
  }

  private func noteBackdrop(loaded: Bool) {
    let key = backdropKey
    if let backdropOutcome, backdropOutcome.key == key, backdropOutcome.loaded == loaded { return }
    // Only a place the words were already laid out for is held (`holdsPicturePlace`).
    phase.heldBackdropKey = !loaded && showsPicture ? key : nil
    // No `withAnimation`: its transaction reached the whole hero, and when the picture
    // landed in the same update as the details payload, every structural change in it
    // (the button row, the facts line's ViewThatFits, the vibrant labels) crossfaded
    // the card's version with the title's — two button rows on screen (2026-11-30).
    // The backdrop layers animate `showsPicture` themselves.
    backdropOutcome = (key, loaded)
  }

  /// There is no picture after all (404 / 410): its place is given up.
  private func noteBackdropMissing() {
    if phase.heldBackdropKey == backdropKey { phase.heldBackdropKey = nil }
  }

  /// No picture on this visit (no network, say): the poster stands in. Not on a portrait
  /// iPad, whose words would go up to the top (156 pt, 2026-12-25).
  private func noteBackdropGivenUp() {
    if !padPortraitHero { noteBackdropMissing() }
  }

  /// One crossfade for every change of what the hero is: wash → picture, poster →
  /// picture, the chrome going dark over it.
  static let heroStateChange = Animation.easeInOut(duration: 0.5)
#endif

  /// `animation` once the details have settled (`MediaItemHeroPhase.detailsSettled`);
  /// `nil` before, which also cancels any animation the same update carries (the
  /// picture's `withAnimation` landing with the payload), so the card's hero turns into
  /// the title's in one frame instead of both drawn over each other.
  private func detailChangeAnimation(_ animation: Animation) -> Animation? {
    phase.detailsSettled ? animation : nil
  }

  /// How the hero's words change: a line that arrives with the details or the external
  /// metadata, or changes on a settled page, crossfades in — never pops (Sasha,
  /// 2026-12-01: «плавный переход оставь»). Words only: the button row keeps
  /// `detailChangeAnimation`, so the card's row and the title's are not drawn together.
  static let textArrival = Animation.smooth

  /// Portrait accent for a title known to have no picture.
  private var showsCornerPoster: Bool {
#if !os(tvOS)
    if holdsPicturePlace { return false }
#endif
    return needsPosterAccent && heroPosterURL != nil
  }

#if !os(tvOS)
  @Environment(\.colorScheme) private var systemColorScheme

  /// No picture and no poster to wash the band with — system labels on the page plate.
  /// A poster-only title keeps the blurred poster it opened on as its background, dimmed,
  /// with the same dark chrome a picture gets (Sasha, 2026-11-08): the plain plate under
  /// a corner poster read as a grey slab, and the toolbar went white on white over it.
  private var usesAdaptivePosterHero: Bool {
    !hasArtBackdrop
  }

  /// A picture, or the blurred poster standing in for one — once it has drawn, not
  /// merely because there is a URL for it.
  private var hasArtBackdrop: Bool {
    showsPicture || showsWash
  }

  /// The blurred poster drew. Kept in the phase, so a page rebuilt on coming back
  /// starts from what it already knew.
  private var showsWash: Bool {
    guard let heroWashURL else { return false }
    // The wash paints at once from the poster its card drew: no plate over it meanwhile.
    guard let outcome = phase.washOutcome, outcome.key == heroWashURL.absoluteString else {
      if Artwork.anyCachedImage(for: heroWashURL) != nil { return true }
      return ArtworkColorBackdropPreference.isOn
        && (openingColors != nil || Artwork.colors(for: heroWashURL) != nil)
    }
    return outcome.loaded
  }

  private func noteWash(loaded: Bool) {
    guard let key = heroWashURL?.absoluteString else { return }
    if let outcome = phase.washOutcome, outcome.key == key, outcome.loaded == loaded { return }
    // Not animated here for the reason in `noteBackdrop`; the backdrop layers animate it.
    phase.washOutcome = (key, loaded)
  }

  /// Settings › Appearance: the hero fades into the page's blurred copy of its picture.
  private var blursIntoPage: Bool { TitlePageBackdropPreference.isBlurred }

  private var heroChromeColorScheme: ColorScheme {
    usesAdaptivePosterHero ? systemColorScheme : .dark
  }
#endif

  /// Trailing column reserved in the title row — matches the poster in `heroCanvas`.
  private var posterColumnWidth: CGFloat {
#if os(tvOS)
    Self.trailingPosterWidth + Self.horizontalInset
#else
    Self.posterAccentSize(in: heroBaseBandSize).width + Self.horizontalInset
#endif
  }

  private var heroPrimaryForeground: Color {
#if os(tvOS)
    Color.Piratic.text
#else
    usesAdaptivePosterHero ? .primary : Color.Piratic.text
#endif
  }

  private var heroSecondaryForeground: Color {
#if os(tvOS)
    Color.Piratic.subtitle
#else
       usesAdaptivePosterHero ? Color.Piratic.text.opacity(0.85) : Color.Piratic.text.opacity(0.85)
#endif
  }

  private var heroMetaForeground: Color {
#if os(tvOS)
    Self.metaStyle
#else
    usesAdaptivePosterHero ? Color.primary.opacity(0.85) : Self.metaStyle
#endif
  }

#if !os(tvOS)
  /// The cover the cards draw (`medium`), so the wash comes out of the image cache.
  private var heroWashURL: URL? {
    _ = coverLanguage
    if localCacheEpoch == 0, let openingPosterURL { return openingPosterURL }
    guard !mediaItem.posters.medium.isEmpty else { return heroPosterURL }
    return URL(string: CoverArtwork.resolve(url: mediaItem.posters.medium, kinopoiskID: mediaItem.kinopoisk))
  }
#endif

  private var heroPosterURL: URL? {
#if !os(tvOS)
    _ = coverLanguage
#endif
    let raw = [mediaItem.posters.big, mediaItem.posters.medium, mediaItem.posters.small]
      .first(where: { !$0.isEmpty }) ?? ""
    guard !raw.isEmpty else { return nil }
    return URL(string: CoverArtwork.resolve(url: raw, kinopoiskID: mediaItem.kinopoisk))
  }

// Settings › Scores: read on every platform (`lineScores`).
  @AppStorage(TitleScoresPreference.showsAllKey) private var scoresShowAll = true
  @AppStorage(TitleScoresPreference.hiddenKey) private var scoresHidden = ""
  @AppStorage(TitleScoresPreference.ordersManuallyKey) private var scoresOrderManually = false
  @AppStorage(TitleScoresPreference.orderKey) private var scoresOrder = ""

#if !os(tvOS)
  @AppStorage(CoverArtworkPreferences.languageKey) private var coverLanguage = ""

  private var backdropCandidates: [URL] {
    _ = coverLanguage
    // Opened from the Home banner: the banner's own picture, so the page opens on the
    // still that was just on screen instead of waiting for the details to name one
    // (the Mac opened on a black band, then faded a different decode in — 2026-12-01).
    if !phoneHeroGrows, localCacheEpoch == 0, !openingBackdropURLs.isEmpty {
      return openingBackdropURLs
    }
    return Self.backdropCandidates(for: mediaItem, preferredBackdropURL: preferredBackdropURL)
  }

  /// The whole still at the trailing side, on its own colour (`WideHeroStage`).
  private func stagePicture(_ stage: WideHeroStage, height: CGFloat) -> some View {
    WideHeroStagePicture(urls: backdropCandidates, stage: stage, height: height, gallery: pictureGallery,
                         isUnderVideo: isTrailerShowing,
                         onLoaded: { noteBackdrop(loaded: true) },
                         onFailed: { noteBackdrop(loaded: false) },
                         onMissing: { noteBackdropMissing() },
                         onGaveUp: { noteBackdropGivenUp() })
      .id(localCacheEpoch)
      .onChange(of: stage.picture, initial: true) { _, decode in TitleHeroDecode.size = decode }
  }

#if os(iOS) || os(visionOS)
  private func wideDecodeSize(width: CGFloat) -> CGSize {
    stage(width: width)?.picture ?? WideHeroPicture.decodeSize(width: width)
  }

  /// The picture itself is in, not only expected.
  private func drawsWidePicture(width: CGFloat) -> Bool {
    if let backdropOutcome, backdropOutcome.key == backdropKey { return backdropOutcome.loaded }
    return FallbackRemoteImage.hasCachedImage(urls: backdropCandidates,
                                              size: wideDecodeSize(width: width),
                                              resizeMode: .fillTop)
  }

  private func wideScrollingBackdrop(size: CGSize) -> some View {
    // `WideHeroPicture` is black until its picture is in: the wash stands there meanwhile.
    let isDrawn = drawsWidePicture(width: size.width)
    let stage = stage(width: size.width)
    return ZStack(alignment: .top) {
      if !isDrawn {
        MediaItemPosterWash(url: heroWashURL, onOutcome: noteWash(loaded:), seed: openingColors)
        Color.black.opacity(!showsPicture && showsWash ? Self.posterWashDim : 0)
        Color.Piratic.posterHeroPlate.opacity(usesAdaptivePosterHero ? 1 : 0)
      }
      if !backdropCandidates.isEmpty, let stage {
        stagePicture(stage, height: size.height)
          .opacity(isDrawn ? 1 : 0)
      } else if !backdropCandidates.isEmpty {
        WideHeroPicture(urls: backdropCandidates, width: size.width, height: size.height,
                        coveredLeading: pageMargins?.coveredLeading ?? 0,
                        gallery: pictureGallery,
                        onLoaded: { noteBackdrop(loaded: true) },
                        onFailed: { noteBackdrop(loaded: false) },
                        onMissing: { noteBackdropMissing() },
                        onGaveUp: { noteBackdropGivenUp() })
          .id(localCacheEpoch)
          .opacity(isDrawn ? 1 : 0)
          .onChange(of: WideHeroPicture.decodeSize(width: size.width), initial: true) { _, decode in
            TitleHeroDecode.size = decode
          }
      }
      if let player = trailer.player, trailer.isReady, !trailer.isExpanded, let stage {
        TrailerVideoLayer(player: player, onShowing: { [trailer] in trailer.noteFrameShown($0, of: player) })
          .modifier(WideHeroStageMask(stage: stage, height: size.height))
          .transition(.opacity)
      } else if let player = trailer.player, trailer.isReady, !trailer.isExpanded {
        TrailerVideoLayer(player: player, coveredLeading: pageMargins?.leadingOverlay ?? 0,
                          onShowing: { [trailer] in trailer.noteFrameShown($0, of: player) })
          .allowsHitTesting(false)
          .transition(.opacity)
      }
    }
    .animation(.easeInOut(duration: 0.6), value: trailer.isReady)
    .animation(Self.heroStateChange, value: isDrawn)
  }
#else
  /// The candidates always load, whatever the hero currently is, so a backdrop the
  /// worker has for a title kino.pub sent no `wide` for still arrives and takes over.
  /// Under it the page's blurred poster, unwashed: the plain page under a picture still on
  /// its way read as a grey slab (Sasha, 2026-10-30). Over both, the poster hero's plate
  /// while there is no picture. Decode at the measured band so Retina pixels match
  /// what is drawn.
  @ViewBuilder
  private var scrollingBackdrop: some View {
    // Exactly the band, top-aligned: at 16:9 the same box (and cache entry) as the Home
    // banner's picture, so the still opened from it paints on the first frame, framed
    // as it was. The old decode was 24 % wider than the band and centred in it: a
    // picture wider than its frame, which slid in from the right whenever its frame
    // was laid out again under an animation (Sasha, 2026-12-01).
    // Always the banner's box, even when the words make the band taller (the picture
    // then fills it, a little cropped at the sides): a decode keyed by the band's height
    // missed the banner's whenever the band grew, and faded in over the poster's wash
    // (Sasha, 2026-12-01: The Odyssey came in from its blue poster).
    let decode = heroBandSize.width > 1
      ? HomeHeroCarousel.macPictureSize(width: heroBandSize.width, topBleed: phase.topChromeInset)
      : CGSize.zero
    ZStack {
      MediaItemPosterWash(url: heroWashURL, onOutcome: noteWash(loaded:), seed: openingColors)
      if !backdropCandidates.isEmpty, let stage {
        stagePicture(stage, height: max(heroBandSize.height, stage.band.height))
      } else if !backdropCandidates.isEmpty {
        FallbackRemoteImage(urls: backdropCandidates, contentMode: .fill, size: decode,
                            resizeMode: .fillTop, paintsFromMemory: true, fadesInFetched: true,
                            onLoaded: { noteBackdrop(loaded: true) },
                            onFailed: { noteBackdrop(loaded: false) },
                            onMissing: { noteBackdropMissing() },
                            onGaveUp: { noteBackdropGivenUp() },
                            onImage: { bitmap in
                              heroArtBitmap = bitmap
                              measureCaptionArt()
                            })
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          .galleryBackdropAway(in: pictureGallery)
          .galleryBackdropSource(in: pictureGallery)
          .id(localCacheEpoch)
          .onChange(of: decode, initial: true) { _, decode in TitleHeroDecode.size = decode }
          .onAppear {
            if DebugTrace.artwork {
              let list = backdropCandidates.map(\.absoluteString).joined(separator: " | ")
              print("[Artwork] hero id=\(mediaItem.id) candidates=\(list)")
            }
          }
      }
      // Poster hero: the wash, dimmed under the dark chrome; no poster at all: the plate.
      Color.black
        .opacity(!showsPicture && showsWash ? Self.posterWashDim : 0)
      Color.Piratic.posterHeroPlate
        .opacity(usesAdaptivePosterHero ? 1 : 0)

      // Kept while expanded: this view is the one AVKit took full screen, and shows its
      // «playing in full screen» placeholder meanwhile.
      if let player = trailer.player, trailer.isReady, let stage {
        TrailerVideoLayer(player: player, onShowing: { [trailer] in trailer.noteFrameShown($0, of: player) })
          .modifier(WideHeroStageMask(stage: stage, height: max(heroBandSize.height, stage.band.height)))
          .transition(.opacity)
      } else if let player = trailer.player, trailer.isReady {
        TrailerVideoLayer(player: player, onShowing: { [trailer] in trailer.noteFrameShown($0, of: player) })
          .allowsHitTesting(false)
          .transition(.opacity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
    .animation(.easeInOut(duration: 0.6), value: trailer.isReady)
  }

#endif

  /// Mac: the tvOS Home hero's legibility texture (`HeroBannerOverlay`: a 6% wash, the
  /// leading edge ramping in from a third of the way down, an eased bottom fade), and
  /// nothing fading the picture into the page — it ends on a clean edge. The flat
  /// top-and-bottom bands of the old backdrop scrim read as two slabs (Sasha, 2026-10-30).
  ///
  /// iPad takes the Mac's: fading into the page background went muddy grey in the light
  /// appearance, right under the white-on-glass buttons (Sasha, 2026-11-16) — the same
  /// fault the phone hero had, fixed there with a clean edge too.
  @ViewBuilder
  private var scrollingScrim: some View {
    if stage != nil {
      bottomShade
    } else {
      ZStack {
        HeroLegibilityTexture(tone: .black)
        bottomShade
      }
    }
  }

  /// A little more dark under the words than the shared texture gives (Sasha,
  /// 2026-11-09), and about twice that while the trailer plays behind them — moving
  /// pictures fight the text harder than a still.
  private var bottomShade: some View {
    LinearGradient(stops: [
      .init(color: .clear, location: Self.bottomShadeTop),
      .init(color: .black.opacity(trailer.isReady ? Self.bottomShadeTrailer : Self.bottomShadeStill),
            location: 1)
    ], startPoint: .top, endPoint: .bottom)
    .allowsHitTesting(false)
    .animation(.easeInOut(duration: 0.6), value: trailer.isReady)
  }

  /// Dark enough that the white Play stands off any picture, as the Apple TV app's
  /// does (Sasha, 2026-12-01: was 0.25 / 0.5 from 40%).
  static let bottomShadeTop: CGFloat = 0.3
  static let bottomShadeStill: Double = 0.7
  static let bottomShadeTrailer: Double = 0.8
#endif

  // MARK: - Foreground

  /// Wide screens (tvOS / Mac): two columns — title + actions | everything written.
  /// The third "starring" column is gone; its lines moved under the synopsis.
  /// Phone keeps a single stacked column, with the metadata row above the buttons.
  /// Hero chrome reads as dark over a picture: plot/credits use `Color.primary` via
  /// `Color.Piratic.text`, and tvOS does not pin `preferredColorScheme` — light
  /// appearance made the synopsis black on dark artwork (unreadable). With no picture
  /// behind it, it follows the appearance instead (`heroChromeColorScheme`).
  private var content: some View {
    contentBody
      .environment(\.colorScheme, heroChromeColorScheme)
#if os(tvOS)
      // In step with the picture fading out of / back into the backdrop.
      .animation(.easeInOut(duration: 0.45), value: heroChromeColorScheme)
#endif
  }

  @ViewBuilder
  private var contentBody: some View {
#if os(iOS)
    if landscapeVariant != .standard {
      landscapeVariantBody
    } else {
      standardContentBody
    }
#else
    standardContentBody
#endif
  }

#if os(iOS)
  /// The landscape trial heroes on the picture (Sasha, 2026-12-17: the wide hero's
  /// logo, synopsis, people, scores and three big buttons covered the whole trailer).
  /// Each keeps the trailer as clear as it can (`PhoneLandscapeHeroVariant`); what is no
  /// longer on the picture goes under it (`landscapeBelowFold`).
  /// Erase each layout before the builder combines the cases. Otherwise Swift resolves
  /// the metadata for every layout when the band is laid out during player dismissal.
  @ViewBuilder
  private var landscapeVariantBody: some View {
    switch landscapeVariant {
    case .standard, .actionsInBar:
      // B: the logo and the buttons are in the bar; nothing on the picture.
      Color.clear
    case .likePortrait, .likePortraitCaption:
      // The portrait iPhone's lines over its buttons, small, at the picture's foot.
      let layout = VStack(spacing: Self.contentSpacing) {
        if landscapeVariant == .likePortraitCaption {
          titleSupplementaryBlock
            .heroTextArrival(value: [phoneCaption, supplementaryUnderTitle])
        }
        Spacer(minLength: 0)
        VStack(spacing: Self.contentSpacing / 2) {
          if landscapeVariant == .likePortrait {
            titleSupplementaryBlock
              .heroTextArrival(value: [phoneCaption, supplementaryUnderTitle])
          }
          factsLine
          scoresLine
        }
        actions
      }
      .padding(.top, Self.contentSpacing / 2)
      .pageMarginPadding(fallback: Self.horizontalInset)
      .padding(.bottom, bottomContentInset)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      AnyView(layout)
    case .smallActions:
      let layout = HStack(alignment: .bottom, spacing: Self.columnGutter) {
        VStack(alignment: .leading, spacing: Self.contentSpacing) {
          titleBlock
          smallActionsFactsLine
        }
        Spacer(minLength: 0)
        actions
          .fixedSize()
      }
      .pageMarginPadding(fallback: Self.horizontalInset)
      .padding(.bottom, bottomContentInset)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
      AnyView(layout)
    case .twoColumns:
      // D: the title and what to do on the left, what it is on the right.
      let layout = HStack(alignment: .bottom, spacing: Self.columnGutter) {
        VStack(alignment: .leading, spacing: Self.contentSpacing) {
          titleBlock
          factsLine
          actions
            .padding(.top, Self.contentSpacing / 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        VStack(alignment: .leading, spacing: Self.contentSpacing / 2) {
          landscapePlot(lines: 3)
          playbackLine
          scoresLine
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .pageMarginPadding(fallback: Self.horizontalInset)
      .padding(.bottom, bottomContentInset)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
      AnyView(layout)
    case .pictureFirst:
      // E: the logo alone on the picture, the rest under it.
      let layout = titleBlock
        .pageMarginPadding(fallback: Self.horizontalInset)
        .padding(.bottom, bottomContentInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
      AnyView(layout)
    case .portraitStack:
      // G: the portrait hero's order on its side (Sasha, 2026-12-17). The logo, wide,
      // stands in the bar's place from the top edge, between Back and the trailing
      // items; the caption under it. The band ends at the tab bar and the buttons are its
      // last row, the year and genres over them; the scores, the synopsis and the playback
      // line go on right under them, under the tab bar (`landscapeBelowFold`).
      let layout = VStack(spacing: Self.contentSpacing) {
        titleBlock
          .padding(.top, portraitStackLogoLift)
        Spacer(minLength: 0)
        factsLine
        actions
      }
      .pageMarginPadding(fallback: Self.horizontalInset)
      .padding(.bottom, bottomContentInset)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      AnyView(layout)
    case .sideColumn:
      // F: everything in one narrow column on the left, the trailer clear on the right,
      // as the streaming apps' landscape phone pages keep their words to one side.
      let layout = VStack(alignment: .leading, spacing: Self.contentSpacing) {
        Spacer(minLength: 0)
        titleBlock
        factsLine
        scoresLine
        landscapePlot(lines: 3)
        actions
          .padding(.top, Self.contentSpacing / 2)
      }
      .frame(width: sideColumnWidth, alignment: .leading)
      .pageMarginPadding(fallback: Self.horizontalInset)
      .padding(.bottom, bottomContentInset)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(alignment: .leading) {
        // A dark edge under the column, open on the right, from under the bar.
        LinearGradient(stops: [.init(color: .black.opacity(0.7), location: 0),
                               .init(color: .black.opacity(0.45), location: 0.55),
                               .init(color: .clear, location: 1)],
                       startPoint: .leading, endPoint: .trailing)
          .frame(width: sideColumnWidth + (pageMargins?.leading ?? Self.horizontalInset) * 2 + Self.columnGutter * 2)
          .padding(.top, -phase.topChromeInset)
          .allowsHitTesting(false)
      }
      AnyView(layout)
    }
  }

  /// G: how far the title block moves up from under the bars, so the logo's top is
  /// `portraitStackLogoTop` from the screen's top edge — in the bar's row, not under it
  /// (Sasha, 2026-12-17: «в тулбаре, но не совсем, по факту на его месте»).
  private var portraitStackLogoLift: CGFloat {
    Self.portraitStackLogoTop - phase.topChromeInset - titleTopInset
  }
  static let portraitStackLogoTop: CGFloat = 8
  /// G's logo stays clear of the bar's items: Back on the left, the trailer's
  /// speaker, Download and «…» on the right (≈ 194 pt from the edge on a Pro Max).
  static let portraitStackBarItemsClearance: CGFloat = 210
  /// G's logo box: as tall as a share of the short side, the bar's row at the least.
  static let portraitStackLogoHeightShare: CGFloat = 0.2
  static let portraitStackLogoMinHeight: CGFloat = 44
  /// G's lettered title, when there is no logo: two lines at most, a size the bar's row
  /// carries — the hero's 28 pt ran across the top as one huge label (Sasha, 2026-12-17).
  static let portraitStackTitleFont: Font = .title3.weight(.bold)

  /// F's column: two fifths of the band.
  private var sideColumnWidth: CGFloat {
    heroBandSize.width > 0 ? (heroBandSize.width * 0.4).rounded() : 320
  }

  /// The synopsis at `lines` lines, the trial heroes' own size and side.
  private func landscapePlot(lines: Int) -> some View {
    Group {
      if hasSynopsis {
        MediaItemPlotView(
          title: mediaItem.displayTitle,
          plot: synopsis.plot,
          lead: synopsis.lead,
          maxLines: lines,
          centered: centersColumn,
          focus: $focus,
          popupSubtitle: popupOriginalTitle,
          summary: MediaItemSynopsisSummary(mediaItem: mediaItem, metadata: externalMetadata,
                                                connected: lineOpening),
          popupLinks: popupLinks,
          onOpen: episodeInfoAction,
          openRequest: infoOpenRequest
        )
        .frame(maxWidth: MediaItemPlotView.maxWidth, alignment: centersColumn ? .center : .leading)
      }
    }
    .heroTextCrossfade(value: synopsisText, alignment: .top)
  }

  /// C's one line: the facts, then the runtime and the badges; the facts alone when the
  /// two do not fit.
  private var smallActionsFactsLine: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Self.metaSpacing * 2) {
        factsLine.fixedSize()
        playbackLine.fixedSize()
      }
      factsLine
    }
  }

  /// Under the trial heroes' picture, where the page goes on: what no longer sits on it.
  @ViewBuilder
  private var landscapeBelowFold: some View {
    switch landscapeVariant {
    case .standard, .twoColumns, .sideColumn:
      EmptyView()
    case .portraitStack:
      // G: what follows the buttons in the portrait hero, under the tab bar — on the
      // first scroll (Sasha, 2026-12-17).
      VStack(spacing: Self.contentSpacing / 2) {
        scoresLine
        landscapePlot(lines: Self.belowFoldPlotLines)
        playbackLine
      }
      .frame(maxWidth: .infinity)
      .pageMarginPadding(fallback: Self.horizontalInset)
      .environment(\.colorScheme, heroChromeColorScheme)
    case .likePortrait, .likePortraitCaption:
      // Right under the buttons, as the portrait hero's (Sasha, 2026-12-17).
      VStack(spacing: Self.contentSpacing / 2) {
        landscapePlot(lines: 2)
        playbackLine
      }
      .frame(maxWidth: .infinity)
      .pageMarginPadding(fallback: Self.horizontalInset)
      .environment(\.colorScheme, heroChromeColorScheme)
    case .actionsInBar:
      VStack(spacing: Self.contentSpacing / 2) {
        factsLine
        scoresLine
        landscapePlot(lines: 2)
        playbackLine
      }
      .frame(maxWidth: .infinity)
      .pageMarginPadding(fallback: Self.horizontalInset)
      .padding(.top, Self.contentSpacing)
      .environment(\.colorScheme, heroChromeColorScheme)
    case .smallActions:
      VStack(alignment: .leading, spacing: Self.contentSpacing) {
        landscapePlot(lines: Self.belowFoldPlotLines)
        // After the synopsis, under the tab bar: Sasha only asked where they were (2026-12-17).
        scoresLine
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .pageMarginPadding(fallback: Self.horizontalInset)
      .environment(\.colorScheme, heroChromeColorScheme)
    case .pictureFirst:
      // The facts and scores beside the buttons, then the synopsis and playback line.
      VStack(alignment: .leading, spacing: Self.contentSpacing / 2) {
        HStack(alignment: .center, spacing: Self.columnGutter) {
          VStack(alignment: .leading, spacing: Self.contentSpacing / 2) {
            factsLine
            scoresLine
          }
          Spacer(minLength: 0)
          actions
            .fixedSize()
        }
        landscapePlot(lines: 2)
          .padding(.top, Self.contentSpacing / 2)
        playbackLine
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .pageMarginPadding(fallback: Self.horizontalInset)
      .padding(.top, Self.contentSpacing)
      .environment(\.colorScheme, heroChromeColorScheme)
    }
  }
  static let belowFoldPlotLines = 3

  /// The logo in the bar's middle (A, A′, B), the title's name there once the page has
  /// scrolled past the picture. The page's own principal item steps aside
  /// (`MediaItemHeroPhase.heroOwnsPrincipal`).
  private var barLogo: some View {
    let past = phase.isHeroPastToolbar
    return ZStack {
      TitleLogoSlot(
        resolution: TitleLogoResolution(url: titleLogoURL, lookupComplete: externalMetadataLoaded),
        maxWidth: Self.barLogoSize.width,
        maxHeight: Self.barLogoSize.height,
        textMaxWidth: Self.barLogoSize.width,
        alignment: .center,
        policy: opensFromList ? .whenReady : .whenResolved,
        revealsWithBlur: logoBlursIn,
        namesSoon: true,
        onMarkChange: { titleLogoMark = $0 },
        onDeliveredLanguageChange: { if let language = $0 { deliveredLogoLanguage = language } }
      ) {
        Text(verbatim: mediaItem.displayTitle)
          .font(.headline)
          .lineLimit(1)
          .foregroundStyle(.white)
      }
      .id(localCacheEpoch)
      .shadow(color: .black.opacity(0.4), radius: 8, x: 0, y: 1)
      .opacity(past ? 0 : 1)
      Text(verbatim: mediaItem.displayTitle)
        .font(.headline)
        .lineLimit(1)
        .opacity(past ? 1 : 0)
    }
    .animation(.easeInOut(duration: 0.2), value: past)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(mediaItem.displayTitle)
    .accessibilityAddTraits(.isHeader)
  }
  static let barLogoSize = CGSize(width: 190, height: 32)


  /// B: Bookmarks and Play in the bar, left of the trailer's buttons and «…». Top bar
  /// trailing, not the primary action: the page's own primary actions are laid out to
  /// the right of it, and the primary action from the hero went right of «…».
  /// B's bar item, one per action slot in the toolbar content below.
  @ToolbarContentBuilder
  private func barActionItem(for appearance: MediaActionAppearance) -> some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) {
      barActionControl(for: appearance)
    }
    .sharedBackgroundVisibility(appearance.chrome == .circle ? .hidden : .automatic)
  }

  /// Six of the bar's action slots from `start`; two calls cover every `MediaActionID` (11).
  /// Slots, not a `ForEach`: in toolbar content the iOS 26.5 SDK has no `ForEach` that
  /// takes `ToolbarContent`, and the build failed on it (CI 2026-12-18/19). Six per call
  /// keeps each builder block small. An empty slot adds nothing.
  @ToolbarContentBuilder
  private func barActionSlots(from start: Int) -> some ToolbarContent {
    if let appearance = barAppearance(at: start + 0) { barActionItem(for: appearance) }
    if let appearance = barAppearance(at: start + 1) { barActionItem(for: appearance) }
    if let appearance = barAppearance(at: start + 2) { barActionItem(for: appearance) }
    if let appearance = barAppearance(at: start + 3) { barActionItem(for: appearance) }
    if let appearance = barAppearance(at: start + 4) { barActionItem(for: appearance) }
    if let appearance = barAppearance(at: start + 5) { barActionItem(for: appearance) }
  }

  /// The bar's action at a slot, nil past the end of the row.
  private func barAppearance(at index: Int) -> MediaActionAppearance? {
    let row = actionAppearances
    return row.indices.contains(index) ? row[index] : nil
  }

  /// B's control in the bar. Its own function: inline in the `ForEach` the modifier chain
  /// timed the Xcode 26.6 type checker out (CI, 2026-12-17).
  private func barActionControl(for appearance: MediaActionAppearance) -> some View {
    let control = actionControl(for: appearance)
      .accessibilityIdentifier("piratic.hero.\(appearance.id.rawValue)")
    let sized = control
      // The bar's own height, as «…» beside them.
      .environment(\.mediaActionControlSize, .regular)
      .environment(\.mediaActionLabelHeight, Self.landscapeActionLabelHeight)
      .environment(\.mediaActionLabelFont, Self.landscapeActionLabelFont)
      .environment(\.colorScheme, heroChromeColorScheme)
    // `actions` isn't on screen in this layout, so its observers that end the loading
    // state don't run: the bar's controls carry their own.
    return sized
      .onChange(of: isWatched) { _, _ in loadingActions.remove(.markWatched) }
      .onChange(of: isInWatchlist) { _, _ in loadingActions.remove(.follow) }
  }

  @ToolbarContentBuilder
  private var landscapeBarActions: some ToolbarContent {
    if landscapeVariant.logoInBar {
      ToolbarItem(placement: .principal) {
        // The bar lays its principal item out from the leading side on a phone on its
        // side; the whole room between the items, with the logo in its middle, centres it.
        barLogo
          .offset(x: barLogoShift)
          .frame(maxWidth: .infinity)
          .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { room in
            // The room is off centre when the trailing items are wider than Back: the logo
            // moves to the screen's middle, as far as the room lets it.
            let width = heroBandSize.width
            guard width > 0 else { return }
            let slack = max(0, (room.width - Self.barLogoSize.width) / 2)
            let shift = min(max(width / 2 - room.midX, -slack), slack).rounded()
            if barLogoShift != shift { barLogoShift = shift }
          }
      }
    }
    if landscapeVariant == .actionsInBar {
      // One item each. A circle is glass already: the bar's own capsule around it drew a
      // button in a button (Sasha, 2026-12-17), so it goes without. Play keeps the bar's:
      // the bar draws its prominent fill.
      // Slots, not a `ForEach`: see `barActionSlots(from:)`.
      barActionSlots(from: 0)
      barActionSlots(from: 6)
      ToolbarSpacer(.fixed, placement: .topBarTrailing)
    }
  }
#endif

  /// Title / logo at the top, synopsis and actions on the bottom — Yellowstone layout.
  @ViewBuilder
  private var standardContentBody: some View {
    Group {
#if os(tvOS)
      standardColumn
#else
      if let stagePoster {
        // One block beside the poster, the title over its details.
        HStack(alignment: .bottom, spacing: WideHeroStage.posterGap) {
          stagePoster
          VStack(alignment: columnAlignment, spacing: 0) {
            heroTitleRow
            heroBottomBlock
          }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
      } else {
        standardColumn
      }
#endif
    }
    // On the page margin every section under the hero starts at — clear of the iPad's
    // sidebar and the iPhone's notch (`PageMargins`), the sections' own inset elsewhere.
    // The Mac had the bottom gap on the sides too, 28 pt against the sections' 40, so
    // logo and buttons stood left of «Трейлеры и видео» (Sasha, 2026-12-04). The gap
    // under Play stays the short one (Sasha, 2026-12-01: it was too tall).
    .pageMarginPadding(fallback: Self.horizontalInset)
    .padding(.bottom, bottomContentInset)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: centersColumn ? .top : .topLeading)
  }

  private var standardColumn: some View {
    VStack(alignment: columnAlignment, spacing: 0) {
      heroTitleRow
      Spacer(minLength: 0)
      heroBottomBlock
    }
  }

  /// The people end level with the buttons, as the Apple TV app sets them. Their scores'
  /// two lines are kept from the first frame (`stackedScores`), so the cast arriving
  /// above them moves nothing under it. A starring line that wraps grows this column
  /// upward into the spacer — it does not push the scores off the buttons.
  private var peopleColumnAlignment: VerticalAlignment { .bottom }

  /// The written column and the buttons under it, with the people in a column of their
  /// own on the right once the hero is wide enough for one (Sasha, 2026-11-08) — bottom
  /// aligned with the buttons, as the Apple TV app sets «В главных ролях».
  @ViewBuilder
  private var heroBottomBlock: some View {
    HStack(alignment: peopleColumnAlignment, spacing: Self.columnGutter) {
      leadingBottomColumn
#if !os(tvOS)
        .frame(width: showsCreditsColumn ? creditsRoom.map { $0 - creditsColumnWidth } : nil,
               alignment: .leading)
#endif
      if showsCreditsColumn {
        creditsBlock
          .frame(width: creditsColumnWidth, alignment: .leading)
      }
#if !os(tvOS)
      if posterColumnReachesWords {
        Color.clear
          .frame(width: max(0, posterColumnWidth - Self.columnGutter))
          .accessibilityHidden(true)
      }
#endif
    }
  }

  @ViewBuilder
  private var leadingBottomColumn: some View {
#if os(iOS) || os(visionOS)
    VStack(alignment: columnAlignment, spacing: Self.contentSpacing) {
      detailColumn
      actions
        .padding(.top, Self.actionsGap)
    }
#else
    VStack(alignment: .leading, spacing: Self.columnGutter) {
      detailColumn
      actions
    }
#endif
  }

  private var statusLine: some View {
    // Above the facts, not in them, for now (Sasha, 2026-11-09); the Diagnostics
    // switch puts it back first in the line.
    Group {
      if !FeatureFlags.heroStatusInFactsLine, let status = heroStatus {
        if statusClosesCaption {
          TitleStatusBadge(status.text(mediaItem.episodeNoun))
        } else {
          statusBadge(status.text(mediaItem.episodeNoun))
        }
      }
    }
    .heroTextCrossfade(value: heroStatus?.text(mediaItem.episodeNoun),
                       alignment: centersColumn ? .center : .leading)
  }

  private func statusBadge(_ text: String) -> some View {
    TitleStatusBadge(text)
#if !os(tvOS)
      // Further from the caption above it (Sasha, 2026-12-02: «ниже на 6»),
      // then 4 pt back towards the logo (Sasha, 2026-12-15).
      .padding(.top, 2)
#endif
      .padding(.bottom, Self.contentSpacing / 2)
  }

  @ViewBuilder
  private var synopsisBlock: some View {
    if hasSynopsis {
#if os(tvOS)
      MediaItemPlotView(
        title: mediaItem.displayTitle,
        plot: synopsis.plot,
        lead: synopsis.lead,
        // Three lines, as the Mac's hero reads (Sasha, 2026-12-17: five filled the
        // band over the picture).
        maxLines: Self.tvSynopsisLines,
        focus: $focus,
        allowsFocus: MediaItemHeroFocusPolicy.plotAllowsFocus(entryLanded: actionEntryClaimed),
        popupSubtitle: popupOriginalTitle,
        summary: MediaItemSynopsisSummary(mediaItem: mediaItem, metadata: externalMetadata,
                                                connected: lineOpening),
        popupLinks: popupLinks,
        onOpen: episodeInfoAction
      )
      .padding(.vertical, Self.contentSpacing / 2)
#else
      MediaItemPlotView(
        title: mediaItem.displayTitle,
        plot: synopsis.plot,
        lead: synopsis.lead,
        // Not on a phone: there the poster is above the words, not beside them.
        expandsFully: tabletHeroLineLimit == nil && showsCornerPoster && !centersColumn,
        maxLines: tabletHeroLineLimit,
        focus: $focus,
        popupSubtitle: popupOriginalTitle,
        summary: MediaItemSynopsisSummary(mediaItem: mediaItem, metadata: externalMetadata,
                                                connected: lineOpening),
        popupLinks: popupLinks,
        onOpen: episodeInfoAction,
        openRequest: infoOpenRequest
      )
      .padding(.vertical, Self.contentSpacing / 2)
      .heroTextCrossfade(value: synopsisText,
                         alignment: centersColumn ? .top : .topLeading)
#endif
    }
  }

  /// What it is, how it scores, what it is about, what it plays in (Sasha, 2026-11-08):
  /// «[Новый сезон] 2025–26 сериал  3 сезона, окончен  Триллер, драма, спорт  США  18+»,
  /// then «IMDb 6.8 (1.9K)  КП 6.8 (139)  TMDB 67% (44)», the synopsis, and
  /// «[4K]  Дубляж  Рус, англ». The people follow inline only when there is no room for
  /// their column and the screen is not a phone's.
  private var detailColumn: some View {
    VStack(alignment: columnAlignment, spacing: Self.contentSpacing) {
      if keepsLineRoom {
        if !statusClosesCaption { statusLine }
        ZStack(alignment: .topLeading) {
          phoneLineSlot(lines: 1, font: heroMetadataFont)
          factsLine
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottomLeading) { finaleOverFactsRoom }
      } else {
        statusLine
        factsLine
      }
      // No overview at all: no paragraph, so no lone «ЕЩЁ» capsule taking focus
      // (2026-11-08). The popup's facts stay reachable from More.
      if keepsLineRoom {
        // No synopsis and none to come: no hole either.
        if hasSynopsis || awaitsSynopsis {
          phoneLineSlot(lines: tabletHeroLineLimit ?? 1, font: MediaItemPlotView.font)
            .padding(.vertical, Self.contentSpacing / 2)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topLeading) { synopsisBlock }
        }
        phoneLineSlot(lines: 1, font: heroCaptionFont)
          .frame(maxWidth: .infinity)
          .overlay(alignment: .leading) { playbackLine }
      } else {
        synopsisBlock
        playbackLine
      }
      // After the age, under the playback line — or in the people's column, under the
      // director, when the hero is wide enough for one (Sasha, 2026-12-01).
      // Elsewhere without the column the scores close the playback line (`playbackLine`).
      if !showsCreditsColumn, centersColumn {
        scoresLine
      }
    }
    .frame(maxWidth: .infinity, alignment: centersColumn ? .center : .leading)
#if os(tvOS)
    // Separate from the action row so Down leaves this section at the page's
    // `defaultFocus` (Play), not the geometrically nearest trailing circle.
    .focusSection()
#endif
  }

  @ViewBuilder
  private var heroTitleRow: some View {
    if centersColumn {
      titleBlock
    } else {
      // One row with the poster or without: the title made anew as the poster came looked
      // for its logo from the start, and its name came later still (2026-12-26).
      HStack(alignment: .top, spacing: Self.columnGutter) {
        titleBlock
          .frame(maxWidth: .infinity, alignment: .leading)
        if showsCornerPoster {
          Color.clear
            .frame(width: posterColumnWidth)
            .accessibilityHidden(true)
        }
      }
    }
  }

  @ViewBuilder
  private var titleBlock: some View {
    // Same session as the Home banner: cached logo on the first frame, empty for a moment
    // while one is expected, then the lettered title until it comes (`namesSoon`).
    // Under a logo the subtitle is no wider than the logo is drawn — a long romaji title
    // ran across the window (Sasha, 2026-10-30). Under lettered type it keeps its width.
    // The phone's caption carries the country and keeps its own width: capped to the
    // logo it wrapped at « · США» (Sasha, 2026-11-16).
    SecondLineCappedToFirst(capsWidth: resolvedTitleLogoMark == .logo && !captionCarriesCountry,
                            alignment: columnAlignment) {
      TitleLogoSlot(
        resolution: TitleLogoResolution(
          url: titleLogoURL,
          lookupComplete: externalMetadataLoaded
        ),
        maxWidth: logoMaxWidth,
        maxHeight: logoMaxHeight,
        // G: no wider than the logo's room between the bar's items.
        textMaxWidth: lettersTitleInBarRow ? logoMaxWidth : .infinity,
        alignment: columnAlignment,
        policy: opensFromList ? .whenReady : .whenResolved,
        revealsWithBlur: logoBlursIn,
        namesSoon: true,
        flight: bannerItemID.map { HeroFlightSpot(id: $0, end: .page) },
        onMarkChange: { titleLogoMark = $0 },
        // A slot rebuilt on coming back paints the logo from the cache and knows no
        // served language: keep the one it said before, or the subtitle flips.
        onDeliveredLanguageChange: { if let language = $0 { deliveredLogoLanguage = language } }
      ) {
        titlePrimaryText
      }
      .id(localCacheEpoch)
      .frame(minHeight: titleSlotHeight, alignment: .bottomLeading)
      HStack(spacing: Self.metaSpacing) {
        ZStack(alignment: .topLeading) {
          // Outside the flight: an empty line is not a line to fly to.
          if keepsLineRoom { phoneLineSlot(lines: 1, font: heroCaptionFont) }
          titleSupplementaryBlock
            // Inside the flight: the copy in the air takes a change of the line as smoothly.
            .heroTextArrival(value: [phoneCaption, supplementaryUnderTitle])
            .heroFlight(.caption, id: bannerItemID, end: .page, centered: centersColumn)
        }
        if statusClosesCaption {
          // The line is always as high as the badge, so the badge moves nothing.
          ZStack(alignment: .leading) {
            TitleStatusBadge(" ")
              .hidden()
              .accessibilityHidden(true)
            statusLine
          }
          .fixedSize()
        }
      }
      .padding(.top, titleSupplementaryTopInset)
      // The details' own step under the badge: the two columns stand without one.
      .padding(.bottom, statusClosesCaption ? Self.contentSpacing : 0)
    }
    .id(mediaItem.id)
    .padding(.top, titleTopInset)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(titleAccessibilityLabel)
    // Inside the bounds: the press is the logo's own, and the picture beside it stays the
    // picture's (`HeroPictureTap`).
    .modifier(HeroOpensInfo(action: openInfoFromHero))
    .modifier(TitleBlockHorizontalBounds(reservePosterColumn: showsCornerPoster && !centersColumn,
                                         alignment: centersColumn ? .center : .leading,
                                         bandWidth: titleBandWidth))
  }

  /// G sets its title in the bar's row (`PhoneLandscapeHeroVariant.portraitStack`).
  private var lettersTitleInBarRow: Bool {
#if os(iOS)
    landscapeVariant == .portraitStack
#else
    false
#endif
  }

  private var titleTextFont: Font {
#if os(iOS)
    if lettersTitleInBarRow { return Self.portraitStackTitleFont }
#endif
    return Self.titleFont
  }

  /// The title, and the country now written under it rather than in the facts line.
  private var titleAccessibilityLabel: String {
    [mediaItem.displayTitle,
     captionCarriesCountry ? phoneCountry : nil,
     statusClosesCaption ? heroStatus?.text(mediaItem.episodeNoun) : nil]
      .compactMap { $0 }
      .joined(separator: ", ")
  }

#if os(tvOS)
  private var landscapeVariant: PhoneLandscapeHeroVariant { .standard }
  private var bottomContentInset: CGFloat { Self.bottomInset }
  private var titleTopInset: CGFloat { Self.bottomInset / 1.5 }
#endif

  /// The band's width for the title's cap; tvOS measures by its container instead.
  private var titleBandWidth: CGFloat {
#if os(tvOS)
    0
#else
    heroBandSize.width
#endif
  }

  /// The logo's box. Phone: the Home banner's phone budget, 70% × 26% of the width.
  /// Mac and iPad: a share of the band, never more than the fixed box — in a narrow
  /// window the logo stayed 440 pt wide and took the hero (Sasha, 2026-12-01; the Apple TV
  /// app's shrinks with its window).
  private var logoMaxWidth: CGFloat {
#if os(iOS) || os(visionOS)
    if let box = logoBoxOnItsSide { return box.width }
    if centersColumn, heroBandSize.width > 0 { return (heroBandSize.width * CompactHeroLogo.widthShare).rounded() }
#endif
#if !os(tvOS)
#if os(macOS)
    // The banner's box, so the logo keeps its size from the banner to the page.
    if heroBandSize.width > 0 { return HomeHeroCarousel.wideLogoBox(width: heroBandSize.width).width }
#endif
    if let box = logoBoxOnItsSide { return box.width }
    if heroBandSize.width > 0 { return min(Self.logoMaxWidth, (heroBandSize.width * Self.logoWidthShare).rounded()) }
#endif
    return Self.logoMaxWidth
  }

  private var logoMaxHeight: CGFloat {
#if os(iOS) || os(visionOS)
    if let box = logoBoxOnItsSide { return box.height }
    if centersColumn, heroBandSize.width > 0 { return (heroBandSize.width * CompactHeroLogo.heightShare).rounded() }
#endif
#if !os(tvOS)
#if os(macOS)
    if heroBandSize.width > 0 { return HomeHeroCarousel.wideLogoBox(width: heroBandSize.width).height }
#endif
    if let box = logoBoxOnItsSide { return box.height }
    if heroBandSize.width > 0 { return min(Self.logoMaxHeight, (heroBandSize.width * Self.logoHeightShare).rounded()) }
#endif
    return Self.logoMaxHeight
  }

#if !os(tvOS)
  /// A phone on its side: a box from the screen's short side, as the iPad banner's
  /// (`HomeHeroCarousel.padLogoBox`), not a share of the width — 9 % of a 956 pt Pro Max
  /// was an 86 pt tall logo on a 440 pt screen, and the words under it ran under the
  /// tab bar (2026-12-17).
  private var logoBoxOnItsSide: CGSize? {
    guard isPhoneOnItsSide, pageHeight > 0 else { return nil }
    let short = pageHeight + pageBottomInset
#if os(iOS)
    if landscapeVariant == .portraitStack, heroBandSize.width > 0 {
      // G: wide, between the bar's items (Sasha, 2026-12-17: «лого вверху чересчур
      // маленькое… там же влезет больше»).
      // All the room between the bar's items, and never shorter than the bar's row.
      let width = heroBandSize.width - Self.portraitStackBarItemsClearance * 2
      return CGSize(width: max(0, width).rounded(),
                    height: max(Self.portraitStackLogoMinHeight,
                                (short * Self.portraitStackLogoHeightShare).rounded()))
    }
#endif
    // The variants on trial keep the picture clear: a smaller logo (Sasha, 2026-12-17).
    // C's bottom-left logo larger than the standard's (Sasha, 2026-12-17: «лого тут
    // побольше можно а то мелковато»).
    let scale: CGFloat = switch landscapeVariant {
    case .standard: 1
    case .smallActions: Self.logoOnItsSideSmallActionsScale
    default: Self.logoOnItsSideVariantScale
    }
    return CGSize(width: (short * Self.logoOnItsSideWidthShare * scale).rounded(),
                  height: (short * Self.logoOnItsSideHeightShare * scale).rounded())
  }
  static let logoOnItsSideVariantScale: CGFloat = 0.72
  static let logoOnItsSideSmallActionsScale: CGFloat = 1.35
  static let logoOnItsSideWidthShare: CGFloat = 0.6
  static let logoOnItsSideHeightShare: CGFloat = 0.12

  /// The synopsis on a phone on its side: two lines on a Pro Max, Plus or Air, one on a
  /// shorter screen, where two put Play under the tab bar (a 13 mini is 375 pt tall,
  /// 311 of it above the bar).
  private var phoneOnItsSideLineLimit: Int {
    pageHeight + pageBottomInset >= Self.twoLinesOnItsSideHeight ? 2 : 1
  }
  static let twoLinesOnItsSideHeight: CGFloat = 420
#endif

#if !os(tvOS)
  /// The band's width before the page measures it. On the Mac, the width a hero was
  /// last laid out at (`HomeHeroCarousel.lastWidth`): the logo box, the title's cap and
  /// the picture's decode are right from the first frame, and a logo opened from the
  /// banner keeps the banner's size instead of coming in at the fixed box and shrinking
  /// (Sasha, 2026-12-10). The height is left unknown, as before.
  @MainActor private static var initialBandSize: CGSize {
#if os(macOS)
    CGSize(width: HomeHeroCarousel.lastWidth, height: 0)
#else
    .zero
#endif
  }

  /// The wide hero's logo box as shares of the band's width.
  static let logoWidthShare: CGFloat = 0.3
  static let logoHeightShare: CGFloat = 0.09
#endif

  private var titlePrimaryText: some View {
    Text(mediaItem.displayTitle)
      .font(titleTextFont)
      .lineLimit(lettersTitleInBarRow ? 2 : nil)
      .foregroundStyle(heroPrimaryForeground)
      .multilineTextAlignment(columnTextAlignment)
      .fixedSize(horizontal: false, vertical: true)
      .shadow(color: .black.opacity(titleShadowOpacity), radius: 12, x: 0, y: 2)
  }

  /// A shadow lifts the title off a picture; over the poster hero's wash it only smudged
  /// (Sasha, 2026-11-08).
  private var titleShadowOpacity: Double {
#if os(tvOS)
    0.5
#else
    showsPicture ? 0.5 : 0
#endif
  }

  /// Under the logo: localized vs original from the **served** worker stamp (`ru` /
  /// `en`), not only the `?lang=` query. Under lettered type: original when it differs.
  @ViewBuilder
  private var titleSupplementaryBlock: some View {
    if captionCarriesCountry, let caption = phoneCaption {
      // One text, so the other name arriving morphs into it rather than
      // fading in over the country; a long name gives way in its middle and the
      // country at the end stays.
      // The meta line's look, «1ч 48 мин» (Sasha, 2026-12-06).
      // One line where the badge closes it: a long name gives way, never the badge.
      Text(verbatim: caption)
        .lineLimit(statusClosesCaption ? 1 : tabletHeroLineLimit ?? 1)
        .truncationMode(.middle)
        .contentTransition(.interpolate)
        .font(heroCaptionFont)
        .modifier(captionInk)
    } else if let line = supplementaryUnderTitle {
      Text(line)
        .lineLimit(tabletHeroLineLimit)
        .font(heroCaptionFont)
        .multilineTextAlignment(columnTextAlignment)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(captionInk)
    }
  }

  /// The caption's colour and shadow: the meta line's light ink, or dark ink where the
  /// picture under it is light — «TRON: Ares · США» on a bright fog was unreadable (Sasha,
  /// 2026-12-06: «шрифтец делать черным», «у нас же цвета есть»). How light comes from
  /// the worker's four quadrant colours for the picture (`ArtworkColors`), the quarter the
  /// caption is in; no colours, no change.
  private var captionInk: HeroCaptionInk {
    // On the phone the light ink is the facts line's own vibrant one under it (Sasha,
    // 2026-12-16: «у строки с страной и названием сделай цвета как у строки ниже»).
    HeroCaptionInk(onLightArt: captionOnLightArt,
                   lightInk: heroMetaForeground,
                   shadowOpacity: titleShadowOpacity,
                   // The iPhone's vibrant ink wherever the hero takes its text styles
                   // (`usesPhoneText`): a phone on its side, the iPad on trial.
                   vibrant: (centersColumn || usesPhoneText) && isChromeOverArt) { place in
      captionPlace = place
      measureCaptionArt()
    }
  }

  /// How light the hero picture is in the caption's box: the band shows the decoded
  /// picture filling it, top-aligned and centred across, so the box maps straight onto it.
  private func measureCaptionArt() {
    guard let bitmap = heroArtBitmap, captionPlace.canvas.width > 1, captionPlace.canvas.height > 1,
          !captionPlace.frame.isEmpty else {
      if captionArtLuminance != nil { captionArtLuminance = nil }
      return
    }
    let imageSize = CGSize(width: bitmap.width, height: bitmap.height)
    let scale = max(captionPlace.canvas.width / imageSize.width, captionPlace.canvas.height / imageSize.height)
    let drawn = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    let originX = (captionPlace.canvas.width - drawn.width) / 2
    let box = captionPlace.frame
    let unit = CGRect(x: (box.minX - originX) / drawn.width, y: box.minY / drawn.height,
                      width: box.width / drawn.width, height: box.height / drawn.height)
    let measured = ArtworkLuminance.mean(of: bitmap, in: unit)
    if captionArtLuminance != measured { captionArtLuminance = measured }
  }

  private var captionOnLightArt: Bool {
#if os(tvOS)
    false
#else
    guard isChromeOverArt, !usesAdaptivePosterHero, stage == nil else { return false }
    // The trailer, not the still, is under it while it plays: a light still left
    // «En nasjon i sjakk · Норвегия» black over the trailer's dark frames (Sasha,
    // 2026-12-09: «при воспроизведении ролика черные эти приколы белыми делать»).
    if trailer.player != nil, trailer.isReady { return false }
    // The picture itself under the caption, when the band has it…
    if showsPicture, let measured = captionArtLuminance {
      return measured > Self.lightArtLuminance
    }
    // …else the worker's colours for the quarter it is in.
    guard let raw = externalMetadata.pictureColors(kinds: showsPicture ? ["backdrop", "cover"] : ["poster"],
                                                   languages: ["und", "ru", "en"]),
          let colors = ArtworkColors(rawValue: raw) else { return false }
    let row = captionPlace.frame.midY > captionPlace.canvas.height / 2
      ? [colors.bottomLeading, colors.bottomTrailing]
      : [colors.topLeading, colors.topTrailing]
    let under = centersColumn ? ArtworkColors.RGB.average(row) : (row.first ?? colors.topLeading)
    return under.luminance > Self.lightArtLuminance
#endif
  }

  /// Above this the picture is light enough for dark ink (WCAG: white and black text
  /// contrast equally on a background of luminance ~0.18 linear ≈ 0.46 sRGB; the
  /// meta line is translucent, so it gives way a little later).
  static let lightArtLuminance: Double = 0.55

  /// Cached logo paints before ``TitleLogoSlot`` calls ``onMarkChange`` — treat as `.logo`.
  private var resolvedTitleLogoMark: TitleLogoMark {
    TitleLogoCaption.resolvedMark(titleLogoMark, logoURL: titleLogoURL)
  }

  /// Gap above the subtitle: looser under a wordmark than under lettered type.
  private var titleSupplementaryTopInset: CGFloat {
    guard keepsLineRoom || (captionCarriesCountry ? phoneCaption : supplementaryUnderTitle) != nil else { return 0 }
    switch resolvedTitleLogoMark {
    // While the logo loads the slot is laid out as for one (`TitleLogoCaption.line`).
    case .logo, .empty: return Self.contentSpacing * 1.5
    case .text: return Self.contentSpacing
    }
  }

  /// The room of `lines` lines of `font`, drawn as nothing.
  private func phoneLineSlot(lines: Int, font: Font) -> some View {
    Text(verbatim: Array(repeating: " ", count: max(lines, 1)).joined(separator: "\n"))
      .font(font)
      // Never squeezed to fewer lines: the words over it do not shrink, and the synopsis
      // ran over the playback line beside a corner poster (iPad mini, 2026-12-25).
      .fixedSize(horizontal: false, vertical: true)
      .hidden()
      .accessibilityHidden(true)
  }

  /// The iPad's wide hero keeps room for every line from its first frame, as the phone's
  /// does under Play (`phoneContent`): a line that comes with the details fades in where it
  /// stands and moves nothing.
  private var keepsLineRoom: Bool {
#if os(iOS)
    UIDevice.current.userInterfaceIdiom == .pad && !centersColumn
#else
    false
#endif
  }

  /// Portrait: the badge closes the caption's line. Most titles have none, and a row kept
  /// for it above the facts read as a hole. In landscape it tops a block that stands on
  /// Play and moves nothing.
  private var statusClosesCaption: Bool {
#if os(iOS)
    keepsLineRoom && padPortraitHero && !FeatureFlags.heroStatusInFactsLine
#else
    false
#endif
  }

  /// The logo's whole box, as the slot is while the logo loads: a logo lower than the box
  /// stands on its bottom, and the caption under it stays put as the logo arrives.
  /// The gap under it is part of the sum: under lettered type it is smaller.
  private var titleSlotHeight: CGFloat? {
#if os(iOS)
    guard keepsLineRoom else { return nil }
    return logoMaxHeight + Self.contentSpacing * 1.5 - titleSupplementaryTopInset
#else
    nil
#endif
  }

  /// The country beside the other name under the logo, as on the phone — the Mac and the
  /// iPad too (Sasha, 2026-12-01), and the Apple TV since the Mac's hero became the
  /// reference (Sasha, 2026-12-04: «мак версия актуальнее»).
  private var captionCarriesCountry: Bool { true }

  /// The age rating closes the playback line, as on the phone — the Mac and the iPad too
  /// (Sasha, 2026-12-01: «16+ и R в нижнюю строчку»), and the Apple TV (2026-12-04).
  /// Not on a page kino.pub does not have (TMDB, signed out): its playback line has no
  /// sound or picture to name, so «16+» stood there alone under the synopsis. It follows
  /// the genres in the facts line instead (Sasha, 2026-12-17). The phone keeps it below:
  /// its facts line has no age.
  private var playbackLineCarriesAge: Bool { !isExternalTitle || centersColumn }

  /// The first production country.
  private var phoneCountry: String? {
    mediaItem.countryNames.first.flatMap { $0.isEmpty ? nil : CountryName.localized($0) }
      ?? externalMetadata.productionCountries.first.map { CountryName.name(forCode: $0) }
  }

  /// The phone's caption: the other name, then where it was made — the name alone does
  /// not always say in what language it is (Sasha, 2026-11-16): «Dexter: Resurrection · США».
  private var phoneCaption: String? {
    TitleLogoCaption.withCountry(supplementaryUnderTitle, country: phoneCountry)
  }

  private var supplementaryUnderTitle: String? {
    TitleLogoCaption.line(mark: resolvedTitleLogoMark,
                          deliveredLanguage: deliveredLogoLanguage,
                          logoURL: titleLogoURL,
                          localized: mediaItem.localizedTitle,
                          original: mediaItem.originalTitle,
                          partner: titlePartnerLine,
                          assumesLogoWhileEmpty: true)
  }

  /// The other name, under the synopsis popup's title — whatever the hero's own subtitle
  /// line would say when the title is lettered, whether or not a logo replaced it.
  private var popupOriginalTitle: String? {
    let localized = mediaItem.displayTitle
    if let partner = titlePartnerLine, partner != localized { return partner }
    return mediaItem.originalTitle != localized ? mediaItem.originalTitle : nil
  }

  /// Heads the written column: the scores, when and how long, then the capability
  /// chips. IMDb, Kinopoisk, TMDB — the ratings block's sources except kino.pub,
  /// whose thumbs are not a rating. Kinopoisk with voters and no number is "?".
  private var lineScores: MediaScores {
    let preference = scoresPreference
    // A source with voters and no number (Kinopoisk's «?») is not on the line.
    return allLineScores.keeping(preference.isShown).keepingNumbered()
  }

  /// Settings › Details › Info › Scores: which, and in what order.
  private var scoresPreference: TitleScoresPreference {
    TitleScoresPreference(showsAll: scoresShowAll, hidden: scoresHidden,
                          ordersManually: scoresOrderManually, order: scoresOrder)
  }

  private var allLineScores: MediaScores {
    let _ = PerfCounters.bump("scores.line")
    return isEpisodeHero ? episodeScores : seriesScores
  }

  /// The title's own scores, an episode's hero or not.
  private var seriesScores: MediaScores {
    MediaScores(mediaItem)
      .preferringIMDb(externalMetadata.relayedIMDbRating, votes: externalMetadata.relayedIMDbVotes)
      .preferringKinopoisk(externalMetadata.relayedKinopoiskRating, votes: externalMetadata.relayedKinopoiskVotes)
      .adding(tmdb: externalMetadata.tmdbRating,
              tmdbVotes: externalMetadata.tmdbVotes)
      .adding(extras: RatingSources.lineExtras(externalMetadata))
  }

  // MARK: - Facts, scores, playback, people

  /// The status capsule, then the facts in blocks that wrap whole — never a genre list
  /// broken across two lines.
  private var factsLine: some View {
    Group {
      if centersColumn {
        phoneFactsLine
      } else {
        regularFactsLine
      }
    }
    .heroTextArrival(value: FactsArrivalKey(blocks: factBlocks, status: factsLineStatus, ageRating: ageRating))
    .modifier(HeroOpensInfo(action: openInfoFromHero))
  }

  @ViewBuilder
  private var regularFactsLine: some View {
    let status = factsLineStatus
    // An episode's hero says nothing of the series — not its kind and years, its status,
    // its genres or where it was made: only the age rating stays (Sasha, 2026-12-01).
    let facts: (blocks: [String], genres: String?) = isEpisodeHero
      ? (blocks: [], genres: nil)
      : TitleInfoStripFacts.textBlocksMarkingGenres(
          mediaItem: mediaItem,
          metadata: externalMetadata,
          showsPlace: !captionCarriesCountry,
          dropsSeriesKind: centersColumn,
          years: upcomingReleaseText,
          volume: connectedOpening?.volume
        )
    let blocks = facts.blocks
    // On a phone the age rating closes the playback line instead (Sasha, 2026-11-16).
    // Elsewhere the upper strip is this facts line — honor Settings › Details › Age rating.
    // Convert + show-foreign can yield both «16+» and «R» (Sasha, 2026-11-25).
    let ratings = playbackLineCarriesAge
      ? []
      : MediaItemDisplayPreferences.ageRatingsForInfoStrip(ageRating)
    let pictograms = centersColumn ? [] : advisoryPictograms
    if status != nil || !blocks.isEmpty || !ratings.isEmpty || !pictograms.isEmpty {
      AboutFlowLayout(spacing: Self.metaSpacing, lineSpacing: Self.contentSpacing / 2,
                      centersRows: centersColumn, cutsForFollowers: keepsLineRoom) {
        if let status {
          TitleStatusBadge(status.text(mediaItem.episodeNoun))
        }
        ForEach(blocks, id: \.self) { block in
          // Many genres stay on the row and end in «…» instead of moving down as a
          // second line (Sasha, 2026-12-09; series often name five or six).
          Text(verbatim: block)
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutValue(key: AboutFlowTruncates.self, value: block == facts.genres)
            .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        }
        if !ratings.isEmpty {
          TitleInfoStripAgeBadges(ratings: ratings)
            .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        }
        if !pictograms.isEmpty {
          AdvisoryPictogramsView(pictograms: pictograms)
        }
      }
      .font(heroMetadataFont)
      .foregroundStyle(heroMetaForeground)
    }
  }

  /// Nordic-style content pictograms after the age badge (Diagnostics flag, off by default: they live on the age card below — Sasha, 2026-12-01).
  private var advisoryPictograms: [AdvisoryPictogram] {
    FeatureFlags.advisoryPictograms ? AdvisoryPictogram.from(externalMetadata) : []
  }

  /// The chrome is the forced-dark kind, over a picture or the blurred poster — where
  /// the meta lines go vibrant (`HeroVibrantLabel`).
  private var isChromeOverArt: Bool {
#if os(tvOS)
    heroChromeColorScheme == .dark
#else
    hasArtBackdrop
#endif
  }

  private var titleStatus: TitleStatus? {
    TitleStatus.resolve(mediaItem, externalMetadata, awaitedEpisodeAirDate: awaitedEpisodeAirDate)
  }

  /// The status capsule over the facts — the series', so none over an episode's hero.
  private var heroStatus: TitleStatus? {
    isEpisodeHero ? nil : titleStatus
  }

  /// The capsule in the facts line. Over an episode that line is free of the series' facts
  /// and stands right on «2 сезон, 10 серия: …», so it marks the season's last episode
  /// (Sasha, 2027-01-01).
  private var factsLineStatus: TitleStatus? {
    if isEpisodeHero { return finaleTakesFactsRoom ? nil : episodeStatus }
    return FeatureFlags.heroStatusInFactsLine ? titleStatus : nil
  }

  private var episodeStatus: TitleStatus? {
    isEpisodeHero && primaryEpisodeSchedule?.isSeasonFinale == true ? .seasonFinale : nil
  }

  /// The iPad keeps the facts line's room, empty over an episode: the badge, a little higher
  /// than that line, stands on its bottom edge and moves nothing when it comes. Not where the
  /// age rating is in the line.
  private var finaleTakesFactsRoom: Bool { keepsLineRoom && playbackLineCarriesAge }

  private var finaleOverFactsRoom: some View {
    Group {
      if finaleTakesFactsRoom, let status = episodeStatus {
        TitleStatusBadge(status.text(mediaItem.episodeNoun))
      }
    }
    .heroTextCrossfade(value: episodeStatus?.text(mediaItem.episodeNoun), alignment: .leading)
  }

  /// The hero speaks of one episode — the one Play opens — the way the Apple TV app's
  /// does: its scores, not the series'; no series facts, status or views around it
  /// (Sasha, 2026-12-01). The wide hero only: the phone's lines keep the series'.
  private var isEpisodeHero: Bool {
    !centersColumn && synopsis.lead != nil
  }

  /// That episode's own scores: TMDB's audience for it.
  private var episodeScores: MediaScores {
    let schedule = primaryEpisodeSchedule
    func score(_ value: Double?) -> Double? { value.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil } }
    let tmdb = score(schedule?.voteAverage)
    let imdb = score(schedule?.imdbRating)
    // IMDb's, TMDB's, MyShows' and soap4.me's, as the episode's Info (Sasha, 2026-12-02).
    // soap4.me's live answer wins; the title card's stored score until it comes.
    var extras = episodeExtras
    if !extras.contains(where: { $0.source == .soap4me }), let soap = score(schedule?.soapRating) {
      extras.append(.init(source: .soap4me, score: soap, votes: schedule?.soapVotes))
    }
    if let tvmaze = score(schedule?.tvmazeRating) {
      extras.append(.init(source: .tvmaze, score: tvmaze))
    }
    return MediaScores(imdb: imdb, imdbVotes: imdb == nil ? nil : schedule?.imdbVotes,
                       tmdb: tmdb, tmdbVotes: tmdb == nil ? nil : schedule?.voteCount,
                       extras: extras)
  }

  /// kino.pub's views count the series' plays: not beside an episode's scores.
  private var heroViews: Int {
    isEpisodeHero ? 0 : mediaItem.views
  }

  /// «Аниме-сериал 2025–26 окончен», «3 сезона», «Триллер, драма, спорт», «США», «18+».
  /// A film: «Мультфильм 2026», «2ч 53м», genres, country. Shared with the synopsis modal.
  private var factBlocks: [String] { factBlocks() }

  /// `genreLimit` nil → every useful genre when they fit (Sasha, 2026-11-25). `place` false
  /// leaves the country out (the phone writes it beside the original title).
  private func factBlocks(genreLimit: Int? = nil, place showsPlace: Bool = true) -> [String] {
    TitleInfoStripFacts.textBlocks(
      mediaItem: mediaItem,
      metadata: externalMetadata,
      genreLimit: genreLimit,
      showsPlace: showsPlace,
      dropsSeriesKind: centersColumn,
      years: upcomingReleaseText,
      volume: connectedOpening?.volume
    )
  }

  /// The phone's facts: one line under the original title, never two — a second line
  /// pushed the logo up (Sasha, 2026-11-16). Genres give way one by one; the country
  /// is beside the original title (`phoneCaption`).
  /// Between the facts' blocks: the stack's spacing, as spaces. Outside the iOS-only
  /// block: the facts line is built on every platform.
  static let phoneFactsSeparator = "   "

  @ViewBuilder
  private var phoneFactsLine: some View {
    let status = FeatureFlags.heroStatusInFactsLine ? titleStatus : nil
    // Every genre count at once, fullest first: one card and one merge for all of them.
    let variants = TitleInfoStripFacts.textBlockVariants(
      mediaItem: mediaItem,
      metadata: externalMetadata,
      showsPlace: false,
      dropsSeriesKind: centersColumn,
      years: upcomingReleaseText,
      volume: connectedOpening?.volume
    )
    ViewThatFits(in: .horizontal) {
      // Keyed by genre count, as before: the same count keeps its identity when genres arrive.
      ForEach(Array(zip(variants.indices.reversed(), variants)), id: \.0) { _, blocks in
        HStack(spacing: Self.metaSpacing) {
          if let status {
            TitleStatusBadge(status.text(mediaItem.episodeNoun))
          }
          // One text, so the details' fuller line morphs out of the listing's.
          Text(verbatim: blocks.joined(separator: Self.phoneFactsSeparator))
            .contentTransition(.interpolate)
        }
        .lineLimit(1)
        .fixedSize()
      }
    }
    .font(heroCaptionFont)
    .foregroundStyle(heroMetaForeground)
    .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
  }

  /// How long what Play offers runs — the episode it opens; for a film the version in focus, else the last one that was,
  /// else the first not yet watched (Sasha, 2026-10-25); the film's own runtime otherwise.
  private var runtimeText: String? {
    TitlePlaybackFacts.runtime(mediaItem: mediaItem, version: runtimeVersion, length: Self.runtimeLength)
  }

  /// The scores and kino.pub's views on one line. When the whole of it does not fit, it
  /// gives way in steps instead of squeezing (Sasha, 2026-11-09): the vote counts go
  /// first, then the views, then the sources with under a tenth of the votes and the
  /// Popcornmeter, then the smallest of what is left. Tomatometer and Metascore stay
  /// at the end throughout.
  ///
  /// Proposed width is the band between page margins so `ViewThatFits` sees the real
  /// column after a fold — not a stale full-window width under a vertical tab bar.
  private var scoresLine: some View {
    scoresLineBody
      // A score or a count that updates rolls to its new number (numericText).
      .heroTextArrival(value: lineScores)
      .heroTextArrival(value: waitingMarks)
      // Swapped whole only when the set of sources changes; a count or a score that
      // updates changes in place — keyed on the scores, the whole line blinked when
      // Kinopoisk's count moved by a thousand (Sasha, 2026-12-01).
      .heroTextCrossfade(value: scoresLineCrossfadeKey,
                         alignment: centersColumn ? .center : .leading)
  }

  /// What swaps the scores line whole. On the phone only the scores it can draw: a source
  /// with voters and no number, or one that came in with nothing to show, faded the line
  /// out and back with the same marks in it (Sasha, 2026-12-05: «моргают даже если ничего
  /// не меняется»).
  private var scoresLineCrossfadeKey: [MediaScoreLogo.Source] {
    if showsWaiting { return waitingMarks.map(\.logo) }
    if centersColumn {
      return lineScores.phoneLine().map(\.source)
    }
    return lineScores.allItems.map(\.source) + lineScores.extras.map(\.source)
  }

  /// The phone line's other audiences (TMDB, MyShows, AniList…) in the order they give way
  /// when the line is full: the fewest voters first, one at a time. Dropped all at once, a
  /// late fifth score left IMDb alone on a line that had held four (Sasha, 2026-12-05).
  private static func phoneOthersByWeight(_ scores: MediaScores) -> [MediaScoreLogo.Source] {
    let core = Set(scores.phoneLine(includesOthers: false).map(\.source))
    return scores.phoneLine()
      .filter { !core.contains($0.source) }
      .enumerated()
      .sorted { lhs, rhs in
        let l = lhs.element.votes ?? 0, r = rhs.element.votes ?? 0
        return l != r ? l > r : lhs.offset < rhs.offset
      }
      .map(\.element.source)
  }

  @ViewBuilder
  private var scoresLineBody: some View {
    let maxWidth = scoresLineMaxWidth
    // Worked out once for all the line's variants: each asked for it three times over, and
    // on an iPhone the line took 130 of the 400 ms a title page opened in (iphone_run.trace,
    // 2027-01-01). One opening read the scores up to 700 times; now under 50.
    let lineScores = lineScores
    // Views alone are no line of their own: they close the playback line (Sasha, 2026-11-16).
    if showsWaiting {
      waitingLine(lineCount: 1)
        .font(centersColumn ? Self.phoneMetaFont : scoresFont)
        .frame(maxWidth: maxWidth, alignment: centersColumn ? .center : .leading)
    } else if centersColumn, lineScores.hasDisplayableScore || mediaItem.views > 0 {
      // The phone: IMDb first, scales after numbers that could mislead, no vote counts,
      // the views last; the tail gives way when the line is full (Sasha, 2026-11-16).
      // One flat list with its own ids: a ForEach nested in ForEach under ViewThatFits
      // repeated an id (0 for both passes) and SwiftUI stopped the app (2026-12-06).
      let others = Self.phoneOthersByWeight(lineScores)
      let showsViews = mediaItem.views > 0
      let sourceOrder = scoresPreference.sourceOrder
      ViewThatFits(in: .horizontal) {
        ForEach(Self.phoneScoresVariants(others: others, hasViews: showsViews,
                                         scorePlates: scorePlates)) { variant in
          phoneScoresRow(lineScores, variant: variant, allOthers: others, sourceOrder: sourceOrder)
        }
      }
      .font(Self.phoneMetaFont)
      .foregroundStyle(heroMetaForeground)
      .frame(maxWidth: maxWidth, alignment: .center)
      .modifier(HeroOpensRatings(action: onOpenRatingsPage))
    } else if lineScores.hasDisplayableScore {
      ViewThatFits(in: .horizontal) {
        scoresRow(lineScores, votes: true, views: true)
        scoresRow(lineScores, votes: false, views: true)
        scoresRow(lineScores, votes: false, views: false)
        ForEach([0, 4, 3, 2, 1], id: \.self) { limit in
          scoresRow(lineScores, votes: false, views: false, compactLimit: limit)
        }
      }
      .font(scoresFont)
      .foregroundStyle(heroMetaForeground)
      .frame(maxWidth: maxWidth, alignment: centersColumn ? .center : .leading)
    }
  }

  /// Content column width for scores / meta — page margins when known, else the band.
  private var scoresLineMaxWidth: CGFloat {
#if !os(tvOS)
    if let width = pageMargins?.contentWidth, width > 0 { return width }
    let between = bandWidthBetweenMargins
    if between > 0 { return between }
#endif
    return .infinity
  }

  /// One way the phone's scores line can be drawn, in the order `ViewThatFits` tries them.
  struct PhoneScoresVariant: Identifiable {
    let id: Int
    var limit: Int?
    var views: Bool
    var others: Set<MediaScoreLogo.Source>?
    var votes = false
    var totalVotes = false
  }

  /// IMDb's and Kinopoisk's own counts, as on the Home banner; then one total. The niche
  /// audiences (Douban, MyShows, Trakt…) give way before the critics and before the
  /// counts — one at a time, the fewest voters first; then the views; then the tail.
  ///
  /// `hasViews`: a title without a count of views has no variants that differ by it alone,
  /// each of which would be built and measured to draw the line just tried.
  static func phoneScoresVariants(others: [MediaScoreLogo.Source], hasViews: Bool,
                                  scorePlates: Bool) -> [PhoneScoresVariant] {
    var variants: [PhoneScoresVariant] = []
    func add(limit: Int? = nil, views: Bool, others kept: Set<MediaScoreLogo.Source>? = nil,
             votes: Bool = false, totalVotes: Bool = false) {
      let views = views && hasViews
      // Every audience kept is the line with none dropped.
      let others = kept?.count == others.count ? nil : kept
      if let last = variants.last, last.limit == limit, last.views == views, last.others == others,
         last.votes == votes, last.totalVotes == totalVotes { return }
      variants.append(.init(id: variants.count, limit: limit, views: views, others: others,
                            votes: votes, totalVotes: totalVotes))
    }
    for total in [false, true] {
      add(views: true, votes: true, totalVotes: total)
      add(views: false, votes: true, totalVotes: total)
      for kept in stride(from: others.count - 1, through: 0, by: -1) {
        add(views: true, others: Set(others.prefix(kept)), votes: true, totalVotes: total)
      }
      add(views: false, others: [], votes: true, totalVotes: total)
    }
    add(views: false, others: [])
    // Capsules are wider: one score at a time, not from all of them straight to three.
    for limit in scorePlates ? [5, 4, 3, 2, 1] : [3, 2, 1] {
      add(limit: limit, views: false, others: [])
    }
    return variants
  }

  /// `others`: which of the other audiences stay (nil: all of them).
  private func phoneScoresRow(_ lineScores: MediaScores, variant: PhoneScoresVariant,
                              allOthers: [MediaScoreLogo.Source],
                              sourceOrder: [MediaScoreLogo.Source]?) -> some View {
    let views = mediaItem.views
    // No scores at all: the views are the line.
    let viewsShown = variant.views || !lineScores.hasDisplayableScore
    var scores = lineScores
    if let others = variant.others {
      let dropped = Set(allOthers).subtracting(others)
      if !dropped.isEmpty { scores = scores.keeping { !dropped.contains($0) } }
    }
    return HStack(spacing: Self.metaSpacing) {
      MediaScoresView(scores, limit: variant.limit, showsVotes: variant.votes, phoneLine: true,
                      phoneLineOthers: true, phoneLineTotalVotes: variant.totalVotes,
                      sourceOrder: sourceOrder)
      if viewsShown, views > 0 {
        HStack(spacing: Self.glyphSpacing) {
          Image(systemName: Self.viewsSymbol)
          Text(verbatim: formattedViewCount(views))
        }
        .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(Text("MediaItem_Views")) \(views.formatted())"))
      }
    }
    .fixedSize()
  }

  private func scoresRow(_ lineScores: MediaScores, votes: Bool, views showsViews: Bool, compactLimit: Int? = nil,
                         wraps: Bool = false) -> some View {
    let views = heroViews
    return HStack(alignment: wraps ? .top : .center, spacing: Self.metaSpacing) {
      if lineScores.hasDisplayableScore {
        if FeatureFlags.combinedRatingEnabled, let rating = lineScores.aggregate {
          RatingBadgeView(rating: rating)
          MediaScoresView(lineScores, showsVotes: votes, deduplicateAgainstAggregate: true, detailLine: true,
                          compactLimit: compactLimit, sourceOrder: scoresPreference.sourceOrder,
                          wraps: wraps)
        } else {
          // No aggregate: each score keeps its own logo rather than becoming one number.
          MediaScoresView(lineScores, showsVotes: votes, detailLine: true, compactLimit: compactLimit,
                          sourceOrder: scoresPreference.sourceOrder, wraps: wraps)
        }
      }
      // kino.pub's own count, last (Sasha, 2026-11-09): the eyes of the ratings
      // section's views tile.
      if showsViews, views > 0 {
        HStack(spacing: Self.glyphSpacing) {
          Image(systemName: Self.viewsSymbol)
          Text(verbatim: formattedViewCount(views))
        }
        .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(Text("MediaItem_Views")) \(views.formatted())"))
      }
    }
    .fixedSize(horizontal: !wraps, vertical: true)
  }

  /// What the synopsis says. A series the viewer is into but has not finished speaks of
  /// the episode Play opens, the way the Apple TV app does: «3 серия: Название.» in bold,
  /// then that episode's overview — the series' own plot when TMDB has none (Sasha,
  /// 2026-11-08).
  /// The synopsis' words, as `heroTextArrival` compares them.
  private var synopsisText: [String?] {
    let synopsis = synopsis
    return [synopsis.lead, synopsis.plot]
  }

  private var synopsis: (lead: String?, plot: String) {
    let plot = mediaItem.plot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? externalMetadata.overview ?? externalMetadata.overviewEnglish ?? ""
      : mediaItem.plot
    guard isSeries, isSeriesUnderWay, let (_, episode) = mediaItem.primaryEpisode else {
      return (nil, plot)
    }
    // Settings › Spoilers: an episode not started yet is named by its number only, and the
    // series' own plot stands in for its overview.
    let name = EpisodeSpoilers.hidesTitle(of: episode) ? nil
      : EpisodeTitle.preferred(kinopub: episode.displayName, metadata: primaryEpisodeSchedule?.name,
                               number: episode.number)
    // Multi-season: «1 сезон, 8 серия: Title» — Sasha circled the missing season (2026-11-14).
    let seasonCount = mediaItem.seasons?.count ?? 0
    let seasonNumber = mediaItem.primaryEpisode.map {
      $0.season.titleSeasonNumber ?? $0.season.number
    }
    var lead: String = {
      if seasonCount > 1, let seasonNumber {
        if let name {
          return String(format: "MediaItem_EpisodeLeadWithSeason".localized(mediaItem.episodeNoun),
                        seasonNumber, episode.number, name)
        }
        return String(format: "MediaItem_EpisodeLeadSeasonNumber".localized(mediaItem.episodeNoun),
                      seasonNumber, episode.number)
      }
      if let name {
        return String(format: "MediaItem_EpisodeLead".localized(mediaItem.episodeNoun), episode.number, name)
      }
      return String(format: "MediaItem_EpisodeLeadNumber".localized(mediaItem.episodeNoun), episode.number)
    }()
    if let last = lead.last, !".!?…".contains(last) { lead += "." }
    let overview = EpisodeSpoilers.hidesDescription(of: episode) ? nil
      : primaryEpisodeSchedule?.overview?.trimmingCharacters(in: .whitespacesAndNewlines)
    return (lead, overview.flatMap { $0.isEmpty ? nil : $0 } ?? plot)
  }

  /// The synopsis is the episode's: pressing it opens that episode's Info with the
  /// «Сериал | Сезон | Серия» tabs, on «Серия» (Sasha, 2026-11-29).
  private var episodeInfoAction: (() -> Void)? {
    guard let onEpisodeInfo, synopsis.lead != nil,
          let episodeID = mediaItem.primaryEpisode?.episode.id else { return nil }
    return { onEpisodeInfo(episodeID) }
  }

  /// The logo's and the facts' tap: the synopsis' Info, when there is a synopsis to
  /// open it (no paragraph, nothing to open — as «ЕЩЁ» is absent then).
  private func openInfoFromHero() {
    guard hasSynopsis else { return }
    infoOpenRequest += 1
  }

  private var hasSynopsis: Bool {
    let synopsis = self.synopsis
    return !synopsis.plot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || synopsis.lead != nil
  }

  /// Started — an episode watched or one in progress — and not finished.
  private var isSeriesUnderWay: Bool { mediaItem.isSeriesUnderWay }

  /// The playback line, one format on every screen (Sasha, 2026-11-23: the Mac's
  /// «26 мин HD Русский, дубляж» and the iPhone's «26 мин Рус, Қаз DUB HD» were two
  /// formats for one thing): «45 мин  〰 Рус LostFilm [DUB] [CC] [4K] [16+]», short the way
  /// Kinopoisk writes it (Sasha, 2026-11-16). The details are in the synopsis sheet.
  /// What does not fit gives way from the front of the tags: the voicing, then the
  /// runtime, then the studio. The age rating closes it on a phone
  /// only; elsewhere it is in the facts line. kino.pub's views close it where there is
  /// no score for them to follow (`scoresLine`) — on a phone they take the scores' slot.
  private var playbackLine: some View {
    let facts = playbackFacts
    return playbackLine(facts)
      .heroTextArrival(value: facts)
  }

  /// What the line and the Info sheet speak of when Play does not open Кинопаб: the connected
  /// source on a page without it, or the one «Продолжить» goes on in (Sasha, 2026-12-25: «4K то
  /// откуда взялось?» over Filmix's 720p). What that source has not said yet is left out.
  private var lineOpening: ConnectedOpening? {
    if let connectedOpening { return connectedOpening }
    guard let source = continuingSource else { return nil }
    return ConnectedOpening(playback: source.opening ?? source.facts
                              ?? TitlePlaybackFacts(sourceQuality: nil, captions: false))
  }

  private var playbackFacts: TitlePlaybackFacts {
    let ratings = playbackLineCarriesAge ? MediaItemDisplayPreferences.ageRatingsForInfoStrip(ageRating) : []
    if let lineOpening { return lineOpening.line(ratings: ratings, runtime: runtimeText) }
    return TitlePlaybackFacts(
      mediaItem: mediaItem, metadata: externalMetadata, runtime: runtimeText,
      ratings: ratings, opening: runtimeVersion)
  }

  @ViewBuilder
  private func playbackLine(_ facts: TitlePlaybackFacts) -> some View {
    let views = centersColumn || lineScores.hasDisplayableScore ? 0 : heroViews
    let pictograms = centersColumn ? advisoryPictograms : []
    if !facts.isEmpty || views > 0 {
      // What does not fit gives way: the voicing, then the studio,
      // then the runtime.
      let noVoicing = facts.trimmed(voicing: true)
      let noStudio = facts.trimmed(voicing: true, studio: true)
      let noRuntime = facts.trimmed(voicing: true, studio: true, runtime: true)
      HStack(spacing: Self.metaSpacing) {
        ViewThatFits(in: .horizontal) {
          phonePlaybackRow(facts, views: views, pictograms: pictograms)
          phonePlaybackRow(noVoicing, views: views, pictograms: pictograms)
          phonePlaybackRow(facts, views: views)
          phonePlaybackRow(noVoicing, views: views)
          phonePlaybackRow(noStudio, views: 0)
          phonePlaybackRow(noRuntime, views: 0)
        }
        .font(heroCaptionFont)
        .foregroundStyle(heroMetaForeground)
        .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        // The facts first; the scores take what is left.
        .layoutPriority(1)
        // An episode's own scores after the age marks, on the same line (Sasha,
        // 2026-12-01); the people column keeps the series'.
        if isEpisodeHero {
          episodeScoresRun
        } else if showsScoresInPlaybackLine {
          playbackScoresRun
        }
      }
    } else if isEpisodeHero {
      // Nothing to play from yet (no runtime, age or languages): the scores still show.
      episodeScoresRun
    } else if showsScoresInPlaybackLine {
      playbackScoresRun
    }
  }

  private func phonePlaybackRow(_ facts: TitlePlaybackFacts, views: Int,
                                pictograms: [AdvisoryPictogram] = []) -> some View {
    HStack(spacing: Self.metaSpacing) {
      TitlePlaybackItems(facts: facts)
      if !pictograms.isEmpty {
        AdvisoryPictogramsView(pictograms: pictograms)
      }
      if views > 0 {
        HStack(spacing: Self.glyphSpacing) {
          Image(systemName: Self.viewsSymbol)
          Text(verbatim: formattedViewCount(views))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(Text("MediaItem_Views")) \(views.formatted())"))
      }
    }
    .lineLimit(1)
    .fixedSize()
  }


  /// kino.pub's voicing word → its drawing in `Media.xcassets/badges`.
  static let voicingBadgeAssets: [String: String] = ["DUB": "dub"]


#if !os(tvOS)
  /// The room the longest row of buttons, Trailer aside, needs to stay on one line; grows with the type.
  @ScaledMetric(relativeTo: .body) private var actionsMinWidth = MediaActionMetrics.minimumRowWidth
  /// Narrower than this the people's column is not worth its place.
  private static let creditsColumnMinWidth: CGFloat = 180
#endif

  /// The column on the right, on every screen but a phone's — never moved under the
  /// synopsis: the synopsis and the column both narrow instead (Sasha, 2026-11-09).
  private var showsCreditsColumn: Bool {
#if os(iOS)
    // Use the full measure for the synopsis at accessibility sizes. The cast
    // and crew are still available in their own section below the hero.
    guard !pageTypeSize.isAccessibilitySize else { return false }
#endif
    // Kept from the first frame: people can come with a later answer, and a column
    // arriving then moved the synopsis and scores.
    guard !creditLines.isEmpty || reservesCreditsColumn else { return false }
#if os(tvOS)
    return true
#else
    // Keep both columns readable in narrow windows and beside a portrait poster.
    guard !phoneHeroGrows, landscapeVariant == .standard, let available = creditsRoom else { return false }
    // …and the buttons on one line beside the people (Sasha, 2026-12-25).
    return available >= max(MediaItemPlotView.maxWidth * 0.65, actionsMinWidth + Self.creditsColumnMinWidth)
#endif
  }

  /// A title whose hero names its people: the column stays whether they have arrived yet
  /// or not (its scores live there either way). TMDB-only titles first, every title since
  /// 2026-12-25: a card without a cast moved the synopsis and scores once the details came.
  private var reservesCreditsColumn: Bool {
    let profile = mediaItem.presentation
    return profile.showsHeroCastLine || (profile.showsHeroAuthorLine && !isSeries)
  }

#if !os(tvOS)
  /// The band between the page margins — keyed on this, not on the band: the band is as
  /// wide with the iPad's sidebar open as closed, the room beside it is not.
  private var bandWidthBetweenMargins: CGFloat {
    let margins = pageMargins.map { $0.leading + $0.trailing } ?? 2 * Self.horizontalInset
    return (heroBandSize.width - margins).rounded()
  }

  /// The band's width less the page margins, the gutter and the corner poster: what the
  /// written column and the people's column share.
  private var creditsRoom: CGFloat? {
    guard heroBandSize.width > 0 else { return nil }
    let margins = pageMargins.map { $0.leading + $0.trailing } ?? 2 * Self.horizontalInset
    var available = heroBandSize.width - margins - Self.columnGutter
    if posterColumnReachesWords { available -= posterColumnWidth }
    if let stagePoster { available -= stagePoster.size.width + WideHeroStage.posterGap }
    return available
  }

  /// Whether the corner poster's column stays clear down to the buttons. Only where the
  /// words reach up beside the poster: a phone on its side, accessibility type. Elsewhere
  /// the synopsis is cut to a few lines and stands under the poster, so the words lie the
  /// same with a picture, a poster or neither. The poster hero comes late, when the
  /// picture has failed, and its column pushed the people and scores left (Sasha, 2026-12-25).
  private var posterColumnReachesWords: Bool {
    guard showsCornerPoster, !phoneHeroGrows else { return false }
#if os(iOS)
    if pageTypeSize.isAccessibilitySize { return true }
#endif
    return isPhoneOnItsSide
  }
#endif

  /// A little under half the synopsis measure at most, as the Apple TV app's column is
  /// beside its text; a share of what is left beside the poster and the margins once
  /// the window is narrower than both at full width.
  private var creditsColumnWidth: CGFloat {
#if os(tvOS)
    // A fixed column, as the Mac's 360 pt (Sasha, 2026-12-17): the synopsis measure's
    // share left three names on two lines and the scores wrapping.
    return Self.tvCreditsColumnWidth
#else
    let widest = MediaItemPlotView.maxWidth * Self.creditsColumnRatio
    guard let available = creditsRoom, available > 0 else { return widest }
    // 360 pt wherever the window has the room — a third of it left them at 280; never
    // wider, or the people crowd the synopsis (Sasha, 2026-12-01).
    // The buttons beside it keep one line: the people give way first.
    return min(Self.creditsColumnMaxWidth, (available * Self.creditsColumnRoomShare).rounded(),
               max(0, (available - actionsMinWidth).rounded(.down)))
#endif
  }

  /// One line per role, each wrapping on its own: «В ролях Мэтт Дэймон, Том Холланд,
  /// Энн Хэтэуэй», then «Режиссёр Кристофер Нолан» on a new line (Sasha, 2026-11-08).
  /// tvOS wraps the same way — not one line ending in «…» (Sasha, 2026-12-21: every
  /// lead the backend named stays in full). Its ink stays the facts line's vibrant
  /// meta colour: `creditLine`'s attributed colours fight `HeroVibrantLabel`.
  private var creditsBlock: some View {
    VStack(alignment: .leading, spacing: Self.creditLineSpacing) {
      ForEach(creditLines, id: \.role) { line in
#if os(tvOS)
        Text(verbatim: line.role.localized + " " + line.names)
          .modifier(HeroCreditLineWrapping())
          .foregroundStyle(heroMetaForeground)
          .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
#else
        Text(creditLine(line))
          .modifier(HeroCreditLineWrapping())
#endif
      }
      Group {
        if showsWaiting {
          waitingLine(lineCount: 2)
            .font(scoresFont)
        } else {
          stackedScores(seriesScores.keeping(scoresPreference.isShown).keepingNumbered(), views: mediaItem.views)
        }
      }
      .padding(.top, Self.contentSpacing / 2)
    }
    .font(heroMetadataFont)
    .multilineTextAlignment(.leading)
  }

  /// The scores in the people's column, over the cast (Sasha, 2026-12-01). First what
  /// kino.pub's own card carries — IMDb and Kinopoisk with their counts, then the views —
  /// so the line is there from the first frame; under it a line always kept for the
  /// others, which arrive later, without counts, wrapping as they need.
  /// The scores in two lines (Sasha, 2026-12-01): first what kino.pub's own card carries —
  /// IMDb and Kinopoisk with their counts, then the views — there from the first frame;
  /// under it one line kept for the others, empty or not, without counts, as many as fit
  /// on it and never a second line: nothing jumps as they arrive.
  private var stackedScores: some View { stackedScores(lineScores, views: heroViews, badge: !isEpisodeHero) }

  /// `scores` and `views`: the people column keeps the series' own on an episode's hero,
  /// so switching to the episode moves nothing there (Sasha, 2026-12-01).
  /// Without the people column, the title's scores close the playback line, on that one
  /// line, as an episode's do (Sasha, 2026-12-02).
  private var showsScoresInPlaybackLine: Bool {
    !showsCreditsColumn && !centersColumn && !isEpisodeHero && (lineScores.hasDisplayableScore || showsWaiting)
      && landscapeVariant == .standard
  }

  @ViewBuilder
  private var playbackScoresRun: some View {
    if showsWaiting {
      waitingLine(lineCount: 1)
        .font(heroCaptionFont)
    } else {
      playbackRatingsRun
    }
  }

  private var playbackRatingsRun: some View {
    // The probe is offered the width the line has, not the shown run's: as the run's
    // background it got the run's own width, and once the counts went (a narrower
    // window) the counted copy never fitted again — they were gone for good (Sasha,
    // 2026-12-04: «если подергать размер окна то пропадают раз и навсегда»).
    ProbedRun {
      scoresLines(lineScores, views: heroViews, badge: true, othersCounted: othersShowCounts, probes: false,
                  lineCount: 1)
      scoresLines(lineScores, views: heroViews, badge: true, othersCounted: true, probes: true, lineCount: 1)
        .hidden()
        .accessibilityHidden(true)
        .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { othersShowCounts = $0 }
    }
      .font(heroCaptionFont)
      .foregroundStyle(heroMetaForeground)
      .heroTextArrival(value: lineScores)
  }

  /// One service's mark and how many wait there.
  private struct WaitingMark: Identifiable, Hashable {
    let logo: MediaScoreLogo.Source
    let count: Int
    let url: URL?
    var id: MediaScoreLogo.Source { logo }
    var name: String { TitleScoreFamily.family(of: logo)?.title ?? logo.rawValue }
  }

  /// Fewer people than this at a service say nothing and read as nobody caring.
  private static let waitingMinimum = 100

  /// The worker's names of the services → their marks.
  private static let waitingLogos: [String: MediaScoreLogo.Source] = [
    "imdb": .imdb, "kinopoisk": .kinopoisk, "trakt": .trakt, "myshows": .myShows, "simkl": .simkl,
    "must": .must, "wetrakr": .wetrakr, "douban": .douban, "mal": .myAnimeList, "shikimori": .shikimori
  ]

  /// The services the viewer lets on the scores' line (Settings › Scores), the largest first.
  private var waitingMarks: [WaitingMark] {
    guard isUnreleasedTitle, !isRatedBeforeRelease else { return [] }
    return waiting.compactMap { entry in
      guard entry.count >= Self.waitingMinimum, let logo = Self.waitingLogos[entry.source],
            scoresPreference.isShown(logo) else { return nil }
      return WaitingMark(logo: logo, count: entry.count, url: entry.url)
    }
  }

  private var showsWaiting: Bool { !waitingMarks.isEmpty }

  /// «Ждут  IMDb 48K  Trakt 11K  MyShows 4K»: in the scores' place while a title is not out
  /// (Sasha, 2027-01-01). Each service's own number, no total: one person keeps several
  /// lists. What does not fit goes from the smallest.
  private func waitingLine(lineCount: Int) -> some View {
    ScoresTwoLines(spacing: scorePlates ? MediaScorePlate.spacing : Self.metaSpacing,
                   lineSpacing: Self.scoresLineSpacing, centers: centersColumn, lineCount: lineCount) {
      // The line's height, as in `scoresLines`.
      Text(verbatim: " ")
        .modifier(MediaScorePlate())
        .hidden()
        .accessibilityHidden(true)
      Text("Hero.waiting")
        .fixedSize()
        .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        .accessibilityHidden(true)
      ForEach(waitingMarks) { mark in
        waitingMark(mark)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Text(verbatim: "\(mark.name), \("Hero.waiting".localized) \(mark.count.formatted())"))
          .heroScorePlace(value: mark)
          .layoutValue(key: ScoreDropPriority.self, value: -Double(mark.count))
      }
    }
    .padding(.vertical, Self.scoresClipSlop)
    .clipShape(ScoresClipShape())
    .padding(.vertical, -Self.scoresClipSlop)
    .foregroundStyle(heroMetaForeground)
  }

  @ViewBuilder
  private func waitingMark(_ mark: WaitingMark) -> some View {
    let content = MediaCountMark(source: mark.logo, count: mark.count)
#if os(tvOS)
    content
#else
    // The phone's line opens nothing, as its scores do not open their sites.
    if centersColumn {
      content
    } else {
      ScoreMarkLink(name: mark.name, url: mark.url) { content }
    }
#endif
  }

  private func stackedScores(_ scores: MediaScores, views: Int, badge: Bool = true) -> some View {
    scoresLines(scores, views: views, badge: badge, othersCounted: othersShowCounts, probes: false)
      // Whether the others fit with their counts: a hidden copy with counts, which
      // reports no height when one of them would be left out (Sasha, 2026-12-01: «если
      // влезают и их немного — сразу с каунтерами»).
      .background {
        scoresLines(scores, views: views, badge: badge, othersCounted: true, probes: true)
          .hidden()
          .accessibilityHidden(true)
          .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { othersShowCounts = $0 }
      }
      // What fits on neither line is laid out past the edge; the clip hides it. Padded so
      // a rolling digit is not cut; open around it, where a hovered mark names its service.
      .padding(.vertical, Self.scoresClipSlop)
      .clipShape(ScoresClipShape())
      .padding(.vertical, -Self.scoresClipSlop)
      .font(scoresFont)
      .foregroundStyle(heroMetaForeground)
      .heroTextArrival(value: scores)
  }

  /// An episode's own scores, closing its playback line: one with its count, several
  /// without (Sasha, 2026-12-01).
  @ViewBuilder
  private var episodeScoresRun: some View {
    let scores = episodeScores.keeping(scoresPreference.isShown)
    let items = scores.detailLine().filter(\.hasKnownScore)
    if !items.isEmpty {
      HStack(spacing: Self.metaSpacing) {
        ForEach(items) { item in
          MediaScoresView(scores.keeping { $0 == item.source }, showsVotes: items.count == 1, detailLine: true)
            .fixedSize()
            .help(Self.scoreTooltip(item, withVotes: items.count > 1))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.scoreAccessibilityLabel(item))
        }
      }
      .font(heroCaptionFont)
      .foregroundStyle(heroMetaForeground)
      .transition(.opacity)
      .heroTextArrival(value: scores)
    }
  }

  /// Each source's page, as its tile in «Рейтинги» opens it.
  private var scoreLinks: [MediaScoreLogo.Source: URL] {
#if os(tvOS)
    [:]
#else
    Dictionary(RatingSources.scores(for: mediaItem, metadata: externalMetadata)
                 .compactMap { score in score.url.map { (score.logo, $0) } },
               uniquingKeysWith: { first, _ in first })
#endif
  }

  /// A score in the lines: named on hover and opening its source, as in «Рейтинги»
  /// (Sasha, 2026-12-06). Plain on tvOS and in the hidden probes.
  @ViewBuilder
  private func scoreMark(_ item: MediaScoreItem, links: [MediaScoreLogo.Source: URL], linked: Bool,
                         @ViewBuilder mark: () -> some View) -> some View {
#if os(tvOS)
    mark()
#else
    if linked {
      ScoreMarkLink(name: RatingSources.serviceName(item.source,
                                                    fallback: item.source == .kinopub ? "KinoPub" : item.source.rawValue),
                    url: links[item.source]) { mark() }
    } else {
      mark()
    }
#endif
  }

  /// Кинопаб's views, named on hover by the scores' own capsule instead of the system
  /// tooltip (Sasha, 2027-01-02: «почему только она такая обычная»). They open no page.
  @ViewBuilder
  private func viewsMark(linked: Bool, @ViewBuilder mark: () -> some View) -> some View {
#if os(tvOS)
    mark()
#else
    if linked {
      ScoreMarkLink(name: "Scores.viewsTooltip".localized, url: nil) { mark() }
    } else {
      mark()
    }
#endif
  }

  private func scoresLines(_ scores: MediaScores, views: Int, badge: Bool, othersCounted: Bool, probes: Bool,
                           lineCount: Int = 2) -> some View {
    let order = scoresPreference.sourceOrder
    let first = scores.keeping { $0 == .imdb || $0 == .kinopoisk }
    let others = scores.keeping { $0 != .imdb && $0 != .kinopoisk }
    let firstItems = Self.ordered(first.detailLine().filter(\.hasKnownScore), by: order)
    let otherItems = Self.ordered(others.detailLine().filter(\.hasKnownScore), by: order)
    // One critics' score is kept, the first; a second gives way like an audience
    // (Sasha, 2026-12-01: «одну из критиков, а не обе сразу»).
    let keptCritic = otherItems.first { RatingSources.isCritic($0.source) }?.id
    // The hidden probes measure; only the shown copy links.
    let links = probes ? [:] : scoreLinks
    return ScoresTwoLines(spacing: scorePlates ? MediaScorePlate.spacing : Self.metaSpacing,
                          lineSpacing: Self.scoresLineSpacing,
                          centers: centersColumn, reportsOverflow: probes, lineCount: lineCount) {
      // The line's height, kept while nothing has come (`ScoresTwoLines` reads it first).
      Text(verbatim: " ")
        .modifier(MediaScorePlate())
        .hidden()
        .accessibilityHidden(true)
      ForEach(firstItems) { item in
        scoreMark(item, links: links, linked: !probes) {
          MediaScoresView(first.keeping { $0 == item.source }, showsVotes: true, detailLine: true)
            .fixedSize()
        }
          .help(Self.scoreTooltip(item, withVotes: false))
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Self.scoreAccessibilityLabel(item))
          .heroScorePlace(value: item)
      }
      if views > 0 {
        viewsMark(linked: !probes) {
          // The marks' own gap to their number (`MediaScoresView`): 6 read wider than the
          // scores beside it (Sasha, 2026-12-01).
          HStack(spacing: Self.scoreMarkSpacing) {
            Image(systemName: Self.viewsSymbol)
            Text(verbatim: formattedViewCount(views))
              .contentTransition(.numericText(value: Double(views)))
          }
          .fixedSize()
          .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(Text("MediaItem_Views")) \(views.formatted())"))
        .heroScorePlace(value: views)
      }
      // The others after them on the first line while they fit, then on the second, in
      // their order by count (Sasha, 2026-12-01). When they do not all fit, the smallest
      // go first and one critics' score stays: «критики/зрители».
      ForEach(otherItems) { item in
        scoreMark(item, links: links, linked: !probes) {
          MediaScoresView(others.keeping { $0 == item.source }, showsVotes: othersCounted, detailLine: true)
            .fixedSize()
        }
          .help(Self.scoreTooltip(item, withVotes: !othersCounted))
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Self.scoreAccessibilityLabel(item))
          .heroScorePlace(value: item)
          .layoutValue(key: ScoreDropPriority.self, value: Self.dropPriority(item, kept: item.id == keptCritic))
      }
      // Only once the others have come, after them — alone it hung in the air, and its
      // count kept changing as they came (Sasha, 2026-12-01); and only when some are
      // left out (`ScoresTwoLines`).
#if !os(tvOS)
      // Not on the Apple TV: a focus stop in the middle of the people's column.
      if badge, !otherItems.isEmpty, ratingsTotal > 0, let onShowRatings {
        // Always the second line's: on the first it jumped down when the others came.
        ratingsBadge(action: onShowRatings)
          .layoutValue(key: ScoreOnSecondLine.self, value: true)
      }
#endif
    }
  }

#if !os(tvOS)
  /// «323K» after the scores, the section header's count: a click scrolls down to
  /// «Оценки и рецензии» (Sasha, 2026-12-01).
  private func ratingsBadge(action: @escaping () -> Void) -> some View {
    HeroRatingsBadge(total: ratingsTotal, font: scoresFont, action: action)
      .heroScorePlace(value: ratingsTotal)
  }
#endif

  /// Higher goes first when the others do not all fit: everything before the one kept
  /// critics' score, the fewer votes the sooner.
  private static func dropPriority(_ item: MediaScoreItem, kept: Bool) -> Double {
    let votes = Double(item.votes ?? 0)
    return (kept ? 1e12 : 2e12) - votes
  }

  /// VoiceOver keeps the whole count, «323 456 оценок» (Sasha, 2026-12-01).
  private static func scoreAccessibilityLabel(_ item: MediaScoreItem) -> String {
    let name = TitleScoreFamily.family(of: item.source)?.title ?? item.source.rawValue
    let score = item.displayScore + (item.scale ?? "")
    guard let votes = item.votes, votes > 0 else { return "\(name) \(score)" }
    return "\(name) \(score), \(votes.formatted())\(item.source.countsInBands ? "+" : "") \(votesUnit(votes, compact: false))"
  }

  /// «63 оценки», «1 оценка», «262K оценок»: the word agrees with the number written, and
  /// a «K» / «M» reads as «тысяч» / «миллионов» (Sasha, 2026-12-01: «63 оценок»).
  private static func votesUnit(_ votes: Int, compact: Bool) -> String {
    TraktDistributionCard.unit(compact && votes >= 1000 ? 1000 : votes)
  }

  /// On hover: the service, and its count where the line does not show it (Sasha,
  /// 2026-12-01).
  static func scoreTooltip(_ item: MediaScoreItem, withVotes: Bool) -> String {
    let name = TitleScoreFamily.family(of: item.source)?.title ?? item.source.rawValue
    // The brackets' own form, «323K», not «323 тыс.» (Sasha, 2026-12-01).
    guard withVotes, let votes = item.votes, let count = item.votesCompact else { return name }
    return "\(name) · \(count) \(votesUnit(votes, compact: true))"
  }

  /// Between the two scores lines: more than the text's own leading — the marks are
  /// taller than the words; 12, then 10 read as two groups (Sasha, 2026-12-01).
  static let scoresLineSpacing: CGFloat = 6
  static let scoresClipSlop: CGFloat = 6
  /// `MediaScoresView.markSpacing` (package-private): a mark to its number.
#if os(tvOS)
  static let scoreMarkSpacing: CGFloat = 8
#else
  static let scoreMarkSpacing: CGFloat = 3
#endif

  /// `items` in the viewer's order when there is one, else as they come (by votes).
  private static func ordered(_ items: [MediaScoreItem], by order: [MediaScoreLogo.Source]?) -> [MediaScoreItem] {
    guard let order else { return items }
    let rank = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
    return items.enumerated()
      .sorted { (rank[$0.element.source] ?? .max, $0.offset) < (rank[$1.element.source] ?? .max, $1.offset) }
      .map(\.element)
  }

  /// One run of attributed text rather than two concatenated `Text`s: the styling
  /// overloads that return `Text` are either iOS 17 or deprecated, and the label has
  /// to flow into the names on the same line anyway.
  private func creditLine(_ line: (role: String, names: String)) -> AttributedString {
    // «В ролях» / «Режиссёр» in the meta line's colour, «1ч 48 мин» (Sasha, 2026-12-06).
    var label = AttributedString(line.role.localized + " ")
    label.foregroundColor = heroMetaForeground

    var names = AttributedString(line.names)
    names.foregroundColor = heroPrimaryForeground

    return label + names
  }

  /// A handful of leads, then whoever directed or created it, each on its own line.
  ///
  /// Nobody stars in a stand-up set, a concert or a documentary, and their director is
  /// not who one picks them by: those name nobody here — their people are a Credits card
  /// in the information table. `MediaPresentationProfile` owns which is which. One person
  /// is «Режиссёр» / «Создатель», never the plural.
  private var creditLines: [(role: String, names: String)] {
    var lines: [(String, String)] = []
    let profile = mediaItem.presentation
    let cast: [String] = profile.showsHeroCastLine
      ? Array(heroCastNames.prefix(Self.creditNameLimit))
      : []
    if !cast.isEmpty {
      lines.append(("Starring.short", cast.joined(separator: ", ")))
    }
    // A series' creators: nobody picks a show by them (Sasha, 2026-12-01).
    if profile.showsHeroAuthorLine, !isSeries {
      let makers = Array(heroDirectorNames.prefix(Self.authorNameLimit))
      if !makers.isEmpty {
        lines.append((profile.authorLabelKey(count: makers.count), makers.joined(separator: ", ")))
      }
    }
    return lines
  }

  /// kino.pub's own «В ролях»; a title kino.pub does not have names TMDB's leads, as its
  /// cast rail does (`externalCastNames`), from the credits the page already loaded
  /// (Sasha, 2026-12-05: the column was missing on TMDB-only pages).
  private var heroCastNames: [String] {
    let listed = mediaItem.castMembers
    return listed.isEmpty ? externalCastNames : listed
  }

  /// kino.pub's director line, else TMDB's directors (Directing without its assistants).
  private var heroDirectorNames: [String] {
    let listed = mediaItem.directorNames
    guard listed.isEmpty else { return listed }
    var seen = Set<String>()
    return externalMetadata.crew
      .filter(TitleMetadata.isDirector)
      .map(\.name)
      .filter { seen.insert($0).inserted }
  }

#if !os(tvOS)
  /// The trial heroes' button labels: a size under the hero's callout, medium.
  static let landscapeActionLabelFont: Font = .subheadline.weight(.medium)
  /// The trial heroes' buttons at the toolbar's 44 pt: the regular glass's margins are
  /// 7 pt a side (measured on iOS 27.3: a 30 pt label makes a 44 pt circle and pill; the
  /// large size was 46.7 / 48 with this label).
  static let landscapeActionLabelHeight: CGFloat = 30
#endif

  /// One catalog-driven row. Order/chrome from `MediaActionCatalog`; this view wires
  /// behaviour. Dark over the hero artwork so glass samples against it the same way in
  /// light and dark. tvOS keeps them dark everywhere; iPhone / Mac follow the appearance
  /// with no picture behind.
  private var actions: some View {
#if os(tvOS)
    tvActions
#else
    rowActions
#endif
  }

#if !os(tvOS)
  private var rowActions: some View {
    // Half the row's gap between the phone's buttons (Sasha, 2026-12-16: «уменьши в два
    // раза отступ между кнопками горизонтально»).
    MediaActionRow(alignment: columnAlignment,
                   spacing: centersColumn ? MediaActionMetrics.rowSpacing / 2 : MediaActionMetrics.rowSpacing) {
      ForEach(actionAppearances) { appearance in
        actionControl(for: appearance)
          .accessibilityIdentifier("piratic.hero.\(appearance.id.rawValue)")
          .leavesFullActionRow(appearance)
          .transition(.asymmetric(
            insertion: .scale(scale: 0.85).combined(with: .opacity),
            removal: .scale(scale: 0.85).combined(with: .opacity)
          ))
      }
    }
    .environment(\.colorScheme, heroChromeColorScheme)
    // The trial landscape heroes' buttons: the toolbar's height with a smaller, medium
    // label (Sasha, 2026-12-17: the regular size was a step too small — «такого же
    // размера как в тулбаре, то есть чуть меньше… шрифт поменьше, медиум»).
    .environment(\.mediaActionControlSize, landscapeVariant == .standard ? nil : .regular)
    .environment(\.mediaActionLabelHeight, landscapeVariant == .standard ? nil : Self.landscapeActionLabelHeight)
    .environment(\.mediaActionLabelFont, landscapeVariant == .standard ? nil : Self.landscapeActionLabelFont)
    // Animate only membership changes (Mark Watched appearing/disappearing) — not
    // glyph swaps inside a stable id, which used to look like the gaps grew.
    .animation(detailChangeAnimation(.easeOut(duration: 0.25)), value: actionAppearances.map(\.id))
    .onChange(of: isWatched) { _, _ in
      loadingActions.remove(.markWatched)
    }
    .onChange(of: isInWatchlist) { _, _ in
      loadingActions.remove(.follow)
    }
#if os(iOS) || os(visionOS)
    .onChange(of: mediaItem.trailerURL) { _, url in
      guard awaitsTrailer, url != nil else { return }
      awaitsTrailer = false
      navigationState.push(Route.trailerPlayer(mediaItem, token: UUID()))
    }
#endif
    .task {
      // Folder names live in BookmarkFoldersStore; cold installs have nothing until
      // Library/Bookmarks adopt. Ask once so the menu is not an empty "New Folder".
      await ensureBookmarkFoldersLoaded?()
    }
  }
#endif

  /// The grid's season, when it has one, else the number already on the button
  /// (the title's, which is the chip's).
  private func relabel(_ playback: PlaybackButtonContent) -> PlaybackButtonContent {
    guard let season = mediaItem.primaryEpisode?.season,
          let label = seasonLabels[season.id] else { return playback }
    return playback.replacingSeason(label)
  }

  private var actionContext: MediaActionContext {
#if os(tvOS)
    // «…» only when it holds something to do (Sasha, 2026-12-16).
    let showsMore = moreMenuHasItems
#else
    let showsMore = false
#endif
    let choices = mediaItem.playChoices
    // One version left of several: it is Play itself, in its own state — not a pill of one.
    let playback = relabel(choices.count == 1 ? choices[0].playbackButtonContent : mediaItem.playbackButtonContent)
    let promote = Self.promotesFollow(mediaItem: mediaItem,
                                      awaitedEpisodeAirDate: awaitedEpisodeAirDate,
                                      canFollow: onToggleWatchlist != nil)
    // Multi-version films use one Play + sheet; concerts / parts keep version pills.
    let versionPills = offersVersionPills
      ? choices.map {
        MediaActionVersion(name: $0.name, playback: $0.playbackButtonContent,
                           isMain: mediaItem.isMainVersion($0))
      }
      : []
    return MediaActionContext(
      playback: playback,
      kind: mediaItem.presentation.kind,
      isSeries: isSeries,
      isBookmarked: isBookmarked,
      isFollowing: isInWatchlist,
      showsMarkWatched: showsWatchedButton && !promote,
      // The listing already says whether there is one: no waiting for the details call
      // to show the button (Sasha, 2026-11-16).
      showsTrailer: showsTrailer,
      showsFollow: isSeries && onToggleWatchlist != nil && !promote,
      download: downloadPhase,
      showsShuffle: showsShuffleButton && !promote,
      showsMore: showsMore,
      promoteFollow: promote,
      versions: versionPills,
      choosesVersion: choosesKinoPubVersion,
      loading: playWaits ? loadingActions.union([.play]) : loadingActions,
      seasonCount: mediaItem.seasons?.count,
      episodeNoun: mediaItem.episodeNoun,
      // «Смотреть» with the magnifying glass, not «Где смотреть»: the sheet it opens
      // lists the services and the sources that play here (Sasha, 2026-12-14).
      whereToWatchTitle: isExternalTitle ? "Play".localized : nil,
      playsElsewhere: playFromConnectedSource != nil,
      showsBookmark: isExternalTitle && onBookmarkTap != nil,
      // Not out yet: nothing to watch, so Bookmarks is the big button (Sasha, 2026-12-06).
      // TMDB's page is in «…» › «Перейти в» on every page, not in the row.
      bookmarkLeads: isExternalTitle && isUnreleasedTitle && onBookmarkTap != nil
    )
  }

  /// iPhone: as soon as the listing names a trailer (its stream comes with the details;
  /// a press waits for it, `trailerControl`). Elsewhere once it can play.
  private var showsTrailer: Bool {
    if externalTrailer != nil { return true }
    if isExternalTitle { return false }
#if os(iOS) || os(visionOS)
    return mediaItem.trailerURL != nil || mediaItem.trailer != nil
#else
    return mediaItem.trailerURL != nil
#endif
  }

  /// Concerts and multi-part titles still get a play pill per choice. A film that
  /// ships as `subtype: multi` opens one Play and the version sheet instead.
  private var offersVersionPills: Bool {
    !mediaItem.isMultiVersion && mediaItem.playChoices.count > 1
  }

  /// A film in several editions on kino.pub: Play names no episode or resume point.
  private var choosesKinoPubVersion: Bool {
    mediaItem.isMultiVersion && mediaItem.playbackVariants.count > 1
  }

#if !os(tvOS)
  private var versionSheetBinding: Binding<Bool> {
#if os(macOS)
    Binding(get: { showsVersionPicker && !pickerAsPanel }, set: { showsVersionPicker = $0 })
#else
    $showsVersionPicker
#endif
  }
#endif
#if os(macOS)
  private var versionPanelBinding: Binding<Bool> {
    Binding(get: { showsVersionPicker && pickerAsPanel }, set: { showsVersionPicker = $0 })
  }
#endif

  private var presentsVersionPicker: Bool {
    // Services that only open elsewhere don't make Play ask: one that plays here has to.
    choosesKinoPubVersion || (versionSources.contains { !$0.opensOutside } && !continuesOwnCopy)
  }

  /// «Продолжить», or the episode / film is downloaded: Play goes straight on, no question
  /// where from (Sasha 2026-12-14: «понятно что хочу досмотреть свою скачанную»).
  private var continuesOwnCopy: Bool {
    if downloadPhase == .downloaded { return true }
    if case .resume = mediaItem.playbackButtonContent { return true }
    return false
  }

  /// A download and a connected source play without Кинопаб's details.
  private var playWaits: Bool {
    playAwaitsDetails && downloadPhase != .downloaded && continuingSource == nil
  }

  /// The other source «Продолжить» goes on in: the one last picked in «Выберите версию»,
  /// unless the copy is downloaded (that plays from disk through kino.pub's route).
  private var continuingSource: VersionSource? {
    guard downloadPhase != .downloaded, continuesOwnCopy,
          let id = VersionSourceMemory.last(for: mediaItem.id) else { return nil }
    return VersionSource.remembered(id, titleID: mediaItem.id, in: versionSources.filter { !$0.opensOutside })
  }

  /// The sheet's variants: the editions when Play chooses among them, none otherwise (the
  /// sheet's «Кинопаб» row then plays `playTarget`).
  private var pickerVariants: [PlaybackVariant] {
    choosesKinoPubVersion ? mediaItem.playbackVariants : []
  }

  /// The sheet's «Кинопаб» line: the episode Play opens, else the film.
  private var kinoPubRowFacts: TitlePlaybackFacts? {
    guard !choosesKinoPubVersion else { return nil }
    // No length: it is the same in every source (Sasha, 2026-12-25: «время там не надо»).
    if let (season, episode) = mediaItem.primaryEpisode {
      return TitlePlaybackFacts(mediaItem: mediaItem, season: season, episode: episode, metadata: externalMetadata)
        .trimmed(runtime: true)
    }
    return TitlePlaybackFacts(mediaItem: mediaItem, metadata: externalMetadata, runtime: nil, ratings: [])
  }

  /// The still of what Play opens: the episode's frame, else the film's wide art.
  private var pickerStillURL: URL? {
    if let (_, episode) = mediaItem.primaryEpisode, !episode.thumbnail.isEmpty {
      return URL(string: episode.thumbnail)
    }
    return nil
  }

  /// Whether labelled Follow leads the row. Shared with the page, whose `defaultFocus`
  /// has to name the same control the hero claims.
  static func promotesFollow(mediaItem: MediaItem,
                             awaitedEpisodeAirDate: Date?,
                             canFollow: Bool) -> Bool {
    canFollow && MediaActionCatalog.shouldPromoteFollow(
      isSeries: mediaItem.isSeries,
      playback: mediaItem.playbackButtonContent,
      seriesFinished: mediaItem.finished,
      awaitedEpisodeAirDate: awaitedEpisodeAirDate
    )
  }

  /// Random episode — only long series that are not already on the watchlist.
  /// Interim rule: more than five seasons and not subscribed. Icon sits before More.
  private var showsShuffleButton: Bool {
    guard isSeries, !isInWatchlist, let seasons = mediaItem.seasons else { return false }
    return seasons.count > 5
  }

  private var actionAppearances: [MediaActionAppearance] {
#if os(macOS)
    // The bell is in the window toolbar on a Mac, as in the iPhone's navigation bar, and
    // Bookmarks here in the row on both (Sasha, 2026-11-23); Mark as Watched is in «…»
    // (`MediaItemView`). Labelled Follow, when it leads the row, stays.
    MediaActionCatalog.row(for: actionContext).filter { appearance in
      switch appearance.id {
      case .markWatched: false
      case .follow: appearance.chrome != .circle
      default: true
      }
    }
    .map(Self.trailerSaysItsWord)
#elseif os(iOS) || os(visionOS)
    let row = MediaActionCatalog.row(for: actionContext)
    // iPad: the Mac's row — Mark as Watched is in «…» (Sasha, 2026-11-16).
    // A phone on its side gets this row too, Download aside: it is in the bar.
    guard phoneHeroGrows else {
      let wide = row
        .filter { appearance in
          switch appearance.id {
          case .markWatched: false
          case .download: !downloadInBar
          // The bell is in the bar beside «…» on the iPad too (2026-12-13); a Follow that
          // leads the row as a pill stays, as on the iPhone.
          case .follow: appearance.chrome != .circle
          default: true
          }
        }
        .map(Self.trailerSaysItsWord)
      return landscapeVariantActions(wide)
    }
    // iPhone: what plays, and Bookmarks, as on the Home banner (Sasha, 2026-11-10,
    // 2026-11-16). The bell is in the navigation bar, top right; Download and Mark as
    // Watched in «…»; Shuffle and starting over in Play's long press. Trailer says its
    // word alone, as Apple's does.
    let phone = row
      .filter { appearance in
        switch appearance.id {
        case .markWatched, .download, .shuffle, .more: false
        // The bell is in the bar, top right; Bookmarks stay here, as on the Home banner.
        case .follow: appearance.chrome != .circle
        default: true
        }
      }
      .map { Self.trailerSaysItsWord(MediaActionCatalog.compactPlay($0)) }
    // Over a poster, with no Trailer in the row, Download comes down from the bar
    // (Sasha, 2026-12-24); the page takes it out of there by `phase.downloadInRow`.
    guard showsCornerPoster, !isExternalTitle else { return phone }
    return MediaActionCatalog.downloadBesidePlay(phone, for: actionContext)
#else
    MediaActionCatalog.row(for: actionContext)
#endif
  }

#if os(iOS) || os(visionOS)
  /// The landscape trial heroes' buttons (Sasha, 2026-12-17). B and C: no Trailer — the
  /// trailer already plays behind the words, and a press on the picture opens it. C:
  /// Play as its glyph alone, a circle beside Bookmarks.
  private func landscapeVariantActions(_ row: [MediaActionAppearance]) -> [MediaActionAppearance] {
    guard landscapeVariant != .standard else { return row }
    // Play keeps its word — a bare glyph could be a magnifier («Где смотреть») — and
    // stands right of Bookmarks, under the thumb (Sasha, 2026-12-17). Trailer only where
    // the picture is not the trailer's to play already (A, A′, at its foot).
    let keepsTrailer = landscapeVariant == .likePortrait || landscapeVariant == .likePortraitCaption
    var kept = row
      .filter { appearance in
        switch appearance.id {
        case .play, .bookmark: true
        case .follow: appearance.chrome != .circle
        case .trailer: keepsTrailer
        default: false
        }
      }
      .map(MediaActionCatalog.compactPlay)
    if let play = kept.firstIndex(where: { $0.id == .play }) {
      let appearance = kept.remove(at: play)
      // G: Play first, left of Bookmarks, in the centred pair (Sasha, 2026-12-17).
      let at = landscapeVariant == .portraitStack
        ? 0
        : kept.lastIndex(where: { $0.id == .bookmark || $0.id == .follow }).map { $0 + 1 } ?? kept.endIndex
      kept.insert(appearance, at: at)
    }
    return kept
  }
#endif

#if !os(tvOS)
  /// Trailer says its word alone, as Apple's does — on the iPhone since 2026-11-16, on
  /// the iPad and the Mac too since 2026-11-23 (Sasha: the Mac's had a play glyph).
  private static func trailerSaysItsWord(_ appearance: MediaActionAppearance) -> MediaActionAppearance {
    guard appearance.id == .trailer, appearance.title != nil else { return appearance }
    var labelled = appearance
    labelled.systemImage = ""
    return labelled
  }
#endif

#if os(iOS) || os(visionOS)
  /// Play's long press: start over, and a random unwatched episode (Sasha, 2026-11-10).
  /// Starting over is offered where Play shows a resume bar — the same answer as the bar.
  @ViewBuilder
  private func playMenu(for target: any PlayableItem, appearance: MediaActionAppearance) -> some View {
    if appearance.progress != nil {
      Button {
        let token = UUID()
        PlaybackSession.shared.startFromBeginning(token: token)
        navigationState.push(.player(target, token: token))
      } label: {
        Label("MediaAction_PlayFromBeginning", systemImage: "backward.end")
      }
    }
    if isSeries, randomUnwatchedEpisode != nil {
      Button {
        guard let episode = randomUnwatchedEpisode else { return }
        navigationState.push(.player(episode, token: UUID()))
      } label: {
        Label("MediaAction_RandomEpisode".localized(mediaItem.episodeNoun), systemImage: "shuffle")
      }
    }
  }
#endif

#if !os(tvOS)
  @ViewBuilder
  private func actionControl(for appearance: MediaActionAppearance) -> some View {
    switch appearance.id {
    case .play, .playAlternate, .playThird:
      playControl(appearance)
    case .moreVersions:
      moreVersionsControl(appearance)
    case .trailer:
      trailerControl(appearance)
    case .bookmark:
      bookmarkControl(appearance)
    case .follow:
      followControl(appearance)
    case .markWatched:
      markWatchedControl(appearance)
    case .more:
      moreControl(appearance)
    case .download:
      downloadControl(appearance)
    case .shuffle:
      shuffleControl(appearance)
    }
  }

  @ViewBuilder
  private func downloadControl(_ appearance: MediaActionAppearance) -> some View {
#if os(iOS) || os(visionOS)
    // A film on the device already: the circle offers to delete it, as the bar's does. An
    // alert, not a menu: the menu's glass opened over the white Play, whose label showed
    // through the red one (seen on iOS 27.3, 2026-12-24). The page presents it: from in
    // here it took the hero's dark scheme, and «Отмена» was white on the light alert.
    if downloadPhase == .downloaded, !isSeries, let onAskDeleteDownload {
      Button(action: onAskDeleteDownload) {
        MediaActionLabel(appearance)
      }
      .mediaActionStyle(appearance)
      .focused($focus, equals: .download)
      .accessibilityLabel(Text(appearance.accessibilityLabel))
    } else {
      downloadButton(appearance)
    }
#else
    downloadButton(appearance)
#endif
  }

  private func downloadButton(_ appearance: MediaActionAppearance) -> some View {
    Button { [downloadPhase, onPauseDownload, onDownload] in
      switch downloadPhase {
      case .downloading:
        onPauseDownload?()
      case .preparing:
        break  // already on its way: a second press must not start it twice
      default:
        onDownload?()
      }
    } label: {
      HeroDownloadLabel(appearance: appearance, mediaItem: mediaItem)
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .download)
    .contextMenu { DeferredMenuContent {
      if isSeries, let (season, _) = mediaItem.primaryEpisode {
        // Only what still has something to take.
        if hasLeft(season.episodes, in: season) {
          Button { [onDownloadSeason] in
            onDownloadSeason?(season)
          } label: {
            Label("Season", systemImage: "arrow.down.to.line")
          }
        }
        if hasLeft(season.episodes.filter { !$0.isWatched }, in: season) {
          Button { [onDownloadUnwatchedInSeason] in
            onDownloadUnwatchedInSeason?(season)
          } label: {
            Label("Unwatched in Season", systemImage: "arrow.down.to.line")
          }
        }
        if (mediaItem.seasons ?? [season]).contains(where: { hasLeft($0.episodes, in: $0) }) {
          Button { [onDownloadAllEpisodes] in
            onDownloadAllEpisodes?()
          } label: {
            Label("All Episodes".localized(mediaItem.episodeNoun), systemImage: "arrow.down.to.line")
          }
        }
        Divider()
        Toggle(isOn: AutoDownloads.shared.binding(for: mediaItem.id)) {
          Label("Download New Episodes".localized(mediaItem.episodeNoun), systemImage: "arrow.down.circle.dotted")
        }
      }
    }}
  }

  private func hasLeft(_ episodes: [Episode], in season: Season) -> Bool {
    AppContext.shared.downloadsCenter.lacksSome(of: episodes, itemID: mediaItem.id, season: season.number)
  }

  /// Random unwatched episode — circle before More; same player entry as Play.
  @ViewBuilder
  private func shuffleControl(_ appearance: MediaActionAppearance) -> some View {
    if let target = randomUnwatchedEpisode {
      PlayerLink(route: linkProvider.player(for: target), item: target, mode: .media,
                 zoomsFromLabel: false) {
        MediaActionLabel(appearance)
          .frame(minWidth: playMinWidth(appearance))
      }
      .mediaActionStyle(appearance)
      .focused($focus, equals: .shuffle)
      .accessibilityLabel(Text(appearance.accessibilityLabel))
    } else {
      MediaActionButton(appearance) {}
    }
  }
#endif

  private var randomUnwatchedEpisode: Episode? {
    guard let seasons = mediaItem.seasons else { return nil }
    var pool: [Episode] = []
    for season in seasons {
      for episode in season.episodes where !episode.isWatched {
        pool.append(episode.stamped(season: season.number, mediaId: season.mediaId,
                                    seriesTitle: mediaItem.displayTitle))
      }
    }
    return pool.randomElement()
  }

#if !os(tvOS)
  /// Play, or one version's pill — same control, different target. A multi-version
  /// film's single Play opens «Choose a Version» instead of jumping straight in.
  @ViewBuilder
  private func playControl(_ appearance: MediaActionAppearance) -> some View {
    if isExternalTitle, appearance.id == .play {
      whereToWatchControl(appearance)
    } else if let source = continuingSource, appearance.id == .play {
      Button {
        source.play()
      } label: {
        MediaActionLabel(appearance)
          .frame(minWidth: playMinWidth(appearance))
      }
      .mediaActionStyle(appearance)
      .focused($focus, equals: .play)
      .accessibilityLabel(Text(appearance.accessibilityLabel))
    } else if presentsVersionPicker, appearance.id == .play {
      Button {
        showsVersionPicker = true
      } label: {
        MediaActionLabel(appearance)
          .frame(minWidth: playMinWidth(appearance))
      }
      .mediaActionStyle(appearance)
      .focused($focus, equals: .play)
      .accessibilityLabel(Text(appearance.accessibilityLabel))
      .accessibilityHint(Text("Choose a Version"))
      .task(id: mediaItem.playbackVariants.map(\.id)) {
        for variant in mediaItem.playbackVariants.prefix(3) {
          await PlaybackPreflight.shared.warm(variant)
        }
      }
    } else {
      let target = playTarget(for: appearance.id)
      PlayerLink(route: linkProvider.player(for: target), item: target, mode: .media,
                 zoomsFromLabel: false, isReady: !playWaits) {
        MediaActionLabel(appearance)
          .frame(minWidth: playMinWidth(appearance))
      }
      .mediaActionStyle(appearance)
#if os(iOS) || os(visionOS)
      .contextMenu { DeferredMenuContent { playMenu(for: target, appearance: appearance) }}
#endif
      .focused($focus, equals: Self.focusTarget(forPlay: appearance.id))
      .accessibilityLabel(Text(appearance.accessibilityLabel))
      .accessibilityHint(Text("Starts playback"))
      .task(id: target.id) {
        await PlaybackPreflight.shared.warm(target)
      }
    }
  }

  /// Play on a title kino.pub does not have. Out: «Где смотреть» — the services that have it,
  /// in a sheet of their own like «Choose a Version» (Sasha, 2026-11-30: a scroll to the
  /// section jumped as the sections above it came in); Apple TV keeps the system's list, each
  /// opening its app. Not out yet: «Добавить в закладки», the title's Bookmarks press
  /// (Sasha, 2026-12-06).
  /// One control in both states: when TMDB's answer turns «Где смотреть» into Bookmarks
  /// (a title the list could not date), the button keeps its identity, so focus on
  /// Apple TV stays on it instead of jumping (Sasha, 2026-12-04).
  private func whereToWatchControl(_ appearance: MediaActionAppearance) -> some View {
    Button {
      if isUnreleasedTitle, let onBookmarkTap {
        onBookmarkTap()
      } else if let playFromConnectedSource {
        guard loadingActions.insert(.play).inserted else { return }
        Task { @MainActor in
          await playFromConnectedSource()
          loadingActions.remove(.play)
        }
      } else {
        whereToWatchRequest = true
      }
    } label: {
      MediaActionLabel(appearance)
        .frame(minWidth: playMinWidth(appearance))
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .play)
    .accessibilityLabel(Text(appearance.accessibilityLabel))
    // A guest banner's «Смотреть» opened this page: its sheet comes up once the page has
    // settled, as if this button was pressed (Sasha, 2026-12-14).
    .task(id: mediaItem.id) {
      guard WhereToWatchAutoOpen.take(itemID: mediaItem.id) else { return }
      try? await Task.sleep(for: .milliseconds(400))
      guard !Task.isCancelled, !isUnreleasedTitle else { return }
      whereToWatchRequest = true
    }
#if DEBUG && !os(tvOS)
    // `-PIRATICOpenTMDB movie/<id>:<year>:<name> -PIRATICOpenWhereToWatch YES`: the popup
    // opens by itself once the page settles, for screenshots without a tap.
    // `-PIRATICOpenWhereToWatchAfter <seconds>`: later, over a page that has finished loading.
    .task {
      guard !Self.debugOpenedWhereToWatch,
            UserDefaults.standard.bool(forKey: "PIRATICOpenWhereToWatch") else { return }
      Self.debugOpenedWhereToWatch = true
      let after = UserDefaults.standard.double(forKey: "PIRATICOpenWhereToWatchAfter")
      try? await Task.sleep(for: .milliseconds(after > 0 ? Int(after * 1000) : 1500))
      // What redraws while it is up, a second at a time: the page under the popup should not.
      PerfCounters.turnOn()
      _ = PerfCounters.take()
      whereToWatchRequest = true
      for second in 1...20 {
        try? await Task.sleep(for: .seconds(1))
        NSLog("wtw popup +%ds counts: %@", second, PerfCounters.take())
      }
    }
#endif
    // The shared info sheet: the window's appearance, the glass xmark (Sasha, 2026-12-04),
    // a grouped form of the whole world (2026-12-20).
    .modifier(WhereToWatchPopup(request: $whereToWatchRequest, title: mediaItem.displayTitle,
                                feed: whereToWatchFeed ?? Self.noWhereToWatchFeed,
                                kinoPubCatalogID: kinoPubCatalogID, kinoPubConnected: kinoPubConnected,
                                openKinoPub: openKinoPub, kinoPubCopy: kinoPubCopy,
                                playsInApp: whereToWatchPlaysInApp, resolveInApp: whereToWatchResolveInApp,
                                sources: whereToWatchSources, sourcesSearching: whereToWatchSourcesSearching,
                                willOpen: prepareWhereToWatch))
  }
#endif

  /// A hero drawn without a page (previews): an empty popup.
  private static let noWhereToWatchFeed = WhereToWatchFeed()

  /// Apple TV has no browser: a service opens only through its own app there, or that app's
  /// page in the App Store (`WatchServiceApp`).
  static func link(for offer: WatchOffer) -> URL? {
#if os(tvOS)
    offer.tvos ?? (WatchServiceApp.leads(offer) ? TVServiceApp.find(name: offer.provider.name, page: offer.url)?.storeURL : nil)
#else
    offer.url ?? offer.tvos
#endif
  }

#if !os(tvOS)
  /// The phone's Play is never the smaller button beside Trailer: «Play» alone read
  /// as a stub (Sasha, 2026-11-16, his 110 pt).
  private func playMinWidth(_ appearance: MediaActionAppearance) -> CGFloat? {
    centersColumn && landscapeVariant == .standard && appearance.id == .play ? Self.phonePlayMinWidth : nil
  }

  static let phonePlayMinWidth: CGFloat = 110

  @ViewBuilder
  private func trailerControl(_ appearance: MediaActionAppearance) -> some View {
    if mediaItem.trailerURL == nil, let externalTrailer {
      // Played here (`playExternalTrailer`); without the page's player, TMDB's trailer
      // where the rail's card opens it: YouTube's app on Apple TV, the web link elsewhere.
      let waiting = Self.loading(appearance, externalTrailerLoading)
      Button {
        guard let playExternalTrailer else { return Self.open(externalTrailer, with: openURL) }
        guard !externalTrailerLoading else { return }
        externalTrailerLoading = true
        Task { @MainActor in
          await playExternalTrailer()
          externalTrailerLoading = false
        }
      } label: {
        MediaActionLabel(waiting)
      }
      .mediaActionStyle(waiting)
      .focused($focus, equals: .trailer)
    } else {
      kinopubTrailerControl(appearance)
    }
  }
#endif

  private static func open(_ video: TrailerRef, with openURL: OpenURLAction) {
#if os(tvOS)
    Task { await WatchServiceApp.openYouTube(video) }
#else
    if let url = video.webURL { openURL(url) }
#endif
  }

#if !os(tvOS)
  @ViewBuilder
  private func kinopubTrailerControl(_ appearance: MediaActionAppearance) -> some View {
#if os(iOS) || os(visionOS)
    if mediaItem.trailerURL == nil {
      // Shown from the listing, which names the trailer but not its stream (that comes
      // with the details call): a press waits for it, then plays (Sasha, 2026-11-16).
      let waiting = Self.loading(appearance, awaitsTrailer)
      Button {
        awaitsTrailer = true
      } label: {
        MediaActionLabel(waiting)
      }
      .mediaActionStyle(waiting)
      .focused($focus, equals: .trailer)
    } else {
      trailerLink(appearance)
    }
#else
    trailerLink(appearance)
#endif
  }
#endif

  private static func loading(_ appearance: MediaActionAppearance, _ isLoading: Bool) -> MediaActionAppearance {
    var copy = appearance
    copy.isLoading = isLoading
    return copy
  }

#if !os(tvOS)
  private func trailerLink(_ appearance: MediaActionAppearance) -> some View {
    PlayerLink(route: linkProvider.trailerPlayer(for: mediaItem), item: mediaItem, mode: .trailer) {
      MediaActionLabel(appearance)
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .trailer)
  }

  /// Bookmarks, as Safari's: a press adds or removes at once (`onBookmarkTap`), the
  /// folders are the long press (and «…»), and a pick closes the menu — left open it hid
  /// what happened (Sasha, 2026-11-30; every platform 2026-12-06). On tvOS the long-press
  /// menu stays open while toggling; do **not** `.id` the menu on membership or focus
  /// jumps back to Play after one checkmark.
  @ViewBuilder
  private func bookmarkControl(_ appearance: MediaActionAppearance) -> some View {
    if isExternalTitle, let onBookmarkTap {
      // The device's own «Закладки» is one list: a press, no folders to pick.
      Button(action: onBookmarkTap) {
        MediaActionLabel(appearance)
      }
#if os(macOS)
      .help("Bookmarks")
#endif
      .mediaActionStyle(appearance)
      .focused($focus, equals: .bookmark)
      .accessibilityLabel(Text(appearance.accessibilityLabel))
    } else if let onBookmarkTap {
      // The same circle as the Home banner's (`MediaBookmarkControl`): a Mac `Button`
      // with the folders on a right-click (and in «…» › «Сохранить в папку…»), a `Menu`
      // with a primary action elsewhere.
      MediaBookmarkControl(appearance, action: onBookmarkTap) {
        bookmarkMenuContent
      }
#if os(macOS)
      .help("Bookmarks")
#endif
      .focused($focus, equals: .bookmark)
      .modifier(newFolderAlert)
    } else {
      bookmarkFolderMenu(appearance)
    }
  }
#endif

  /// The rows of «Сохранить в папку…», the same in every menu (`BookmarkFolderMenu`).
  /// Their closures never take `self`: the Mac keeps an opened menu for good, and with it the
  /// hero and the page's model.
  private var bookmarkFolderRows: [MediaCardContextAction] {
    folders.map { folder in
      BookmarkFolderMenu.folder(id: folder.id, title: folder.title,
                                isOn: folderIDsContainingItem.contains(folder.id)) { [onFolderToggle] in
        onFolderToggle(folder)
      }
    }
  }

  private var newFolderRow: [MediaCardContextAction] {
    guard onCreateFolder != nil else { return [] }
    return [BookmarkFolderMenu.newFolder(title: "New Folder".localized) { [$newFolderName, $showNewFolderAlert] in
      $newFolderName.wrappedValue = ""
      $showNewFolderAlert.wrappedValue = true
    }]
  }

  private var newFolderAlert: NewFolderAlert {
    NewFolderAlert(isPresented: $showNewFolderAlert, name: $newFolderName,
                   onCreate: { onCreateFolder?($0) })
  }

#if !os(tvOS)
  private var bookmarkMenuContent: some View {
    DeferredMenuContent {
      BookmarkFolderMenuRows(folders: bookmarkFolderRows, footer: newFolderRow,
                             emptyText: "No bookmark folders yet".localized)
    }
  }

  private func bookmarkFolderMenu(_ appearance: MediaActionAppearance) -> some View {
    Menu {
      bookmarkMenuContent
    } label: {
      MediaActionLabel(appearance)
    }
#if os(macOS)
    .menuIndicator(.hidden)
    .help("Bookmarks")
#endif
    .mediaActionStyle(appearance)
    .focused($focus, equals: .bookmark)
    .accessibilityLabel(Text(appearance.accessibilityLabel))
    .modifier(newFolderAlert)
  }

  @ViewBuilder
  private func followControl(_ appearance: MediaActionAppearance) -> some View {
    Button {
      guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
      loadingActions.insert(.follow)
      onToggleWatchlist?()
    } label: {
      MediaActionLabel(appearance)
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .watchlist)
  }

  /// Tap marks watched. Long-press (series): episode · season · unwatched in season · all.
  @ViewBuilder
  private func markWatchedControl(_ appearance: MediaActionAppearance) -> some View {
    Button {
      guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
      beginMarkWatched()
      onWatchedToggle()
    } label: {
      MediaActionLabel(appearance)
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .watched)
    .accessibilityLabel(Text(appearance.accessibilityLabel))
    .contextMenu { DeferredMenuContent {
      if let (season, episode) = mediaItem.primaryEpisode {
        Button {
          guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
          beginMarkWatched()
          onWatchedToggle()
        } label: {
          Label("\("Mark Episode Watched".localized(mediaItem.episodeNoun)) · \(EpisodeText(season: season.number, number: episode.number, noun: mediaItem.episodeNoun).text(for: .contextMenu))",
                systemImage: "checkmark")
        }
        if onSeasonWatchedToggle != nil {
          Button {
            guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
            beginMarkWatched()
            onSeasonWatchedToggle?(season)
          } label: {
            Label("\("Mark Season Watched".localized) · \(SeasonText(season.number).formatted(MediaSurface.contextMenu.textLength))",
                  systemImage: "checkmark.circle")
          }
        }
        if onMarkUnwatchedInSeason != nil {
          Button {
            guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
            beginMarkWatched()
            onMarkUnwatchedInSeason?(season)
          } label: {
            Label("Mark Unwatched in Season", systemImage: "checkmark.circle")
          }
        }
        if onMarkAllEpisodesWatched != nil {
          Button {
            guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
            beginMarkWatched()
            onMarkAllEpisodesWatched?()
          } label: {
            Label("Mark All Episodes Watched".localized(mediaItem.episodeNoun), systemImage: "checkmark.circle.fill")
          }
        }
      }
    }}
  }

  /// «Открыть в» (what Play would play, in another installed player) and «Перейти в»
  /// (the title's pages elsewhere), as in an episode's menu (Sasha, 2026-11-29).
  @ViewBuilder
  private var externalMenus: some View {
    let players = ExternalPlayer.installed
    let links = TitleLinks.links(metadata: externalMetadata, isSeries: isSeries, imdbID: mediaItem.imdb,
                                 kinopubID: mediaItem.id)
    if !players.isEmpty || !links.isEmpty {
      Divider()
    }
    if !players.isEmpty {
      Menu {
        ForEach(players) { player in
          let action = player.menuAction {
            Task { @MainActor in
              let target = playTarget
              var files = target.files
              if !files.hasPlayableURLs {
                // The page comes without links (`nolinks=1`).
                files = await MediaLinksResolver.shared.links(
                  forMediaId: target.id, using: AppContext.shared.contentService)?.files ?? []
              }
              player.open(files)
            }
          }
#if os(macOS)
          Button(action: action.handler) { action.menuLabel }
            .labelStyle(.titleAndIcon)
#else
          Button(action.title, action: action.handler)
#endif
        }
      } label: {
        Label("Open In", systemImage: "arrow.up.forward.app")
      }
    }
    if !links.isEmpty {
      Menu {
        ForEach(links) { link in
          Button(link.name) { openURL(link.url) }
        }
      } label: {
        Label("Go To", systemImage: "arrow.up.forward")
      }
    }
  }
#endif

#if !os(tvOS)
  private func beginMarkWatched() {
    loadingActions.insert(.markWatched)
  }
#endif

  /// What `moreControl` would list, without building it: an empty «…» is not drawn.
  private var moreMenuHasItems: Bool {
    // Watched: the checkmark has left the row, and taking the mark off is here.
    if isWatched { return true }
    if onRate != nil { return true }
    if onBookmarkTap != nil, !isExternalTitle { return true }
    if downloadPhase == .downloaded, onDeleteDownload != nil { return true }
    return imageAdmin != nil
  }

#if !os(tvOS)
  @ViewBuilder
  private func moreControl(_ appearance: MediaActionAppearance) -> some View {
    Menu { DeferredMenuContent {
      if let onRate {
        Button(action: onRate) { RateLabel(score: ownScore) }
      }
      MediaItemOverflowMenu(isSeries: isSeries,
                            isWatched: isWatched,
                            isBookmarked: isBookmarked,
                            onWatchedToggle: onWatchedToggle,
                            onClearFromContinueWatching: onClearFromContinueWatching,
                            onBrowseWatchlist: onBrowseWatchlist,
                            showsRemoveFromHistory: isInWatchHistory)
      if onBookmarkTap != nil, !isExternalTitle {
        // The folders the Bookmarks circle no longer opens on a press («Сохранить в папку…»).
        Menu {
          bookmarkMenuContent
        } label: {
          Label("Save to Folder…", systemImage: BookmarkFolderMenu.saveGlyph)
        }
      }
      if downloadPhase == .downloaded, let onDeleteDownload {
        Divider()
        Button(role: .destructive, action: onDeleteDownload) {
          Label("Delete Download", systemImage: "trash")
        }
        .systemDestructiveTint()
      }
      externalMenus
      if let imageAdmin {
        Divider()
        TitleImageAdminMenuItems(actions: imageAdmin)
      }
    }} label: {
      MediaActionLabel(appearance)
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .more)
    .id("hero.overflow")
    .accessibilityLabel(Text(appearance.accessibilityLabel))
  }

  private static func focusTarget(forPlay id: MediaActionID) -> MediaItemFocusTarget {
    switch id {
    case .playAlternate: .playAlternate
    case .playThird: .playThird
    default: .play
    }
  }

  /// «+ ещё N» — the versions without a pill are in the rail right under the hero.
  private func moreVersionsControl(_ appearance: MediaActionAppearance) -> some View {
    MediaActionButton(appearance) {
      onShowMoreVersions?()
    }
    .focused($focus, equals: .moreVersions)
  }
#endif

#if os(tvOS)
  // MARK: - The row on Apple TV

  private var entryAction: MediaActionID { actionContext.promoteFollow ? .follow : .play }

  /// The buttons as UIKit draws them (`TVHeroActionRow`). What they open, a cover or an
  /// alert, is presented from here.
  private var tvActions: some View {
    MediaItemTVHeroActions(buttons: actionAppearances.map(tvButton), entry: entryAction,
                           link: rowLink, onLightPage: buttonsOnLightPage,
                           onFocusChange: { target in
                             rowFocus = target
                             if target != nil { actionEntryClaimed = true }
                           },
                           onFocusLeftHero: { actionEntryClaimed = false })
      .modifier(newFolderAlert)
      .modifier(WhereToWatchDialog(isPresented: $showsWhereToWatch, offers: watchOffers,
                                   feed: whereToWatchFeed, playsInApp: whereToWatchPlaysInApp,
                                   playInApp: whereToWatchPlayInApp, signIn: whereToWatchSignIn,
                                   kinoPubCatalogID: kinoPubCatalogID, kinoPubConnected: kinoPubConnected,
                                   openKinoPub: openKinoPub, kinoPubCopy: kinoPubCopy))
      .onChange(of: isInWatchlist) { _, _ in
        loadingActions.remove(.follow)
      }
      // What Play opens is asked for before the press.
      .task(id: tvWarmIDs) {
        if isExternalTitle || continuingSource != nil { return }
        if presentsVersionPicker {
          for variant in mediaItem.playbackVariants.prefix(3) {
            await PlaybackPreflight.shared.warm(variant)
          }
        } else {
          for appearance in actionAppearances where Self.isPlay(appearance.id) {
            await PlaybackPreflight.shared.warm(playTarget(for: appearance.id))
          }
        }
      }
      // A guest banner's «Смотреть» opened this page: its sheet comes up once the page has
      // settled, as if this button was pressed (Sasha, 2026-12-14).
      .task(id: mediaItem.id) {
        guard isExternalTitle, WhereToWatchAutoOpen.take(itemID: mediaItem.id) else { return }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled, !isUnreleasedTitle else { return }
        showsWhereToWatch = true
      }
      .task {
        // Folder names live in BookmarkFoldersStore; cold installs have nothing until
        // Library/Bookmarks adopt. Ask once so the menu is not an empty "New Folder".
        await ensureBookmarkFoldersLoaded?()
      }
  }

  private static func isPlay(_ id: MediaActionID) -> Bool {
    id == .play || id == .playAlternate || id == .playThird
  }

  private var tvWarmIDs: [Int] {
    if isExternalTitle || continuingSource != nil { return [] }
    if presentsVersionPicker { return mediaItem.playbackVariants.map(\.id) }
    return actionAppearances.filter { Self.isPlay($0.id) }.map { playTarget(for: $0.id).id }
  }

  private func tvButton(_ appearance: MediaActionAppearance) -> MediaItemTVHeroButton {
    var button = MediaItemTVHeroButton(appearance: appearance)
    switch appearance.id {
    case .play, .playAlternate, .playThird:
      tvPlay(&button)
    case .moreVersions:
      button.press = { _ in onShowMoreVersions?() }
    case .trailer:
      tvTrailer(&button)
    case .bookmark:
      // Safari's: a press adds or removes at once, the folders are the long press. The
      // device's own «Закладки» is one list, no folders to pick.
      if let onBookmarkTap { button.press = { _ in onBookmarkTap() } }
      if !isExternalTitle || onBookmarkTap == nil {
        button.menu = { flipCheck in tvBookmarkRows(opensUpward: true, flipCheck) }
        button.menuOpensUpward = true
        button.opensMenuOnPress = onBookmarkTap == nil
      }
    case .follow:
      button.press = { _ in
        guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
        loadingActions.insert(.follow)
        onToggleWatchlist?()
      }
    case .markWatched:
      // No spinner: the mark is on the page at once, and what is next to mark is on the
      // button already.
      button.press = { _ in onWatchedToggle() }
      if mediaItem.primaryEpisode != nil {
        button.menu = { _ in tvWatchedRows }
      }
    case .shuffle:
      button.press = { source in
        guard let target = randomUnwatchedEpisode else { return }
        tvOpen(linkProvider.player(for: target), from: source)
      }
    case .more:
      button.menu = { flipCheck in tvMoreRows(flipCheck) }
      button.opensMenuOnPress = true
    case .download:
      // Nothing downloads on Apple TV: the row never has it.
      break
    }
    return button
  }

  /// A player's route starts its stream first and spins the pressed button meanwhile
  /// (`NavigationState.push`, `PlaybackLauncher`), as `PlayerLink` does.
  private func tvOpen(_ route: any Hashable, from source: UUID) {
    guard let route = route as? Route else { return }
    if case .player = route { PlaybackLauncher.shared.nextSource = source }
    navigationState.push(route)
  }

  private func tvPlay(_ button: inout MediaItemTVHeroButton) {
    let id = button.appearance.id
    if isExternalTitle, id == .play {
      // A title kino.pub does not have: its Bookmarks when it is not out yet, the connected
      // source that has it, else «Где смотреть». One button in every state, so focus stays
      // on it as the answers come (Sasha, 2026-12-04).
      button.press = { _ in
        if isUnreleasedTitle, let onBookmarkTap {
          onBookmarkTap()
        } else if let playFromConnectedSource {
          guard loadingActions.insert(.play).inserted else { return }
          Task { @MainActor in
            await playFromConnectedSource()
            loadingActions.remove(.play)
          }
        } else {
          showsWhereToWatch = true
        }
      }
    } else if let source = continuingSource, id == .play {
      button.press = { _ in source.play() }
    } else if presentsVersionPicker, id == .play {
      button.hint = "Choose a Version".localized
      button.press = { _ in showsVersionPicker = true }
    } else {
      button.hint = "Starts playback".localized
      let waits = playWaits
      button.press = { source in
        guard !waits else { return }
        tvOpen(linkProvider.player(for: playTarget(for: id)), from: source)
      }
    }
  }

  private func tvTrailer(_ button: inout MediaItemTVHeroButton) {
    guard mediaItem.trailerURL == nil, let externalTrailer else {
      button.press = { source in tvOpen(linkProvider.trailerPlayer(for: mediaItem), from: source) }
      return
    }
    // Played here (`playExternalTrailer`); without the page's player, YouTube's app.
    button.appearance = Self.loading(button.appearance, externalTrailerLoading)
    button.press = { _ in
      guard let playExternalTrailer else { return Self.open(externalTrailer, with: openURL) }
      guard !externalTrailerLoading else { return }
      externalTrailerLoading = true
      Task { @MainActor in
        await playExternalTrailer()
        externalTrailerLoading = false
      }
    }
  }

  private func tvBookmarkRows(opensUpward: Bool = false, _ flipCheck: @escaping (String) -> Void) -> [UIMenuElement] {
    BookmarkFolderMenu.elements(folders: bookmarkFolderRows, footer: newFolderRow,
                                emptyText: "No bookmark folders yet".localized, opensUpward: opensUpward,
                                flipCheck: flipCheck)
  }

  /// Long press on the checkmark of a series: a question over short answers, no glyphs
  /// (Sasha, 2026-12-27).
  private var tvWatchedRows: [UIMenuElement] {
    let rows = mediaItem.watchedMarks.map { mark in
      MediaItemTVHeroMenus.row(title(of: mark), symbol: nil) { onMarkWatched?(mark) }
    }
    return [MediaItemTVHeroMenus.group("Menu_MarkWatchedQuestion".localized, rows)]
  }

  private func title(of mark: WatchedMark) -> String {
    switch mark {
    case .episode(let number): String(format: "MediaItem_EpisodeLeadNumber".localized(mediaItem.episodeNoun), number)
    case .episodes(let range): String(format: "Library_EpisodeRange".localized(mediaItem.episodeNoun), range.lowerBound, range.upperBound)
    case .season(let season): String(format: "Menu_WholeSeason".localized, seasonLabels[season.id] ?? season.number)
    case .all(let count): String(format: "Menu_AllEpisodesCount".localized(mediaItem.episodeNoun), count)
    }
  }

  /// No «Browse My Watchlist» or «Remove from Recently Watched» here: nobody does either
  /// from a title page on Apple TV (Sasha, 2026-12-26).
  private func tvMoreRows(_ flipCheck: @escaping (String) -> Void) -> [UIMenuElement] {
    var rows: [UIMenuElement] = []
    if let onRate {
      rows.append(MediaItemTVHeroMenus.row(RateLabel.title(ownScore), symbol: RateLabel.symbol(ownScore), onRate))
    }
    if isWatched {
      rows.append(MediaItemTVHeroMenus.row("Menu_MarkUnwatched".localized,
                                           symbol: MediaCardContextMenus.unwatchedGlyph) {
        onRemoveWatched?()
      })
    }
    if onBookmarkTap != nil, !isExternalTitle {
      // The folders the Bookmarks circle does not open on a press («Сохранить в папку…»).
      rows.append(UIMenu(title: "Save to Folder…".localized,
                         image: UIImage(systemName: BookmarkFolderMenu.saveGlyph),
                         children: tvBookmarkRows(flipCheck)))
    }
    guard let imageAdmin else { return rows }
    return [MediaItemTVHeroMenus.group("", rows),
            MediaItemTVHeroMenus.group("", imageAdmin.tvMenuRows())]
  }
#endif

  /// What a play pill opens. A title shown as version pills: that version, by position
  /// in `playChoices` (the catalog's `versions` are the same list). One choice left: that
  /// one. Everything else: `playTarget`.
  private func playTarget(for id: MediaActionID) -> any PlayableItem {
    choice(for: id) ?? playTarget
  }

  /// The version a play control stands for, when the title is in several.
  private func choice(for id: MediaActionID) -> PlaybackVariant? {
    let choices = mediaItem.playChoices
    guard !choices.isEmpty else { return nil }
    let index = switch id {
    case .playAlternate: 1
    case .playThird: 2
    default: 0
    }
    return choices[min(index, choices.count - 1)]
  }

  private static func actionID(forPlay target: MediaItemFocusTarget) -> MediaActionID? {
    switch target {
    case .play: .play
    case .playAlternate: .playAlternate
    case .playThird: .playThird
    default: nil
    }
  }

  /// The version whose runtime the metadata row shows: the play control in focus, else the
  /// last one that was, else the first not yet watched (Sasha, 2026-10-25). Nil for a title
  /// in one version — its own runtime stands.
  private var runtimeVersion: PlaybackVariant? {
    let choices = mediaItem.playChoices
    guard !choices.isEmpty else { return nil }
    if let target = focus, let id = Self.actionID(forPlay: target), let focused = choice(for: id) {
      return focused
    }
    if let last = lastFocusedVersionID, let remembered = choices.first(where: { $0.id == last }) {
      return remembered
    }
    return choices.first { !$0.isWatched } ?? choices.first
  }

  /// For a series, play the first episode that still has something left; the rail
  /// below is there for picking any other one.
  private var playTarget: any PlayableItem {
    guard let (season, episode) = mediaItem.primaryEpisode else { return mediaItem }
    return episode.stamped(season: season.number, mediaId: season.mediaId,
                           seriesTitle: mediaItem.displayTitle)
  }

  // MARK: - Metrics

  /// Seconds of artwork before the trailer takes over.????? it must start no sooner than this interval after open - but only if the player is ready and asset can play while in hero focus
  static let trailerLeadIn: Double = 3
  /// Non-tvOS only: fade as soon as the hero has scrolled up at all. The old
  /// half-height threshold left the trailer running under the first section below.
  nonisolated static let onScreenSlop: CGFloat = 150

  /// Leads named in the hero, before the list turns into a paragraph.
  static let creditNameLimit = 3
  /// Directors / creators named in the hero; the Credits card names them all.
  static let authorNameLimit = 2

  /// Phone ViewThatFits ceiling when useful-genre count is unknown; the strip itself
  /// names every useful genre when they fit (Sasha, 2026-11-25).
  static let genreLimit = 12

  /// The people's column, as a share of the synopsis measure beside it.
  static let creditsColumnRatio: CGFloat = 0.42
  /// The column's share of the room beside the margins (and the poster) when the window
  /// is too narrow for both measures at full width.
  static let creditsColumnShare: CGFloat = 0.34
  static let creditsColumnMaxWidth: CGFloat = 360
  /// The Apple TV's people column: the Mac's 360 pt at the TV's text size.
  static let tvCreditsColumnWidth: CGFloat = 640
  /// The Apple TV hero's synopsis lines before «ЕЩЁ».
  static let tvSynopsisLines = 3
  /// The most of the room the people's column takes in a narrower window.
  static let creditsColumnRoomShare: CGFloat = 0.4
  /// Extra room between the lines of one role: «В ролях» with five names was tight
  /// (Sasha, 2026-11-09).
#if os(tvOS)
  static let creditLeading: CGFloat = 2
#else
  static let creditLeading: CGFloat = 1
#endif
  static let viewsSymbol = "eyes"
  /// «1ч 15 мин», not «1ч 15м»: the facts line has the room (Sasha, 2026-11-09).
  static let runtimeLength: TextLength = .medium

  /// Glyph before the sound's languages in the playback line.
  static let voicingSymbol = "waveform"
  static let glyphSpacing: CGFloat = 6

  /// Everything under the title is one size — real body text, not a caption — and it
  /// is the same size the ratings captions and the information table use further down
  /// the page. See `TypeScale.detailBody`, which is where that decision lives.
  static let secondaryFont: Font = TypeScale.detailBody

  private var heroMetadataFont: Font {
    if usesPhoneText { return Self.phoneMetaFont }
#if os(iOS) || os(visionOS)
    if UIDevice.current.userInterfaceIdiom == .pad { return TypeScale.tabletHeroSynopsis }
#endif
    return Self.secondaryFont
  }
  private var heroCaptionFont: Font {
    (centersColumn && tabletHeroLineLimit == nil) || usesPhoneText ? Self.phoneMetaFont : heroMetadataFont
  }

  /// The wide hero's scores: body text, or the phone's footnote (`usesPhoneText`).
  private var scoresFont: Font { usesPhoneText ? Self.phoneMetaFont : Self.secondaryFont }

  /// The portrait iPhone hero's text sizes: the caption, facts, scores and playback
  /// lines in its footnote. A phone on its side — the wide hero's callout lines filled
  /// the picture (Sasha, 2026-12-17) — and the iPad (a trial, kept: «на айпаде ок,
  /// сделай без флага», 2026-12-17).
  private var usesPhoneText: Bool {
#if os(iOS)
    if isPhoneOnItsSide { return true }
    return UIDevice.current.userInterfaceIdiom == .pad
#else
    false
#endif
  }

  /// The phone's lines around the title and Play: the Home banner's size, so the same
  /// facts read the same on both (Sasha, 2026-11-16).
  static let phoneMetaFont: Font = TypeScale.heroSecondary

  /// Not `text`, not `subtitle`: the row Apple puts under the title looks like primary
  /// text with the artwork faintly coming through it.
  static let metaStyle = Color.Piratic.text.opacity(0.85)

#if os(tvOS)
  // Unused for layout — the slideshow slide sizes the hero. Kept so shared metrics
  // below stay in one `#if` block.
  static let heroHeight: CGFloat = 1280
  static let horizontalInset = MediaItemLayout.horizontalInset
  static let bottomInset: CGFloat = 80
  static let contentSpacing: CGFloat = 12
  static let leadingWidth: CGFloat = .infinity
  static let logoMaxWidth: CGFloat = 680
  static let logoMaxHeight: CGFloat = 170
  static let titleFont: Font = TypeScale.heroTitle
  static let metaSpacing: CGFloat = 20
  static let actionsGap: CGFloat = 20
  static let actionsRowGap: CGFloat = 16
  static let creditLineSpacing: CGFloat = 10
  static let columnGutter: CGFloat = 48
  static let trailingPosterWidth: CGFloat = 500
  static let trailingPosterCornerRadius: CGFloat = 14
#elseif os(macOS)
  /// Preview / fallback only — live layout uses `.aspectRatio(16/9)`.
  static let heroHeight: CGFloat = 420
  static let horizontalInset = MediaItemLayout.horizontalInset
  static let bottomInset: CGFloat = 28
  static let contentSpacing: CGFloat = 8
  static let leadingWidth: CGFloat = 400
  static let logoMaxWidth: CGFloat = 440
  static let logoMaxHeight: CGFloat = 120
  static let titleFont: Font = TypeScale.heroTitle
  static let metaSpacing: CGFloat = 12
  static let actionsGap: CGFloat = 12
  static let actionsRowGap: CGFloat = 10
  static let creditLineSpacing: CGFloat = 5
  static let columnGutter: CGFloat = 28
  static let trailingPosterCornerRadius: CGFloat = 14
#else
  /// Preview / fallback only — live layout uses `.aspectRatio(16/9)`.
  static let heroHeight: CGFloat = 380
  static let horizontalInset = MediaItemLayout.horizontalInset
  static let bottomInset: CGFloat = 20
  static let contentSpacing: CGFloat = 8
  static let leadingWidth: CGFloat = 560
  static let logoMaxWidth: CGFloat = 360
  static let logoMaxHeight: CGFloat = 96
  static let titleFont: Font = TypeScale.heroTitle
  static let metaSpacing: CGFloat = 10
  static let actionsGap: CGFloat = 10
  static let actionsRowGap: CGFloat = 10
  static let creditLineSpacing: CGFloat = 5
  static let columnGutter: CGFloat = 16
  static let trailingPosterCornerRadius: CGFloat = 12
#endif
}

/// Title width: ~80% of the hero, or the full column left of the portrait poster.
/// A short word framed like the drawn badges beside it: «DUB», «MVO», «6+».
struct PlaybackTag: View {
  let text: String

  init(_ text: String) {
    self.text = text
  }

  var body: some View {
    Text(verbatim: text)
      .font(.caption2.weight(.bold))
      .padding(.horizontal, 3)
      .overlay {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
          .strokeBorder(lineWidth: 1)
      }
  }
}

private struct TitleBlockHorizontalBounds: ViewModifier {
  let reservePosterColumn: Bool
  var alignment: Alignment = .leading
  /// The hero band's full width, edge to edge.
  var bandWidth: CGFloat = 0

  /// The title takes at most four fifths of the band.
  static let bandShare: CGFloat = 4.0 / 5.0

  func body(content: Content) -> some View {
    if reservePosterColumn {
      content.frame(maxWidth: .infinity, alignment: alignment)
    } else {
#if !os(tvOS)
      // A cap, not a fixed width: the band runs under the iPad's sidebar and the notch,
      // so four fifths of the container ran past the right page margin and a long title
      // was cut off at the screen edge instead of wrapping (Sasha, 2026-11-29).
      // `frame(maxWidth:)` keeps the room between the page margins the hard limit.
      content.frame(maxWidth: bandWidth > 0 ? (bandWidth * Self.bandShare).rounded() : .infinity,
                    alignment: alignment)
#else
      content.containerRelativeFrame(.horizontal, count: 5, span: 4, spacing: 0, alignment: alignment)
#endif
    }
  }
}

private extension View {

  /// Was a per-glyph drop shadow; removed 2026-08-09 (real cost, `.shadow` forces an
  /// offscreen pass on every focus/wash animation tick this text rides). Legibility now
  /// has to come from contrast — `bottomScrim` / `titleScrim` under the text — rather
  /// than a shadow chasing the letters. Placeholder kept so call sites don't need
  /// touching again once that contrast pass lands; see
  /// `docs/archive/plans/detail-page-choreography.md`.
  func heroTextShadow() -> some View {
    self
  }
}

#if DEBUG
private struct MediaItemHeroPreview: View {
  @FocusState private var focus: MediaItemFocusTarget?
  @StateObject private var trailer = TrailerPreviewModel()
  @State private var navigationState = NavigationState()
  @State private var heroPhase = MediaItemHeroPhase()

  var body: some View {
    MediaItemHeroView(
      mediaItem: MediaItem.mock(),
      focus: $focus,
      trailer: trailer,
      phase: heroPhase,
      linkProvider: AppRoutesLinkProvider(),
      isWatched: false,
      isBookmarked: true,
      folders: [],
      folderIDsContainingItem: [],
      onWatchedToggle: {},
      onFolderToggle: { _ in },
      titleLogoURL: nil,
      externalMetadataLoaded: true
    )
    .environment(navigationState)
//    .aspectRatio(16 / 9, contentMode: .fit)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
//    .background(Color.black)
    // .preferredColorScheme(.dark)
  }
}

#Preview("Hero + capability badges") {
  MediaItemHeroPreview()
}
#endif

#if !os(tvOS)
/// A press on the hero's picture (Sasha, 2026-12-30): the trailer playing there opens full
/// screen; a still opens the image gallery, zooming out of its
/// place, on through TMDB's backdrops. Keeps the gallery's state to itself, so opening and
/// paging it never re-run the hero.
private struct HeroPictureTap: View {
  let trailer: TrailerPreviewModel
  let phase: MediaItemHeroPhase
  let isTrailerShowing: Bool
  /// The hero's picture once it is on screen, else empty.
  let candidates: [URL]
  /// A title without a wide picture shows its poster there.
  let poster: URL?
  let backdrops: [StillImage]
  let stills: [StillImage]
  let title: String
  let pictureSpace: Namespace.ID
  let posterSpace: Namespace.ID

  @State private var isOpen = false
  @State private var isOpening = false
  @State private var index = 0
  /// As they were when it opened: a list growing under the pager would move its pages.
  @State private var shown: [StillImage] = []
  @State private var space: Namespace.ID?

  /// The picture's whole decode comes from the disk in a few hundredths of a second. The
  /// gallery does not wait longer for one that has to be fetched.
  private static let patience: Swift.Duration = .milliseconds(400)

  private var picture: (url: URL, space: Namespace.ID)? {
    if let first = candidates.first {
      let url = FallbackRemoteImage.shownURL(of: candidates) ?? first
      return (HeroStill.unmarked(url).url, pictureSpace)
    }
    return poster.map { ($0, posterSpace) }
  }

  private var isEnabled: Bool { isTrailerShowing || !candidates.isEmpty || poster != nil }

  var body: some View {
    Color.clear
      .contentShape(Rectangle())
      .onTapGesture(perform: press)
      .allowsHitTesting(isEnabled)
      .accessibilityElement()
      .accessibilityLabel(isTrailerShowing ? Text("Full Screen") : Text("Stills"))
      .accessibilityAddTraits(.isButton)
      .accessibilityAction(.default, press)
      .accessibilityIdentifier("piratic.hero.picture")
      .accessibilityHidden(!isEnabled)
      .imageGallery(isPresented: $isOpen, images: GalleryImage.pages(shown), index: $index,
                    title: title,
                    subtitle: shown.indices.contains(index) ? shown[index].source : nil,
                    transition: space ?? pictureSpace)
      .onChange(of: isOpen) { _, open in
        // The trailer would start, sound or not, behind the pictures.
        trailer.setActive(!open && phase.isHeroOnScreen)
      }
  }

  private func press() {
    if isTrailerShowing {
      // On the Mac the hero keeps AVKit's «playing in full screen» meanwhile.
      if !trailer.isExpanded { TrailerFullScreenPresenter.present(trailer) }
      return
    }
    guard !isOpen, !isOpening, let picture else { return }
    isOpening = true
    let images = StillImage.gallery(from: picture.url, servedFile: Artwork.servedFile(of: picture.url),
                                    backdrops: backdrops, stills: stills)
    let patience = Self.patience
    Task { @MainActor in
      // The flying copy is cut from the whole picture; the hero's own decode is its crop.
      await withTaskGroup(of: Void.self) { group in
        group.addTask { _ = try? await Artwork.image(for: picture.url) }
        group.addTask { try? await Task.sleep(for: patience) }
        await group.next()
        group.cancelAll()
      }
      isOpening = false
      // The trailer came on meanwhile: the picture it would fly out of is gone.
      guard !trailer.isShowing else { return }
      shown = images
      index = 0
      space = picture.space
      isOpen = true
    }
  }
}
#endif

/// The hero band: as tall as `aspect` makes it at its width, taller when the content needs
/// more — and the content is offered the band's full height, so its spacer still pushes
/// the synopsis and buttons to the bottom.
#if !os(tvOS)
/// With `TitlePageBackdropPreference` the hero's picture has no bottom edge: over its
/// lower part it fades out into the page's blurred copy of it (`MediaItemBlurredBackdrop`).
/// A mask, not a blur: nothing is blurred live over the still or the trailer. Off, the
/// picture is not masked at all.
struct HeroPictureDissolve: ViewModifier {
  let isOn: Bool

  func body(content: Content) -> some View {
    if isOn {
      content.mask {
        LinearGradient(stops: [
          .init(color: .black, location: 0),
          .init(color: .black, location: Self.fadeStart),
          .init(color: .black.opacity(0.35), location: Self.fadeStart + (1 - Self.fadeStart) * 0.6),
          .init(color: .clear, location: 1)
        ], startPoint: .top, endPoint: .bottom)
      }
    } else {
      content
    }
  }

  /// Where the fade begins, as a share of the hero's height: high enough that the
  /// picture's lower edge (a still's, or a trailer's frame) never reads as a line
  /// behind the words (Sasha, 2026-11-30).
  static let fadeStart: CGFloat = 0.4
}
#endif

#if !os(tvOS)
/// Pulled down past the top, the hero's picture grows from its bottom edge to fill what
/// the pull opens, as the Apple TV app's does (Sasha, 2026-11-30), instead of leaving
/// the page's background in a gap above it. A geometry effect read from the scroll
/// position each frame: nothing re-renders for it.
struct HeroOverscrollStretch: ViewModifier {
  func body(content: Content) -> some View {
    content.visualEffect { effect, proxy in
      let pull = max(0, proxy.frame(in: .scrollView(axis: .vertical)).minY)
      let height = max(proxy.size.height, 1)
      return effect.scaleEffect((height + pull) / height, anchor: .bottom)
    }
  }
}

/// The hero's clip: its own bounds at the sides and bottom, open upward, so the
/// pull-down stretch (`HeroOverscrollStretch`) is not cut at the hero's top.
struct HeroOverscrollClip: Shape {
  func path(in rect: CGRect) -> Path {
    Path(CGRect(x: rect.minX, y: rect.minY - rect.height * 3,
                width: rect.width, height: rect.height * 4))
  }
}
#endif

private struct HeroBandLayout: Layout {
  var aspect: CGFloat
  /// Instead of the aspect's height (a phone on its side: the screen's).
  var minHeight: CGFloat? = nil

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? subviews.first?.sizeThatFits(.unspecified).width ?? 0
    let natural = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
    return CGSize(width: width, height: max(natural, minHeight ?? width / aspect))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for subview in subviews {
      subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
  }

  // The band fills its width and lines up with nothing by its contents. The default
  // merges the subviews' guides, which lays the whole hero out again for every guide the
  // page's stacks ask about.
  func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                         subviews: Subviews, cache: inout ()) -> CGFloat? { nil }

  func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                         subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
}

/// The Apple TV app's weight between its lines: the facts, scores and playback lines a
/// step back from the synopsis, lightening what is behind them rather than covering it —
/// vibrancy over the picture (Sasha, 2026-11-09). Over the plain page, and with Increase
/// Contrast, the solid colour the line already has.
/// What the facts line says, as `heroTextArrival` compares it.
private struct FactsArrivalKey: Equatable {
  var blocks: [String]
  var status: TitleStatus?
  var ageRating: String?
}

extension View {
  /// The hero's words crossfade when `value` changes (`MediaItemHeroView.textArrival`) —
  /// also in the update that brings the details, which the model applies with animations
  /// disabled for everything else (the button row, the page below). The first frame
  /// never animates. tvOS keeps its own timing.
  @ViewBuilder
  func heroTextArrival(value: some Equatable) -> some View {
#if os(tvOS)
    self
#else
    transaction(value: value) { transaction in
      transaction.disablesAnimations = false
      transaction.animation = MediaItemHeroView.textArrival
    }
    // The line's place is its neighbours': they snap to a new layout in this update, and a
    // line gliding there alone ran over the synopsis («2026» on its first words as the
    // runtime line came in under it, iPad, 2026-12-24). Only what is inside animates.
    .geometryGroup()
#endif
  }

  /// A score in the hero's lines or a tile in «Рейтинги»: it fades in where it stands and
  /// takes a new place at once, while its own number still rolls. Animated, the way there led
  /// over its neighbours — most of all to and from `ScoresTwoLines`' parking 10 000 pt away,
  /// where a score goes for the one update in which it does not fit («66%» of TMDB, iPad,
  /// 2026-12-24). One that is gone leaves at once: its place is already another's.
  @ViewBuilder
  func heroScorePlace(value: some Equatable) -> some View {
#if os(tvOS)
    transition(.opacity)
#else
    heroTextArrival(value: value)
      .transaction { $0.animation = nil }
      .transition(.asymmetric(insertion: .opacity.animation(MediaItemHeroView.textArrival), removal: .identity))
#endif
  }

  /// The old words go out, then the new come in, whatever is drawn inside — for lines
  /// whose own views snap a change (the synopsis' paragraph turns animation off; the
  /// scores' marks and the status capsule popped under `heroTextArrival`, recorded on
  /// iPhone 17, 2026-12-01). Out before in, as the Apple TV app's banner swaps its
  /// words: overlapped, two scores rows of different widths ran their digits together.
  @ViewBuilder
  func heroTextCrossfade(value: some Hashable, alignment: Alignment = .center) -> some View {
#if os(tvOS)
    self
#else
    ZStack(alignment: alignment) {
      id(value)
        .transition(.asymmetric(
          insertion: .opacity.animation(.smooth(duration: 0.3).delay(0.12)),
          removal: .opacity.animation(.easeOut(duration: 0.12))
        ))
    }
    .heroTextArrival(value: value)
#endif
  }
}

/// Wraps a starring / director line at the people-column width: whole names, never a
/// tail «…» (Sasha, 2026-12-21: tvOS matches iPad and Mac).
struct HeroCreditLineWrapping: ViewModifier {
  func body(content: Content) -> some View {
    content
      .lineSpacing(MediaItemHeroView.creditLeading)
      .fixedSize(horizontal: false, vertical: true)
  }
}

struct HeroVibrantLabel: ViewModifier {
  var isOverArt: Bool
  @Environment(\.colorSchemeContrast) private var contrast

  /// One modifier chain whatever the state: an `if` here gave the label a new identity
  /// when the picture arrived, and in an animated update the old line faded out over
  /// the new one (2026-11-30).
  func body(content: Content) -> some View {
    let vibrant = isOverArt && contrast != .increased
    content
      .opacity(vibrant ? Self.opacity : 1)
      .blendMode(vibrant ? .plusLighter : .normal)
  }

  static let opacity: Double = 0.78
}

#if os(tvOS)
/// «Где смотреть» on Apple TV: the services as the page's own strip shows them — logo,
/// name, how it has the title — in the version picker's card over the hero, not the
/// system's action list (Sasha, 2026-12-16: that list sat on «Looking for services…» with
/// only Cancel, then named the services it could not open in a sentence). It reads the
/// page's offers as they are and fills in as they come; nothing is asked again here.
/// A service with an Apple TV app opens it; one without stays in the list, dimmed, with
/// why. Кинопаб first: its sign-in, or it plays once signed in.
private struct WhereToWatchDialog: ViewModifier {
  @Binding var isPresented: Bool
  let offers: [WatchOffer]?
  var feed: WhereToWatchFeed? = nil
  var playsInApp: ((WatchOffer) -> Bool)? = nil
  var playInApp: (WatchOffer) async -> Void = { _ in }
  var signIn: ((WatchOffer) -> WatchSignIn?)? = nil
  var kinoPubCatalogID: Int? = nil
  var kinoPubConnected = false
  var openKinoPub: (Int) -> Void = { _ in }
  var kinoPubCopy: () -> KinoPubCopyPlay? = { nil }
  /// The server row pressed. It plays once the cover is gone: a player pushed while the
  /// cover was still leaving got `onDisappear` at once, which ended its stream and left a
  /// spinner on black (2026-12-23).
  @State private var picked: WatchOffer?
  @State private var pickedKinoPub = false

  func body(content: Content) -> some View {
    content
      .fullScreenCover(isPresented: $isPresented, onDismiss: {
        if pickedKinoPub {
          pickedKinoPub = false
          guard let copy = kinoPubCopy() else { return }
          Task { copy.play(await copy.resolve()) }
          return
        }
        guard let offer = picked else { return }
        picked = nil
        Task { await playInApp(offer) }
      }) {
        WhereToWatchTVSheet(offers: offers, kinoPubCatalogID: kinoPubCatalogID,
                            kinoPubConnected: kinoPubConnected,
                            openKinoPub: { if kinoPubCopy() != nil { pickedKinoPub = true } else { openKinoPub($0) } },
                            servers: feed?.servers ?? [], serverLines: feed?.serverLines ?? [:],
                            lastSource: feed?.titleID.flatMap(VersionSourceMemory.last), playsInApp: playsInApp, signIn: signIn, pick: { picked = $0 })
          .presentationBackground(.clear)
          .pageColorScheme()
      }
  }
}

struct WhereToWatchTVSheet: View {
  let offers: [WatchOffer]?
  let kinoPubCatalogID: Int?
  let kinoPubConnected: Bool
  let openKinoPub: (Int) -> Void
  /// The viewer's Plex and Jellyfin servers that have it: these rows play here.
  var servers: [WatchOffer] = []
  /// What they have of it, in words, by offer id.
  var serverLines: [String: String] = [:]
  /// The source the title was last played from: first.
  var lastSource: String? = nil
  /// Whether a service's title plays in our player here (soap4.me connected), as on the page's
  /// row. Nil over Home, which has no page to play from: VK Видео and Rutube only open there.
  var playsInApp: ((WatchOffer) -> Bool)? = nil
  /// The account a service needs first (soap4.me, Filmix): its row signs in, the list stays
  /// and the row then plays.
  var signIn: ((WatchOffer) -> WatchSignIn?)? = nil
  var pick: (WatchOffer) -> Void = { _ in }

  @Environment(\.dismiss) private var dismiss
  @FocusState private var focusedID: String?
  /// Services whose app link opened nothing on this Apple TV: their rows say so.
  @State private var notOpened: Set<String> = []
  @State private var signingIn: WatchSignIn?

  private static let kinoPubID = "kinopub"

  private var country: String { WhereToWatchPreferences.country }
  /// Кинопаб's own row stands between these two.
  private var rows: [WatchOffer] {
    // Over Home there is no page to play a Lampac site from.
    let listed = (offers ?? []).filter { $0.kinds != [.site] && (!PlaybackResolver.isLampacSite($0) || playsInApp?($0) == true) }
    return SourceOrder.sorted(servers + listed, last: lastSource) { $0.provider.id }
  }
  private var rowsAbove: [WatchOffer] {
    guard kinoPubCatalogID != nil else { return [] }
    let kinoPub = SourceOrder.tier(Self.kinoPubID, last: lastSource)
    return rows.filter { SourceOrder.tier($0.provider.id, last: lastSource) < kinoPub }
  }
  private var rowsBelow: [WatchOffer] { Array(rows.dropFirst(rowsAbove.count)) }

  private func playsHere(_ offer: WatchOffer) -> Bool {
    if ServerSourceID(offer.provider.id) != nil { return true }
    guard let playsInApp else { return false }
    return WhereToWatchPreferences.onlineProviders.contains(offer.provider.id) || playsInApp(offer)
  }

  /// «В Пиратике» on a row that plays here, not on VK Видео in a build that can't ask it for a
  /// stream: that one opens VK Видео's own app.
  private func saysInApp(_ offer: WatchOffer) -> Bool {
    playsHere(offer) && PlaybackSources.of(offer.provider.id).playsInThisBuild
  }

  private func needsSignIn(_ offer: WatchOffer) -> Bool { signIn?(offer) != nil }

  private func caption(_ offer: WatchOffer, hasLink: Bool) -> Text {
    if needsSignIn(offer) {
      return Text(verbatim: "WatchOffer_InApp".localized + " · "
                  + "WatchOffer_SignInNeeded".localized.lowercased(with: .current))
    }
    if let line = serverLines[offer.provider.id] { return Text(verbatim: line) }
    if playsHere(offer) || hasLink {
      return Text(verbatim: saysInApp(offer)
        ? "WatchOffer_InApp".localized + " · " + WatchOfferText.line(offer).lowercased(with: .current)
        : WatchOfferText.line(offer, country: country))
    }
    return Text(verbatim: WatchOfferText.line(offer, country: country) + " · "
                + "WhereToWatch_NoTVApp".localized.lowercased(with: .current))
  }

  private static let closeID = "close"

  /// Nothing to press yet (still asked) or at all (nobody has it): a Close button, so
  /// focus is in the sheet — with focus left on Home its banner kept turning under it
  /// (2026-12-16) — and the remote has something to press.
  private var needsClose: Bool { kinoPubCatalogID == nil && rows.isEmpty }

  /// The first row that does something: focus starts there.
  private var firstID: String? {
    if let first = rowsAbove.first { return first.id }
    if kinoPubCatalogID != nil { return Self.kinoPubID }
    if needsClose { return Self.closeID }
    return rows.first { playsHere($0) || needsSignIn($0) || MediaItemHeroView.link(for: $0) != nil }?.id ?? rows.first?.id
  }

  /// Every focusable row, in paint order. Used to keep focus put while offers stream in.
  private var rowIDs: [String] {
    var ids = rowsAbove.map(\.id)
    if kinoPubCatalogID != nil { ids.append(Self.kinoPubID) }
    ids.append(contentsOf: rowsBelow.map(\.id))
    if needsClose { ids.append(Self.closeID) }
    return ids
  }

  var body: some View {
    TVMenuSheet(title: Text(verbatim: WhereToWatchPreferences.headerTitle(country)), rowCount: rowIDs.count) {
      list
    }
    .animation(.easeOut(duration: 0.25), value: rows.map(\.id))
    .defaultFocus($focusedID, TVListFocus.anchored(focusedID, in: rowIDs))
    .onAppear { if focusedID == nil { focusedID = firstID } }
    .onChange(of: rowIDs) { _, ids in
      // More providers arriving must not yank focus back to the first row.
      focusedID = TVListFocus.anchored(focusedID, in: ids)
    }
    .onExitCommand { dismiss() }
    .tvFullScreenForm(item: $signingIn) { WatchSignInForm(service: $0) }
  }

  @ViewBuilder
  private var list: some View {
    ForEach(rowsAbove) { offerRow($0) }
    if let kinoPubCatalogID {
      Button {
        dismiss()
        openKinoPub(kinoPubCatalogID)
      } label: {
        row(title: "KinoPub".localized,
            caption: Text(verbatim: "WatchOffer_InApp".localized + " · "
                          + (kinoPubConnected ? WatchOfferText.kind(.flatrate)
                             : "WatchOffer_SignInNeeded".localized).lowercased(with: .current))) {
          KinoPubAppIcon(size: TVMenuRowMark.side)
        }
      }
      .focused($focusedID, equals: Self.kinoPubID)
    }
    ForEach(rowsBelow) { offerRow($0) }
    if offers == nil {
      // Still asked: the page's own request, already under way.
      HStack(spacing: 16) {
        ProgressView()
        Text("MediaItem_WhereToWatchLooking")
          .font(TVMenuMetrics.lineFont)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, minHeight: TVMenuRowMark.side)
    } else if rows.isEmpty, kinoPubCatalogID == nil {
      Text(verbatim: String(format: "MediaItem_WhereToWatchNone".localized,
                            WhereToWatchPreferences.countryName(country)))
        .font(TVMenuMetrics.lineFont)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: TVMenuRowMark.side)
    }
    if needsClose {
      Button {
        dismiss()
      } label: {
        Text("Close")
          .font(TVMenuMetrics.nameFont)
          .frame(maxWidth: .infinity)
      }
      .focused($focusedID, equals: Self.closeID)
    }
  }

  private func offerRow(_ offer: WatchOffer) -> some View {
    let link = notOpened.contains(offer.id) ? nil : MediaItemHeroView.link(for: offer)
    let plays = playsHere(offer)
    var provider = offer.provider
    provider.viaLampac = provider.viaLampac || PlaybackResolver.playsThroughLampac(offer)
    return Button {
      if let service = signIn?(offer) {
        signingIn = service
        return
      }
      if plays {
        pick(offer)
        dismiss()
        return
      }
      // Its page may still be claimed by the service's app; if nothing opens, the list
      // stays, its row already says there is no app.
      Task {
        if await WatchServiceApp.open(offer) { dismiss() } else { notOpened.insert(offer.id) }
      }
    } label: {
      row(title: offer.provider.name,
          caption: caption(offer, hasLink: link != nil),
          quality: needsSignIn(offer) ? nil : offer.quality) {
        WatchProviderLogo(provider: provider, size: TVMenuRowMark.side)
      }
      .modifier(TVMenuRowDimming(isDimmed: link == nil && !plays && !needsSignIn(offer)))
    }
    .focused($focusedID, equals: offer.id)
  }

  /// `quality`: the lines it will open in here, as the mark «Выберите версию» draws.
  private func row<Logo: View>(title: String, caption: Text, quality: Int? = nil,
                               @ViewBuilder logo: () -> Logo) -> some View {
    HStack(alignment: .center, spacing: 20) {
      logo()
        .modifier(TVMenuRowMark())
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: title)
          .font(TVMenuMetrics.nameFont)
        HStack(spacing: MediaItemHeroView.metaSpacing) {
          caption
          if let quality {
            TitlePlaybackItems(facts: TitlePlaybackFacts(sourceQuality: TitlePlaybackFacts.mark(lines: quality),
                                                         captions: false))
          }
        }
        .font(TVMenuMetrics.lineFont)
        .foregroundStyle(.secondary)
      }
      .lineLimit(1)
      Spacer(minLength: 0)
    }
  }
}
#endif


/// The hero's «Новая папка» prompt.
private struct NewFolderAlert: ViewModifier {
  @Binding var isPresented: Bool
  @Binding var name: String
  var onCreate: (String) -> Void

  func body(content: Content) -> some View {
    content.alert("New Folder", isPresented: $isPresented) {
      TextField("Folder name", text: $name)
      Button("Create") {
        onCreate(name)
        name = ""
      }
      Button("Cancel", role: .cancel) { name = "" }
    }
  }
}

/// The title hero's scores on two lines, the second kept from the first frame: the
/// first subview gives a line's height, then the scores in order — each on the first
/// line while it fits, then on the second; what fits on neither goes past the trailing
/// edge, where the caller's clip hides it. When something would be left out, the
/// subview with the highest `ScoreDropPriority` goes instead, until the rest fit.
/// Where a view sits in the hero's band, and the band's size.
struct HeroArtPlace: Equatable {
  var frame: CGRect = .zero
  var canvas: CGSize = .zero
  /// The hero's band, as a coordinate space, for the caption to place itself in.
  static let space = "heroArtCanvas"
}

/// The caption under the logo: light ink with a dark shadow, or dark ink without one over
/// a light picture. Reports where it sits in the hero (`HeroArtPlace`) — after layout,
/// once per change (the band's own space: scrolling the page does not move it).
struct HeroCaptionInk: ViewModifier {
  let onLightArt: Bool
  let lightInk: Color
  let shadowOpacity: Double
  /// Light ink as the facts line draws it (`HeroVibrantLabel`): no shadow, blended with
  /// the picture. Dark ink over light art stays plain — plus-lighter would wash it out.
  var vibrant = false
  let onPlace: (HeroArtPlace) -> Void
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.isHeroFlightCopy) private var isHeroFlightCopy

  func body(content: Content) -> some View {
    let blends = vibrant && !onLightArt && contrast != .increased
    content
      .foregroundStyle(onLightArt ? Color.black.opacity(SecondaryLabelMetrics.metaOpacity) : lightInk)
      .shadow(color: .black.opacity(onLightArt || blends ? 0 : shadowOpacity), radius: 8, x: 0, y: 2)
      .modifier(HeroVibrantLabel(isOverArt: vibrant && !onLightArt))
      .animation(.easeOut(duration: 0.25), value: onLightArt)
      .onGeometryChange(for: HeroArtPlace.self) { proxy in
        guard let canvas = proxy.bounds(of: .named(HeroArtPlace.space)) else { return HeroArtPlace() }
        return HeroArtPlace(frame: proxy.frame(in: .named(HeroArtPlace.space)).integral,
                            canvas: canvas.size)
      } action: { place in
        // The copy flying in from the banner is not where the caption rests.
        if !isHeroFlightCopy { onPlace(place) }
      }
  }
}

/// The scores lines' clip, for what fits on neither line (`ScoresTwoLines` lays it out
/// 10 000 pt past the trailing edge). Its own box grown by its size on every side, so a
/// hovered mark's name is never cut: «Rotten Tomatoes: зрители» over the first mark ran
/// past the column's leading edge and lost its start (Sasha, 2026-12-06).
private struct ScoresClipShape: Shape {
  func path(in rect: CGRect) -> Path {
    Path(rect.insetBy(dx: -rect.width, dy: -rect.height))
  }
}

private struct ScoresTwoLines: Layout {
  var spacing: CGFloat
  var lineSpacing: CGFloat
  var centers = false
  /// A probe: no height at all when a score would be left out.
  var reportsOverflow = false
  /// Two lines beside the people, one closing the playback line.
  var lineCount = 2

  fileprivate struct Plan {
    var lineHeight: CGFloat = 0
    var lines: [[(index: Int, size: CGSize)]] = [[], []]
    var hidden: [Int] = []
    /// The «ВСЕ» while nothing is left out: not shown, and not an overflow.
    var parked: [Int] = []
  }

  /// What the plan reads of a subview, read once: the drop loop tries line after line, and
  /// asking the subviews each time was the largest part of our own work in the pass that
  /// opens a title page (154 of 2570 ms over eight opens, 2026-12-27).
  fileprivate struct Mark {
    let size: CGSize
    let onSecondLine: Bool
    let dropPriority: Double?
  }

  struct Cache {
    fileprivate var marks: [Mark]?
    fileprivate var plans: [CGFloat: Plan] = [:]
  }

  func makeCache(subviews: Subviews) -> Cache { Cache() }

  func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

  private func plan(_ subviews: Subviews, width: CGFloat, cache: inout Cache) -> Plan {
    if let known = cache.plans[width] { return known }
    let marks = cache.marks ?? subviews.map {
      Mark(size: $0.sizeThatFits(.unspecified), onSecondLine: $0[ScoreOnSecondLine.self],
           dropPriority: $0[ScoreDropPriority.self])
    }
    cache.marks = marks
    let plan = plan(marks, width: width)
    cache.plans[width] = plan
    return plan
  }

  /// Without the «ВСЕ» first; only when something is left out does it come, and then
  /// it keeps its place (Sasha, 2026-12-02: «когда действительно не все»).
  private func plan(_ marks: [Mark], width: CGFloat) -> Plan {
    let indicators = Set(marks.indices.dropFirst().filter { marks[$0].onSecondLine })
    var plan = dropping(marks, width: width, skipping: indicators)
    if plan.hidden.isEmpty || indicators.isEmpty {
      plan.parked = Array(indicators)
      return plan
    }
    plan = dropping(marks, width: width, skipping: [])
    return plan
  }

  private func dropping(_ marks: [Mark], width: CGFloat, skipping: Set<Int>) -> Plan {
    var dropped: [Int] = []
    var plan = greedy(marks, width: width, skipping: skipping)
    while !plan.hidden.isEmpty {
      let candidates = marks.indices.dropFirst().filter {
        !skipping.contains($0) && !dropped.contains($0) && marks[$0].dropPriority != nil
      }
      guard let next = candidates.max(by: {
        (marks[$0].dropPriority ?? 0, $0) < (marks[$1].dropPriority ?? 0, $1)
      }) else { break }
      dropped.append(next)
      plan = greedy(marks, width: width, skipping: skipping.union(dropped))
    }
    plan.hidden += dropped
    return plan
  }

  private func greedy(_ marks: [Mark], width: CGFloat, skipping: Set<Int>) -> Plan {
    var plan = Plan()
    guard let strut = marks.first else { return plan }
    plan.lineHeight = strut.size.height
    var line = 0
    var x: CGFloat = 0
    for index in marks.indices.dropFirst() where !skipping.contains(index) {
      let size = marks[index].size
      // Only what is there from the first frame (IMDb, Kinopoisk, the views): the «ВСЕ»
      // capsule and the later marks are taller, and the lines grew when they came,
      // moving the people above (Sasha, 2026-12-02: «прыгает из-за все»).
      if !marks[index].onSecondLine, marks[index].dropPriority == nil {
        plan.lineHeight = max(plan.lineHeight, size.height)
      }
      if lineCount > 1, marks[index].onSecondLine, line == 0 {
        line = 1
        x = 0
      }
      while line < lineCount {
        let needed = (plan.lines[line].isEmpty ? 0 : spacing) + size.width
        if x + needed <= width || plan.lines[line].isEmpty && line == 0 {
          plan.lines[line].append((index, size))
          x += needed
          break
        }
        line += 1
        x = 0
      }
      if line >= lineCount { plan.hidden.append(index) }
    }
    return plan
  }

  private func lineWidth(_ line: [(index: Int, size: CGSize)]) -> CGFloat {
    line.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max(line.count - 1, 0))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
    let width = proposal.width ?? .infinity
    let plan = plan(subviews, width: width, cache: &cache)
    let widest = plan.lines.map(lineWidth).max() ?? 0
    if reportsOverflow, !plan.hidden.isEmpty { return CGSize(width: proposal.width ?? widest, height: 0) }
    // One line closing the playback line: only as wide as what it shows.
    if lineCount == 1 { return CGSize(width: widest, height: plan.lineHeight) }
    return CGSize(width: proposal.width ?? widest, height: plan.lineHeight * 2 + lineSpacing)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
    let plan = plan(subviews, width: bounds.width, cache: &cache)
    if let strut = subviews.first {
      strut.place(at: bounds.origin, proposal: .unspecified)
    }
    for (number, line) in plan.lines.enumerated() {
      var x = bounds.minX + (centers ? (bounds.width - lineWidth(line)) / 2 : 0)
      let midY = bounds.minY + plan.lineHeight / 2 + CGFloat(number) * (plan.lineHeight + lineSpacing)
      for (index, size) in line {
        subviews[index].place(at: CGPoint(x: x, y: midY), anchor: .leading, proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
    }
    for index in plan.hidden + plan.parked {
      subviews[index].place(at: CGPoint(x: bounds.maxX + 10_000, y: bounds.minY), anchor: .topLeading,
                            proposal: .unspecified)
    }
  }
}

/// The shown scores run at the leading edge, and a hidden probe behind it offered the whole
/// width the run was offered (`playbackScoresRun`). It takes that width itself — it closes
/// the playback line, so nothing comes after it — so its bounds are what the probe is given.
private struct ProbedRun: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let run = subviews.first?.sizeThatFits(proposal) ?? .zero
    guard let width = proposal.width, width.isFinite else { return run }
    return CGSize(width: max(width, 0), height: run.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let run = subviews.first else { return }
    let offered = ProposedViewSize(width: bounds.width, height: nil)
    run.place(at: bounds.origin, proposal: ProposedViewSize(run.sizeThatFits(offered)))
    for probe in subviews.dropFirst() {
      probe.place(at: bounds.origin, proposal: offered)
    }
  }
}

/// Which of the title hero's scores leaves first when they do not all fit
/// (`ScoresTwoLines`); `nil` never leaves.
private struct ScoreDropPriority: LayoutValueKey {
  static let defaultValue: Double? = nil
}

#if !os(tvOS)
/// The hero's «Все» (it was the count, «323K»): drawn as the synopsis' «ЕЩЁ» — semibold, the text colour, its
/// capsule — and lighter under the pointer (Sasha, 2026-12-01).
private struct HeroRatingsBadge: View {
  let total: Int
  let font: Font
  let action: () -> Void
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      // «Все», not the count: the count kept changing as sources came (Sasha, 2026-12-01).
      Text("Scores.all")
        .textCase(.uppercase)
        .font(font.weight(.semibold))
        .foregroundStyle(Color.Piratic.text)
        .lineLimit(1)
        .padding(.horizontal, MediaItemPlotView.moreInsetH)
        .padding(.vertical, MediaItemPlotView.moreInsetV)
        .background {
          Capsule().fill(Color.Piratic.text.opacity(fillOpacity))
        }
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .fixedSize()
#if !os(tvOS)
    .onHover { isHovered = $0 }
#endif
    .animation(.easeOut(duration: 0.15), value: isHovered)
    .help("\("MediaItem_RatingsAndReviews".localized) · \(CompactCountFormat.string(total))")
    .accessibilityLabel(Text(verbatim: "\("MediaItem_RatingsAndReviews".localized), \(total.formatted())"))
  }

  /// `MediaItemPlotView.moreCapsuleFill`, a step up while hovered.
  private var fillOpacity: Double {
    let rest = contrast == .increased ? 0.35 : 0.2
    return isHovered ? rest + 0.15 : rest
  }
}
#endif

/// `ScoresTwoLines`' «ВСЕ»: shown only when a score is left out, never on the first of
/// two lines.
private struct ScoreOnSecondLine: LayoutValueKey {
  static let defaultValue = false
}

/// The hero's download circle, reading its ring from `DownloadsCenter` itself. The page
/// learns of a download only when one starts or ends (the mp4 manager publishes its list,
/// not the progress inside it), so on a Mac the ring stood still at its first value; and
/// republishing the whole page four times a second for it would redraw the hero. This
/// small view is the only thing the progress redraws. A paused download shows the
/// down arrow that continues it, in the ring where it stopped.
private struct HeroDownloadLabel: View {
  let appearance: MediaActionAppearance
  let mediaItem: MediaItem
  @ObservedObject private var center = AppContext.shared.downloadsCenter

  var body: some View {
    MediaActionLabel(live)
  }

  private var live: MediaActionAppearance {
    guard appearance.circularProgress != nil, let activity else { return appearance }
    var live = appearance
    live.circularProgress = activity.progress
    if !activity.isActive {
      live.systemImage = "arrow.down"
      live.accessibilityLabel = String(localized: "Resume Download")
    }
    return live
  }

  private var activity: DownloadActivity? {
    let video: Int?
    let season: Int?
    if let (s, e) = mediaItem.primaryEpisode {
      video = e.number
      season = s.number
    } else {
      video = mediaItem.primaryVideo?.number
      season = nil
    }
    return center.activities.first {
      $0.meta.id == mediaItem.id && $0.meta.metadata.video == video && $0.meta.metadata.season == season
    }
  }
}

/// The phone's scores line as one button to the ratings page; the line as it was when
/// there is no page to open (a title not out yet).
private struct HeroOpensRatings: ViewModifier {
  let action: (() -> Void)?

  func body(content: Content) -> some View {
#if os(tvOS)
    content
#else
    if let action {
      Button(action: action) { content.contentShape(Rectangle()) }
        .buttonStyle(.plain)
        .accessibilityHint(Text("MediaItem_RatingsAndReviews"))
    } else {
      content
    }
#endif
  }
}

/// The logo and the lines under it (the other name, country, the facts) open the title's
/// Info, as the synopsis' «ЕЩЁ» does (Sasha, 2026-12-06). A plain button over the words:
/// nothing changes at rest, they dim while pressed, VoiceOver reads them as one button.
/// Not on tvOS: there the synopsis is the focus stop that opens it, and a logo that took
/// focus would sit between it and Play.
private struct HeroOpensInfo: ViewModifier {
  let action: () -> Void

  func body(content: Content) -> some View {
#if os(tvOS)
    content
#else
    // Always the button, synopsis or not: switching the wrapper when the details land
    // would rebuild the logo slot and replay its reveal. `.plain`: no tint on the words,
    // the system's own dim while pressed.
    Button(action: action) { content.contentShape(Rectangle()) }
      .buttonStyle(.plain)
      .accessibilityHint(Text("Information"))
#endif
  }
}

/// The size the title page's hero last decoded its backdrop at (`.fillTop`), so a card's
/// prefetch (`TitlePagePrefetch`) decodes the next title's at the same size — the very
/// memory-cache entry the hero asks for, and the page opens on its picture. Nil before the
/// first title page of the session: the prefetch then warms the bytes only.
@MainActor
enum TitleHeroDecode {
  static var size: CGSize?
}

/// A one-shot ask from Home's guest banner: its «Смотреть» opens the title page with the
/// page's own «Смотреть» sheet up (the services, and the sources that play here, where
/// Кинопаб and soap4.me connect). Set just before the push, taken by the page's button.
@MainActor
enum WhereToWatchAutoOpen {
  private static var pendingItemID: Int?

  static func request(itemID: Int) { pendingItemID = itemID }

  /// True once, for the title that was asked for.
  static func take(itemID: Int) -> Bool {
    guard pendingItemID == itemID else { return false }
    pendingItemID = nil
    return true
  }
}

extension MediaItem {
  /// Started — an episode watched or one in progress — and not finished: the page speaks of
  /// the episode Play opens («10 серия: …»), not of the series.
  var isSeriesUnderWay: Bool {
    guard playbackAction != .playAgain else { return false }
    if case .resume = playbackButtonContent { return true }
    return (seasons ?? []).contains { season in
      season.episodes.contains { $0.watched > 0 || $0.watching.time > 0 }
    }
  }
}
