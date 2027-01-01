//
//  HeroVideo.swift
//  PiraticUI
//
//  A hero's trailer as this package sees it: which title's video is up, on which
//  `AVPlayer`, and the bare layer that draws it. The app owns the one player and decides
//  what plays (`HomeHeroTrailer`, `TrailerPreviewModel`); the hero only says which title
//  is settled and visible, and draws the video over that title's picture while it plays.
//

import AVFoundation
#if os(macOS)
import AppKit
import AVKit
#endif
import SwiftUI

/// The video a hero shows over a title's picture.
public struct HeroVideoPlayback: Equatable {
  public let cardID: Int
  public let player: AVPlayer

  public init(cardID: Int, player: AVPlayer) {
    self.cardID = cardID
    self.player = player
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.cardID == rhs.cardID && lhs.player === rhs.player
  }
}

/// What plays behind the Home hero (`HomeHeroCarousel`). An `@Observable` class in the
/// app: the carousel reads `playing` in its body, so only a trailer starting or ending
/// redraws it.
@MainActor
public protocol HeroVideoSource: AnyObject {
  /// The title whose video is ready and playing now, nil while the picture shows.
  var playing: HeroVideoPlayback? { get }
  /// The video whose view stays in the hero, on its last frame while `playing` is nil: a
  /// trailer paused because the hero scrolled away goes on in the same view. The picture
  /// comes back only when the trailer ends (Sasha, 2027-01-01).
  var mounted: HeroVideoPlayback? { get }
  /// The title whose video is on its way or playing: the hero does not turn away from it
  /// meanwhile, as the Apple TV app's banner waits for its preview. The source lets go
  /// of a video that takes too long to come.
  var holdingID: Int? { get }
  /// The hero asks for a video now: it is on screen and settled. A rail's trailer waits
  /// meanwhile, the app has one trailer player (`RailTrailerTracking`).
  var isWanted: Bool { get }
  /// The title the hero would play: settled (no turn running), its picture presented,
  /// the hero on screen in a page someone is looking at. Nil whenever it must not play.
  func want(_ cardID: Int?)
  /// Same as `want(_:)`, with why — overlay vs scroll vs a push vs a slide turn.
  func want(_ cardID: Int?, reason: AmbientTrailerWantReason)
  /// The hero's layer has a frame of `player` on screen, or no longer has.
  func noteFrameShown(_ shown: Bool, of player: AVPlayer)
}

public extension HeroVideoSource {
  var mounted: HeroVideoPlayback? { playing }

  func noteFrameShown(_ shown: Bool, of player: AVPlayer) {}

  func want(_ cardID: Int?, reason: AmbientTrailerWantReason) {
    want(cardID)
  }
}

public extension EnvironmentValues {
  /// The Home hero's trailer, set by the page that owns it; nil = pictures only.
  @Entry var heroVideo: (any HeroVideoSource)? = nil
}

/// The trailer as a bare `AVPlayerLayer`. `VideoPlayer` brings the transport UI and
/// its own focus behaviour along, and fits the video inside the frame — behind a
/// title it has to fill the hero and stay out of the way instead.
public struct TrailerVideoLayer {
  let player: AVPlayer
  var gravity: AVLayerVideoGravity
  var coveredLeading: CGFloat
  /// Paused, its frame staying on screen. A view made resting is a seen trailer coming
  /// back with its hero: it shows the frame at once, no fade over the still.
  var isResting: Bool
  var onShowing: (@MainActor (Bool) -> Void)?

  /// `coveredLeading`: how much of the box's leading side lies under the iPad's sidebar
  /// (`PageMargins.leadingOverlay`); the video fills and centres on the rest
  /// (`HeroVideoBox`).
  ///
  /// `onShowing`: whether a frame of the video is actually on screen — drawn
  /// (`isReadyForDisplay`) and past the letterbox wait — reported on the main queue each
  /// time it changes, and once on the first update. What the video replaces (a still, a
  /// poster) goes only then: hidden on the model's readiness alone, it left an empty
  /// background for a moment before the first frame (2026-12-14).
  public init(player: AVPlayer, gravity: AVLayerVideoGravity = .resizeAspectFill,
              coveredLeading: CGFloat = 0, isResting: Bool = false,
              onShowing: (@MainActor (Bool) -> Void)? = nil) {
    self.player = player
    self.gravity = gravity
    self.coveredLeading = coveredLeading
    self.isResting = isResting
    self.onShowing = onShowing
  }
}

