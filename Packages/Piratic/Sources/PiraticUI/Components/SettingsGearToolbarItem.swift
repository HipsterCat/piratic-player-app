//
//  SettingsGearToolbarItem.swift
//  PiraticUI
//

import SwiftUI

#if os(iOS) || os(visionOS)
/// The Settings gear in a first-level page's navigation bar on iPhone and iPad: Home and
/// its sections, «Подписки», «Моё». One item for all of them — each page had its own
/// copy, and they had started to differ (Sasha, 2026-12-30). Always the last item on the
/// right; a page's own buttons go before it. The Mac's is `macSettingsGear`.
public struct SettingsGearToolbarItem: ToolbarContent {
  private let label: String
  private let action: () -> Void

  /// - Parameter label: the localized «Настройки», for VoiceOver.
  public init(label: String, action: @escaping () -> Void) {
    self.label = label
    self.action = action
  }

  public var body: some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) {
      Button(action: action) {
        Image(systemName: "gear")
      }
      .accessibilityLabel(Text(label))
    }
  }
}
#endif
