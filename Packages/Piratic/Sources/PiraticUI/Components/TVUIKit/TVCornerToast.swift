#if os(tvOS)
//
//  TVCornerToast.swift
//  PiraticUI
//
//  The Apple TV app's «Added to Watchlist»: a glass card in the top right corner that
//  fades in, stays a moment and fades out in the same place (Sasha, 2026-12-26). tvOS has
//  no public API for it, so the card is ours on the system's glass.
//
//  Sizes and times are measured from a 4K recording of the TV app.
//

import SwiftUI
import UIKit

/// One card for the whole app, over the page and anything presented on it: a second
/// confirmation changes the words of the one on screen and starts its time again. It takes
/// no focus, so the remote stays on the button that was pressed.
@MainActor
public final class TVCornerToast {
  public static let shared = TVCornerToast()

  private enum Timing {
    static let fade: TimeInterval = 0.32
    static let wordsChange: TimeInterval = 0.2
    static let hold: Duration = .seconds(1.7)
    /// A sentence (an episode's air date, an error) rather than two or three words.
    static let longHold: Duration = .seconds(4)
    static let longMessage = 34
  }

  private var card: TVCornerToastView?
  private var dismissTask: Task<Void, Never>?
  private let presence = UUID()

  private init() {}

  /// `hint` is a quieter line under the words, for what the pressed button can still do.
  public func show(systemImage: String, message: String, hint: String? = nil) {
    guard !message.isEmpty, let window = Self.activeWindow() else { return }
    dismissTask?.cancel()
    if let card, card.window === window {
      // Something may have been presented since: back on top of it.
      window.bringSubviewToFront(card)
      UIView.transition(with: card.words, duration: Timing.wordsChange, options: .transitionCrossDissolve) {
        card.configure(systemImage: systemImage, message: message, hint: hint)
      }
      // From wherever a fade out had got to.
      UIView.animate(withDuration: Timing.wordsChange, delay: 0, options: .beginFromCurrentState) {
        card.setShown(true)
        window.layoutIfNeeded()
      }
    } else {
      card?.removeFromSuperview()
      let card = TVCornerToastView()
      card.configure(systemImage: systemImage, message: message, hint: hint)
      card.install(in: window)
      self.card = card
      UIView.animate(withDuration: Timing.fade, delay: 0, options: .curveEaseInOut) { card.setShown(true) }
    }
    ToastPresence.shared.show(presence)
    AccessibilityNotification.Announcement([message, hint].compactMap(\.self).joined(separator: ". ")).post()
    let hold = Self.hold(for: message + (hint ?? ""))
    dismissTask = Task { [weak self] in
      try? await Task.sleep(for: hold)
      guard !Task.isCancelled else { return }
      self?.hide()
    }
  }

  private func hide() {
    guard let card else { return }
    UIView.animate(withDuration: Timing.fade, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
      card.setShown(false)
    } completion: { [weak self] _ in
      // Shown again while it was leaving: it stays.
      guard let self, self.card === card, !card.isShown else { return }
      card.removeFromSuperview()
      self.card = nil
      ToastPresence.shared.hide(self.presence)
    }
  }

  private static func hold(for message: String) -> Duration {
#if DEBUG
    // `-PIRATICStatusToastSeconds N` keeps it up for screenshots, as it does the error toast.
    let seconds = UserDefaults.standard.double(forKey: "PIRATICStatusToastSeconds")
    if seconds > 0 { return .seconds(seconds) }
#endif
    return message.count > Timing.longMessage ? Timing.longHold : Timing.hold
  }

  private static func activeWindow() -> UIWindow? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    return scene?.keyWindow
  }
}

/// Glyph + words on glass. The glass comes and goes by its `effect`, the words by alpha:
/// glass under a fading alpha loses its backdrop.
final class TVCornerToastView: UIView {
  private enum Layout {
    static let screenInset: CGFloat = 50
    static let minimumSize = CGSize(width: 375, height: 112)
    static let maximumWidth: CGFloat = 720
    static let cornerRadius: CGFloat = 32
    static let horizontalInset: CGFloat = 32
    static let verticalInset: CGFloat = 24
    static let glyphSpacing: CGFloat = 20
  }

  let words = UIView()
  private let surface = UIVisualEffectView(effect: nil)
  private let glyph = UIImageView()
  private let label = UILabel()
  private(set) var isShown = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    translatesAutoresizingMaskIntoConstraints = false
    isAccessibilityElement = true
    accessibilityTraits = .staticText
    accessibilityIdentifier = "piratic.toast"

