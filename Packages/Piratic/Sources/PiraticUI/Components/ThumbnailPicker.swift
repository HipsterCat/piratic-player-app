//
//  ThumbnailPicker.swift
//  PiraticUI
//
//  One choice out of a few, each shown as a small picture with its name under it, as
//  System Settings › Appearance does (Sasha, 2027-01-01). SwiftUI has no picker style for
//  it, so the row is ours: plain buttons, the system's tint for the ring.
//

#if !os(tvOS)
import SwiftUI

/// A form row: the title, and the pictures at its trailing edge, or under it where they
/// don't fit beside it (iPhone, large text).
public struct ThumbnailPicker<Value: Hashable, Thumbnail: View>: View {
  private let title: LocalizedStringKey
  private let options: [Value]
  @Binding private var selection: Value
  private let label: (Value) -> Text
  private let thumbnail: (Value) -> Thumbnail

  public init(_ title: LocalizedStringKey,
              options: [Value],
              selection: Binding<Value>,
              label: @escaping (Value) -> Text,
              @ViewBuilder thumbnail: @escaping (Value) -> Thumbnail) {
    self.title = title
    self.options = options
    _selection = selection
    self.label = label
    self.thumbnail = thumbnail
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .top, spacing: 16) {
        Text(title)
        Spacer(minLength: 0)
        HStack(alignment: .top, spacing: ThumbnailMetrics.spacing) { tiles }
          // Or the row's spacer takes half the width and the names are squeezed.
          .fixedSize()
      }
      VStack(alignment: .leading, spacing: 12) {
        Text(title)
        HStack(alignment: .top, spacing: 0) {
          tiles.frame(minWidth: ThumbnailMetrics.size.width, maxWidth: .infinity)
        }
      }
    }
    .padding(.vertical, ThumbnailMetrics.ringOutset)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(title))
  }

  private var tiles: some View {
    ForEach(options, id: \.self) { option in
      let isSelected = option == selection
      Button {
        selection = option
      } label: {
        VStack(spacing: ThumbnailMetrics.ringOutset + 4) {
          thumbnail(option)
            .frame(width: ThumbnailMetrics.size.width, height: ThumbnailMetrics.size.height)
            .clipShape(.rect(cornerRadius: ThumbnailMetrics.cornerRadius))
            .overlay {
              RoundedRectangle(cornerRadius: ThumbnailMetrics.cornerRadius)
                .strokeBorder(.primary.opacity(0.15), lineWidth: 0.5)
            }
            .overlay {
              if isSelected {
                RoundedRectangle(cornerRadius: ThumbnailMetrics.cornerRadius + ThumbnailMetrics.ringOutset)
                  .strokeBorder(.tint, lineWidth: 3)
                  .padding(-ThumbnailMetrics.ringOutset)
              }
            }
            .accessibilityHidden(true)
          label(option)
            .font(.callout)
            .fontWeight(isSelected ? .semibold : .regular)
            .foregroundStyle(isSelected ? .primary : .secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
  }
}

private enum ThumbnailMetrics {
#if os(macOS)
  /// System Settings' own.
  static let size = CGSize(width: 67, height: 44)
  static let spacing: CGFloat = 12
#else
  static let size = CGSize(width: 96, height: 64)
  static let spacing: CGFloat = 20
#endif
  static let cornerRadius: CGFloat = 6
  static let ringOutset: CGFloat = 4
}

/// The app in one look, or in several side by side («System» is light and dark halves).
/// On the Mac a window over a desktop, elsewhere a page with its banner and posters.
/// Drawn, so it has nothing to load and stays sharp at any size.
public struct AppearanceThumbnail: View {
  private let schemes: [ColorScheme]

  public init(_ schemes: [ColorScheme]) {
    self.schemes = schemes
  }

  public var body: some View {
    Canvas { context, size in
      let width = size.width / CGFloat(max(schemes.count, 1))
      for (index, scheme) in schemes.enumerated() {
        var part = context
        part.translateBy(x: CGFloat(index) * width, y: 0)
        part.clip(to: Path(CGRect(x: 0, y: 0, width: width, height: size.height)))
        Self.draw(isDark: scheme == .dark, in: part, size: size)
      }
    }
  }

  private static let posters: [Color] = [
    Color(red: 0.96, green: 0.55, blue: 0.35), Color(red: 0.35, green: 0.70, blue: 0.68),
    Color(red: 0.62, green: 0.48, blue: 0.86), Color(red: 0.93, green: 0.74, blue: 0.36),
    Color(red: 0.86, green: 0.42, blue: 0.55)
  ]

  private static func draw(isDark: Bool, in context: GraphicsContext, size: CGSize) {
    let w = size.width, h = size.height
    let page = isDark ? Color(white: 0.11) : .white
#if os(macOS)
    drawWallpaper(isDark: isDark, in: context, rect: CGRect(origin: .zero, size: size))
    // The menu bar and a menu open from it.
    context.fill(Path(CGRect(x: 0, y: 0, width: w, height: h * 0.11)),
                 with: .color(isDark ? .black.opacity(0.3) : .white.opacity(0.45)))
    context.fill(Path(roundedRect: CGRect(x: w * 0.04, y: h * 0.17, width: w * 0.42, height: h * 0.27),
                      cornerRadius: h * 0.06),
                 with: .color(isDark ? Color(red: 0.10, green: 0.12, blue: 0.36).opacity(0.85) : .white.opacity(0.7)))
    // A window running off the corner.
    let window = CGRect(x: w * 0.2, y: h * 0.5, width: w, height: h)
    context.fill(Path(roundedRect: window, cornerRadius: h * 0.14), with: .color(page))
    let dot = h * 0.12
    let lights = [Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18),
                  Color(red: 0.16, green: 0.79, blue: 0.25)]
    for (index, color) in lights.enumerated() {
      let x = window.minX + h * 0.12 + CGFloat(index) * dot * 1.5
      context.fill(Path(ellipseIn: CGRect(x: x, y: window.minY + h * 0.1, width: dot, height: dot)),
                   with: .color(color))
    }
    drawPosters(in: context, x: window.minX + h * 0.12, y: window.minY + h * 0.31, width: h * 0.24, gap: h * 0.07)
#else
    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(page))
    drawWallpaper(isDark: isDark, in: context, rect: CGRect(x: 0, y: 0, width: w, height: h * 0.52))
    // The banner's name and its Play.
    context.fill(Path(roundedRect: CGRect(x: w * 0.06, y: h * 0.2, width: w * 0.3, height: h * 0.07),
                      cornerRadius: h * 0.035), with: .color(.white.opacity(0.9)))
    context.fill(Path(roundedRect: CGRect(x: w * 0.06, y: h * 0.33, width: w * 0.2, height: h * 0.11),
                      cornerRadius: h * 0.055), with: .color(.white))
    drawPosters(in: context, x: w * 0.06, y: h * 0.62, width: h * 0.26, gap: h * 0.07)
#endif
  }

  private static func drawWallpaper(isDark: Bool, in context: GraphicsContext, rect: CGRect) {
    let sky = isDark
      ? [Color(red: 0.25, green: 0.14, blue: 0.52), Color(red: 0.06, green: 0.10, blue: 0.38)]
      : [Color(red: 0.70, green: 0.84, blue: 0.97), Color(red: 0.25, green: 0.52, blue: 0.90)]
    context.fill(Path(rect), with: .linearGradient(Gradient(colors: sky), startPoint: rect.origin,
                                                   endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
    let wave = Path { path in
      path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
      path.addCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                    control1: CGPoint(x: rect.midX, y: rect.maxY * 0.9),
                    control2: CGPoint(x: rect.midX, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
      path.closeSubpath()
    }
    context.fill(wave, with: .color(isDark ? Color(red: 0.16, green: 0.28, blue: 0.80).opacity(0.6)
                                           : Color(red: 0.10, green: 0.36, blue: 0.82).opacity(0.5)))
  }

  private static func drawPosters(in context: GraphicsContext, x: CGFloat, y: CGFloat, width: CGFloat, gap: CGFloat) {
    for (index, color) in posters.enumerated() {
      let rect = CGRect(x: x + CGFloat(index) * (width + gap), y: y, width: width, height: width * 1.5)
      context.fill(Path(roundedRect: rect, cornerRadius: width * 0.15), with: .color(color))
    }
  }
}

#if DEBUG
/// The theme row as Settings › Appearance has it.
struct PreviewThemePicker: View {
  @State private var selection = 0
  private let names = ["Системная", "Светлая", "Тёмная"]
  private let schemes: [[ColorScheme]] = [[.light, .dark], [.light], [.dark]]

  var body: some View {
    Form {
      ThumbnailPicker("Тема", options: [0, 1, 2], selection: $selection, label: { Text(verbatim: names[$0]) },
                      thumbnail: { AppearanceThumbnail(schemes[$0]) })
    }
    .formStyle(.grouped)
  }
}

#Preview("Theme picker") { PreviewThemePicker() }
#endif
#endif
