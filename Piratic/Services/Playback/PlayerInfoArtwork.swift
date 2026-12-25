//
//  PlayerInfoArtwork.swift
//  Piratic
//
//  The Info tab's poster: the same worker / user-picked / TMDB → kino.pub ladder
//  cards and Details already use (`CoverArtwork.workerPosterURL`), decoded through
//  `Artwork` so a cached cover appears at once and WebP is re-encoded as JPEG
//  (AVKit only paints PNG or JPEG).
//

import Foundation
import PiraticMedia
import PiraticUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum PlayerInfoArtwork {

  /// Pictures the Info tab should try, best first — worker poster (user pick / TMDB /
  /// Kinopoisk inside the worker), then the context's own files as fallbacks.
  ///
  /// `still`: the playing episode's frame as its tile in the Episodes tab draws it, ahead of
  /// the one the context merged.
  static func candidates(from context: MediaContext, still: [URL] = []) -> [URL] {
    var seen = Set<URL>()
    var urls: [URL] = []
    func append(_ url: URL?) {
      guard let url, seen.insert(url).inserted else { return }
      urls.append(url)
    }
    switch context.item.kind {
    case .movie, .show:
      append(posterURL(for: context.item) ?? posterURL(for: context.parent))
    case .episode:
      still.forEach { append($0) }
      append(context.item.artwork.still)
      append(posterURL(for: context.season))
      append(posterURL(for: context.parent))
    case .extra:
      append(context.item.artwork.still)
      append(posterURL(for: context.parent) ?? posterURL(for: context.item))
    case .season:
      append(posterURL(for: context.item) ?? posterURL(for: context.parent))
    }
    for url in context.artworkCandidates { append(url) }
    return urls
  }

  /// Original JPEG/PNG bytes already in the artwork cache. Cheap enough for the main
  /// actor: nothing is decoded or encoded. Nil for worker WebP, which `imageData(for:)`
  /// re-encodes off it.
  static func readyData(for url: URL) -> Data? {
    guard let data = Artwork.cachedOriginalData(for: url), isJPEGOrPNG(data) else { return nil }
    return data
  }

  /// Walks `url` through the artwork pipeline. A 404 is a miss (`nil`); anything
  /// else is also `nil` so the caller can try the next candidate.
  @concurrent static func imageData(for url: URL) async -> Data? {
    if let ready = readyData(for: url) { return ready }
    if let decoded = jpegData(Artwork.anyCachedImage(for: url)) { return decoded }
    do {
      return jpegData(try await Artwork.image(for: url, size: .zero, mode: .fit))
    } catch {
      return nil
    }
  }

  /// The title's vertical cover as every card asks for it. Nil with no title id
  /// and no poster on the entity.
  static func posterURL(for entity: MediaEntity?) -> URL? {
    guard let entity else { return nil }
    let kinopub = intID(entity, .kinopub)
    let imdb = imdbNumber(entity.id(.imdb))
    let kinopoisk = intID(entity, .kinopoisk)
    if let kinopub, let worker = CoverArtwork.workerPosterURL(
      kinopubID: kinopub, imdb: imdb, kinopoisk: kinopoisk
    ) {
      return URL(string: worker)
    }
    if let poster = entity.artwork.poster {
      let resolved = CoverArtwork.resolve(url: poster.absoluteString, kinopoiskID: kinopoisk)
      return URL(string: resolved) ?? poster
    }
    return nil
  }

  // MARK: - IDs

  static func intID(_ entity: MediaEntity, _ namespace: ExternalID.Namespace) -> Int? {
    entity.id(namespace).flatMap(Int.init)
  }

  /// `tt0903747` or `903747` → `903747`.
  static func imdbNumber(_ value: String?) -> Int? {
    guard let value, !value.isEmpty else { return nil }
    let digits = value.lowercased().hasPrefix("tt") ? String(value.dropFirst(2)) : value
    return Int(digits)
  }

  // MARK: - Bytes

  private static func isJPEGOrPNG(_ data: Data) -> Bool {
    data.starts(with: [0xFF, 0xD8]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47])
  }

#if os(macOS)
  private static func jpegData(_ image: NSImage?) -> Data? {
    guard let image, let tiff = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
    return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
  }
#else
  private static func jpegData(_ image: UIImage?) -> Data? {
    image?.jpegData(compressionQuality: 0.9)
  }
#endif
}
