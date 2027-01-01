import Foundation

/// What YouTube itself says about one video, through the worker's `GET /v1/youtube/videos`
/// (piratic-watch `src/youtube.js`, YouTube Data API; Sasha, 2026-12-30: «для подгрузки
/// дюрейшна и других метаданных по роликам»).
public struct YouTubeVideoFacts: Sendable, Hashable {
  /// How long it runs; nil for a live broadcast.
  public let seconds: Double?
  public let published: Date?
  /// The uploader's title.
  public let name: String?
  /// The 16:9 still (1280×720), where the upload has one.
  public let still: URL?
  /// False where the uploader forbids playing it outside YouTube; nil when YouTube did not say.
  public let embeddable: Bool?
  /// YouTube's own age limit: it asks for a sign-in, which a player outside YouTube has not.
  public let ageRestricted: Bool
  /// Taller than wide (a Short); false too when YouTube did not say.
  public let isVertical: Bool

  public init(seconds: Double? = nil, published: Date? = nil, name: String? = nil, still: URL? = nil,
              embeddable: Bool? = nil, ageRestricted: Bool = false, isVertical: Bool = false) {
    self.seconds = seconds
    self.published = published
    self.name = name
    self.still = still
    self.embeddable = embeddable
    self.ageRestricted = ageRestricted
    self.isVertical = isVertical
  }

  /// Whether YouTube's embedded player may show it at all.
  public var playsEmbedded: Bool { embeddable != false && !ageRestricted }
}

/// The worker's word on YouTube videos by id, kept for the session. Ids are asked together,
/// up to `batch` a request: the worker pays YouTube one quota unit a call whatever the count.
///
/// A video with no verdict was not answered (a worker without the key, no network): the
/// caller keeps what it does without us (`YouTubeThumbnailProbe`'s HEAD).
public actor YouTubeVideoFactsStore {
  public enum Verdict: Sendable, Hashable {
    case video(YouTubeVideoFacts)
    /// YouTube no longer has it: removed or private.
    case gone
  }

  /// `nil`: the worker could not be asked. `configured` false: it has no key.
  public struct Answer: Sendable {
    public var configured: Bool
    public var verdicts: [String: Verdict]

    public init(configured: Bool, verdicts: [String: Verdict]) {
      self.configured = configured
      self.verdicts = verdicts
    }
  }

  public typealias Loader = @Sendable (_ ids: [String], _ base: URL) async -> Answer?

  public static let shared = YouTubeVideoFactsStore()

  /// The worker's own limit on one request.
  public static let batch = 50
  /// A worker without the key is asked again after this long, so the app picks the key up
  /// without a relaunch; a failed request, after `retryAfter`.
  static let unconfiguredRest: TimeInterval = 600
  static let retryAfter: TimeInterval = 60

  private var base: URL?
  private let load: Loader
  private let now: @Sendable () -> Date
  private var known: [String: Verdict] = [:]
  private var asking: [String: Task<Void, Never>] = [:]
  private var restUntil = Date.distantPast

  public init(base: URL? = nil, load: @escaping Loader = YouTubeVideoFactsStore.fromWorker,
              now: @escaping @Sendable () -> Date = { Date() }) {
    self.base = base
    self.load = load
    self.now = now
  }

  /// The worker's address; nil leaves every video without a verdict.
  public func configure(base: URL?) {
    self.base = base
  }

  /// Verdicts for `keys`. The ones not known yet are asked in one request, together with as
  /// many of `more` as fit: the title's other videos, which the rail will want as it scrolls.
  ///
  /// `patience`: how long to wait for the worker. Past it the answer so far is returned and
  /// the request goes on: its verdicts are there for the next ask (`YouTubeThumbnailProbe.lateWord`).
  public func verdicts(for keys: [String], alongside more: [String] = [],
                       patience: TimeInterval? = nil) async -> [String: Verdict] {
    if let base, now() >= restUntil {
      var waits = Set<Task<Void, Never>>()
      var fresh: [String] = []
      for key in keys where known[key] == nil && !fresh.contains(key) {
        if let task = asking[key] { waits.insert(task) } else { fresh.append(key) }
      }
      if !fresh.isEmpty {
        // Whole requests for what is wanted now; the last one takes the others along.
        let spare = (Self.batch - fresh.count % Self.batch) % Self.batch
        var taken = Set(fresh)
        let extra = more.filter { known[$0] == nil && asking[$0] == nil && taken.insert($0).inserted }
        let all = fresh + extra.prefix(spare)
        for start in stride(from: 0, to: all.count, by: Self.batch) {
          let ids = Array(all[start..<min(start + Self.batch, all.count)])
          let task = Task { await self.ask(ids, base: base) }
          for id in ids { asking[id] = task }
          waits.insert(task)
        }
      }
      await Self.wait(for: Array(waits), atMost: patience)
    }
    var result: [String: Verdict] = [:]
    for key in keys { result[key] = known[key] }
    return result
  }

  /// What is already known about a video, without asking anyone.
  public func known(_ key: String) -> Verdict? {
    known[key]
  }

  /// Returns when every task is done or `limit` seconds have passed, whichever is first.
  /// Awaiting a task's value cannot be cancelled, so the two race for one continuation.
  private static func wait(for tasks: [Task<Void, Never>], atMost limit: TimeInterval?) async {
    guard let limit else {
      for task in tasks { await task.value }
      return
    }
    let once = Once()
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let finish: @Sendable () -> Void = {
        if once.take() { continuation.resume() }
      }
      let timer = Task {
        try? await Task.sleep(for: .seconds(limit))
        finish()
      }
      Task {
        for task in tasks { await task.value }
        timer.cancel()
        finish()
      }
    }
  }

  private func ask(_ ids: [String], base: URL) async {
    let answer = await load(ids, base)
    for id in ids { asking[id] = nil }
    guard let answer else {
      restUntil = now().addingTimeInterval(Self.retryAfter)
      return
    }
    if !answer.configured { restUntil = now().addingTimeInterval(Self.unconfiguredRest) }
    for id in ids {
      if let verdict = answer.verdicts[id] { known[id] = verdict }
    }
  }

  /// How long the rail's cards wait for the worker before their stills are checked the old
  /// way; its answer, when it comes later, fills the cards already up. The first request
  /// from a Mac in Dubai took 8.8 s, the next ones 0.5–0.7 s (2026-12-30).
  public static let patience: TimeInterval = 2
  /// How long one request may take.
  static let requestTimeout: TimeInterval = 20

  public static let fromWorker: Loader = { ids, base in
    guard var components = URLComponents(url: base.appending(path: "v1/youtube/videos"),
                                         resolvingAgainstBaseURL: false) else { return nil }
    components.queryItems = [URLQueryItem(name: "ids", value: ids.joined(separator: ","))]
    guard let url = components.url,
          let data = try? await MetadataHTTPClient().getData(url: url, timeout: requestTimeout) else { return nil }
    return answer(from: data)
  }

  /// The worker's body → verdicts. An id left out of `videos` has none.
  static func answer(from data: Data) -> Answer? {
    guard let body = try? JSONDecoder().decode(YouTubeVideosDTO.self, from: data) else { return nil }
    var verdicts: [String: Verdict] = [:]
    for (id, video) in body.videos ?? [:] {
      verdicts[id] = video.map { .video($0.facts) } ?? .gone
    }
    return Answer(configured: body.configured ?? true, verdicts: verdicts)
  }
}

