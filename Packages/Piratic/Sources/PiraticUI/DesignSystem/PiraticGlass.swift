//
//  PiraticGlass.swift
//  PiraticUI
//

import SwiftUI

/// The **only** place `glassEffect` is written. Call sites use `piraticGlass` /
/// `piraticPlayerGlass` so tint conventions, accessibility degradation, and the
/// low-power Apple TV substitute all live in one file. Every Apple target is on
/// the 26 baseline, so no availability branching is needed.
///
/// The system button styles — `.buttonStyle(.glass)` / `.glassProminent` — are a
/// separate, fully system-owned path. They degrade on their own and deliberately
/// do **not** route through here.
///
/// `piraticGlassGroup` is the same rule applied to `GlassEffectContainer`: call sites
/// group sibling `piraticGlass` / `piraticPlayerGlass` surfaces through it rather than
/// writing `GlassEffectContainer` inline, so the "no raw glass API at call sites"
/// rule holds for grouping too. Reach for it only where two or more of those
/// surfaces actually sit next to each other — most of the app's chrome (hero
/// action row, `.buttonStyle(.glass)` buttons) isn't `piraticGlass` at all, and
/// wrapping non-glass content in a container does nothing.
public extension View {
  /// Liquid Glass over static content: chrome, chips, floating panels.
  func piraticGlass(in shape: some Shape,
                 tint: Color? = nil,
                 interactive: Bool = false,
                 file: StaticString = #fileID,
                 line: UInt = #line) -> some View {
    modifier(PiraticGlassModifier(shape: shape,
                              tint: tint,
                              interactive: interactive,
                              overVideo: false))
      .tracesGlass(tint == nil ? "" : "tinted", file: file, line: line)
  }

  /// Siri's panel of macOS 27: glass near black at the top and clearing downwards. Siri's own
  /// stays dark in Light; ours follows the scheme, near white at the top there.
  func piraticSiriGlass(in shape: some InsettableShape) -> some View {
    modifier(PiraticSiriGlassModifier(shape: shape))
  }

  /// Glass for surfaces drawn over **live video** — player HUD, controls, notices.
  ///
  /// Backdrop-sampling effects make the render server re-sample and re-blur the
  /// covered video region on every video frame. A12-class Apple TVs pay for that
  /// as a visible spike whenever the overlay is up, so those boxes get a
  /// non-sampling opaque fill instead.
  func piraticPlayerGlass(in shape: some Shape, tint: Color? = nil) -> some View {
    modifier(PiraticGlassModifier(shape: shape,
                              tint: tint,
                              interactive: false,
                              overVideo: true))
  }

  /// Glass for **playback controls** over video, in the system player's recipe: clear
  /// glass, so the picture shows through it, over a black `dim` that keeps white glyphs
  /// legible on any frame, with a thin white rim (`hairline` opacity, `hairlineWidth`
  /// points) — the regular frost read as a flat grey shape over footage. The same
  /// fallbacks as `piraticPlayerGlass` when the backdrop must not be sampled.
  func piraticVideoControlGlass(in shape: some InsettableShape,
                                dim: Double = 0.3,
                                hairline: Double = 0.2,
                                hairlineWidth: CGFloat = 1,
                                interactive: Bool = false) -> some View {
    modifier(PiraticGlassModifier(shape: shape,
                              tint: nil,
                              interactive: interactive,
                              overVideo: true,
                              clear: true))
      .background(.black.opacity(dim), in: shape)
      .overlay {
        if hairline > 0, hairlineWidth > 0 {
          shape.strokeBorder(.white.opacity(hairline), lineWidth: hairlineWidth)
            .allowsHitTesting(false)
        }
      }
  }
}

public extension View {
  /// A picked filter chip: the system's prominent glass, tinted so it stays glass.
  func piraticSelectedGlassButton() -> some View {
    modifier(PiraticSelectedGlassButton())
  }
}

/// The app-wide `.tint(.primary)` is an opaque black (white in Dark), and prominent glass
/// takes an opaque tint as a solid fill: no backdrop, a flat black pill (Sasha, 2026-12-23,
/// beside Instagram's dark glass tab). A see-through tint lets the backdrop and the
/// highlight on the rim come through. The opacities still read as dark on a plain sheet and
/// show the colours of a poster under them; lower ones went mid grey.
private struct PiraticSelectedGlassButton: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
#if os(tvOS) || os(visionOS)
    // No app-wide tint there: the system's own prominent look.
    content.buttonStyle(.glassProminent)
#else
    let solid = reduceTransparency || contrast == .increased
#if os(macOS)
    // Tinted `.glass` picks a readable label by itself, in an inactive window too (the tint
    // goes there); prominent glass keeps a black one on this tint and ignores ours.
    content
      .buttonStyle(.glass)
      .tint(Color.primary.opacity(solid ? 1 : 0.9))
#else
    // Prominent glass picks no label colour for this tint: white on white in Dark, and a
    // list header's `.primary`, black on black, in Light.
    content
      .buttonStyle(.glassProminent)
      .tint(Color.primary.opacity(solid ? 1 : 0.8))
      .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
#endif
#endif
  }
}

