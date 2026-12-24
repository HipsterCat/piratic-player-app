//
//  HeroFlight.swift
//  PiraticUI
//
//  The Home banner opening into its title page (iPhone, iPad; Sasha, 2026-12-24). The page
//  comes out of the banner with the system zoom (`HeroZoomSource`): the banner's picture is
//  the page's own, at the same place, so it stands still while the page opens downwards.
//  What does change place — the title logo and the line under it — flies from where it is
//  on the banner to where it is on the page, and back.
//
//  Apple API limitation: a navigation transition pairs one source view with the whole
//  page. The system zoom has no way to pair a logo with a logo, `matchedGeometryEffect`
//  does not reach across a push, and custom `NavigationTransition`s are not allowed
//  (iOS 27). So the words fly on a layer of their own over both pages (`HeroFlightStage`),
//  and the banner's and the page's own copies are hidden for as long as it lasts.
//
//  Core Animation runs the flight, as it runs the zoom. Stepped from the main thread it
//  stood still on the first open after a launch: the page's rows and its details hold the
//  thread for 0.2–0.4 s at a time just as the zoom sets off (2026-12-24).
//

import SwiftUI

public enum HeroFlightPart: Hashable, Sendable, CaseIterable {
  case logo
  case caption
}

/// Which copy of the words this is.
public enum HeroFlightEnd: Hashable, Sendable {
  case banner
  case page
}

/// A title's words at one end (`TitleLogoSlot`).
public struct HeroFlightSpot: Equatable, Sendable {
  var id: Int
  var end: HeroFlightEnd

  public init(id: Int, end: HeroFlightEnd) {
    self.id = id
    self.end = end
  }
}

public extension EnvironmentValues {
  /// Set on the copy of the words that flies: it is drawn, and reports nothing back.
  @Entry var isHeroFlightCopy = false
}

/// How a copy that rests at one rectangle is drawn to look as if it were at another.
struct HeroFlightPath: Equatable {
  var scale: CGFloat = 1
  var offset: CGSize = .zero

  /// The same logo has the same proportions on both sides and is scaled. Anything else — a
  /// lettered name wrapped otherwise, a caption — keeps its size and only moves.
  /// `anchorX`: 0 for words set from the leading edge, 0.5 for the phone's centred ones.
  init(from rest: CGRect, to target: CGRect, anchorX: CGFloat, scales: Bool) {
    guard rest.width > 0, rest.height > 0, target.width > 0, target.height > 0 else { return }
    if scales, Self.isSameShape(rest, target) { scale = target.width / rest.width }
    let from = Self.anchor(of: rest, anchorX), to = Self.anchor(of: target, anchorX)
    offset = CGSize(width: to.x - from.x, height: to.y - from.y)
  }

  init() {}

  static func isSameShape(_ a: CGRect, _ b: CGRect) -> Bool {
    guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
    return abs((b.width / b.height) / (a.width / a.height) - 1) < 0.05
  }

  /// The point that is moved, and scaled about: on the words' top edge.
  static func anchor(of rect: CGRect, _ anchorX: CGFloat) -> CGPoint {
    CGPoint(x: rect.minX + rect.width * anchorX, y: rect.minY)
  }

  /// Where words of `size` are drawn with their anchor at `anchor`: a flight turned back
  /// half way starts from there.
  static func place(of size: CGSize, anchor: CGPoint, anchorX: CGFloat, scale: CGFloat) -> CGRect {
    CGRect(x: anchor.x - size.width * scale * anchorX, y: anchor.y,
           width: size.width * scale, height: size.height * scale)
  }

  /// An end without the line under its logo (a banner may have none): the other end's goes
  /// with the logo, as far under it as it rests. Left in its place, the logo flew over it.
  static func captionUnderLogo(_ caption: CGRect, logo: CGRect, ownLogo: CGRect) -> CGRect {
    caption.offsetBy(dx: ownLogo.minX - logo.minX, dy: ownLogo.maxY - logo.maxY)
  }
}

