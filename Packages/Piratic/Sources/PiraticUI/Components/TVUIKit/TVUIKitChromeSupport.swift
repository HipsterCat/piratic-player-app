#if os(tvOS)
//
//  TVUIKitChromeSupport.swift
//  PiraticUI
//
//  Shared blur band + UIKit context-menu bridge for TVUIKit Home cells.
//

import UIKit
import SwiftUI
import TVUIKit
import OSLog

public enum TVUIKitChromeSupport {
  /// A drop shadow instead of a pill behind small white chrome over artwork. Used by
  /// every glyph and chip we draw on a tile, so they carry the same weight — a second
  /// copy of these numbers is how two tiles start looking subtly different.
  public static func applyLegibilityShadow(to layer: CALayer) {
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = 0
    layer.shadowRadius = 0
    layer.shadowOffset = .zero
  }
}

/// Bottom-quarter blur with a soft top fade (Rivulet / ATV+ legibility band).
@MainActor
public final class TVUIKitBottomInfoBlurView: UIView {
  private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
  private let fadeMask = CAGradientLayer()
  private let blurStrength: CGFloat = 0.85

  public override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    clipsToBounds = true
    layer.cornerRadius = TVUIKitPosterMetrics.cornerRadius
    layer.cornerCurve = .continuous
    layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]

    blurView.alpha = blurStrength
    blurView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(blurView)
    NSLayoutConstraint.activate([
      blurView.topAnchor.constraint(equalTo: topAnchor),
      blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
      blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
      blurView.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])

    fadeMask.colors = [
      UIColor.clear.cgColor,
      UIColor.black.cgColor,
      UIColor.black.cgColor
    ]
    fadeMask.locations = [0, 0.45, 1]
    fadeMask.startPoint = CGPoint(x: 0.5, y: 0)
    fadeMask.endPoint = CGPoint(x: 0.5, y: 1)
    layer.mask = fadeMask
  }

  public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  public override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fadeMask.frame = bounds
    CATransaction.commit()
  }
}

/// `[PCM]` console tracing for poster context menus. Compiled out of Release so
/// focus-chain strings are never built on a user's TV.
enum PosterContextMenuLog {
  private static let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Piratic",
    category: "PCM"
  )

  static func log(_ message: @autoclosure () -> String) {
#if DEBUG
    let line = message()
    logger.info("[PCM] \(line, privacy: .public)")
#endif
  }

  /// Focused-view chain from the leaf up — class names + accessibility ids.
  /// Never use `UIScreen.main.focusedView` here: on Apple TV Simulator it asserts
  /// `_screenBasedFocusUnsupported` (crash in `didUpdateFocus`, 2026-10-01).
  @MainActor
  static func focusedChainDescription(startingFrom leaf: UIView? = nil) -> String {
    var view: UIView? = leaf ?? focusedView(in: nil)
    var parts: [String] = []
    var depth = 0
    while let current = view, depth < 12 {
      let id = current.accessibilityIdentifier.map { "#\($0)" } ?? ""
      let title = current.accessibilityLabel.map { "\"\($0)\"" } ?? ""
      parts.append("\(type(of: current))\(id)\(title.isEmpty ? "" : " \(title)")")
      view = current.superview
      depth += 1
    }
    return parts.isEmpty ? "(none)" : parts.joined(separator: " ← ")
  }

  /// Focus leaf via the window's focus system — safe on tvOS Simulator.
  @MainActor
  static func focusedView(in hint: UIView?) -> UIView? {
    if let hint,
       let item = UIFocusSystem.focusSystem(for: hint)?.focusedItem as? UIView {
      return item
    }
    for scene in UIApplication.shared.connectedScenes {
      guard let windowScene = scene as? UIWindowScene else { continue }
      for window in windowScene.windows {
        if let item = UIFocusSystem.focusSystem(for: window)?.focusedItem as? UIView {
          return item
        }
      }
    }
    return nil
  }

  @MainActor
  static func pressTypeName(_ type: UIPress.PressType) -> String {
    switch type {
    case .upArrow: return "upArrow"
    case .downArrow: return "downArrow"
    case .leftArrow: return "leftArrow"
    case .rightArrow: return "rightArrow"
    case .select: return "select"
    case .menu: return "menu"
    case .playPause: return "playPause"
    default: return "other(\(type.rawValue))"
    }
  }
}

