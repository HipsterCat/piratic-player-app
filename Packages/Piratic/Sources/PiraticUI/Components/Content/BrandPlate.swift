//
//  BrandPlate.swift
//  PiraticUI
//
//  A service's card: its large mark in the middle of its own colour, as the streaming services'
//  cards are, and nothing else (Sasha, 2026-12-26: covers would look the same on all of them).
//  The colours and the place are here once; `CollectionTile` draws them in SwiftUI, and
//  `TVUIKitTileArtwork.brandPlate` into the still cell on Apple TV.
//

import SwiftUI

public struct BrandPlate: Hashable, Sendable {
  /// A diagonal wash, from the top leading corner to the bottom trailing one.
  public struct Wash: Hashable, Sendable {
    public let start: UInt32
    public let end: UInt32

    public init(_ start: UInt32, _ end: UInt32) {
      self.start = start
      self.end = end
    }

    var colors: [Color] { [start, end].map(Self.color) }

    static func color(_ hex: UInt32) -> Color {
      Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
  }

  /// The mark in `Media.xcassets`. A one-colour one is drawn white.
  public let mark: String
  /// For a drawing that leaves part of its square empty.
  public let markScale: CGFloat
  public let light: Wash
  /// Muted: a bright card glares on the dark page.
  public let dark: Wash

  public init(mark: String, markScale: CGFloat = 1, light: Wash, dark: Wash) {
    self.mark = mark
    self.markScale = markScale
    self.light = light
    self.dark = dark
  }

  func wash(isDark: Bool) -> Wash { isDark ? dark : light }

  /// The square the mark is fitted into.
  func markFrame(in size: CGSize) -> CGRect {
    let side = size.height * 0.5 * markScale
    return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
  }
}

/// The plate with its mark, as big as it is given.
struct BrandPlateView: View {
  let plate: BrandPlate
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    GeometryReader { proxy in
      let mark = plate.markFrame(in: proxy.size)
      ZStack(alignment: .topLeading) {
        LinearGradient(colors: plate.wash(isDark: colorScheme == .dark).colors,
                       startPoint: .topLeading, endPoint: .bottomTrailing)
        Image.piraticUI(plate.mark)
          .resizable()
          .scaledToFit()
          .foregroundStyle(.white)
          .frame(width: mark.width, height: mark.height)
          .offset(x: mark.minX, y: mark.minY)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// The pointer's (and the keyboard focus') shade over a card's picture: one for posters, stills,
/// channels and the cards of services. It fades by itself, so its owner needs no animation.
public struct CardHoverShade: View {
  private let isEngaged: Bool
  private let duration: TimeInterval

  public init(isEngaged: Bool, duration: TimeInterval = 0.15) {
    self.isEngaged = isEngaged
    self.duration = duration
  }

#if os(macOS)
  /// The layer is made by the first pointer: most cards never see one.
  @State private var isMade = false

  public var body: some View {
    if isEngaged || isMade {
      ShadeLayer(isEngaged: isEngaged, duration: duration)
        .transition(.identity)
        .onAppear { isMade = true }
        .allowsHitTesting(false)
    }
  }
#else
  public var body: some View {
    Color.black.opacity(isEngaged ? 0.1 : 0)
      .animation(.easeOut(duration: duration), value: isEngaged)
      .allowsHitTesting(false)
  }
#endif
}
