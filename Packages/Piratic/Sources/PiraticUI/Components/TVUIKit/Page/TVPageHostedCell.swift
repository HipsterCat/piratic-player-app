#if os(tvOS)
//
//  TVPageHostedCell.swift
//  PiraticUI
//
//  A full-width section whose content is a SwiftUI view the page does not draw
//  itself — the title page's hero, season rail, versions and trailers. The cell
//  never takes focus; the controls inside it do. Asked for focus as a whole (the page
//  opens, Menu returns to the top), the hero's cell names its entry control.
//

import SwiftUI
import UIKit

final class TVPageHostedCell: UICollectionViewCell {
  private var host: UIHostingController<AnyView>?
  /// The hero's buttons, when this cell holds them (the row says so itself): focus given to
  /// the cell goes to Play, or Follow when it leads.
  weak var heroRow: TVHeroActionRowView?
  /// The height the content asked for, each time the layout measures it.
  var onMeasure: ((CGFloat) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    contentView.clipsToBounds = false
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var canBecomeFocused: Bool { false }

  override var preferredFocusEnvironments: [UIFocusEnvironment] {
    // Empty while a control inside already has focus, so Up can leave for the tab bar
    // — the same rule as `TVPageHeroCell`.
    if holdsFocus { return [] }
    guard let view = host?.view else { return super.preferredFocusEnvironments }
    if let heroRow, heroRow.isDescendant(of: view), let entry = heroRow.entryButton { return [entry] }
    return [view]
  }

  /// Asked of the focus system: a SwiftUI control inside is no `UIView` with `isFocused`.
  private var holdsFocus: Bool {
    guard let item = UIFocusSystem.focusSystem(for: self)?.focusedItem else { return false }
    return contains(item)
  }

  func show(_ view: AnyView?, parent: UIViewController) {
    guard let view else {
      detach()
      return
    }
    let root = AnyView(view.onGeometryChange(for: CGFloat.self, of: \.size.height) { [weak self] height in
      self?.contentHeightChanged(to: height)
    })
    if let host {
      host.rootView = root
    } else {
      let host = UIHostingController(rootView: root)
      host.view.backgroundColor = .clear
      host.view.translatesAutoresizingMaskIntoConstraints = false
      // The cell is already laid out in the collection's coordinates; the hosting
      // controller's own safe area would inset the hero a second time.
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      parent.addChild(host)
      contentView.addSubview(host.view)
      NSLayoutConstraint.activate([
        host.view.topAnchor.constraint(equalTo: contentView.topAnchor),
        host.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        host.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        host.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      ])
      host.didMove(toParent: parent)
      self.host = host
    }
  }

  /// Content that grows by itself, with nothing else changing on the page: the collection does
  /// not hear of the hosting view's new size and kept the cell as it was. The episodes went from
  /// their first line (82 pt) to their cards (451 pt) and were drawn over the hero's buttons and
  /// the trailers until the next press (2026-12-25). Asks for `preferredLayoutAttributesFitting`.
  private func contentHeightChanged(to height: CGFloat) {
    guard abs(height - bounds.height) > 1 else { return }
    // Animated by default: the rows slid to their new places while the page had moved with them
    // at once, and the focused card jumped 369 pt and came back.
    UIView.performWithoutAnimation { invalidateIntrinsicContentSize() }
  }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let attributes = super.preferredLayoutAttributesFitting(layoutAttributes)
    guard let host else { return attributes }
    let width = layoutAttributes.size.width
    let fitted = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    let height = max(fitted.height.rounded(.up), 1)
    onMeasure?(height)
    attributes.size = CGSize(width: width, height: height)
    return attributes
  }

  private func detach() {
    guard let host else { return }
    host.willMove(toParent: nil)
    host.view.removeFromSuperview()
    host.removeFromParent()
    self.host = nil
  }
}
#endif