#if os(iOS) || os(visionOS)
import UIKit

@MainActor
@Observable
public final class HeroFlight {
  public static let shared = HeroFlight()

  /// iOS 27, where the zoom was checked with the flight; before it the page slides in as
  /// it always has.
  public static var isAvailable: Bool {
    if #available(iOS 27, visionOS 27, *) { return true }
    return false
  }

  /// The banner the open title's page grows out of (`heroZoomSource`). Nil: a plain push.
  @ObservationIgnored public private(set) var zoomSourceID: String?

  /// Less than a quarter of a point is left of the way by then.
  private static let settled: TimeInterval = 0.75

  /// The title whose words are in the air: its own copies, the banner's and the page's,
  /// are hidden meanwhile.
  private(set) var flyingID: Int?

  /// Every copy that said where it is: a title can stand on two banners at once (Home and
  /// a section kept behind it), and the one in a window is the one on screen.
  @ObservationIgnored private var probes: [WeakProbe] = []
  /// Where the banner's words were when the page opened, and the words: on the way back
  /// Home is not in a window yet when the flight has to start.
  @ObservationIgnored private var takeoff: (id: Int, window: CGSize, words: HeroFlightWords)?
  /// The banner last tapped: a section's page and Home each have one.
  @ObservationIgnored fileprivate var pressedBanner: String?
  @ObservationIgnored private var flight: Flight?
  @ObservationIgnored private var stage: HeroFlightStage?
  @ObservationIgnored private var clock: HeroFlightClock?

  private struct Flight {
    let id: Int
    let end: HeroFlightEnd
    /// Off the ground: an opening one waits on the banner until the page is laid out.
    var isUnderway = false
    /// By the frames shown since it set off, or since it began to wait.
    var since: CFTimeInterval?
  }

  private struct WeakProbe { weak var probe: HeroFlightProbe.Probe? }

  // MARK: Open

  /// The banner's title is about to be pushed.
  public func willOpen(_ id: Int) {
    zoomSourceID = Self.isAvailable ? pressedBanner : nil
    land()
    takeoff = nil
    guard Self.isAvailable, !UIAccessibility.isReduceMotionEnabled,
          let window = self.window(for: id, end: .banner) else { return }
    let words = self.words(for: id, end: .banner)
    guard words[.logo] != nil else { return }
    takeoff = (id, window.bounds.size, words)
    let stage = HeroFlightStage(in: window)
    stage.stand(words)
    start(Flight(id: id, end: .page), on: stage)
  }

  /// The page has laid its words out. Said from the layout itself, so the flight is in the
  /// same commit as the page's first frame and sets off with the zoom.
  fileprivate func pageLaidOut(_ id: Int) {
    guard let flight, flight.id == id, flight.end == .page, !flight.isUnderway,
          let takeoff, takeoff.id == id else { return }
    let page = words(for: id, end: .page)
    guard page[.logo] != nil else { return }
    setOff(from: takeoff.words, to: page)
  }

  // MARK: Close

  /// The page is being popped by its Back button (not by a finger, which moves the page
  /// itself).
  fileprivate func willClose(_ id: Int) {
    // Opened and closed at once: back from wherever the words have got to.
    let reached = flight?.id == id ? stage?.reached() : nil
    land()
    guard Self.isAvailable, !UIAccessibility.isReduceMotionEnabled,
          let window = self.window(for: id, end: .page),
          let takeoff, takeoff.id == id, takeoff.window == window.bounds.size,
          bannerStillHas(id) else { return }
    var page = words(for: id, end: .page)
    // Scrolled away: nothing to bring back.
    guard let logo = page[.logo], logo.frame.maxY > 0,
          logo.frame.minY < window.bounds.height else { return }
    for (part, frame) in reached ?? [:] { page[part]?.frame = frame }
    start(Flight(id: id, end: .banner), on: HeroFlightStage(in: window))
    setOff(from: page, to: landing(id, takeoff.words))
  }

