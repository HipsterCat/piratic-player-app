#if os(tvOS)
//
//  TVMediaCardContextMenuConfiguration.swift
//  PiraticUI
//
//  tvOS card context menus. No sneak-peek preview: Apple TV apps (TV, Music) open the
//  menu beside the focused card itself; a separate enlarged plate with a caption bar
//  under it looks foreign there and broke the page (Sasha 2026-12-18). The system lifts
//  the focused cell when `previewProvider` is nil. iOS / macOS keep
//  `MediaCardContextPreview`.
//

import TVUIKit
import UIKit

public extension TVUIKitContextMenuBuilder {
  /// Menu for a poster / video card; the focused card itself stays the preview.
  @MainActor
  static func configuration(
    identifier: (any NSCopying)?,
    entries: [MediaCardContextEntry]
  ) -> UIContextMenuConfiguration {
    UIContextMenuConfiguration(
      identifier: identifier,
      previewProvider: nil,
      actionProvider: { _ in menu(from: entries) }
    )
  }

  /// The card under an open menu, as it looks focused and where it stood: a picture of the
  /// whole cell — art with its focused scale, rim and overlays (score, watched glyph), and the
  /// caption, primary and dropped below the art — on the cell's own spot, with the cell
  /// itself hidden until the menu has closed.
  ///
  /// Why a picture: the menu takes focus as it opens, so the cell drops its focused look, and
  /// a `TVPosterView`'s focused look is drawn, not laid out. Lifting the image view (7c9abfd)
  /// gave flat, unfocused art; lifting a picture of the lockup alone (24665fc) kept the art
  /// but left the real caption under it, dimmed and half covered.
  ///
  /// Two things UIKit does to any highlight preview, measured on tvOS 27.3 (Apple TV 4K
  /// simulator, 1080p and 4K), and what this does about them:
  /// - It lifts the platter: +48 pt on its longer side (the other in proportion), at most
  ///   1.2× — measured at five sizes, 141×212 to 282×510. The target's transform scales the
  ///   picture down by just that much first (`liftCompensation`), so it lands at its focused
  ///   size. No public API turns the lift off.
  /// - It keeps the lifted platter — the bounds of `visiblePath` — inside the window's safe
  ///   area (80 pt each side on tvOS). A focused card at the leading edge grows past that line
  ///   (13 pt for a poster), so under the menu it sits that much inward. Content outside the
  ///   visible path is clipped, and the container or target view does not change the limit, so
  ///   with public API that last shift stays.
  ///
  /// The picture is taken as Play/Pause or Select goes down (`cardPressBegan`): by the time
  /// UIKit asks, the card has started its press dip (art a few points smaller and lower), and
  /// a picture taken then keeps it. UIKit asks twice while the menu opens, the second time
  /// with focus already on the menu; both get the same picture.
  @MainActor
  static func highlightPreview(in collectionView: UICollectionView,
                               at indexPath: IndexPath) -> UITargetedPreview? {
    guard let cell = collectionView.cellForItem(at: indexPath),
          let source = cell as? TVContextMenuPreviewSource,
          let lockup = source.contextMenuPreviewView,
          cell.window != nil, !cell.bounds.isEmpty else { return nil }
    // Normally taken as the press began (`cardPressBegan`); this covers a menu opened another way.
    if liftedCards.object(forKey: cell) == nil, cell.isFocused {
      cardPressBegan(cell)
    }
    guard let lifted = liftedCards.object(forKey: cell) else { return nil }
    // The picture stands in for the cell from here on; the cell itself would show through
    // in its unfocused look (smaller art, dimmed caption a few points higher). UIKit asks
    // twice: the alpha to come back to is the one from before the first ask.
    if lifted.restingAlpha == nil {
      lifted.restingAlpha = cell.contentView.alpha
    }
    cell.contentView.alpha = 0
    return lifted.preview(in: cell)
  }

  /// The same picture back onto the cell's spot. The cell comes back once the menu has gone
  /// (`menuDidEnd`), focused again under it.
  @MainActor
  static func dismissalPreview(in collectionView: UICollectionView,
                               at indexPath: IndexPath) -> UITargetedPreview? {
    guard let cell = collectionView.cellForItem(at: indexPath), cell.window != nil,
          let lifted = liftedCards.object(forKey: cell) else { return nil }
    return lifted.preview(in: cell)
  }

  /// A focused card cell's press began: draw it now, focused and not yet pressed, for the
  /// menu that may open on this press. The next press redraws it.
  @MainActor
  static func cardPressBegan(_ cell: UICollectionViewCell) {
    guard cell.isFocused, cell.window != nil, cell.contentView.alpha > 0,
          let source = cell as? TVContextMenuPreviewSource,
          let lockup = source.contextMenuPreviewView,
          let lifted = LiftedCard(cell: cell, lockup: lockup,
                                  cornerRadius: source.contextMenuPreviewCornerRadius) else { return }
    liftedCards.setObject(lifted, forKey: cell)
  }

