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
  /// The followed series as «Подписки» last had them, for the calendar's own page.
  var following: [MediaCard] = []
  @ObservationIgnored private var didReadStored = false
  @ObservationIgnored private var confirmation: Task<Void, Never>?
  /// Past the burst of requests a launch into «Подписки» makes.
  private static let confirmationDelay: Swift.Duration = .seconds(20)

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
    if !cards.isEmpty { following = cards }
#if DEBUG && (os(iOS) || os(tvOS))
    if LibraryFixture.isActive {
      known = LibraryFixture.calendar
      return
    }
#endif
    await prepare(client: client)
    let refs = (cards + Self.finished(besides: cards)).map(Self.ref)
      + LocalFollowStore.shared.follows.compactMap(Self.ref)
    // Nothing followed is a list not loaded yet: it must not empty what is kept.
    guard let client, !refs.isEmpty else { return }
    let answer = await client.refreshedCalendar(refs, known: known, force: force)
    if !Task.isCancelled, answer != known { known = answer }
  }

  /// Followed series Кинопаб's list no longer has: watched to the end.
  private static func finished(besides cards: [MediaCard]) -> [MediaCard] {
    let listed = Set(cards.map(\.itemID))
    return FollowedSeriesStore.shared.followed.filter { !listed.contains($0.itemID) }.map(\.card)
  }

  /// Asks Кинопаб whether the series that left its list, and are on the calendar, are still
  /// followed: one unfollowed on the site looks the same as one watched to the end. One small
  /// answer a series, once a day at most, a few at a time, and never among the launch requests.
  func confirmFollows(listed cards: [MediaCard], service: VideoContentService) {
    guard confirmation == nil else { return }
    let listed = Set(cards.map(\.itemID))
    confirmation = Task {
      defer { confirmation = nil }
      try? await Task.sleep(for: Self.confirmationDelay)
      let now = Date()
      let dated = Set(FollowedSeriesStore.shared.followed.map(\.itemID).filter {
        !CalendarRelease.all(of: known["kinopub:\($0)"]?.episodes ?? [], now: now).isEmpty
      })
      for id in FollowedSeriesStore.shared.unconfirmed(among: dated, listed: listed).prefix(5) {
        let requestedAt = Date()
        guard let item = try? await service.fetchDetails(for: "\(id)", excludeLinks: true).item else { return }
        guard let isFollowed = ViewerState(reportedBy: item).isFollowing else { continue }
        FollowedSeriesStore.shared.confirm(id)
        AppContext.shared.libraryState.reconcileWatchlist([id: isFollowed], requestedAt: requestedAt)
        // The mark may have said so already; what is kept follows it.
        FollowedSeriesStore.shared.mark(
          id, isFollowed: AppContext.shared.libraryState.inWatchlist(itemId: id) ?? isFollowed)
      }
    }
  }

#if os(tvOS)
  /// The rail: every coming day of every series. tvOS headings do not open a page of their
  /// own, so the rail is the whole list there.
  func cards(following cards: [MediaCard], images: TitleImageRoute, now: Date = Date()) -> [MediaCard] {
    entries(following: cards, images: images, now: now) { CalendarRelease.all(of: $0, now: now) }.map(\.card)
  }
#else
  /// The rail: one card a series, its nearest coming day and what comes that day.
  func cards(following cards: [MediaCard], images: TitleImageRoute, now: Date = Date()) -> [MediaCard] {
    entries(following: cards, images: images, now: now) {
      Array(CalendarRelease.all(of: $0, now: now).prefix(1))
    }.map(\.card)
  }

  /// The calendar's own page: every coming day of every series under its date.
  func days(images: TitleImageRoute, now: Date = Date()) -> [MediaCardSection] {
    // The heading has the date, the cards say how soon: «Завтра», «Через 9 дней».
    let label = { (day: Date) -> String? in
      SeasonsRailView.relativeDays(SeasonsRailView.calendarDays(from: now, to: day),
                                   context: .beginningOfSentence, locale: .current)
    }
    let all = entries(following: following, images: images, now: now, label: label) {
      CalendarRelease.all(of: $0, now: now)
    }
    return Dictionary(grouping: all, by: \.day).sorted { $0.key < $1.key }.map { day, entries in
      MediaCardSection(id: "\(day.timeIntervalSince1970)", title: Self.dayTitle(day, now: now),
                       cards: entries.map(\.card))
    }
  }

  /// «28 декабря, пн»; another year's says it: «1 января 2027, пт».
  static func dayTitle(_ day: Date, now: Date, locale: Locale = .current, calendar: Calendar = .current) -> String {
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.wide)
    if !calendar.isDate(day, equalTo: now, toGranularity: .year) { style = style.year() }
    return String(format: "MediaItem_DateWithWeekday".localized, day.formattedForDisplay(style),
                  SeasonsRailView.weekday(day, locale: locale, calendar: calendar))
  }
