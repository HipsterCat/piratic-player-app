#if os(tvOS)
//
//  TVPageHero.swift
//  PiraticUI
//
//  The Home hero: one full-screen title at a time, Apple TV style. Three parts:
//
//  - `TVPageHeroCarousel` — which title is fronted, and the stage the page is in.
//    Owned by the page controller, so it outlives the cell (a cell scrolled away
//    and dequeued again comes back on the same title).
//  - `TVPageHeroBackdropView` — the picture, a full screen tall from the top of the
//    page, behind the hero cell and the rows. It scrolls with the page, as the Apple
//    TV app's does, and goes into black at its foot; below it is the page's own
//    background (Sasha, 2026-10-24).
//  - `TVPageHeroCell` — the words and the buttons, low on the left; the paging dots
//    under them. The cell itself never takes focus, its buttons do.
//
//  The look and the motion follow Plozz's Home hero (github.com/thatcube/Plozz,
//  FeatureHome/HomeHeroView, HeroCarouselFocus, HomeHeroBackdrop — GPL-3, Brandon
//  Moore), rebuilt on system parts: `UIPageControl` with `UIPageControlTimerProgress`
//  for the dots and the auto-advance, glass `UIButton.Configuration`s for the
//  buttons, `UIFocusSystem.movementDidFailNotification` for paging on Left / Right
//  at the row's ends.
//
//  Only the focus engine scrolls the page. The parallax is read off its scroll, frame
//  by frame (`setRecede`): over the first stretch of scroll the picture glides further
//  up and dims and the words rise ahead of the page. Nothing runs on a clock of its
//  own, so nothing moves after the page has stopped — a timed stage animation (0.9 s)
//  outlived the engine's scroll and the picture slid on alone (round 11). The
//  buttons never stop being focusable: a stage that faded them out left Up from the
//  row under the hero with nowhere to go (round 10, 2026-10-24).
//

import Observation
import TVUIKit
import UIKit
import PiraticLogging
import PiraticMedia

// MARK: - Model

@MainActor
final class TVPageHeroCarousel {
  enum Stage: Equatable {
    /// The page is at the top: the hero whole.
    case hero
    /// The page is scrolled down.
    case receded
  }

  /// How long one title stays before the next.
  static let dwell: TimeInterval = 8

  private(set) var hero: TVPageHero?
  private(set) var index = 0
  private(set) var stage: Stage = .hero
  /// The page is on screen — not under a pushed page, another tab or the player.
  var isPageVisible = false {
    didSet {
      guard isPageVisible != oldValue else { return }
      // Back on screen, the title on it gets its whole dwell again.
      if isPageVisible {
        cell?.restartDwell()
        if stage == .hero { warmNeighbours() }
      }
      cell?.updateTimer()
      updateVideo()
    }
  }

  /// Actual downward scroll of the page, in points, 0 at rest. Overlay / sidebar
  /// must not write this — `TVPageCollectionViewController` freezes it then.
  var scrollOffset: CGFloat = 0

  /// The banner's trailer, as on the Mac and the iPad (Sasha, 2026-12-17): the settled
  /// title's, muted, over its picture after a short beat, holding the title until it
  /// ends. The app owns the one player (`HomeHeroTrailer`); nil = pictures only.
  var video: (any HeroVideoSource)? {
    didSet {
      guard video !== oldValue else { return }
      if hero != nil { oldValue?.want(nil) }
      // A turn later: set from SwiftUI's update, the reads in `videoChanged` would be
      // tracked by the representable too, and every trailer tick would rebuild the page.
      DispatchQueue.main.async { [weak self] in
        self?.videoChanged()
        self?.updateVideo()
      }
    }
  }
  /// The title whose trailer showed a frame: when its hold ends, the banner turns on.
  private var playedID: Int?

  /// The titles can be here before the page's view is (`TVPage` hands over its sections
  /// first): `update` had no view to show the picture in then, and is not asked again
  /// while the titles stay the same.
  weak var backdrop: TVPageHeroBackdropView? {
    didSet {
      guard backdrop !== oldValue, hero != nil else { return }
      backdrop?.show(current, next: next)
    }
  }
  weak var cell: TVPageHeroCell? {
    didSet {
      cell?.render(direction: 0)
      cell?.apply(recede: recede)
      updateInk(animated: false)
    }
  }

  /// The words and buttons are drawn for dark over a picture, and for the page's own
  /// appearance with none: on a light page they were white on white.
  func updateInk(animated: Bool) {
    cell?.setOverPicture(backdrop?.isDarkBehindWords ?? true, animated: animated)
  }

  var features: [TVPageFeature] { hero?.features ?? [] }

  var current: TVPageFeature? {
    features.indices.contains(index) ? features[index] : nil
  }

  var next: TVPageFeature? {
    guard features.count > 1 else { return nil }
    return features[(index + 1) % features.count]
  }

  /// Auto-advance runs only while someone is looking at the hero, and not while the
  /// title's trailer is coming or playing.
  var advances: Bool {
    isPageVisible && stage == .hero && features.count > 1 && backdrop?.isWaitingForTurn != true
      && !holdsTitle
  }

  /// The trailer source holds the title on screen (on its way or playing).
  private var holdsTitle: Bool {
    guard let held = video?.holdingID else { return false }
    return held == current?.card.id
  }

  /// Tells the source which title may play: the settled one, picture presented, the
  /// page at its top and in front. Pause follows focus (sidebar, sheet, down the page);
  /// the scroll-down wash follows only `scrollOffset`.
  func updateVideo() {
    // A page with no hero never speaks for the source: a person or collection page under
    // the same environment would pause Home's trailer.
    guard let video, hero != nil else { return }
    let turning = backdrop?.isWaitingForTurn == true
    let overlay = TVAmbientFocus.isOverlayActive
    let heroFocused = TVAmbientFocus.isHeroFocused(in: cell)
    let input = AmbientTrailerFocusInput(heroFocused: heroFocused, overlayActive: overlay,
                                         scrollOffset: scrollOffset, pageVisible: isPageVisible,
                                         turning: turning)
    let policy = AmbientTrailerFocusPolicy(input: input)
    let reason: AmbientTrailerWantReason = {
      switch policy.release {
      case .pageCovered: return .pageCovered
      case .overlay: return .overlay
      case .slideExit: return .slideExit
      case .scrolledDown, .focusLost: return .unfocusedOrScrolled
      default: return .settled
      }
    }()
    video.want(policy.shouldPlay ? current?.card.id : nil, reason: reason)
  }

  /// The source's `playing` / `holdingID` moved: the picture shows the video or not,
  /// the dots run or wait, and a trailer that has ended turns the page.
  private func videoChanged() {
    guard let video else {
      backdrop?.showVideo(nil)
      playedID = nil
      cell?.updateTimer()
      return
    }
    let playing = video.playing
    let held = video.holdingID
    withObservationTracking {
      _ = video.playing
      _ = video.holdingID
    } onChange: { [weak self] in
      Task { @MainActor in self?.videoChanged() }
    }
    backdrop?.showVideo(playing)
    if let playing { playedID = playing.cardID }
    // The trailer ran out: on to the next title, as the Mac's banner turns with its end.
    if held == nil, playing == nil, let played = playedID {
      playedID = nil
      if played == current?.card.id, advances {
        step(1)
        return
      }
    }
    cell?.updateTimer()
  }

  /// New titles, or new facts about them (details, a logo, a backdrop). The title on
  /// screen stays on screen when it is still in the list.
  func update(_ hero: TVPageHero?) {
    let shownID = current?.card.id
    guard hero != self.hero else { return }
    if hero == nil, self.hero != nil { video?.want(nil) }
    self.hero = hero
    if let shownID, let kept = features.firstIndex(where: { $0.card.id == shownID }) {
      index = kept
    } else {
      index = 0
    }
    TVUIKitRemoteImage.prefetch(features.map { $0.backdropCandidates.first })
    // No turn callback here: one makes the backdrop «wait for a turn», and the cell's
    // render holds off meanwhile — the words never came (tvOS 27.3 sim, 2026-12-17).
    backdrop?.show(current, next: next)
    warmNeighbours()
    cell?.render(direction: 0)
    updateVideo()
  }

