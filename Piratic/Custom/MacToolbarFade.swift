//
//  MacToolbarFade.swift
//  Piratic
//

#if os(macOS)
import AppKit
import SwiftUI

/// The iPhone's top edge on the Mac: the toolbar's glass floats over the page on a blur that
/// thins out to nothing, instead of the system's strip with its lower border and hairline.
/// Sasha's choice (2026-12-27), and the one exception to AGENTS.md's ban on a material of our
/// own over content.
///
/// The limitation (macOS 27.4, SDK 27.3; 34 variants in a sample app, table in
/// `docs/engineering/adapters.md`). With the toolbar's background `.automatic` the scroll
/// edge is a band that ends in a line, `.soft` or `.hard`, on the scroll view or outside it,
/// with `titlebarSeparatorStyle = .none` too. With it hidden there is no edge at all. The one
/// system way to a soft edge without the line, a split view item's accessory with
/// `preferredScrollEdgeEffectStyle = .soft`, is a fade with no blur: a row's header going
/// under the toolbar was drawn through the page's title, and neither could be read.
///
/// `isBare`: a picture runs up to the top edge, and nothing stands under the toolbar.
/// `forcesDark`: the page is dark in a light window too (a title page over its blurred picture).
struct MacToolbarBacking: ViewModifier {
  let isBare: Bool
  var forcesDark = false
  @Environment(\.colorScheme) private var colorScheme
  /// At its top nothing is under the toolbar: the fade only veiled the first row of posters,
  /// 4 pt below it. False until a scroll view says so: a page of another kind keeps the fade.
  @State private var isAtTop = false

  func body(content: Content) -> some View {
    content
      .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
      .onScrollGeometryChange(for: Bool.self) { geometry in
        geometry.contentOffset.y + geometry.contentInsets.top <= 1
      } action: { _, now in
        if now != isAtTop { isAtTop = now }
      }
      .overlay(alignment: .top) {
        if !isBare {
          MacToolbarFade(isDark: forcesDark || colorScheme == .dark, isOverColor: forcesDark)
            // The toolbar's own height, whatever it is, and the tail below it.
            .ignoresSafeArea(edges: .top)
            .frame(height: MacToolbarFade.tail)
            .opacity(isAtTop ? 0 : 1)
            // In softly under the first scroll; out at once, so an opening page shows none.
            .animation(isAtTop ? nil : .easeOut(duration: 0.15), value: isAtTop)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
  }
}

/// The system's material (public, so Reduce Transparency is its own), cut by a mask: whole
/// behind the title and the buttons, gone a little below the toolbar.
private struct MacToolbarFade: NSViewRepresentable {
  let isDark: Bool
  let isOverColor: Bool

  /// How far below the toolbar the last of it reaches.
  static let tail: CGFloat = 14
  /// The distance it takes to thin out: from just under the title's second line.
  private static let fade: CGFloat = 26

  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = Backing()
    view.blendingMode = .withinWindow
    // As in a window in front: inactive, the material is a flat fill, and its end shows.
    view.state = .active
    return view
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {
    // `.headerView` takes the desktop's tint: olive over a navy page. This one takes the page's.
    view.material = isOverColor ? .hudWindow : .headerView
    let name: NSAppearance.Name = isDark ? .darkAqua : .aqua
    if view.appearance?.name != name { view.appearance = NSAppearance(named: name) }
  }

  private final class Backing: NSVisualEffectView {
    /// Clicks go to the page and to the strip that drags the window.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Made for the height it is: with cap insets the mask kept its own height, at the top.
    override func layout() {
      super.layout()
      guard bounds.height > 0, maskImage?.size.height != bounds.height else { return }
      maskImage = MacToolbarFade.mask(height: bounds.height)
    }
  }

  /// Eased at both ends, so neither end reads as a line.
  private static func mask(height: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: 1, height: height), flipped: false) { rect in
      let stops = (0...16).map { CGFloat($0) / 16 }
      let colors = stops.map { NSColor.black.withAlphaComponent($0 * $0 * (3 - 2 * $0)) }
      NSGradient(colors: colors, atLocations: stops.map { $0 * min(1, fade / height) }, colorSpace: .sRGB)?
        .draw(in: rect, angle: 90)
      return true
    }
    image.resizingMode = .stretch
    return image
  }
}
#endif
