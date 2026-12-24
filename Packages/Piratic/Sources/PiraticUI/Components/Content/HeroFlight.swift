//
//  HeroFlight.swift
//  PiraticUI
//
//  The Home banner opening into its title page (iPhone, iPad; Sasha, 2026-12-24). The page
//  comes in with the system's cross-fade: the banner's picture is the page's own, at the
//  same place, so it stands still while the words change around it. What does change place
//  — the title logo and the line under it — flies from where it is on the banner to where
//  it is on the page, and back.
//
//  Apple API limitation: a navigation transition pairs one source view with the whole
//  page. The system zoom has no way to pair a logo with a logo, `matchedGeometryEffect`
//  does not reach across a push, and custom `NavigationTransition`s are not allowed
//  (iOS 27). So both copies, the banner's and the page's, travel the same path at the same
//  time under the system's cross-fade and read as one.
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

  /// The system cross-fade the flight goes under is iOS 27's; before it the page slides in
  /// as it always has.
  public static var isAvailable: Bool {
#if compiler(>=6.4)
    if #available(iOS 27, visionOS 27, *) { return true }
#endif
    return false
  }

  static let duration: TimeInterval = 0.5
  private static var motion: Animation { .smooth(duration: duration) }

  /// The title whose words are on their way, and how far: 0 on the banner, 1 on the page.
  private(set) var flyingID: Int?
  private(set) var progress: CGFloat = 0
  /// The title being opened, until its page is laid out: the page's words wait unseen.
  private(set) var awaitedID: Int?

  private struct Place { var banner: CGRect; var page: CGRect }
  private struct Key: Hashable { var id: Int; var part: HeroFlightPart; var end: HeroFlightEnd }

  @ObservationIgnored private var places: [HeroFlightPart: Place] = [:]
  @ObservationIgnored private var probes: [Key: WeakProbe] = [:]
  /// Where the banner's words were when the page opened: on the way back Home is not in a
  /// window yet when the flight has to start.
  @ObservationIgnored private var takeoff: (id: Int, window: CGSize, frames: [HeroFlightPart: CGRect])?
  @ObservationIgnored private var landing: Task<Void, Never>?
  @ObservationIgnored private var opening: Task<Void, Never>?

  private struct WeakProbe { weak var view: UIView? }

  // MARK: Open

  /// The banner's title is about to be pushed.
  public func willOpen(_ id: Int) {
    opening?.cancel()
    land()
    takeoff = nil
    awaitedID = nil
    guard Self.isAvailable, !UIAccessibility.isReduceMotionEnabled,
          let window = self.window(for: id, end: .banner) else { return }
    let frames = self.frames(for: id, end: .banner)
    guard frames[.logo] != nil else { return }
    takeoff = (id, window.bounds.size, frames)
    awaitedID = id
    opening = Task { [weak self] in
      // The page measures its band a frame after it appears and sizes the logo by it:
      // the flight waits for a frame that repeats, and not for long.
      var last: [HeroFlightPart: CGRect] = [:]
      for _ in 0..<20 {
        try? await Task.sleep(for: .milliseconds(16))
        guard let self, !Task.isCancelled else { return }
        let now = self.frames(for: id, end: .page)
        if now[.logo] != nil, now == last { break }
        last = now
      }
      guard let self, !Task.isCancelled else { return }
      self.awaitedID = nil
      self.fly(id, page: last, opening: true)
    }
  }

  // MARK: Close

  /// The page is being popped by its Back button (not by a finger, which moves the page
  /// itself).
  func willClose(_ id: Int) {
    opening?.cancel()
    awaitedID = nil
    guard Self.isAvailable, !UIAccessibility.isReduceMotionEnabled,
          let window = self.window(for: id, end: .page),
          let takeoff, takeoff.id == id, takeoff.window == window.bounds.size else { return }
    let page = self.frames(for: id, end: .page)
    // Scrolled away: nothing to bring back.
    guard let logo = page[.logo], logo.maxY > 0, logo.minY < window.bounds.height else { return }
    fly(id, page: page, opening: false)
  }

  private func fly(_ id: Int, page: [HeroFlightPart: CGRect], opening: Bool) {
    landing?.cancel()
    guard let takeoff, takeoff.id == id else { return }
    places = [:]
    for (part, banner) in takeoff.frames {
      if let page = page[part] { places[part] = Place(banner: banner, page: page) }
    }
    guard places[.logo] != nil else { return }
    progress = opening ? 0 : 1
    flyingID = id
    landing = Task { [weak self] in
      // The start is drawn first; set in the same update there would be nothing to animate.
      await Task.yield()
      guard let self, !Task.isCancelled else { return }
      withAnimation(Self.motion) { self.progress = opening ? 1 : 0 }
      try? await Task.sleep(for: .seconds(Self.duration + 0.25))
      guard !Task.isCancelled else { return }
      self.land()
    }
  }

  /// Both copies at rest in their own places; the one not on screen moves unseen.
  private func land() {
    landing?.cancel()
    landing = nil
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
    probes = probes.filter { $0.value.view != nil && $0.value.view !== view }
    probes[Key(id: id, part: part, end: end)] = WeakProbe(view: view)
  }

  private func window(for id: Int, end: HeroFlightEnd) -> UIWindow? {
    probes[Key(id: id, part: .logo, end: end)]?.view?.window
  }

  private func frames(for id: Int, end: HeroFlightEnd) -> [HeroFlightPart: CGRect] {
    var frames: [HeroFlightPart: CGRect] = [:]
    for part in [HeroFlightPart.logo, .caption] {
      guard let view = probes[Key(id: id, part: part, end: end)]?.view, view.window != nil,
            view.bounds.width > 0, view.bounds.height > 0 else { continue }
      frames[part] = view.convert(view.bounds, to: nil)
    }
    return frames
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
    probe.onPop = end == .page && part == .logo ? { [id] in HeroFlight.shared.willClose(id) } : nil
  }

  final class Probe: UIViewController {
    var onPop: (() -> Void)?

    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
      view.isAccessibilityElement = false
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      guard animated, let onPop, transitionCoordinator?.isInteractive != true else { return }
      var page: UIViewController = self
      while let parent = page.parent, !(parent is UINavigationController) { page = parent }
      if page.isMovingFromParent { onPop() }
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
