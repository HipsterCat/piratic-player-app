//
//  SectionHeader.swift
//  PiraticUI
//
//  Shared section title for rows, detail, person and grids.
//

import SwiftUI

/// Semantic section header with optional count, classic chevron and focusable link.
public struct SectionHeader: View {
  private let title: Text
  private let count: String?
  private let showsChevron: Bool
  private let chevronSymbol: String
  private let leadingInset: CGFloat?
  private let mark: ServiceMark?

  @Environment(\.cardFocused) private var focused
  /// Mac: half the cap-height difference between `rowHeader` and `rowChevron`, so the
  /// chevron sits on the capitals' middle; tvOS: both headline-sized. iPhone and iPad:
  /// just above the middle of the lowercase letters, which most of a title is. On the
  /// capitals' middle (1.8) the chevron read as too high (Sasha, 2027-01-01).
#if os(macOS)
  @ScaledMetric(relativeTo: .title2) private var chevronLift: CGFloat = 0.7
#elseif os(tvOS)
  @ScaledMetric(relativeTo: .headline) private var chevronLift: CGFloat = 0
#else
  @ScaledMetric(relativeTo: .title3) private var chevronLift: CGFloat = 0.6
#endif

  public init(
    _ titleKey: LocalizedStringKey,
    count: String? = nil,
    showsChevron: Bool = false,
    chevronSymbol: String = "chevron.forward",
    leadingInset: CGFloat? = nil
  ) {
    self.title = Text(titleKey)
    self.mark = nil
    self.count = count
    self.showsChevron = showsChevron
    self.chevronSymbol = chevronSymbol
    self.leadingInset = leadingInset
  }

  public init(
    title: String,
    mark: ServiceMark? = nil,
    count: String? = nil,
    showsChevron: Bool = false,
    chevronSymbol: String = "chevron.forward",
    leadingInset: CGFloat? = nil
  ) {
    self.title = Text(title)
    self.mark = mark
    self.count = count
    self.showsChevron = showsChevron
    self.chevronSymbol = chevronSymbol
    self.leadingInset = leadingInset
  }

  public var body: some View {
    marked
#if os(iOS)
      .lineLimit(nil)
      .multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.trailing, typeSize > .large ? leadingInset ?? 0 : 0)
#endif
    // Hugs its own words. This used to be `maxWidth: .infinity` with the tap shape
    // over all of it, so the "see all" link — and anything hovering it — covered the
    // full width of the grid: a click level with the title but four columns to the
    // right navigated. The leading inset stays *outside* the shape for the same
    // reason. Callers that want the header to fill a row say so themselves.
    .contentShape(Rectangle())
    .padding(.leading, leadingInset ?? 0)
  }

  @ViewBuilder
  private var marked: some View {
    if let mark {
      HStack(spacing: 9) {
        ServiceMarkDisc(mark: mark)
        content
      }
    } else {
      content
    }
  }

  /// The chevron is a glyph *inside* the title's text, after its last word — not a
  /// view beside the text block. Beside it, a title that wraps («Самые просматриваемые
  /// документалки с 2020») got the chevron centred between its two lines at the far
  /// edge; Music and TV put it after the last word, on the last line (Sasha,
  /// 2026-12-05). A no-break space keeps it from wrapping onto a line of its own.
  @Environment(\.dynamicTypeSize) private var typeSize

  @ViewBuilder
  private var content: some View {
    if let count, !count.isEmpty {
      if typeSize.isAccessibilitySize {
        inlineTitle(count: count)
      } else if showsChevron {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 4) {
            styledTitle
            countCapsule(count)
            chevronText
          }
          .fixedSize()
          inlineTitle(count: count)
        }
      } else {
        HStack(spacing: 4) {
          styledTitle
          countCapsule(count).fixedSize()
        }
      }
    } else if showsChevron {
      Text("\(styledTitle)\u{00A0}\(chevronText)")
        .font(TypeScale.rowHeader)
    } else {
      styledTitle
    }
  }

  private func inlineTitle(count: String) -> Text {
    let number = Text(verbatim: count).font(TypeScale.rowCount).foregroundStyle(.secondary)
    let label = Text("\(styledTitle) \(number)")
    return showsChevron ? Text("\(label)\u{00A0}\(chevronText)") : label
  }

  // `.secondary` the *hierarchical shape style*, not `Color.secondary`. They resolve to
  // the same colour over an opaque background, but only the shape style gets the
  // system's vibrancy treatment when the header sits over a `Material` — which is what
  // makes it read as part of the material rather than painted on top of it.
  private var styledTitle: Text {
    title
      .font(TypeScale.rowHeader)
      .foregroundStyle(.primary)
  }

  /// The smaller, bolder chevron face, lifted so its middle sits where it sat when it
  /// was a separate view, not on its own smaller cap middle (`chevronLift` says where
  /// on each platform). The lift scales with Dynamic Type.
  private var chevronText: Text {
    Text(Image(systemName: chevronSymbol))
      .font(TypeScale.rowChevron)
      .foregroundStyle(.secondary.opacity(0.7 * chevronOpacity))
      .baselineOffset(chevronLift)
  }

  private func countCapsule(_ count: String) -> some View {
    SectionCountCapsule(count)
  }

  private var chevronOpacity: Double {
#if os(tvOS)
    focused ? 1 : 0
#else
    1
#endif
  }
}

