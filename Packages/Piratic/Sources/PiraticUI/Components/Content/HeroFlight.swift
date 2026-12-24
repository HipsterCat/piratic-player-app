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
//  (iOS 27). So both copies, the banner's and the page's, travel the same path at the same
//  time while the zoom fades one into the other, and read as one.
//

import SwiftUI

public enum HeroFlightPart: Hashable, Sendable {
  case logo
  case caption
}

/// Which copy of the words this is.
public enum HeroFlightEnd: Hashable, Sendable {
  case banner
  case page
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
    let ratio = (target.width / target.height) / (rest.width / rest.height)
    if scales, abs(ratio - 1) < 0.05 { scale = target.width / rest.width }
    offset = CGSize(width: (target.minX + target.width * anchorX) - (rest.minX + rest.width * anchorX),
                    height: target.minY - rest.minY)
  }

  init() {}

  /// Part of the way: 0 at rest, 1 at the target.
  func at(_ share: CGFloat) -> HeroFlightPath {
    var path = HeroFlightPath()
    path.scale = 1 + (scale - 1) * share
    path.offset = CGSize(width: offset.width * share, height: offset.height * share)
    return path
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

  private static let motion = Spring(duration: 0.5, bounce: 0)
  /// Less than a quarter of a point is left of the way by then.
  private static let settled: TimeInterval = 0.75

  /// The title whose words are on their way, and how far: 0 on the banner, 1 on the page.
  private(set) var flyingID: Int?
  private(set) var progress: CGFloat = 0
  /// The title being opened, until its page is laid out: the page's words wait unseen.
  private(set) var awaitedID: Int?

  private struct Place: Equatable { var banner: CGRect; var page: CGRect }
  private struct Key: Hashable { var id: Int; var part: HeroFlightPart; var end: HeroFlightEnd }

  private var places: [HeroFlightPart: Place] = [:]
  /// Every copy that said where it is: a title can stand on two banners at once (Home and
  /// a section kept behind it), and the one in a window is the one on screen.
  @ObservationIgnored private var probes: [WeakProbe] = []
  /// Where the banner's words were when the page opened: on the way back Home is not in a
  /// window yet when the flight has to start.
  @ObservationIgnored private var takeoff: (id: Int, window: CGSize, frames: [HeroFlightPart: CGRect])?
  /// The banner last tapped: a section's page and Home each have one.
  @ObservationIgnored fileprivate var pressedBanner: String?
  @ObservationIgnored private var flight: Flight?
  @ObservationIgnored private var clock: HeroFlightClock?

  /// `end`: 1 to the page, 0 to the banner. `elapsed` stands until the page is laid out.
  private struct Flight {
    let id: Int
    let end: CGFloat
    var elapsed: TimeInterval = 0
    var waited: TimeInterval = 0
  }

  private struct WeakProbe { let key: Key; weak var view: UIView? }

  // MARK: Open

  /// The banner's title is about to be pushed.
  public func willOpen(_ id: Int) {
    zoomSourceID = Self.isAvailable ? pressedBanner : nil
    land()
    takeoff = nil
    guard Self.isAvailable, !UIAccessibility.isReduceMotionEnabled,
          let window = self.window(for: id, end: .banner) else { return }
    let frames = self.frames(for: id, end: .banner)
    guard frames[.logo] != nil else { return }
    takeoff = (id, window.bounds.size, frames)
    awaitedID = id
    start(Flight(id: id, end: 1))
  }

  /// The page has laid its words out. Said from the layout itself, so they are at the
  /// banner's place on the page's first frame: building the page holds the main thread, and
  /// a frame later there was no logo at all for a fifth of a second on the iPhone.
  fileprivate func pageLaidOut(_ id: Int) {
    guard awaitedID == id, flight?.id == id else { return }
    let page = frames(for: id, end: .page)
    guard page[.logo] != nil else { return }
    place(id, page: page, progress: 0)
    awaitedID = nil
  }

  // MARK: Close

  /// The page is being popped by its Back button (not by a finger, which moves the page
  /// itself).
  func willClose(_ id: Int) {
    land()
    guard Self.isAvailable, !UIAccessibility.isReduceMotionEnabled,
          let window = self.window(for: id, end: .page),
          let takeoff, takeoff.id == id, takeoff.window == window.bounds.size else { return }
    let page = self.frames(for: id, end: .page)
    // Scrolled away: nothing to bring back.
    guard let logo = page[.logo], logo.maxY > 0, logo.minY < window.bounds.height else { return }
    place(id, page: page, progress: 1)
    start(Flight(id: id, end: 0))
  }

  // MARK: Flight

  /// Both copies at one place: the banner's (0) or the page's (1).
  private func place(_ id: Int, page: [HeroFlightPart: CGRect], progress: CGFloat) {
    guard let takeoff, takeoff.id == id, page[.logo] != nil else { return }
    var places: [HeroFlightPart: Place] = [:]
    for (part, page) in page {
      if let banner = takeoff.frames[part] { places[part] = Place(banner: banner, page: page) }
    }
    // A banner without the line: the page's goes with the logo, as far under it as it
    // rests. Left in its place, it had the logo fly over it.
    if places[.caption] == nil, let caption = page[.caption], let logo = places[.logo] {
      let banner = caption.offsetBy(dx: logo.banner.minX - logo.page.minX, dy: logo.banner.maxY - logo.page.maxY)
      places[.caption] = Place(banner: banner, page: caption)
    }
    if places != self.places { self.places = places }
    if progress != self.progress { self.progress = progress }
    if flyingID != id { flyingID = id }
  }

  private func start(_ flight: Flight) {
    self.flight = flight
    clock = HeroFlightClock { [weak self] in self?.tick($0) }
  }

  /// Every frame of the flight is set here, not by a SwiftUI animation: during the system's
  /// transition an animated `offset` jumped to its end while the `scaleEffect` beside it
  /// still moved. The page is measured anew each time: what arrives on it moves its logo.
  private func tick(_ frame: TimeInterval) {
    guard var flight else { return land() }
    if flight.end == 1 {
      let page = frames(for: flight.id, end: .page)
      if page[.logo] != nil {
        place(flight.id, page: page, progress: progress)
        awaitedID = nil
      }
      if flyingID == nil {
        flight.waited += frame
        self.flight = flight
        // The page has no such logo: its words stand where they rest.
        if flight.waited > 1 { land() }
        return
      }
    }
    // A held main thread delays the flight, it does not skip a part of it.
    flight.elapsed += min(frame, 1 / 30)
    self.flight = flight
    guard flight.elapsed < Self.settled else { return land() }
    let share = CGFloat(Self.motion.value(target: 1.0, time: flight.elapsed))
    progress = flight.end == 1 ? share : 1 - share
  }

  /// Both copies at rest in their own places; the one not on screen moves unseen.
  private func land() {
    clock?.stop()
    clock = nil
    flight = nil
    if awaitedID != nil { awaitedID = nil }
    if flyingID != nil { flyingID = nil }
  }

  // MARK: Places

  func path(id: Int, part: HeroFlightPart, end: HeroFlightEnd, anchorX: CGFloat) -> HeroFlightPath {
    guard flyingID == id, let place = places[part] else { return HeroFlightPath() }
    switch end {
    case .banner:
      return HeroFlightPath(from: place.banner, to: place.page, anchorX: anchorX, scales: part == .logo)
        .at(progress)
    case .page:
      return HeroFlightPath(from: place.page, to: place.banner, anchorX: anchorX, scales: part == .logo)
        .at(1 - progress)
    }
  }

  fileprivate func register(_ view: UIView, id: Int, part: HeroFlightPart, end: HeroFlightEnd) {
    probes.removeAll { $0.view == nil || $0.view === view }
    probes.append(WeakProbe(key: Key(id: id, part: part, end: end), view: view))
  }

  private func probe(_ id: Int, _ part: HeroFlightPart, _ end: HeroFlightEnd) -> UIView? {
    let key = Key(id: id, part: part, end: end)
    return probes.last { $0.key == key && $0.view?.window != nil }?.view
  }

  private func window(for id: Int, end: HeroFlightEnd) -> UIWindow? {
    probe(id, .logo, end)?.window
  }

  private func frames(for id: Int, end: HeroFlightEnd) -> [HeroFlightPart: CGRect] {
    var frames: [HeroFlightPart: CGRect] = [:]
    for part in [HeroFlightPart.logo, .caption] {
      guard let view = probe(id, part, end),
            view.bounds.width > 0, view.bounds.height > 0 else { continue }
      frames[part] = view.convert(view.bounds, to: nil)
    }
    return frames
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
  private let onFrame: (TimeInterval) -> Void
  private var link: CADisplayLink?
  private var last: CFTimeInterval?

  init(onFrame: @escaping (TimeInterval) -> Void) {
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

  @objc private func frame(_ link: CADisplayLink) {
    let since = last.map { link.timestamp - $0 } ?? 0
    last = link.timestamp
    onFrame(since)
  }
}

private struct HeroFlightModifier: ViewModifier {
  let id: Int
  let part: HeroFlightPart
  let end: HeroFlightEnd
  let centered: Bool

  func body(content: Content) -> some View {
    let flight = HeroFlight.shared
    let path = flight.path(id: id, part: part, end: end, anchorX: centered ? 0.5 : 0)
    content
      .scaleEffect(path.scale, anchor: centered ? .top : .topLeading)
      .offset(path.offset)
      .opacity(end == .page && flight.awaitedID == id ? 0 : 1)
      // Outside the move, so it stays where the words rest. Asked for its place only when
      // a flight starts: nothing is measured as the page scrolls.
      .background(HeroFlightProbe(id: id, part: part, end: end).allowsHitTesting(false))
  }
}

private struct HeroFlightProbe: UIViewControllerRepresentable {
  let id: Int
  let part: HeroFlightPart
  let end: HeroFlightEnd

  func makeUIViewController(context: Context) -> Probe { Probe() }

  func updateUIViewController(_ probe: Probe, context: Context) {
    HeroFlight.shared.register(probe.view, id: id, part: part, end: end)
    probe.onLayout = end == .page && part == .logo ? { [id] in HeroFlight.shared.pageLaidOut(id) } : nil
    probe.onPop = end == .page && part == .logo ? { [id] in HeroFlight.shared.willClose(id) } : nil
  }

  final class Probe: UIViewController {
    var onPop: (() -> Void)?
    var onLayout: (() -> Void)?

    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
      view.isAccessibilityElement = false
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      onLayout?()
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      guard animated, let onPop, transitionCoordinator?.isInteractive != true else { return }
      var page: UIViewController = self
      while let parent = page.parent, !(parent is UINavigationController) { page = parent }
      let left = page.navigationController.map { !$0.viewControllers.contains(page) } ?? true
      // The zoom takes the page off the stack before it tells it so.
      if page.isMovingFromParent || left { onPop() }
    }
  }
}
#endif

public extension View {
  /// Words that are on the Home banner and on the title page both (`HeroFlight`). `id` nil:
  /// a page not opened from the banner. No-op on tvOS and the Mac.
  @ViewBuilder
  func heroFlight(_ part: HeroFlightPart, id: Int?, end: HeroFlightEnd, centered: Bool) -> some View {
#if os(iOS) || os(visionOS)
    if let id, HeroFlight.isAvailable {
      modifier(HeroFlightModifier(id: id, part: part, end: end, centered: centered))
    } else {
      self
    }
#else
    self
#endif
  }
}