/// Where a hero's video goes when the iPad's sidebar lies over the hero's leading side.
/// Filling the whole hero, sidebar included, it was scaled up for room nobody sees and
/// centred half a sidebar left of the visible part (Sasha, 2026-12-22). It fills the
/// visible part instead, centred there; what that crops off its sides runs on under the
/// sidebar's glass, and the title's still shows there past the video's own edge.
enum HeroVideoBox {
  /// `picture`: the video's picture size, zero while unknown (the visible part alone).
  static func frame(in size: CGSize, coveredLeading: CGFloat, picture: CGSize) -> CGRect {
    let visible = size.width - coveredLeading
    guard coveredLeading > 0, visible > 0 else { return CGRect(origin: .zero, size: size) }
    // As wide as the picture is at the scale that fills the visible part — never wider,
    // which would scale it up again — and no further than the hero's own leading edge.
    let filled = picture.height > 0 ? size.height * picture.width / picture.height : 0
    let width = min(max(filled, visible), visible + coveredLeading * 2)
    return CGRect(x: coveredLeading + (visible - width) / 2, y: 0, width: width, height: size.height)
  }

  /// Where the video's leading edge fades in, as shares of the hero's width: from its own
  /// edge to the sidebar's, all of it under the glass. Nil when the edge is not there —
  /// no sidebar, a video reaching the hero's edge, or one starting at the sidebar's.
  static func edgeFade(video: CGRect, width: CGFloat,
                       coveredLeading: CGFloat) -> (clear: CGFloat, opaque: CGFloat)? {
    guard coveredLeading > 0, width > coveredLeading,
          video.minX > 0, coveredLeading - video.minX > 2 else { return nil }
    return (video.minX / width, coveredLeading / width)
  }
}

/// Reports a host's «a frame is on screen» only when it changes, a turn later so a
/// SwiftUI state set from it never lands inside a view update.
@MainActor
final class TrailerShowingReporter {
  var onShowing: (@MainActor (Bool) -> Void)?
  private var last: Bool?

  /// Another player on the same view: whatever it shows is news.
  func reset() { last = nil }

  func report(_ showing: Bool) {
    guard let onShowing, showing != last else { return }
    last = showing
    DispatchQueue.main.async { onShowing(showing) }
  }
}

#if os(macOS)
extension TrailerVideoLayer: NSViewRepresentable {
  public func makeNSView(context: Context) -> TrailerCropHostView {
    TrailerCropHostView(video: TrailerLayerHostView(player: player, gravity: gravity),
                        player: player, gravity: gravity, isResting: isResting)
  }

  public func updateNSView(_ view: TrailerCropHostView, context: Context) {
    if view.video.player !== player {
      view.showing.reset()
      view.video.player = player
    }
    if view.video.videoGravity != gravity { view.video.videoGravity = gravity }
    view.update(player: player, gravity: gravity)
    view.coveredLeading = coveredLeading
    if view.isResting != isResting { view.isResting = isResting }
    view.showing.onShowing = onShowing
    view.reportShowing()
  }
}

/// The hero's box around the video: clips it, and frames it so the picture without its
/// burned-in bars fills the box (`TrailerLetterboxDetector`). Hidden until the bars are
/// known, so the video never comes in letterboxed and then jumps.
public final class TrailerCropHostView: NSView {
  private(set) var video: TrailerLayerHostView
  private let crop = TrailerCropState()
  let showing = TrailerShowingReporter()
  var coveredLeading: CGFloat = 0 {
    didSet { if coveredLeading != oldValue { needsLayout = true } }
  }
  /// The trailer is paused. The view stays, showing its frame: making an `AVPlayerView`
  /// and attaching the player took most of a 70 ms frame each time the banner scrolled back
  /// (2026-12-31), and faded to the still it drew the eye while the banner was in sight
  /// (Sasha, 2027-01-01).
  var isResting: Bool {
    didSet { video.isResting = isResting }
  }
  /// The view AVKit gave back after its full screen, kept on top until its fresh
  /// replacement draws a frame.
  private var returned: TrailerLayerHostView?
  private var swapTimer: Timer?