  /// The banner's words as they are now — a logo may have come in place of the lettered
  /// name since — standing where they stood: on the same bottom line.
  private func landing(_ id: Int, _ takeoff: HeroFlightWords) -> HeroFlightWords {
    var words = takeoff
    for (part, word) in takeoff {
      guard let probe = probes.last(where: { $0.probe?.isOf(id, part, .banner) == true })?.probe,
            let spot = probe.spot, probe.view.bounds.width > 0, probe.view.bounds.height > 0 else { continue }
      let size = probe.view.bounds.size
      words[part] = HeroFlightWord(
        frame: CGRect(x: word.frame.minX + (word.frame.width - size.width) * word.anchorX,
                      y: word.frame.maxY - size.height, width: size.width, height: size.height),
        anchorX: word.anchorX, copy: spot.copy)
    }
    return words
  }

  /// The page leaves in another way: under a finger, or with its tab.
  fileprivate func pageLeaves(_ id: Int) {
    if flight?.id == id { land() }
  }

  // MARK: Flight

  private func start(_ flight: Flight, on stage: HeroFlightStage) {
    self.flight = flight
    self.stage = stage
    flyingID = flight.id
    clock = HeroFlightClock { [weak self] in self?.tick(at: $0) }
  }

  private func setOff(from start: HeroFlightWords, to end: HeroFlightWords) {
    stage?.fly(from: start.withCaption(of: end), to: end.withCaption(of: start))
    flight?.isUnderway = true
    flight?.since = nil
  }

  /// The flight itself needs nothing from here. This follows a page that is laid out anew
  /// under it (what arrives on it moves its logo) and ends the flight; both can be late.
  private func tick(at time: CFTimeInterval) {
    guard let flight, let stage, let window = stage.superview,
          window.bounds.size == stage.bounds.size else { return land() }
    if self.flight?.since == nil { self.flight?.since = time }
    let elapsed = time - (self.flight?.since ?? time)
    if flight.end == .page {
      if flight.isUnderway {
        stage.follow(words(for: flight.id, end: .page))
      } else {
        pageLaidOut(flight.id)
        // The page has no such logo: its words stand where they rest.
        if elapsed > 1 { land() }
        return
      }
    } else if !bannerStillHas(flight.id) {
      return land()
    }
    if elapsed >= Self.settled { land() }
  }

  /// Both copies back at rest in their own places; the one not on screen unseen.
  private func land() {
    clock?.stop()
    clock = nil
    flight = nil
    stage?.removeFromSuperview()
    stage = nil
    if flyingID != nil { flyingID = nil }
  }

  // MARK: Places

  fileprivate func register(_ probe: HeroFlightProbe.Probe) {
    guard !probes.contains(where: { $0.probe === probe }) else { return }
    probes.removeAll { $0.probe == nil }
    probes.append(WeakProbe(probe: probe))
  }

  private func probe(_ id: Int, _ part: HeroFlightPart, _ end: HeroFlightEnd) -> HeroFlightProbe.Probe? {
    probes.last { $0.probe?.isOf(id, part, end) == true && $0.probe?.view.window != nil }?.probe
  }

  /// The banner may have turned to its next title under the page, or turn as it comes back:
  /// the words flew over that title's own (2026-12-24). Without them the page takes its
  /// words away with it. Home need not be in a window yet.
  private func bannerStillHas(_ id: Int) -> Bool {
    probes.contains { $0.probe?.isOf(id, .logo, .banner) == true && $0.probe?.parent != nil }
  }

  private func window(for id: Int, end: HeroFlightEnd) -> UIWindow? {
    probe(id, .logo, end)?.view.window
  }

