//
//  PadSidebarDividers.swift
//  Piratic
//

#if os(iOS) || os(visionOS)
import SwiftUI
import UIKit

/// Apple API limitation (iPadOS 27.3): a `TabSection` needs a title, or Edit gives its rows
/// no drag handles, and the closed top bar prints that same title. SwiftUI draws the header
/// as its text alone, so a line there is a line in the bar too.
///
/// UIKit styles the sidebar's row apart from the tab's title: the sidebar delegate is asked
/// for the item of each section row, and gets one drawn as a thin line. The title stays the
/// group's name for the bar, for Edit and for VoiceOver. SwiftUI owns that delegate, so this
/// one stands in front of it and passes everything else on.
/// Without a tab bar controller, or if SwiftUI takes the delegate back, the names are drawn.
/// Re-probe on the next SDK.
struct PadSidebarDividers: UIViewRepresentable {
  /// Titles of the sections that keep their name.
  var named: Set<String> = []

  func makeCoordinator() -> Delegate { Delegate(named: named) }

  func makeUIView(context: Context) -> Probe {
    let view = Probe()
    view.isUserInteractionEnabled = false
    view.found = { [delegate = context.coordinator] in delegate.install(in: $0) }
    return view
  }

  func updateUIView(_ view: Probe, context: Context) { view.look() }

  final class Probe: UIView {
    var found: ((UITabBarController) -> Void)?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      look()
    }

    /// The controller is beside this view, not above it, and there only after SwiftUI's update.
    func look() {
      DispatchQueue.main.async { [weak self] in
        guard let self, let root = self.window?.rootViewController,
              let tabs = Self.tabBarController(in: root) else { return }
        self.found?(tabs)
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

  final class Delegate: NSObject, UITabBarController.Sidebar.Delegate {
    private let named: Set<String>
    /// `responds(to:)` and `forwardingTarget(for:)` are nonisolated in NSObject and read this.
    /// UIKit asks its delegate on the main thread, where `install(in:)` sets it too.
    nonisolated(unsafe) private weak var original: (any UITabBarController.Sidebar.Delegate)?

    init(named: Set<String>) { self.named = named }

    func install(in tabs: UITabBarController) {
      guard tabs.sidebar.delegate !== self else { return }
      original = tabs.sidebar.delegate
      tabs.sidebar.delegate = self
      for case let group as UITabGroup in tabs.tabs { tabs.sidebar.reconfigureItem(for: group) }
    }

    override func responds(to selector: Selector!) -> Bool {
      super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
      original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }

    func tabBarController(_ tabs: UITabBarController, sidebar: UITabBarController.Sidebar,
                          itemFor request: UITabSidebarItem.Request) -> UITabSidebarItem {
      let item = original?.tabBarController?(tabs, sidebar: sidebar, itemFor: request)
        ?? UITabSidebarItem(request: request)
      drawLine(item)
      return item
    }

    func tabBarController(_ tabs: UITabBarController, sidebar: UITabBarController.Sidebar,
                          update item: UITabSidebarItem) {
      original?.tabBarController?(tabs, sidebar: sidebar, update: item)
      drawLine(item)
    }

    private func drawLine(_ item: UITabSidebarItem) {
      guard case .tab(let tab) = item.content, tab is UITabGroup, !named.contains(tab.title) else { return }
      item.contentConfiguration = UIHostingConfiguration {
        Divider().accessibilityLabel(Text(verbatim: tab.title))
      }
    }
  }
}
#endif
