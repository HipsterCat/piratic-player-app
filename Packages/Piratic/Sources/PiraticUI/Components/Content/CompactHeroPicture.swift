//
//  CompactHeroPicture.swift
//  PiraticUI
//
//  The phone hero's picture, shared by the Home banner and the title page so both read
//  the same (Sasha, 2026-11-10: the banner was the one that looked right).
//

import SwiftUI

#if os(iOS) || os(visionOS)
/// A 16:10 still under the bars, and the same picture carried on above it (under the
/// status bar) and below it (under the words) by the system's background extension —
/// that whole layer blurred into glass, with the sharp still over it fading out toward
/// both edges, so it melts into the glass instead of stopping on a line (Sasha,
/// 2026-10-30). Cropped from the **top** (not the middle) so opening a title does not
/// jump; the layer is `height` tall from the top of the screen (Sasha, 2026-11-26).
public struct CompactHeroPicture: View {
  private let urls: [URL]
  private let width: CGFloat
  private let pictureWidth: CGFloat
  private let height: CGFloat
  private let topBleed: CGFloat
  private let onLoaded: (() -> Void)?
  private let onFailed: (() -> Void)?
  private let onMissing: (() -> Void)?
  private let onGaveUp: (() -> Void)?
  private let stillHeight: CGFloat?
  private let fromTop: Bool
  private let blursBelow: Bool
  private let showsSharp: Bool
  private let gallery: Namespace.ID?
  private let sharpToFoot: Bool

  /// `pictureWidth`: wider than `width` when the picture drifts (the banner's pager).
  /// `stillHeight`: the sharp picture's height under the bars, 16:10 of the width when nil.
  /// `fromTop`: the sharp picture starts at the top of the screen, under the bars, with
  /// no blurred extension above it — the title page (Sasha, 2026-11-16).
  /// `blursBelow` false (`fromTop` only): no blurred copy under the words; the sharp
  /// picture fades out over a longer run (`fromTopLongFade`) into whatever is behind the
  /// hero — the title page's own blurred backdrop.
  /// `sharpToFoot`: the sharp picture fades over its last fifth only (`fromTopFootFade`).
  /// `gallery` (`fromTop` only): the image gallery's picture flies out of the sharp one.
  public init(urls: [URL], width: CGFloat, pictureWidth: CGFloat? = nil, height: CGFloat,
              topBleed: CGFloat, stillHeight: CGFloat? = nil, fromTop: Bool = false,
              blursBelow: Bool = true, showsSharp: Bool = true, sharpToFoot: Bool = false,
              gallery: Namespace.ID? = nil,
              onLoaded: (() -> Void)? = nil, onFailed: (() -> Void)? = nil,
              onMissing: (() -> Void)? = nil, onGaveUp: (() -> Void)? = nil) {
    self.blursBelow = blursBelow
    self.showsSharp = showsSharp
    self.gallery = gallery
    self.sharpToFoot = sharpToFoot
    self.urls = urls
    self.width = width
    self.pictureWidth = pictureWidth ?? width
    self.height = height
    self.topBleed = topBleed
    self.stillHeight = stillHeight
    self.fromTop = fromTop
    self.onLoaded = onLoaded
    self.onFailed = onFailed
    self.onMissing = onMissing
    self.onGaveUp = onGaveUp
  }

  /// The phone's still: 16:10 of the width.
  public static func stillHeight(width: CGFloat) -> CGFloat { (width * 10 / 16).rounded() }

  public var body: some View {
    if fromTop {
      fromTopBody
    } else {
      bannerBody
    }
  }

  /// One picture from the top edge down to the end of the still, fading out over its
  /// lower part into the same picture carried on below as blurred glass.
  private var fromTopBody: some View {
    let picture = Self.fromTopPictureHeight(width: width, topBleed: topBleed, stillHeight: stillHeight)
    let below = max(height - picture, 0)
    return ZStack(alignment: .top) {
      if blursBelow {
        // From memory on the first frame when it is there (a prefetched title page, the
        // banner's own still): a fetched one still fades in.
        FallbackRemoteImage(urls: urls, contentMode: .fill,
                            size: CGSize(width: pictureWidth, height: picture),
                            resizeMode: .fillTop, paintsFromMemory: true, fadesInFetched: true)
          .frame(width: pictureWidth, height: picture, alignment: .top)
          .clipped()
          .backgroundExtensionEffect()
          .safeAreaPadding(.bottom, below)
          .blur(radius: width * 0.06, opaque: true)
      }
      FallbackRemoteImage(urls: urls, contentMode: .fill,
                          size: CGSize(width: pictureWidth, height: picture),
                          resizeMode: .fillTop, paintsFromMemory: true, fadesInFetched: true,
                          onLoaded: onLoaded, onFailed: onFailed, onMissing: onMissing, onGaveUp: onGaveUp)
        .frame(width: pictureWidth, height: picture, alignment: .top)
        .clipped()
        .mask { sharpToFoot ? Self.fromTopFootFade : blursBelow ? Self.fromTopFade : Self.fromTopLongFade }
        // `showsSharp` false (`fromTop` only): what plays over the sharp still (the title
        // page's trailer) replaces it; the still stays loaded, only undrawn.
        .opacity(showsSharp ? 1 : 0)
        .galleryBackdropAway(in: gallery)
        .galleryBackdropSource(in: gallery)
    }
    .frame(width: pictureWidth, height: height, alignment: .top)
  }

