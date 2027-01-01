//
//  NewEpisodesNotifier.swift
//  Piratic
//
//  «Вышла новая серия» for the series the viewer follows (Sasha, 2026-11-29).
//
//  kino.pub's own inbox (`api2/v1.1/notifications`) answers, but stays empty on a real
//  account, so the signal is the followed list itself: `/v1/watching/serials?subscribed=1`
//  counts each series' episodes (`total`). When the count grows, details confirm playable
//  links and the schedule guards against an early listing. A confirmed series gets one notification, «Раскопки: 7 новых
//  серий», with the series' localized wide cover. A later check replaces it while it is
//  still in Notification Center, so the count adds up instead of stacking. A series just followed and
//  the very first list only set the baseline, so nothing floods in.
//
//  iPhone, iPad and Mac. tvOS has no notification banners (the icon badge covers it).
//

import Foundation
import KinoPubBackend
import PiraticKit
import KinoPubCards
import PiraticMedia
import PiraticMetadata
import OSLog
import PiraticLogging
import Observation
import Network
import SwiftUI
import PiraticUI
import ImageIO
import UniformTypeIdentifiers
#if canImport(UserNotifications)
@preconcurrency import UserNotifications
#endif
#if canImport(BackgroundTasks) && (os(iOS) || os(visionOS))
import BackgroundTasks
#endif

@MainActor
final class NewEpisodesNotifier {
  static let shared = NewEpisodesNotifier()

  /// Settings › Notifications › New Episodes and Seasons. On by default: the system asks
  /// for permission the first time there is something followed to watch.
  nonisolated static let enabledKey = "settings.notifications.newEpisodes"
  static var isEnabled: Bool {
    UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
  }

  nonisolated static let category = "piratic.newEpisode"
  /// A series followed without an account (`LocalFollowStore`): nothing of kino.pub's to
  /// play or download, so only the title page.
  nonisolated static let localCategory = "piratic.newEpisode.local"
  nonisolated static let watchAction = "piratic.newEpisode.watch"
  nonisolated static let downloadAction = "piratic.newEpisode.download"
  nonisolated static let openAction = "piratic.newEpisode.open"

  private static let totalsKey = "notifications.newEpisodes.totals"

  /// Series id → episodes kino.pub counted the last time the followed list was seen.
  private var totals: [Int: Int] {
    didSet {
      let encoded = Dictionary(uniqueKeysWithValues: totals.map { (String($0.key), $0.value) })
      UserDefaults.standard.set(encoded, forKey: Self.totalsKey)
    }
  }
  private var hasBaseline: Bool
  private var announcing: Task<Void, Never>?
  private static let sentKey = "notifications.newEpisodes.sent"
  private var sent = UserDefaults.standard.dictionary(forKey: sentKey) as? [String: Date] ?? [:]
  private var posting = Set<String>()
#if DEBUG
  private var simulated = false
#endif

  private init() {
    let stored = UserDefaults.standard.dictionary(forKey: Self.totalsKey) as? [String: Int]
    hasBaseline = stored != nil
    totals = Dictionary(uniqueKeysWithValues: (stored ?? [:]).compactMap { key, value in
      Int(key).map { ($0, value) }
    })
  }

  /// Told every followed list fetched from the network.
  func observe(_ items: [WatchingItem]) {
#if os(tvOS)
    return
#else
    // A test copy counting an episode as seen would keep it from the viewer's own app:
    // no notification there, no download.
    guard !DownloadsReadOnly.isOn else { return }
#if DEBUG
    // Simulate one increment without changing the source's payload.
    if UserDefaults.standard.bool(forKey: "PIRATICSimulateNewEpisode"), !simulated,
       let first = items.first(where: { ($0.total ?? 0) > 1 }), let total = first.total {
      simulated = true
      hasBaseline = true
      totals[first.id] = total - 1
    }
#endif
    let previous = announcing
    announcing = Task { @MainActor in
      await previous?.value
      guard !Task.isCancelled else { return }
      let auto = AutoDownloads.shared
      let listed = items.compactMap { item in item.total.map { (item, $0) } }
      var next: [Int: Int] = [:]
      let grew = hasBaseline && listed.contains { item, total in totals[item.id].map { total > $0 } ?? false }
      let notify = Self.isEnabled && grew ? await NotificationPermission.shared.allowsDelivery() : false
      for (item, total) in listed {
        guard !Task.isCancelled else { return }
        let download = auto.isOn(item.id)
        guard hasBaseline, let before = totals[item.id], total > before, notify || download else {
          next[item.id] = total
          continue
        }
        next[item.id] = await announce(item, before: before, total: total, notify: notify, download: download)
      }
      guard !Task.isCancelled else { return }
      totals = next
      hasBaseline = true
    }
#endif
  }

  /// Waits for notifications being posted — the background refresh holds its task
  /// open until they are.
  func finishAnnouncing() async {
    await announcing?.value
  }

  /// Account switch: the next account starts from its own baseline.
  func reset() {
    announcing?.cancel()
    announcing = nil
    totals = [:]
    hasBaseline = false
    UserDefaults.standard.removeObject(forKey: Self.totalsKey)
  }

  private func episodeKeys(ids: [Int], season: Int, episode: Int) -> [String] {
    ids.map { "\($0):\(season):\(episode)" }
  }

