//
//  BrandPlate.swift
//  PiraticUI
//
//  A service's card: its large mark on its own colour, as the streaming services' cards are,
//  and behind the mark a leaning wall of the covers of what is there, sinking into that
//  colour, as Apple TV's own banners have it (Sasha, 2026-12-26).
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

  /// The covers it takes to fill the wall without repeating one.
  public static let coverCount = wall.count

  /// The wall's places by column (from the trailing edge) and row, the clearest seen first.
  private static let wall: [(column: Int, row: Int)] = [
    (1, 0), (1, 1), (2, 0), (2, 1), (0, 0), (0, 1), (1, -1), (3, 0), (3, 1), (3, -1),
  ]
  /// With fewer covers than this, none is shown twice.
  private static let repeatingCount = 6

  /// The wall leans about a point right of the middle.
  static let tilt = Angle.degrees(-8)
  static let tiltAnchor = UnitPoint(x: 0.7, y: 0.5)

  /// How the wall sinks into the card's colours: under the mark into the first one, along
  /// the bottom (from there up) into the second.
  static let sideFade: [(location: CGFloat, opacity: CGFloat)] = [(0.18, 1), (0.34, 0.9), (0.52, 0.5), (0.74, 0)]
  static let bottomFade: [(location: CGFloat, opacity: CGFloat)] = [(0, 0.55), (0.4, 0)]
  /// Bright covers glare on a dark page.
  static func shade(isDark: Bool) -> CGFloat { isDark ? 0.16 : 0.04 }

  struct Layout: Equatable {
    struct Cover: Equatable {
      /// Which of the given covers stands here.
      var index: Int
      /// Before the wall is tilted.
      var frame: CGRect
    }
    /// The square the mark is fitted into.
    var mark: CGRect
    var covers: [Cover]
  }

  /// With no covers the mark has the card to itself.
  func layout(in size: CGSize, covers count: Int) -> Layout {
    guard count > 0 else {
      let side = size.height * 0.5 * markScale
      return Layout(mark: CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side),
                    covers: [])
    }
    let height = size.height * 0.56
    let width = height * CardAspect.poster.ratio
    let gap = size.height * 0.04
    let places = count < Self.repeatingCount ? Self.wall.prefix(count) : Self.wall[...]
    let covers = places.enumerated().map { index, place in
      // Every other column hangs lower, as bricks are laid.
      let drop = place.column.isMultiple(of: 2) ? 0 : height * 0.33
      let frame = CGRect(x: size.width - (CGFloat(place.column) + 0.62) * (width + gap),
                         y: size.height / 2 - height / 2 + (CGFloat(place.row) - 0.5) * (height + gap) + drop,
                         width: width, height: height)
      return Layout.Cover(index: index % count, frame: frame)
    }
    let side = size.height * 0.37 * markScale
    return Layout(mark: CGRect(x: size.height * 0.31 - side / 2, y: (size.height - side) / 2, width: side, height: side),
                  covers: covers)
  }
}

/// The plate with what is on it, as big as it is given.
struct BrandPlateView: View {
  let plate: BrandPlate
  let posters: [MediaCard]
  @Environment(\.colorScheme) private var colorScheme

  private struct Place: Identifiable {
    let id: String
    let card: MediaCard
    let frame: CGRect
  }

  var body: some View {
    let isDark = colorScheme == .dark
    let colors = plate.wash(isDark: isDark).colors
    GeometryReader { proxy in
      let layout = plate.layout(in: proxy.size, covers: posters.count)
      ZStack(alignment: .topLeading) {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        if !layout.covers.isEmpty {
          wall(layout)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .rotationEffect(BrandPlate.tilt, anchor: BrandPlate.tiltAnchor)
          fade(BrandPlate.sideFade, into: colors[0], from: .leading, to: .trailing)
          fade(BrandPlate.bottomFade, into: colors[1], from: .bottom, to: .top)
          Color.black.opacity(BrandPlate.shade(isDark: isDark))
        }
        Image.piraticUI(plate.mark)
          .resizable()
          .scaledToFit()
          .foregroundStyle(.white)
          .frame(width: layout.mark.width, height: layout.mark.height)
          .offset(x: layout.mark.minX, y: layout.mark.minY)
      }
    }
    // The wall is wider than the card, and what is clipped off would still take clicks.
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func wall(_ layout: BrandPlate.Layout) -> some View {
    let places = layout.covers.enumerated().map { place, cover in
      Place(id: "\(place)-\(posters[cover.index].id)", card: posters[cover.index], frame: cover.frame)
    }
    return ZStack(alignment: .topLeading) {
      ForEach(places) { place in
        CollectionFanCover(card: place.card, size: place.frame.size, isFront: false)
          .offset(x: place.frame.minX, y: place.frame.minY)
      }
    }
  }

  private func fade(_ stops: [(location: CGFloat, opacity: CGFloat)], into color: Color,
                    from start: UnitPoint, to end: UnitPoint) -> some View {
    LinearGradient(stops: stops.map { .init(color: color.opacity($0.opacity), location: $0.location) },
                   startPoint: start, endPoint: end)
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
