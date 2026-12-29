//
//  NewEpisodeCard.swift
//  Piratic · PiraticNotificationContent
//
//  What an expanded new-episode notification shows (Sasha 2026-12-13: «как в Подкастах»):
//  the app writes it into the notification, already worded in its own formatters, and
//  the content extension only lays it out. Compiled into both targets.
//

import Foundation

struct NewEpisodeCard: Codable, Hashable, Sendable {
  struct Episode: Codable, Hashable, Sendable {
    var season: Int
    var episode: Int
    /// «2 сезон, 3 серия».
    var reference: String
    /// The episode's own name, in the app's language when there is one.
    var name: String?
    var overview: String?
    /// Its length, for the time chip on the still.
    var durationSeconds: Int
    /// The day it aired (TMDB), else when the app first saw it.
    var aired: Date?
    /// The same day spelled out, for anything older than yesterday: «11 декабря 2026».
    var airedText: String?
    var still: URL?
    /// `piratic://play/<id>/<season>/<episode>`: its play button opens the app on it.
    var link: URL?
  }

  var mediaId: Int
  /// «Новая серия» / «3 новые серии».
  var header: String
  var series: String
  var poster: URL?
  var episodes: [Episode]
  /// «и ещё 4» under the list, when more came out than it shows.
  var more: String?
  /// «Сегодня», «Вчера», «Смотреть» in the app's language.
  var today: String
  var yesterday: String
  var play: String
  /// The app's language («ru» / «en»), which may not be the system's: the extension's
  /// own formatters (the still's time chip) speak it too. Nil from an older app.
  var language: String?

  /// Encoded app card and the facts its ordinary disk representation omits.
  /// The content extension only needs the presentation fields above.
  struct TitleSeed: Codable, Hashable, Sendable {
    let cardData: Data?
    var overview: String?
    var countries: [String]
    var countryCodes: [String]
    var age: String?
    var status: String?
    var seasonCounts: [Int: Int]
    var soap4meID: Int?

    init(cardData: Data?, overview: String?, countries: [String], countryCodes: [String] = [],
         age: String? = nil, status: String? = nil, seasonCounts: [Int: Int], soap4meID: Int? = nil) {
      self.cardData = cardData
      self.overview = overview
      self.countries = countries
      self.countryCodes = countryCodes
      self.age = age
      self.status = status
      self.seasonCounts = seasonCounts
      self.soap4meID = soap4meID
    }
  }

  var titleSeed: TitleSeed?

  static let userInfoKey = "card"
  /// The most episodes the list shows; the rest are counted in `more`.
  static let listLimit = 6

  var data: Data? { try? JSONEncoder().encode(self) }

  init(mediaId: Int, header: String, series: String, poster: URL?, episodes: [Episode],
       more: String?, today: String, yesterday: String, play: String, language: String?) {
    self.mediaId = mediaId
    self.header = header
    self.series = series
    self.poster = poster
    self.episodes = episodes
    self.more = more
    self.today = today
    self.yesterday = yesterday
    self.play = play
    self.language = language
  }

  init?(userInfo: [AnyHashable: Any]) {
    // Data as the app posts it; a JSON string as a test push (`simctl push`) can carry it.
    let raw = userInfo[Self.userInfoKey]
    guard let data = raw as? Data ?? (raw as? String)?.data(using: .utf8),
          let card = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
    self = card
  }

  /// «Сегодня», «Вчера», else the day spelled out — worked out when the card is opened,
  /// not when the notification was posted.
  func day(of episode: Episode, now: Date = Date(), calendar: Calendar = .current) -> String? {
    guard let aired = episode.aired else { return episode.airedText }
    if calendar.isDate(aired, inSameDayAs: now) { return today }
    if let before = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(aired, inSameDayAs: before) { return yesterday }
    return episode.airedText
  }
}
