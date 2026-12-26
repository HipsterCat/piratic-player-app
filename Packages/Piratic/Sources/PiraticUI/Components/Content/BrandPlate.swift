//
//  BrandPlate.swift
//  PiraticUI
//
//  A service's card: its large mark on its own colour, as the streaming services' cards are,
//  and beside the mark a small grid of the covers of what is there (Sasha, 2026-12-26).
//  The colours and the places are here once; `CollectionTile` draws them in SwiftUI, and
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

    private static func color(_ hex: UInt32) -> Color {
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

  /// The most covers a card shows: two rows of three.
  public static let coverCount = 6

  struct Layout: Equatable {
    /// The square the mark is fitted into.
    var mark: CGRect
    var covers: [CGRect]
  }

  /// Fewer than six covers make a narrower grid, always a full one (of five, four are shown);
  /// with none the mark has the card to itself.
  func layout(in size: CGSize, covers count: Int) -> Layout {
    let count = min(max(count, 0), Self.coverCount)
    let inset = size.height * 0.09
    let gap = size.height * 0.035
    let height = (size.height - inset * 2 - gap) / 2
    let width = height * CardAspect.poster.ratio
    let rows = count > 3 ? 2 : 1
    let columns = count > 3 ? count / 2 : count
    let gridWidth = CGFloat(columns) * width + CGFloat(max(columns - 1, 0)) * gap
    let gridHeight = CGFloat(rows) * height + CGFloat(rows - 1) * gap
    let left = size.width - inset - gridWidth
    let top = (size.height - gridHeight) / 2
    let frames = (0..<(rows * columns)).map { index in
      CGRect(x: left + CGFloat(index % columns) * (width + gap),
             y: top + CGFloat(index / columns) * (height + gap), width: width, height: height)
    }
    let side = size.height * (count == 0 ? 0.5 : 0.42) * markScale
    let room = count == 0 ? size.width : left
    return Layout(mark: CGRect(x: (room - side) / 2, y: (size.height - side) / 2, width: side, height: side),
                  covers: frames)
  }
}

/// The plate with what is on it, as big as it is given.
struct BrandPlateView: View {
  let plate: BrandPlate
  let posters: [MediaCard]
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    GeometryReader { proxy in
      let layout = plate.layout(in: proxy.size, covers: posters.count)
      ZStack(alignment: .topLeading) {
        LinearGradient(colors: plate.wash(isDark: colorScheme == .dark).colors,
                       startPoint: .topLeading, endPoint: .bottomTrailing)
        Image.piraticUI(plate.mark)
          .resizable()
          .scaledToFit()
          .foregroundStyle(.white)
          .frame(width: layout.mark.width, height: layout.mark.height)
          .offset(x: layout.mark.minX, y: layout.mark.minY)
        ForEach(Array(zip(posters, layout.covers)), id: \.0.id) { card, frame in
          CollectionFanCover(card: card, size: frame.size, isFront: false)
            .offset(x: frame.minX, y: frame.minY)
        }
      }
    }
    .accessibilityHidden(true)
  }
}

/// The pointer's (and the keyboard focus') shade over a card's picture: one for posters, stills,
/// channels and the cards of services.
public struct CardHoverShade: View {
  private let isEngaged: Bool

  public init(isEngaged: Bool) {
    self.isEngaged = isEngaged
  }

  public var body: some View {
    Color.black.opacity(isEngaged ? 0.1 : 0)
      .allowsHitTesting(false)
  }
}
