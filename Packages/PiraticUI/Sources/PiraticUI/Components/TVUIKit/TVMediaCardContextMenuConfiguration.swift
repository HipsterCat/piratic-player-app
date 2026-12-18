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
}
#endif
