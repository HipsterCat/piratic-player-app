#if os(tvOS)
//
//  TVScreenSaverViewController.swift
//  PiraticUI
//
//  The screen saver's screen: one title at a time, its picture slowly growing and its logo
//  low in a corner. Presented over the page (`overFullScreen`), so the page under it stays
//  as it was and UIKit gives focus back where it took it.
//
//  Nothing stands still for the panel's sake: the picture moves the whole time, and the logo
//  changes its corner and its height from title to title.
//

import UIKit

final class TVScreenSaverViewController: UIViewController {
  var onOpen: ((TVScreenSaverSlide) -> Void)?
  var onCoverage: ((Bool) -> Void)?

  private enum Motion {
    static let fade: TimeInterval = 1.6
    static let enter: TimeInterval = 0.6
    static let leave: TimeInterval = 0.35
    static let growth: CGFloat = 1.08
  }

  private enum Layout {
    /// Shares of the screen.
    static let logoBox = CGSize(width: 0.3, height: 0.16)
    static let rise: CGFloat = 0.03
  }

  private var current: TVScreenSaverPicture
  private var queue: [TVScreenSaverSlide]
  private let pace: TVScreenSaver.Pace
  private let stage = TVScreenSaverStage()
  private let shade = TVScreenSaverShade()
  private var page: UIView?
  private var words: UIView?
  private var turns = 0
  private var show: Task<Void, Never>?
  private var focusObserver: (any NSObjectProtocol)?
  private var isLeaving = false

  init(first: TVScreenSaverPicture, rest: [TVScreenSaverSlide], pace: TVScreenSaver.Pace) {
    current = first
    queue = rest
    self.pace = pace
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .overFullScreen
    overrideUserInterfaceStyle = .dark
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func loadView() { view = stage }

  override var preferredFocusEnvironments: [any UIFocusEnvironment] { [stage] }

  override func viewDidLoad() {
    super.viewDidLoad()
    shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    shade.frame = stage.bounds
    stage.addSubview(shade)
    stage.alpha = 0
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if page == nil, stage.bounds.width > 0 { turn(to: current, animated: false) }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    onCoverage?(true)
    UIView.animate(withDuration: Motion.enter, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
      self.stage.alpha = 1
    }
    UIApplication.shared.isIdleTimerDisabled = true
    // A swipe or an arrow: there is nowhere to go here, and that is the sign of a person.
    focusObserver = NotificationCenter.default.addObserver(
      forName: UIFocusSystem.movementDidFailNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.leave() }
    }
    show = Task { [weak self] in await self?.run() }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    show?.cancel()
    show = nil
    if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
    focusObserver = nil
    UIApplication.shared.isIdleTimerDisabled = false
    onCoverage?(false)
  }

  // MARK: Titles

  private func run() async {
    let started = ContinuousClock.now
    while !Task.isCancelled {
      let turnAt = ContinuousClock.now + .seconds(pace.slide)
      let next = await loadNext()
      try? await Task.sleep(until: turnAt)
      guard !Task.isCancelled else { return }
      if ContinuousClock.now - started > .seconds(pace.longest) {
        // The system's turn: its screen saver, then sleep, by its own settings.
        UIApplication.shared.isIdleTimerDisabled = false
      }
      guard let next, !isLeaving else { continue }
      turn(to: next, animated: true)
    }
  }

  /// The next title with a picture; one whose picture does not come waits for another round.
  private func loadNext() async -> TVScreenSaverPicture? {
    for _ in queue.indices {
      let slide = queue.removeFirst()
      queue.append(slide)
      guard slide.id != current.slide.id else { continue }
      if let loaded = await TVScreenSaverPicture.load(slide, filling: view.bounds.size) { return loaded }
      if Task.isCancelled { return nil }
    }
    return nil
  }