  /// The title before and the two after, logo and picture, decoded at the backdrop's
  /// size before a turn asks for them (Sasha, 2026-11-10).
  private func warmNeighbours() {
    guard isPageVisible, stage == .hero else { return }
    let size = backdrop?.bounds.size ?? .zero
    HomeHeroWarmup.warm(features, around: index,
                        backdropSize: size.width > 0 && size.height > 0 ? size : nil)
  }

  /// One title over: +1 forward, -1 back. Both wrap.
  func step(_ delta: Int) {
    guard features.count > 1 else { return }
    move(to: (index + delta + features.count) % features.count, direction: delta)
  }

  /// `direction` is where the new title comes from: +1 from the trailing edge.
  func move(to newIndex: Int, direction: Int) {
    guard features.indices.contains(newIndex), newIndex != index else { return }
    index = newIndex
    warmNeighbours()
    // The words turn with the picture, not before it: the backdrop says when its
    // page turn starts (at once when the picture is cached).
    guard let backdrop else {
      cell?.render(direction: direction)
      updateVideo()
      return
    }
    let turned = index
    // Pause-and-hold the leaving frame; the next still crossfades on top of it.
    video?.want(nil, reason: .slideExit)
    backdrop.show(current, next: next) { [weak self] in
      guard let self, self.index == turned else { return }
      self.cell?.render(direction: direction)
      self.cell?.updateTimer()
      self.updateVideo()
    }
    cell?.updateTimer()
  }

  /// The picture moved against the page (`paintRecede`): the page re-reads what it covers.
  var onRecede: (() -> Void)?

  /// How far into its recede the hero is, 0 (page at the top) to 1, as the page scrolls.
  private(set) var recede: CGFloat = 0
  /// Where the scroll says the recede should be; `recede` follows it.
  private var recedeTarget: CGFloat = 0
  private var follower: CADisplayLink?
  private var lastTick: CFTimeInterval = 0

  /// How quickly the parallax catches up with the page (time constant, seconds). The
  /// engine's own Down from the hero is a short quick scroll, and the dim, the
  /// picture's rise and the words' lift done in step with it read as a jolt (Sasha,
  /// 2026-11-10: «резкая, дерганая»). Following it this way they ease in and settle
  /// about half a second after the scroll, with no timed stage of their own.
  static let recedeSmoothing: CFTimeInterval = 0.14

  func setRecede(_ newRecede: CGFloat) {
    recedeTarget = min(max(newRecede, 0), 1)
    guard recedeTarget != recede else { return }
    if UIAccessibility.isReduceMotionEnabled || Self.recedeSmoothing <= 0 {
      paintRecede(recedeTarget)
      return
    }
    guard follower == nil else { return }
    lastTick = CACurrentMediaTime()
    let link = CADisplayLink(target: FollowerTarget(self), selector: #selector(FollowerTarget.tick(_:)))
    link.add(to: .main, forMode: .common)
    follower = link
  }

  fileprivate func followTick() {
    let now = CACurrentMediaTime()
    let elapsed = max(now - lastTick, 0)
    lastTick = now
    let step = CGFloat(1 - exp(-elapsed / Self.recedeSmoothing))
    var next = recede + (recedeTarget - recede) * step
    if abs(recedeTarget - next) < 0.002 { next = recedeTarget }
    paintRecede(next)
    if next == recedeTarget {
      follower?.invalidate()
      follower = nil
    }
  }

  private func paintRecede(_ value: CGFloat) {
    guard value != recede else { return }
    recede = value
    backdrop?.apply(recede: value)
    cell?.apply(recede: value)
    onRecede?()
    let newStage: Stage = value < 0.3 ? .hero : .receded
    guard newStage != stage else { return }
    stage = newStage
    cell?.updateTimer()
    updateVideo()
  }
}

/// CADisplayLink holds its target strongly; this one holds the carousel weakly.
@MainActor
private final class FollowerTarget: NSObject {
  weak var carousel: TVPageHeroCarousel?
  init(_ carousel: TVPageHeroCarousel) { self.carousel = carousel }
  @objc func tick(_ link: CADisplayLink) {
    guard let carousel else { link.invalidate(); return }
    carousel.followTick()
  }
}

// MARK: - Backdrop

/// The fronted title's picture over the whole screen, with the legibility shading the
/// detail hero and the old banner use (`HeroLegibilityTexture`), fading out at the
/// bottom into whatever is behind the page.
@MainActor
final class TVPageHeroBackdropView: UIView {
  /// Everything that moves and fades together as the hero recedes.
  private let stageView = UIView()
  private let front = UIImageView()
  /// The trailer over the picture, under the shading (`showVideo`).
  private var videoBox: UIView?
  private var videoHost: TrailerCropHostView?
  private var videoCardID: Int?
  /// Still fading in over a parked (paused) trailer during a slide turn.
  private var incomingStill: UIImageView?
  private var videoParkGeneration = 0
  private let texture = UIImageView()
  private let dim = UIView()
  private let fade = CAGradientLayer()

  private var shownID: Int?
  private var pending: (feature: TVPageFeature?, next: TVPageFeature?, turned: (() -> Void)?)?
  /// Called when the requested title reveals its artwork or exhausts its candidates.
  private var turned: (() -> Void)?
  var isWaitingForTurn: Bool { turned != nil || pending?.turned != nil }
  private var loadTask: Task<Void, Never>?
  private var recede: CGFloat = 0
  private var pageInterval: PerfInterval?

  /// How far the picture glides up, on top of the page's scroll, by the end of the
  /// recede, as a share of the screen's height: its black foot clears the row under
  /// the hero (13% of the screen at rest), which then stands on the page's background.
  private static let recedeRise: CGFloat = 0.18
  /// Black over the picture while the row under it has focus.
  private static let recededDim: CGFloat = 0.35
  /// In dark appearance the picture fades at its foot into the page's own background,
  /// and no picture is no plate: the hero stands on the same background as every other
  /// tab. An opaque black stage made Home black while its titles loaded, and its edge
  /// cut hard across the page's grey on a tab switch (Sasha, 2026-12-17). In light
  /// appearance the foot still goes into black: the light page coming up through it
  /// washed out the words (Sasha, 2026-10-24).
  private static let fadeStart: CGFloat = 0.55
  private static let fadeEnd: CGFloat = 0.97
  /// The foot's transparency in dark appearance (`pageIsDark`).
  private let footMask = CAGradientLayer()

  /// The picture came or went.
  var onPictureChange: (() -> Void)?

  /// Where the picture and its black foot end, in `view`'s space: whatever stands above
  /// that line in light appearance stands on black. Nil when nothing opaque is drawn: no
  /// picture, or dark appearance, whose foot fades into the page.
  func opaqueFoot(in view: UIView) -> CGFloat? {
    guard !pageIsDark, !isHidden, front.image != nil, isDescendant(of: view) else { return nil }
    return convert(stageView.frame, to: view).maxY
  }

  /// Something dark stands behind the hero's words: a dark page, a picture or a trailer.
  var isDarkBehindWords: Bool { pageIsDark || front.image != nil || videoBox != nil }

  /// Set by the page from its own appearance; this view is always dark itself.
  var pageIsDark = true {
    didSet {
      guard pageIsDark != oldValue else { return }
      applyAppearance()
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    clipsToBounds = true
    backgroundColor = .clear
    overrideUserInterfaceStyle = .dark
    accessibilityElementsHidden = true

    addSubview(stageView)
    front.contentMode = .scaleAspectFill
    front.clipsToBounds = true
    stageView.addSubview(front)
    texture.contentMode = .scaleToFill
    texture.image = HeroLegibilityTexture.templateUIImage()
    texture.tintColor = .black
    stageView.addSubview(texture)
    dim.backgroundColor = .black
    dim.alpha = 0
    stageView.addSubview(dim)

    fade.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.4).cgColor]
    fade.locations = [NSNumber(value: Double(Self.fadeStart)), 0.85, NSNumber(value: Double(Self.fadeEnd))]
    stageView.layer.insertSublayer(fade, below: dim.layer)
    footMask.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
    footMask.locations = [0, NSNumber(value: Double(Self.fadeStart)), NSNumber(value: Double(Self.fadeEnd))]
    applyAppearance()
  }