  /// Whether a card of `collectionView` is standing, as a picture, under an open menu.
  @MainActor
  static func hasLiftedCard(in collectionView: UICollectionView) -> Bool {
    liftedCards.keyEnumerator().allObjects.contains { key in
      guard let cell = key as? UICollectionViewCell else { return false }
      return cell.contentView.alpha == 0 && cell.isDescendant(of: collectionView)
    }
  }

  /// Shows the cells hidden under a menu again; from `TVContextMenuHandoff.menuWillEnd`, as the
  /// menu starts to close. Each comes back at the alpha it had before it was hidden — a tile
  /// a rail dims (a season that is not the selected one) stays dimmed — and only the cells
  /// that were hidden: a card pressed without a menu is drawn (`cardPressBegan`) but never
  /// hidden, and 1 written over its alpha lit it at full brightness.
  @MainActor
  static func menuDidEnd() {
    for cell in liftedCards.keyEnumerator().allObjects.compactMap({ $0 as? UICollectionViewCell }) {
      guard let resting = liftedCards.object(forKey: cell)?.restingAlpha else { continue }
      cell.contentView.alpha = resting
    }
    liftedCards.removeAllObjects()
  }

  /// Cell → the picture of it focused, from the menu's first ask until it has closed.
  @MainActor private static let liftedCards = NSMapTable<UICollectionViewCell, LiftedCard>(
    keyOptions: .weakMemory, valueOptions: .strongMemory)
}

/// A picture of a focused card cell and the shape UIKit lifts it by.
@MainActor
private final class LiftedCard {
  /// What UIKit adds to a highlight preview's longer side as it lifts it, and the most it
  /// scales one by (see `TVUIKitContextMenuBuilder.highlightPreview`). Measured, not
  /// documented; only portrait cells come through here.
  private static let systemLiftLength: CGFloat = 48
  private static let systemLiftMaxScale: CGFloat = 1.2

  let picture: UIView
  /// The cell's `contentView.alpha` before it was hidden under the menu; nil while it is not.
  var restingAlpha: CGFloat?
  /// The picture's frame in the cell, and the art's rounded rect inside the picture.
  let frame: CGRect
  let art: UIBezierPath

  init?(cell: UICollectionViewCell, lockup: UIView, cornerRadius: CGFloat) {
    // The art fills the lockup when focused; it may outgrow the cell (rails' poster cell).
    let artFrame = lockup.convert(lockup.bounds, to: cell)
    let frame = cell.bounds.union(artFrame)
    // Drawn at once: a snapshot view renders at the next commit, by when the press look has set in.
    let format = UIGraphicsImageRendererFormat.preferred()
    format.scale = cell.traitCollection.displayScale
    let image = UIGraphicsImageRenderer(size: frame.size, format: format).image { _ in
      cell.drawHierarchy(in: CGRect(origin: CGPoint(x: -frame.minX, y: -frame.minY), size: cell.bounds.size),
                         afterScreenUpdates: false)
    }
    let picture = UIImageView(image: image)
    picture.frame = CGRect(origin: .zero, size: frame.size)
    let unfocusedArt = (lockup as? TVLockupView)?.contentView.bounds ?? lockup.bounds
    let growth = unfocusedArt.width > 0 ? lockup.bounds.width / unfocusedArt.width : 1
    self.picture = picture
    self.frame = frame
    self.art = UIBezierPath(roundedRect: artFrame.offsetBy(dx: -frame.minX, dy: -frame.minY),
                            cornerRadius: cornerRadius * growth)
  }

  func preview(in cell: UIView) -> UITargetedPreview {
    let parameters = UIPreviewParameters()
    parameters.backgroundColor = .clear
    // The art, and the caption's band under it; the shadow is the art's alone.
    let visible = UIBezierPath(cgPath: art.cgPath)
    let artBottom = art.bounds.maxY
    if artBottom < picture.bounds.maxY {
      visible.append(UIBezierPath(rect: CGRect(x: 0, y: artBottom, width: picture.bounds.width,
                                               height: picture.bounds.maxY - artBottom)))
    }
    parameters.visiblePath = visible
    parameters.shadowPath = art
    let scale = liftCompensation(length: max(visible.bounds.width, visible.bounds.height))
    let target = UIPreviewTarget(container: cell,
                                 center: CGPoint(x: frame.midX, y: frame.midY),
                                 transform: CGAffineTransform(scaleX: scale, y: scale))
    return UITargetedPreview(view: picture, parameters: parameters, target: target)
  }

  /// The scale that UIKit's lift turns back into 1: the length `x` with
  /// `min(x + systemLiftLength, x * systemLiftMaxScale) == length`.
  private func liftCompensation(length: CGFloat) -> CGFloat {
    guard length > 0 else { return 1 }
    let unlifted = max(length - Self.systemLiftLength, length / Self.systemLiftMaxScale)
    return unlifted / length
  }
}

/// A card cell that names the view the system lifts under its context menu: the lockup
/// whose focused look (art, overlays) the menu keeps.
@MainActor
public protocol TVContextMenuPreviewSource: UICollectionViewCell {
  var contextMenuPreviewView: UIView? { get }
  /// The art's corner radius, unfocused.
  var contextMenuPreviewCornerRadius: CGFloat { get }
}
#endif