  /// How the sharp `fromTop` picture fades into its blurred copy below. Public for what
  /// plays over the sharp part — the title page's trailer fades out the same way.
  public static var fromTopFade: LinearGradient {
    LinearGradient(stops: [
      .init(color: .black, location: 0),
      .init(color: .black, location: 0.6),
      .init(color: .clear, location: 1)
    ], startPoint: .top, endPoint: .bottom)
  }

  /// `sharpToFoot`: a picture shown nearly whole stays sharp to its last fifth and only
  /// then melts into its blurred mirror (the title page's wider picture, an experiment).
  public static var fromTopFootFade: LinearGradient {
    LinearGradient(stops: [
      .init(color: .black, location: 0),
      .init(color: .black, location: 0.8),
      .init(color: .clear, location: 1)
    ], startPoint: .top, endPoint: .bottom)
  }

  /// The `blursBelow: false` fade: from a third of the way down, eased, so no edge of
  /// the picture (or of a trailer playing over it) shows behind the words below.
  public static var fromTopLongFade: LinearGradient {
    LinearGradient(stops: [
      .init(color: .black, location: 0),
      .init(color: .black, location: 0.35),
      .init(color: .black.opacity(0.75), location: 0.55),
      .init(color: .black.opacity(0.35), location: 0.75),
      .init(color: .black.opacity(0.1), location: 0.9),
      .init(color: .clear, location: 1)
    ], startPoint: .top, endPoint: .bottom)
  }

  /// The sharp `fromTop` picture's height: the bars it runs under plus the still.
  public static func fromTopPictureHeight(width: CGFloat, topBleed: CGFloat, stillHeight: CGFloat?) -> CGFloat {
    topBleed + (stillHeight ?? Self.stillHeight(width: width))
  }

  private var bannerBody: some View {
    let still = stillHeight ?? Self.stillHeight(width: width)
    let below = max(height - topBleed - still, 0)
    return ZStack(alignment: .top) {
      FallbackRemoteImage(urls: urls, contentMode: .fill,
                          size: CGSize(width: pictureWidth, height: still),
                          resizeMode: .fillTop)
        .frame(width: pictureWidth, height: still, alignment: .top)
        .clipped()
        .backgroundExtensionEffect()
        .safeAreaPadding(.top, topBleed)
        .safeAreaPadding(.bottom, below)
        .blur(radius: width * 0.06, opaque: true)
      FallbackRemoteImage(urls: urls, contentMode: .fill,
                          size: CGSize(width: pictureWidth, height: still),
                          resizeMode: .fillTop,
                          onLoaded: onLoaded, onFailed: onFailed, onMissing: onMissing, onGaveUp: onGaveUp)
        .frame(width: pictureWidth, height: still, alignment: .top)
        .clipped()
        .mask {
          LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: 0.22),
            .init(color: .black, location: 0.55),
            .init(color: .clear, location: 1)
          ], startPoint: .top, endPoint: .bottom)
        }
        .padding(.top, topBleed)
    }
    .frame(width: pictureWidth, height: height, alignment: .top)
  }
}

/// Home and title artwork share a width-based canvas. The visible band's height can
/// change with the toolbar or synopsis without changing the scale or top crop.
public struct WideHeroPicture: View {
  let urls: [URL]
  let width: CGFloat
  let height: CGFloat
  let coveredLeading: CGFloat
  let showsWhole: Bool
  let gallery: Namespace.ID?
  let onLoaded: (() -> Void)?
  let onFailed: (() -> Void)?
  let onMissing: (() -> Void)?
  let onGaveUp: (() -> Void)?