  init(video: TrailerLayerHostView, player: AVPlayer, gravity: AVLayerVideoGravity,
       isResting: Bool = false) {
    self.video = video
    self.isResting = isResting
    super.init(frame: .zero)
    video.isResting = isResting
    video.fadesIn = !isResting
    wantsLayer = true
    clipsToBounds = true
    layer?.masksToBounds = true
    addSubview(video)
    watchFullScreen(of: video)
    video.onReadyForDisplay = { [weak self] in self?.reportShowing() }
    crop.onChange = { [weak self] animated in self?.apply(animated: animated) }
    crop.update(player: player, gravity: gravity)
  }

  isolated deinit {
    swapTimer?.invalidate()
  }

  private func watchFullScreen(of view: TrailerLayerHostView) {
    view.onReturnFromFullScreen = { [weak self, weak view] in
      guard let self, let view else { return }
      self.replace(view)
    }
  }

  /// A fresh `AVPlayerView` for the one AVKit hands back from its full screen. Switched
  /// from `.floating` to `.none` on the way out, the old one kept an empty, shrunken
  /// glass platter of its floating controls over the banner (Sasha, 2026-12-10, «будто
  /// контрол уменьшенный и его блюрнутый фон»). One that never had controls has none
  /// left; the old one stays on top until the new one shows a frame, so nothing blinks.
  private func replace(_ old: TrailerLayerHostView) {
    guard old === video, let player = old.player else { return }
    let fresh = TrailerLayerHostView(player: player, gravity: old.videoGravity)
    fresh.frame = old.frame
    fresh.isResting = isResting
    dropReturned()
    returned = old
    video = fresh
    addSubview(fresh, positioned: .below, relativeTo: old.superview === self ? old : nil)
    watchFullScreen(of: fresh)
    fresh.onReadyForDisplay = { [weak self] in self?.reportShowing() }
    needsLayout = true
    swapTimer?.invalidate()
    let started = Date()
    let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self,
              self.video.isReadyForDisplay || Date().timeIntervalSince(started) > 2 else { return }
        self.swapTimer?.invalidate()
        self.swapTimer = nil
        self.dropReturned()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    swapTimer = timer
  }

  private func dropReturned() {
    guard let returned else { return }
    self.returned = nil
    returned.onReturnFromFullScreen = nil
    returned.removeFromSuperview()
    returned.player = nil
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override var isFlipped: Bool { true }

  // Clicks go to whatever is under the video in the hero.
  public override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func update(player: AVPlayer, gravity: AVLayerVideoGravity) {
    crop.update(player: player, gravity: gravity)
  }

  /// Only the fade is animated. The video's frame never is: grown from the empty frame
  /// it starts with (or moved to the crop) under an animation, it flew in from a corner,
  /// cut, over the still (Sasha, 2026-12-09).
  /// A frame on screen: the video (or AVKit's view still on top after full screen) has
  /// drawn one, and the crop shows it.
  func reportShowing() {
    let drawn = video.isReadyForDisplay || returned?.isReadyForDisplay == true
    showing.report(crop.isShown && drawn)
  }

  private func apply(animated: Bool) {
    layoutVideo()
    reportShowing()
    fade(over: animated ? 0.25 : 0)
  }

  private func fade(over duration: TimeInterval) {
    NSAnimationContext.runAnimationGroup { context in
      context.duration = duration
      animator().alphaValue = crop.isShown ? 1 : 0
    }
  }

  public override func layout() {
    super.layout()
    layoutVideo()
  }

  /// AVKit puts the view back here after its full screen.
  public override func didAddSubview(_ subview: NSView) {
    super.didAddSubview(subview)
    // One already replaced, handed back late: never shown again.
    if let stale = subview as? TrailerLayerHostView, stale !== video, stale !== returned {
      DispatchQueue.main.async { [weak stale] in
        stale?.removeFromSuperview()
        stale?.player = nil
      }
    }
    needsLayout = true
  }

  private func layoutVideo() {
    let frame = crop.videoFrame(in: bounds.size, coveredLeading: coveredLeading)
    // Away in AVKit's full screen: its frame is AVKit's.
    for view in [video, returned].compactMap({ $0 })
    where view.superview === self && view.frame != frame {
      // Outside whatever animation the layout pass runs in (SwiftUI's, AppKit's implicit).
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        context.allowsImplicitAnimation = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.frame = frame
        CATransaction.commit()
      }
    }
  }
}

