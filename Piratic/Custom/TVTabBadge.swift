//
//  TVTabBadge.swift
//  Piratic
//
//  A number on one tab of Apple TV's bar or sidebar. SwiftUI's `badge` is
//  `@available(tvOS, unavailable)` for tabs, while UIKit's `UITab.badgeValue` is there, so
//  the number goes to the `UITabBarController` that SwiftUI's `TabView` is made of.
//

#if os(tvOS)
import SwiftUI
import UIKit

struct TVTabBadge: UIViewRepresentable {
  /// The tab's title, as SwiftUI hands it to UIKit.
  let title: String
  /// Zero shows nothing.
  let count: Int

  func makeUIView(context: Context) -> Probe {
    let view = Probe()
    view.isUserInteractionEnabled = false
    return view
  }

  func updateUIView(_ view: Probe, context: Context) {
    view.title = title
    view.value = count > 0 ? count.formatted(.number.grouping(.never)) : nil
    view.apply()
  }

  final class Probe: UIView {
    var title = ""
    var value: String?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      apply()
    }

    /// The controller is beside this view, not above it, and there only after SwiftUI's update.
    func apply() {
      DispatchQueue.main.async { [weak self] in
        guard let self, let root = self.window?.rootViewController,
              let tabs = Self.tabBarController(in: root) else { return }
        for tab in tabs.tabs where tab.title == self.title && tab.badgeValue != self.value {
          tab.badgeValue = self.value
        }
      }
    }

    private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
      if let tabs = controller as? UITabBarController { return tabs }
      for child in controller.children {
        if let tabs = tabBarController(in: child) { return tabs }
      }
      return nil
    }
  }
}
#endif