/// Groups sibling `piraticGlass` / `piraticPlayerGlass` surfaces into one `GlassEffectContainer`
/// so the system renders them in a single pass instead of re-sampling the backdrop once
/// per surface. Only worth reaching for where two or more such surfaces are actually
/// adjacent — a container around a single glass view, or around non-glass content, does
/// nothing.
///
/// `spacing` must stay at or below the surrounding stack's own spacing: a container
/// spacing *larger* than the stack's makes the glass shapes blend into each other at
/// rest, which is only correct when merging is the intent. `nil` (the default) uses the
/// system's own default spacing.
@MainActor
public func piraticGlassGroup<Content: View>(spacing: CGFloat? = nil,
                                          @ViewBuilder content: () -> Content) -> some View {
#if os(visionOS)
  content()
#else
  GlassEffectContainer(spacing: spacing, content: content)
#endif
}

private struct PiraticSiriGlassModifier<S: InsettableShape>: ViewModifier {
  let shape: S
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

  private var edge: Color {
    let isIncreased = contrast == .increased
    return colorScheme == .dark
      ? .white.opacity(isIncreased ? 0.7 : 0.22)
      : .black.opacity(isIncreased ? 0.6 : 0.08)
  }

  /// White clears less than black: dark text has to stay readable over a dark banner.
  private var veil: [Gradient.Stop] {
    colorScheme == .dark
      ? [.init(color: .black.opacity(0.82), location: 0),
         .init(color: .black.opacity(0.68), location: 0.5),
         .init(color: .black.opacity(0.5), location: 1)]
      : [.init(color: .white.opacity(0.9), location: 0),
         .init(color: .white.opacity(0.82), location: 0.5),
         .init(color: .white.opacity(0.72), location: 1)]
  }

  func body(content: Content) -> some View {
    content
      .background(LinearGradient(stops: veil, startPoint: .top, endPoint: .bottom), in: shape)
      .piraticGlass(in: shape)
      .overlay {
        // White glass on a white page and black on a dark banner need an edge of their own.
        shape.strokeBorder(edge, lineWidth: 1)
          .allowsHitTesting(false)
      }
  }
}

private struct PiraticGlassModifier<S: Shape>: ViewModifier {
  let shape: S
  let tint: Color?
  let interactive: Bool
  let overVideo: Bool
  /// `.clear` rather than `.regular`: the picture refracts through (`piraticVideoControlGlass`).
  var clear = false

  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.colorScheme) private var colorScheme

  /// The opaque fill in glass's place. Over a page it follows the scheme as glass does: a
  /// dark one under Light's black glyphs hid the Info panel's arrow and «…» (2026-12-25). A
  /// tint stays, since its label is drawn for it. Over video it is always dark.
  private var substitute: Color {
    if let tint { return tint }
    return colorScheme == .light && !overVideo
      ? Color.Piratic.glassSubstituteLight : Color.Piratic.glassSubstitute
  }

  /// Reduce Transparency and Increase Contrast both mean "stop sampling the
  /// backdrop"; over video we add the hardware check on top.
  private var mustNotSample: Bool {
    if reduceTransparency || contrast == .increased { return true }
    return overVideo && DevicePower.isLowPowerAppleTV
  }

#if !os(visionOS)
  private var glass: Glass {
    var glass = clear ? Glass.clear : Glass.regular
    if let tint { glass = glass.tint(tint) }
    if interactive { glass = glass.interactive() }
    return glass
  }
#endif

  @ViewBuilder
  func body(content: Content) -> some View {
    if mustNotSample {
      content.background(shape.fill(substitute))
    } else {
#if os(visionOS)
      // visionOS glass is a material; it takes no tint (see the mapping below).
      content.background(.regularMaterial, in: shape)
#else
      content.glassEffect(glass, in: shape)
#endif
    }
  }
}

#if os(visionOS)
// visionOS has no Liquid Glass: `Glass`, `glassEffect`, `GlassEffectContainer` and the
// `.glass` / `.glassProminent` button styles are all unavailable there. Its own glass is
// the window and ornament material — `glassBackgroundEffect` — and the system bordered
// button styles drawn on it. These map the iOS vocabulary onto that so shared call
// sites compile unchanged and get visionOS's native look; the SDK's unavailable
// declarations rank below these in overload resolution. Tints are dropped: visionOS
// glass is not tinted.
public extension PrimitiveButtonStyle where Self == BorderedButtonStyle {
  static var glass: BorderedButtonStyle { .bordered }
}

public extension PrimitiveButtonStyle where Self == BorderedProminentButtonStyle {
  static var glassProminent: BorderedProminentButtonStyle { .borderedProminent }
}

/// Stands in for `Glass` in `glassEffect(_:in:)` call sites on visionOS.
public struct VisionGlass: Sendable {
  public static let regular = VisionGlass()
  public static let clear = VisionGlass()
  public func tint(_ color: Color?) -> VisionGlass { self }
  public func interactive(_ isEnabled: Bool = true) -> VisionGlass { self }
}

public extension View {
  func glassEffect(_ glass: VisionGlass = .regular, in shape: some InsettableShape) -> some View {
    glassBackgroundEffect(in: shape)
  }
}
#endif
