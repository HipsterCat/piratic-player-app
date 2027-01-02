//
//  CollectionPageHeader.swift
//  Piratic
//
//  A collection's page opens as a company's or a tag's does, with a picture on top (Sasha,
//  2027-01-02): which lists are collections, where their own picture comes from, and the header.
//

import SwiftUI
import KinoPubBackend
import PiraticMetadata
import PiraticUI

/// A list somebody put together, Кинопаб's or another service's. Not the charts, not a service's
/// whole catalogue: those are rows opened in full.
struct CollectionSource: Hashable {
  enum Kind { case kinopub, franchise, list }

  let kind: Kind
  /// Кинопаб's or TMDB's own number; for the rest the service comes first, «trakt-832943».
  let id: String

  init(kinopub id: Int) {
    kind = .kinopub
    self.id = String(id)
  }

  /// `path`: a worker's list, `v1/lists/collection/10`.
  init?(path: String) {
    let parts = path.split(separator: "?")[0].split(separator: "/").map(String.init)
    guard parts.count == 4, parts[0] == "v1", parts[1] == "lists",
          !HomeCatalog.GuestList.isCatalogue(path) else { return nil }
    switch parts[2] {
    case "kinopub": (kind, id) = (.kinopub, parts[3])
    case "collection": (kind, id) = (.franchise, parts[3])
    case "trakt", "ivi", "tmdb", "franchise": (kind, id) = (.list, "\(parts[2])-\(parts[3])")
    default: return nil
    }
  }

  var kindTitleKey: String {
    kind == .franchise || id.hasPrefix("franchise-") ? "MediaItem_Franchise" : "Collection_Kind"
  }

  /// What its own logo and picture are kept under.
  var artSubject: PageArtSubject {
    switch kind {
    case .kinopub: PageArtSubject(kind: .kinopubCollection, id: id)
    case .franchise: PageArtSubject(kind: .tmdbCollection, id: id)
    case .list: PageArtSubject(kind: .list, id: id)
    }
  }

  @MainActor var chosenPictureURL: URL? { PageArtStore.shared.picture(for: artSubject) }
  @MainActor var chosenLogoURL: URL? { PageArtStore.shared.logo(for: artSubject) }

  /// A title's wide picture, for a collection that has none of its own.
  @MainActor
  static func picture(itemID: Int, imdb: Int? = nil) -> URL? {
    let images = AppContext.shared.metadataService.images
    if let external = ExternalTitle(itemID: itemID) {
      return images.url(.backdrop, tmdb: external.tmdbKey, width: ArtworkPixelWidth.backdrop)
    }
    return images.backdrop(kinopubID: itemID, imdb: imdb, width: ArtworkPixelWidth.backdrop)
  }
}

#if !os(tvOS)
/// The page's measures its header is drawn by, and the header's the bar waits for.
struct PictureHeaderLayout: Equatable {
  var width: CGFloat = 390
  var topInset: CGFloat = 0
  var nameBottom: CGFloat = 0
}

/// Goes first in the page's scroll.
struct CollectionPageHeader: View {
  let source: CollectionSource
  let title: String
  /// Its own; the one chosen for it goes first.
  let pictureURL: URL?
  /// nil while it is not known: the line is held, so the titles do not move.
  let count: Int?
  var watchers: Int?
  var views: Int?
  /// The grid's.
  let inset: CGFloat
  @Binding var layout: PictureHeaderLayout

  var body: some View {
    PagePictureHeader(name: title, pictureURL: source.chosenPictureURL ?? pictureURL, width: layout.width,
                      inset: inset, topInset: layout.topInset, nameBottom: $layout.nameBottom) {
      if let logo = source.chosenLogoURL {
        CompanyLogo(company: ProductionCompany(name: title, logoURL: logo), ink: .white)
      }
    } lines: {
      Text(LocalizedStringKey(source.kindTitleKey))
        .font(.subheadline)
        .foregroundStyle(Color.Piratic.text)
      HStack(spacing: 12) {
        Text(verbatim: count.map(CollectionCounts.titles) ?? " ")
          .contentTransition(.numericText())
        ForEach(CollectionCounts.stats(watchers: watchers, views: views), id: \.systemImage) { stat in
          Label {
            Text(verbatim: stat.value)
          } icon: {
            Image(systemName: stat.systemImage)
          }
          .labelStyle(CollectionStatLabelStyle())
          .help(Text(verbatim: stat.help))
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Text(verbatim: "\(stat.help) \(stat.value)"))
        }
      }
      .font(.subheadline)
      .foregroundStyle(Color.Piratic.subtitle)
      .padding(.top, 6)
      .animation(.default, value: count)
    }
    .padding(.bottom, 16)
    // First in the scroll, so its top is the content's.
    .coordinateSpace(.named(ScrolledTitleBar.contentSpace))
  }
}

/// The admin's way to the header's logo and picture; nothing for anyone else.
struct CollectionPicturesButton: View {
  let source: CollectionSource
  let title: String
  let pictureURL: URL?
  @Binding var target: PageArtTarget?

  var body: some View {
    Button("Pictures", systemImage: "photo.on.rectangle") {
      target = PageArtTarget(subject: source.artSubject, title: title, currentPicture: pictureURL)
    }
    .help(Text("Pictures"))
    .accessibilityIdentifier("piratic.page-art.open")
  }
}

private struct CollectionStatLabelStyle: LabelStyle {
  func makeBody(configuration: LabelStyleConfiguration) -> some View {
    HStack(spacing: 4) {
      configuration.icon.imageScale(.small)
      configuration.title
    }
  }
}

/// The page around such a header: its measures, and the bar that names it once the header's own
/// name has scrolled away.
struct PictureHeaderPage: ViewModifier {
  let title: String
  /// Off while the page says it is empty or failed: the bar has the name then.
  let showsHeader: Bool
  @Binding var layout: PictureHeaderLayout
  @State private var isNameGone = false

  func body(content: Content) -> some View {
    content
      .onScrollReading(for: Bool.self) { [nameBottom = layout.nameBottom] geometry in
        ScrolledTitleBar.isNameGone(geometry, nameBottom: nameBottom)
      } action: { _, gone in
        isNameGone = gone
      }
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { layout.width = $0 } }
      .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { layout.topInset = $0 }
      .coordinateSpace(.named(PagePictureStretch.pageSpace))
      .modifier(ScrolledTitleBar(title: title, showsTitle: isNameGone || !showsHeader))
  }
}
#endif