/// A section's count in a capsule after its title («1 сезон 8», «Трейлеры и видео 4»).
/// Over the title page's blurred picture the number takes the page's secondary labels'
/// light ink (`secondaryLabelStyle`), and the capsule is the picture itself, lit: a
/// white overlay blend scales the colour under it, so it stays brown over brown and
/// teal over teal. Any neutral fill (`.fill.secondary`, then `.fill.tertiary`) mixed
/// the picture towards grey and still read as a grey pill (Sasha, 2026-12-16, twice;
/// measured on his shot: backdrop rgb 93·108·105, tertiary pill 98·108·107). Plus-lighter
/// adds the same amount to every channel and greys it too. Increase Contrast keeps the
/// plain system fill.
///
/// The blend needs the page under it: inside a `mask`, `compositingGroup` or anything else
/// drawn apart first, there is nothing to blend with and the capsule comes out as plain
/// 30 % white («Все серии», Sasha, 2027-01-01).
///
/// One digit stands in a circle at every text size (Sasha, 2027-01-01), as on Apple TV's
/// pages (`TVPageCountLabel`).
public struct SectionCountCapsule: View {
  private let count: String
  @Environment(\.secondaryLabelsOverArt) private var overArt
  @Environment(\.colorSchemeContrast) private var contrast

  public init(_ count: String) {
    self.count = count
  }

  public var body: some View {
    PillWidth {
      Text(count)
        .font(TypeScale.rowCount)
        .padding(.horizontal, count.count > 1 ? 6 : 0)
        .padding(.vertical, 1)
    }
      // The hierarchical style on plain pages, so a header over a material keeps its
      // vibrancy; over the picture, the light ink of `secondaryLabelStyle`.
      .foregroundStyle(overArt ? AnyShapeStyle(Color.Piratic.text.opacity(SecondaryLabelMetrics.metaOpacity))
                               : AnyShapeStyle(.secondary))
      .background {
        // One chain whatever the state (no `if`), so the capsule keeps its identity
        // when the picture arrives.
        let tinted = overArt && contrast != .increased
        Capsule()
          .fill(tinted ? AnyShapeStyle(Color.white.opacity(SectionCountMetrics.artLift))
                       : AnyShapeStyle(.fill.tertiary))
          .blendMode(tinted ? .overlay : .normal)
      }
  }
}

/// Lays its one child out at its own size, but never narrower than it is tall — what turns
/// "a number with padding" into a pill whose one-digit form is a circle. A frame cannot say
/// it: `minWidth` wants the height as a number, and the height is the text's, which moves
/// with Dynamic Type.
public struct PillWidth: Layout {

  public init() {}

  public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    let size = content.sizeThatFits(proposal)
    return CGSize(width: max(size.width, size.height), height: size.height)
  }

  public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let content = subviews.first else { return }
    content.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
  }
}

public enum SectionCountMetrics {
  /// How much the overlay-blended white lifts the picture under the count: ×1.3 on
  /// dark colours (rgb 93·108·105 → 121·140·136), its hue kept.
  public static let artLift: Double = 0.3
}

#Preview("Section header") {
  VStack(alignment: .leading, spacing: 16) {
    SectionHeader("Continue Watching", count: "8", showsChevron: true)
      .environment(\.cardFocused, true)
    SectionHeader(title: "Credits", count: "24")
    SectionHeader(title: "New & Returning Series", showsChevron: true)
    SectionHeader(title: "Самые просматриваемые документалки с 2020", showsChevron: true)
    SectionHeader(title: "Самые просматриваемые документалки с 2020", count: "24", showsChevron: true)
      .frame(width: 260, alignment: .leading)
      .frame(width: 300, alignment: .leading)

  }
  .padding()
  .background(Color.Piratic.background)
  // .preferredColorScheme(.dark)
}
