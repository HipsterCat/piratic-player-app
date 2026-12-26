//
//  TVPosterLook.swift
//  PiraticUI
//
//  What an Apple TV poster says: the line under it and the badge in its corner
//  (Settings › Appearance › Posters; Sasha, 2026-12-26).
//

import Foundation

/// The Apple TV's own choice, apart from the phone's and the Mac's card settings: a poster
/// there is `TVPosterView` with one line in the gap under it, not a card with a caption.
/// Read as a snapshot (`MediaCardDisplaySettings`), so a cell never looks into `UserDefaults`.
public struct TVPosterLook: Equatable, Sendable {
  /// The one line under a poster of a row. A grid keeps its titles; there the scores take
  /// the place of the year and genre.
  public enum Caption: String, CaseIterable, Identifiable, Sendable {
    case title, scores, star, none
    public var id: String { rawValue }
    public var isRating: Bool { self == .scores || self == .star }
  }

  /// The plate in the poster's top trailing corner.
  public enum Badge: String, CaseIterable, Identifiable, Sendable {
    case none, star, scores
    public var id: String { rawValue }
  }

  public enum Moment: String, CaseIterable, Identifiable, Sendable {
    case onFocus, always
    public var id: String { rawValue }
  }

  /// Where the marks stand in the badge: before the numbers, or after them at its edge.
  public enum Side: String, CaseIterable, Identifiable, Sendable {
    case leading, trailing
    public var id: String { rawValue }
  }

  /// The services' marks beside the scores.
  public enum Marks: String, CaseIterable, Identifiable, Sendable {
    case color
    /// In one colour at rest, in their own on the focused poster (Sasha, 2026-12-26).
    case colorOnFocus
    case monochrome
    public var id: String { rawValue }

    func style(focused: Bool) -> MediaScoreStyle {
      switch self {
      case .color: .color
      case .colorOnFocus: focused ? .color : .monochrome
      case .monochrome: .monochrome
      }
    }
  }

  // Under `card.`, so they follow the viewer through iCloud to their other Apple TV.
  public static let captionKey = "card.tvCaption"
  public static let captionMomentKey = "card.tvCaptionMoment"
  public static let badgeKey = "card.tvBadge"
  public static let badgeMomentKey = "card.tvBadgeMoment"
  public static let badgeSideKey = "card.tvBadgeSide"
  public static let marksKey = "card.tvMarks"

  /// Posted on the main thread after any part of the look changed.
  public static let didChange = Notification.Name("piratic.tvPosterLook")

  public var caption: Caption
  public var captionMoment: Moment
  public var badge: Badge
  public var badgeMoment: Moment
  public var badgeSide: Side
  /// Whose scores. Never `.none`: that is the phone's way to hide them, here `caption` and
  /// `badge` say it.
  public var sources: MediaCardCoverScores
  /// The line under a poster: the most voted first, else IMDb before Kinopoisk. The badge
  /// always has the most voted on top.
  public var sortsByVotes: Bool
  /// Until it is chosen here, the app's own choice for the marks (`MediaScoreStyle`).
  public var marks: Marks

  /// Ratings stand in one place, on the poster or under it (Sasha, 2026-12-26). Asked for in
  /// both, the badge keeps them and the line goes back to the title.
  public init(caption: Caption = .title, captionMoment: Moment = .onFocus,
              badge: Badge = .none, badgeMoment: Moment = .onFocus, badgeSide: Side = .leading,
              sources: MediaCardCoverScores = .both, sortsByVotes: Bool = true,
              marks: Marks = .color) {
    self.caption = badge != .none && caption.isRating ? .title : caption
    self.captionMoment = captionMoment
    self.badge = badge
    self.badgeMoment = badgeMoment
    self.badgeSide = badgeSide
    self.sources = sources == .none ? .both : sources
    self.sortsByVotes = sortsByVotes
    self.marks = marks
  }

  @MainActor
  public static var current: TVPosterLook { MediaCardDisplaySettings.shared.snapshot.tvPoster }

  /// As stored now, before the snapshot has caught up.
  public static func stored(in defaults: UserDefaults = .standard) -> TVPosterLook {
    func value<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
      defaults.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
    }
    func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
    typealias Card = MediaCardDisplayPreferences
    return TVPosterLook(
      caption: value(captionKey, .title),
      captionMoment: value(captionMomentKey, .onFocus),
      badge: value(badgeKey, .none),
      badgeMoment: value(badgeMomentKey, .onFocus),
      badgeSide: value(badgeSideKey, .leading),
      sources: MediaCardCoverScores(imdb: bool(Card.showIMDbRatingKey, Card.defaultShowIMDbRating),
                                    kinopoisk: bool(Card.showKinopoiskRatingKey, Card.defaultShowKinopoiskRating)),
      sortsByVotes: bool(Card.sortRatingsByVotesKey, Card.defaultSortRatingsByVotes),
      marks: value(marksKey, value(MediaScoreStyle.storageKey, MediaScoreStyle.color) == .color ? .color : .monochrome))
  }

  /// The scores a poster shows, two at most: the chosen services', and TMDB's where one of
  /// them has none. On a service's own page (MyAnimeList, Shikimori) that service's alone.
  public func scores(of scores: MediaScores, mostVotedFirst: Bool? = nil) -> [MediaScoreItem] {
    if let service = scores.service {
      return [MediaScoreItem(source: service.source, score: service.score, votes: service.votes)]
    }
    let limit = sources == .both ? 2 : 1
    let rated = scores.allItems.filter(\.hasKnownScore)
    var items = rated.filter {
      ($0.source == .imdb && sources.showsIMDb) || ($0.source == .kinopoisk && sources.showsKinopoisk)
    }
    if items.count < limit { items += rated.filter { $0.source == .tmdb } }
    if mostVotedFirst ?? sortsByVotes { items.sort(by: MediaScores.sortRatings) }
    return Array(items.prefix(limit))
  }
}