  private func words(for id: Int, end: HeroFlightEnd) -> HeroFlightWords {
    var words = HeroFlightWords()
    for part in HeroFlightPart.allCases {
      guard let probe = probe(id, part, end), let spot = probe.spot, let view = probe.view,
            view.bounds.width > 0, view.bounds.height > 0 else { continue }
      words[part] = HeroFlightWord(frame: view.convert(view.bounds, to: nil),
                                   anchorX: spot.centered ? 0.5 : 0, copy: spot.copy)
    }
    return words
  }
}

/// The logo or the caption at one end of the flight. No `copy`: only a place.
private struct HeroFlightWord {
  var frame: CGRect
  var anchorX: CGFloat
  var copy: AnyView?
}

private typealias HeroFlightWords = [HeroFlightPart: HeroFlightWord]

private extension HeroFlightWords {
  /// With a place for the other end's line when there is none here: under the logo.
  func withCaption(of other: HeroFlightWords) -> HeroFlightWords {
    guard self[.caption] == nil, let caption = other[.caption],
          let logo = other[.logo], let ownLogo = self[.logo] else { return self }
    var words = self
    words[.caption] = HeroFlightWord(
      frame: HeroFlightPath.captionUnderLogo(caption.frame, logo: logo.frame, ownLogo: ownLogo.frame),
      anchorX: caption.anchorX, copy: nil)
    return words
  }
}

/// The words in the air, over everything in the window. Each stands at its destination and
/// is animated there from where it set off, so a destination that moves is followed at once
/// and nothing is left to do at the end.
private final class HeroFlightStage: UIView {
  private static let motion: TimeInterval = 0.5
  private var words: [HeroFlightPart: Word] = [:]

