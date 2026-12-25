//
//  EpisodeSpoilers.swift
//  PiraticUI
//
//  Settings › Details › Spoilers, applied: an episode the viewer has not started keeps
//  its name, synopsis and still to itself (scout finding #16 — the switches existed and
//  were read nowhere). Started or watched episodes show everything.
//
//  Up Next (the player's next-episode tile, skip banner, and tvOS AVContentProposal)
//  reuses these same switches: hide the episode name (keep «S2 E4») and do not show
//  the episode still — including under the pointer or in focus.
//

import Foundation
import KinoPubBackend
import PiraticMedia

public enum EpisodeSpoilers {
  public static let hideDescriptionsKey = "settings.details.spoilers.hideDescriptions"
  public static let hideTitlesKey = "settings.details.spoilers.hideTitles"
  public static let blurPreviewsKey = "settings.details.spoilers.blurPreviews"

  public static var hidesDescriptions: Bool { UserDefaults.standard.bool(forKey: hideDescriptionsKey) }
  public static var hidesTitles: Bool { UserDefaults.standard.bool(forKey: hideTitlesKey) }
  public static var blursPreviews: Bool { UserDefaults.standard.bool(forKey: blurPreviewsKey) }

  /// Not watched and not started: what is in it is still ahead of the viewer.
  public static func isAhead(_ episode: Episode) -> Bool {
    !episode.isWatched && episode.watchProgress.resumeFraction == nil
  }

  /// The same rule when only the card's bar and watched flag are at hand.
  public static func isAhead(progress: Double?, isWatched: Bool) -> Bool {
    !isWatched && progress == nil
  }

  public static func hidesTitle(of episode: Episode) -> Bool { hidesTitles && isAhead(episode) }
  public static func hidesDescription(of episode: Episode) -> Bool { hidesDescriptions && isAhead(episode) }
  public static func blursStill(of episode: Episode) -> Bool { blursPreviews && isAhead(episode) }

  public static func hidesTitle(progress: Double?, isWatched: Bool) -> Bool {
    hidesTitles && isAhead(progress: progress, isWatched: isWatched)
  }

  public static func blursStill(progress: Double?, isWatched: Bool) -> Bool {
    blursPreviews && isAhead(progress: progress, isWatched: isWatched)
  }

  /// The name a caption may show. Nil when titles are hidden — `EpisodeText` then
  /// reads «S2 E4» / «2 сезон, 4 серия».
  public static func shownTitle(_ name: String?, of episode: Episode) -> String? {
    hidesTitle(of: episode) ? nil : EpisodeTitle.meaningful(name, number: episode.number)
  }

  /// Hover / focus must not swap a series cover for the episode's frame.
  public static func hidesPointerStill(of card: MediaCard) -> Bool {
    guard card.isSeries else { return false }
    return blursStill(progress: card.progress, isWatched: card.isWatched)
  }

  /// Unique still plus the kino.pub 404 rung, both marked when Settings › Spoilers
  /// blurs previews of an episode not started yet. The title-page season rail and the
  /// player's Episodes tab share this so one switch cannot leave a raw still on one
  /// surface.
  public static func markedStills(of episode: Episode,
                                  unique: URL?,
                                  kinopub: URL?) -> (primary: URL?, fallback: URL?) {
    let mark: (URL) -> URL = { blursStill(of: episode) ? blurred($0) : $0 }
    let primary = unique.map(mark) ?? kinopub.map(mark)
    let fallback = kinopub.map(mark).flatMap { $0 == primary ? nil : $0 }
    return (primary, fallback)
  }

  /// The still's URL marked for a blurred decode (`Artwork` reads the mark, drops it
  /// and blurs). A mark rather than a flag on every view: the SwiftUI cards, the TVUIKit
  /// cells and the Info sheet all load through the pipeline by URL.
  public static func blurred(_ url: String) -> String {
    guard !url.isEmpty, !url.hasSuffix(markSuffix) else { return url }
    return url + markSuffix
  }

