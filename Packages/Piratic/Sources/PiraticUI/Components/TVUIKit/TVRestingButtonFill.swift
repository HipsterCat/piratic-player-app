#if os(tvOS)
//
//  TVRestingButtonFill.swift
//  PiraticUI
//
//  What a button wears without focus on a light page. In the light appearance UIKit's
//  bordered, gray and glass buttons are white at rest, 255 on a white page (measured on
//  tvOS 26.5 and 27.3, 2026-12-26), and on an Apple TV on 26.6 the title was white too: only
//  focus showed that there was a button. Sasha, 2026-12-26: dark and a little see-through,
//  as tvOS 26's own buttons were, denser under Increase Contrast, no outline. Neither the
//  styles nor a tint give that on both systems. Dark appearance and focus stay the system's.
//

import SwiftUI
import UIKit

enum TVRestingButtonFill {
  static func opacity(highContrast: Bool) -> CGFloat { highContrast ? 0.45 : 0.25 }
}

extension UIButton {
  /// Installs the resting fill; the system's own colours come back under focus and in dark.
  /// `keepsSystemLook` leaves a button alone, such as a picked filter's white capsule.
  func wearRestingFillInLight(keepsSystemLook: @escaping @MainActor () -> Bool = { false }) {
    configurationUpdateHandler = { button in
      guard var configuration = button.configuration else { return }
      let traits = button.traitCollection
      let rests = traits.userInterfaceStyle == .light && !button.isFocused && !keepsSystemLook()
      configuration.background.backgroundColor = rests
        ? UIColor.black.withAlphaComponent(TVRestingButtonFill.opacity(highContrast: traits.accessibilityContrast == .high))
        : nil
      configuration.baseForegroundColor = rests ? UIColor.black.withAlphaComponent(button.isEnabled ? 1 : 0.4) : nil
      button.configuration = configuration
    }
    registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (button: UIButton, _) in
      button.setNeedsUpdateConfiguration()
    }
  }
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