/// The Mac hero's video is the system's own `AVPlayerView`, controls off, so expanding it
/// is AVKit's full screen from the very view the hero shows (`HeroVideoFullScreen`): the
/// hero keeps AVKit's «playing in full screen» placeholder meanwhile, exactly what the
/// Apple TV app's banner does (Sasha, 2026-12-02). In full screen it has the system's
/// floating controls; back in the hero none.
///
/// Transparent until it has a frame (`isReadyForDisplay`): the trailer's item can be
/// ready a couple of frames before the view has drawn one, which showed as black.
///
/// Readiness is read on a timer, never through KVO: `AVPlayerView.isReadyForDisplay` is a
/// dependent key, so observing it makes AVKit register on its inner `AVPlayerLayer`'s
/// `readyForDisplay`, and that registration is not taken down when the observation is
/// invalidated. The one hero player outlives this view and keeps the layer alive past it;
/// when the layer finally went, at the next Core Animation commit, it still had the
/// observer and the app aborted («AVPlayerLayer was deallocated while key value observers
/// were still registered», TestFlight 124 on macOS 27.0, reproduced on 27.3, 2026-12-07).
public final class TrailerLayerHostView: AVPlayerView, @preconcurrency AVPlayerViewDelegate {

  /// Called as AVKit's full screen begins and after it has ended.
  var onFullScreen: ((Bool) -> Void)?
  /// The hero's box, once AVKit has put this view back after its full screen.
  var onReturnFromFullScreen: (() -> Void)?
  /// `isReadyForDisplay` as the timer reads it (each read; the box keeps only changes).
  var onReadyForDisplay: (() -> Void)?
  /// Reads `isReadyForDisplay` while the view is in a window: quickly until the first
  /// frame, then slowly to notice it going back (another trailer on the player).
  /// Invalidated in `deinit`, which is nonisolated.
  nonisolated(unsafe) private var readyTimer: Timer?
  private var readyTimerFast = false
  /// Paused: once its frame is drawn, nothing to read until it goes on.
  var isResting = false {
    didSet { if isResting != oldValue { watchReadiness() } }
  }
  /// False until the first frame of a view made for a trailer already seen.
  var fadesIn = true

  init(player: AVPlayer, gravity: AVLayerVideoGravity) {
    super.init(frame: .zero)
    self.player = player
    videoGravity = gravity
    controlsStyle = .none
    allowsPictureInPicturePlayback = false
    updatesNowPlayingInfoCenter = false
    showsFullScreenToggleButton = false
    // Live Text over a paused trailer: the view takes no clicks, so its buttons are of no
    // use, and laying them out logs conflicting constraints (`VKCActionInfoView`).
    allowsVideoFrameAnalysis = false
    delegate = self
    alphaValue = isReadyForDisplay ? 1 : 0
    HeroVideoFullScreen.register(self)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override var player: AVPlayer? {
    didSet { watchReadiness() }
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    watchReadiness()
  }

  /// Fast (30 Hz) until the first frame so the fade starts right away, then 4 Hz; off
  /// while the view is out of a window. `.common` so it keeps running during a scroll.
  private func watchReadiness() {
    showWhenReady()
    guard window != nil, player != nil, !isResting || !isReadyForDisplay else {
      readyTimer?.invalidate()
      readyTimer = nil
      return
    }
    let fast = !isReadyForDisplay
    guard readyTimer == nil || readyTimerFast != fast else { return }
    readyTimer?.invalidate()
    readyTimerFast = fast
    let timer = Timer(timeInterval: fast ? 1.0 / 30 : 0.25, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.watchReadiness() }
    }
    RunLoop.main.add(timer, forMode: .common)
    readyTimer = timer
  }

