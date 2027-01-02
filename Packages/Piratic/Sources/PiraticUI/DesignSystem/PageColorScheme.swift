//
//  PageColorScheme.swift
//  PiraticUI
//
//  The appearance the window itself is in, kept apart from `colorScheme` so a subtree
//  that forces itself dark (the hero over a picture) can still hand its own sheets the
//  real one. A sheet inherits the presenter's environment: the synopsis popup opened
//  from the dark hero drew white text on the light sheet (Sasha, 2026-10-30).
//

import SwiftUI

public extension EnvironmentValues {
  /// Nil outside `capturesPageColorScheme()`; read it as `pageColorScheme ?? colorScheme`.
  @Entry var pageColorScheme: ColorScheme? = nil
}

private struct PageColorSchemeCapture: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    content.environment(\.pageColorScheme, colorScheme)
  }
}

public extension View {
  /// At the window root, inside any `preferredColorScheme`.
  func capturesPageColorScheme() -> some View {
    modifier(PageColorSchemeCapture())
  }

  /// For a sheet's content: back to the window's appearance.
  func pageColorScheme() -> some View {
    modifier(PageColorSchemeRestore())
  }

  /// A sheet's own ground, in the scheme its content is drawn in. A bare
  /// `presentationBackground(color)` is drawn by the sheet, outside `pageColorScheme()`, in the
  /// presenter's scheme: over the dark title page the review's black text stood on a dark
  /// ground in Light (Sasha, 2027-01-01).
  func sheetGround(_ color: Color) -> some View {
    modifier(SheetGround(color: color))
  }
}

private struct SheetGround: ViewModifier {
  let color: Color
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    content.presentationBackground {
      color.environment(\.colorScheme, colorScheme)
    }
  }
}

private struct PageColorSchemeRestore: ViewModifier {
  @Environment(\.pageColorScheme) private var pageColorScheme
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    content
      .environment(\.colorScheme, pageColorScheme ?? colorScheme)
      // A sheet stands on its own ground: the page's light ink for labels over its picture
      // made a section's count white on a white sheet (Sasha, 2026-12-26).
      .environment(\.secondaryLabelsOverArt, false)
  }
}
