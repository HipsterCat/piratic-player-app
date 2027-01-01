//
//  MediaCard+PointerArtwork.swift
//  PiraticUI
//
//  The picture a landscape card brings up under the pointer: episode → worker
//  still (also used by the long-press sneak peek). A film with one video keeps
//  its cover; a film with several may swap to the offered version's still. A
//  trailer's card shows the trailer's own picture (Sasha, 2027-01-01).
//  KinoPub's own frame is the fallback.
//

import Foundation
import PiraticMetadata

public extension MediaCard {
  /// Still the pointer should show for a landscape title card.
  /// `nil` when there is nothing better than the tile's own wide cover.
  ///
  /// A film with one video keeps that cover: swapping in the title backdrop on
  /// hover / focus hid the picture the shelf already showed. A film with several
  /// videos (`offeredName`) may show the offered version's still.
  func pointerArtwork(images: TitleImageRoute,
                      points: CGFloat,
                      scale: CGFloat) -> (primary: URL, fallback: URL?)? {
    if let still = trailer?.stills.first { return (still, trailer?.stills.dropFirst().first) }
    // Settings › Spoilers: an unwatched next episode must not swap to its frame
    // under the pointer or in focus (Up Next, Continue Watching, sneak peek).
    if EpisodeSpoilers.hidesPointerStill(of: self) { return nil }
    let kinopub = hoverStillURL.flatMap { $0.isEmpty ? nil : URL(string: $0) }
    if let hover = hoverStillURL, EpisodeSpoilers.isMarked(hover) {
      return kinopub.map { ($0, nil) }
    }
    if images.isConfigured, itemID > 0 {
      if isSeries, let season, let episode = video,
         let still = images.episodeStill(
           kinopubID: itemID,
           imdb: imdbID,
           season: season,
           episode: episode,
           pixelWidth: TitleImageRoute.episodeStillPixelWidth(
             points: Double(points),
             scale: Double(scale)
           ),
           kinopubThumb: hoverStillURL
         ) {
        return (still, kinopub)
      }
    }
    // Plain films keep the tile. Multi-version films fall through to kino.pub's
    // still of the offered video when there is one.
    if !isSeries, offeredName == nil { return nil }
    if let kinopub { return (kinopub, nil) }
    return nil
  }
}