  private func applyAppearance() {
    stageView.layer.mask = pageIsDark ? footMask : nil
    updateEmptiness()
  }

  /// Without a picture the shading has nothing to shade: the page's background shows
  /// as it does on a hero still loading.
  private func updateEmptiness() {
    let empty = front.image == nil
    texture.isHidden = empty
    fade.isHidden = empty
    dim.isHidden = empty
    stageView.backgroundColor = pageIsDark || empty ? .clear : .black
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.width > 0, bounds.height > 0 else { return }
    let transform = stageView.transform
    stageView.transform = .identity
    stageView.frame = bounds
    stageView.transform = transform
    for view in [front, texture, dim] where view.layer.animationKeys()?.isEmpty ?? true {
      let viewTransform = view.transform
      view.transform = .identity
      view.frame = stageView.bounds
      view.transform = viewTransform
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fade.frame = stageView.bounds
    footMask.frame = stageView.bounds
    CATransaction.commit()
    if recede > 0 { apply(recede: recede) }
    if let pending {
      self.pending = nil
      show(pending.feature, next: pending.next, turned: pending.turned)
    }
  }

  /// Retain the displayed frame until the requested title's artwork is ready.
  func show(_ feature: TVPageFeature?, next: TVPageFeature?, turned: (() -> Void)? = nil) {
    guard bounds.width > 0, bounds.height > 0 else {
      let waiting = pending?.feature?.card.id == feature?.card.id ? pending?.turned : nil
      pending = (feature, next, turned ?? waiting)
      return
    }
    // Another title: park the leaving trailer (paused frame stays opaque) so the
    // next still can crossfade on top. Fading a live video layer dropped frames.
    if feature?.card.id != videoCardID { parkVideo() }
    if let feature, feature.card.id == shownID, loadTask != nil {
      if let turned { self.turned = turned }
      return
    }
    self.turned = turned
    guard let feature, feature.card.isHeroTitle else {
      shownID = nil
      loadTask?.cancel()
      loadTask = nil
      front.image = nil
      updateEmptiness()
      onPictureChange?()
      fireTurned()
      return
    }
    if feature.card.id == shownID, front.image != nil {
      fireTurned()
      return
    }
    let previousID = shownID ?? 0
    shownID = feature.card.id
    loadTask?.cancel()
    pageInterval?.end("replaced")
    pageInterval = PerfSignpost.beginHeroPage(from: previousID, to: feature.card.id)
    let size = bounds.size
    let urls = feature.backdropCandidates
    if let next {
      TVUIKitRemoteImage.prefetch([next.backdropCandidates.first], size: size)
    }
    for url in urls {
      if let hit = TVUIKitRemoteImage.cached(url: url, size: size) {
        present(hit, url: url)
        return
      }
    }
    // Nothing cached: the old picture stays until the new one is in, so a page turn
    // never flashes the empty page.
    let id = feature.card.id
    loadTask = Task { [weak self] in
      for (index, url) in urls.enumerated() {
        let loaded = await TVUIKitRemoteImage.loadWithSource(url: url, size: size)
        guard let self, !Task.isCancelled, self.shownID == id else { return }
        if let loaded {
          ArtworkLog.source("hero.backdrop", id: feature.card.itemID, asked: url,
                            answered: loaded.answered, tier: loaded.tier,
                            candidate: index, of: urls.count)
          self.present(loaded.image, url: url)
          return
        }
      }
      guard let self, !Task.isCancelled, self.shownID == id else { return }
      ArtworkLog.exhausted("hero.backdrop", id: feature.card.itemID, tried: urls)
      // Never the portrait poster (cropped it is the wrong picture): an empty
      // backdrop under the shading reads better than a wrong one.
      self.present(nil)
    }
  }

  private func fireTurned() {
    let call = turned
    turned = nil
    call?()
  }

  private func present(_ image: UIImage?, url: URL? = nil) {
    loadTask = nil
    if let image, let url {
      Artwork.noteDisplayed(image, url: url, size: bounds.size)
    }
    pageInterval?.end(image == nil ? "empty" : "presented")
    pageInterval = nil
    let wasEmpty = front.image == nil
    if UIAccessibility.isReduceMotionEnabled || (wasEmpty && image == nil) {
      front.image = image
      updateEmptiness()
    } else {
      // The first picture fades in over the page's background too, and its shading
      // with it, rather than popping in over nothing.
      if wasEmpty {
        texture.alpha = 0
        texture.isHidden = false
        fade.isHidden = false
        dim.isHidden = false
        // Light appearance's black foot fades in with them: set at once it flashed
        // the whole screen black for a frame.
        UIView.animate(withDuration: 0.22) {
          self.texture.alpha = 1
          if !self.pageIsDark { self.stageView.backgroundColor = .black }
        }
      }
      if let videoBox, let image, shownID != videoCardID {
        // Next still on top of the paused trailer frame — never fade the live layer.
        dropIncomingStill()
        let incoming = UIImageView(image: image)
        incoming.contentMode = .scaleAspectFill
        incoming.clipsToBounds = true
        incoming.frame = stageView.bounds
        incoming.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        incoming.alpha = 0
        stageView.insertSubview(incoming, aboveSubview: videoBox)
        incomingStill = incoming
        UIView.animate(withDuration: 0.22, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
          incoming.alpha = 1
        } completion: { _ in
          self.front.image = image
          self.updateEmptiness()
        }
      } else {
        UIView.transition(with: front, duration: 0.22,
                          options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
          self.front.image = image
        }
      }
      if image == nil { updateEmptiness() }
    }
    onPictureChange?()
    fireTurned()
  }

  /// The title's trailer over its picture, or none. The video fades in on its first drawn
  /// frame (past the letterbox wait, `TrailerCropHostView`) and out when it ends; the
  /// picture stays under it throughout, so nothing blinks to black.
  func showVideo(_ playback: HeroVideoPlayback?) {
    guard let playback, playback.cardID == shownID else {
      // Overlay / focus loss: keep the paused frame. Slide turns call `parkVideo()`
      // from `show(_:)`. A finished trailer (no playback) with no player is dropped.
      return
    }
    videoParkGeneration += 1
    dropIncomingStill()
    if videoCardID == playback.cardID, videoHost?.video.playerLayer.player === playback.player {
      videoBox?.alpha = 1
      return
    }
    removeVideoImmediately()
    let box = UIView(frame: stageView.bounds)
    box.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    box.isUserInteractionEnabled = false
    box.alpha = 0
    let host = TrailerCropHostView(video: TrailerLayerHostView(player: playback.player, gravity: .resizeAspectFill),
                                   player: playback.player, gravity: .resizeAspectFill)
    host.frame = box.bounds
    host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    box.addSubview(host)
    stageView.insertSubview(box, aboveSubview: front)
    let fade = UIAccessibility.isReduceMotionEnabled ? 0 : AmbientTrailerChrome.fadeInDuration
    host.showing.onShowing = { [weak box] shown in
      guard let box else { return }
      UIView.animate(withDuration: shown ? fade : 0, delay: 0,
                     options: [.beginFromCurrentState, .allowUserInteraction]) {
        box.alpha = shown ? 1 : 0
      }
    }
    host.reportShowing()
    videoBox = box
    videoHost = host
    videoCardID = playback.cardID
    onPictureChange?()
  }

  /// Pause-and-hold: keep the current video frame opaque while the next still
  /// crossfades on top. Release after `slideHoldDuration` unless a newer park
  /// cancelled it (the user turned back).
  func parkVideo() {
    guard videoBox != nil else { return }
    videoParkGeneration += 1
    let generation = videoParkGeneration
    let duration = UIAccessibility.isReduceMotionEnabled ? 0 : AmbientTrailerChrome.slideHoldDuration
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
      guard let self, self.videoParkGeneration == generation else { return }
      self.removeVideoImmediately()
      self.dropIncomingStill()
    }
  }

