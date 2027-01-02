//
//  WideHeroStage.swift
//  PiraticUI
//
//  The Home banner and the title page on a screen wider than a 16:9 picture (a wide Mac
//  window, an iPhone on its side): the picture is not zoomed and cut to fill the width but
//  stands whole at the trailing side, and melts into its own dimmed colour toward the words.
//  An experiment behind a switch (Sasha, 2027-01-02). Both pages take their sizes from here,
//  or the picture jumps in scale as the banner opens.
//

import SwiftUI

#if !os(tvOS)
/// What a hero does with a screen wider than its picture.
public enum WideHeroStyle: Equatable, Sendable {
  /// The picture fills the width, as everywhere else.
  case cropped
  /// The whole picture at the trailing side, the words on its colour beside it.
  case whole
  /// The same, with the title's poster beside the words.
  case wholeWithPoster
}

public extension EnvironmentValues {
  /// The app's switch, for the Home banner.
  @Entry var wideHeroStyle: WideHeroStyle = .cropped
}

public struct WideHeroStage: Equatable, Sendable {
  /// The hero, bars included.
  public let band: CGSize
  /// The whole 16:9 picture, as tall as the band, at its trailing side.
  public let picture: CGSize
  /// An iPhone on its side: the hero is the screen's height.
  public let isPhone: Bool

  /// Narrower screens keep the hero they have: a full-screen window on a 16:9 display is
  /// 1.8 once the menu bar is off it.
  public static let minimumAspect: CGFloat = 1.9
  static let pictureAspect: CGFloat = 16 / 9

  /// Nil when the screen is not wider than the picture. `screen`: its height, bars included.
  public init?(width: CGFloat, screen: CGFloat, isPhone: Bool) {
    guard width > 1, screen > 1, width / screen >= Self.minimumAspect else { return nil }
    let height = (isPhone ? screen : screen * Self.screenShare(aspect: width / screen)).rounded()
    band = CGSize(width: width, height: height)
    picture = CGSize(width: min((height * Self.pictureAspect).rounded(), width), height: height)
    self.isPhone = isPhone
  }

  /// The wider the window, the more of the next row shows under the hero.
  static func screenShare(aspect: CGFloat) -> CGFloat {
    max(0.8, 0.92 - (aspect - minimumAspect) * 0.3)
  }

  /// 2:3, half the band tall.
  public var poster: CGSize {
    let height = (band.height * 0.5).rounded()
    return CGSize(width: (height * CardAspect.poster.ratio).rounded(), height: height)
  }
  public static let posterGap: CGFloat = 24
  public static let posterCornerRadius: CGFloat = 12

  /// An iPhone's logo box, the title page's on its side, so the logo keeps its size.
  var logoBox: CGSize? {
    isPhone ? CGSize(width: (band.height * 0.6).rounded(), height: (band.height * 0.12).rounded()) : nil
  }

#if os(iOS) || os(visionOS)
  @MainActor public static var isPhoneDevice: Bool { UIDevice.current.userInterfaceIdiom == .phone }
#else
  public static let isPhoneDevice = false
#endif

  /// The screen's height a hero was last laid out on: a title page knows its own only after
  /// its first frame, and would open at the full-width height.
  @MainActor public static var lastScreen: CGFloat = 0

  /// Round, from the picture's trailing upper part: its leading edge is always gone, the
  /// trailing one and the top stay (Sasha, 2027-01-02: «там круговой как правило»).
  static var fade: EllipticalGradient {
    EllipticalGradient(stops: [
      .init(color: .black, location: 0),
      .init(color: .black, location: 0.5),
      .init(color: .black.opacity(0.72), location: 0.65),
      .init(color: .black.opacity(0.28), location: 0.82),
      .init(color: .black.opacity(0.07), location: 0.93),
      .init(color: .clear, location: 1)
    ], center: fadeCenter, startRadiusFraction: 0, endRadiusFraction: fadeCenter.x)
  }
  static let fadeCenter = UnitPoint(x: 0.8, y: 0.3)
}

/// The picture's (or its trailer's) place on the stage, faded.
public struct WideHeroStageMask: ViewModifier {
  let stage: WideHeroStage
  /// The hero as drawn: taller than `stage.band` when its words need it.
  let height: CGFloat