    surface.cornerConfiguration = .corners(radius: .fixed(Layout.cornerRadius))
    surface.clipsToBounds = true

    glyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .headline)
    glyph.tintColor = .label
    glyph.setContentHuggingPriority(.required, for: .horizontal)
    glyph.setContentCompressionResistancePriority(.required, for: .horizontal)
    label.font = .preferredFont(forTextStyle: .caption1)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .label
    label.numberOfLines = 3

    words.alpha = 0
    for view in [surface, words, glyph, label] { view.translatesAutoresizingMaskIntoConstraints = false }
    addSubview(surface)
    surface.contentView.addSubview(words)
    words.addSubview(glyph)
    words.addSubview(label)
    NSLayoutConstraint.activate([
      surface.leadingAnchor.constraint(equalTo: leadingAnchor),
      surface.trailingAnchor.constraint(equalTo: trailingAnchor),
      surface.topAnchor.constraint(equalTo: topAnchor),
      surface.bottomAnchor.constraint(equalTo: bottomAnchor),
      words.leadingAnchor.constraint(equalTo: surface.contentView.leadingAnchor, constant: Layout.horizontalInset),
      words.trailingAnchor.constraint(equalTo: surface.contentView.trailingAnchor, constant: -Layout.horizontalInset),
      words.topAnchor.constraint(equalTo: surface.contentView.topAnchor, constant: Layout.verticalInset),
      words.bottomAnchor.constraint(equalTo: surface.contentView.bottomAnchor, constant: -Layout.verticalInset),
      glyph.leadingAnchor.constraint(equalTo: words.leadingAnchor),
      glyph.centerYAnchor.constraint(equalTo: words.centerYAnchor),
      label.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: Layout.glyphSpacing),
      label.trailingAnchor.constraint(lessThanOrEqualTo: words.trailingAnchor),
      label.centerYAnchor.constraint(equalTo: words.centerYAnchor),
      label.topAnchor.constraint(greaterThanOrEqualTo: words.topAnchor),
      widthAnchor.constraint(greaterThanOrEqualToConstant: Layout.minimumSize.width),
      widthAnchor.constraint(lessThanOrEqualToConstant: Layout.maximumWidth),
      heightAnchor.constraint(greaterThanOrEqualToConstant: Layout.minimumSize.height)
    ])
    // No wider or taller than the words need past the minimum.
    for hug in [widthAnchor.constraint(equalToConstant: 0), heightAnchor.constraint(equalToConstant: 0)] {
      hug.priority = .fittingSizeLevel
      hug.isActive = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(systemImage: String, message: String, hint: String? = nil) {
    glyph.image = UIImage(systemName: systemImage)
    let text = NSMutableAttributedString(string: message, attributes: [
      .font: UIFont.preferredFont(forTextStyle: .caption1), .foregroundColor: UIColor.label
    ])
    if let hint {
      text.append(NSAttributedString(string: "\n" + hint, attributes: [
        .font: UIFont.preferredFont(forTextStyle: .caption2), .foregroundColor: UIColor.secondaryLabel
      ]))
    }
    label.attributedText = text
    accessibilityLabel = [message, hint].compactMap(\.self).joined(separator: ". ")
  }

  func install(in window: UIWindow) {
    // Settings › Theme pins the root controller, not always the window.
    if let root = window.rootViewController {
      overrideUserInterfaceStyle = root.traitCollection.userInterfaceStyle
    }
    window.addSubview(self)
    NSLayoutConstraint.activate([
      topAnchor.constraint(equalTo: window.topAnchor, constant: Layout.screenInset),
      trailingAnchor.constraint(equalTo: window.trailingAnchor, constant: -Layout.screenInset)
    ])
    window.layoutIfNeeded()
  }

  func setShown(_ shown: Bool) {
    isShown = shown
    words.alpha = shown ? 1 : 0
    if Self.mustNotSample {
      let light = traitCollection.userInterfaceStyle == .light
      surface.effect = nil
      surface.contentView.backgroundColor = shown
        ? UIColor(light ? Color.Piratic.glassSubstituteLight : Color.Piratic.glassSubstitute) : .clear
    } else {
      surface.effect = shown ? UIGlassEffect(style: .regular) : nil
    }
  }

  /// `piraticPlayerGlass`'s rule: a trailer may be playing behind it.
  private static var mustNotSample: Bool {
    UIAccessibility.isReduceTransparencyEnabled || UIAccessibility.isDarkerSystemColorsEnabled
      || DevicePower.isLowPowerAppleTV
  }
}
#endif
