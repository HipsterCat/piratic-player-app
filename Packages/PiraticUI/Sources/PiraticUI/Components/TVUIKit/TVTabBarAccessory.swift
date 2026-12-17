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
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: container.topAnchor),
        stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: container.trailingAnchor)
      ])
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
        button.configuration?.image = UIImage(systemName: item.systemImage)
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
      install()
    }

    /// The tab bar's own glyph tabs (Search, Settings) are plain symbols that light up under
    /// focus; a plain button configuration is the same shape.
    private static func makeButton() -> UIButton {
      var configuration = UIButton.Configuration.plain()
      configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .headline)
      configuration.cornerStyle = .capsule
      let button = UIButton(configuration: configuration)
      button.showsMenuAsPrimaryAction = true
      return button
    }
  }
}
#endif
