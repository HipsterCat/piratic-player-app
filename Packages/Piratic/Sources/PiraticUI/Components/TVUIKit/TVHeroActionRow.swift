#if os(tvOS)
//
//  TVHeroActionRow.swift
//  PiraticUI
//
//  The title page's hero buttons on Apple TV: real `UIButton`s in one row. The words above
//  them stay SwiftUI.
//
//  The row was SwiftUI buttons. To UIKit such a button is a focus item with no view and no
//  name, so whoever had to find Play (the page as it opens, Menu back to the top, Up from a
//  card) looked for the smallest rectangle over a marker, and focus lost to a menu or to
//  the synopsis was guessed at with short waits. Here the page asks the row for a view, and
//  the row knows from UIKit when focus arrives, leaves and why.
//

import SwiftUI
import UIKit

// MARK: - Model

/// One button of the row: how it looks (`MediaActionCatalog`) and what it does.
public struct TVHeroAction: Identifiable {
  /// The rows of its menu, built as it opens. The closure it gets flips the checkmark of a
  /// row (`UIAction.identifier`) in the menu on screen.
  public typealias Menu = (_ flipCheck: @escaping (String) -> Void) -> [UIMenuElement]

  public var appearance: MediaActionAppearance
  /// Its stream is on the way: a spinner in the glyph's place, the label dimmed.
  public var isLaunching: Bool
  public var hint: String?
  public var press: () -> Void
  public var menu: Menu?
  /// The menu is the press («…»), not the long press.
  public var opensMenuOnPress: Bool

  public var id: MediaActionID { appearance.id }

  public init(_ appearance: MediaActionAppearance,
              isLaunching: Bool = false,
              hint: String? = nil,
              opensMenuOnPress: Bool = false,
              menu: Menu? = nil,
              press: @escaping () -> Void = {}) {
    self.appearance = appearance
    self.isLaunching = isLaunching
    self.hint = hint
    self.opensMenuOnPress = opensMenuOnPress
    self.menu = menu
    self.press = press
  }
}

/// Ties the row to the guide beside it (`HeroButtonRowGuide`), and remembers across the
/// row's rebuilds that the page has already opened on its entry control.
@MainActor
public final class TVHeroActionRowLink {
  weak var row: TVHeroActionRowView?
  weak var guide: HeroButtonRowGuideView?
  var hasClaimedEntry = false

  public init() {}
}

// MARK: - SwiftUI

public struct TVHeroActionRow: UIViewRepresentable {
  private let actions: [TVHeroAction]
  private let entry: MediaActionID
  private let link: TVHeroActionRowLink
  private let onLightPage: Bool
  private let onFocusChange: (MediaActionID?) -> Void
  private let onFocusLeftHero: () -> Void

  /// `entry`: the control focus comes in on — Play, or Follow when it leads.
  /// `onFocusLeftHero`: focus went from a button past the whole hero (the cards, the sidebar,
  /// a cover, a system alert), not to the synopsis above.
  /// `onLightPage`: nothing but the light system background is behind the row.
  public init(_ actions: [TVHeroAction], entry: MediaActionID, link: TVHeroActionRowLink,
              onLightPage: Bool = false,
              onFocusChange: @escaping (MediaActionID?) -> Void,
              onFocusLeftHero: @escaping () -> Void = {}) {
    self.actions = actions
    self.entry = entry
    self.link = link
    self.onLightPage = onLightPage
    self.onFocusChange = onFocusChange
    self.onFocusLeftHero = onFocusLeftHero
  }

  public func makeUIView(context: Context) -> TVHeroActionRowView {
    let row = TVHeroActionRowView()
    row.link = link
    link.row = row
    row.onFocusChange = onFocusChange
    row.onFocusLeftHero = onFocusLeftHero
    row.apply(actions, entry: entry)
    row.onLightPage = onLightPage
    return row
  }

  public func updateUIView(_ row: TVHeroActionRowView, context: Context) {
    row.onFocusChange = onFocusChange
    row.onFocusLeftHero = onFocusLeftHero
    row.isUpdatedBySwiftUI = true
    row.apply(actions, entry: entry)
    row.onLightPage = onLightPage
    row.isUpdatedBySwiftUI = false
  }

  public func sizeThatFits(_ proposal: ProposedViewSize, uiView row: TVHeroActionRowView,
                           context: Context) -> CGSize? {
    row.fittingSize
  }
}

// MARK: - Row

@MainActor
public final class TVHeroActionRowView: UIView {
  var onFocusChange: ((MediaActionID?) -> Void)?
  var onFocusLeftHero: (() -> Void)?
  weak var link: TVHeroActionRowLink?