#endif

  /// A followed TMDB series opens its TMDB page; anything else its kino.pub one.
  static func route(for card: MediaCard) -> Route {
    guard let external = ExternalTitle(itemID: card.itemID),
          let follow = LocalFollowStore.shared.follows.first(where: { $0.itemID == card.itemID })
    else { return .detailsById(card.itemID) }
    return .details(external.item(title: follow.title, originalTitle: nil, year: follow.year,
                                  posterURL: card.posterURL.isEmpty ? nil : card.posterURL))
  }

  // MARK: - Private

  /// Cards for what `releases` picks of each series, by day. Worded now, from days: «Завтра»
  /// is never kept.
  private func entries(following cards: [MediaCard], images: TitleImageRoute, now: Date,
                       label: ((Date) -> String?)? = nil,
                       releases: ([CalendarEpisode]) -> [CalendarRelease]) -> [(day: Date, card: MediaCard)] {
    guard !known.isEmpty else { return [] }
    let label = label ?? { Self.dayLabel($0, now: now) }
    func coming(_ ref: String?) -> EnumeratedSequence<[CalendarRelease]> {
      releases(ref.flatMap { known[$0]?.episodes } ?? []).enumerated()
    }
    let cards = (cards + Self.finished(besides: cards)).filter {
      !FollowedSeriesStore.shared.isUnfollowed($0.itemID)
    }
    var entries: [(day: Date, card: MediaCard)] = cards.flatMap { card in
      coming(Self.ref(card)).map { ($1.day, Self.card(for: card, release: $1, place: $0, label: label($1.day))) }
    }
    let listed = Set(cards.map(\.itemID))
    for follow in LocalFollowStore.shared.follows where !listed.contains(follow.itemID) {
      entries += coming(Self.ref(follow)).map {
        ($1.day, Self.card(for: follow, release: $1, place: $0, images: images, label: label($1.day)))
      }
    }
    // Stable: the same day keeps the list's own order.
    return entries.enumerated()
      .sorted { ($0.element.day, $0.offset) < ($1.element.day, $1.offset) }
      .map(\.element)
  }

  private static func ref(_ card: MediaCard) -> String { "kinopub:\(card.itemID)" }

  private static func ref(_ follow: LocalFollow) -> String? {
    follow.external.map { "tmdb:\($0.tmdbKey)" }
  }

  private static func card(for card: MediaCard, release: CalendarRelease, place: Int, label: String?) -> MediaCard {
    let wide = card.backdropURL.flatMap { $0.isEmpty ? nil : $0 } ?? card.posterURL
    return Self.card(itemID: card.itemID, title: card.title, posterURL: card.posterURL, wide: wide,
                     release: release, place: place, label: label)
  }

  private static func card(for follow: LocalFollow, release: CalendarRelease, place: Int,
                           images: TitleImageRoute, label: String?) -> MediaCard {
    let poster = follow.posterRoute(images: images) ?? ""
    let wide = follow.external.flatMap {
      images.url(.cover, tmdb: $0.tmdbKey, width: 800, wideChain: true)?.absoluteString
    }
    return card(itemID: follow.itemID, title: follow.title, posterURL: poster, wide: wide ?? poster,
                release: release, place: place, label: label)
  }

  private static func card(itemID: Int, title: String, posterURL: String, wide: String,
                           release: CalendarRelease, place: Int, label: String?) -> MediaCard {
    var card = MediaCard(id: itemID * 1000 + place, posterURL: posterURL, title: title,
                         landscapeImageURL: wide, overlayLabel: label,
                         itemID: itemID, isSeries: true, viewerState: ViewerState(isFollowing: true),
                         primaryAction: .openDetail)
    card.fallbackLandscapeURL = posterURL
    card.release = cardRelease(release)
    return card
  }

  /// The day in words, on every card: «Завтра», «Через 5 дней, пн», «1 янв. 2027, пт». On the
  /// Apple TV it shares a line with the episode, so a near day goes without its weekday.
  static func dayLabel(_ day: Date, now: Date) -> String {
#if os(tvOS)
    let isNear = abs(SeasonsRailView.calendarDays(from: now, to: day)) <= 7
    return SeasonsRailView.airDateLabel(day, now: now, context: .beginningOfSentence, withWeekday: !isNear)
#else
    return SeasonsRailView.airDateLabel(day, now: now, context: .beginningOfSentence)
#endif
  }

  static func cardRelease(_ release: CalendarRelease) -> MediaCardRelease? {
    guard let first = release.episodes.first else { return nil }
    guard release.episodes.count > 1 else {
      return MediaCardRelease(day: release.day,
                              episode: EpisodeText(season: first.season, number: first.episode).formatted(.short),
                              shortEpisode: EpisodeText(season: nil, number: first.episode).formatted(.short))
    }
    // «1–8 серии»: which ones, not how many. «8 серий» was read as the eighth (Sasha, 2026-12-23).
    let last = release.episodes[release.episodes.count - 1]
    let isRun = first.season == last.season && last.episode - first.episode == release.episodes.count - 1
    let count = isRun
      ? String(format: "Library_EpisodeRange".localized, first.episode, last.episode)
      : String.localizedStringWithFormat("NewEpisodesCount".localized, release.episodes.count)
    return MediaCardRelease(day: release.day,
                            episode: "\(SeasonText(first.season).formatted(.short)), \(count)",
                            shortEpisode: count)
  }
}