  private func showWhenReady() {
    onReadyForDisplay?()
    let target: CGFloat = isReadyForDisplay ? 1 : 0
    guard alphaValue != target else { return }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = target == 1 && fadesIn && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ? AmbientTrailerChrome.fadeInDuration : 0
      animator().alphaValue = target
    }
    if target == 1 { fadesIn = true }
  }

  // Clicks go to whatever is under the video in the hero (its tap to open the title).
  public override func hitTest(_ point: NSPoint) -> NSView? { nil }

  public func playerViewWillEnterFullScreen(_ playerView: AVPlayerView) {
    controlsStyle = .floating
    onFullScreen?(true)
  }

  public func playerViewDidExitFullScreen(_ playerView: AVPlayerView) {
    controlsStyle = .none
    let onFullScreen = self.onFullScreen
    self.onFullScreen = nil
    onFullScreen?(false)
    // AVKit puts the view back into the hero around this call: replaced a turn later,
    // once it is there.
    DispatchQueue.main.async { [weak self] in self?.onReturnFromFullScreen?() }
  }

  deinit {
    readyTimer?.invalidate()
  }
}

/// Expand on the Mac: the hero's own `AVPlayerView` for that player goes full screen.
@MainActor
public enum HeroVideoFullScreen {
  private static let views = NSHashTable<TrailerLayerHostView>.weakObjects()

  static func register(_ view: TrailerLayerHostView) {
    views.add(view)
  }

  /// Full screen from the on-screen hero view showing `player`; false when none is.
  /// `onChange(true)` as it begins, `onChange(false)` once it has ended.
  @discardableResult
  public static func enter(player: AVPlayer, onChange: @escaping (Bool) -> Void) -> Bool {
    guard let view = views.allObjects.first(where: {
      $0.player === player && $0.window?.isVisible == true
    }) else { return false }
    // Adapter: AVPlayerView has no public way to go full screen from code — only the
    // full-screen button in its own controls, which the hero hides. `enterFullScreen:` is
    // the action that button sends (AVPlayerView, macOS 27.3 SDK; not in the header).
    // Without it, expand does nothing and the caller falls back.
    let enter = NSSelectorFromString("enterFullScreen:")
    guard view.responds(to: enter) else { return false }
    view.onFullScreen = onChange
    view.perform(enter, with: nil)
    return true
  }
}
#else
extension TrailerVideoLayer: UIViewRepresentable {
  public func makeUIView(context: Context) -> TrailerCropHostView {
    TrailerCropHostView(video: TrailerLayerHostView(player: player, gravity: gravity),
                        player: player, gravity: gravity, isResting: isResting)
  }

  public func updateUIView(_ view: TrailerCropHostView, context: Context) {
    let video = view.video
    if video.playerLayer.player !== player {
      view.showing.reset()
      video.playerLayer.player = player
    }
    if video.playerLayer.videoGravity != gravity { video.playerLayer.videoGravity = gravity }
    view.update(player: player, gravity: gravity)
    view.coveredLeading = coveredLeading
    view.showing.onShowing = onShowing
    view.reportShowing()
  }
}

/// The hero's box around the video: clips it, and frames it so the picture without its
/// burned-in bars fills the box (`TrailerLetterboxDetector`). Hidden until the bars are
/// known, so the video never comes in letterboxed and then jumps.
public final class TrailerCropHostView: UIView {
  let video: TrailerLayerHostView
  private let crop = TrailerCropState()
  let showing = TrailerShowingReporter()
  var coveredLeading: CGFloat = 0 {
    didSet { if coveredLeading != oldValue { setNeedsLayout() } }
  }