/// Resolves which collection item a tvOS context-menu press belongs to.
/// Prefers `indexPaths` when UIKit fills it; otherwise walks from the focused view
/// (or the press point) up to the enclosing cell.
enum TVUIKitContextMenuIndexPath {
  @MainActor
  static func resolve(
    in collectionView: UICollectionView,
    indexPaths: [IndexPath],
    point: CGPoint
  ) -> IndexPath? {
    if let first = indexPaths.first { return first }
    // Do not use `UIScreen.main.focusedView` — asserts on Apple TV Simulator.
    var view: UIView? = PosterContextMenuLog.focusedView(in: collectionView)
    while let current = view {
      if let cell = current as? UICollectionViewCell,
         let path = collectionView.indexPath(for: cell) {
        return path
      }
      view = current.superview
    }
    return collectionView.indexPathForItem(at: point)
  }
}

/// `TVPosterView` is a `UIControl` / lockup whose **internals** stay focusable even when
/// the subclass returns `canBecomeFocused = false`. Focus then lands on
/// `_TVPosterContentView` (lift looks fine via ancestor rules) but
/// `collectionView(_:contextMenuConfigurationForItemsAt:)` never fires — the same
/// failure mode as 7a8bd62 on device.
///
/// `isUserInteractionEnabled = false` disables focus for the whole lockup subtree so
/// the **cell** is the focused leaf (Continue Watching / `TVPageWideCardCell` shape).
/// Deferred image assignment lives on `TVUIKitDeferredPosterView` in the Artwork facade.
@MainActor
final class TVUIKitNonFocusablePosterView: TVUIKitDeferredPosterView {
  override var canBecomeFocused: Bool { false }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    suppressFocusStealing()
  }

  override func didMoveToSuperview() {
    super.didMoveToSuperview()
    suppressFocusStealing()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // TVPosterView may re-enable interaction while wiring chrome — keep it off.
    suppressFocusStealing()
  }

  private func suppressFocusStealing() {
    guard isUserInteractionEnabled else { return }
    isUserInteractionEnabled = false
    // No log: `TVPosterView` re-enables interaction during layout, so this ran every
    // frame on Home and flooded DEBUG (`[PCM] NonFocusablePosterView cleared…`).
  }
}

/// **A menu row's action waits for the menu to close.** UIKit calls a row's handler first
/// and only then starts taking the menu down: the lifted card animates back into its row
/// over about 0.6 s. A handler that pushed a page at once had that card fly over the new
/// page until it landed (Sasha, 2026-10-25) — the Apple TV app closes the menu, then goes.
///
/// So the builder's rows hand their work here, and the collection whose card was lifted
/// passes the closing animator on from `willEndContextMenuInteraction`, which UIKit calls
/// straight after the handler, in the same turn of the run loop; the work runs when that
/// animation completes. A menu with no such hook (a button's) runs the work on the next
/// turn, as good as at once.
@MainActor
public enum TVContextMenuHandoff {
  private static var pending: (() -> Void)?

  public static func afterMenuCloses(_ work: @escaping () -> Void) {
    pending = work
    DispatchQueue.main.async {
      // No collection claimed it: nothing was lifted.
      runPending()
    }
  }

  /// From `collectionView(_:willEndContextMenuInteraction:animator:)`; `view` is that
  /// collection view.
  public static func menuWillEnd(animator: (any UIContextMenuInteractionAnimating)?,
                                 in view: UIView? = nil) {
    // The cell lifted as a picture comes back as the menu starts to go, not once it has gone.
    // UIKit lands no picture on the cell's spot, whether a row was picked or Menu closed it
    // (tvOS 27.3): waiting for the animator left the slot empty for that half second —
    // «Перейти к деталям» blanked the card's poster before the page came (Sasha, 2026-12-21).
    TVUIKitContextMenuBuilder.menuDidEnd()
    guard let work = pending else { return }
    pending = nil
    guard let animator else {
      runOnceFocused(work, in: view)
      return
    }
    animator.addCompletion { [weak view] in runOnceFocused(work, in: view) }
  }

