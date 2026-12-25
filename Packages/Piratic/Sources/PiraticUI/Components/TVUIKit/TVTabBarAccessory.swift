//
//  TVTabBarAccessory.swift
//  PiraticUI
//

#if os(tvOS)
import SwiftUI
import UIKit

/// A page's own buttons in the top tab bar on Apple TV: UIKit's
/// `UITabBar.trailingAccessoryView` / `leadingAccessoryView` (tvOS 13+, "give access to
/// custom accessories in your app"), filled while the page is on screen and emptied when it
/// goes (another tab, a pushed route).
///
/// Adapter (docs/engineering/adapters.md): SwiftUI's `TabView` has no tvOS accessory API, so
/// the representable finds the `UITabBarController` the tab is hosted in
/// (`UIViewController.tabBarController`) and puts its buttons into the bar's container view
/// — the accessory views are read-only containers, content goes in as subviews. Each button
/// is a pull-down menu (`showsMenuAsPrimaryAction`), as a page chip is.
public struct TVTabBarAccessory: UIViewControllerRepresentable {
  public struct Item: Equatable {
    public let id: String
    public let systemImage: String
    public let accessibilityLabel: String
    /// Rebuilt on every update; compared by `menuSignature`.
    public let menu: () -> UIMenu
    /// What the menu shows (titles, checks): the button rebuilds its menu when it changes.
    public let menuSignature: String

    public init(id: String, systemImage: String, accessibilityLabel: String, menuSignature: String,
                menu: @escaping () -> UIMenu) {
      self.id = id
      self.systemImage = systemImage
      self.accessibilityLabel = accessibilityLabel
      self.menuSignature = menuSignature
      self.menu = menu
    }

    public static func == (lhs: Item, rhs: Item) -> Bool {
      lhs.id == rhs.id && lhs.systemImage == rhs.systemImage
        && lhs.accessibilityLabel == rhs.accessibilityLabel && lhs.menuSignature == rhs.menuSignature
    }
  }

  public enum Edge { case leading, trailing }

  let edge: Edge
  let items: [Item]

  public init(edge: Edge = .trailing, items: [Item]) {
    self.edge = edge
    self.items = items
  }

  public func makeUIViewController(context: Context) -> Controller {
    Controller(edge: edge)
  }

  public func updateUIViewController(_ controller: Controller, context: Context) {
    controller.update(items)
  }

  @MainActor
  public final class Controller: UIViewController {
    private let edge: Edge
    private var items: [Item] = []
    private let stack = UIStackView()
    private var isShown = false
    /// Up from the page into the bar lands on the selected tab, and from there Right walks
    /// the tabs — every one it passes selects its page (Settings, right of ТВ), so this page
    /// and its buttons are gone before the walk reaches them. A guide in the strip under the
    /// buttons hands Up from the page's top-right straight to them; it stands down while
    /// focus is in the bar, so Down from a button still goes to the page.
    private let entryGuide = UIFocusGuide()
    /// The way from a button to the tabs: the nearest tab is not this page's (Search beside
    /// the leading button, Settings beside the trailing one), and focus alone would open it.
    /// A guide between the two hands the press to the selected tab's own control: the bar
    /// itself would not do, as it prefers whatever is focused in it, the button. On only
    /// while a button is focused, so the tabs still walk out to the buttons.
    private let exitGuide = UIFocusGuide()
    private var focusObserver: NSObjectProtocol?

    init(edge: Edge) {
      self.edge = edge
      super.init(nibName: nil, bundle: nil)
      stack.axis = .horizontal
      stack.alignment = .center
      stack.spacing = 12
      stack.translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
      let view = UIView()
      view.isUserInteractionEnabled = false
      self.view = view
    }

    public override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      isShown = true
      install()
    }

