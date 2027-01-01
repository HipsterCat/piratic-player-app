#if os(tvOS)
//
//  TVAmbientFocus.swift
//  PiraticUI
//
//  Where focus sits for the Home banner's muted trailer: on a hero control, in the
//  tvOS sidebar / tab bar, or in a sheet over the page. The focus engine is Apple's;
//  this only reads it.
//

import UIKit

@MainActor
public enum TVAmbientFocus {

  /// A sheet, alert, cover, or the tab / sidebar chrome — not the page's hero.
  public static var isOverlayActive: Bool {
    guard let item = focusedItem, let view = hostView(of: item), let window = view.window else {
      return false
    }
    if isInTabChrome(view) { return true }
    if isOutsideRoot(view, window: window) { return true }
    if isPresented(view) { return true }
    return classNameLooksLikeOverlay(view)
  }

  /// The remote is on a keyboard or in a text field.
  public static var isTextEntryFocused: Bool {
    guard let item = focusedItem, let view = hostView(of: item) else { return false }
    var cursor: UIView? = view
    while let current = cursor {
      if current is UITextField || current is UITextView { return true }
      let name = NSStringFromClass(type(of: current))
      if name.contains("Keyboard") || name.contains("UIKB") { return true }
      cursor = current.superview
    }
    return false
  }

  public static func isHeroFocused(in cell: UIView?) -> Bool {
    guard let cell, let item = focusedItem, let view = hostView(of: item) else { return false }
    return view === cell || view.isDescendant(of: cell)
  }

  public static func isFocused(in view: UIView?) -> Bool {
    guard let view, let item = focusedItem, let focused = hostView(of: item) else { return false }
    return focused === view || focused.isDescendant(of: view)
  }

  // MARK: - Probe

  public static var focusedItem: UIFocusItem? {
    guard let window = keyWindow, let system = UIFocusSystem.focusSystem(for: window) else { return nil }
    return system.focusedItem
  }

  public static func hostView(of item: UIFocusItem) -> UIView? {
    var environment: (any UIFocusEnvironment)? = item
    while let current = environment {
      if let view = current as? UIView { return view }
      if let controller = current as? UIViewController { return controller.viewIfLoaded }
      environment = current.parentFocusEnvironment
    }
    return nil
  }

  private static var keyWindow: UIWindow? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
    return windows.first(where: \.isKeyWindow) ?? windows.first
  }

  /// The system's tab bar, or the sidebar `TabView` `.sidebarAdaptable` draws.
  private static func isInTabChrome(_ view: UIView) -> Bool {
    var cursor: UIView? = view
    while let current = cursor {
      if current is UITabBar { return true }
      let name = NSStringFromClass(type(of: current))
      if name.contains("UITabBar") || name.contains("TabSidebar") || name.contains("UITabSidebar") {
        return true
      }
      cursor = current.superview
    }
    var responder: UIResponder? = view
    while let current = responder {
      if let tabs = current as? UITabBarController {
        if view.isDescendant(of: tabs.tabBar) { return true }
        if let selected = tabs.selectedViewController?.viewIfLoaded,
           !view.isDescendant(of: selected), view.isDescendant(of: tabs.view) {
          return true
        }
      }
      responder = current.next
    }
    return false
  }

  private static func isOutsideRoot(_ view: UIView, window: UIWindow) -> Bool {
    guard let root = window.rootViewController?.view else { return false }
    return !view.isDescendant(of: root)
  }

  private static func isPresented(_ view: UIView) -> Bool {
    var responder: UIResponder? = view
    while let current = responder {
      if let controller = current as? UIViewController {
        if controller is UIAlertController { return true }
        var cursor: UIViewController? = controller
        while let node = cursor {
          if node.presentingViewController != nil { return true }
          cursor = node.parent
        }
      }
      responder = current.next
    }
    return false
  }

  private static func classNameLooksLikeOverlay(_ view: UIView) -> Bool {
    var cursor: UIView? = view
    while let current = cursor {
      let name = NSStringFromClass(type(of: current))
      if name.contains("ContextMenu") || name.contains("AlertController")
          || name.contains("Keyboard") || name.contains("UIKB")
          || name.contains("MenuContainer") || name.contains("UIFocusableMenu")
          || name.contains("_UIHostedMenu") || name.contains("PlatterMenu") {
        return true
      }
      cursor = current.superview
    }
    return false
  }
}
#endif