  private func didPost(_ keys: Set<String>, now: Date) {
    sent = sent.filter { now.timeIntervalSince($0.value) < 90 * 86_400 }
    for key in keys { sent[key] = now }
    UserDefaults.standard.set(sent, forKey: Self.sentKey)
  }

  // MARK: - Posting

  /// The episodes beyond the first `before` (kino.pub's order) are the new ones: told
  /// about when `notify`, downloaded when `download`.
  private func announce(_ item: WatchingItem, before: Int, total: Int, notify: Bool, download: Bool) async -> Int {
#if canImport(UserNotifications) && !os(tvOS)
    let details: MediaItem
    do {
      details = try await AppContext.shared.contentService
        .fetchDetails(for: "\(item.id)").item
    } catch {
      Logger.app.error("[NEW EPISODES] details for \(item.id) failed: \(error.localizedDescription)")
      return before
    }
    let seasons = details.seasons ?? []
    let all = seasons.flatMap { season in season.episodes.map { (season: season.number, episode: $0) } }
    let candidates = all.prefix(total).dropFirst(before)
    guard !candidates.isEmpty, !Task.isCancelled else { return before }
    let center = UNUserNotificationCenter.current()
    let identifier = "new-episodes-\(details.id)"
    var start = before
    if notify, let earlier = await center.deliveredNotifications()
      .first(where: { $0.request.identifier == identifier }),
       let earlierBefore = earlier.request.content.userInfo["before"] as? Int {
      start = min(start, earlierBefore)
    }

    await SubscriptionCalendar.shared.prepare(client: AppContext.shared.metadataService.catalogTitles)
    let calendar = SubscriptionCalendar.shared.answer(for: details.id)
    let schedule = await Self.schedule(for: MediaIdentity(mediaItem: details),
                                       seasons: Set(all.prefix(total).dropFirst(start).map(\.season)))
    let now = Date()
    func available(_ entry: (season: Int, episode: Episode)) -> Bool {
      let airDate = Self.airDate(season: entry.season, episode: entry.episode.number,
                                schedule: schedule, calendar: calendar)
      return entry.episode.files.hasPlayableURLs && (airDate.map { $0 <= now } ?? true)
    }
    let fresh = candidates.prefix(while: available)
    guard !fresh.isEmpty, !Task.isCancelled else { return before }
    let through = before + fresh.count
    if download { await autoDownload(Array(fresh), of: details) }
    guard notify, !Task.isCancelled else { return through }

    let aliases = Soap4meFollowCheck.aliases(for: details.id)
    let freshKeys = fresh.map { episodeKeys(ids: aliases, season: $0.season, episode: $0.episode.number) }
    guard freshKeys.contains(where: { !$0.contains { sent[$0] != nil } }) else { return through }
    let keys = Set(freshKeys.flatMap { $0 })
    guard posting.isDisjoint(with: keys) else { return before }
    posting.formUnion(keys)
    defer { posting.subtract(keys) }
    let earlierEpisodeIDs = Set(all.prefix(before).dropFirst(start).map { $0.episode.id })
    let announced = all.prefix(through).dropFirst(start).filter { entry in
      guard available(entry) else { return false }
      let entryKeys = episodeKeys(ids: aliases, season: entry.season, episode: entry.episode.number)
      // Keep the rows from a delivered KinoPub notification when adding to its count.
      return !entryKeys.contains { sent[$0] != nil }
        || earlierEpisodeIDs.contains(entry.episode.id)
    }
    guard let first = announced.first else { return through }
    let seasonBefore = all.prefix(start).map(\.season).max() ?? 0
    let opens = first.season > seasonBefore && seasonBefore > 0

    // As Podcasts tells about a new episode (Sasha, 2026-12-13): the series is the title,
    // the episode its line — or how many came out, or that a season did — and the
    // series' poster sits beside it, the way a podcast's artwork does.
    let language = MediaLanguage.current
    let content = UNMutableNotificationContent()
    content.title = details.localizedTitle
    let count = NewEpisodesCountText(announced.count, noun: details.episodeNoun)?.formatted() ?? ""
    let countLine = count.prefix(1).uppercased() + count.dropFirst()
    if opens {
      content.body = announced.count == 1
        ? "NewEpisodes_Season".localized
        : "\("NewEpisodes_Season".localized) · \(count)"
    } else if announced.count == 1 {
      let name = Self.episodeName(first.episode, season: first.season, schedule: schedule)
      content.body = EpisodeText(season: first.season, number: first.episode.number,
                                 name: name, seasonCount: seasons.count, noun: details.episodeNoun).formatted(.long)
    } else {
      content.body = countLine
    }
    content.sound = .default
    content.threadIdentifier = "series-\(details.id)"
    content.categoryIdentifier = Self.category
    var info: [AnyHashable: Any] = [
      "mediaId": details.id, "before": start,
      "season": first.season, "episode": first.episode.number,
      "episodes": announced.map { [$0.season, $0.episode.number] },
    ]

    // What the expanded notification lays out (PiraticNotificationContent).
    let rows = announced.prefix(NewEpisodeCard.listLimit).map { entry in
      let listed = schedule.first { $0.seasonNumber == entry.season && $0.episodeNumber == entry.episode.number }
      let aired = Self.airDate(season: entry.season, episode: entry.episode.number,
                               schedule: schedule, calendar: calendar) ?? now
      return NewEpisodeCard.Episode(
        season: entry.season, episode: entry.episode.number,
        reference: EpisodeText(season: entry.season, number: entry.episode.number,
                               seasonCount: seasons.count, noun: details.episodeNoun).formatted(.long, language: language),
        name: EpisodeTitle.meaningful(Self.episodeName(entry.episode, season: entry.season, schedule: schedule),
                                      number: entry.episode.number),
        overview: listed?.overview.flatMap { $0.isEmpty ? nil : $0 },
        durationSeconds: entry.episode.duration,
        aired: aired,
        airedText: ReleaseDayText(aired).formatted(language: language),
        still: listed?.still ?? URL(string: entry.episode.thumbnail),
        link: TopShelfLink.episode(details.id, season: entry.season, episode: entry.episode.number).url)
    }
    let hidden = announced.count - rows.count
    var card = NewEpisodeCard(
      mediaId: details.id,
      header: announced.count == 1 ? "NewEpisodes_One".localized(details.episodeNoun) : countLine,
      series: details.localizedTitle,
      poster: Self.seriesPosterURL(details), episodes: Array(rows),
      more: hidden > 0 ? String(format: "NewEpisodes_More".localized, hidden) : nil,
      today: HistoryDayText(now).formatted(language: language),
      yesterday: HistoryDayText(now.addingTimeInterval(-86_400)).formatted(language: language),
      play: "NewEpisodes_Watch".localized,
      language: language.rawValue)
    var seasonCounts = Dictionary(seasons.map { ($0.number, $0.episodes.count) }, uniquingKeysWith: max)
    for season in calendar?.seasonSummaries ?? [] {
      seasonCounts[season.seasonNumber] = max(seasonCounts[season.seasonNumber] ?? 0, season.episodeCount ?? 0)
    }
    card.titleSeed = .init(cardData: try? JSONEncoder().encode(MediaCard(details)), overview: details.plot,
                           countries: details.countries.map(\.title), seasonCounts: seasonCounts)
    info[NewEpisodeCard.userInfoKey] = card.data
    content.userInfo = info
    // The series' poster, as Podcasts shows a show's artwork: the thumbnail on the right
    // of the banner, and the picture in the expanded card's corner.
    if let poster = card.poster,
       let attachment = await Self.attachment(from: poster, id: "\(details.id)-\(announced.count)") {
      content.attachments = [attachment]
    }
    guard !Task.isCancelled else { return before }
    center.removeDeliveredNotifications(withIdentifiers: [identifier])
    let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    do {
      try await center.add(request)
      didPost(keys, now: now)
      Logger.app.info("[NEW EPISODES] \(details.id): \(announced.count) new from S\(first.season)E\(first.episode.number)")
    } catch {
      Logger.app.error("[NEW EPISODES] post failed: \(error.localizedDescription)")
      return before
    }
    return through
#else
    return before
#endif
  }

