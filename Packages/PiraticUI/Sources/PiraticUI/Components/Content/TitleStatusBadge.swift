//
//  TitleStatusBadge.swift
//  PiraticUI
//
//  The one written badge a title page leads its facts with — «Новый сезон», «Новые
//  серии», «Новая серия через 5 дней», «Премьера»… Apple's TV app puts the same capsule
//  («New», «2027 Golden Globe® Nominee») above the title: a dark fill, a hairline light
//  outline outside it, small semibold words on the capsule's optical middle
//  (Sasha, 2026-11-08; outline, size and centring 2026-12-15).
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public struct TitleStatusBadge: View {
  private let text: String

  public init(_ text: String) {
    self.text = text
  }

  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  public var body: some View {
    let metrics = Self.metrics(dynamicTypeSize)
    Text(verbatim: text)
      .font(Self.font)
      .foregroundStyle(Color.Piratic.text)
#if os(iOS)
      .lineLimit(2)
      .multilineTextAlignment(.center)
#else
      .lineLimit(1)
#endif
      .modifier(OpticalPadding(metrics: metrics))
      .background {
        Self.shape.fill(Color.black.opacity(0.35))
      }
      .overlay {
        // Outside the capsule, not eating into it; Increase Contrast: a solid line.
        Self.shape
          .inset(by: -Self.strokeWidth / 2)
          .stroke(Color.Piratic.text.opacity(contrast == .increased ? 0.9 : 0.3),
                  lineWidth: Self.strokeWidth)
      }
#if os(iOS)
      .fixedSize(horizontal: false, vertical: true)
#else
      .fixedSize()
#endif
  }

  /// Fully rounded (Sasha, 2026-11-08).
  private static let shape = Capsule(style: .continuous)

  // Apple's pill, measured on the TV app (2026-12-15): ~0.57 cap height free above the
  // capitals and below the baseline, ~0.85 cap height on each side of the words.
  nonisolated static let verticalSpaceInCaps: CGFloat = 0.57
  nonisolated static let horizontalSpaceInCaps: CGFloat = 0.85

  /// One text style below the line it sits over (Sasha, 2026-12-15: «на порядок», one
  /// step down the list, not two): iPhone callout → subheadline, iPad subheadline →
  /// footnote, Mac body → callout. tvOS stays caption2, its smallest style.
#if os(tvOS)
  static let strokeWidth: CGFloat = 1
#else
  static let strokeWidth: CGFloat = 0.5
#endif

  static var font: Font { .system(textStyle).weight(.semibold) }

  static var textStyle: Font.TextStyle {
#if os(tvOS)
    .caption2
#elseif os(macOS)
    .callout
#else
    UIDevice.current.userInterfaceIdiom == .pad ? .footnote : .subheadline
#endif
  }

  nonisolated struct Metrics: Sendable {
    var capHeight: CGFloat
    var xHeight: CGFloat
  }

  static func metrics(_ size: DynamicTypeSize) -> Metrics {
#if os(macOS)
    let font = NSFont.preferredFont(forTextStyle: .callout)
#else
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
#if os(tvOS)
    let style: UIFont.TextStyle = .caption2
#else
    let style: UIFont.TextStyle = UIDevice.current.userInterfaceIdiom == .pad ? .footnote : .subheadline
#endif
    let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
#endif
    return Metrics(capHeight: font.capHeight, xHeight: font.xHeight)
  }
}

/// Pads the words by their ink, not their line box: the space above the capitals and
/// below the baseline is set from the font's cap height, and the words sit on the
/// capsule's optical middle — halfway between the capitals' middle and the lowercase
/// middle, since Russian badges are mostly lowercase with descenders («Премьера»).
/// Line-box padding left them a hair low (Sasha, 2026-12-15).
private struct OpticalPadding: ViewModifier {
  let metrics: TitleStatusBadge.Metrics

  func body(content: Content) -> some View {
    OpticalPaddingLayout(metrics: metrics) { content }
  }
}

private struct OpticalPaddingLayout: Layout {
  let metrics: TitleStatusBadge.Metrics

  private var horizontal: CGFloat { (metrics.capHeight * TitleStatusBadge.horizontalSpaceInCaps).rounded() }
  private var vertical: CGFloat { metrics.capHeight * TitleStatusBadge.verticalSpaceInCaps }
  /// The words' middle above the baseline: between cap middle and x-height middle.
  private var inkMiddle: CGFloat { (metrics.capHeight + metrics.xHeight) / 4 }
  /// Half the inked band the capsule is built around.
  private var halfBand: CGFloat { metrics.capHeight / 2 + vertical }

  private func inner(_ proposal: ProposedViewSize) -> ProposedViewSize {
    ProposedViewSize(width: proposal.width.map { max(0, $0 - 2 * horizontal) }, height: nil)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let text = subviews.first else { return .zero }
    let d = text.dimensions(in: inner(proposal))
    // First line's middle to last line's middle, plus half a band on each side.
    let lines = d[.lastTextBaseline] - d[.firstTextBaseline]
    return CGSize(width: d.width + 2 * horizontal, height: (lines + 2 * halfBand).rounded(.up))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let text = subviews.first else { return }
    let d = text.dimensions(in: inner(proposal))
    let lines = d[.lastTextBaseline] - d[.firstTextBaseline]
    // Centre the first-to-last ink middles in the capsule.
    let firstMiddleY = bounds.midY - lines / 2
    let top = firstMiddleY - (d[.firstTextBaseline] - inkMiddle)
    text.place(at: CGPoint(x: bounds.minX + horizontal, y: top),
               proposal: ProposedViewSize(width: d.width, height: d.height))
  }

  func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                         subviews: Subviews, cache: inout ()) -> CGFloat? {
    guard let text = subviews.first else { return nil }
    let d = text.dimensions(in: inner(proposal))
    let lines = d[.lastTextBaseline] - d[.firstTextBaseline]
    let firstBaseline = bounds.height / 2 - lines / 2 + inkMiddle
    switch guide {
    case .firstTextBaseline: return firstBaseline
    case .lastTextBaseline: return firstBaseline + lines
    default: return nil
    }
  }
}

#Preview("Status badge") {
  HStack {
    TitleStatusBadge("Новый сезон")
    Text(verbatim: "2025–26 сериал")
  }
  .padding()
  .background(Color.brown)
  .environment(\.colorScheme, .dark)
}