  private let stack = UIStackView()
  private var entryID: MediaActionID = .play
  /// What came while a menu was up: a button added or gone would close it.
  private var held: (actions: [TVHeroAction], entry: MediaActionID)?
  private weak var menuButton: TVHeroActionButton?
  private var reportedFocus: MediaActionID?
  /// A button with focus removed in SwiftUI's update moves focus in that same call, and the
  /// hero's state may not be written in it: what it is told waits for the next turn.
  var isUpdatedBySwiftUI = false
  /// Over plain white the dark-styled glass turns white too, under its white labels: the
  /// buttons get a dark capsule beneath the glass there.
  var onLightPage = false {
    didSet {
      guard onLightPage != oldValue else { return }
      buttons.forEach { $0.showBacking(onLightPage, animated: window != nil) }
    }
  }

  /// Every button may take focus. Closed while focus is elsewhere on the page or in the
  /// sidebar: then only the entry control may, so whichever way focus comes in it lands
  /// there and not on the circle nearest to the card it came from. A page or a player over
  /// this one leaves it open: UIKit brings focus back to the button it left.
  private var isOpen = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    // Always dark, the way the Apple TV app keeps them: light circles on the light details
    // were the brightest thing on screen (Sasha, 2026-10-25).
    overrideUserInterfaceStyle = .dark
    clipsToBounds = false
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = MediaActionMetrics.rowSpacing
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // MARK: Contents

  private var buttons: [TVHeroActionButton] {
    stack.arrangedSubviews.compactMap { $0 as? TVHeroActionButton }
  }

  /// Play, or Follow when it leads: where the page opens, and where Menu and Up come back to.
  var entryButton: TVHeroActionButton? {
    let buttons = buttons
    return buttons.first { $0.action.id == entryID } ?? buttons.first
  }

  func apply(_ actions: [TVHeroAction], entry: MediaActionID) {
    guard menuButton == nil else {
      held = (actions, entry)
      return
    }
    entryID = entry
    var kept = Dictionary(uniqueKeysWithValues: buttons.map { ($0.action.id, $0) })
    let old = buttons.map(\.action.id)
    var row: [TVHeroActionButton] = []
    for action in actions {
      if let button = kept.removeValue(forKey: action.id) {
        button.show(action, animated: window != nil)
        row.append(button)
      } else {
        row.append(makeButton(action))
      }
    }
    // The row itself does not animate: not as the page opens, not when the details call
    // adds a button (Sasha, 2026-11-05).
    if old != actions.map(\.id) {
      UIView.performWithoutAnimation {
        kept.values.forEach { $0.removeFromSuperview() }
        // An arranged view put at another index moves without leaving the row, so the button
        // with focus keeps it.
        for (index, button) in row.enumerated() where buttons.firstIndex(of: button) != index {
          stack.insertArrangedSubview(button, at: index)
        }
      }
    }
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  private func makeButton(_ action: TVHeroAction) -> TVHeroActionButton {
    let button = TVHeroActionButton(action)
    button.row = self
    button.showBacking(onLightPage, animated: false)
    button.onMenuWillShow = { [weak self, weak button] in self?.menuButton = button }
    button.onMenuDidEnd = { [weak self] in self?.menuDidEnd() }
    return button
  }

  private func menuDidEnd() {
    menuButton = nil
    if let held {
      self.held = nil
      apply(held.actions, entry: held.entry)
    }
    reportFocus()
  }

  // MARK: Size

  var fittingSize: CGSize {
    let size = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
  }

  public override var intrinsicContentSize: CGSize { fittingSize }

  // MARK: Focus

  public override var canBecomeFocused: Bool { false }

  public override var preferredFocusEnvironments: [UIFocusEnvironment] {
    entryButton.map { [$0] } ?? []
  }

  fileprivate func admitsFocus(_ button: TVHeroActionButton) -> Bool {
    isOpen || button === entryButton
  }

  public override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil else { return }
    hostedCell?.heroRow = self
    link?.guide?.retarget()
    setNeedsLayout()
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    claimEntryOnce()
  }

  /// The page opens on its entry control. The page names it when UIKit asks
  /// (`TVPageHostedCell`), but may be asked before this row is drawn, so the row asks once
  /// itself, the first time it is on screen.
  private func claimEntryOnce() {
    guard window != nil, let link, !link.hasClaimedEntry, let entryButton, entryButton.bounds.width > 0
    else { return }
    link.hasClaimedEntry = true
    guard let system = UIFocusSystem.focusSystem(for: self), !holdsFocus(in: system) else { return }
    system.requestFocusUpdate(to: entryButton)
  }

  private func holdsFocus(in system: UIFocusSystem) -> Bool {
    (system.focusedItem as? TVHeroActionButton)?.row === self
  }