  /// A series followed without an account moved past `after`, up to `through` (TMDB's
  /// numbering): the same notification as a kino.pub series', from TMDB's episode list.
  /// No Watch or Download — the rows do not play, the tap opens the title page.
  func announceLocal(_ follow: LocalFollow, after before: (season: Int, episode: Int),
                     through last: EpisodeRef, metadata: TitleMetadata) async -> EpisodeSchedule? {
#if canImport(UserNotifications) && !os(tvOS)
    guard let identity = LocalFollowCheck.identity(of: follow) else { return nil }
    let now = Date()
    let calendar = SubscriptionCalendar.shared.answer(for: follow.itemID)
    let seasons = Set(max(before.season, 1)...max(last.seasonNumber, 1))
    var listed = await Self.schedule(for: identity, seasons: seasons)
    if !listed.contains(where: { $0.seasonNumber == last.seasonNumber && $0.episodeNumber == last.episodeNumber }) {
      var entry = EpisodeSchedule(episodeNumber: last.episodeNumber, seasonNumber: last.seasonNumber,
                                  name: last.name, airDate: last.airDate)
      entry.hasAirTime = last.hasAirTime
      listed.append(entry)
    }
    let fresh = listed
      .filter { ($0.seasonNumber, $0.episodeNumber) > (before.season, before.episode)
        && ($0.seasonNumber, $0.episodeNumber) <= (last.seasonNumber, last.episodeNumber) }
      .sorted { ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber) }
      .prefix { entry in
        let date = Self.airDate(season: entry.seasonNumber, episode: entry.episodeNumber,
                                schedule: listed, calendar: calendar)
        let isLatest = entry.seasonNumber == last.seasonNumber && entry.episodeNumber == last.episodeNumber
        return (date ?? (isLatest ? last.airDate : nil)).map { $0 <= now } ?? true
      }
    guard let confirmed = fresh.last else { return nil }
    let poster = CoverArtwork.editedURL(
      follow.posterRoute(images: AppContext.shared.metadataService.images).flatMap(URL.init(string:)),
      titleID: follow.itemID)
    let openingCard = MediaCard(id: follow.itemID, posterURL: poster?.absoluteString ?? "",
                                title: follow.title, isSeries: true, year: follow.year ?? calendar?.year)
    let dated = fresh.map { entry in
      var entry = entry
      entry.airDate = Self.airDate(season: entry.seasonNumber, episode: entry.episodeNumber,
                                  schedule: listed, calendar: calendar) ?? now
      return entry
    }
    let sent = await postAvailability(dated, openingCard: openingCard, metadata: metadata,
                                      listed: listed, afterSeason: before.season)
    return sent ? confirmed : nil
#else
    return nil
#endif
  }

  /// A playable episode from a connected source, or a release from the local calendar.
  func postAvailability(_ fresh: [EpisodeSchedule], openingCard: MediaCard, metadata: TitleMetadata = TitleMetadata(),
                        listed: [EpisodeSchedule], afterSeason: Int, soapToken: String? = nil) async -> Bool {
#if canImport(UserNotifications) && !os(tvOS)
    let id = openingCard.itemID
    let aliases = Soap4meFollowCheck.aliases(for: id)
    let episodes = fresh.filter { entry in
      !episodeKeys(ids: aliases, season: entry.seasonNumber, episode: entry.episodeNumber)
        .contains { sent[$0] != nil }
    }
    guard let first = episodes.first else { return true }
    let keys = Set(episodes.flatMap { episodeKeys(ids: aliases, season: $0.seasonNumber, episode: $0.episodeNumber) })
    guard posting.isDisjoint(with: keys) else { return false }
    posting.formUnion(keys)
    defer { posting.subtract(keys) }

    let now = Date()
    let language = MediaLanguage.current
    let calendar = SubscriptionCalendar.shared.answer(for: id)
    let seasonCount = max(metadata.numberOfSeasons ?? 0, listed.map(\.seasonNumber).max() ?? 0, 1)
    let opens = first.seasonNumber > afterSeason && afterSeason > 0
    let content = UNMutableNotificationContent()
    content.title = openingCard.title
    if soapToken != nil {
      content.subtitle = String(format: "NewEpisodes_AvailableOn".localized, "soap4.me")
    }
    let count = NewEpisodesCountText(episodes.count, noun: openingCard.episodeNoun)?.formatted() ?? ""
    let countLine = count.prefix(1).uppercased() + count.dropFirst()
    if opens {
      content.body = episodes.count == 1
        ? "NewEpisodes_Season".localized
        : "\("NewEpisodes_Season".localized) · \(count)"
    } else if episodes.count == 1 {
      content.body = EpisodeText(season: first.seasonNumber, number: first.episodeNumber,
                                 name: EpisodeTitle.meaningful(first.name),
                                 seasonCount: seasonCount, noun: openingCard.episodeNoun).formatted(.long)
    } else {
      content.body = countLine
    }
    content.sound = .default
    content.threadIdentifier = "series-\(id)"
    content.categoryIdentifier = Self.localCategory
    let rows = episodes.prefix(NewEpisodeCard.listLimit).map { entry in
      let aired = entry.airDate ?? now
      return NewEpisodeCard.Episode(
        season: entry.seasonNumber, episode: entry.episodeNumber,
        reference: EpisodeText(season: entry.seasonNumber, number: entry.episodeNumber,
                               seasonCount: seasonCount, noun: openingCard.episodeNoun)
          .formatted(.long, language: language),
        name: EpisodeTitle.meaningful(entry.name, number: entry.episodeNumber),
        overview: entry.overview, durationSeconds: (entry.runtime ?? 0) * 60,
        aired: aired, airedText: ReleaseDayText(aired).formatted(language: language),
        still: entry.still, link: nil)
    }
    let hidden = episodes.count - rows.count
    let poster = openingCard.coverURL.isEmpty ? nil : URL(string: openingCard.coverURL)
    var card = NewEpisodeCard(
      mediaId: id,
      header: episodes.count == 1 ? "NewEpisodes_One".localized(openingCard.episodeNoun) : countLine,
      series: openingCard.title,
      poster: poster, episodes: rows,
      more: hidden > 0 ? String(format: "NewEpisodes_More".localized, hidden) : nil,
      today: HistoryDayText(now).formatted(language: language),
      yesterday: HistoryDayText(now.addingTimeInterval(-86_400)).formatted(language: language),
      play: "NewEpisodes_Watch".localized, language: language.rawValue)
    let seasonsKnown = (calendar?.seasonSummaries ?? []) + metadata.seasonSummaries
    var counts = Dictionary(seasonsKnown.map { ($0.seasonNumber, $0.episodeCount ?? 0) }, uniquingKeysWith: max)
    for (number, entries) in Dictionary(grouping: listed, by: \.seasonNumber) {
      counts[number] = max(counts[number] ?? 0, entries.map(\.episodeNumber).max() ?? 0)
    }
    card.titleSeed = .init(cardData: try? JSONEncoder().encode(openingCard), overview: metadata.overview,
                           countries: [], countryCodes: metadata.productionCountries,
                           age: metadata.ageRating, status: metadata.status, seasonCounts: counts,
                           soap4meID: metadata.soap4meID)
    var info: [AnyHashable: Any] = [
      "mediaId": id, "local": true, "season": first.seasonNumber, "episode": first.episodeNumber,
    ]
    info[NewEpisodeCard.userInfoKey] = card.data
    content.userInfo = info
    if let poster, let attachment = await Self.attachment(from: poster, id: "\(id)-\(episodes.count)") {
      content.attachments = [attachment]
    }
    guard !Task.isCancelled,
          soapToken.map(Soap4meFollowCheck.consentStillApplies(token:)) != false else { return false }
    do {
      try await UNUserNotificationCenter.current()
        .add(UNNotificationRequest(identifier: "new-episodes-\(id)", content: content, trigger: nil))
      didPost(keys, now: now)
      return true
    } catch {
      Logger.app.error("[NEW EPISODES] post failed: \(error.localizedDescription)")
      return false
    }
#else
    return false
#endif
  }

