#if os(tvOS)
//
//  TVRestingButtonFill.swift
//  PiraticUI
//
//  What a button wears without focus on a light page. In the light appearance UIKit's
//  bordered, gray and glass buttons are white at rest, 255 on a white page (measured on
//  tvOS 26.5 and 27.3, 2026-12-26), and on an Apple TV on 26.6 the title was white too: only
//  focus showed that there was a button. Sasha, 2026-12-26: as dense as the chosen row of
//  the Library list (10 %; 25 % was too dark), denser under Increase Contrast, no outline.
//  Neither the styles nor a tint give that on both systems. Dark appearance and focus stay
//  the system's.
//

import SwiftUI
import UIKit

enum TVRestingButtonFill {
  static func opacity(highContrast: Bool) -> CGFloat { highContrast ? 0.25 : 0.1 }
}

/// Lays the fill on one button and gives the system's background back. That one has to be
/// kept: `backgroundColor = nil` is the tint colour, not the style's own fill, and turned
/// dark buttons solid white on tvOS 26.5.
@MainActor
final class TVRestingFill {
  private weak var button: UIButton?
  private let keepsSystemLook: @MainActor () -> Bool
  /// The style's own look, taken off the configuration before the fill goes on.
  private var system: (background: UIBackgroundConfiguration, ink: UIColor?)?

  /// `keepsSystemLook` leaves the button alone, such as a picked filter's white capsule.
  init(_ button: UIButton, keepsSystemLook: @escaping @MainActor () -> Bool = { false }) {
    self.button = button
    self.keepsSystemLook = keepsSystemLook
    button.configurationUpdateHandler = { [weak self] _ in self?.update() }
    button.registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { [weak self] (_: UIButton, _) in
      self?.update()
    }
    update()
  }

  /// Call after giving the button a whole new configuration: the handler alone ran only
  /// at the next change of state, so header pills stood white until focused once.
  func update() {
    guard let button, var configuration = button.configuration else { return }
    let traits = button.traitCollection
    let wears = Self.fills.contains { $0 == configuration.background.backgroundColor }
    guard traits.userInterfaceStyle == .light, !button.isFocused, !keepsSystemLook() else {
      guard wears, let system else { return }
      configuration.background = system.background
      configuration.baseForegroundColor = system.ink
      button.configuration = configuration
      return
    }
    let fill = traits.accessibilityContrast == .high ? Self.fills[1] : Self.fills[0]
    let ink = button.isEnabled ? Self.ink : Self.disabledInk
    guard configuration.background.backgroundColor != fill || configuration.baseForegroundColor != ink else { return }
    if !wears { system = (configuration.background, configuration.baseForegroundColor) }
    configuration.background.backgroundColor = fill
    configuration.baseForegroundColor = ink
    button.configuration = configuration
  }

  private static let fills = [false, true].map {
    UIColor.black.withAlphaComponent(TVRestingButtonFill.opacity(highContrast: $0))
  }
  private static let ink = UIColor.black
  private static let disabledInk = UIColor.black.withAlphaComponent(0.4)
}

public extension View {
  /// A sign-in form's main button. Prominent glass is white on white at rest in light, and
  /// glass hides a fill laid under it; the bordered style does not.
  func tvMainButtonStyle() -> some View { modifier(TVMainButtonStyle()) }
}

private struct TVMainButtonStyle: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @FocusState private var isFocused: Bool

  func body(content: Content) -> some View {
    if colorScheme == .light {
      content
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .background(.black.opacity(isFocused ? 0 : fill), in: .capsule)
        .focused($isFocused)
    } else {
      content
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
    }
  }

  /// What is left to add: the bordered style darkens a light page by 8 % itself.
  private var fill: Double {
    let whole = TVRestingButtonFill.opacity(highContrast: contrast == .increased)
    return 1 - (1 - whole) / 0.92
  }
}
#endif