  private func removeVideoImmediately() {
    guard let box = videoBox else { return }
    let host = videoHost
    videoBox = nil
    videoHost = nil
    videoCardID = nil
    host?.showing.onShowing = nil
    box.layer.removeAllAnimations()
    box.removeFromSuperview()
    host?.video.playerLayer.player = nil
    onPictureChange?()
  }

  private func dropIncomingStill() {
    incomingStill?.removeFromSuperview()
    incomingStill = nil
  }

  private func removeVideo() {
    removeVideoImmediately()
  }

  /// Follows the page's scroll frame by frame, never animated on its own.
  func apply(recede: CGFloat) {
    self.recede = recede
    let rise = UIAccessibility.isReduceMotionEnabled ? 0 : bounds.height * Self.recedeRise * recede
    stageView.transform = CGAffineTransform(translationX: 0, y: -rise)
    dim.alpha = Self.recededDim * recede
  }
}

// MARK: - Cell

/// The hero's words and buttons. Bottom-anchored on the page's side inset: title logo
/// (or the name), the meta line, the plot's first sentence, then Play, Bookmark,
/// Details and Next; the paging dots centred under them.
@MainActor
final class TVPageHeroCell: UICollectionViewCell {
  var onPlay: ((TVPageFeature) -> Void)?
  var onDetails: ((TVPageFeature) -> Void)?
  /// The title's bookmark folders (the app's "Add to Bookmarks" entries), read when the
  /// button is pressed.
  var bookmarkEntries: ((TVPageFeature) -> [MediaCardContextEntry])?

  private weak var carousel: TVPageHeroCarousel?
  private var sideInset: CGFloat = TVHIGGrid.sideInset

  private let words = UIStackView()
  private let mark = UIView()
  private let logo = UIImageView()
  private let titleLabel = UILabel()
  private let meta = UIStackView()
  private let overview = UILabel()
  private let buttons = UIStackView()
  private let playButton = UIButton(type: .system)
  /// Play's image becomes the system spinner while this title's stream is resolving
  /// (`PlayLaunchingState`). The configuration swap keeps the button focused.
  private var launchingObserver: NSObjectProtocol?
  private let bookmarkButton = TVPageMenuButton(configuration: .glass())
  private let detailsButton = UIButton(type: .system)
  private let nextButton = UIButton(type: .system)
  private let pageControl = UIPageControl()
  /// The hero as one focus section, Plozz's single focus target for the row: focus
  /// coming in from anywhere outside (Down from the tab bar, Up from any card of the
  /// row under it, however far that row is scrolled) lands on the button it last left,
  /// Next at first — not on whichever button happens to sit nearest. Off while a button
  /// has focus, so Left / Right move between the buttons.
  private let entryGuide = UIFocusGuide()
  private weak var lastButton: UIButton?
  private var restingFills: [TVRestingFill] = []
  private let timer = UIPageControlTimerProgress(preferredDuration: TVPageHeroCarousel.dwell)

  private var leading: NSLayoutConstraint!
  private var wordsWidth: NSLayoutConstraint!
  private var trailingRoom: NSLayoutConstraint!
  private var logoWidth: NSLayoutConstraint!
  private var logoHeight: NSLayoutConstraint!
  private var markHeight: NSLayoutConstraint!

  private let logoSession = TitleLogoSession()
  /// The other name under the logo or the lettered title, by the title page's rule
  /// (`TitleLogoCaption`), no wider than the logo is drawn.
  private let caption = UILabel()
  private var captionWidth: NSLayoutConstraint!
  private var renderedID: Int?
  private var focusFailObserver: NSObjectProtocol?
  private var focusUpdateObserver: NSObjectProtocol?

  private static let metaChrome: TVPageBannerChrome = {
    var chrome = TVPageBannerChrome.current
    chrome.textStyle = .caption1
    // Over a bright picture `.secondaryLabel` went grey on white; the shadow under the
    // line carries it, as it does the plot.
    chrome.textColor = TVPageHeroCell.ink(0.88)
    chrome.vibranceEnabled = false
    chrome.scoreIconHeight = MediaScoresView.lineIconHeight
    chrome.scoreMark = .line
    chrome.showsRatingVotes = HomeHeroText.Rules.showsVotes
    return chrome
  }()

