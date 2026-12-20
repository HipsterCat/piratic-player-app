import SwiftUI

/// A section of a classic grouped form, for a popup or a page that is not a `Form`: a heading,
/// its rows in one rounded box, a grey footnote (Sasha 2026-12-20: «секции классическая форма
/// будет переиспользуем в других вариантах»). The box is the system's own: iPhone and iPad
/// draw it in the grouped cell colour on the grouped background (`formGroupedBackground`),
/// the Mac as System Settings' boxes on the window.
///
/// Rows are the caller's: they sit inside `FormSection.rowInset`, with their own separators
/// (`FormSectionDivider`) between them.
public struct FormSection<Content: View, Header: View, Footer: View>: View {
  let header: Header
  let footer: Footer
  let content: Content

  public init(@ViewBuilder content: () -> Content,
              @ViewBuilder header: () -> Header,
              @ViewBuilder footer: () -> Footer) {
    self.content = content()
    self.header = header()
    self.footer = footer()
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: FormSectionMetrics.headingSpacing) {
      header
        .font(FormSectionHeading.font)
        .foregroundStyle(FormSectionHeading.style)
        .padding(.horizontal, Self.rowInset)
      VStack(alignment: .leading, spacing: 0) {
        content
      }
      .padding(.horizontal, Self.rowInset)
      .padding(.vertical, FormSectionMetrics.boxPadding)
      .background(Self.boxFill, in: Self.shape)
      .clipShape(Self.shape)
#if os(macOS)
      // System Settings' box: a fill and a hairline, so it reads on the window in both
      // appearances (the fill alone vanished, Sasha's Mac 2026-12-20).
      .overlay(Self.shape.strokeBorder(.separator, lineWidth: 0.5))
#endif
      footer
        .font(.footnote)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Self.rowInset)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private static var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: FormSectionMetrics.cornerRadius, style: .continuous)
  }

  /// From the box's edge to a row's content.
  public static var rowInset: CGFloat { FormSectionMetrics.rowInset }

#if os(macOS)
  private static var boxFill: some ShapeStyle { .fill.quaternary }
#else
#if os(tvOS)
  private static var boxFill: some ShapeStyle { .fill.quaternary }
#else
  private static var boxFill: some ShapeStyle { Color(uiColor: .secondarySystemGroupedBackground) }
#endif
#endif
}

public extension FormSection where Footer == EmptyView {
  init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
    self.init(content: content, header: header, footer: { EmptyView() })
  }
}

public extension FormSection where Header == EmptyView, Footer == EmptyView {
  init(@ViewBuilder content: () -> Content) {
    self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
  }
}

/// A `FormSection` heading's look, for a heading drawn on its own (a folded section).
public enum FormSectionHeading {
#if os(macOS)
  public static let font = Font.headline
  public static let style = HierarchicalShapeStyle.primary
#else
  public static let font = Font.subheadline.weight(.semibold)
  public static let style = HierarchicalShapeStyle.secondary
#endif
}

public enum FormSectionMetrics {
#if os(macOS)
  public static let cornerRadius: CGFloat = 12
  public static let rowInset: CGFloat = 12
  public static let sectionSpacing: CGFloat = 20
  static let headingSpacing: CGFloat = 8
  static let boxPadding: CGFloat = 4
#else
  public static let cornerRadius: CGFloat = 26
  public static let rowInset: CGFloat = 16
  public static let sectionSpacing: CGFloat = 24
  static let headingSpacing: CGFloat = 6
  static let boxPadding: CGFloat = 4
#endif
}

/// A separator between a `FormSection`'s rows, from the text as a list's starts (`leading`:
/// the width of the row's icon and its gap); hidden beside a highlighted row.
public struct FormSectionDivider: View {
  let leading: CGFloat
  let hidden: Bool

  public init(leading: CGFloat = 0, hidden: Bool = false) {
    self.leading = leading
    self.hidden = hidden
  }

  public var body: some View {
    Divider()
      .padding(.leading, leading)
      .opacity(hidden ? 0 : 1)
  }
}

public extension View {
  /// The grouped form's background behind a popup or page made of `FormSection`s: iPhone and
  /// iPad's grouped grey; the Mac keeps its window colour, as System Settings does.
  @ViewBuilder
  func formGroupedBackground() -> some View {
#if os(iOS) || os(visionOS)
    background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
#else
    self
#endif
  }
}