#if !os(tvOS)
  /// A followed person or studio has something out: one notification for all of it, its tap
  /// opens the latest title's page.
  func announce(_ topic: TopicFollow, releases: [TopicFollowCheck.Release]) async {
    guard let latest = releases.first, let tmdbID = latest.tmdbID else { return }
    let itemID = ExternalTitle(tmdbID: tmdbID, isSeries: latest.isSeries).itemID
    let content = UNMutableNotificationContent()
    content.title = topic.name
    content.body = TopicFollowCheck.message(releases)
    content.sound = .default
    content.threadIdentifier = "topic-\(topic.id)"
    content.userInfo = ["mediaId": itemID, "local": true]
    if let poster = CoverArtwork.workerPosterURL(tmdb: latest.key, titleID: itemID).flatMap(URL.init(string:)),
      let attachment = await Self.attachment(from: poster, id: "topic-\(itemID)") {
      content.attachments = [attachment]
    }
    do {
      try await UNUserNotificationCenter.current()
        .add(UNNotificationRequest(identifier: "topic-\(topic.id)-\(latest.key)", content: content, trigger: nil))
      Logger.app.info("[TOPICS] \(topic.id): \(releases.count) new")
    } catch {
      Logger.app.error("[TOPICS] post failed: \(error.localizedDescription)")
    }
  }
