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
#endif
