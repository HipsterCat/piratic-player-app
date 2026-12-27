//
//  TVBroadcasts.swift
//  FeatureLiveTVCore
//
//  The broadcasts Home shows instead of a list of channels (Sasha, 2026-12-26): what is worth
//  watching now and what is coming, each with a picture. Our worker picks them out of all the
//  channels' schedules (`events` of `/v1/epg/kinopub`, piratic-watch `src/epgevents.js`); of
//  the viewer's own channels, what is on with a picture in its guide joins them.
//

import Foundation
import KinoPubBackend

/// A broadcast as the worker describes it.
public struct TVEvent: Codable, Hashable, Sendable {
  public let id: String
  public let title: String
  /// The match's teams in English, when the title is in Russian and they are known.
  public var titleEnglish: String?
  /// What it belongs to: «Футбол · Лига чемпионов».
  public var subtitle: String?
  /// The channels that show it, the best one first.
  public let channelIDs: [Int]
  public let score: Int
  public let program: EPGProgram
}

/// A broadcast with the channel that plays it.
public struct TVBroadcast: Identifiable, Hashable {
  public let id: String
  public let title: String
  public let subtitle: String?
  public let score: Int
  public let channel: TVChannel
  public let program: EPGProgram

  public func isOnAir(at date: Date) -> Bool { program.isLive(at: date) }

  /// Under the title: what it belongs to and where it is; one that is coming starts with when.
  public func caption(at date: Date) -> String {
    [startText(at: date), place].compactMap { $0 }.joined(separator: " · ")
  }

  /// What it belongs to and the channel.
  public var place: String { [subtitle, channel.title].compactMap { $0 }.joined(separator: " · ") }

  /// When it begins, while it has not.
  public func startText(at date: Date) -> String? {
    program.start > date ? Self.startTime(program.start, now: date) : nil
  }

  /// «19:30», and with the day when it is another one: «Завтра, 14:00».
  public static func startTime(_ start: Date, now: Date) -> String {
    guard !Calendar.current.isDate(start, inSameDayAs: now) else {
      return start.formatted(date: .omitted, time: .shortened)
    }
    let words = dayFormatter.string(from: start)
    return words.prefix(1).uppercased() + words.dropFirst()
  }

  private static let dayFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    formatter.doesRelativeDateFormatting = true
    return formatter
  }()
}

public enum TVBroadcasts {
  public enum Moment: Hashable { case onAir, comingUp }

  /// A broadcast about to end is not worth opening.
  private static let shortestRest: TimeInterval = 5 * 60
  private static let farthestStart: TimeInterval = 24 * 3600
  private static let most = 24
  /// In Home's row: a guide has one picture for all matches of a tournament.
  private static let mostOfOneTournament = 2

  /// The events a channel of `channels` can play, in the viewer's language where there is a choice.
  public static func resolve(_ events: [TVEvent], channels: [TVChannel], isRussian: Bool) -> [TVBroadcast] {
    let byID = Dictionary(channels.filter { !$0.stream.isEmpty }.map { ($0.id, $0) }) { first, _ in first }
    return events.compactMap { event in
      guard let channel = event.channelIDs.lazy.compactMap({ byID[$0] }).first else { return nil }
      return TVBroadcast(id: event.id, title: isRussian ? event.title : event.titleEnglish ?? event.title,
                         subtitle: event.subtitle, score: event.score, channel: channel, program: event.program)
    }
  }

  /// The viewer's own channels: a programme with a picture. Their guides say no more of it.
  public static func own(_ channels: [TVChannel], schedules: [Int: [EPGProgram]]) -> [TVBroadcast] {
    channels.filter { !$0.stream.isEmpty }.flatMap { channel in
      (schedules[channel.id] ?? []).filter { $0.picture != nil }.map { program in
        TVBroadcast(id: "\(channel.id)@\(program.start.timeIntervalSince1970)", title: program.displayTitle,
                    subtitle: nil, score: 0, channel: channel, program: program)
      }
    }
  }

  /// On air: the live ones first, then the most notable. Coming: live ones of the next day by
  /// their start; recordings are not announced. `varied`: Home's row, where nothing repeats
  /// itself; the row's own page has them all.
  public static func at(_ moment: Moment, of all: [TVBroadcast], now: Date, varied: Bool = false) -> [TVBroadcast] {
    switch moment {
    case .onAir:
      let current = all.filter { $0.isOnAir(at: now) && $0.program.stop.timeIntervalSince(now) > shortestRest }
      let sorted = current.sorted { ($0.score, $1.id) > ($1.score, $0.id) }
      return Array((varied ? unalike(sorted) : sorted).prefix(most))
    case .comingUp:
      let coming = all.filter {
        $0.program.isLiveBroadcast && $0.program.start > now && $0.program.start.timeIntervalSince(now) < farthestStart
      }
      let sorted = coming.sorted { ($0.score, $1.program.start) > ($1.score, $0.program.start) }
      return (varied ? unalike(sorted) : sorted).prefix(most)
        .sorted { ($0.program.start, $1.score) < ($1.program.start, $0.score) }
    }
  }

  /// The first of those with one name, and no more than a few of one tournament.
  private static func unalike(_ broadcasts: [TVBroadcast]) -> [TVBroadcast] {
    var titles = Set<String>()
    var tournaments: [String: Int] = [:]
    return broadcasts.filter { broadcast in
      guard titles.insert(broadcast.title).inserted else { return false }
      // Guides name one with or without the sport: «Хоккей · Чемпионат КХЛ», «Чемпионат КХЛ».
      guard let tournament = broadcast.subtitle?.components(separatedBy: " · ").max(by: { $0.count < $1.count })
      else { return true }
      tournaments[tournament, default: 0] += 1
      return tournaments[tournament, default: 0] <= mostOfOneTournament
    }
  }
}