  /// A synopsis that arrives (or becomes a button) above Play must not take focus from the
  /// row: nobody pressed anything. A move with the remote always stands.
  public override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
    if context.focusHeading.isEmpty,
       let from = context.previouslyFocusedItem as? TVHeroActionButton, from.row === self,
       from.window != nil,
       let next = context.nextFocusedItem, !contains(next),
       hostedCell?.contains(next) == true {
      FocusLog.decision("hero row: kept focus on \(from.action.id.rawValue), nothing was pressed")
      return false
    }
    return super.shouldUpdateFocus(in: context)
  }

  public override func didUpdateFocus(in context: UIFocusUpdateContext,
                                      with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    if let next = context.nextFocusedItem {
      if contains(next) {
        isOpen = true
      } else if !context.focusHeading.isEmpty || page?.contains(next) == true {
        isOpen = false
      }
    }
    // With a menu up the viewer is still on its button.
    var leftHero = false
    if menuButton == nil, let from = context.previouslyFocusedItem, contains(from) {
      leftHero = context.nextFocusedItem.map { hostedCell?.contains($0) != true } ?? true
    }
    guard !isUpdatedBySwiftUI else {
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.reportFocus()
        if leftHero, self.reportedFocus == nil { self.onFocusLeftHero?() }
      }
      return
    }
    reportFocus()
    if leftHero { onFocusLeftHero?() }
  }

  private func reportFocus() {
    // The menu has focus, and the button under it still is where the viewer is.
    guard menuButton == nil else { return }
    let focused = buttons.first(where: \.isFocused)?.action.id
    link?.guide?.suspended = focused != nil
    guard focused != reportedFocus else { return }
    reportedFocus = focused
    onFocusChange?(focused)
  }

  // MARK: Where it stands

  private var hostedCell: TVPageHostedCell? { enclosing() }
  private var page: UICollectionView? { enclosing() }

  private func enclosing<Container: UIView>() -> Container? {
    var view = superview
    while let current = view {
      if let found = current as? Container { return found }
      view = current.superview
    }
    return nil
  }
}

// MARK: - Button

@MainActor
final class TVHeroActionButton: TVPageMenuButton {
  weak var row: TVHeroActionRowView?
  private(set) var action: TVHeroAction

  private var circle: [NSLayoutConstraint] = []
  /// Turns in the glyph's place while the stream loads. The bar and the label stay, so the
  /// button keeps its width.
  private var spinner: UIImageView?
  private var showsSpinner = false
  /// The dark capsule beneath the glass on a light page (`TVHeroActionRowView.onLightPage`).
  private(set) var backing: UIView?

