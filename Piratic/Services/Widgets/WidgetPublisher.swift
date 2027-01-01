//
//  WidgetPublisher.swift
//  Piratic
//

#if os(iOS) || os(macOS)
import Foundation
import OSLog
import PiraticKit
import PiraticLogging
import PiraticMedia
import PiraticUI
import WidgetKit

/// Hands the widgets (`WidgetFeed`) what the app shows: Continue Watching as painted on Home
/// and the followed series as «Подписки» lists them. Asks nothing of anyone: it reads what
/// the app already has, and an unchanged feed writes nothing and wakes no widget.
@MainActor
enum WidgetPublisher {
  /// The largest widget holds four; the series still to come need room beside those out.
  private static let titles = 4
  private static let series = 24

  private static var pending: Task<Void, Never>?
  private static var last: WidgetFeed?

  /// A test copy must not put its empty lists on the viewer's desktop, a unit test neither.
  private static let isHeld = BackgroundCopy.isOn
    || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

  /// Something a widget shows may have changed. Several changes at once write once.
  static func setNeedsUpdate() {
    guard !isHeld, pending == nil else { return }
    pending = Task {
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled else { return }
      pending = nil
      update()
    }
  }

  /// Now: before the app is suspended.
  static func update() {
    pending?.cancel()
    pending = nil
    guard !isHeld else { return }
#if DEBUG
    if UserDefaults.standard.bool(forKey: "PIRATICWidgetFixture") { return write(fixture) }
#endif
    // Progress moves every few seconds in the player; Home repaints once it closes.
    guard PlaybackSession.shared.currentManager == nil else { return }
    write(current())
  }

  /// Signed out or another account: none of the last one's titles stay on the Home Screen.
  static func clear() {
    guard !isHeld else { return }
    pending?.cancel()
    pending = nil
    write(WidgetFeed(language: MediaLanguage.current.rawValue))
  }

  private static func current() -> WidgetFeed {
    let context = AppContext.shared
    let watching = HomeCatalog.paintedContinueWatchingCards(store: context.contentStore,
                                                            localProgressStore: context.localProgressStore)
    // The list as last fetched, a background look included; before that, the covers on disk.
    // Without an account, what it left behind (`SubscriptionCalendar.listed`).
    let fetched = KinoPubKeptLibrary.shared.isSignedOut ? nil : WatchingListCache.shared.lastFollowed
    let followed = fetched.map { $0.map(WatchlistView.card(for:)) } ?? SubscriptionCalendar.listed
    return WidgetFeed(
      language: MediaLanguage.current.rawValue,
      continueWatching: watching.prefix(titles).map { card in
        WidgetFeed.Title(itemID: card.itemID, title: card.title, detail: card.overlayLabel,
                         picture: URL(string: card.landscapeArtworkURL ?? card.backdropImageURL),
                         progress: card.progress,
                         link: (card.primaryAction == .play ? TopShelfLink.play(card.itemID) : .title(card.itemID)).url)
      },
      newEpisodes: Array(SubscriptionCalendar.shared.widgetSeries(followed, images: context.metadataService.images)
        .prefix(series)))
  }

  private static func write(_ feed: WidgetFeed) {
    let old = last ?? WidgetFeed.load()
    guard feed != old else {
      last = feed
      return
    }
    guard feed.save() else { return }
    last = feed
    Logger.app.debug("Widgets: wrote \(feed.continueWatching.count) to continue, \(feed.newEpisodes.count) series")
    if feed.continueWatching != old?.continueWatching {
      WidgetCenter.shared.reloadTimelines(ofKind: WidgetFeed.continueKind)
    }
    if feed.newEpisodes != old?.newEpisodes || feed.language != old?.language {
      WidgetCenter.shared.reloadTimelines(ofKind: WidgetFeed.newEpisodesKind)
    }
  }

#if DEBUG
  /// `-PIRATICWidgetFixture YES`: known titles with the worker's own covers, for a look at the
  /// widgets on a simulator nobody is signed in on.
  private static var fixture: WidgetFeed {
    let images = AppContext.shared.metadataService.images
    let now = Date()
    func name(_ ru: String, _ en: String) -> String { MediaLanguage.current == .ru ? ru : en }
    func id(_ tmdb: String) -> Int { Int(tmdb.split(separator: "/").last ?? "") ?? 0 }
    func title(_ tmdb: String, _ name: String, season: Int? = nil, episode: Int? = nil, progress: Double?) -> WidgetFeed.Title {
      WidgetFeed.Title(itemID: id(tmdb), title: name,
                       detail: episode.map { EpisodeText(season: season, number: $0).text(for: .continueWatchingCard) },
                       picture: images.url(.cover, tmdb: tmdb, width: 800, wideChain: true), progress: progress,
                       link: URL(string: "piratic://tmdb/\(tmdb)")!)
    }
    func series(_ tmdb: String, _ name: String, left: Int, days: Double, coming: [Date] = []) -> WidgetFeed.Series {
      WidgetFeed.Series(itemID: id(tmdb), title: name, poster: images.url(.poster, tmdb: tmdb, width: 400),
                        left: left, newest: now.addingTimeInterval(-86_400 * days), coming: coming,
                        link: URL(string: "piratic://tmdb/\(tmdb)")!)
    }
    return WidgetFeed(
      language: MediaLanguage.current.rawValue,
      continueWatching: [
        title("tv/95396", name("Разделение", "Severance"), season: 2, episode: 4, progress: 0.62),
        title("movie/693134", name("Дюна: Часть вторая", "Dune: Part Two"), progress: 0.3),
        title("tv/136315", name("Медведь", "The Bear"), season: 3, episode: 1, progress: nil),
        title("tv/106379", name("Фоллаут", "Fallout"), season: 1, episode: 6, progress: 0.85)
      ],
      newEpisodes: [
        series("tv/95396", name("Разделение", "Severance"), left: 1, days: 0),
        series("tv/94997", name("Дом Дракона", "House of the Dragon"), left: 2, days: 1),
        series("tv/106379", name("Фоллаут", "Fallout"), left: 7, days: 12),
        series("tv/136315", name("Медведь", "The Bear"), left: 21, days: 400)
      ])
  }
#endif
}
#endif
