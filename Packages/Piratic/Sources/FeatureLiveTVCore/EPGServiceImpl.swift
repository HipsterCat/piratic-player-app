//
//  EPGServiceImpl.swift
//  FeatureLiveTVCore
//
//  The guide of kino.pub's live channels, all of them in one answer from our worker
//  (`/v1/epg/kinopub`, piratic-watch `src/epgguide.js`). The worker reads the guides
//  themselves (Yandex TV, epg.pw, iptv.online) ahead of time and knows which one is which
//  channel. The app used to ask epg.pw a channel at a time, and one slow site held every
//  schedule back for up to 20 s a request (Sasha, 2026-12-25).
//
//  The answer is kept in memory and on disk (Caches). It covers the next day and a half, so
//  a copy past `freshness` is still shown at once while a new one is fetched behind it; only
//  a copy older than `usable` is waited on, and it stands in when the fetch fails.
//

import Foundation
import KinoPubBackend
import PiraticLogging
import OSLog

public actor EPGServiceImpl: EPGService {
  /// The guide of the viewer's own channels (a playlist's XMLTV, a Plex or Jellyfin guide),
  /// by channel id. Whoever keeps those sources answers.
  public typealias OwnSchedules = @Sendable ([Int]) async -> [Int: [EPGProgram]]

  /// How long the guide is served before it is asked for again.
  static let freshness: TimeInterval = 3600
  /// How long a kept copy is shown without waiting for the new one.
  static let usable: TimeInterval = 12 * 3600
  /// After a failed fetch, the kept copy is served this long before another try.
  private static let retryDelay: TimeInterval = 60
  /// The last programme of a schedule has no next start to end at.
  private static let lastProgrammeLength: TimeInterval = 2 * 3600
  static let guideURL = URL(string: "https://api.piratic.app/v1/epg/kinopub")!

  private let session: URLSession
  private let ownSchedules: OwnSchedules
  private let cacheURL: URL?
  private var kept: Cached?
  private var hasReadDisk = false
  private var failedAt: Date?
  /// The fetch in flight: the grid, the player and its list ask at the same moment.
  private var refresh: Task<Cached?, Never>?

  private struct Cached: Codable {
    let fetchedAt: Date
    let schedules: [Int: [EPGProgram]]
    /// Nil in a copy kept by a build that did not read them.
    var events: [TVEvent]?
  }

  public init(session: URLSession = .shared,
              cacheDirectory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("EPG", isDirectory: true),
              ownSchedules: @escaping OwnSchedules = { _ in [:] }) {
    self.session = session
    self.ownSchedules = ownSchedules
    self.cacheURL = cacheDirectory?.appendingPathComponent("kinopub-guide.json")
  }

  public func schedules(for channels: [TVChannel]) async -> [Int: [EPGProgram]] {
    var result: [Int: [EPGProgram]] = [:]
    let ids = channels.map(\.id)
    if ids.contains(where: { $0 >= 0 }) {
      let all = await guide()?.schedules ?? [:]
      for id in ids { result[id] = all[id] }
    }
    // The viewer's own channels have negative ids, never in the worker's guide.
    let own = ids.filter { $0 < 0 }
    if !own.isEmpty {
      result.merge(await ownSchedules(own)) { _, new in new }
    }
    return result
  }

  public func events() async -> [TVEvent] {
    let kept = await guide()
    if let events = kept?.events { return events }
    return await startRefresh().value?.events ?? []
  }

  // MARK: - The guide

  private func guide(now: Date = Date()) async -> Cached? {
    if !hasReadDisk {
      hasReadDisk = true
      kept = loadFromDisk()
    }
    guard let kept else { return await startRefresh().value }
    let age = now.timeIntervalSince(kept.fetchedAt)
    if age < Self.freshness { return kept }
    if let failedAt, now.timeIntervalSince(failedAt) < Self.retryDelay { return kept }
    let task = startRefresh()
    if age < Self.usable { return kept }
    return await task.value ?? kept
  }

  private func startRefresh() -> Task<Cached?, Never> {
    if let refresh { return refresh }
    let task = Task { () -> Cached? in
      let fresh = await fetch()
      if let fresh { kept = fresh }
      failedAt = fresh == nil ? Date() : nil
      refresh = nil
      return fresh
    }
    refresh = task
    return task
  }

  private func fetch() async -> Cached? {
    do {
      var request = URLRequest(url: Self.guideURL)
      // One request for every channel: worth waiting for on a slow network.
      request.timeoutInterval = 30
      let activity = NetworkActivity.begin(request)
      defer { NetworkActivity.end(activity) }
      let (data, response) = try await session.resolvedData(for: request)
      if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        Logger.app.debug("epg guide failed: HTTP \(http.statusCode, privacy: .public)")
        return nil
      }
      let schedules = try Self.decode(data)
      guard !schedules.isEmpty else { return nil }
      let fresh = Cached(fetchedAt: Date(), schedules: schedules, events: Self.decodeEvents(data))
      saveToDisk(fresh)
      return fresh
    } catch {
      Logger.app.debug("epg guide failed: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// A programme picture from Yandex's image host only: the tile loads whatever the guide
  /// names, so a guide answer cannot point it anywhere else.
  static func programmeImage(_ string: String) -> URL? {
    guard let url = URL(string: string), url.scheme == "https",
          url.host == "avatars.mds.yandex.net" else { return nil }
    return url
  }

  /// `guides`: each guide's programmes; `channels`: which guide a kino.pub channel id shows
  /// (a 4K copy shares its HD channel's). A programme with no `stop_date` ends where the next
  /// begins.
  static func decode(_ data: Data) throws -> [Int: [EPGProgram]] {
    struct Answer: Decodable {
      let channels: [String: String]
      let guides: [String: [Entry]]
    }
    let answer = try JSONDecoder().decode(Answer.self, from: data)
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    let guides = answer.guides.mapValues { programmes($0, formatter: formatter) }
    var result: [Int: [EPGProgram]] = [:]
    for (channel, guide) in answer.channels {
      guard let id = Int(channel), let programs = guides[guide], !programs.isEmpty else { continue }
      result[id] = programs
    }
    return result
  }

  /// The worker's pick (`TVEvent`). One it cannot read costs that one, not the guide.
  static func decodeEvents(_ data: Data) -> [TVEvent] {
    struct Answer: Decodable { let events: [Lossy]? }
    struct Lossy: Decodable {
      let event: Event?
      init(from decoder: Decoder) { event = try? Event(from: decoder) }
    }
    struct Event: Decodable {
      let id: String
      let title: String
      let title_en: String?
      let subtitle: String?
      let desc: String?
      let channels: [String]
      let start_date: String
      let stop_date: String
      let live: Bool?
      let image: String
      let score: Int
    }
    let formatter = ISO8601DateFormatter()
    return (try? JSONDecoder().decode(Answer.self, from: data))?.events?.compactMap { lossy in
      guard let event = lossy.event, let start = formatter.date(from: event.start_date),
            let stop = formatter.date(from: event.stop_date), stop > start else { return nil }
      // Yandex's pictures take a size; a match our worker drew is a finished file.
      let base = programmeImage(event.image)
      let drawn = URL(string: event.image).flatMap { $0.scheme == "https" && $0.host == guideURL.host ? $0 : nil }
      guard base != nil || drawn != nil else { return nil }
      return TVEvent(id: event.id, title: event.title, titleEnglish: event.title_en, subtitle: event.subtitle,
                     channelIDs: event.channels.compactMap(Int.init), score: event.score,
                     program: EPGProgram(title: event.title, start: start, stop: stop, image: base,
                                         live: event.live, summary: event.desc, picture: drawn))
    } ?? []
  }

  private struct Entry: Decodable {
    let title: String?
    let start_date: String
    let stop_date: String?
    let image: String?
    let live: Bool?
    let desc: String?
  }

  private static func programmes(_ entries: [Entry], formatter: ISO8601DateFormatter) -> [EPGProgram] {
    let starts = entries
      .compactMap { entry -> (String, Date, Date?, Entry)? in
        guard let start = formatter.date(from: entry.start_date) else { return nil }
        let title = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (title, start, entry.stop_date.flatMap(formatter.date(from:)), entry)
      }
      .sorted { $0.1 < $1.1 }
    return starts.indices.compactMap { index in
      let (title, start, ownStop, entry) = starts[index]
      let stop = ownStop
        ?? (index + 1 < starts.count ? starts[index + 1].1 : start.addingTimeInterval(lastProgrammeLength))
      guard !title.isEmpty, stop > start else { return nil }
      let summary = entry.desc?.trimmingCharacters(in: .whitespacesAndNewlines)
      return EPGProgram(title: title, start: start, stop: stop,
                        image: entry.image.flatMap(programmeImage), live: entry.live,
                        summary: summary?.isEmpty == false ? summary : nil)
    }
  }

  // MARK: - Disk

  private func loadFromDisk() -> Cached? {
    guard let cacheURL, let data = try? Data(contentsOf: cacheURL) else { return nil }
    return try? JSONDecoder().decode(Cached.self, from: data)
  }

  private func saveToDisk(_ cached: Cached) {
    guard let cacheURL, let data = try? JSONEncoder().encode(cached) else { return }
    try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: cacheURL, options: .atomic)
  }
}