    public override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      // The tab bar controller is only an ancestor once SwiftUI has parented the page.
      install()
    }

    public override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      isShown = false
      stack.removeFromSuperview()
      entryGuide.owningView?.removeLayoutGuide(entryGuide)
      exitGuide.owningView?.removeLayoutGuide(exitGuide)
      if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
      focusObserver = nil
    }

    func update(_ newItems: [Item]) {
      guard newItems != items else { return }
      items = newItems
      rebuild()
    }

    private var container: UIView? {
      guard let bar = tabBarController?.tabBar else { return nil }
      return edge == .trailing ? bar.trailingAccessoryView : bar.leadingAccessoryView
    }

    private func install() {
      guard isShown, let container, stack.superview !== container else { return }
      stack.removeFromSuperview()
      container.addSubview(stack)
      // The bar gives the container a width of its own (200 pt), wider than one button: the
      // stack holds the screen's edge and only asks for the inner one, or the circle
      // stretches into a pill.
      let leading = stack.leadingAnchor.constraint(equalTo: container.leadingAnchor)
      let trailing = stack.trailingAnchor.constraint(equalTo: container.trailingAnchor)
      (edge == .leading ? trailing : leading).priority = .defaultLow
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: container.topAnchor),
        stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        leading, trailing
      ])
      installExitGuide(in: container)
      installEntryGuide(below: container)
    }

    /// In the container, never in the bar: UIKit throws «Cannot modify constraints for
    /// UITabBar managed by a controller» when the page is left and the container goes.
    private func installExitGuide(in container: UIView) {
      exitGuide.owningView?.removeLayoutGuide(exitGuide)
      container.addLayoutGuide(exitGuide)
      NSLayoutConstraint.activate([
        exitGuide.topAnchor.constraint(equalTo: stack.topAnchor),
        exitGuide.bottomAnchor.constraint(equalTo: stack.bottomAnchor),
        exitGuide.widthAnchor.constraint(equalToConstant: 20),
        edge == .leading
          ? exitGuide.leadingAnchor.constraint(equalTo: stack.trailingAnchor, constant: 10)
          : exitGuide.trailingAnchor.constraint(equalTo: stack.leadingAnchor, constant: -10)
      ])
    }

    private func installEntryGuide(below container: UIView) {
      guard let host = tabBarController?.view, container.isDescendant(of: host) else { return }
      entryGuide.owningView?.removeLayoutGuide(entryGuide)
      host.addLayoutGuide(entryGuide)
      NSLayoutConstraint.activate([
        entryGuide.topAnchor.constraint(equalTo: container.bottomAnchor),
        entryGuide.heightAnchor.constraint(equalToConstant: 40),
        entryGuide.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        entryGuide.trailingAnchor.constraint(equalTo: container.trailingAnchor)
      ])
      entryGuide.preferredFocusEnvironments = stack.arrangedSubviews
      if focusObserver == nil {
        let contextKey = UIFocusSystem.focusUpdateContextUserInfoKey
        focusObserver = NotificationCenter.default.addObserver(
          forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main
        ) { [weak self] note in
          let context = note.userInfo?[contextKey] as? UIFocusUpdateContext
          MainActor.assumeIsolated {
            self?.updateEntryGuide(focused: context?.nextFocusedItem as? UIView)
          }
        }
      }
      updateEntryGuide(focused: UIFocusSystem.focusSystem(for: host)?.focusedItem as? UIView)
    }

    private func updateEntryGuide(focused: UIView?) {
      guard let bar = tabBarController?.tabBar else { return }
      entryGuide.isEnabled = !(focused?.isDescendant(of: bar) ?? false) && !stack.arrangedSubviews.isEmpty
      let tab = focused?.isDescendant(of: stack) == true ? selectedTab(in: bar) : nil
      exitGuide.preferredFocusEnvironments = tab.map { [$0] } ?? []
      exitGuide.isEnabled = tab != nil
    }

    /// The selected item's control: the bar's focusable controls outside its accessories, in
    /// the items' order. Nil when they do not match the items, and focus goes its own way.
    private func selectedTab(in bar: UITabBar) -> UIView? {
      func controls(in view: UIView) -> [UIView] {
        if view === bar.leadingAccessoryView || view === bar.trailingAccessoryView { return [] }
        if view is UIControl, view.canBecomeFocused { return [view] }
        return view.subviews.flatMap(controls)
      }
      let tabs = controls(in: bar)
      guard let items = bar.items, items.count == tabs.count,
            let index = items.firstIndex(where: { $0 === bar.selectedItem }) else { return nil }
      return tabs[index]
    }

    private func rebuild() {
      let existing = Dictionary(uniqueKeysWithValues: stack.arrangedSubviews.compactMap { view -> (String, UIButton)? in
        guard let button = view as? UIButton, let id = button.accessibilityIdentifier else { return nil }
        return (id, button)
      })
      let buttons = items.map { item -> UIButton in
        let button = existing[item.id] ?? Self.makeButton()
        button.accessibilityIdentifier = item.id
        button.accessibilityLabel = item.accessibilityLabel
        button.configuration?.image = Self.glyph(item.systemImage)
        button.menu = item.menu()
        return button
      }
      for view in stack.arrangedSubviews where !buttons.contains(where: { $0 === view }) {
        stack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }
      for (index, button) in buttons.enumerated() where stack.arrangedSubviews.firstIndex(of: button) != index {
        stack.insertArrangedSubview(button, at: index)
      }
      entryGuide.preferredFocusEnvironments = stack.arrangedSubviews
      install()
    }

    /// Every accessory is the same circle, whatever its symbol's proportions.
    private static let side: CGFloat = 66

    /// Symbols of one point size differ in height (the sort arrows stand taller than the
    /// plus), so a taller one is set smaller, down to the plus's height.
    private static func glyph(_ name: String) -> UIImage? {
      let font = UIFont.preferredFont(forTextStyle: .headline)
      func image(_ name: String, _ font: UIFont) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))
      }
      guard let symbol = image(name, font), let plus = image("plus", font) else { return nil }
      let ratio = min(1, plus.size.height / symbol.size.height)
      return image(name, font.withSize(font.pointSize * ratio))
    }

    /// The tab bar's own glyph tabs (Search, Settings) are plain symbols that light up under
    /// focus; a plain button configuration is the same shape. The ink is set by hand: the
    /// button otherwise takes the bar's tint, which stays white in the light theme.
    private static func makeButton() -> UIButton {
      var configuration = UIButton.Configuration.plain()
      configuration.cornerStyle = .capsule
      configuration.contentInsets = .zero
      let button = UIButton(configuration: configuration)
      button.configurationUpdateHandler = { button in
        // The focused platter is white in both themes.
        button.configuration?.baseForegroundColor = button.isFocused ? .black : .label
      }
      NSLayoutConstraint.activate([
        button.widthAnchor.constraint(equalToConstant: side),
        button.heightAnchor.constraint(equalToConstant: side)
      ])
      button.showsMenuAsPrimaryAction = true
      return button
    }
  }
}
#endif