  override init(frame: CGRect) {
    super.init(frame: frame)
    overrideUserInterfaceStyle = .dark
    clipsToBounds = false
    contentView.clipsToBounds = false
    accessibilityIdentifier = "piratic.hero"

    titleLabel.font = Self.weightedFont(.title2, .bold)
    titleLabel.textColor = Self.ink(1)
    titleLabel.numberOfLines = 2
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.isHidden = true
    titleLabel.accessibilityIdentifier = "piratic.heroTitle"

    logo.contentMode = .scaleAspectFit
    logo.translatesAutoresizingMaskIntoConstraints = false
    logo.isHidden = true
    logoSession.onChange = { [weak self] in self?.paintLogo() }

    mark.translatesAutoresizingMaskIntoConstraints = false
    mark.addSubview(logo)
    mark.addSubview(titleLabel)

    meta.axis = .horizontal
    meta.alignment = .center
    meta.spacing = MediaScoresView.groupSpacing

    caption.font = UIFont.preferredFont(forTextStyle: .caption1)
    caption.adjustsFontForContentSizeCategory = true
    caption.textColor = Self.ink(0.72)
    caption.numberOfLines = 2
    caption.lineBreakMode = .byTruncatingTail
    caption.isHidden = true
    caption.accessibilityIdentifier = "piratic.heroCaption"

    overview.font = UIFont.preferredFont(forTextStyle: .caption1)
    overview.adjustsFontForContentSizeCategory = true
    overview.textColor = Self.ink(0.72)
    overview.numberOfLines = 2
    overview.lineBreakMode = .byTruncatingTail

    // The meta line takes its shadow per part (`styleMeta`): a shadow on the whole line
    // would draw its blended words into a group of their own, away from the picture.
    for label in [titleLabel, caption, overview] as [UIView] {
      label.layer.shadowColor = UIColor.black.cgColor
      label.layer.shadowRadius = 7
      label.layer.shadowOffset = CGSize(width: 0, height: 2)
    }
    styleForAppearance()
    TitleLogoShadow.dark.apply(to: logo.layer, darkOpacity: 0.45)

    words.axis = .vertical
    words.alignment = .leading
    words.spacing = 14
    words.translatesAutoresizingMaskIntoConstraints = false
    words.addArrangedSubview(mark)
    words.setCustomSpacing(Self.markGap, after: mark)
    words.addArrangedSubview(caption)
    words.setCustomSpacing(24, after: caption)
    words.addArrangedSubview(meta)
    words.addArrangedSubview(overview)
    contentView.addSubview(words)

    configureButtons()
    registerForTraitChanges([UITraitAccessibilityContrast.self]) { (cell: TVPageHeroCell, _: UITraitCollection) in
      cell.styleMeta()
    }
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: TVPageHeroCell, _: UITraitCollection) in
      cell.styleForAppearance()
      cell.styleMeta()
    }
    buttons.axis = .horizontal
    buttons.alignment = .center
    // The detail page's row gap (`MediaActionMetrics.rowSpacing`): one row of buttons,
    // one look, Home or title page (Sasha, 2026-12-16: «отступ между ними отличается»).
    buttons.spacing = MediaActionMetrics.rowSpacing
    buttons.translatesAutoresizingMaskIntoConstraints = false
    // Play, Details, Bookmarks, Next (Sasha, 2026-10-31).
    [playButton, detailsButton, bookmarkButton, nextButton].forEach(buttons.addArrangedSubview)
    contentView.addSubview(buttons)

    pageControl.translatesAutoresizingMaskIntoConstraints = false
    pageControl.isUserInteractionEnabled = false
    pageControl.hidesForSinglePage = true
    pageControl.backgroundStyle = .minimal
    pageControl.progress = timer
    timer.delegate = self
    timer.resetsToInitialPageAfterEnd = true
    contentView.addSubview(pageControl)
    contentView.addLayoutGuide(entryGuide)

    leading = words.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: sideInset)
    // The logo and the plot keep Apple TV's column (`wordsWidth`, on the mark; the plot
    // wraps at it). The meta line may run past it to the page's side margin: it is one
    // line, and «8 э…» cut short with half the screen free read as a bug (Sasha,
    // 2026-10-25). The stack hugs whichever is wider.
    wordsWidth = mark.widthAnchor.constraint(equalToConstant: 600)
    trailingRoom = words.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor,
                                                   constant: -sideInset)
    let hug = words.widthAnchor.constraint(equalToConstant: 0)
    hug.priority = .defaultLow
    logoWidth = logo.widthAnchor.constraint(equalToConstant: 0)
    logoHeight = logo.heightAnchor.constraint(equalToConstant: 0)
    markHeight = mark.heightAnchor.constraint(equalToConstant: 0)
    captionWidth = caption.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
    NSLayoutConstraint.activate([
      captionWidth,
      leading,
      wordsWidth,
      trailingRoom,
      hug,
      entryGuide.topAnchor.constraint(equalTo: contentView.topAnchor),
      entryGuide.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      entryGuide.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      entryGuide.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      buttons.leadingAnchor.constraint(equalTo: words.leadingAnchor),
      buttons.topAnchor.constraint(equalTo: words.bottomAnchor, constant: 36),
      pageControl.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 36),
      pageControl.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      pageControl.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

      logo.leadingAnchor.constraint(equalTo: mark.leadingAnchor),
      logo.bottomAnchor.constraint(equalTo: mark.bottomAnchor),
      logoWidth,
      logoHeight,
      titleLabel.leadingAnchor.constraint(equalTo: mark.leadingAnchor),
      titleLabel.trailingAnchor.constraint(equalTo: mark.trailingAnchor),
      titleLabel.bottomAnchor.constraint(equalTo: mark.bottomAnchor),
      markHeight
    ])
    updateEntryGuide(focusInButtons: false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The cell is a container: its buttons take focus, the cell never does.
  override var canBecomeFocused: Bool { false }

  private weak var backdrop: UIView?
  /// Page size and the top inset the picture runs under. The collection view
  /// controller publishes these; the cell never walks up to a scroll view.
  private var backdropPageSize: CGSize = .zero
  private var backdropTopInset: CGFloat = 0
  /// How far left of the collection the picture starts: the page's own distance from the
  /// screen edge (the sidebar's host keeps the overscan safe area).
  private var backdropLeading: CGFloat = 0
  /// The item frame from the last layout attributes, in collection content space.
  private var backdropItemFrame: CGRect = .zero

  /// The picture rides in this cell, behind the words, so it scrolls with the page: a
  /// screen tall from the page's top, past the cell's foot under the row below.
  func host(backdrop: UIView) {
    self.backdrop = backdrop
    if backdrop.superview !== self { insertSubview(backdrop, at: 0) }
    setNeedsLayout()
  }

  /// Geometry the picture needs: the screen's width and the page's height, the inset above
  /// the first row (tab bar / overscan), and how far the page stands from the screen's
  /// leading edge. Called by the page, not read off `superview`.
  func applyBackdropGeometry(pageSize: CGSize, topInset: CGFloat, leading: CGFloat) {
    let sizeMoved = abs(pageSize.width - backdropPageSize.width) > 0.5
      || abs(pageSize.height - backdropPageSize.height) > 0.5
    let insetMoved = abs(topInset - backdropTopInset) > 0.5
    let leadingMoved = abs(leading - backdropLeading) > 0.5
    guard sizeMoved || insetMoved || leadingMoved else { return }
    backdropPageSize = pageSize
    backdropTopInset = topInset
    backdropLeading = leading
    setNeedsLayout()
  }

  /// Under the rows: the picture's foot reaches into the next row's place.
  override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
    super.apply(layoutAttributes)
    layer.zPosition = -1
    backdropItemFrame = layoutAttributes.frame
    layoutBackdrop()
  }

  /// Places the hosted picture from the item frame, the page size the controller
  /// published, and the top inset. Falls back to this cell's `safeAreaInsets` until
  /// the page has published a size.
  private func layoutBackdrop() {
    guard let backdrop else { return }
    let item = backdropItemFrame.isEmpty ? frame : backdropItemFrame
    let pageWidth = backdropPageSize.width > 1 ? backdropPageSize.width : bounds.width
    let pageHeight = backdropPageSize.height > 1 ? backdropPageSize.height : bounds.height
    let topInset = backdropPageSize.height > 1 ? backdropTopInset : safeAreaInsets.top
    let placed = CGRect(x: -(item.minX + backdropLeading), y: -(item.minY + topInset),
                        width: pageWidth, height: pageHeight)
    if backdrop.frame != placed { backdrop.frame = placed }
  }

  /// Where focus enters the hero when the page asks for it — down from the tab bar the
  /// first time, Menu back to the top: Next, the Plozz / Apple TV entry Sasha picked
  /// (2026-10-22), so Right right away turns the page. Play when there is one title.
  /// Empty while a button already has focus so Up can leave for the tab bar — always
  /// preferring `entryButton` made that move reject (Sasha, 2026-11-20).
  override var preferredFocusEnvironments: [UIFocusEnvironment] {
    if buttons.arrangedSubviews.contains(where: \.isFocused) { return [] }
    return [entryButton]
  }

  /// The button the hero is entered on: the one focus last left, else Next.
  private var entryButton: UIButton {
    if let lastButton, !lastButton.isHidden { return lastButton }
    return nextButton.isHidden ? playButton : nextButton
  }

  private func updateEntryGuide(focusInButtons: Bool) {
    entryGuide.preferredFocusEnvironments = [entryButton]
    entryGuide.isEnabled = !focusInButtons
  }

  func configure(carousel: TVPageHeroCarousel, sideInset: CGFloat) {
    self.sideInset = sideInset
    leading.constant = sideInset
    trailingRoom.constant = -sideInset
    self.carousel = carousel
    if carousel.cell !== self { carousel.cell = self } else { render(direction: 0) }
    observePlayLaunching()
    updateTimer()
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    renderedID = nil
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // Play's glyph is drawn at the button's own title size, known once it has laid out.
    if playButton.titleLabel?.font != paintedPlayFont { paintPlayImage() }
    layoutBackdrop()
    let width = bounds.width
    guard width > 0 else { return }
    // A third of the screen for the words — Apple TV's column; the buttons may run
    // past it. Logo budget from the same width, never a fixed size.
    let column = (width * 0.34).rounded()
    if abs(wordsWidth.constant - column) > 0.5 {
      wordsWidth.constant = column
      overview.preferredMaxLayoutWidth = column
    }
    sizeLogo()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      if let focusFailObserver { NotificationCenter.default.removeObserver(focusFailObserver) }
      focusFailObserver = nil
      if let focusUpdateObserver { NotificationCenter.default.removeObserver(focusUpdateObserver) }
      focusUpdateObserver = nil
      stopObservingPlayLaunching()
    } else if focusFailObserver == nil {
      // A sheet over the page (What's New, an alert) takes focus into its own
      // presentation, and focus coming back is how it ends: the timer is re-read on
      // every focus update, no presentation bookkeeping of our own.
      focusUpdateObserver = NotificationCenter.default.addObserver(
        forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.updateTimer()
          self?.carousel?.updateVideo()
        }
      }
      // Read here, on the main actor: the key is main-actor isolated in the SDK and the
      // observer block is not.
      let contextKey = UIFocusSystem.focusUpdateContextUserInfoKey
      focusFailObserver = NotificationCenter.default.addObserver(
        forName: UIFocusSystem.movementDidFailNotification, object: nil, queue: .main
      ) { [weak self] note in
        let context = note.userInfo?[contextKey] as? UIFocusUpdateContext
        MainActor.assumeIsolated { self?.focusMovementFailed(context) }
      }
    }
    updateTimer()
  }

  override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    // Someone is choosing between the buttons: the title must not turn under them.
    let next = context.nextFocusedView
    if let next, next.isDescendant(of: buttons) {
      timer.currentProgress = 0
      lastButton = next as? UIButton
      updateEntryGuide(focusInButtons: true)
    } else {
      updateEntryGuide(focusInButtons: false)
    }
  }

  // MARK: Rendering

  /// Paint the carousel's current title. `direction` != 0 is a page turn.
  func render(direction: Int) {
    guard let carousel else { return }
    if renderedID != nil, carousel.backdrop?.isWaitingForTurn == true { return }
    let features = carousel.features
    if pageControl.numberOfPages != features.count { pageControl.numberOfPages = features.count }
    if pageControl.currentPage != carousel.index { pageControl.currentPage = carousel.index }
    if let labels = carousel.hero?.labels { apply(labels) }
    guard let feature = carousel.current else {
      renderedID = nil
      words.isHidden = true
      buttons.isHidden = true
      return
    }
    words.isHidden = false
    buttons.isHidden = false
    let changesTitle = renderedID != feature.card.id
    renderedID = feature.card.id
    let fill = { self.fill(feature, newTitle: changesTitle) }
    // A new title gets its whole dwell, whoever turned the page.
    if changesTitle { timer.currentProgress = 0 }
    if changesTitle, direction != 0, !UIAccessibility.isReduceMotionEnabled {
      UIView.transition(with: words, duration: 0.45,
                        options: [.transitionCrossDissolve, .allowUserInteraction], animations: fill)
    } else {
      fill()
    }
  }

  /// The title the words are painted for; the caption reads it, not the carousel.
  private var shownFeature: TVPageFeature?

  private func fill(_ feature: TVPageFeature, newTitle: Bool) {
    let card = feature.card
    shownFeature = feature
    titleLabel.text = card.title
    if newTitle {
      logoSession.reset()
      holdsMark = false
      paintLogo()
    }
    logoSession.setResolution(feature.logo)
    TVPageBannerCell.fillMeta(meta, card: card,
                              parts: HomeHeroText.metaParts(for: card, genres: HomeHeroText.Rules.genres,
                                                            includesCountry: false),
                              chrome: Self.metaChrome)
    styleMeta()
    meta.setHiddenOnce(meta.arrangedSubviews.isEmpty)
    let synopsis = HomeHeroText.Rules.showsSynopsis
      ? card.overview.flatMap { TVPageBannerCell.smartSynopsis(of: $0) } : nil
    overview.setUnhyphenated(synopsis)
    overview.setHiddenOnce(synopsis?.isEmpty ?? true)
    bookmarkButton.setHiddenOnce(bookmarkEntries == nil)
    // A press adds or removes at once when the app offers it (Safari's button, Sasha
    // 2026-12-06); the folders are then the long press.
    let entries = bookmarkEntries?(feature) ?? []
    let hasQuick = MediaCardContextEntry.quickBookmark(in: entries) != nil
    if bookmarkButton.showsMenuAsPrimaryAction == hasQuick {
      bookmarkButton.showsMenuAsPrimaryAction = !hasQuick
    }
    // One folder leaves nothing to pick: the press is the whole control (Sasha, 2026-12-27).
    let hasMenu = !hasQuick || Self.folderMenu(in: entries).folders.count > 1
    if (bookmarkButton.menu != nil) != hasMenu {
      bookmarkButton.menu = hasMenu ? bookmarkMenu : nil
    }
    applyPlay(feature.play)
    let bookmarkGlyph = feature.isBookmarked ? "bookmark.fill" : "bookmark"
    if bookmarkGlyph != paintedBookmarkGlyph {
      paintedBookmarkGlyph = bookmarkGlyph
      // The row first takes its new widths at once: laid out together with the glyph, inside
      // a page turn's animation, the bookmark slid in from the side instead of filling where
      // it stands (Sasha, 2026-12-27).
      UIView.performWithoutAnimation { buttons.layoutIfNeeded() }
      // A press swaps the glyph with the system's symbol transition. A page turn only fades
      // it, with the words: that transition first shrinks the old glyph away, so the circle
      // stood empty for a fifth of a second and the new one grew in (Sasha, 2026-12-27).
      var configuration = bookmarkButton.configuration
      configuration?.symbolContentTransition = newTitle ? nil : UISymbolContentTransition(.replace)
      configuration?.image = UIImage(systemName: bookmarkGlyph)
      if newTitle, window != nil, !UIAccessibility.isReduceMotionEnabled {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.45
        bookmarkButton.imageView?.layer.add(fade, forKey: "glyph")
      }
      bookmarkButton.configuration = configuration
      // Apply it now, while animations are on: left to the cell's next layout pass, the
      // new configuration landed with animations off and the glyph swapped in one frame,
      // `symbolContentTransition` or not (60 fps recording, tvOS 27.3 simulator,
      // 2026-12-16). `updateConfiguration()` alone did not help; the layout pass does.
      bookmarkButton.layoutIfNeeded()
    }
    accessibilityLabel = card.title
    entryGuide.preferredFocusEnvironments = [entryButton]
  }

  /// The title on screen already has its mark (logo or name). New facts about the same
  /// title (its details arriving) send the session back to empty while it looks for a
  /// logo again; the mark shown stays until a new one is there — it went away and came
  /// back, a blink at launch (round 7, 2026-10-23).
  private var holdsMark = false

  private func paintLogo() {
    if case .empty = logoSession.mark, holdsMark { return }
    var isText = false
    if case .text = logoSession.mark { isText = true }
    let image = isText ? nil : logoSession.image
    if image != nil || isText { holdsMark = true }
    // The logo usually lands a second after the words (it loads on its own): it fades
    // into its reserved place, or over the name, instead of snapping in.
    let appears = (image != nil || isText) && (logo.image !== image || titleLabel.isHidden == isText)
    let paint = {
      self.logo.image = image
      let shadow = image.map { TitleLogoShadow(for: $0) } ?? .dark
      shadow.apply(to: self.logo.layer, darkOpacity: 0.45)
      self.logo.setHiddenOnce(image == nil)
      self.titleLabel.setHiddenOnce(!isText)
      self.sizeLogo()
      self.paintCaption(mark: image != nil ? .logo : (isText ? .text : .empty))
    }
    guard appears, window != nil, !UIAccessibility.isReduceMotionEnabled else {
      paint()
      return
    }
    UIView.transition(with: mark, duration: 0.35,
                      options: [.transitionCrossDissolve, .allowUserInteraction], animations: paint)
  }

  /// The view takes the image's own shape inside the budget, so its bottom edge sits on
  /// the meta line whatever the logo's proportions.
  private func sizeLogo() {
    let width = bounds.width
    let maxWidth = (width * 0.28).rounded()
    let maxHeight = (width * 0.085).rounded()
    markHeight.constant = maxHeight
    guard let image = logo.image, image.size.height > 0, !logo.isHidden else {
      logoWidth.constant = 0
      logoHeight.constant = 0
      return
    }
    let fitted = TitleLogoFit.size(of: image.size, pixelWidth: image.size.width * image.scale,
                                   maxWidth: maxWidth, maxHeight: maxHeight,
                                   displayScale: traitCollection.displayScale)
    logoWidth.constant = fitted.width.rounded()
    logoHeight.constant = fitted.height.rounded()
  }

  /// The line under the mark: what the title page's hero says under the same mark.
  private func paintCaption(mark shown: TitleLogoMark) {
    guard let feature = shownFeature else {
      caption.setHiddenOnce(true)
      return
    }
    let card = feature.card
    let line = TitleLogoCaption.withCountry(
      TitleLogoCaption.line(mark: shown, deliveredLanguage: logoSession.deliveredLanguage,
                            logoURL: feature.logoURL, localized: card.catalogTitle,
                            original: card.subtitle ?? card.originalTitle ?? card.catalogTitle),
      // Arrives with the mark, as the other name does: alone it changed under the logo.
      country: shown == .empty ? nil : card.country.map { CountryName.localized($0) })
    caption.text = line
    caption.setHiddenOnce(line?.isEmpty ?? true)
    // With no line under the logo the facts stand twice as far from it (Sasha,
    // 2026-12-17: «увеличь отступ … вдвое»); a caption keeps hugging the logo.
    words.setCustomSpacing(caption.isHidden ? Self.markGap * 2 : Self.markGap, after: mark)
#if DEBUG
    if DebugTrace.hero { print("[HomeHero] caption id=\(card.id) mark=\(shown) line=\(line ?? "nil") hidden=\(caption.isHidden)") }
#endif
    // Under a logo it wraps at the logo's edge (230 pt at least, as on the title page);
    // under the name, at the words' column.
    // Carrying the country it keeps the words' width, as the title page's does.
    let carriesCountry = card.country?.isEmpty == false
    captionWidth.constant = shown == .logo && !carriesCountry
      ? max(logoWidth.constant, 230) : wordsWidth.constant
  }

  /// Logo (or name) to the line under it.
  private static let markGap: CGFloat = 12

  /// The facts («Сериал 2026», «16 декабря 2026», genres) in the title page's ink: the
  /// text colour at `SecondaryLabelMetrics.metaOpacity`, blended plus-lighter with the
  /// picture as `HeroVibrantLabel` does there (Sasha, 2026-12-17: the banner's were
  /// plain white). No shadow under blended words, as on the title page. Scores keep
  /// their white digits and the shadow. Increase Contrast: plain, with the shadow.
  private func styleMeta() {
    // Plus-lighter only ever lightens: dark words on a light page would vanish in it.
    let onLight = traitCollection.userInterfaceStyle == .light
    let vibrant = traitCollection.accessibilityContrast != .high && !onLight
    for view in meta.arrangedSubviews {
      if let label = view as? UILabel {
        label.textColor = Self.ink(SecondaryLabelMetrics.metaOpacity)
        label.alpha = vibrant ? Self.vibrantOpacity : 1
        label.layer.compositingFilter = vibrant ? "plusL" : nil
        applyMetaShadow(to: label, on: !vibrant && !onLight)
      } else {
        applyMetaShadow(to: view, on: !onLight)
      }
    }
  }

  /// White over a picture or a dark page, black on a light page with no picture.
  private static func ink(_ alpha: CGFloat) -> UIColor {
    UIColor { UIColor(white: $0.userInterfaceStyle == .light ? 0 : 1, alpha: alpha) }
  }

  /// What does not follow the appearance by itself. The words' shadow lifts white off a
  /// picture; under black words it is only dirt.
  private func styleForAppearance() {
    let opacity: Float = traitCollection.userInterfaceStyle == .light ? 0 : 0.32
    for label in [titleLabel, caption, overview] { label.layer.shadowOpacity = opacity }
    // The system's dots are white in both appearances.
    let onLight = traitCollection.userInterfaceStyle == .light
    pageControl.currentPageIndicatorTintColor = onLight ? Self.ink(0.85) : nil
    pageControl.pageIndicatorTintColor = onLight ? Self.ink(0.3) : nil
  }

  /// See `TVPageHeroCarousel.updateInk`.
  func setOverPicture(_ over: Bool, animated: Bool) {
    let style: UIUserInterfaceStyle = over ? .dark : .unspecified
    guard overrideUserInterfaceStyle != style else { return }
    guard animated, window != nil, !UIAccessibility.isReduceMotionEnabled else {
      overrideUserInterfaceStyle = style
      return
    }
    // The buttons too: no layout moves, and focus stays on the button that has it.
    UIView.transition(with: contentView, duration: 0.22,
                      options: [.transitionCrossDissolve, .allowUserInteraction]) {
      self.overrideUserInterfaceStyle = style
    }
  }

  /// `HeroVibrantLabel.opacity` (the app target's), the title page's facts.
  private static let vibrantOpacity: CGFloat = 0.78

  private func applyMetaShadow(to view: UIView, on: Bool) {
    view.layer.shadowColor = UIColor.black.cgColor
    view.layer.shadowOpacity = on ? 0.32 : 0
    view.layer.shadowRadius = 7
    view.layer.shadowOffset = CGSize(width: 0, height: 2)
  }


  // MARK: Buttons

  private func configureButtons() {
    // Plain glass like its neighbours: only focus turns a button white. Prominent glass
    // kept Play white at rest, which read as focus sitting on two buttons. The title
    // page's row is the same glass since 2026-12-16 (`mediaActionGlassStyle`).
    var play = UIButton.Configuration.glass()
    play.imagePadding = MediaActionMetrics.contentSpacing
    play.cornerStyle = .capsule
    // One line, like the detail page's Play. A wrapping title made Play's width depend on
    // its own bounds: back from the player, with «Продолжить …» and the bar, the row kept
    // 43 pt it no longer needed and stretched Bookmark into a capsule (round 15).
    play.titleLineBreakMode = .byTruncatingTail
    play = TVHeroButtonStyle.sized(play)
    playLeadingInset = play.contentInsets.leading
    playButton.configuration = play
    playButton.accessibilityIdentifier = "piratic.hero.play"
    playButton.addAction(UIAction { [weak self] _ in
      guard let self, let feature = self.shownFeature else { return }
      guard !PlayLaunchingState.shared.isLaunching(id: feature.card.id) else { return }
      self.onPlay?(feature)
    }, for: .primaryActionTriggered)

    bookmarkButton.onMenuWillShow = { [weak self] in
      self?.bookmarkMenuOpen = true
      self?.updateTimer()
    }
    bookmarkButton.onMenuDidEnd = { [weak self] in
      self?.bookmarkMenuOpen = false
      self?.updateTimer()
    }
    var bookmark = UIButton.Configuration.glass()
    bookmark.image = UIImage(systemName: "bookmark")
    bookmark.cornerStyle = .capsule
    // A menu button may grow a pull-down indicator beside its glyph; the circle has
    // none (a wide Bookmark capsule was seen once after the player, round 15).
    bookmark.indicator = .none
    // Outline ↔ filled as the title page's circle swaps it (SwiftUI
    // `.contentTransition(.symbolEffect(.replace))`): the configuration's own symbol
    // transition, run by UIKit when `image` changes (Sasha, 2026-12-16).
    bookmark.symbolContentTransition = UISymbolContentTransition(.replace)
    bookmarkButton.configuration = TVHeroButtonStyle.sized(bookmark, circle: true)
    bookmarkButton.accessibilityIdentifier = "piratic.hero.bookmark"
    bookmarkButton.showsMenuAsPrimaryAction = true
    bookmarkButton.addAction(UIAction { [weak self] _ in
      guard let self, let feature = self.shownFeature,
            let quick = self.bookmarkEntries.flatMap({ MediaCardContextEntry.quickBookmark(in: $0(feature)) })
      else { return }
      quick.handler()
    }, for: .primaryActionTriggered)
    bookmarkButton.preferredMenuElementOrder = .fixed
    bookmarkButton.menuOpensUpward = true
    bookmarkButton.menu = bookmarkMenu

    var details = UIButton.Configuration.glass()
    details.cornerStyle = .capsule
    detailsButton.configuration = TVHeroButtonStyle.sized(details)
    detailsButton.accessibilityIdentifier = "piratic.hero.details"
    detailsButton.addAction(UIAction { [weak self] _ in
      guard let self, let feature = self.shownFeature else { return }
      self.onDetails?(feature)
    }, for: .primaryActionTriggered)

    var next = UIButton.Configuration.glass()
    next.image = UIImage(systemName: "chevron.right")
    next.cornerStyle = .capsule
    nextButton.configuration = TVHeroButtonStyle.sized(next, circle: true)
    nextButton.accessibilityIdentifier = "piratic.hero.next"
    // On a light page with no picture; over a picture the cell is dark (`setOverPicture`).
    restingFills = [playButton, bookmarkButton, detailsButton, nextButton].map { TVRestingFill($0) }
    nextButton.addAction(UIAction { [weak self] _ in
      self?.carousel?.step(1)
    }, for: .primaryActionTriggered)
  }

  /// Built when it opens (`bookmarkMenuElements`).
  private lazy var bookmarkMenu = UIMenu(children: [
    UIDeferredMenuElement.uncached { [weak self] completion in
      guard let self, let feature = self.shownFeature else { return completion([]) }
      completion(self.bookmarkMenuElements(for: feature))
    }
  ])

  /// The bookmark folders among a title's entries, and what goes with them (New Folder).
  private static func folderMenu(in entries: [MediaCardContextEntry])
    -> (folders: [MediaCardContextAction], footer: [MediaCardContextAction]) {
    for entry in entries {
      if case .submenu(_, _, _, let children, let footer) = entry { return (children, footer) }
    }
    return ([], [])
  }

  /// The title's folders, for the viewer who has several. The menu opens over the button, so
  /// New Folder is on top and the folders are next to the button (Sasha, 2026-12-27).
  private func bookmarkMenuElements(for feature: TVPageFeature) -> [UIMenuElement] {
    let (folders, footer) = Self.folderMenu(in: bookmarkEntries?(feature) ?? [])
    return BookmarkFolderMenu.elements(folders: folders, footer: footer,
                                       emptyText: appliedLabels?.noBookmarkFolders,
                                       opensUpward: true) { [weak self] id in
      self?.bookmarkButton.flipCheck(id)
    }
  }

  // MARK: Play

  private var playGlyph = "play.fill"
  private var paintedPlayFont: UIFont?
  /// Play's own inset, before its glyph is centred in the slot.
  private var playLeadingInset: CGFloat = 0

  /// The same word on every title: «Продолжить» on a started one is wider, and the buttons
  /// after it jumped as the titles turned (Sasha, 2026-12-27). No resume bar for the same
  /// reason. VoiceOver still says it.
  private func applyPlay(_ play: MediaActionAppearance?) {
    let title = appliedLabels?.play
    if playButton.configuration?.title != title { playButton.configuration?.title = title }
    playButton.accessibilityLabel = play?.accessibilityLabel ?? appliedLabels?.play
    let glyph = play?.systemImage ?? "play.fill"
    if glyph != playGlyph || paintedPlayFont == nil {
      playGlyph = glyph
      paintPlayImage()
    }
    applyPlayLaunching()
  }

  private func applyPlayLaunching() {
    let launching = shownFeature.map { PlayLaunchingState.shared.isLaunching(id: $0.card.id) } ?? false
    guard playButton.configuration?.showsActivityIndicator != launching else { return }
    var config = playButton.configuration
    config?.showsActivityIndicator = launching
    playButton.configuration = config
  }

  private func observePlayLaunching() {
    if launchingObserver == nil {
      launchingObserver = NotificationCenter.default.addObserver(
        forName: PlayLaunchingState.didChange, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.applyPlayLaunching() }
      }
    }
    applyPlayLaunching()
  }

  private func stopObservingPlayLaunching() {
    if let launchingObserver {
      NotificationCenter.default.removeObserver(launchingObserver)
      self.launchingObserver = nil
    }
  }

  private func paintPlayImage() {
    paintedPlayFont = playButton.titleLabel?.font
    let symbol = UIImage(systemName: playGlyph, withConfiguration: TVHeroButtonStyle.symbolConfiguration)
    guard var config = playButton.configuration else { return }
    let look = MediaActionAppearance(id: .play, chrome: .playPill, systemImage: playGlyph,
                                     accessibilityLabel: "")
    TVHeroButtonStyle.setGlyph(symbol, of: look, leading: playLeadingInset, in: &config)
    playButton.configuration = config
  }

  private var appliedLabels: TVPageHero.Labels?

  private func apply(_ labels: TVPageHero.Labels) {
    guard labels != appliedLabels else { return }
    appliedLabels = labels
    applyPlay(shownFeature?.play)
    detailsButton.configuration?.title = labels.details
    bookmarkButton.accessibilityLabel = labels.bookmark
    nextButton.accessibilityLabel = labels.next
    nextButton.setHiddenOnce((carousel?.features.count ?? 0) < 2)
  }

  /// Left / Right past the ends of the button row turns the page and keeps the button:
  /// Right on Next is the next title, Left on Play the previous one (Plozz's
  /// `HeroCarouselFocus`). Nothing else is there to move to, so the engine reports a
  /// failed move; that report is the whole mechanism — no focus routing of our own.
  private func focusMovementFailed(_ context: UIFocusUpdateContext?) {
    guard let context, let carousel,
          let view = context.previouslyFocusedItem as? UIView, view.isDescendant(of: buttons) else { return }
    let visible = buttons.arrangedSubviews.filter { !$0.isHidden }
    if context.focusHeading.contains(.right), view === visible.last {
      carousel.step(1)
    } else if context.focusHeading.contains(.left), view === visible.first {
      carousel.step(-1)
    }
  }

  /// How much further than the page the words and buttons rise when focus goes down
  /// (Plozz's `recedeContentLift`, 170 pt of 1080): the gap to the row opens as the
  /// page scrolls, so the hero leaves ahead of the row instead of riding on it.
  private static let recedeLift: CGFloat = 0.12

  /// Scrolled down, the words rise ahead of the page, over the dimmed picture, in step
  /// with the scroll. They never fade: the buttons have to stay focusable for Up to
  /// reach them.
  func apply(recede: CGFloat) {
    let share = UIAccessibility.isReduceMotionEnabled ? 0 : Self.recedeLift * recede
    let lift = -((window?.bounds.height ?? bounds.height) * share).rounded()
    let transform = CGAffineTransform(translationX: 0, y: lift)
    // On the views themselves, not the content view: the cell lays its content view
    // out by `frame`, which cancels a translation on it (the lift never showed).
    for view in [words, buttons, pageControl] where view.transform != transform {
      view.transform = transform
    }
  }

  // MARK: Timer

  func restartDwell() {
    timer.currentProgress = 0
  }

  /// The Bookmark menu is open: the title under it must not turn — a toggle meant for
  /// one title landed on the next one (round 14, 2026-10-25).
  private var bookmarkMenuOpen = false
  private var paintedBookmarkGlyph = "bookmark"

  /// Focus is in a presentation over the page — a sheet like What's New, an alert: the
  /// title under it must not turn unseen (Sasha, 2026-10-26). Read from where focus is,
  /// not from `presentedViewController`, which is still set while a sheet animates
  /// away after focus has already come back. A SwiftUI button's focus item is not a
  /// view, so the item is walked up its focus environments to the first one that is.
  private var isCoveredByPresentation: Bool {
    var environment: UIFocusEnvironment? = UIFocusSystem.focusSystem(for: self)?.focusedItem
    while let item = environment, !(item is UIView) { environment = item.parentFocusEnvironment }
    guard let focused = environment as? UIView else { return false }
    return Self.presentationRoot(of: focused) !== Self.presentationRoot(of: self)
  }

  /// The outermost controller of the presentation a view is in: the window's root, or
  /// the controller presented over it.
  private static func presentationRoot(of view: UIView) -> UIViewController? {
    var responder: UIResponder? = view
    while let next = responder, !(next is UIViewController) { responder = next.next }
    var controller = responder as? UIViewController
    while let parent = controller?.parent { controller = parent }
    return controller
  }

  func updateTimer() {
    guard let carousel else { return }
    if window != nil, carousel.advances, !bookmarkMenuOpen, !isCoveredByPresentation {
      timer.resumeTimer()
    } else {
      timer.pauseTimer()
    }
  }

  private static func weightedFont(_ style: UIFont.TextStyle, _ weight: UIFont.Weight) -> UIFont {
    let descriptor = UIFont.preferredFont(forTextStyle: style).fontDescriptor
      .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
    return UIFont(descriptor: descriptor, size: 0)
  }
}

extension TVPageHeroCell: @MainActor UIPageControlTimerProgressDelegate {
  /// The carousel commits the dot when the new artwork is ready.
  func pageControlTimerProgress(_ progress: UIPageControlTimerProgress, shouldAdvanceToPage page: Int) -> Bool {
    guard let carousel, carousel.advances else { return false }
    // Once this callback is over: a turn made inside it restarts and pauses the timer that is
    // calling, and the banner could stop turning by itself (tvOS 27.3, 2026-12-27).
    DispatchQueue.main.async { [weak carousel] in
      guard let carousel, carousel.advances else { return }
      carousel.move(to: page, direction: 1)
    }
    return false
  }
}
#endif

#if os(tvOS)
private extension UIView {
  /// `isHidden` written only when it changes. A stack view counts every `isHidden = true`
  /// made inside an animation block, and one `false` then no longer shows the view: the
  /// caption under the logo stayed hidden from the second page turn on (Sasha,
  /// 2026-11-08) — page turns repaint inside `UIView.transition`.
  func setHiddenOnce(_ hidden: Bool) {
    if isHidden != hidden { isHidden = hidden }
  }
}
#endif
