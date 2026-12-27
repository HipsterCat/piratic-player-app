//
//  TitleHandTexts.swift
//  Piratic
//
//  The name, tagline and description an admin wrote by hand (`/v1/title` `edits`), laid over
//  what the title page got from its sources. The sources' own words are kept beside them, so a
//  text taken away brings them back without asking anyone.
//

import KinoPubBackend
import PiraticMetadata

struct TitleHandTexts: Equatable {
  /// In the app's language; a field that is nil is not written by hand.
  private(set) var edits = CatalogTitle.Texts()
  /// What stood in the edited fields.
  private var own = CatalogTitle.Texts()

  init(edits: CatalogTitle.Texts = CatalogTitle.Texts()) {
    self.edits = edits
  }

  mutating func over(_ item: MediaItem) -> MediaItem {
    var item = item
    if let overview = edits.overview, item.plot != overview {
      own.overview = item.plot
      item.plot = overview
    }
    if let title = edits.title, item.localizedTitle != title {
      own.title = item.title
      item = item.handNamed(title)
    }
    return item
  }

  mutating func over(_ metadata: TitleMetadata) -> TitleMetadata {
    var metadata = metadata
    if let tagline = edits.tagline, metadata.tagline != tagline {
      own.tagline = metadata.tagline
      metadata.tagline = tagline
    }
    if metadata.handWrittenOverview != edits.overview { metadata.handWrittenOverview = edits.overview }
    return metadata
  }

  /// The item as its sources wrote it.
  func source(of item: MediaItem) -> MediaItem {
    var item = item
    if let overview = own.overview, item.plot == edits.overview { item.plot = overview }
    if let title = own.title, item.localizedTitle == edits.title { item = item.titled(title) }
    return item
  }

  func source(of metadata: TitleMetadata) -> TitleMetadata {
    var metadata = metadata
    if edits.tagline != nil, metadata.tagline == edits.tagline { metadata.tagline = own.tagline }
    metadata.handWrittenOverview = nil
    return metadata
  }
}
