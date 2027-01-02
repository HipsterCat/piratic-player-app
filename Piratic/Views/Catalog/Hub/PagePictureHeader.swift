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
  /// Over the picture's middle, in white.
  @ViewBuilder let logo: Logo
  /// Under the name.
  @ViewBuilder let lines: Lines

  private var isWide: Bool { width > 700 }
  private var pictureHeight: CGFloat { width * (isWide ? 0.32 : 9 / 16) }
  private var nameTop: CGFloat { pictureHeight * 0.62 }

  var body: some View {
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
    .background(alignment: .top) { picture }
    .overlay(alignment: .top) {
      logo
        .foregroundStyle(.white)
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
          } else {
            Color.clear
          }
        }
      }
    }
    .frame(width: width, height: pictureHeight + topInset)
    .clipped()
    .mask {
      LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.45),
                             .init(color: .clear, location: 1)],
                     startPoint: .top, endPoint: .bottom)
    }
    .offset(y: -topInset)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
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
  let service: StreamingService
  @Binding var layout: PictureHeaderLayout
  @Environment(\.pageMargins) private var pageMargins
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    PagePictureHeader(name: service.name, pictureURL: service.headerPictureURL,
                      width: layout.width, inset: pageMargins?.leading
                        ?? ShelfMetrics.posters(width: layout.width, typeSize: typeSize).inset,
                      topInset: layout.topInset, nameBottom: $layout.nameBottom) {
      if let mark = WatchServiceMark.artworkName(id: service.id, name: service.name) {
        Image.piraticUI(mark).resizable().scaledToFit().accessibilityHidden(true)
      }
    } lines: {
      ViewThatFits(in: .horizontal) {
        HStack {
          kind
          Spacer()
          followButton
        }
        VStack(alignment: .leading, spacing: 8) {
          kind
          followButton
        }
      }
    }
    .coordinateSpace(.named(ScrolledTitleBar.contentSpace))
  }

  private var kind: some View {
    Text("Service_Streaming")
      .font(.subheadline)
      .foregroundStyle(Color.Piratic.subtitle)
  }

  private var followButton: some View {
    FollowTopicButton(topic: TopicFollow(streaming: service))
  }
}

#Preview("Streaming Service Header") {
  if let service = StreamingService.all.first(where: { $0.id == "disneyplus" }) {
    StreamingServiceHeader(service: service, layout: .constant(PictureHeaderLayout()))
  }
}
#endif
