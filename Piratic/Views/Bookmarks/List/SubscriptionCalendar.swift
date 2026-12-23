//
//  SubscriptionCalendar.swift
//  Piratic
//
//  «Календарь» on «Подписки» (Sasha, 2026-12-23): when the next episode of everything
//  followed comes out, soonest first. The dates are our worker's (`/v1/calendar`, one request
//  for all of them); kino.pub is never asked. What was known last time draws at once.
//

import Foundation
import KinoPubBackend
import Observation
import PiraticMedia
import PiraticMetadata
import PiraticUI

@MainActor
@Observable
final class SubscriptionCalendar {
  static let shared = SubscriptionCalendar()

  private var known: CatalogTitlesClient.CalendarKnown = [:]
  @ObservationIgnored private var didReadStored = false

  /// The answers kept from before. Awaited before a page's first paint, so the rail is there
  /// with the posters and does not turn up under them a moment later.
  func prepare(client: CatalogTitlesClient?) async {
    guard !didReadStored, let client else { return }
    didReadStored = true
    let stored = await client.knownCalendar()
    if known.isEmpty { known = stored }
  }

  /// Asks for the followed series that were not asked lately.
  func refresh(cards: [MediaCard], client: CatalogTitlesClient?, force: Bool = false) async {
#if DEBUG && (os(iOS) || os(tvOS))
    if LibraryFixture.isActive {
      known = LibraryFixture.calendar
      return
    }
#endif
    await prepare(client: client)
    // An empty list is a list not loaded yet: it must not empty what is kept.
    guard let client, !cards.isEmpty else { return }
    let refs = cards.map(Self.ref) + LocalFollowStore.shared.follows.compactMap(Self.ref)
    let answer = await client.refreshedCalendar(refs, known: known, force: force)
    if !Task.isCancelled, answer != known { known = answer }
  }

  /// The rail: one card a series, its nearest coming day and what comes that day. Worded now,
  /// from days: «Завтра» is never kept.
  func cards(following cards: [MediaCard], images: TitleImageRoute, now: Date = Date()) -> [MediaCard] {
    guard !known.isEmpty else { return [] }
    var releases: [(release: CalendarRelease, card: MediaCard)] = cards.compactMap { card in
      release(Self.ref(card), now: now).map { ($0, Self.card(for: card, release: $0, now: now)) }
    }
    let listed = Set(cards.map(\.itemID))
    for follow in LocalFollowStore.shared.follows where !listed.contains(follow.itemID) {
      guard let ref = Self.ref(follow), let release = release(ref, now: now) else { continue }
      releases.append((release, Self.card(for: follow, release: release, images: images, now: now)))
    }
    // Stable: the same day keeps the list's own order.
    return releases.enumerated()
      .sorted { ($0.element.release.day, $0.offset) < ($1.element.release.day, $1.offset) }
      .map(\.element.card)
  }

  /// A followed TMDB series opens its TMDB page; anything else its kino.pub one.
  static func route(for card: MediaCard) -> Route {
    guard let external = ExternalTitle(itemID: card.itemID),
          let follow = LocalFollowStore.shared.follows.first(where: { $0.itemID == card.itemID })
    else { return .detailsById(card.itemID) }
    return .details(external.item(title: follow.title, originalTitle: nil, year: follow.year,
                                  posterURL: card.posterURL.isEmpty ? nil : card.posterURL))
  }

  // MARK: - Private

  private func release(_ ref: String, now: Date) -> CalendarRelease? {
    known[ref].flatMap { CalendarRelease.next(of: $0.episodes, now: now) }
  }

  private static func ref(_ card: MediaCard) -> String { "kinopub:\(card.itemID)" }

  private static func ref(_ follow: LocalFollow) -> String? {
    follow.external.map { "tmdb:\($0.tmdbKey)" }
  }

  private static func card(for card: MediaCard, release: CalendarRelease, now: Date) -> MediaCard {
    let wide = card.backdropURL.flatMap { $0.isEmpty ? nil : $0 } ?? card.posterURL
    return Self.card(itemID: card.itemID, title: card.title, posterURL: card.posterURL, wide: wide,
                     release: release, now: now)
  }

  private static func card(for follow: LocalFollow, release: CalendarRelease,
                           images: TitleImageRoute, now: Date) -> MediaCard {
    let poster = follow.posterRoute(images: images) ?? ""
    let wide = follow.external.flatMap {
      images.url(.cover, tmdb: $0.tmdbKey, width: 800, wideChain: true)?.absoluteString
    }
    return card(itemID: follow.itemID, title: follow.title, posterURL: poster, wide: wide ?? poster,
                release: release, now: now)
  }

  private static func card(itemID: Int, title: String, posterURL: String, wide: String,
                           release: CalendarRelease, now: Date) -> MediaCard {
    var card = MediaCard(id: itemID, posterURL: posterURL, title: title,
                         landscapeImageURL: wide, overlayLabel: dayLabel(release.day, now: now), isSeries: true, viewerState: ViewerState(isFollowing: true),
                         primaryAction: .openDetail)
    card.fallbackLandscapeURL = posterURL
    card.release = cardRelease(release)
    return card
  }

  /// The day in words. On the Apple TV it is the only date, short enough for one line with the
  /// episode. Elsewhere the date itself is on the picture (`CalendarDayTile`), so under it only
  /// what the tile does not say: «Завтра», «Через 5 дней, пн», nothing further out.
  static func dayLabel(_ day: Date, now: Date) -> String? {
    let isNear = abs(SeasonsRailView.calendarDays(from: now, to: day)) <= 7
#if os(tvOS)
    return SeasonsRailView.airDateLabel(day, now: now, context: .beginningOfSentence, withWeekday: !isNear)
#else
    return isNear ? SeasonsRailView.airDateLabel(day, now: now, context: .beginningOfSentence) : nil
#endif
  }

  static func cardRelease(_ release: CalendarRelease) -> MediaCardRelease? {
    guard let first = release.episodes.first else { return nil }
    guard release.episodes.count > 1 else {
      return MediaCardRelease(day: release.day,
                              episode: EpisodeText(season: first.season, number: first.episode).formatted(.short),
                              shortEpisode: EpisodeText(season: nil, number: first.episode).formatted(.short))
    }
    let count = String.localizedStringWithFormat("NewEpisodesCount".localized, release.episodes.count)
    return MediaCardRelease(day: release.day,
                            episode: "\(SeasonText(first.season).formatted(.short)), \(count)",
                            shortEpisode: count)
  }
}
