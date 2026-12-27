//
//  EPGProgram.swift
//  FeatureLiveTVCore
//
//  One programme on a live channel's schedule (EPG).
//

import Foundation
import KinoPubBackend

/// A broadcast on a channel: what it is called, when it starts and when it ends.
public struct EPGProgram: Hashable, Codable, Sendable {
  public let title: String
  public let start: Date
  public let stop: Date
  /// The programme's picture, when the guide has one (Yandex TV): a base URL that takes a
  /// size alias — `image(width:)`.
  public var image: URL?
  /// The guide says it is broadcast live (Yandex TV's own flag).
  public var live: Bool?
  /// What the programme is about, when the guide says (`desc`).
  public var summary: String?
  /// A finished picture URL, as an XMLTV `<icon src>` gives it (a viewer's own playlist's
  /// guide) — no size alias to add.
  public var picture: URL?

  public init(title: String, start: Date, stop: Date, image: URL? = nil, live: Bool? = nil,
              summary: String? = nil, picture: URL? = nil) {
    self.title = title
    self.start = start
    self.stop = stop
    self.image = image
    self.live = live
    self.summary = summary
    self.picture = picture
  }

  /// Yandex's picture at a size alias it serves («640x360», «1280x720», «orig»), or the
  /// guide's own finished picture.
  public func image(alias: String) -> URL? {
    image?.appendingPathComponent(alias) ?? picture
  }

  /// On air at `date`.
  public func isLive(at date: Date) -> Bool { start.isOnOrBefore(date) && date < stop }

  /// How long it is, in seconds, and how much of it has gone at `date`, 0…1. Nil when it is
  /// not on, or shorter than a minute.
  public func elapsed(at date: Date) -> (duration: Int, fraction: Double)? {
    let length = stop.timeIntervalSince(start)
    guard length >= 60 else { return nil }
    let fraction = date.timeIntervalSince(start) / length
    guard fraction > 0, fraction < 1 else { return nil }
    return (Int(length), fraction)
  }

  /// A live broadcast, as the guide marks it in the title: «Live: SportsCenter». The mark
  /// is drawn as the red LIVE badge instead (Sasha, 2026-12-02).
  public var isLiveBroadcast: Bool { live == true || Self.liveMark(in: title) != nil }

  /// The title without the guide's «Live: » mark.
  public var displayTitle: String {
    guard let mark = Self.liveMark(in: title) else { return title }
    let rest = title[mark.upperBound...].trimmingCharacters(in: .whitespaces)
    return rest.isEmpty ? title : rest
  }

  private static let liveMarks = ["live", "прямой эфир", "прямая трансляция"]

  /// «Live:», «LIVE -», «Прямой эфир.» at the start of a title.
  private static func liveMark(in title: String) -> Range<String.Index>? {
    let trimmed = title.drop { $0.isWhitespace }
    for mark in liveMarks {
      guard let found = trimmed.range(of: mark, options: [.caseInsensitive, .anchored]) else { continue }
      var end = found.upperBound
      while end < title.endIndex, title[end] == " " { end = title.index(after: end) }
      guard end < title.endIndex, ":-–—.".contains(title[end]) else { continue }
      return title.startIndex..<title.index(after: end)
    }
    return nil
  }
}

extension Array where Element == EPGProgram {
  /// For each programme, the day it begins on: nil today, «Завтра», «Пн, 28 дек.». What began
  /// before midnight and is still on is today's.
  public func dayNames(at now: Date, calendar: Calendar = .current) -> [String?] {
    let today = calendar.startOfDay(for: now)
    return map { program in
      let day = calendar.startOfDay(for: Swift.max(program.start, now))
      return day == today ? nil : Self.dayName(day, calendar: calendar)
    }
  }

  private static func dayName(_ day: Date, calendar: Calendar) -> String {
    let words = calendar.isDateInTomorrow(day)
      ? relativeDay.string(from: day)
      : day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    return words.prefix(1).uppercased() + words.dropFirst()
  }

  private static var relativeDay: DateFormatter {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    formatter.doesRelativeDateFormatting = true
    return formatter
  }

  /// What is on air at `date`, from a schedule in start order.
  public func live(at date: Date) -> EPGProgram? {
    first { $0.isLive(at: date) }
  }
}
