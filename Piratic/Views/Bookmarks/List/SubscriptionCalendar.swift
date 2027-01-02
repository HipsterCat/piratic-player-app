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

  private var known: CatalogTitlesClient.CalendarKnown = [:] {
    didSet {
      countLocalEpisodes()
#if os(iOS) || os(macOS)
      WidgetPublisher.setNeedsUpdate()
#endif
    }
  }
  /// The series followed on the device (`LocalFollowStore`) with episodes out and not watched,
  /// and how many. Кинопаб's own list counts its own.
  private(set) var localUnwatched: [Int: Int] = [:]
  /// The followed series as «Подписки» last had them, for the calendar's own page.
  var following: [MediaCard] = []
  @ObservationIgnored private var didReadStored = false
  @ObservationIgnored private var followChange: Task<Void, Never>?
  @ObservationIgnored private var confirmation: Task<Void, Never>?
  /// Past the burst of requests a launch into «Подписки» makes.
  private static let confirmationDelay: Swift.Duration = .seconds(20)

  private init() {
    let center = NotificationCenter.default
    center.addObserver(forName: .localFollowDidChange, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        // Many come at once when an account leaves its follows here: counted and asked once.
        self?.followChange?.cancel()
        self?.followChange = Task { [weak self] in
          guard !Task.isCancelled else { return }
          self?.countLocalEpisodes()
          try? await Task.sleep(for: .milliseconds(300))
          guard !Task.isCancelled else { return }
          await self?.refreshLocalFollows()
        }
      }
    }
    // Posted from any thread: with `queue: .main` the poster would wait for the main thread.
    center.addObserver(forName: .localWatchProgressDidChange, object: nil, queue: nil) { [weak self] _ in
      Task { @MainActor in self?.countLocalEpisodes() }
    }
    followMarks()
  }

  /// The answers kept from before. Read at launch, so on a page's first pass the rail is there
  /// with the posters and does not turn up under them a moment later.
  func prepare(client: CatalogTitlesClient?) async {
    guard !didReadStored, let client else { return }
    didReadStored = true
    // Watched from other sources before such plays were marked.
    EpisodeMarkStore.shared.takeUp(ExternalTitleProgress.finished())
    let stored = await client.knownCalendar()
    if known.isEmpty { known = stored }
  }

  /// Asks for the followed series that were not asked lately.
  func refresh(cards: [MediaCard], client: CatalogTitlesClient?, force: Bool = false) async {
    if !cards.isEmpty { following = cards }
    // A day may have come since the last count, with the same answers.
    defer { countLocalEpisodes() }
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
    await refreshCopies(client: client, force: force)
  }

  /// What was watched of the device-local follows on Кинопаб's own cards of them.
  private func refreshCopies(client: CatalogTitlesClient, force: Bool) async {
    let follows = LocalFollowStore.shared.follows
    guard !follows.isEmpty, !Task.isCancelled else { return }
    let released = follows.filter { follow in
      (Self.ref(follow).flatMap { known[$0]?.released() } ?? [:]).values.contains { $0 > 0 }
    }
    let isSignedIn = (AppContext.shared.accessTokenService.token() as AccessToken?) != nil
    await LocalFollowCopies.shared.refresh(follows, released: Set(released.map(\.itemID)), client: client,
                                           service: isSignedIn ? AppContext.shared.contentService : nil,
                                           force: force)
  }

  /// Кинопаб's part of «Подписки»: its list signed in, and without an account only what the
  /// last one left that the device's own follows have not taken over yet.
  static var listed: [MediaCard] {
    let kept = KinoPubKeptLibrary.shared
    return kept.isSignedOut ? kept.unplacedFollows : AppContext.shared.contentStore.cards(.watchlist)
  }

  /// At launch and after a follow: «Подписки»'s badge counts these before the page is opened.
  func refreshLocalFollows() async {
    await prepare(client: AppContext.shared.metadataService.catalogTitles)
    if KinoPubKeptLibrary.shared.isSignedOut { following = Self.listed }
    guard !LocalFollowStore.shared.follows.isEmpty || !following.isEmpty else {
      countLocalEpisodes()
      return
    }
    // The whole list: an answer keeps only the series it was asked about.
    await refresh(cards: following.isEmpty ? Self.listed : following, client: AppContext.shared.metadataService.catalogTitles)
  }

  // MARK: - Series Кинопаб lacks

  /// Their episodes left, all together.
  var localUnwatchedTotal: Int { localUnwatched.values.reduce(0, +) }

  /// «Подписки»'s covers in one order, Кинопаб's own and the ones followed on the device
  /// together: the series whose newest episode came out last stands first (Sasha, 2026-12-30:
  /// «не понимаю принцип сортировки», Кинопаб's four stood first and the rest by the day they
  /// were followed). A series with no known day keeps its place among such, after the dated.
  func followedCards(_ cards: [MediaCard], images: TitleImageRoute, now: Date = Date()) -> [MediaCard] {
    let local = LocalFollowStore.shared.follows.compactMap { follow -> (MediaCard, String?)? in
      guard let left = localUnwatched[follow.itemID] else { return nil }
      let card = MediaCard(id: follow.itemID, posterURL: follow.posterRoute(images: images) ?? "",
                           title: follow.title, backdropURL: Self.wide(of: follow, images: images),
                           isSeries: true, viewerState: ViewerState(isFollowing: true), unwatchedEpisodes: left)
      return (card, Self.ref(follow))
    }
    let all = cards.map { ($0, Optional(Self.ref($0))) } + local
    return Self.newestFirst(all.map { card, ref in (card, ref.flatMap { known[$0]?.newestOut(now: now) }) })
  }