#endif

  /// The episode's name in the app's language. A fresh episode often comes from kino.pub
  /// with only its English name («How to Tell If You Are a Demigod», Sasha 2026-12-01);
  /// in Russian, TMDB's Russian name takes its place when TMDB has one.
  private static func episodeName(_ episode: Episode, season: Int, schedule: [EpisodeSchedule]) -> String? {
    let supplied = episode.displayName
    guard MediaLanguage.current == .ru, !(supplied?.containsCyrillic ?? false) else { return supplied }
    let russian = EpisodeTitle.meaningful(
      schedule.first(where: { $0.seasonNumber == season && $0.episodeNumber == episode.number })?.name,
      number: episode.number)
    return russian?.containsCyrillic == true ? russian : supplied
  }

  /// The same episode schedule the title page uses, in the app's language.
  private static func schedule(for identity: MediaIdentity, seasons: Set<Int>) async -> [EpisodeSchedule] {
    var all: [EpisodeSchedule] = []
    for season in seasons.sorted() {
      all += await AppContext.shared.metadataService.schedule(for: identity, season: season)
    }
    return all
  }

  /// Prefer an exact premiere instant to a day alone. A day from the calendar uses the
  /// viewer's calendar, just as the calendar row does.
  static func airDate(season: Int, episode: Int, schedule: [EpisodeSchedule],
                      calendar: CatalogTitlesClient.CalendarAnswer?) -> Date? {
    let listed = schedule.first { $0.seasonNumber == season && $0.episodeNumber == episode }
    let known = calendar?.episodes.first { $0.season == season && $0.episode == episode }
    if let listed, listed.hasAirTime, let date = listed.airDate { return date }
    if let stamp = known?.airStamp, let date = try? Date(stamp, strategy: .iso8601) { return date }
    return known?.day() ?? listed?.airDate
  }

  /// The title's poster as every poster card asks for it.
  private static func seriesPosterURL(_ item: MediaItem) -> URL? {
    item.posterLadder.first
  }

