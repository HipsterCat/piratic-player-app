#if os(tvOS)
//
//  TVScreenSaver.swift
//  PiraticUI
//
//  Our own screen saver on Apple TV, as Netflix's app has one (Sasha, 2027-01-01): after a
//  while without the remote, full-screen pictures of titles with their logos. tvOS has no API
//  for an app to offer a screen saver to the system, so this one lives only inside the app.
//
//  How it gets on with the system's own:
//  - It starts a little before the shortest common system delay. The system's setting cannot
//    be read; when the system's starts first, the app is no longer active and ours stays away.
//  - While it is up the idle timer is off, or the system's would cover it. Not for good: after
//    `Pace.longest` the timer is back on, so the system's screen saver and then sleep come as set.
//
//  Time without the remote is read off the focus engine's own notifications (focus moved, or
//  could not), never from a recognizer or an interceptor on the window.
//

import UIKit

/// One title of the screen saver.
public struct TVScreenSaverSlide {
  public let id: Int
  public let title: String
  /// Textless wide pictures, the best first. Never an episode's still: it may give the plot away.
  public let pictures: [URL]
  public let logo: URL?

  public init(id: Int, title: String, pictures: [URL], logo: URL?) {
    self.id = id
    self.title = title
    self.pictures = pictures
    self.logo = logo
  }
}

@MainActor
public final class TVScreenSaver {
  public static let shared = TVScreenSaver()

  /// What the app knows and this package does not.
  public struct Source {
    /// Nothing plays and no page is open where the screen must stay as it is.
    public var isAllowed: () -> Bool
    public var slides: () -> [TVScreenSaverSlide]
    public var open: (TVScreenSaverSlide) -> Void
    /// It came over the page (true) or left it (false).
    public var coverageChanged: (Bool) -> Void

    public init(isAllowed: @escaping () -> Bool, slides: @escaping () -> [TVScreenSaverSlide],
                open: @escaping (TVScreenSaverSlide) -> Void,
                coverageChanged: @escaping (Bool) -> Void) {
      self.isAllowed = isAllowed
      self.slides = slides
      self.open = open
      self.coverageChanged = coverageChanged
    }
  }

  struct Pace {
    /// Just under two minutes, the system's «Start After» 2 minutes included.
    var delay: TimeInterval = 110
    /// How long a title stays, as on Netflix.
    var slide: TimeInterval = 15
    /// From then on the system's own screen saver and sleep may come.
    var longest: TimeInterval = 15 * 60

    /// `-PIRATICScreenSaverDelay 5 -PIRATICScreenSaverSlide 4 -PIRATICScreenSaverLongest 20`,
    /// for the checks.
    static var current: Pace {
      var pace = Pace()
#if DEBUG
      let defaults = UserDefaults.standard
      let delay = defaults.double(forKey: "PIRATICScreenSaverDelay")
      if delay > 0 { pace.delay = delay }
      let slide = defaults.double(forKey: "PIRATICScreenSaverSlide")
      if slide > 0 { pace.slide = slide }
      let longest = defaults.double(forKey: "PIRATICScreenSaverLongest")
      if longest > 0 { pace.longest = longest }
#endif
      return pace
    }
  }

  private var source: Source?
  private var clock: Task<Void, Never>?
  private var observers: [any NSObjectProtocol] = []
  private var lastActivity = ContinuousClock.now
  private weak var shown: TVScreenSaverViewController?
  private let pace = Pace.current

  private init() {}

  public func start(_ source: Source) {
    self.source = source
    lastActivity = .now
    guard clock == nil else { return }
    let center = NotificationCenter.default
    for name in [UIFocusSystem.didUpdateNotification, UIFocusSystem.movementDidFailNotification,
                 UIApplication.didBecomeActiveNotification] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.lastActivity = .now }
      })
    }
    // The system's own screen saver, Siri, the TV going to sleep, another app: the page is
    // what the viewer comes back to.
    observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil,
                                        queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.dismiss() }
    })
    clock = Task { [weak self] in
      while !Task.isCancelled {
        guard let due = self?.due else { return }
        try? await Task.sleep(until: due)
        guard !Task.isCancelled else { return }
        await self?.showIfIdle()
      }
    }
  }

  public func stop() {
    clock?.cancel()
    clock = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    dismiss()
    source = nil
  }

  /// Gone at once: something else needs the screen.
  public func dismiss() {
    shown?.presentingViewController?.dismiss(animated: false)
  }

  private var due: ContinuousClock.Instant { lastActivity + .seconds(pace.delay) }

  private func showIfIdle() async {
    guard ContinuousClock.now >= due else { return }
    let idleSince = lastActivity
    // A film, a sheet, the keyboard: the whole wait starts over, so that closing one is not
    // followed by the screen saver at once.
    guard shown == nil, let source, let size = presenter()?.view.bounds.size else {
      lastActivity = .now
      return
    }
    // The first picture before the screen: never a black one. Titles without one are passed by.
    var slides = source.slides()
    var first: TVScreenSaverPicture?
    while first == nil, !slides.isEmpty, lastActivity == idleSince, !Task.isCancelled {
      first = await TVScreenSaverPicture.load(slides[0], filling: size)
      slides.append(slides.removeFirst())
      if first == nil { slides.removeLast() }
    }
    guard !Task.isCancelled, lastActivity == idleSince else { return }
    lastActivity = .now
    guard let first, let presenter = presenter() else { return }
    let controller = TVScreenSaverViewController(first: first, rest: slides, pace: pace)
    controller.onOpen = { [weak self] slide in self?.source?.open(slide) }
    controller.onCoverage = { [weak self] covers in
      self?.lastActivity = .now
      self?.source?.coverageChanged(covers)
    }
    shown = controller
    // It fades in by itself: while UIKit animates a presentation it drops the remote's presses,
    // and one made as the screen saver came was lost.
    presenter.present(controller, animated: false)
  }

  /// The window's root while the page is all there is on screen: no sheet, menu, alert, player
  /// or sign-in over it, and no keyboard under the remote.
  private func presenter() -> UIViewController? {
    guard source?.isAllowed() == true, UIApplication.shared.applicationState == .active,
          !TVAmbientFocus.isTextEntryFocused,
          let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
          let root = scene.keyWindow?.rootViewController,
          !Self.presentsAnything(root) else { return nil }
    return root
  }

  private static func presentsAnything(_ controller: UIViewController) -> Bool {
    controller.presentedViewController != nil || controller.children.contains(where: presentsAnything)
  }
}

/// A title's picture and logo, decoded.
@MainActor
struct TVScreenSaverPicture {
  let slide: TVScreenSaverSlide
  let picture: UIImage
  let logo: UIImage?

  static func load(_ slide: TVScreenSaverSlide, filling size: CGSize) async -> TVScreenSaverPicture? {
    for url in slide.pictures where !Artwork.missedRecently(url) {
      guard let picture = try? await Artwork.passingImage(for: url, size: size,
                                                          mode: .fillTop) else { continue }
      var logo: UIImage?
      if let url = slide.logo, !Artwork.missedRecently(url) {
        logo = try? await Artwork.passingImage(for: url, size: Artwork.logoDecodeSize, mode: .logo)
      }
      return TVScreenSaverPicture(slide: slide, picture: picture, logo: logo)
    }
    return nil
  }
}
#endif