  public init(stage: WideHeroStage, height: CGFloat) {
    self.stage = stage
    self.height = height
  }

  public func body(content: Content) -> some View {
    content
      .frame(width: stage.picture.width, height: stage.picture.height)
      .clipped()
      .mask {
        WideHeroStage.fade.mask {
          // A hero taller than its picture: no line where the picture ends.
          LinearGradient(stops: [
            .init(color: .black, location: 0.75),
            .init(color: height > stage.picture.height + 1 ? .clear : .black, location: 1)
          ], startPoint: .top, endPoint: .bottom)
        }
      }
      .frame(width: stage.band.width, height: height, alignment: .topTrailing)
      .allowsHitTesting(false)
  }
}

/// The still on its own dimmed colour.
public struct WideHeroStagePicture: View {
  let urls: [URL]
  let stage: WideHeroStage
  let height: CGFloat
  let gallery: Namespace.ID?
  let onLoaded: (() -> Void)?
  let onFailed: (() -> Void)?
  let onMissing: (() -> Void)?
  let onGaveUp: (() -> Void)?
  @State private var measured: ArtworkColors?

  public init(urls: [URL], stage: WideHeroStage, height: CGFloat, gallery: Namespace.ID? = nil,
              onLoaded: (() -> Void)? = nil, onFailed: (() -> Void)? = nil,
              onMissing: (() -> Void)? = nil, onGaveUp: (() -> Void)? = nil) {
    self.urls = urls
    self.stage = stage
    self.height = height
    self.gallery = gallery
    self.onLoaded = onLoaded
    self.onFailed = onFailed
    self.onMissing = onMissing
    self.onGaveUp = onGaveUp
  }

  public var body: some View {
    let colors = measured ?? urls.lazy.compactMap { Artwork.colors(for: $0) }.first
    ZStack(alignment: .top) {
      Color.black
      if let colors {
        Self.plate(colors).transition(.opacity)
      }
      FallbackRemoteImage(urls: urls, contentMode: .fill, size: stage.picture,
                          resizeMode: .fillTop, paintsFromMemory: true, fadesInFetched: true,
                          onLoaded: onLoaded, onFailed: onFailed, onMissing: onMissing, onGaveUp: onGaveUp,
                          onImage: { measured = ArtworkColors(measuring: $0) ?? measured })
        .galleryBackdropAway(in: gallery)
        .galleryBackdropSource(in: gallery)
        .modifier(WideHeroStageMask(stage: stage, height: height))
    }
    .frame(width: stage.band.width, height: height)
    .clipped()
    .animation(.easeInOut(duration: 0.3), value: colors)
    .accessibilityHidden(true)
  }

  /// The average of the picture's leading side, dark enough for white words on any picture.
  static func plate(_ colors: ArtworkColors) -> Color {
    let mean = ArtworkColors.RGB.average([colors.topLeading, colors.bottomLeading])
    let dim = min(1, plateLuminance / max(mean.luminance, 0.001))
    return Color(.sRGB, red: mean.red * dim, green: mean.green * dim, blue: mean.blue * dim)
  }
  static let plateLuminance = 0.16
}

/// The foot alone: beside the picture the words stand on its dimmed colour already.
public struct WideHeroStageScrim: View {
  private let foot: Double

  public init(foot: Double = 0.6) { self.foot = foot }

  public var body: some View {
    LinearGradient(stops: [
      .init(color: .clear, location: 0.35),
      .init(color: .black.opacity(foot), location: 1)
    ], startPoint: .top, endPoint: .bottom)
    .allowsHitTesting(false)
  }
}

/// The poster beside the words.
public struct WideHeroPoster: View {
  let url: URL?
  public let size: CGSize

  public init(url: URL?, size: CGSize) {
    self.url = url
    self.size = size
  }

  public var body: some View {
    CachedRemoteImage(url: url, contentMode: .fill)
      .frame(width: size.width, height: size.height)
      .clipShape(RoundedRectangle(cornerRadius: WideHeroStage.posterCornerRadius, style: .continuous))
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

#if DEBUG
#Preview("Wide hero stage") {
  if let stage = WideHeroStage(width: 1200, screen: 500, isPhone: false) {
    WideHeroStagePicture(urls: [PreviewSample.film.wide].compactMap(\.self), stage: stage, height: stage.band.height)
  }
}
#endif
#endif