#if os(iOS) || os(macOS)
  /// The same series for the new-episodes widget, which is drawn without the app. One the
  /// calendar counts brings its coming days along, caught up or not; one Кинопаб counts only
  /// what it has now.
  func widgetSeries(_ cards: [MediaCard], images: TitleImageRoute, now: Date = Date()) -> [WidgetFeed.Series] {
    func series(_ id: Int, _ title: String, _ poster: String?, left: Int, ref: String?, isLocal: Bool) -> WidgetFeed.Series {
      let answer = ref.flatMap { known[$0] }
      return WidgetFeed.Series(itemID: id, title: title, poster: poster.flatMap(URL.init(string:)), left: left,
                               newest: answer?.newestOut(now: now),
                               coming: isLocal ? answer?.comingOut(after: now) ?? [] : [],
                               link: TopShelfLink.title(id).url, isShow: EpisodeNoun.of(id) == .issue)
    }
    let follows = LocalFollowStore.shared.follows
    let refs = Dictionary(follows.map { ($0.itemID, Self.ref($0)) }, uniquingKeysWith: { a, _ in a })
    let waiting = followedCards(cards, images: images, now: now).compactMap { card -> WidgetFeed.Series? in
      guard let left = card.unwatchedEpisodes, left > 0 else { return nil }
      let isLocal = localUnwatched[card.itemID] != nil
      return series(card.itemID, card.title, card.coverURL, left: left,
                    ref: isLocal ? refs[card.itemID] ?? nil : Self.ref(card), isLocal: isLocal)
    }
    let listed = Set(cards.map(\.itemID))
    let caughtUp = follows.compactMap { follow -> WidgetFeed.Series? in
      if localUnwatched[follow.itemID] != nil { return nil }
      // Followed on Кинопаб too: its own cover counts it.
      if let copy = LocalFollowCopies.shared.copies[follow.itemID], listed.contains(copy.kinopubID) { return nil }
      let poster = CoverArtwork.editedURL(follow.posterRoute(images: images).flatMap(URL.init(string:)), titleID: follow.itemID)
      let entry = series(follow.itemID, follow.title, poster?.absoluteString, left: 0, ref: Self.ref(follow), isLocal: true)
      return entry.coming.isEmpty ? nil : entry
    }
    return waiting + caughtUp.sorted { ($0.coming.first ?? .distantFuture) < ($1.coming.first ?? .distantFuture) }
  }