#if canImport(UserNotifications) && !os(tvOS)
  /// The picture re-encoded as JPEG (the worker may answer WebP, which a notification
  /// attachment does not take), saved where the notification can take it (it moves the file).
  private static func attachment(from url: URL, id: String) async -> UNNotificationAttachment? {
    do {
      let (data, response) = try await URLSession.shared.data(from: url)
      guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
      let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("new-episodes-\(id)-\(UUID().uuidString)").appendingPathExtension("jpg")
      guard let destination = CGImageDestinationCreateWithURL(
        file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
      CGImageDestinationAddImage(destination, image,
                                 [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
      guard CGImageDestinationFinalize(destination) else { return nil }
      return try UNNotificationAttachment(identifier: id, url: file,
                                          options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.jpeg.identifier])
    } catch {
      return nil
    }
  }

  /// Watch / Open / Download on a new-episode notification, with their symbols, as
  /// Podcasts offers Play and Open in Podcasts.
  static func registerCategory() {
    // Only Sendable values cross into the completion handler, which runs off the main
    // actor; the category itself is built there.
    let identifier = category
    let localIdentifier = localCategory
    let watch = (id: watchAction, title: "NewEpisodes_Watch".localized)
    // Worded as a poster's menu words it (Sasha 2026-12-16), not «Открыть в Piratic».
    let open = (id: openAction, title: "Go to Show".localized)
    let download = FeatureFlags.downloadsEnabled
      ? (id: downloadAction, title: "NewEpisodes_Download".localized) : nil
    UNUserNotificationCenter.current().getNotificationCategories { existing in
      var actions = [
        UNNotificationAction(identifier: watch.id, title: watch.title, options: [.foreground],
                             icon: UNNotificationActionIcon(systemImageName: "play")),
        UNNotificationAction(identifier: open.id, title: open.title, options: [.foreground],
                             icon: UNNotificationActionIcon(systemImageName: "info")),
      ]
      if let download {
        actions.append(UNNotificationAction(identifier: download.id, title: download.title, options: [],
                                            icon: UNNotificationActionIcon(systemImageName: "arrow.down.to.line")))
      }
      var all = existing.filter { $0.identifier != identifier && $0.identifier != localIdentifier }
      all.insert(UNNotificationCategory(identifier: identifier, actions: actions,
                                        intentIdentifiers: [], options: []))
      all.insert(UNNotificationCategory(
        identifier: localIdentifier,
        actions: [UNNotificationAction(identifier: open.id, title: open.title, options: [.foreground],
                                       icon: UNNotificationActionIcon(systemImageName: "info"))],
        intentIdentifiers: [], options: []))
      UNUserNotificationCenter.current().setNotificationCategories(all)
    }
  }
#endif

  // MARK: - Download from a notification

  /// Downloads the episodes a notification announced, by their numbers — Download on the
  /// notification. A shortage of space comes back as a notification, since there is no
  /// page to show it on.
  func downloadEpisodes(mediaId: Int, _ numbers: [(season: Int, episode: Int)]) async {
#if !os(tvOS)
    let service = AppContext.shared.contentService
    guard var item = try? await service.fetchDetails(for: "\(mediaId)", excludeLinks: true).item else { return }
    item.stampSeasons()
    let seasons: [Season] = (item.seasons ?? []).compactMap { season in
      let wanted = Set(numbers.filter { $0.season == season.number }.map(\.episode))
      let episodes = season.episodes.filter { wanted.contains($0.number) }
      guard !episodes.isEmpty else { return nil }
      var picked = Season(id: season.id, title: season.title, number: season.number,
                          watching: season.watching, episodes: episodes)
      picked.mediaId = season.mediaId
      return picked
    }
    guard !seasons.isEmpty else { return }
    let outcome = await AppContext.shared.seasonDownloadManager.downloadSeasons(
      mediaId: mediaId, seriesTitle: item.localizedTitle, seasons: seasons,
      quality: nil, using: service, title: item)
    if case .notEnoughSpace(let shortage) = outcome {
      Self.postShortage(shortage, title: item.localizedTitle)
    }
#endif
  }

  /// Hands the new episodes to the season downloader, grouped by season.
  private func autoDownload(_ episodes: [(season: Int, episode: Episode)], of title: MediaItem) async {
#if !os(tvOS)
    guard FeatureFlags.downloadsEnabled, !episodes.isEmpty else { return }
    var item = title
    let id = item.id
    guard await AutoDownloads.networkAllows() else {
      Logger.app.info("[NEW EPISODES] auto-download of \(id) waits: network not allowed")
      return
    }
    item.stampSeasons()
    // «Хранить N последних»: more than N new at once — only the latest N come.
    var episodes = episodes
    if let keep = NewEpisodesKeep.current.count, episodes.count > keep {
      episodes = Array(episodes.sorted { ($0.season, $0.episode.number) > ($1.season, $1.episode.number) }.prefix(keep))
    }
    let seasons: [Season] = (item.seasons ?? []).compactMap { season in
      let wanted = Set(episodes.filter { $0.season == season.number }.map(\.episode.number))
      guard !wanted.isEmpty else { return nil }
      var picked = Season(id: season.id, title: season.title, number: season.number,
                          watching: season.watching,
                          episodes: season.episodes.filter { wanted.contains($0.number) })
      picked.mediaId = season.mediaId
      return picked
    }
    let outcome = await AppContext.shared.seasonDownloadManager.downloadSeasons(
      mediaId: item.id, seriesTitle: item.localizedTitle, seasons: seasons,
      quality: nil, using: AppContext.shared.contentService, title: item, origin: .newEpisodes)
    switch outcome {
    case .queued(let count):
      Logger.app.info("[NEW EPISODES] auto-download of \(id): \(count) queued")
    case .notEnoughSpace(let shortage):
      Self.postShortage(shortage, title: item.localizedTitle)
    }
#endif
  }

  static func postShortage(_ shortage: DownloadSpaceShortage, title: String) {
#if canImport(UserNotifications) && !os(tvOS)
    let content = UNMutableNotificationContent()
    content.title = "Downloads_NoSpaceTitle".localized
    content.subtitle = title
    content.body = shortage.message
    content.sound = .default
    UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: "no-space-\(shortage.id)", content: content, trigger: nil))
#endif
  }
}