  init(_ action: TVHeroAction) {
    self.action = action
    super.init(frame: .zero)
    circle = [
      widthAnchor.constraint(equalToConstant: TVHeroButtonStyle.circleSide),
      heightAnchor.constraint(equalToConstant: TVHeroButtonStyle.circleSide)
    ]
    setContentCompressionResistancePriority(.required, for: .horizontal)
    setContentHuggingPriority(.required, for: .horizontal)
    accessibilityIdentifier = "piratic.hero.\(action.id.rawValue)"
    preferredMenuElementOrder = .fixed
    addAction(UIAction { [weak self] _ in self?.action.press() }, for: .primaryActionTriggered)
    paint()
    updateMenu()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var canBecomeFocused: Bool {
    super.canBecomeFocused && (row?.admitsFocus(self) ?? true)
  }

  // MARK: Look

  func show(_ new: TVHeroAction, animated: Bool) {
    let old = action
    action = new
    updateMenu()
    guard new.appearance != old.appearance || new.isLaunching != old.isLaunching || new.hint != old.hint
    else { return }
    guard animated, !UIAccessibility.isReduceMotionEnabled else {
      paint()
      return
    }
    // Applied now, while animations are on: left to the next layout pass, a glyph swapped
    // in one frame, `symbolContentTransition` or not (`TVPageHeroCell`, 2026-12-16).
    if let label = titleLabel, old.appearance.title != nil, new.appearance.title != nil,
       old.appearance.title != new.appearance.title {
      UIView.transition(with: label, duration: 0.25,
                        options: [.transitionCrossDissolve, .allowUserInteraction]) {
        self.paint()
        self.layoutIfNeeded()
      }
    } else {
      paint()
      layoutIfNeeded()
    }
  }

  private func paint() {
    let look = action.appearance
    let isCircle = look.chrome == .circle
    // Play keeps its label while it waits; any other button is the spinner alone.
    let waitsAsPlay = action.isLaunching || (look.chrome == .playPill && look.isLoading)
    let waitsAlone = look.isLoading && look.chrome != .playPill

    var glass = UIButton.Configuration.glass()
    glass.cornerStyle = .capsule
    glass.imagePadding = MediaActionMetrics.contentSpacing
    // One line: a wrapping title makes the width depend on the button's own bounds.
    glass.titleLineBreakMode = .byTruncatingTail
    // A menu button may grow a pull-down indicator beside its glyph.
    glass.indicator = .none
    glass.symbolContentTransition = UISymbolContentTransition(.replace)
    glass = TVHeroButtonStyle.sized(glass, circle: isCircle)
    if isCircle { glass.contentInsets = .zero }
    glass.showsActivityIndicator = waitsAlone
    if !waitsAlone {
      glass.title = isCircle ? nil : look.title
      let symbol = look.systemImage.isEmpty ? nil
        : UIImage(systemName: look.systemImage, withConfiguration: TVHeroButtonStyle.symbolConfiguration)
      glass.image = TVHeroButtonStyle.image(symbol, withBar: look.progress, drawsSymbol: !waitsAsPlay)
    }
    configuration = glass
    if isCircle { NSLayoutConstraint.activate(circle) } else { NSLayoutConstraint.deactivate(circle) }

    showSpinner(waitsAsPlay && !look.systemImage.isEmpty)
    accessibilityLabel = look.accessibilityLabel
    accessibilityHint = action.hint
    accessibilityValue = waitsAsPlay || waitsAlone ? MediaActionCopy.localized("Loading") : nil
  }

  func showBacking(_ shows: Bool, animated: Bool) {
    if shows, backing == nil {
      let view = UIView(frame: bounds)
      view.backgroundColor = .black
      view.alpha = 0
      view.isUserInteractionEnabled = false
      view.cornerConfiguration = .capsule()
      insertSubview(view, at: 0)
      backing = view
    }
    guard backing != nil else { return }
    wantsBacking = shows
    guard animated else { return dimBacking() }
    UIView.animate(withDuration: 0.45, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
      self.dimBacking()
    }
  }

  private var wantsBacking = false

  /// The focused button is solid white: nothing dark may show round its edge.
  private func dimBacking() {
    backing?.alpha = wantsBacking && !isFocused ? 0.6 : 0
  }

  private func showSpinner(_ shows: Bool) {
    showsSpinner = shows
    guard shows else {
      spinner?.removeFromSuperview()
      spinner = nil
      setNeedsLayout()
      return
    }
    guard spinner == nil else { return }
    let view = UIImageView(image: UIImage(systemName: "progress.indicator",
                                          withConfiguration: TVHeroButtonStyle.symbolConfiguration))
    view.sizeToFit()
    addSubview(view)
    view.addSymbolEffect(.variableColor.iterative, options: .repeating)
    spinner = view
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // The resume bar is part of the image: it dims with the label.
    titleLabel?.alpha = showsSpinner ? 0.6 : 1
    imageView?.alpha = showsSpinner ? 0.6 : 1
    if let backing {
      backing.frame = bounds
      // A new configuration may put its own background lower.
      if subviews.first !== backing { sendSubviewToBack(backing) }
    }
    guard let spinner, let imageView, let look = UIImage(
      systemName: action.appearance.systemImage, withConfiguration: TVHeroButtonStyle.symbolConfiguration)
    else { return }
    // The glyph is the image's leading part; the resume bar follows it.
    let glyph = imageView.convert(imageView.bounds, to: self)
    spinner.center = CGPoint(x: glyph.minX + look.size.width / 2, y: glyph.midY)
    // The button's own ink: white on glass, dark on the white the focused one becomes.
    spinner.tintColor = isFocused ? .black : .white
    bringSubviewToFront(spinner)
  }

  override func didUpdateFocus(in context: UIFocusUpdateContext,
                               with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    if spinner != nil { setNeedsLayout() }
    if backing != nil { coordinator.addCoordinatedAnimations { self.dimBacking() } }
  }

  // MARK: Menu

  private func updateMenu() {
    let opensOnPress = action.menu != nil && action.opensMenuOnPress
    if showsMenuAsPrimaryAction != opensOnPress { showsMenuAsPrimaryAction = opensOnPress }
    guard (menu != nil) != (action.menu != nil) else { return }
    guard action.menu != nil else {
      menu = nil
      return
    }
    menu = UIMenu(children: [
      UIDeferredMenuElement.uncached { [weak self] completion in
        guard let self, let build = self.action.menu else { return completion([]) }
        completion(build { [weak self] id in self?.flipCheck(id) })
      }
    ])
  }

  override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                       willEndFor configuration: UIContextMenuConfiguration,
                                       animator: (any UIContextMenuInteractionAnimating)?) {
    super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
    // A picked row that opens something waits until the menu has gone and focus is back.
    TVContextMenuHandoff.menuWillEnd(animator: animator, in: self)
  }
}
#endif
