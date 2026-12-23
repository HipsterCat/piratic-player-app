//
//  CompanyTile.swift
//  Piratic
//
//  A studio or a TV network as a tile and as a logo: the title page's rail, «Подписки» and
//  the company's own page.
//

import SwiftUI
import PiraticUI
import PiraticMetadata

#if !os(tvOS)
/// PiraticMetadata has an `Artwork` of its own.
private typealias Artwork = PiraticUI.Artwork

struct CompanyTile: View {
  let company: ProductionCompany
  let isNetwork: Bool

  var body: some View {
    VStack(spacing: Metrics.cardCaptionSpacing) {
      Color.clear
        .aspectRatio(16 / 10, contentMode: .fit)
        .overlay { CompanyLogo(company: company).padding(20) }
        .modifier(CompanyCardBackground())
      VStack(spacing: 1) {
        Text(verbatim: company.name)
          .font(TypeScale.episodeCardTitle)
          .foregroundStyle(Color.Piratic.text)
        Text(isNetwork ? "SeasonInfo_Network" : "InfoSheet_Studio")
          .font(TypeScale.cardMeta)
          .foregroundStyle(Color.Piratic.subtitle)
      }
      .lineLimit(1)
    }
    .accessibilityElement(children: .combine)
  }
}

/// The company's logo in the page's ink, its name where TMDB has none. Some of TMDB's files
/// have no transparency (Darkwoods Productions, 801 Productions): inked, one is a blank
/// rectangle, so it is drawn as it came.
struct CompanyLogo: View {
  let company: ProductionCompany
  @State private var logo: (image: Artwork.PlatformImage, isOpaque: Bool)?

  var body: some View {
    if let url = company.logoURL {
      ZStack {
        if let logo {
          image(logo.image)
            .renderingMode(logo.isOpaque ? .original : .template)
            .resizable()
            .scaledToFit()
            .foregroundStyle(Color.Piratic.text)
            .clipShape(RoundedRectangle(cornerRadius: logo.isOpaque ? 6 : 0, style: .continuous))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .accessibilityHidden(true)
      .task(id: url) {
        guard let image = try? await Artwork.image(for: url), !Task.isCancelled else { return }
        logo = (image, Self.isOpaque(image))
      }
    } else {
      Text(verbatim: company.name)
        .font(TypeScale.actionLabel)
        .foregroundStyle(Color.Piratic.subtitle)
        .multilineTextAlignment(.center)
        .lineLimit(3)
        .minimumScaleFactor(0.7)
        .accessibilityHidden(true)
    }
  }

  private func image(_ picture: Artwork.PlatformImage) -> Image {
#if os(macOS)
    Image(nsImage: picture)
#else
    Image(uiImage: picture)
#endif
  }

  /// By the picture and not by its format: an RGBA file can be solid all over. Sixteen
  /// points a side say enough.
  private static func isOpaque(_ image: Artwork.PlatformImage) -> Bool {
    #if os(macOS)
    guard let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
#else
    guard let picture = image.cgImage else { return false }
#endif
    let side = 16
    var alpha = [UInt8](repeating: 0, count: side * side)
    let isDrawn = alpha.withUnsafeMutableBytes { bytes -> Bool in
      guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                    bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
      context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
      return true
    }
    return isDrawn && alpha.allSatisfy { $0 > 240 }
  }
}

/// The cards' own surface on the iPhone title page and a studio's tile, darker under a finger (`CardPressStyle`).
struct CompanyCardBackground: ViewModifier {
  @Environment(\.cardIsPressed) private var isPressed

  func body(content: Content) -> some View {
    content
      .background {
        ZStack {
          BlockMetrics.shape.fill(.fill.quaternary)
          BlockMetrics.shape.fill(Color.primary.opacity(CardPressStyle.wash(hovered: false, pressed: isPressed)))
        }
      }
      .contentShape(BlockMetrics.shape)
  }
}
#endif