extension NewEpisodeCard {
  /// Read before opening the title, including on a cold notification launch.
  func openingCard() -> MediaCard? {
    guard let titleSeed, let data = titleSeed.cardData,
          var card = try? JSONDecoder().decode(MediaCard.self, from: data),
          card.itemID == mediaId else { return nil }
    card.listFacts = MediaCardListFacts { facts in
      facts.overview = titleSeed.overview
      facts.countries = titleSeed.countries
      facts.countryCodes = titleSeed.countryCodes
      facts.ageRating = titleSeed.age
      facts.seriesStatus = titleSeed.status
      facts.soap4meID = titleSeed.soap4meID
      facts.tmdbID = ExternalTitle(itemID: mediaId)?.tmdbID
      facts.seasonSummaries = titleSeed.seasonCounts.keys.sorted().compactMap { number in
        guard number > 0 else { return nil }
        let count = titleSeed.seasonCounts[number] ?? 0
        return SeasonSummary(seasonNumber: number, episodeCount: count > 0 ? count : nil)
      }
      facts.seasons = facts.seasonSummaries.isEmpty ? nil : facts.seasonSummaries.count
      let episodeCount = facts.seasonSummaries.reduce(0) { $0 + ($1.episodeCount ?? 0) }
      facts.episodes = episodeCount > 0 ? episodeCount : nil
      facts.featuredEpisodes = episodes.map { row in
        EpisodeSchedule(episodeNumber: row.episode, seasonNumber: row.season, name: row.name,
                        overview: row.overview, airDate: row.aired, still: row.still)
      }
    }
    return card
  }
}

// MARK: - Taps

/// A tap can launch the app, so hold the destination until the library shell takes it.
@MainActor
@Observable
final class NotificationRoute {
  static let shared = NotificationRoute()
  enum Destination: Equatable {
    case media(TopShelfLink, openingCard: MediaCard?)
    case downloads
  }

  var pending: Destination?
}

#if canImport(UserNotifications) && !os(tvOS)
/// The app's one notification delegate: banners while the app is open, a new-episode
/// tap opens its title, Download starts it, and download notifications open Downloads.
final class AppNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
  static let shared = AppNotificationDelegate()

  @MainActor
  static func install() {
    UNUserNotificationCenter.current().delegate = shared
    NewEpisodesNotifier.registerCategory()
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter,
                              willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .list, .sound])
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter,
                              didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    let info = response.notification.request.content.userInfo
    let mediaId = info["mediaId"] as? Int
    // Every announced episode; a notification from before 2026-12-01 names only its first.
    let listed: [(season: Int, episode: Int)] = (info["episodes"] as? [[Int]] ?? []).compactMap { pair in
      pair.count == 2 ? (season: pair[0], episode: pair[1]) : nil
    }
    let episodes: [(season: Int, episode: Int)]
    if listed.isEmpty, let season = info["season"] as? Int, let episode = info["episode"] as? Int {
      episodes = [(season: season, episode: episode)]
    } else {
      episodes = listed
    }
    let action = response.actionIdentifier
    guard action != UNNotificationDismissActionIdentifier else {
      completionHandler()
      return
    }
    let card = NewEpisodeCard(userInfo: info)
    Task { @MainActor in
      if let mediaId {
        if action == NewEpisodesNotifier.downloadAction, !episodes.isEmpty {
#if os(iOS) || os(visionOS)
          // Launched in the background for the button: a few seconds to queue it.
          let work = BackgroundWork("New episode download")
          await NewEpisodesNotifier.shared.downloadEpisodes(mediaId: mediaId, episodes)
          work.end()
#else
          await NewEpisodesNotifier.shared.downloadEpisodes(mediaId: mediaId, episodes)
#endif
        } else if action == NewEpisodesNotifier.watchAction, let first = episodes.first {
          // Watch plays the first episode it announced, as Podcasts' Play does.
          NotificationRoute.shared.pending = .media(
            .episode(mediaId, season: first.season, episode: first.episode), openingCard: card?.openingCard())
        } else {
          NotificationRoute.shared.pending = .media(.title(mediaId), openingCard: card?.openingCard())
        }
      } else if action == UNNotificationDefaultActionIdentifier {
        NotificationRoute.shared.pending = .downloads
      }
    }
    completionHandler()
  }
}
#endif

// MARK: - Background refresh

/// Looks at the followed list now and then while the app is not in front: iOS's
/// `BGAppRefreshTask` (the system picks the moment, usually a few times a day), and on
/// the Mac `NSBackgroundActivityScheduler` while the app runs.
///
/// A few times a day, not hourly (2026-12-03, after the kino.pub ban): an account asking
/// for its followed list every hour around the clock reads as a script, not a person.
/// Nothing is asked without a kino.pub session.
@MainActor
enum NewEpisodesBackgroundRefresh {
  static let identifier = "com.soda.kinopub.newEpisodes"
  /// The least time between two background looks, on every platform.
  static let minimumInterval: TimeInterval = 5 * 60 * 60
  private static let lastRunKey = "newEpisodes.background.lastRun"

#if os(macOS)
  private static var scheduler: NSBackgroundActivityScheduler?
#endif

