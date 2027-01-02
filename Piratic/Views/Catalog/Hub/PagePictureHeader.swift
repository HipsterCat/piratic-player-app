//
//  PagePictureHeader.swift
//  Piratic
//
//  The top of a page that opens with a wide picture: a tag's, a collection's, a company's with
//  a picture of its own. Up under the bar, fading into the page, the name over its end.
//

#if !os(tvOS)
import SwiftUI
import PiraticUI
#if os(iOS)
import UIKit
#endif

enum PagePictureHeaderStyle {
  case standard
  case compactBanner

  func height(width: CGFloat) -> CGFloat {
    switch self {
    case .standard: width * (width > 700 ? 0.32 : 9 / 16)
    case .compactBanner: min(width * (width > 700 ? 0.24 : 0.4), 300)
    }
  }

  /// `isEarly`: dark words on a light page; a wide picture, often dark, is nearly gone where they begin.
  func fade(isEarly: Bool) -> [Gradient.Stop]? {
    switch self {
    case .standard where isEarly:
      [.init(color: .black, location: 0), .init(color: .black, location: 0.3),
       .init(color: .clear, location: 0.8)]
    case .standard:
      [.init(color: .black, location: 0), .init(color: .black, location: 0.45),
       .init(color: .clear, location: 1)]
    case .compactBanner: nil
    }
  }
}

struct PagePictureHeader<Logo: View, Lines: View>: View {
  let name: String
  /// nil: on its way, or there is none; its place is held either way.
  let pictureURL: URL?
  let width: CGFloat
  let inset: CGFloat
  /// What lies over the page: the bar and the clock. The scroll view's, read outside it.
  let topInset: CGFloat
  /// Where the name ends in the page's content (`ScrolledTitleBar`).
  @Binding var nameBottom: CGFloat
  var style: PagePictureHeaderStyle = .standard
  /// Over the picture's middle, in white.
  @ViewBuilder let logo: Logo
  /// Under the name.
  @ViewBuilder let lines: Lines
  @Environment(\.colorScheme) private var colorScheme
  /// White on a light page's own ground the logo would not be seen: it comes with the picture.
  @State private var isPictureShown = false

  private var isWide: Bool { width > 700 }
  private var pictureHeight: CGFloat { style.height(width: width) }
  private var nameTop: CGFloat { pictureHeight * 0.62 }

  var body: some View {
    switch style {
    case .standard:
      namedPicture
    case .compactBanner:
      Color.clear
        .frame(width: width, height: pictureHeight)
        .background(alignment: .bottom) { picture }
        .accessibilityHidden(true)
    }
  }

