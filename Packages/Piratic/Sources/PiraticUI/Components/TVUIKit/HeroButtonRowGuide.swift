#if os(tvOS)
//
//  HeroButtonRowGuide.swift
//  PiraticUI
//
//  Up into the title hero from a card right of the buttons has nothing above it in the
//  row's band, and went over the row onto the synopsis. A full-width `UIFocusGuide` over
//  that band leads to the row's entry control: Play, or Follow when it leads. Off while a
//  button has focus, so Left and Right stay between the buttons.
//

import SwiftUI
import UIKit

public struct HeroButtonRowGuide: UIViewRepresentable {
  private let link: TVHeroActionRowLink

  public init(link: TVHeroActionRowLink) {
    self.link = link
  }

  public func makeUIView(context: Context) -> HeroButtonRowGuideView {
    let view = HeroButtonRowGuideView()
    view.isUserInteractionEnabled = false
    view.isAccessibilityElement = false
    view.link = link
    link.guide = view
    view.retarget()
    return view
  }

  public func updateUIView(_ view: HeroButtonRowGuideView, context: Context) {}
}

public final class HeroButtonRowGuideView: UIView {
  private let guide = UIFocusGuide()
  weak var link: TVHeroActionRowLink?
  /// Focus is on a hero button already.
  var suspended = false {
    didSet { if suspended != oldValue { retarget() } }
  }

  public override var canBecomeFocused: Bool { false }

  /// The guide prefers this view, and this view answers when the engine asks: which button
  /// is the entry changes with the title's state.
  public override var preferredFocusEnvironments: [UIFocusEnvironment] {
    link?.row?.preferredFocusEnvironments ?? []
  }

  public override init(frame: CGRect) {
    super.init(frame: frame)
    addLayoutGuide(guide)
    guide.preferredFocusEnvironments = [self]
    NSLayoutConstraint.activate([
      guide.leadingAnchor.constraint(equalTo: leadingAnchor),
      guide.trailingAnchor.constraint(equalTo: trailingAnchor),
      guide.topAnchor.constraint(equalTo: topAnchor),
      guide.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func retarget() {
    guide.isEnabled = !suspended && link?.row != nil
  }
}
#endif