  /// At launch, before the first scene.
  static func register() {
#if os(iOS) || os(visionOS)
    BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
      MainActor.assumeIsolated { handle(task) }
    }
#elseif os(macOS)
    let activity = NSBackgroundActivityScheduler(identifier: identifier)
    activity.repeats = true
    activity.interval = minimumInterval
    activity.tolerance = 60 * 60
    activity.qualityOfService = .utility
    activity.schedule { completion in
      Task { @MainActor in
        await refresh()
        completion(.finished)
      }
    }
    scheduler = activity
#endif
  }

  /// Asks for the next run, `minimumInterval` away at least — when the app goes to the
  /// background.
  static func schedule() {
#if os(iOS) || os(visionOS)
    let request = BGAppRefreshTaskRequest(identifier: identifier)
    let interval = Soap4meAccount.shared.session?.syncFollows == true ? LocalFollowCheck.interval : minimumInterval
    // Automatic Downloads may have a series whose hour of quiet ends sooner, and a download
    // that broke off its next attempt.
    let next = [AutoContinueDownloads.nextRun(), AppContext.shared.hlsDownloadManager.nextRetry]
      .compactMap { $0 }.min().map { max(60, $0.timeIntervalSinceNow) } ?? interval
    request.earliestBeginDate = Date(timeIntervalSinceNow: min(interval, next))
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      Logger.app.debug("[NEW EPISODES] background refresh not scheduled: \(error.localizedDescription)")
    }
#endif
  }

  /// What the system gives the app time for: new episodes, and Automatic Downloads of
  /// Continue Watching. The latter used to start only as Home loaded, so nothing was ever
  /// fetched until the app was opened (Sasha, 2027-01-01).
  static func refresh() async {
    async let downloads: Void = AutoContinueDownloads.runInBackground()
    async let retries: Void = AppContext.shared.hlsDownloadManager.launchDue()
    await checkFollowed()
    await downloads
    await retries
  }

  /// The followed list, fetched fresh — its observers post what is new.
  private static func checkFollowed() async {
    await Soap4meFollowCheck.run()
    // Series followed without an account: TMDB through the worker, no kino.pub session.
    if NewEpisodesNotifier.isEnabled {
      await LocalFollowCheck.run()
#if !os(tvOS)
      await TopicFollowCheck.run()
#endif
    }
    // New episodes download with their notifications off too.
    guard NewEpisodesNotifier.isEnabled || !AutoDownloads.shared.series.isEmpty,
          (AppContext.shared.accessTokenService.token() as AccessToken?) != nil else { return }
    // The system may run the task early or twice in a row (a relaunch reschedules it).
    let defaults = UserDefaults.standard
    if let last = defaults.object(forKey: lastRunKey) as? Date,
       Date().timeIntervalSince(last) < minimumInterval - 30 * 60 { return }
    defaults.set(Date(), forKey: lastRunKey)
    _ = try? await WatchingListCache.shared.automaticCheck(
      .serials(subscribed: true), using: AppContext.shared.contentService)
    await NewEpisodesNotifier.shared.finishAnnouncing()
#if os(iOS) || os(macOS)
    // The system may suspend the app right after: not in a second.
    WidgetPublisher.update()
#endif
  }

#if os(iOS) || os(visionOS)
  private static func handle(_ task: BGTask) {
    schedule()
    let work = Task { @MainActor in
      await refresh()
      task.setTaskCompleted(success: !Task.isCancelled)
    }
    task.expirationHandler = { work.cancel() }
  }
#endif
}

// MARK: - Auto-download

/// «Скачивать новые серии» on a series' Download menu (Sasha, 2026-11-29): a new episode
/// of that series is downloaded as soon as the followed list shows it — the same check
/// that posts the notification — through the free-space check. Wi‑Fi only by default.
@MainActor
@Observable
final class AutoDownloads {
  static let shared = AutoDownloads()

  private static let seriesKey = "downloads.autoNewEpisodes"
  static let wifiOnlyKey = "downloads.autoNewEpisodes.wifiOnly"

  static var wifiOnly: Bool {
    UserDefaults.standard.object(forKey: wifiOnlyKey) as? Bool ?? true
  }

  private(set) var series: Set<Int> {
    didSet { UserDefaults.standard.set(Array(series), forKey: Self.seriesKey) }
  }

  private init() {
    series = Set(UserDefaults.standard.array(forKey: Self.seriesKey) as? [Int] ?? [])
  }

  func isOn(_ id: Int) -> Bool { series.contains(id) }

  func set(_ id: Int, _ on: Bool) {
    if on { series.insert(id) } else { series.remove(id) }
    // A new episode downloaded on its own is announced — ask now, in context.
    if on { NotificationPermission.shared.requestInContext() }
  }

  func binding(for id: Int) -> Binding<Bool> {
    Binding(get: { self.isOn(id) }, set: { self.set(id, $0) })
  }

  /// True when the network may carry an automatic download now: not cellular or a
  /// personal hotspot when Wi‑Fi only is on, and not Low Data Mode ever.
  static func networkAllows() async -> Bool {
    let path = await withCheckedContinuation { (done: CheckedContinuation<NWPath, Never>) in
      let monitor = NWPathMonitor()
      monitor.pathUpdateHandler = { path in
        monitor.cancel()
        done.resume(returning: path)
      }
      monitor.start(queue: DispatchQueue(label: "piratic.autodownload.path"))
    }
    guard path.status == .satisfied, !path.isConstrained else { return false }
    return !(wifiOnly && path.isExpensive)
  }
}

private extension String {
  var containsCyrillic: Bool {
    unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
  }
}
