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

  /// The lifted card under an open menu: the cell's own art, in place, with the focus
  /// shadow. Without it UIKit snapshots the whole cell, drops the shadow and shifts the
  /// art off its spot. Used for both highlight and dismissal so the card lands back where
  /// it was.
  @MainActor
  static func targetedPreview(in collectionView: UICollectionView,
                              at indexPath: IndexPath) -> UITargetedPreview? {
    guard let source = collectionView.cellForItem(at: indexPath) as? TVContextMenuPreviewSource,
          let view = source.contextMenuPreviewView,
          view.window != nil, !view.bounds.isEmpty else { return nil }
    let parameters = UIPreviewParameters()
    parameters.backgroundColor = .clear
    let path = UIBezierPath(roundedRect: view.bounds,
                            cornerRadius: source.contextMenuPreviewCornerRadius)
    parameters.visiblePath = path
    parameters.shadowPath = path
    return UITargetedPreview(view: view, parameters: parameters)
  }
}

/// A card cell that names the view the system lifts under its context menu.
@MainActor
public protocol TVContextMenuPreviewSource: UIView {
  var contextMenuPreviewView: UIView? { get }
  var contextMenuPreviewCornerRadius: CGFloat { get }
}
#endif
