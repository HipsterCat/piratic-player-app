//
//  ServiceMark.swift
//  PiraticUI
//
//  A service's mark as a disc before the title of its row (Sasha, 2026-12-26, after Apple TV's
//  «Paramount+ ›»). `SectionHeader` draws it in SwiftUI, `TVPageHeaderView` as a picture.
//

import SwiftUI

public struct ServiceMark: Hashable, Sendable {
  /// In `Media.xcassets`. A one-colour one is drawn white.
  public let artwork: String
  /// Under a mark that does not fill the disc; nil for one that is a disc itself.
  public let plate: UInt32?
  /// The drawing's side against the disc's.
  public let scale: CGFloat

  public init(artwork: String, plate: UInt32? = nil, scale: CGFloat = 1) {
    self.artwork = artwork
    self.plate = plate
    self.scale = scale
  }
}

public struct ServiceMarkDisc: View {
  let mark: ServiceMark
  /// Nil: beside a row's title.
  let fixedSide: CGFloat?
#if os(macOS)
  @ScaledMetric(relativeTo: .title2) private var rowSide: CGFloat = 30
#elseif os(tvOS)
  @ScaledMetric(relativeTo: .headline) private var rowSide: CGFloat = 48
#else
  @ScaledMetric(relativeTo: .title3) private var rowSide: CGFloat = 34
#endif

  public init(mark: ServiceMark, side: CGFloat? = nil) {
    self.mark = mark
    fixedSide = side
  }

  private var side: CGFloat { fixedSide ?? rowSide }

  public var body: some View {
    Image.piraticUI(mark.artwork)
      .resizable()
      .scaledToFit()
      .foregroundStyle(.white)
      .frame(width: side * mark.scale, height: side * mark.scale)
      .frame(width: side, height: side)
      .background(mark.plate.map(BrandPlate.Wash.color) ?? .clear)
      .clipShape(Circle())
      .overlay { Circle().strokeBorder(.separator, lineWidth: 0.5) }
      .accessibilityHidden(true)
  }
}

#if os(tvOS)
import UIKit

extension ServiceMark {
  @MainActor
  func image(side: CGFloat) -> UIImage {
    let size = CGSize(width: side, height: side)
    let source = UIImage(named: artwork, in: .module, with: nil)
    let drawing = source?.renderingMode == .alwaysTemplate
      ? source?.withTintColor(.white, renderingMode: .alwaysOriginal) : source
    return TVUIKitTileArtwork.render(size: size) { context in
      let disc = CGRect(origin: .zero, size: size)
      context.addEllipse(in: disc)
      context.clip()
      if let plate {
        UIColor(BrandPlate.Wash.color(plate)).setFill()
        UIRectFill(disc)
      }
      if let drawing {
        let inset = side * (1 - scale) / 2
        TVUIKitCollectionFan.draw(drawing, aspectFitIn: disc.insetBy(dx: inset, dy: inset))
      }
    }
  }
}
#endif
