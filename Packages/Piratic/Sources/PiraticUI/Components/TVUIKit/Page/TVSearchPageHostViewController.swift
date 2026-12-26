#if os(tvOS)
//
//  TVSearchPageHostViewController.swift
//  PiraticUI
//
//  Owns a `UISearchContainerViewController` the way UIKit expects: a parent that
//  embeds the container with `addChild`, not a bare container returned from SwiftUI.
//  On tvOS 26.x a `TabView` tab whose root is only the search container loses the
//  spatial link from the tab bar into the search keyboard — Down from the Search tab
//  is a no-op while Select still enters the field. A `UIFocusGuide` in the tab-bar
//  band hands that Down off to the search bar and container. The guide is enabled
//  only while the tab bar has focus: left on, Up from the keyboard enters the same
//  band and is redirected into the results, onto a filter chip. `preferredFocusEnvironments`
//  covers keyboard ⇄ results. No press-delay rescue — that raced the focus animator
//  (AGENTS.md: no manual focus delays).
//

import UIKit

@MainActor
final class TVSearchPageHostViewController: UIViewController {
  private let searchContainer: UISearchContainerViewController
  private let searchController: UISearchController
  private weak var results: TVPageCollectionViewController?
  /// First appearance in the real tab (not the pre-warm parking window).
  var onFirstAppearance: (() -> Void)?
  /// The host is in the hidden pre-warm window. First-frame metrics wait until
  /// the real tab is on screen.
  var isParked = false
  private var didReportFirstAppearance = false

  /// Bridges Down from the tab bar into the search chrome. On only while the
  /// tab bar has focus — `syncEntryGuide`.
  private let tabEntryGuide = UIFocusGuide()
  private var tabEntryGuideHeight: NSLayoutConstraint?

  /// Between the grid keyboard and the results that stay beside it. Going Left lands on the
  /// first letter, and Right from the top letters met the suggestion row, never the row the
  /// viewer had left. On only while the keys have focus and that card is on screen.
  private let returnGuide = UIFocusGuide()
  private var returnGuideEdges: [NSLayoutConstraint] = []

  private enum Half { case keyboard, results }
  private var preferredHalf: Half = .keyboard

  init(searchController: UISearchController,
       searchContainer: UISearchContainerViewController,
       results: TVPageCollectionViewController) {
    self.searchController = searchController
    self.searchContainer = searchContainer
    self.results = results
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()

    searchController.obscuresBackgroundDuringPresentation = false

    addChild(searchContainer)
    searchContainer.view.frame = view.bounds
    searchContainer.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(searchContainer.view)
    searchContainer.didMove(toParent: self)

    view.addLayoutGuide(tabEntryGuide)
    tabEntryGuide.preferredFocusEnvironments = [searchController.searchBar, searchContainer]
    let height = tabEntryGuide.heightAnchor.constraint(equalToConstant: 1)
    tabEntryGuideHeight = height
    NSLayoutConstraint.activate([
      tabEntryGuide.topAnchor.constraint(equalTo: view.topAnchor),
      tabEntryGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tabEntryGuide.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      height
    ])

    view.addLayoutGuide(returnGuide)
    returnGuide.isEnabled = false
    returnGuideEdges = [
      returnGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      returnGuide.topAnchor.constraint(equalTo: view.topAnchor)
    ]
    NSLayoutConstraint.activate(returnGuideEdges + [
      returnGuide.widthAnchor.constraint(equalToConstant: Self.returnGuideWidth),
      returnGuide.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
  }

  /// Inside the 78 pt between the keys and the results.
  private static let returnGuideWidth: CGFloat = 40
  /// Up from the results' top to just under the suggestion row (398.5 and 327.5), so the
  /// first row of letters meets the guide and the abc / 123 row still meets the suggestions.
  private static let returnGuideRise: CGFloat = 60

  private func placeReturnGuide() {
    guard let results, results.isBesideGridKeyboard else { return }
    let frame = results.view.convert(results.view.bounds, to: view)
    for (edge, constant) in zip(returnGuideEdges, [frame.minX - Self.returnGuideWidth, frame.minY - Self.returnGuideRise])
    where abs(edge.constant - constant) > 0.5 {
      edge.constant = constant
    }
  }

  private func syncReturnGuide(focused: UIView?) {
    let card = results?.isBesideGridKeyboard == true ? results?.cardToReturnTo : nil
    let onKeys = focused.map { isSearchChrome($0) && suggestionClip.map($0.isDescendant(of:)) != true } ?? false
    returnGuide.preferredFocusEnvironments = card.map { [$0] } ?? []
    returnGuide.isEnabled = onKeys && card != nil
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let height = max(view.safeAreaInsets.top, 1)
    if tabEntryGuideHeight?.constant != height {
      tabEntryGuideHeight?.constant = height
    }
    noteOnScreenIfNeeded()
    fadeSuggestionRowEnds()
    placeReturnGuide()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !isParked else { return }
    // Pre-warm may have focused the keyboard in the parking window and left the
    // guide off. The real tab opens on the bar, and Down needs the guide on.
    syncEntryGuide()
    noteOnScreenIfNeeded()
  }

  /// `page.search` must close once the real tab has a window. Parking is
  /// skipped (`isParked`). SwiftUI's representable also calls this from
  /// `updateUIViewController` — moving the host from the parking window can
  /// skip `viewDidAppear`, and a hidden/alpha check skipped the real tab too.
  func noteOnScreenIfNeeded() {
    guard !isParked, !didReportFirstAppearance else { return }
    guard view.window != nil else { return }
    didReportFirstAppearance = true
    onFirstAppearance?()
  }

  /// Pair a Menu `.began` we consumed with its `.ended` / `.cancelled`. Same
  /// contract as `TVPageCollectionViewController` — the search container can
  /// see the press before the results collection does.
  private var consumedMenuPress = false

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if presses.contains(where: { $0.type == .menu }), results?.returnToTopRow() == true {
      consumedMenuPress = true
      return
    }
    super.pressesBegan(presses, with: event)
  }

  override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if consumedMenuPress, presses.contains(where: { $0.type == .menu }) {
      consumedMenuPress = false
      return
    }
    super.pressesEnded(presses, with: event)
  }

