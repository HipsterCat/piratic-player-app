//
//  ArtworkPlate.swift
//  PiraticUI
//
//  What stands where a picture is missing or still on its way: covers, episode stills,
//  portraits, trailers and the skeletons before them all wear this one plate.
//

import SwiftUI

/// The stand-in for a picture: a soft vertical gradient, and the name in the middle where
/// the caller has one (Sasha, 2026-12-23). The caller clips it to its shape and draws the
/// hairline (`piraticGlassRim`), as it does for the picture itself. A cover whose colours
/// are known waits in a mesh of them instead of the grey (Sasha, 2026-12-05).
public struct ArtworkPlate: View {
  private let title: String?
  private let colors: ArtworkColors?
  @Environment(\.colorScheme) private var colorScheme

  /// `title`: nil or blank draws the bare plate (a skeleton has no name yet). `colors`: the
  /// picture's own (`Artwork.colors(for:)`), nil while nobody has seen it.
  public init(title: String? = nil, colors: ArtworkColors? = nil) {
    self.title = title
    self.colors = colors
  }

  public var body: some View {
    if let colors {
      ArtworkColorMesh(colors: colors, brightness: ArtworkColorMesh.titledBrightness)
        .overlay {
          if let title { ArtworkPlateTitle(title, ink: .white) }
        }
        .accessibilityHidden(true)
    } else {
      // Opaque: a plate over a page's coloured backdrop stays the same grey everywhere.
      LinearGradient(stops: Self.stops(dark: colorScheme == .dark), startPoint: .top, endPoint: .bottom)
        .overlay {
          if let title { ArtworkPlateTitle(title) }
        }
        .accessibilityHidden(true)
    }
  }

  /// Dark: lit at the top, settled two thirds down. Light: the page's grey at the top,
  /// darker towards the bottom.
  /// The Apple TV bitmap (`TVUIKitTileArtwork.posterPlate`) draws the same stops.
  nonisolated static func stops(dark: Bool) -> [Gradient.Stop] {
    dark
      ? [.init(color: Color(red: 72 / 255, green: 72 / 255, blue: 74 / 255), location: 0),
         .init(color: Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255), location: 0.7)]
      : [.init(color: Color(red: 242 / 255, green: 242 / 255, blue: 247 / 255), location: 0.3),
         .init(color: Color(red: 218 / 255, green: 218 / 255, blue: 223 / 255), location: 1)]
  }
}

/// The name on an `ArtworkPlate`, and over a cover's own colours while it loads.
public struct ArtworkPlateTitle: View {
  private let title: String
  private let ink: Color

  /// `ink`: white over a cover's colours, where secondary grey is lost.
  public init(_ title: String, ink: Color = .secondary) {
    self.title = title
    self.ink = ink
  }

  public var body: some View {
    Text(verbatim: title.trimmingCharacters(in: .whitespacesAndNewlines))
      .font(Self.font)
      .foregroundStyle(ink)
      .multilineTextAlignment(.center)
      // One size on every plate, never shrunk to fit (Sasha, 2026-12-25).
      .lineLimit(Self.maxLines)
      .padding(10)
      .accessibilityHidden(true)
  }

  /// The Apple TV bitmap (`TVUIKitTileArtwork.posterPlate`) keeps to the same limit.
  nonisolated static let maxLines = 4

  private static var font: Font {
#if os(macOS)
    // The Mac's subheadline is 11 pt, lost on a cover.
    .title3.weight(.semibold)
#else
    .subheadline.weight(.semibold)
#endif
  }
}

#if DEBUG
#Preview("Artwork plates") {
  let poster = RoundedRectangle(cornerRadius: Metrics.cardCornerRadius, style: .continuous)
  VStack(spacing: 16) {
    HStack(spacing: 12) {
      ForEach(["Паника", "Как Гринч украл Рождество", " "], id: \.self) { title in
        ArtworkPlate(title: title)
          .aspectRatio(CardAspect.poster.ratio, contentMode: .fit)
          .clipShape(poster)
          .piraticGlassRim(in: poster)
      }
    }
    ArtworkPlate(title: "6. Паническая атака")
      .aspectRatio(CardAspect.landscape.ratio, contentMode: .fit)
      .clipShape(poster)
      .piraticGlassRim(in: poster)
  }
  .padding()
}
#endif