  /// `showsWhole`: the 16:9 picture edge to edge — the Home banner of an iPad in portrait,
  /// as the title page draws it there (`padPortraitHero`). On the wider canvas it was cut
  /// at the sides and shrank by a fifth as the page opened (Sasha, 2026-12-24).
  public init(urls: [URL], width: CGFloat, height: CGFloat, coveredLeading: CGFloat,
              showsWhole: Bool = false, gallery: Namespace.ID? = nil,
              onLoaded: (() -> Void)? = nil, onFailed: (() -> Void)? = nil,
              onMissing: (() -> Void)? = nil, onGaveUp: (() -> Void)? = nil) {
    self.urls = urls
    self.width = width
    self.height = height
    self.coveredLeading = coveredLeading
    self.showsWhole = showsWhole
    self.gallery = gallery
    self.onLoaded = onLoaded
    self.onFailed = onFailed
    self.onMissing = onMissing
    self.onGaveUp = onGaveUp
  }

  public static func decodeSize(width: CGFloat, showsWhole: Bool = false) -> CGSize {
    // The title page's portrait size to the point, so it opens on the banner's own decode.
    if showsWhole { return CGSize(width: width, height: (width * 9 / 16).rounded()) }
    return CGSize(width: (width * 1.24).rounded(), height: (width * 11 / 16).rounded())
  }

  public var body: some View {
    let canvas = Self.decodeSize(width: width, showsWhole: showsWhole)
    let offset = min(coveredLeading >= 40 ? (coveredLeading / 2).rounded() : 0, (canvas.width - width) / 2)
    Color.black
      .overlay(alignment: .top) {
        if canvas.width > 1, canvas.height > 1 {
          FallbackRemoteImage(urls: urls, size: canvas, resizeMode: .fillTop,
                              paintsFromMemory: true,
                              onLoaded: onLoaded, onFailed: onFailed, onMissing: onMissing, onGaveUp: onGaveUp)
            .id(urls)
            .frame(width: canvas.width, height: canvas.height, alignment: .top)
            .clipped()
            .overlay {
              if height > canvas.height {
                LinearGradient(stops: [.init(color: .clear, location: 0.8),
                                       .init(color: .black, location: 1)],
                               startPoint: .top, endPoint: .bottom)
              }
            }
            .galleryBackdropAway(in: gallery)
            .offset(x: offset)
        }
      }
      .frame(width: width, height: height)
      .clipped()
      .transaction { $0.animation = nil }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .galleryBackdropSource(in: gallery,
                             box: CGRect(x: (width - canvas.width) / 2 + offset, y: 0,
                                         width: canvas.width, height: canvas.height))
  }
}

#if DEBUG
#Preview("Wide hero framing") {
  let urls = [PreviewSample.film.wide]
  VStack(spacing: 8) {
    WideHeroPicture(urls: urls, width: 600, height: 250, coveredLeading: 0)
    WideHeroPicture(urls: urls, width: 600, height: 400, coveredLeading: 0)
  }
}
#endif

#endif

/// The phone hero's logo box, against the width — the Home banner's and the title
/// page's. 70% × 26% let every wordmark run to the edges and stand tall (Sasha,
/// 2026-11-16: «стремятся только в ширину»).
public enum CompactHeroLogo {
  public static let widthShare: CGFloat = 0.6
  public static let heightShare: CGFloat = 0.2
}

/// The phone's still under the bars, against the width: taller than 16:10, so heads
/// are not cut (Sasha, 2026-11-16) — the title page's and the Home banner's alike.
public enum CompactHeroStill {
  public static let tallness: CGFloat = 0.95

  /// The sharp picture's height under the bars. `wider`: the picture is a square from the
  /// top of the screen, bars included — 56% of a 16:9 picture's width instead of 46%
  /// (Sasha, 2026-12-30, of four windows tried: «квадрат вроде норм»). The banner and the
  /// title page take the same one: a different window changed the picture's scale by a
  /// fifth as the banner opened.
  public static func height(width: CGFloat, topBleed: CGFloat, wider: Bool) -> CGFloat {
    wider ? max(width.rounded() - topBleed, 0) : (width * tallness).rounded()
  }
}

public extension EnvironmentValues {
  /// The app's «wider picture» switch, for the Home banner (`CompactHeroStill.height`).
  @Entry var showsWiderPhoneHero: Bool = false
}

/// The phone hero's shade: its words are centred, so it is the foot alone, the way the
/// Apple TV app's phone hero has it. `start` is where it begins, as a share of the hero;
/// `foot` its opacity at the very end — 1 where the page under the hero is black.
public struct CompactHeroScrim: View {
  private let start: CGFloat
  private let foot: Double

  public init(start: CGFloat = 0.38, foot: Double = 0.85) {
    self.start = start
    self.foot = foot
  }

  public var body: some View {
    LinearGradient(stops: [
      .init(color: .black.opacity(0), location: start),
      .init(color: .black.opacity(0.45), location: start + (1 - start) * 0.42),
      .init(color: .black.opacity(foot), location: 1)
    ], startPoint: .top, endPoint: .bottom)
    .allowsHitTesting(false)
  }
}