  override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if consumedMenuPress, presses.contains(where: { $0.type == .menu }) {
      consumedMenuPress = false
      return
    }
    super.pressesCancelled(presses, with: event)
  }

  override var preferredFocusEnvironments: [UIFocusEnvironment] {
    switch preferredHalf {
    case .keyboard:
      return [searchController.searchBar, searchContainer]
    case .results:
      if let results { return [results] }
      return [searchContainer]
    }
  }

  private weak var suggestionClip: UIView?

  /// Beside the grid keyboard the suggestion row scrolls sideways inside a plain clipping
  /// view, 50 pt before its first item, and was cut in mid-word there. UIKit offers no edge
  /// effect for it, so that view gets the results' fade (adapters.md). It is found by shape —
  /// the search controller's one collection that is not the results — and, not found, the row
  /// stays as UIKit draws it.
  func fadeSuggestionRowEnds() {
    guard let results, results.isBesideGridKeyboard else {
      suggestionClip?.layer.mask = nil
      suggestionClip = nil
      return
    }
    if suggestionClip?.window == nil {
      suggestionClip?.layer.mask = nil
      suggestionClip = suggestionRow(in: searchController.view, excluding: results.view)?.superview
    }
    guard let clip = suggestionClip, clip.clipsToBounds else { return }
    let fade = clip.layer.mask ?? PaneEdgeFade.makeLayer()
    if clip.layer.mask == nil { clip.layer.mask = fade }
    // The two ends only: the top of the fade stands above the view, out of play.
    let frame = CGRect(x: 0, y: -400, width: clip.bounds.width, height: clip.bounds.height + 800)
    guard fade.frame != frame else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fade.frame = frame
    CATransaction.commit()
  }

  private func suggestionRow(in view: UIView, excluding results: UIView) -> UICollectionView? {
    if view === results { return nil }
    if let row = view as? UICollectionView, row.superview?.clipsToBounds == true { return row }
    for child in view.subviews {
      if let row = suggestionRow(in: child, excluding: results) { return row }
    }
    return nil
  }

  override func didUpdateFocus(in context: UIFocusUpdateContext,
                               with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    fadeSuggestionRowEnds()
    if let next = context.nextFocusedView {
      tabEntryGuide.isEnabled = !isInsidePage(next)
    }
    syncReturnGuide(focused: context.nextFocusedView)
    if focusIsInResults {
      preferredHalf = .results
      // Keep the focused poster through the keyboard-hide relayout. Off while the
      // keyboard has focus so Down from it lands on the filter row, not the last card.
      results?.remembersFocus = true
    } else if let next = context.nextFocusedView, isSearchChrome(next) || isTabBar(next) {
      preferredHalf = .keyboard
      results?.remembersFocus = false
    }
  }

  /// Keyboard, suggestions, search field — not the results collection. The tvOS
  /// keyboard is a private container and may sit outside the search bar.
  private func isSearchChrome(_ view: UIView) -> Bool {
    if let results, view.isDescendant(of: results.view) { return false }
    if view.isDescendant(of: searchController.searchBar) { return true }
    if view.isDescendant(of: searchContainer.view) { return true }
    if view.isDescendant(of: self.view) { return true }
    var current: UIView? = view
    while let node = current {
      let name = String(describing: type(of: node))
      if name.contains("Keyboard") || name.contains("Suggestion") { return true }
      current = node.superview
    }
    return false
  }

  /// The keyboard, the field, suggestions, or the results. The tab bar is not.
  private func isInsidePage(_ view: UIView) -> Bool {
    if isSearchChrome(view) { return true }
    if let results, view.isDescendant(of: results.view) { return true }
    return false
  }

  /// The guide catches Down from the tab bar. While anything on this page has
  /// focus it stays off, so Up from the keyboard reaches the bar instead of
  /// being redirected onto a filter chip.
  private func syncEntryGuide() {
    guard let focused = UIFocusSystem.focusSystem(for: view)?.focusedItem as? UIView else {
      tabEntryGuide.isEnabled = true
      return
    }
    tabEntryGuide.isEnabled = !isInsidePage(focused)
  }

  private func isTabBar(_ view: UIView) -> Bool {
    var current: UIView? = view
    while let node = current {
      if node is UITabBar { return true }
      current = node.superview
    }
    return false
  }

  private var focusIsInResults: Bool {
    guard let focused = UIFocusSystem.focusSystem(for: view)?.focusedItem else { return false }
    guard let results else { return false }
    var env: UIFocusEnvironment? = focused
    while let current = env {
      if let view = current as? UIView, view.isDescendant(of: results.view) { return true }
      if current === results { return true }
      env = current.parentFocusEnvironment
    }
    return false
  }
}
#endif
