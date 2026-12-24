#if os(tvOS)
//
//  TVPageHostedCell.swift
//  PiraticUI
//
//  A full-width section whose content is a SwiftUI view the page does not draw
//  itself — the title page's hero, season rail, versions and trailers. The cell
//  never takes focus; the controls inside it do. Up into the hero from the right
//  lands on the entry control through a full-width guide, the same job the
//  button-row guide did while the hero sat in a SwiftUI scroll.
//

import SwiftUI
import UIKit

final class TVPageHostedCell: UICollectionViewCell {
  private var host: UIHostingController<AnyView>?
  private let entryGuide = UIFocusGuide()
  /// Hero: Up from a card to the right of the buttons goes to Play / Follow.
  var redirectsEntryFocus = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    contentView.clipsToBounds = false
    contentView.addLayoutGuide(entryGuide)
    NSLayoutConstraint.activate([
      entryGuide.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      entryGuide.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      entryGuide.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      entryGuide.heightAnchor.constraint(equalToConstant: 96),
    ])
    entryGuide.isEnabled = false
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var canBecomeFocused: Bool { false }

  override var preferredFocusEnvironments: [UIFocusEnvironment] {
    // Empty while a control inside already has focus, so Up can leave for the tab bar
    // — the same rule as `TVPageHeroCell`.
    if Self.containsFocused(host?.view) { return [] }
    if let entry = entryView { return [entry] }
    if let view = host?.view { return [view] }
    return super.preferredFocusEnvironments
  }

  func show(_ view: AnyView?, parent: UIViewController) {
    guard let view else {
      detach()
      return
    }
    if let host {
      host.rootView = view
    } else {
      let host = UIHostingController(rootView: view)
      host.view.backgroundColor = .clear
      host.view.translatesAutoresizingMaskIntoConstraints = false
      // The cell is already laid out in the collection's coordinates; the hosting
      // controller's own safe area would inset the hero a second time.
      host.safeAreaRegions = []
      // Height 0 hosted sections are estimated: when the SwiftUI root grows after
      // the first layout, the hosting view reports a new intrinsic size so the
      // collection can ask `preferredLayoutAttributesFitting` again.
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
    updateEntryGuide()
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    redirectsEntryFocus = false
    entryGuide.isEnabled = false
  }

  override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    updateEntryGuide()
  }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let attributes = super.preferredLayoutAttributesFitting(layoutAttributes)
    guard let host else { return attributes }
    let width = layoutAttributes.size.width
    let fitted = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    let height = max(fitted.height.rounded(.up), 1)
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

  private var entryView: UIView? {
    guard redirectsEntryFocus, let root = host?.view else { return nil }
    return Self.firstView(in: root) { view in
      let id = view.accessibilityIdentifier ?? ""
      return id == "piratic.hero.play" || id == "piratic.hero.follow"
    }
  }

  private func updateEntryGuide() {
    guard redirectsEntryFocus, let entry = entryView else {
      entryGuide.isEnabled = false
      return
    }
    let focusInside = entry.isFocused || (host?.view.subviews.contains { $0.isFocused } ?? false)
      || Self.containsFocused(host?.view)
    entryGuide.preferredFocusEnvironments = [entry]
    entryGuide.isEnabled = !focusInside
  }

  private static func containsFocused(_ view: UIView?) -> Bool {
    guard let view else { return false }
    if view.isFocused { return true }
    return view.subviews.contains { containsFocused($0) }
  }

  private static func firstView(in view: UIView, where matches: (UIView) -> Bool) -> UIView? {
    if matches(view) { return view }
    for child in view.subviews {
      if let found = firstView(in: child, where: matches) { return found }
    }
    return nil
  }
}
#endif
