//
//  StatusBarOverDarkKey.swift
//  PiraticUI
//

#if os(iOS)
import SwiftUI

/// The page on screen is dark under the status bar while the app may be light: the title
/// page, and a page under its banner (`MediaRowsView`). Set by that page, read at the app root.
public struct StatusBarOverDarkKey: PreferenceKey {
  public static let defaultValue = false
  public static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = value || nextValue()
  }
}

/// What the page's title stands on while the banner's picture is under the bar (`MediaRowsView`):
/// `.dark` wants light letters, `.light` dark ones. Nil past the banner, on the page's own ground.
public struct BarTitleGroundKey: PreferenceKey {
  public static let defaultValue: ColorScheme? = nil
  public static func reduce(value: inout ColorScheme?, nextValue: () -> ColorScheme?) {
    value = value ?? nextValue()
  }
}
#endif
