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
  /// Its rows are built to be read from the button up (`BookmarkFolderMenu`).
  public var menuOpensUpward: Bool

  public var id: MediaActionID { appearance.id }

  public init(_ appearance: MediaActionAppearance,
              isLaunching: Bool = false,
              hint: String? = nil,
              opensMenuOnPress: Bool = false,
              menuOpensUpward: Bool = false,
              menu: Menu? = nil,
              press: @escaping () -> Void = {}) {
    self.appearance = appearance
    self.isLaunching = isLaunching
    self.hint = hint
    self.opensMenuOnPress = opensMenuOnPress
    self.menuOpensUpward = menuOpensUpward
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
    row.size(in: proposal.width)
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
  /// Its menu has gone and focus is not back on it yet: for up to a second nothing has focus,
  /// and the picked row's work already changes the buttons.
  private var returning: MediaActionID?
  /// Where focus goes when it comes back and its button has left (`handFocusOver`).
  private weak var heir: TVHeroActionButton?
  /// A button with focus removed in SwiftUI's update moves focus in that same call, and the
  /// hero's state may not be written in it: what it is told waits for the next turn.
  var isUpdatedBySwiftUI = false
  /// On a light page with no picture behind them the buttons are the Home banner's there:
  /// black on a light see-through fill (`TVRestingFill`). A dark capsule under white labels
  /// looked foreign on it (Sasha, 2026-12-26).
  var onLightPage = false {
    didSet {
      guard onLightPage != oldValue else { return }
      let change = {
        self.overrideUserInterfaceStyle = self.onLightPage ? .light : .dark
        // Now, inside the cross-fade: the next pass would swap the looks in one frame.
        self.updateTraitsIfNeeded()
      }
      guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return change() }
      UIView.transition(with: stack, duration: 0.45,
                        options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState],
                        animations: change)
    }
  }

  /// Every button may take focus. Closed while focus is elsewhere on the page or in the
  /// sidebar: then only the entry control may, so whichever way focus comes in it lands
  /// there and not on the circle nearest to the card it came from. A page or a player over
  /// this one leaves it open: UIKit brings focus back to the button it left.
  private var isOpen = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    // Dark over a picture in the light theme too; `onLightPage` is the one exception.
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
      handFocusOver(from: Array(kept.values), in: row)
      UIView.performWithoutAnimation {
        kept.values.forEach { $0.removeFromSuperview() }
        // An arranged view put at another index moves without leaving the row, so the button
        // with focus keeps it.
        for (index, button) in row.enumerated() where buttons.firstIndex(of: button) != index {
          stack.insertArrangedSubview(button, at: index)
        }
      }
    }
    refit()
  }

  /// The checkmark leaves for «…» once there is nothing left to mark, and comes back when
  /// the mark is taken off there. Focus goes where the action went, before the button is
  /// gone: left to UIKit it fell onto Play (Sasha, 2026-12-16).
  private func handFocusOver(from leaving: [TVHeroActionButton], in row: [TVHeroActionButton]) {
    guard let from = leaving.first(where: { $0.isFocused || [reportedFocus, returning].contains($0.action.id) }),
          let heirID = Self.heir(of: from.action.id),
          let heir = row.first(where: { $0.action.id == heirID }),
          let system = UIFocusSystem.focusSystem(for: self) else { return }
    UIView.performWithoutAnimation {
      if heir.superview == nil { stack.addArrangedSubview(heir) }
      heir.isHidden = false
      stack.layoutIfNeeded()
    }
    self.heir = heir
    system.requestFocusUpdate(to: heir)
    system.updateFocusIfNeeded()
  }

  static func heir(of id: MediaActionID) -> MediaActionID? {
    switch id {
    case .markWatched: .more
    case .more: .markWatched
    default: nil
    }
  }

  /// What focus given to the row lands on.
  var focusTarget: TVHeroActionButton? { heir ?? entryButton }

  private func makeButton(_ action: TVHeroAction) -> TVHeroActionButton {
    let button = TVHeroActionButton(action)
    button.row = self
    button.onMenuWillShow = { [weak self, weak button] in
      self?.menuButton = button
      self?.returning = nil
    }
    button.onMenuDidEnd = { [weak self] in self?.menuDidEnd() }
    return button
  }

  private func menuDidEnd() {
    returning = buttons.contains(where: \.isFocused) ? nil : menuButton?.action.id
    menuButton = nil
    if let held {
      self.held = nil
      apply(held.actions, entry: held.entry)
    } else {
      refit()
    }
    reportFocus()
  }

  // MARK: Size

  /// What gives way in a narrow row, first to last. The row takes the page's width and never
  /// sets it: a resume bar, «Просмотрено» and «Трейлер» beside the people's column made the
  /// hero wider than the screen, and all its words slid past the left margin (Sasha,
  /// 2026-12-25). Trailer goes first, it is in the row below too; then the checkmark loses
  /// its label; the other versions have their own row under the hero. The entry control,
  /// Bookmarks, Follow and «…» always stay.
  private enum Squeeze {
    case remove(MediaActionID)
    case dropLabel(MediaActionID)

    static let order: [Squeeze] = [
      .remove(.trailer), .dropLabel(.markWatched), .remove(.shuffle),
      .remove(.playThird), .remove(.playAlternate)
    ]
  }

  private struct Fit {
    var removed: Set<MediaActionID> = []
    var unlabelled: Set<MediaActionID> = []
    var width: CGFloat = 0
    /// A button that should have gone has focus, and stays until focus moves on.
    var waitsForFocus = false
  }

  /// Nil: as wide as it likes.
  private func fit(in limit: CGFloat?) -> Fit {
    let buttons = buttons
    let inUse = menuButton?.action.id ?? buttons.first(where: \.isFocused)?.action.id
    var fit = Fit()
    func measure() {
      let widths = buttons.filter { !fit.removed.contains($0.action.id) }
        .map { fit.unlabelled.contains($0.action.id) ? TVHeroButtonStyle.circleSide : $0.fullWidth }
      fit.width = (widths.reduce(0, +) + stack.spacing * CGFloat(max(widths.count - 1, 0))).rounded(.up)
    }
    measure()
    guard let limit else { return fit }
    for step in Squeeze.order {
      // SwiftUI may round the width it was given to a pixel.
      guard fit.width > limit + 1 else { break }
      switch step {
      case .remove(let id):
        guard id != entryID, buttons.contains(where: { $0.action.id == id }) else { continue }
        if id == inUse { fit.waitsForFocus = true } else { fit.removed.insert(id) }
      case .dropLabel(let id):
        guard id != entryID, buttons.contains(where: { $0.action.id == id }) else { continue }
        fit.unlabelled.insert(id)
      }
      measure()
    }
    return fit
  }

  /// Never wider than what is offered. Only measures: SwiftUI asks with several widths in
  /// one pass, and the buttons are set for the one it settles on (`layoutSubviews`).
  func size(in width: CGFloat?) -> CGSize {
    let limit = width.flatMap { $0.isFinite ? $0 : nil }
    let full = fit(in: limit).width
    return CGSize(width: limit.map { min($0, full) } ?? full, height: fittingSize.height)
  }

  /// The buttons as they are shown now.
  var fittingSize: CGSize {
    let size = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
  }

  public override var intrinsicContentSize: CGSize { size(in: nil) }

  private var waitsForFocus = false

  private func refit() {
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  /// Before the first frame and without animation, like every change of the row.
  private func fitToBounds() {
    guard menuButton == nil, bounds.width > 0 else { return }
    let fit = self.fit(in: bounds.width)
    waitsForFocus = fit.waitsForFocus
    UIView.performWithoutAnimation {
      for button in buttons {
        let isRemoved = fit.removed.contains(button.action.id)
        if button.isHidden != isRemoved { button.isHidden = isRemoved }
        button.showsLabel = !fit.unlabelled.contains(button.action.id)
      }
    }
  }

  // MARK: Focus

  public override var canBecomeFocused: Bool { false }

  public override var preferredFocusEnvironments: [UIFocusEnvironment] {
    focusTarget.map { [$0] } ?? []
  }

  fileprivate func admitsFocus(_ button: TVHeroActionButton) -> Bool {
    isOpen || button === focusTarget
  }

  public override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil else { return }
    hostedCell?.heroRow = self
    link?.guide?.retarget()
    setNeedsLayout()
  }

  public override func layoutSubviews() {
    fitToBounds()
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
      returning = nil
      heir = nil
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
    if waitsForFocus { refit() }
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
  /// Its look without focus on a light page (`TVHeroActionRowView.onLightPage`).
  private lazy var restingFill = TVRestingFill(self)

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

  /// Off: a pill drawn as a circle, its glyph alone, where the row has no room for the label.
  var showsLabel = true {
    didSet { if showsLabel != oldValue { paint() } }
  }

  /// The button's width with its label, whether it shows it now or not, and the same while
  /// it loads: a spinner must not make room for a button that then goes again.
  var fullWidth: CGFloat {
    var look = action.appearance
    look.isLoading = false
    guard look.chrome != .circle else { return TVHeroButtonStyle.circleSide }
    if let measured, measured.look == look { return measured.width }
    let width = UIButton(configuration: Self.configuration(for: look)).intrinsicContentSize.width
    measured = (look, width)
    return width
  }

  private var measured: (look: MediaActionAppearance, width: CGFloat)?

  private func paint() {
    var look = action.appearance
    if !showsLabel { look.chrome = .circle }
    let isCircle = look.chrome == .circle
    // Play keeps its label while it waits; any other button is the spinner alone.
    let waitsAsPlay = action.isLaunching || (look.chrome == .playPill && look.isLoading)
    let waitsAlone = look.isLoading && look.chrome != .playPill
    // The square lets go before a label comes back, and is set after it has gone.
    if !isCircle { NSLayoutConstraint.deactivate(circle) }
    configuration = Self.configuration(for: look, waitsAsPlay: waitsAsPlay, waitsAlone: waitsAlone)
    restingFill.update()
    if isCircle { NSLayoutConstraint.activate(circle) }

    showSpinner(waitsAsPlay && !look.systemImage.isEmpty)
    accessibilityLabel = look.accessibilityLabel
    accessibilityHint = action.hint
    accessibilityValue = waitsAsPlay || waitsAlone ? MediaActionCopy.localized("Loading") : nil
  }

  private static func configuration(for look: MediaActionAppearance, waitsAsPlay: Bool = false,
                                    waitsAlone: Bool = false) -> UIButton.Configuration {
    let isCircle = look.chrome == .circle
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
      TVHeroButtonStyle.setGlyph(symbol, of: look, leading: glass.contentInsets.leading,
                                 drawsSymbol: !waitsAsPlay, in: &glass)
    }
    return glass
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
    guard let spinner, let imageView, let look = UIImage(
      systemName: action.appearance.systemImage, withConfiguration: TVHeroButtonStyle.symbolConfiguration)
    else { return }
    // The glyph is the image's leading part; the resume bar follows it.
    let glyph = imageView.convert(imageView.bounds, to: self)
    spinner.center = CGPoint(x: glyph.minX + look.size.width / 2, y: glyph.midY)
    // The button's own ink: white on dark glass, black on a light page and under focus.
    spinner.tintColor = isFocused || traitCollection.userInterfaceStyle == .light ? .black : .white
    bringSubviewToFront(spinner)
  }

  override func didUpdateFocus(in context: UIFocusUpdateContext,
                               with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    if spinner != nil { setNeedsLayout() }
  }

  // MARK: Menu

  private func updateMenu() {
    menuOpensUpward = action.menuOpensUpward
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