  init(video: TrailerLayerHostView, player: AVPlayer, gravity: AVLayerVideoGravity,
       isResting: Bool = false) {
    self.video = video
    super.init(frame: .zero)
    video.readiness.fadesIn = !isResting
    clipsToBounds = true
    isUserInteractionEnabled = false
    addSubview(video)
    video.readiness.onChange = { [weak self] in
      // The picture's size is known by its first frame.
      self?.layoutVideo()
      self?.reportShowing()
    }
    crop.onChange = { [weak self] animated in self?.apply(animated: animated) }
    crop.update(player: player, gravity: gravity)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func update(player: AVPlayer, gravity: AVLayerVideoGravity) {
    crop.update(player: player, gravity: gravity)
  }

  /// A frame on screen: the layer has drawn one, and the crop shows it.
  func reportShowing() {
    showing.report(crop.isShown && video.playerLayer.isReadyForDisplay)
  }

  private func apply(animated: Bool) {
    layoutVideo()
    reportShowing()
    let change = { self.alpha = self.crop.isShown ? 1 : 0 }
    if animated {
      UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState], animations: change)
    } else {
      change()
    }
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    layoutVideo()
  }

  /// Under the sidebar the video dissolves into the title's still: its own edge there
  /// read through the glass as a vertical step on a dark shot over a light still.
  private var edgeFade: CAGradientLayer?

  private func fadeEdge(of frame: CGRect) {
    let locations = HeroVideoBox.edgeFade(video: frame, width: bounds.width, coveredLeading: coveredLeading)
    guard let locations else {
      if edgeFade != nil {
        edgeFade = nil
        layer.mask = nil
      }
      return
    }
    let fade = edgeFade ?? CAGradientLayer()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fade.frame = bounds
    fade.colors = [UIColor.clear.cgColor, UIColor.black.cgColor]
    fade.startPoint = CGPoint(x: 0, y: 0.5)
    fade.endPoint = CGPoint(x: 1, y: 0.5)
    fade.locations = [NSNumber(value: Double(locations.clear)), NSNumber(value: Double(locations.opaque))]
    CATransaction.commit()
    if edgeFade == nil {
      edgeFade = fade
      layer.mask = fade
    }
  }

  private func layoutVideo() {
    let frame = crop.videoFrame(in: bounds.size, coveredLeading: coveredLeading)
    fadeEdge(of: frame)
    guard video.frame != frame else { return }
    // Never animated: grown from its empty frame under an animation, the video flew in
    // from a corner (Sasha, 2026-12-09).
    UIView.performWithoutAnimation {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      video.frame = frame
      CATransaction.commit()
    }
  }
}

public final class TrailerLayerHostView: UIView {

  public override class var layerClass: AnyClass { AVPlayerLayer.self }

  public var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

  init(player: AVPlayer, gravity: AVLayerVideoGravity) {
    super.init(frame: .zero)
    playerLayer.player = player
    playerLayer.videoGravity = gravity
    isUserInteractionEnabled = false
    readiness.attach(to: playerLayer)
  }

  let readiness = TrailerLayerReadiness()

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}
#endif

/// The layer stays transparent until it has a frame to draw (`isReadyForDisplay`), then
/// fades in. The model calls a trailer ready once its item is ready and any seek back to
/// where it was left is done; the layer itself can still be a couple of frames behind
/// that on the Mac, which showed as black over the picture. Seen again after a new
/// player is attached (a trailer taken back), it waits again.
///
/// `@unchecked Sendable`: KVO hands back only a weak reference to it off the main thread;
/// `onChange` and the layer are read and written on the main queue only.
final class TrailerLayerReadiness: NSObject, @unchecked Sendable {
  /// After each change is applied, on the main queue.
  @MainActor var onChange: (@MainActor () -> Void)?
  /// False until the first frame of a layer made for a trailer already seen.
  @MainActor var fadesIn = true
  private var observation: NSKeyValueObservation?
  private var playerObservation: NSKeyValueObservation?