  init(in window: UIWindow) {
    super.init(frame: window.bounds)
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
    window.addSubview(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The banner's words where they are, until the page is laid out.
  func stand(_ start: HeroFlightWords) {
    UIView.performWithoutAnimation {
      for (part, word) in start { words[part] = Word(leaving: word, arriving: nil, in: self) }
    }
  }

  func fly(from start: HeroFlightWords, to end: HeroFlightWords) {
    UIView.performWithoutAnimation {
      for part in HeroFlightPart.allCases {
        words[part]?.removeFromSuperview()
        words[part] = nil
        guard let leaving = start[part], let arriving = end[part] else { continue }
        let word = Word(leaving: leaving, arriving: arriving, in: self)
        words[part] = word
        word.fly(scales: part == .logo, duration: Self.motion)
      }
    }
  }

  /// The page is laid out anew: the words go where it has them now.
  func follow(_ end: HeroFlightWords) {
    UIView.performWithoutAnimation {
      for (part, word) in end { words[part]?.arrive(at: word) }
    }
  }

  /// Where the words are drawn at this moment.
  func reached() -> [HeroFlightPart: CGRect] {
    words.mapValues(\.reached)
  }

  /// One of the words: a point on their top edge that is moved, with both ends' copies
  /// hung on it. The same logo is one copy, the arriving one, scaled; other words of the
  /// two ends turn into each other on the way.
  private final class Word: UIView {
    private var leaving: HeroFlightWord
    private var arriving: HeroFlightWord?
    private let leavingHost: UIHostingController<AnyView>?
    private let arrivingHost: UIHostingController<AnyView>?

    init(leaving: HeroFlightWord, arriving: HeroFlightWord?, in stage: UIView) {
      self.leaving = leaving
      self.arriving = arriving
      leavingHost = leaving.copy.map(Self.host)
      arrivingHost = arriving?.copy.map(Self.host)
      super.init(frame: .zero)
      let rest = arriving ?? leaving
      center = HeroFlightPath.anchor(of: rest.frame, rest.anchorX)
      stage.addSubview(self)
      hang(leavingHost, leaving)
      if let arriving { hang(arrivingHost, arriving) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func host(_ copy: AnyView) -> UIHostingController<AnyView> {
      let host = UIHostingController(rootView: copy)
      host.safeAreaRegions = []
      host.view.backgroundColor = .clear
      return host
    }

    private func hang(_ host: UIHostingController<AnyView>?, _ word: HeroFlightWord) {
      guard let view = host?.view else { return }
      view.frame = CGRect(x: -word.frame.width * word.anchorX, y: 0,
                          width: word.frame.width, height: word.frame.height)
      if view.superview == nil { addSubview(view) }
      // Drawn now, to be in the commit the zoom is in.
      view.layoutIfNeeded()
    }

    func fly(scales: Bool, duration: TimeInterval) {
      guard let arriving else { return }
      let path = HeroFlightPath(from: arriving.frame, to: leaving.frame, anchorX: arriving.anchorX, scales: scales)
      let move = Self.spring("position", duration)
      move.isAdditive = true
      move.fromValue = NSValue(cgPoint: CGPoint(x: path.offset.width, y: path.offset.height))
      move.toValue = NSValue(cgPoint: .zero)
      layer.add(move, forKey: "move")
      if scales, HeroFlightPath.isSameShape(arriving.frame, leaving.frame) {
        leavingHost?.view.removeFromSuperview()
        let grow = Self.spring("transform.scale", duration)
        grow.fromValue = path.scale
        grow.toValue = 1
        layer.add(grow, forKey: "grow")
      } else {
        // Twice as fast as they move: two lines in one place are hard to look at.
        fade(leavingHost, from: 1, to: 0, duration / 2)
        fade(arrivingHost, from: 0, to: 1, duration / 2)
      }
    }

    private func fade(_ host: UIHostingController<AnyView>?, from: Float, to: Float, _ duration: TimeInterval) {
      guard let layer = host?.view.layer else { return }
      let fade = Self.spring("opacity", duration)
      fade.fromValue = from
      fade.toValue = to
      layer.opacity = to
      layer.add(fade, forKey: "fade")
    }

    private static func spring(_ keyPath: String, _ duration: TimeInterval) -> CASpringAnimation {
      let spring = CASpringAnimation(perceptualDuration: duration, bounce: 0)
      spring.keyPath = keyPath
      spring.duration = spring.settlingDuration
      return spring
    }

    func arrive(at word: HeroFlightWord) {
      guard let old = arriving, old.copy != nil else { return }
      arriving = word
      // The words themselves, when they changed on the page (a country joining the line).
      if let copy = word.copy { arrivingHost?.rootView = copy }
      guard word.frame != old.frame else { return }
      center = HeroFlightPath.anchor(of: word.frame, word.anchorX)
      hang(arrivingHost, word)
    }

    var reached: CGRect {
      let shown = layer.presentation() ?? layer
      let word = arriving ?? leaving
      return HeroFlightPath.place(of: word.frame.size, anchor: shown.position, anchorX: word.anchorX,
                                  scale: shown.value(forKeyPath: "transform.scale.x") as? CGFloat ?? 1)
    }
  }
}

/// The whole banner as the source of the system zoom, with the part of its picture under
/// the status bar: as wide as the page and at its top, so the page's picture lies exactly
/// on the banner's and the page only opens downwards.
struct HeroZoomSource: ViewModifier {
  let topBleed: CGFloat
  let id: String
  @Environment(\.zoomTransitionNamespace) private var namespace

  func body(content: Content) -> some View {
    if HeroFlight.isAvailable, let namespace {
      content
        .padding(.top, topBleed)
        .matchedTransitionSource(id: id, in: namespace)
        .padding(.top, -topBleed)
    } else {
      content
    }
  }

  static func pressed(_ id: String) { HeroFlight.shared.pressedBanner = id }
}

/// The screen's frames for as long as a flight lasts.
@MainActor
private final class HeroFlightClock: NSObject {
  private let onFrame: (CFTimeInterval) -> Void
  private var link: CADisplayLink?

  init(onFrame: @escaping (CFTimeInterval) -> Void) {
    self.onFrame = onFrame
    super.init()
    let link = CADisplayLink(target: self, selector: #selector(frame))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  /// The link holds its target: without this it never ends.
  func stop() {
    link?.invalidate()
    link = nil
  }

  @objc private func frame(_ link: CADisplayLink) { onFrame(link.timestamp) }
}

private struct HeroFlightModifier<Copy: View>: ViewModifier {
  let id: Int
  let part: HeroFlightPart
  let end: HeroFlightEnd
  let centered: Bool
  let copy: () -> Copy

  func body(content: Content) -> some View {
    let isFlying = HeroFlight.shared.flyingID == id
    content
      // At once: a change of the words in the same update brings an animation of its own.
      .animation(nil) { $0.opacity(isFlying ? 0 : 1) }
      // Asked for its place only when a flight starts: nothing is measured as the page
      // scrolls.
      .background(HeroFlightProbe(id: id, part: part, end: end, centered: centered,
                                  copy: { AnyView(copy()) }).allowsHitTesting(false))
  }
}

private struct HeroFlightProbe: UIViewControllerRepresentable {
  let id: Int
  let part: HeroFlightPart
  let end: HeroFlightEnd
  let centered: Bool
  let copy: () -> AnyView

  func makeUIViewController(context: Context) -> Probe { Probe() }

  func updateUIViewController(_ probe: Probe, context: Context) {
    let copy = copy, environment = context.environment
    probe.spot = Spot(id: id, part: part, end: end, centered: centered) {
      AnyView(copy().environment(\.isHeroFlightCopy, true).environment(\.self, environment))
    }
    HeroFlight.shared.register(probe)
  }

  struct Spot {
    let id: Int
    let part: HeroFlightPart
    let end: HeroFlightEnd
    let centered: Bool
    let makeCopy: () -> AnyView
    var copy: AnyView { makeCopy() }
  }

  final class Probe: UIViewController {
    var spot: Spot?

    func isOf(_ id: Int, _ part: HeroFlightPart, _ end: HeroFlightEnd) -> Bool {
      guard let spot else { return false }
      return spot.id == id && spot.part == part && spot.end == end
    }

    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
      view.isAccessibilityElement = false
    }

    /// The page's logo speaks for the page.
    private var pageID: Int? {
      guard let spot, spot.end == .page, spot.part == .logo else { return nil }
      return spot.id
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      if let pageID { HeroFlight.shared.pageLaidOut(pageID) }
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      guard let pageID else { return }
      var page: UIViewController = self
      while let parent = page.parent, !(parent is UINavigationController) { page = parent }
      let left = page.navigationController.map { !$0.viewControllers.contains(page) } ?? true
      // The zoom takes the page off the stack before it tells it so.
      if animated, transitionCoordinator?.isInteractive != true, page.isMovingFromParent || left {
        HeroFlight.shared.willClose(pageID)
      } else {
        HeroFlight.shared.pageLeaves(pageID)
      }
    }
  }
}
#endif

public extension View {
  /// Words that are on the Home banner and on the title page both (`HeroFlight`). `id` nil:
  /// a page not opened from the banner. No-op on tvOS and the Mac.
  func heroFlight(_ part: HeroFlightPart, id: Int?, end: HeroFlightEnd, centered: Bool) -> some View {
    heroFlight(part, id: id, end: end, centered: centered) { self }
  }

  /// `copy`: the same words as they are now, for a view that keeps state of its own.
  @ViewBuilder
  func heroFlight(_ part: HeroFlightPart, id: Int?, end: HeroFlightEnd, centered: Bool,
                  @ViewBuilder copy: @escaping () -> some View) -> some View {
#if os(iOS) || os(visionOS)
    if let id, HeroFlight.isAvailable {
      modifier(HeroFlightModifier(id: id, part: part, end: end, centered: centered, copy: copy))
    } else {
      self
    }
#else
    self
#endif
  }
}