  /// The menu has gone, but focus is not back on the card yet: UIKit puts it there with
  /// the next focus update, a moment after the closing animation. Work that presents a
  /// cover — an episode's «Инфо» from its menu — has to wait for it. Presented while
  /// nothing had focus, the cover gave UIKit nothing to restore when it closed, and the
  /// page's default focus took over: the hero's Play, the page scrolled to the top
  /// (Sasha, 2026-12-21). Waits for the focus update, whichever item it lands on.
  private static func runOnceFocused(_ work: @escaping () -> Void, in view: UIView?) {
    guard let view, let system = UIFocusSystem.focusSystem(for: view),
          system.focusedItem == nil else {
      work()
      return
    }
    // A newer menu's row replaces one still waiting; that one runs now.
    runAwaitingFocus()
    awaitingFocus = work
    focusObserver = NotificationCenter.default.addObserver(
      forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated { runAwaitingFocus() }
    }
  }

  private static var awaitingFocus: (() -> Void)?
  private static var focusObserver: NSObjectProtocol?

  private static func runAwaitingFocus() {
    if let focusObserver {
      NotificationCenter.default.removeObserver(focusObserver)
    }
    focusObserver = nil
    guard let work = awaitingFocus else { return }
    awaitingFocus = nil
    work()
  }

  private static func runPending() {
    guard let work = pending else { return }
    pending = nil
    work()
  }
}

public enum TVUIKitContextMenuBuilder {
  @MainActor
  private static func row(_ action: MediaCardContextAction) -> UIAction {
    UIAction(
      title: action.title,
      image: UIImage(systemName: action.systemImage),
      attributes: action.role == .destructive ? .destructive : [],
      state: action.isSelection ? (action.isOn ? .on : .off) : .off
    ) { _ in
      TVContextMenuHandoff.afterMenuCloses(action.handler)
    }
  }

  @MainActor
  public static func menu(from entries: [MediaCardContextEntry]) -> UIMenu {
    // One inline menu per group: the system draws the separators between them.
    var groups: [[UIMenuElement]] = [[]]

    // No row of small buttons on tvOS: a quick row's actions are plain rows.
    for entry in entries.flatMap(\.flattened) {
      switch entry {
      case .quickRow:
        break
      case .divider:
        groups.append([])
      case .section(_, let title, let actions):
        groups[groups.count - 1].append(UIMenu(
          title: title,
          options: .displayInline,
          children: actions.filter { $0.shareURL == nil }.map(row)
        ))
      case .action(let action) where action.shareURL != nil:
        break  // No Share on tvOS.
      case .action(let action):
        groups[groups.count - 1].append(row(action))
      case .submenu(_, let title, let systemImage, let submenuChildren, let footer):
        var nested: [UIMenuElement] = submenuChildren.map { child in
          UIAction(
            title: child.title,
            image: UIImage(systemName: child.systemImage),
            state: child.isSelection ? (child.isOn ? .on : .off) : .off
          ) { _ in TVContextMenuHandoff.afterMenuCloses(child.handler) }
        }
        if !footer.isEmpty {
          nested.append(UIMenu(
            title: "",
            options: .displayInline,
            children: footer.map { foot in
              UIAction(
                title: foot.title,
                image: UIImage(systemName: foot.systemImage)
              ) { _ in TVContextMenuHandoff.afterMenuCloses(foot.handler) }
            }
          ))
        }
        groups[groups.count - 1].append(UIMenu(
          title: title,
          image: UIImage(systemName: systemImage),
          children: nested
        ))
      }
    }
    let filled = groups.filter { !$0.isEmpty }
    guard filled.count > 1 else { return UIMenu(title: "", children: filled.first ?? []) }
    return UIMenu(title: "", children: filled.map {
      UIMenu(title: "", options: .displayInline, children: $0)
    })
  }
}
#endif