  private var namedPicture: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: name)
        .font(.largeTitle.weight(.bold))
        .foregroundStyle(Color.Piratic.text)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
          proxy.frame(in: .named(ScrolledTitleBar.contentSpace)).maxY
        } action: { nameBottom = $0 }
        .accessibilityAddTraits(.isHeader)
      lines
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .cardGridMargins(inset)
    .padding(.top, nameTop)
    .background(alignment: .top) {
      picture.modifier(PagePictureStretch(topInset: topInset)).offset(y: -topInset)
    }
    .overlay(alignment: .top) {
      logo
        .foregroundStyle(.white)
        .opacity(isPictureShown ? 1 : 0)
        .frame(maxWidth: width * (isWide ? 0.3 : 0.6), maxHeight: nameTop * 0.6)
        .frame(width: width, height: nameTop)
        .allowsHitTesting(false)
    }
  }

  private var picture: some View {
    ZStack {
      // The picture's place while it is on its way.
      Rectangle().fill(.fill.quaternary)
      if let pictureURL {
        ArtworkImage(url: pictureURL, transaction: Transaction(animation: .easeInOut(duration: 0.3))) { phase in
          if let image = phase.image {
            image.resizable().scaledToFill()
              .onAppear { withAnimation(.easeInOut(duration: 0.3)) { isPictureShown = true } }
          } else {
            Color.clear
          }
        }
      }
    }
    .frame(width: width, height: pictureHeight + topInset)
    .clipped()
    .mask {
      if let fade = style.fade(isEarly: isWide && colorScheme == .light) {
        LinearGradient(stops: fade, startPoint: .top, endPoint: .bottom)
      } else {
        Rectangle()
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// Pulled down, the picture grows from its bottom edge instead of leaving the page's ground
/// above it, as a title page's does (`HeroOverscrollStretch`; that one's page ignores the safe
/// area, this one is measured in the page's own space).
struct PagePictureStretch: ViewModifier {
  /// The page's, on the same view that reads `topInset`.
  nonisolated static let pageSpace = "picture-header-page"

  let topInset: CGFloat

  func body(content: Content) -> some View {
    content.visualEffect { [topInset] effect, proxy in
      let pull = max(0, proxy.frame(in: .named(Self.pageSpace)).minY + topInset)
      let height = max(proxy.size.height, 1)
      return effect.scaleEffect((height + pull) / height, anchor: .bottom)
    }
  }
}

extension PagePictureHeader where Logo == EmptyView {
  init(name: String, pictureURL: URL?, width: CGFloat, inset: CGFloat, topInset: CGFloat,
       nameBottom: Binding<CGFloat>, @ViewBuilder lines: () -> Lines) {
    self.init(name: name, pictureURL: pictureURL, width: width, inset: inset, topInset: topInset,
              nameBottom: nameBottom, logo: { EmptyView() }, lines: lines)
  }
}

struct StreamingServiceHeader: View {
  let pictureURL: URL
  @Environment(\.pageWidth) private var pageWidth
  @Environment(\.pageArtworkTopInset) private var topInset

  var body: some View {
    PagePictureHeader(name: "", pictureURL: pictureURL, width: pageWidth ?? 390, inset: 0,
                      topInset: topInset, nameBottom: .constant(0), style: .compactBanner,
                      logo: { EmptyView() }, lines: { EmptyView() })
  }
}

struct StreamingServicePageChrome: ViewModifier {
  let service: StreamingService
  let showsBanner: Bool
  @State private var width: CGFloat = 390
  @State private var pastBanner = false
#if os(macOS)
  @State private var toolbarGlassStaysSystem = false
#endif

  private var overPicture: Bool { showsBanner && !pastBanner }
#if os(iOS)
  private var hidesTitleOverPicture: Bool {
    overPicture && UIDevice.current.userInterfaceIdiom == .phone
  }
#endif

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
      .onScrollReading(for: Bool.self) { [height = PagePictureHeaderStyle.compactBanner.height(width: width)] geometry in
        geometry.contentOffset.y + geometry.contentInsets.top >= height
      } action: { _, past in
        pastBanner = past
      }
#if os(macOS)
      .navigationTitle(overPicture ? "" : service.name)
      .preference(key: MacWindowMenuTitleKey.self, value: service.name)
      .macSolidToolbar(isBare: overPicture)
      .preference(key: MacToolbarOverDarkPageKey.self, value: overPicture && !toolbarGlassStaysSystem)
      .background {
        MacDarkToolbarGlass(isOn: overPicture) { toolbarGlassStaysSystem = true }
          .accessibilityHidden(true)
      }
#else
      .navigationTitle(service.name)
      .toolbarTitleDisplayMode(.inline)
      .toolbarBackgroundVisibility(overPicture ? .hidden : .automatic, for: .navigationBar)
#if os(iOS)
      .toolbar(removing: hidesTitleOverPicture ? .title : nil)
      .preference(key: StatusBarOverDarkKey.self, value: overPicture)
#endif
#endif
#if !os(visionOS)
      .scrollEdgeEffectStyle(.soft, for: .top)
      .scrollEdgeEffectHidden(overPicture, for: .top)
#endif
      .toolbar {
#if os(macOS)
        if overPicture {
          ToolbarItem(placement: .principal) { toolbarTitle }
        }
#elseif os(iOS)
        if !hidesTitleOverPicture {
          ToolbarItem(placement: .principal) { toolbarTitle }
        }
#else
        ToolbarItem(placement: .principal) { toolbarTitle }
#endif
        ToolbarItem(placement: .primaryAction) {
          FollowTopicButton(topic: TopicFollow(streaming: service), inToolbar: true)
        }
      }
  }

  private var toolbarTitle: some View {
    Text(verbatim: service.name)
      .font(.headline)
      .foregroundStyle(overPicture ? Color.white : Color.primary)
      .lineLimit(1)
  }
}

#Preview("Streaming Service Header") {
  if let service = StreamingService.all.first(where: { $0.id == "disneyplus" }),
     let pictureURL = service.headerPictureURL {
    NavigationStack {
      ScrollView {
        StreamingServiceHeader(pictureURL: pictureURL)
      }
      .modifier(StreamingServicePageChrome(service: service, showsBanner: true))
    }
  }
}
#endif