  private func turn(to next: TVScreenSaverPicture, animated: Bool) {
    current = next
    let (oldPage, oldWords) = (page, words)
    let newPage = UIImageView(image: next.picture)
    newPage.contentMode = .scaleAspectFill
    newPage.frame = stage.bounds
    stage.insertSubview(newPage, belowSubview: shade)
    let newWords = makeWords(for: next)
    stage.addSubview(newWords)
    page = newPage
    words = newWords
    stage.accessibilityLabel = next.slide.title

    if !UIAccessibility.isReduceMotionEnabled {
      // Towards one side, then the other; the picture never uncovers an edge.
      let slack = stage.bounds.width * (Motion.growth - 1) / 2
      let side: CGFloat = turns.isMultiple(of: 2) ? 1 : -1
      // Long enough for a picture that came late and for the fade after its turn.
      UIView.animate(withDuration: pace.slide * 2, delay: 0, options: .curveLinear) {
        newPage.transform = CGAffineTransform(translationX: slack * side, y: 0)
          .scaledBy(x: Motion.growth, y: Motion.growth)
      }
    }
    turns += 1
    guard animated else { return }
    newPage.alpha = 0
    newWords.alpha = 0
    UIView.animate(withDuration: Motion.fade, delay: 0, options: .curveEaseInOut) {
      newPage.alpha = 1
      oldWords?.alpha = 0
    } completion: { _ in
      oldPage?.removeFromSuperview()
      oldWords?.removeFromSuperview()
    }
    UIView.animate(withDuration: Motion.fade / 2, delay: Motion.fade / 2, options: .curveEaseInOut) {
      newWords.alpha = 1
    }
  }

  /// The logo, or the name where there is none, in this turn's corner.
  private func makeWords(for next: TVScreenSaverPicture) -> UIView {
    let bounds = stage.bounds
    let box = CGSize(width: bounds.width * Layout.logoBox.width, height: bounds.height * Layout.logoBox.height)
    let leading = turns.isMultiple(of: 2)
    let view: UIView
    var size: CGSize
    if let logo = next.logo, logo.size.width > 0, logo.size.height > 0 {
      let scale = min(box.width / logo.size.width, box.height / logo.size.height)
      size = CGSize(width: logo.size.width * scale, height: logo.size.height * scale)
      view = UIImageView(image: logo)
    } else {
      let label = UILabel()
      label.text = next.slide.title
      label.font = .preferredFont(forTextStyle: .title1)
      label.textColor = .white
      label.numberOfLines = 2
      label.textAlignment = leading ? .left : .right
      size = label.sizeThatFits(CGSize(width: box.width, height: .greatestFiniteMagnitude))
      size.width = min(size.width, box.width)
      view = label
    }
    let insets = stage.safeAreaInsets
    let rise = bounds.height * Layout.rise * CGFloat(turns % 3)
    view.frame = CGRect(x: leading ? insets.left : bounds.width - insets.right - size.width,
                        y: bounds.height - insets.bottom - size.height - rise,
                        width: size.width, height: size.height).integral
    return view
  }

  // MARK: Remote

  // A press is taken whole: half of it would reach the page, and Menu there leaves the app.
  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}
  override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}
  override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}

  override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    leave(opening: presses.contains { $0.type == .select } ? current.slide : nil)
  }

  /// Back to the page; `opening` a title, its page comes once this screen is gone: a push under
  /// it would take its picture for the page's own (`TVNavigationZoom`).
  private func leave(opening slide: TVScreenSaverSlide? = nil) {
    guard !isLeaving else { return }
    isLeaving = true
    show?.cancel()
    UIView.animate(withDuration: Motion.leave, delay: 0, options: .beginFromCurrentState) {
      self.stage.alpha = 0
    } completion: { _ in
      let presenter = self.presentingViewController
      presenter?.dismiss(animated: false) { [onOpen = self.onOpen] in
        guard let slide else { return }
        // Focus back on the page's card first: pushed over a page without it, the title left
        // UIKit nothing to restore, and Menu came back to the top of Home.
        if let presenter { UIFocusSystem.focusSystem(for: presenter)?.updateFocusIfNeeded() }
        onOpen?(slide)
      }
    }
  }
}

/// Takes focus so that the remote speaks to the screen saver, and shows none.
private final class TVScreenSaverStage: UIView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .black
    clipsToBounds = true
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityIdentifier = "piratic.screensaver"
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var canBecomeFocused: Bool { true }
}

/// Dark under the logo, whichever corner it is in.
private final class TVScreenSaverShade: UIView {
  override class var layerClass: AnyClass { CAGradientLayer.self }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    guard let gradient = layer as? CAGradientLayer else { return }
    // Most of the dark by the logo's top already: a thin light logo is lost on a bright picture.
    gradient.colors = [0, 0.55, 0.85].map { UIColor.black.withAlphaComponent($0).cgColor }
    gradient.locations = [0.45, 0.75, 1]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
#endif
