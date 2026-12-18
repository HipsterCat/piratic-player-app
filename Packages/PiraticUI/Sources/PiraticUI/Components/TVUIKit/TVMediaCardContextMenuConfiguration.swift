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

  /// The lifted card under an open menu: a picture of the card as it looks focused — the
  /// art's focused scale and rim, its overlays (score, watched glyph) — put on the very spot
  /// it held while focused. UIKit lifts that picture by its own small menu lift.
  ///
  /// Why a picture and not the art itself: the menu takes focus, so the art drops its
  /// focused look the moment it opens, and a `TVPosterView`'s focused look is drawn, not laid
  /// out — the image view keeps its unfocused frame. Lifting the image view (7c9abfd) gave
  /// the flat, unfocused art, without the score chip, and off its focused spot.
  ///
  /// UIKit asks twice while the menu opens: first with the card still focused (the picture
  /// is taken then), again once focus has gone to the menu (the same picture is reused).
  @MainActor
  static func highlightPreview(in collectionView: UICollectionView,
                               at indexPath: IndexPath) -> UITargetedPreview? {
    guard let cell = collectionView.cellForItem(at: indexPath),
          let lockup = (cell as? TVContextMenuPreviewSource)?.contextMenuPreviewView,
          lockup.window != nil, !lockup.bounds.isEmpty else { return nil }
    if cell.isFocused, let picture = lockup.snapshotView(afterScreenUpdates: false) {
      focusedPictures.setObject(picture, forKey: cell)
    }
    guard let picture = focusedPictures.object(forKey: cell) else { return nil }
    return preview(of: picture, over: lockup, cell: cell)
  }

  /// The same picture back onto the card's spot; the card is focused again under it.
  @MainActor
  static func dismissalPreview(in collectionView: UICollectionView,
                               at indexPath: IndexPath) -> UITargetedPreview? {
    guard let cell = collectionView.cellForItem(at: indexPath),
          let lockup = (cell as? TVContextMenuPreviewSource)?.contextMenuPreviewView,
          lockup.window != nil,
          let picture = focusedPictures.object(forKey: cell) else { return nil }
    focusedPictures.removeObject(forKey: cell)
    return preview(of: picture, over: lockup, cell: cell)
  }

  @MainActor
  private static func preview(of picture: UIView, over lockup: UIView,
                              cell: UIView) -> UITargetedPreview {
    let parameters = UIPreviewParameters()
    parameters.backgroundColor = .clear
    // The art fills the lockup when focused; its corners grow with it.
    let art = (lockup as? TVLockupView)?.contentView.bounds ?? lockup.bounds
    let growth = art.width > 0 ? lockup.bounds.width / art.width : 1
    let radius = ((cell as? TVContextMenuPreviewSource)?.contextMenuPreviewCornerRadius ?? 0) * growth
    let shape = UIBezierPath(roundedRect: picture.bounds, cornerRadius: radius)
    parameters.visiblePath = shape
    parameters.shadowPath = shape
    let target = UIPreviewTarget(container: lockup,
                                 center: CGPoint(x: lockup.bounds.midX, y: lockup.bounds.midY))
    return UITargetedPreview(view: picture, parameters: parameters, target: target)
  }

  /// Cell → the picture of it focused, from the menu's first ask until it closes.
  @MainActor private static let focusedPictures = NSMapTable<UIView, UIView>(
    keyOptions: .weakMemory, valueOptions: .strongMemory)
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
