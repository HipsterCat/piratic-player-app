//
//  WidgetFeed.swift
//  Piratic + PiraticWidgets
//

import Foundation

/// What the widgets show: «Продолжить» and the followed series with new episodes, as the app
/// last had them. The extension only reads it: it never signs in and never asks kino.pub, so
/// a widget says what the app says.
///
/// Compiled into both the app and the extension; the App Group is the only thing they share.
struct WidgetFeed: Codable, Equatable, Sendable {

  /// A Continue Watching card.
  struct Title: Codable, Equatable, Sendable {
    let itemID: Int
    let title: String
    /// The episode it goes on with, worded by the app; nil for a film.
    let detail: String?
    let picture: URL?
    /// 0…1 while it is in progress.
    let progress: Double?
    let link: URL
  }

  /// A followed series.
  struct Series: Codable, Equatable, Sendable {
    let itemID: Int
    let title: String
    let poster: URL?
    /// Episodes out and not watched when the feed was written.
    let left: Int
    /// When its newest episode came out, if known.
    let newest: Date?
    /// Episodes still to come that will count from these moments: only of the series the app
    /// counts by the calendar. Кинопаб's own count changes when it has the episode, not before.
    let coming: [Date]
    let link: URL
    /// A TV show: its episodes are «выпуски». Nil in a feed an older version wrote.
    var isShow: Bool?

    func left(at date: Date) -> Int { left + coming.count { $0 <= date } }
    func newest(at date: Date) -> Date? {
      (coming.filter { $0 <= date } + [newest].compactMap { $0 }).max()
    }
  }

  /// The app's language («ru» / «en»), which may not be the system's.
  var language: String?
  var continueWatching: [Title] = []
  var newEpisodes: [Series] = []

  /// The series with something to watch at `date`, the newest episode first, as «Подписки».
  func series(at date: Date) -> [Series] {
    let dated = newEpisodes.filter { $0.left(at: date) > 0 }.map { ($0, $0.newest(at: date)) }
    return dated.enumerated().sorted { first, second in
      switch (first.element.1, second.element.1) {
      case let (a?, b?) where a != b: return a > b
      case (_?, nil): return true
      case (nil, _?): return false
      default: return first.offset < second.offset
      }
    }
    .map(\.element.0)
  }

  /// When the new-episodes widget has to be drawn again without the app: a coming episode is
  /// out, or a day ends («Сегодня» becomes «Вчера»).
  func changes(after date: Date, calendar: Calendar = .current, limit: Int = 6) -> [Date] {
    let midnight = calendar.nextDate(after: date, matching: DateComponents(hour: 0), matchingPolicy: .nextTime)
    let moments = Set(newEpisodes.flatMap(\.coming) + [midnight].compactMap { $0 })
    return Array(moments.filter { $0 > date }.sorted().prefix(limit))
  }

  // MARK: - App Group

  static let appGroup = "group.com.soda.kinopub"
  static let continueKind = "piratic.continue"
  static let newEpisodesKind = "piratic.newEpisodes"

  /// Nil without the App Group (an unsigned build).
  static var folder: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
      .appending(path: "Library/Caches/Widgets", directoryHint: .isDirectory)
  }

  static func load(from folder: URL? = folder) -> WidgetFeed? {
    guard let file = folder?.appending(path: "feed.json"), let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(WidgetFeed.self, from: data)
  }

  /// False when nothing was written.
  @discardableResult
  func save(to folder: URL? = folder) -> Bool {
    guard let folder, let data = try? JSONEncoder().encode(self) else { return false }
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      // Readable on a locked phone: a widget is drawn there too.
#if os(iOS)
      try data.write(to: folder.appending(path: "feed.json"),
                     options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
#else
      try data.write(to: folder.appending(path: "feed.json"), options: .atomic)
#endif
      return true
    } catch {
      return false
    }
  }
}
