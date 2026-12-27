//
//  KinoPubProvider.swift
//
//  Кинопаб as one `PlaybackProvider` among many (plan, step 2).
//

import CoreModels
import Foundation
import PiraticMedia

/// **What `KinoPubProvider` reads from kino.pub.** The app's content service conforms (it
/// adds its caches and shared reads); `APIClient` conforms plainly, so the provider works
/// on its own in a test host or a tool.
public protocol KinoPubCatalog: Sendable {
  /// The item without its video links (`nolinks=1`): links come per video, when played.
  func details(id: Int) async throws -> MediaItem
  /// Text search over titles, every type.
  func search(_ text: String) async throws -> [MediaItem]
  /// The links of one video (`Episode.id` / `Video.id`, a *media* id, never the item's).
  func mediaLinks(mediaID: Int) async throws -> MediaLinks
}

extension APIClient: KinoPubCatalog {
  public func details(id: Int) async throws -> MediaItem {
    try await performRequest(with: ItemDetailsRequest(id: String(id), excludeLinks: true),
                             decodingType: SingleItemData<MediaItem>.self).item
  }

  public func search(_ text: String) async throws -> [MediaItem] {
    try await performRequest(with: SearchItemsRequest(query: text, field: .title, perPage: 20),
                             decodingType: PaginatedData<MediaItem>.self).items
  }

  public func mediaLinks(mediaID: Int) async throws -> MediaLinks {
    try await performRequest(with: MediaLinksRequest(mediaId: mediaID), decodingType: MediaLinks.self)
  }
}

/// **Кинопаб as a playback source.** Finds the title by our kino.pub id when we hold one,
/// else by kino.pub search matched on IMDb / Kinopoisk ids or exact name and year; plays
/// by asking the links of the one video wanted, in `KinoPubDelivery` order.
///
/// Nothing calls it yet: the features move onto `PlaybackProvider` one by one (plan,
/// steps 5 and 8), and until then the app plays kino.pub the way it did.
public struct KinoPubProvider: PlaybackProvider {
  public let id: ProviderID = .kinopub
  public let displayName = "Кинопаб"

  private let catalog: KinoPubCatalog
  private let delivery: @Sendable ([FileInfo]) async -> [URL]

  /// - Parameter delivery: the links of one video in the order to try them. The app passes
  ///   its own, which knows the screen, the connection and the viewer's quality cap; the
  ///   default takes the top rung.
  public init(catalog: KinoPubCatalog,
              delivery: @escaping @Sendable ([FileInfo]) async -> [URL] = { KinoPubDelivery.chain(for: $0) }) {
    self.catalog = catalog
    self.delivery = delivery
  }

  // MARK: - Offers

  public func offers(for title: TitleQuery, target: PlayTarget) async throws -> [Offer] {
    guard let item = try await find(title) else { return [] }
    if target != .title, try await video(of: item, for: target) == nil { return [] }
    return [offer(for: item)]
  }

  func find(_ title: TitleQuery) async throws -> MediaItem? {
    if let raw = title.id(.kinopub), let id = Int(raw) {
      return try await catalog.details(id: id)
    }
    var seen = Set<Int>()
    var byName: MediaItem?
    for name in title.names where !name.isEmpty {
      let found = try await catalog.search(name)
      for item in found where seen.insert(item.id).inserted {
        if Self.sharesID(item, with: title) { return item }
        if byName == nil, Self.sharesNameAndYear(item, with: title, name: name) { byName = item }
      }
    }
    return byName
  }

  func offer(for item: MediaItem) -> Offer {
    Offer(provider: id, key: String(item.id), access: [.inApp],
          qualities: Self.quality(height: item.quality).map { [$0] } ?? [])
  }

