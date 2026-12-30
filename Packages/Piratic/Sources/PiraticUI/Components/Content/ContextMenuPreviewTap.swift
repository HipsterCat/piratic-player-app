//
//  ContextMenuPreviewTap.swift
//  PiraticUI
//

import SwiftUI

#if os(iOS)
import UIKit

/// Apple API limitation (SDK 27.3): `contextMenu(menuItems:preview:)` has no action for a tap
/// on the enlarged preview; the tap only closes the menu. UIKit has one,
/// `contextMenuInteraction(_:willPerformPreviewActionForMenuWith:animator:)`, and SwiftUI's own
/// delegate, `SwiftUI.ContextMenuBridge`, implements it (probed on iOS 26.5 and 27.3). So the
/// method is wrapped on that class alone: SwiftUI's runs first, then the open preview's action.
/// With no such class or method the tap closes the menu, as before. Re-probe with each SDK:
/// an action in SwiftUI replaces this.
@MainActor
enum ContextMenuPreviewTap {
  /// The open menu's preview and what a tap on it does.
  private static var current: (id: UUID, action: () -> Void)?
  private static var installed = false

  static func shown(_ id: UUID, action: @escaping () -> Void) {
    install()
    current = (id, action)
  }

  /// By id: the last preview may leave after the next one is already up.
  static func gone(_ id: UUID) {
    if current?.id == id { current = nil }
  }

  private static func install() {
    guard !installed else { return }
    installed = true
    guard let bridge = NSClassFromString("SwiftUI.ContextMenuBridge") else { return }

    let tap = NSSelectorFromString("contextMenuInteraction:willPerformPreviewActionForMenuWithConfiguration:animator:")
    typealias Tap = @convention(c) (AnyObject, Selector, AnyObject, AnyObject, UIContextMenuInteractionCommitAnimating) -> Void
    wrap(tap, on: bridge) { original in
      let original = unsafeBitCast(original, to: Tap.self)
      let block: @convention(block) (AnyObject, AnyObject, AnyObject, UIContextMenuInteractionCommitAnimating) -> Void = {
        bridge, interaction, configuration, animator in
        original(bridge, tap, interaction, configuration, animator)
        MainActor.assumeIsolated { perform(with: animator) }
      }
      return block
    }

    // A new menu starts with no action: one without our preview (a hero button, a settings
    // row) must never run the last card's.
    let open = NSSelectorFromString("contextMenuInteraction:configurationForMenuAtLocation:")
    typealias Open = @convention(c) (AnyObject, Selector, AnyObject, CGPoint) -> AnyObject?
    wrap(open, on: bridge) { original in
      let original = unsafeBitCast(original, to: Open.self)
      let block: @convention(block) (AnyObject, AnyObject, CGPoint) -> AnyObject? = { bridge, interaction, location in
        MainActor.assumeIsolated { current = nil }
        return original(bridge, open, interaction, location)
      }
      return block
    }
  }

  private static func perform(with animator: UIContextMenuInteractionCommitAnimating) {
    guard let action = current?.action else { return }
    current = nil
    // The menu folds back into the card while the page grows out of it. `.pop` blew the preview
    // up into a copy of the page being left, under our own zoom; in a completion the page came
    // over two seconds after the menu had closed (recordings, iOS 27.3).
    animator.preferredCommitStyle = .dismiss
    animator.addAnimations(action)
  }

  /// Only a method the class defines itself is replaced: `class_getInstanceMethod` also returns
  /// a superclass's, and changing that one would reach every class under it.
  private static func wrap(_ selector: Selector, on type: AnyClass, with block: (IMP) -> Any) {
    var count: UInt32 = 0
    guard let methods = class_copyMethodList(type, &count) else { return }
    defer { free(methods) }
    guard let method = (0..<Int(count)).lazy.map({ methods[$0] }).first(where: { method_getName($0) == selector })
    else { return }
    method_setImplementation(method, imp_implementationWithBlock(block(method_getImplementation(method))))
  }
}

private struct ContextMenuPreviewTapModifier: ViewModifier {
  let action: () -> Void
  @State private var id = UUID()

  func body(content: Content) -> some View {
    content
      .onAppear { ContextMenuPreviewTap.shown(id, action: action) }
      .onDisappear { ContextMenuPreviewTap.gone(id) }
  }
}
#endif

public extension View {
  /// On a context menu's preview: what a tap on it opens, as in the Apple TV app. iPhone and
  /// iPad only; elsewhere the preview takes no tap.
  @ViewBuilder
  func onContextMenuPreviewTap(perform action: @escaping () -> Void) -> some View {
#if os(iOS)
    modifier(ContextMenuPreviewTapModifier(action: action))
#else
    self
#endif
  }
}