/// True for the first caller only.
private final class Once: @unchecked Sendable {
  private let lock = NSLock()
  private var taken = false

  func take() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if taken { return false }
    taken = true
    return true
  }
}

struct YouTubeVideosDTO: Decodable {
  struct Video: Decodable {
    struct Still: Decodable { let url: String? }
    let name: String?
    let published: String?
    let seconds: Double?
    let still: Still?
    let embeddable: Bool?
    let age_restricted: Bool?
    let vertical: Bool?

    var facts: YouTubeVideoFacts {
      YouTubeVideoFacts(seconds: seconds.flatMap { $0 > 0 ? $0 : nil },
                        published: published.flatMap(Self.date),
                        name: name,
                        still: still?.url.flatMap(URL.init(string:)),
                        embeddable: embeddable, ageRestricted: age_restricted ?? false,
                        isVertical: vertical ?? false)
    }

    /// `2020-08-22T00:10:01Z`, with or without fractions of a second.
    static func date(_ raw: String) -> Date? {
      (try? Date.ISO8601FormatStyle().parse(raw))
        ?? (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw))
    }
  }

  let configured: Bool?
  let videos: [String: Video?]?
}

public extension TrailerRef {
  /// The same video with what YouTube says filled in where we had nothing: its length, a
  /// date (MAL's PV and TheTVDB's links come without one), a name, the 16:9 still.
  func filled(from facts: YouTubeVideoFacts) -> TrailerRef {
    guard isYouTube else { return self }
    return TrailerRef(site: site, key: key, type: type, official: official, language: language,
                      name: name ?? facts.name, publishedAt: publishedAt ?? facts.published,
                      streamURL: streamURL, stillURL: stillURL ?? facts.still,
                      isHLS: isHLS, seconds: seconds ?? facts.seconds,
                      isVertical: isVertical || facts.isVertical)
  }

  /// `hqdefault`, which every upload has: what a card falls back to when the 16:9 still
  /// does not load.
  var plainYouTubeStillURL: URL? {
    guard isYouTube else { return nil }
    return URL(string: "https://i.ytimg.com/vi/\(key)/hqdefault.jpg")
  }
}