  /// IMDb or Kinopoisk: kino.pub keeps both on the item, as numbers.
  static func sharesID(_ item: MediaItem, with title: TitleQuery) -> Bool {
    if let imdb = item.imdb, imdb > 0, let ours = title.id(.imdb),
       Int(ours.drop { !$0.isNumber }) == imdb {
      return true
    }
    if let kp = item.kinopoisk, kp > 0, let ours = title.id(.kinopoisk), Int(ours) == kp {
      return true
    }
    return false
  }

  /// The same name, folded, and the same year (±1: kino.pub dates some films by release,
  /// TMDB by premiere), a series only for a series. Without a year a name alone is too weak to claim a match.
  static func sharesNameAndYear(_ item: MediaItem, with title: TitleQuery, name: String) -> Bool {
    guard item.isEpisodicType == (title.kind == .show), let year = title.year, abs(item.year - year) <= 1 else { return false }
    let wanted = fold(name)
    // kino.pub titles read «Русское / Original».
    return item.title.split(separator: "/").contains { fold(String($0)) == wanted }
  }

  private static func fold(_ name: String) -> String {
    name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      .replacingOccurrences(of: "ё", with: "е")
      .filter { $0.isLetter || $0.isNumber }
  }

  static func quality(height: Int) -> Offer.Quality? {
    switch height {
    case 2000...: .uhd
    case 1000...: .fullHD
    case 700...: .hd
    case 1...: .sd
    default: nil
    }
  }

  // MARK: - Playback

  public enum PlaybackError: Error, Equatable {
    case notThisProvider
    case noLinks
  }

  /// One: the voices and qualities are inside kino.pub's stream.
  public func streams(for title: TitleQuery, target: PlayTarget) async throws -> [PlaybackStream] {
    guard let item = try await find(title), let mediaID = try await video(of: item, for: target) else { return [] }
    return [PlaybackStream(provider: id, key: String(mediaID), target: target, quality: Self.quality(height: item.quality))]
  }

  public func playback(of stream: PlaybackStream) async throws -> PlaybackRequest {
    guard stream.provider == id, let mediaID = Int(stream.key) else { throw PlaybackError.notThisProvider }
    let links = try await catalog.mediaLinks(mediaID: mediaID)
    let chain = await delivery(links.files)
    guard let url = chain.first else { throw PlaybackError.noLinks }
    return PlaybackRequest(stream: stream, url: url, alternates: Array(chain.dropFirst()),
                           subtitles: Self.sidecarSubtitles(links.subtitles))
  }

  /// The same, of an item that may have come from search, which lists no episodes or videos.
  private func video(of item: MediaItem, for target: PlayTarget) async throws -> Int? {
    let isListing = item.seasons == nil && item.videos == nil
    return Self.mediaID(in: isListing ? try await catalog.details(id: item.id) : item, for: target)
  }

  /// The media id of the one video `target` names. Seasons and episodes in kino.pub's own
  /// numbering; `.title` of a series is its first episode on service.
  static func mediaID(in item: MediaItem, for target: PlayTarget) -> Int? {
    switch target {
    case .episode(let season, let number):
      return item.seasons?.first { $0.number == season }?
        .episodes.first { $0.number == number }?.id
    case .version(let number):
      return item.videos?.first { $0.number == number }?.id
    case .title:
      if let seasons = item.seasons, !seasons.isEmpty {
        let episodes = seasons.sorted { $0.number < $1.number }.flatMap(\.episodes)
        return (episodes.first(where: \.isOnService) ?? episodes.first)?.id
      }
      return item.primaryVideo?.id
    }
  }

  /// Subtitles outside the stream; the ones in the HLS manifest (`embed`) are the player's.
  static func sidecarSubtitles(_ subtitles: [Subtitle]) -> [PlaybackRequest.Subtitle] {
    subtitles.compactMap { subtitle in
      guard !subtitle.embed, let url = URL(string: subtitle.url) else { return nil }
      let code = Locale.LanguageCode(subtitle.lang).identifier(.alpha2) ?? subtitle.lang
      return PlaybackRequest.Subtitle(url: url, language: code)
    }
  }
}
