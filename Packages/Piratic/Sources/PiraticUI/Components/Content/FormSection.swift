import SwiftUI

/// A section of a classic grouped form, for a popup or a page that is not a `Form`: a heading,
/// its rows in one rounded box, a grey footnote (Sasha 2026-12-20: «секции классическая форма
/// будет переиспользуем в других вариантах»). The box is the system's own: iPhone and iPad
/// draw it in the grouped cell colour on the grouped background (`formGroupedBackground`),
/// the Mac with `GroupBox`, whose box is the one a `Form` in `.formStyle(.grouped)` draws.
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
#if os(macOS)
      // The system's own box, no border: a grouped `Form`'s layer is primary at 3 %, 12 pt
      // continuous corners, and `GroupBox` draws the same one; no public colour is equal
      // (`quaternarySystemFill` is 2.7 %). Measured on macOS 27, 2026-12-20.
      .background {
        GroupBox {
          Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
      }
#else
      .background(Self.boxFill, in: Self.shape)
#endif
      .clipShape(Self.shape)
      footer
        .font(FormSectionMetrics.footerFont)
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

#if os(tvOS)
  private static var boxFill: some ShapeStyle { .fill.quaternary }
#elseif !os(macOS)
  private static var boxFill: some ShapeStyle { Color(uiColor: .secondarySystemGroupedBackground) }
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
  public static let font = Font.body.weight(.semibold)
  public static let style = HierarchicalShapeStyle.primary
#else
  public static let font = Font.subheadline.weight(.semibold)
  public static let style = HierarchicalShapeStyle.secondary
#endif
}

public enum FormSectionMetrics {
#if os(macOS)
  // A grouped `Form`'s own, read off its layers (macOS 27, 2026-12-20).
  public static let cornerRadius: CGFloat = 12
  public static let rowInset: CGFloat = 10
  /// Above and below a row's content.
  public static let rowPadding: CGFloat = 10
  public static let sectionSpacing: CGFloat = 30
  static let headingSpacing: CGFloat = 10
  static let boxPadding: CGFloat = 0
  public static let footerFont = Font.subheadline
#else
  public static let cornerRadius: CGFloat = 26
  public static let rowInset: CGFloat = 16
  /// Above and below a row's content.
  public static let rowPadding: CGFloat = 8
  public static let sectionSpacing: CGFloat = 24
  static let headingSpacing: CGFloat = 6
  static let boxPadding: CGFloat = 4
  public static let footerFont = Font.footnote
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
    line
      .padding(.leading, leading)
      .opacity(hidden ? 0 : 1)
  }

  @ViewBuilder
  private var line: some View {
#if os(macOS)
    // A grouped `Form`'s separator is half as strong as `Divider`'s.
    Rectangle().fill(.quinary).frame(height: 1)
#else
    Divider()
#endif
  }
}

public extension View {
  /// The grouped form's background behind a popup or page made of `FormSection`s: iPhone and
  /// iPad's grouped grey; on the Mac the window's colour, which is what a grouped `Form` paints.
  @ViewBuilder
  func formGroupedBackground() -> some View {
#if os(iOS) || os(visionOS)
    background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
#elseif os(macOS)
    background(.windowBackground)
#else
    self
#endif
  }
}