  @MainActor
  func attach(to layer: AVPlayerLayer) {
    layer.opacity = layer.isReadyForDisplay ? 1 : 0
    observation = layer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
      // KVO may call back off the main thread; the layer is only touched on main.
      nonisolated(unsafe) let layer = layer
      DispatchQueue.main.async {
        self?.apply(layer)
        self?.onChange?()
      }
    }
    playerObservation = layer.observe(\.player, options: [.new]) { [weak self] layer, _ in
      // KVO may call back off the main thread; the layer is only touched on main.
      nonisolated(unsafe) let layer = layer
      DispatchQueue.main.async {
        self?.apply(layer)
        self?.onChange?()
      }
    }
  }

  @MainActor
  private func apply(_ layer: AVPlayerLayer) {
    let target: Float = layer.isReadyForDisplay ? 1 : 0
    guard layer.opacity != target else { return }
    let fade: CFTimeInterval
    if target == 1, !fadesIn {
      fade = 0
      fadesIn = true
    } else if target == 1 {
#if os(macOS)
      fade = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : AmbientTrailerChrome.fadeInDuration
#else
      fade = UIAccessibility.isReduceMotionEnabled ? 0 : AmbientTrailerChrome.fadeInDuration
#endif
    } else {
      fade = 0
    }
    CATransaction.begin()
    CATransaction.setAnimationDuration(fade)
    layer.opacity = target
    CATransaction.commit()
  }

  deinit {
    observation?.invalidate()
    playerObservation?.invalidate()
  }
}

/// What the crop host shows: the player's letterbox answer, applied only to a video that
/// fills its box (`.resizeAspectFill`); a fitted one (tvOS full screen) keeps its bars.
@MainActor
final class TrailerCropState {
  var onChange: ((_ animated: Bool) -> Void)?
  private weak var player: AVPlayer?
  private var gravity: AVLayerVideoGravity = .resizeAspectFill
  private var detector: TrailerLetterboxDetector?
  private var token: UUID?

  /// False while the detector has not answered for a filling video, or while it still
  /// reads the trailer's opening logo.
  var isShown: Bool {
    guard gravity == .resizeAspectFill, let detector else { return true }
    return detector.isDecided && detector.isPastIntro
  }

  func update(player: AVPlayer, gravity: AVLayerVideoGravity) {
    let gravityChanged = gravity != self.gravity
    self.gravity = gravity
    if player !== self.player {
      if let token { detector?.stopObserving(token) }
      self.player = player
      let detector = TrailerLetterboxDetector.shared(for: player)
      self.detector = detector
      token = detector.observe { [weak self] in self?.onChange?(true) }
      // The view's own layer draws from here on.
      detector.standInLayer?.player = nil
      onChange?(false)
    } else if gravityChanged {
      onChange?(false)
    }
  }

  /// Beside a sidebar (`coveredLeading`), the frame in `HeroVideoBox`'s box.
  func videoFrame(in size: CGSize, coveredLeading: CGFloat) -> CGRect {
    guard gravity == .resizeAspectFill, coveredLeading > 0 else { return videoFrame(in: size) }
    var picture = player?.currentItem?.presentationSize ?? .zero
    if let rect = detector?.crop?.rect {
      // Without its burned-in bars: what the crop makes fill the box.
      picture = CGSize(width: picture.width * rect.width, height: picture.height * rect.height)
    }
    let box = HeroVideoBox.frame(in: size, coveredLeading: coveredLeading, picture: picture)
    return videoFrame(in: box.size).offsetBy(dx: box.minX, dy: box.minY)
  }

  func videoFrame(in size: CGSize) -> CGRect {
    guard gravity == .resizeAspectFill, let crop = detector?.crop else {
      return CGRect(origin: .zero, size: size)
    }
    // A point past the box on every side, whole points outward: the frame's fractional
    // edges were rounded inward and left a hairline of the bar.
    let bled = CGSize(width: size.width + 2, height: size.height + 2)
    let frame = crop.videoFrame(in: bled).offsetBy(dx: -1, dy: -1)
    return CGRect(x: frame.minX.rounded(.down), y: frame.minY.rounded(.down),
                  width: (frame.maxX.rounded(.up) - frame.minX.rounded(.down)),
                  height: (frame.maxY.rounded(.up) - frame.minY.rounded(.down)))
  }

  isolated deinit {
    if let token { detector?.stopObserving(token) }
  }
}