#endif

  nonisolated static func newestFirst<Card>(_ dated: [(Card, Date?)]) -> [Card] {
    dated.enumerated().sorted { first, second in
      switch (first.element.1, second.element.1) {
      case let (a?, b?) where a != b: return a > b
      case (_?, nil): return true
      case (nil, _?): return false
      default: return first.offset < second.offset
      }
    }
    .map(\.element.0)
  }

  /// «Просмотрено» on such a series as a whole marks every episode that is out, so the ones
  /// that come later are counted again.
  func setWatched(_ watched: Bool, itemID: Int) {
    guard let external = ExternalTitle(itemID: itemID), external.isSeries,
          let released = known["tmdb:\(external.tmdbKey)"]?.released() else { return }
    let episodes = released.flatMap { season, count in
      (0..<count).map { EpisodeNumber(season: season, episode: $0 + 1) }
    }
    EpisodeMarkStore.shared.setWatched(watched, itemID: itemID, episodes: episodes)
  }

  private func countLocalEpisodes() {
    var next: [Int: Int] = [:]
    // Followed on Кинопаб too, with episodes left: its own cover is in the list and counts them.
    let listed = Set(Self.listed.map(\.itemID))
    let isSignedOut = KinoPubKeptLibrary.shared.isSignedOut
    let followed = isSignedOut ? [] : Set(FollowedSeriesStore.shared.followed.map(\.itemID))
    for follow in LocalFollowStore.shared.follows {
      if let copy = LocalFollowCopies.shared.copies[follow.itemID] {
        if listed.contains(copy.kinopubID) { continue }
        // Followed there and not in its list: watched to the end, until Кинопаб names the episodes.
        if copy.askedAt == nil, followed.contains(copy.kinopubID) { continue }
      }
      let answer = Self.ref(follow).flatMap { known[$0] }
      if let handed = LocalFollowCopies.shared.unsettled(follow.itemID) {
        // With no answer yet, or one from long before, which would name the wrong episodes for
        // good, the number alone is right: the series stays in the list while the calendar loads.
        guard let answer, answer.askedAt > handed.at.addingTimeInterval(-24 * 60 * 60),
              let released = answer.released(now: handed.at) else {
          if handed.left > 0 { next[follow.itemID] = handed.left }
          continue
        }
        LocalFollowCopies.shared.settle(follow.itemID, released: released)
      }
      guard let answer else { continue }
      let progress = AppContext.shared.localProgressStore
      // Marked in the episode list or played to the end, on its page or on Кинопаб's.
      let watched = LocalFollowCopies.shared.watched(itemID: follow.itemID, progress: progress)
      // Marked as a whole while its episodes were not known here.
      if watched.isEmpty, progress.savedWatch(forId: follow.itemID, season: nil, episode: nil)?.isFinished == true {
        continue
      }
      let bySeason = Dictionary(grouping: watched, by: \.season).mapValues { Set($0.map(\.episode)) }
      if let left = answer.unwatchedCount(watched: bySeason), left > 0 { next[follow.itemID] = left }
    }
    // Playback reports every few seconds; the badge and the pages repaint for a new number only.
    guard next != localUnwatched else { return }
    localUnwatched = next
    AppIconBadgeController.refresh()
#if os(iOS) || os(macOS)
    WidgetPublisher.setNeedsUpdate()
#endif
  }

  private func followMarks() {
    withObservationTracking {
      _ = EpisodeMarkStore.shared.marks
      _ = LocalFollowCopies.shared.copies
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.countLocalEpisodes()
        self?.followMarks()
      }
    }
  }

  /// Followed series Кинопаб's list no longer has: watched to the end.
  private static func finished(besides cards: [MediaCard]) -> [MediaCard] {
    // Without the account they are the device's own follows.
    guard !KinoPubKeptLibrary.shared.isSignedOut else { return [] }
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

  /// The rail: every coming day of every series. It had only the nearest day of each off
  /// tvOS, which read as a cut schedule (Sasha, 2026-12-25: «урезаешь??»).
  func cards(following cards: [MediaCard], images: TitleImageRoute, now: Date = Date()) -> [MediaCard] {
    entries(following: cards, images: images, now: now).map(\.card)
  }

#if !os(tvOS)
  /// The calendar's own page: every coming day of every series under its date.
  func days(images: TitleImageRoute, now: Date = Date()) -> [MediaCardSection] {
    // The heading has the date, the cards say how soon: «Завтра», «Через 9 дней».
    let label = { (day: Date) -> String? in
      SeasonsRailView.relativeDays(SeasonsRailView.calendarDays(from: now, to: day),
                                   context: .beginningOfSentence, locale: .current)
    }
    let all = entries(following: following, images: images, now: now, label: label)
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
    else { return .detailsById(card.itemID, card: card) }
    return .details(external.item(title: follow.title, originalTitle: nil, year: follow.year,
                                  posterURL: card.posterURL.isEmpty ? nil : card.posterURL))
  }

  // MARK: - The series' page

  /// What the calendar knows of the series, for its page's first frame: how long the seasons
  /// are and what comes next (Sasha, 2026-12-25: «заранее будем знать детали скока там серий»).
  func answer(for itemID: Int) -> CatalogTitlesClient.CalendarAnswer? {
    known[ExternalTitle(itemID: itemID).map { "tmdb:\($0.tmdbKey)" } ?? "kinopub:\(itemID)"]
  }

  /// A followed Кинопаб series as an item its page opens on, when no fuller copy of it is held:
  /// the page draws, and asks its sources, without waiting for the details. Nil without the
  /// series' ids: the sources would be asked again once the details name them.
  func standIn(for itemID: Int) -> MediaItem? {
    guard itemID > 0, let answer = answer(for: itemID), let year = answer.year,
          let imdb = answer.ids?["imdb"].flatMap({ Int($0.dropFirst(2)) }),
          // Emptied with the account; `following` may still be the last one's.
          let kept = FollowedSeriesStore.shared.series[itemID] else { return nil }
    let card = following.first { $0.itemID == itemID } ?? FollowedSeriesStore.shared.named(kept).card
    let original = card.originalTitle ?? card.subtitle ?? ""
    return MediaItem(
      id: itemID, type: "serial", subtype: "",
      title: original.isEmpty || original == card.title ? card.title : "\(card.title) / \(original)",
      year: year, cast: "", director: "", genres: [], countries: [], voice: nil,
      duration: Duration(average: 0, total: 0), langs: 0, quality: 0, plot: "",
      imdb: imdb, imdbRating: nil, imdbVotes: nil,
      kinopoisk: answer.ids?["kinopoisk"].flatMap(Int.init), kinopoiskRating: nil, kinopoiskVotes: nil,
      rating: 0, ratingVotes: 0, ratingPercentage: 0, views: 0, comments: 0,
      posters: Posters(small: card.posterURL, medium: card.posterURL, big: card.posterURL, wide: card.backdropURL),
      trailer: nil, finished: false, advert: false, poorQuality: false,
      createdAt: 0, updatedAt: 0, inWatchlist: kept.isFollowed, subscribed: kept.isFollowed, ac3: nil,
      bookmarks: nil, seasons: nil, videos: nil)
  }

  // MARK: - Private

  /// Cards for every coming day of each series, by day. Worded now, from days: «Завтра»
  /// is never kept.
  private func entries(following cards: [MediaCard], images: TitleImageRoute, now: Date,
                       label: ((Date) -> String?)? = nil) -> [(day: Date, card: MediaCard)] {
    guard !known.isEmpty else { return [] }
    let label = label ?? { Self.dayLabel($0, now: now) }
    func coming(_ ref: String?) -> EnumeratedSequence<[CalendarRelease]> {
      CalendarRelease.all(of: ref.flatMap { known[$0]?.episodes } ?? [], now: now).enumerated()
    }
    let cards = (cards + Self.finished(besides: cards)).filter {
      !FollowedSeriesStore.shared.isUnfollowed($0.itemID)
    }
    var entries: [(day: Date, card: MediaCard)] = cards.flatMap { card in
      coming(Self.ref(card)).map { ($1.day, Self.card(for: card, release: $1, place: $0, images: images, label: label($1.day))) }
    }
    let listed = Set(cards.map(\.itemID))
    for follow in LocalFollowStore.shared.follows where !listed.contains(follow.itemID) {
      // Followed on Кинопаб too: its dates are here already.
      if let copy = LocalFollowCopies.shared.copies[follow.itemID], listed.contains(copy.kinopubID) { continue }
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

  private static func card(for card: MediaCard, release: CalendarRelease, place: Int,
                           images: TitleImageRoute, label: String?) -> MediaCard {
    let wide = card.backdropURL.flatMap { $0.isEmpty ? nil : $0 } ?? card.posterURL
    let still = pictured(release).flatMap {
      images.episodeStill(kinopubID: card.itemID, imdb: card.imdbID, season: $0.season, episode: $0.episode,
                          pixelWidth: wideWidth, kinopubThumb: nil, tmdbStill: $0.still.flatMap(URL.init(string:)))
    }
    return Self.card(itemID: card.itemID, title: card.title, posterURL: card.posterURL, wide: wide, still: still,
                     release: release, place: place, label: label)
  }

  private static func card(for follow: LocalFollow, release: CalendarRelease, place: Int,
                           images: TitleImageRoute, label: String?) -> MediaCard {
    let poster = follow.posterRoute(images: images) ?? ""
    let still = pictured(release).flatMap { episode in
      follow.external.flatMap {
        images.url(.thumbnail, tmdb: $0.tmdbKey, width: wideWidth, season: episode.season, episode: episode.episode)
      }
    }
    return card(itemID: follow.itemID, title: follow.title, posterURL: poster,
                wide: wide(of: follow, images: images) ?? poster, still: still,
                release: release, place: place, label: label)
  }

  /// The episode the card shows under the pointer and in focus: the first of the day with a
  /// frame. Without one nothing is asked, and the cover stays.
  private static func pictured(_ release: CalendarRelease) -> CalendarEpisode? {
    release.episodes.first { $0.still != nil }
  }

  private static let wideWidth = 800

  private static func wide(of follow: LocalFollow, images: TitleImageRoute) -> String? {
    follow.external.flatMap {
      images.url(.cover, tmdb: $0.tmdbKey, width: wideWidth, wideChain: true)?.absoluteString
    }
  }

  private static func card(itemID: Int, title: String, posterURL: String, wide: String, still: URL?,
                           release: CalendarRelease, place: Int, label: String?) -> MediaCard {
    var card = MediaCard(id: itemID * 1000 + place, posterURL: posterURL, title: title,
                         landscapeImageURL: wide, overlayLabel: label,
                         hoverStillURL: still?.absoluteString,
                         itemID: itemID, isSeries: true, viewerState: ViewerState(isFollowing: true),
                         primaryAction: .openDetail)
    card.fallbackLandscapeURL = posterURL
    card.release = cardRelease(release, noun: card.episodeNoun)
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

  static func cardRelease(_ release: CalendarRelease, noun: EpisodeNoun = .episode) -> MediaCardRelease? {
    guard let first = release.episodes.first else { return nil }
    guard release.episodes.count > 1 else {
      // Settings › Spoilers: an episode ahead keeps its name to itself (its frame is held
      // back by the card, `EpisodeSpoilers.hidesPointerStill`).
      let name = EpisodeSpoilers.hidesTitles ? nil : first.title()
      return MediaCardRelease(day: release.day,
                              episode: EpisodeText(season: first.season, number: first.episode, noun: noun).formatted(.short),
                              name: name,
                              shortEpisode: EpisodeText(season: nil, number: first.episode, noun: noun).formatted(.short))
    }
    // «1–8 серии»: which ones, not how many. «8 серий» was read as the eighth (Sasha, 2026-12-23).
    let last = release.episodes[release.episodes.count - 1]
    let isRun = first.season == last.season && last.episode - first.episode == release.episodes.count - 1
    let count = isRun
      ? String(format: "Library_EpisodeRange".localized(noun), first.episode, last.episode)
      : String.localizedStringWithFormat("NewEpisodesCount".localized(noun), release.episodes.count)
    return MediaCardRelease(day: release.day,
                            episode: "\(SeasonText(first.season).formatted(.short)), \(count)",
                            shortEpisode: count)
  }
}