  public static func blurred(_ url: URL) -> URL {
    URL(string: blurred(url.absoluteString)) ?? url
  }

  public static func isMarked(_ url: String) -> Bool {
    guard let parsed = URL(string: url) else { return false }
    return unmarked(parsed).blurred
  }

  static let fragment = "piratic-spoiler"
  private static let markSuffix = "#" + fragment

  /// The URL without the mark, and whether it had one.
  static func unmarked(_ url: URL) -> (url: URL, blurred: Bool) {
    guard url.fragment == fragment, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return (url, false)
    }
    components.fragment = nil
    return (components.url ?? url, true)
  }

  // MARK: - Up Next

  /// What Up Next may say and show for the next episode.
  public struct UpNextCopy: Equatable, Sendable {
    /// Tile caption: «S2 E4: Name» or, with titles hidden, «S2 E4».
    public let caption: String
    /// The picture the tile / skip banner / proposal may load. Nil when the episode
    /// still is hidden and there is no series artwork to stand in.
    public let imageURL: URL?
    /// The system proposal's title line (reference, then the series).
    public let proposalTitle: String
    public let hidesTitle: Bool
    public let hidesStill: Bool
  }

  /// Up Next for a live episode, reading Settings › Spoilers.
  public static func upNext(
    episode: Episode,
    name: String?,
    episodeStill: String?,
    seriesArtwork: String? = nil,
    seasonCount: Int?,
    seriesTitle: String? = nil,
    language: MediaLanguage = .current
  ) -> UpNextCopy {
    upNext(
      season: episode.seasonNumber,
      number: episode.number,
      name: name,
      episodeStill: episodeStill,
      seriesArtwork: seriesArtwork,
      seasonCount: seasonCount,
      seriesTitle: seriesTitle ?? episode.seriesTitle,
      hideTitle: hidesTitle(of: episode),
      hideStill: blursStill(of: episode),
      fallbackTitle: episode.fixedTitle,
      language: language
    )
  }

  /// Pure: the same copy given the switches, so tests do not touch `UserDefaults`.
  public static func upNext(
    season: Int?,
    number: Int,
    name: String?,
    episodeStill: String?,
    seriesArtwork: String? = nil,
    seasonCount: Int? = nil,
    seriesTitle: String? = nil,
    hideTitle: Bool,
    hideStill: Bool,
    fallbackTitle: String = "",
    language: MediaLanguage = .current
  ) -> UpNextCopy {
    let shownName = hideTitle ? nil : EpisodeTitle.meaningful(name, number: number)
    let caption = EpisodeText(season: season, number: number, name: shownName,
                              seasonCount: seasonCount)
      .text(for: .upNextTile, language: language)
    let imageURL = stillURL(episodeStill: episodeStill, seriesArtwork: seriesArtwork,
                            hideStill: hideStill)
    let reference = EpisodeText(season: season, number: number, name: shownName,
                                seasonCount: seasonCount)
      .text(for: .continueWatchingCard, language: language)
    var parts = [reference]
    if let seriesTitle, !seriesTitle.isEmpty { parts.append(seriesTitle) }
    let proposalTitle = parts.isEmpty ? fallbackTitle : parts.joined(separator: " — ")
    return UpNextCopy(caption: caption,
                      imageURL: imageURL,
                      proposalTitle: proposalTitle,
                      hidesTitle: hideTitle,
                      hidesStill: hideStill)
  }

  /// The picture Up Next may load. When stills are hidden the episode frame is
  /// omitted entirely — series artwork may stand in; hover and focus must not
  /// put the episode still back.
  public static func stillURL(episodeStill: String?,
                              seriesArtwork: String?,
                              hideStill: Bool) -> URL? {
    let episode = nonempty(episodeStill)
    if hideStill {
      let series = nonempty(seriesArtwork)
      guard let series, series != episode else { return nil }
      return URL(string: series)
    }
    return episode.flatMap(URL.init(string:))
  }

  private static func nonempty(_ url: String?) -> String? {
    url.flatMap { $0.isEmpty ? nil : $0 }
  }
}
