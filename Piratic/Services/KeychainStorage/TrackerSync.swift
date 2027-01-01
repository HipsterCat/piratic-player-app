//
//  TrackerSync.swift
//  Piratic
//
//  What the viewer watches, told to the trackers they connected. Each service's own calls
//  are in the `Trackers` module; here are the list of them, the live reports and the queue.
//

import CoreModels
import Foundation
import Integrations
import OSLog
import PiraticKit
import PiraticLogging
import PiraticMetadata
import Trackers

/// The app says these everywhere, without the module's name.
typealias EpisodeNumber = CoreModels.EpisodeNumber
typealias WatchedMoment = CoreModels.WatchedMoment

// MARK: - The trackers

/// A film or episode the player has just reported finished to kino.pub, marked on Simkl,
/// Shikimori and AniList too when the viewer is signed in there (Sasha, 2026-11-29, AniList
/// 2026-12-18), through `TrackerOutbox`. Trakt, WeTrakr and MyShows learn it from the
/// scrobble's end (`TrackerScrobbler.finished`). Ids come from our worker's title (`/v1/title?any=kinopub:{id}`:
/// imdb, tmdb, mal…), so Shikimori and AniList mark only what the anime route has matched to a
/// MyAnimeList id. kino.pub's own `marktime` (ticks and the end) goes through
/// `WatchMarkOutbox`, not this queue, so a tracker outage never holds it up.
@MainActor
enum TrackerSync {
  /// A tracker with its place in Settings. A new one is a line in `services`.
  struct Connected {
    let tracker: any Tracker
    /// Nil: a plugin added by its link (`AddonStore`), told what it can take while it is there.
    let integration: Integration?
    let isSignedIn: @MainActor () -> Bool

    /// Signed in to, and told what is watched.
    @MainActor var takesWatched: Bool {
      guard isSignedIn() else { return false }
      return integration.map { $0.trackingSwitch(.watched)?.isOn == true } ?? true
    }

    @MainActor func isTracking(_ tracked: Integration.Tracked) -> Bool {
      integration?.isTracking(tracked) ?? isSignedIn()
    }
  }

  static var trackers: [Connected] {
    services + AddonStore.shared.active.compactMap { addon in
      addon.tracker.map { Connected(tracker: $0, integration: nil, isSignedIn: { true }) }
    }
  }

  static let services: [Connected] = {
    let seasons = AnimeSeasonIDs()
    let (simkl, shikimori, anilist) = (SimklAccount.shared, ShikimoriAccount.shared, AniListAccount.shared)
    let (trakt, wetrakr, myShows) = (TraktAccount.shared, WetrakrAccount.shared, MyShowsAccount.shared)
    return [
      Connected(tracker: SimklTracker(clientID: SimklAccount.clientID, connection: TrackerConnection {
        access(await simkl.validAccessToken(), isSignedIn: await simkl.isSignedIn)
      }), integration: .simkl, isSignedIn: { simkl.isSignedIn }),
      Connected(tracker: ShikimoriTracker(seasons: seasons, userID: { ShikimoriAccount.storedUserID },
                                          connection: TrackerConnection {
        access(await shikimori.validAccessToken(), isSignedIn: await shikimori.isSignedIn)
      }), integration: .shikimori, isSignedIn: { shikimori.isSignedIn }),
      Connected(tracker: AniListTracker(seasons: seasons, connection: TrackerConnection {
        access(await anilist.validAccessToken(), isSignedIn: await anilist.isSignedIn)
      }), integration: .anilist, isSignedIn: { anilist.isSignedIn }),
      Connected(tracker: TraktTracker(clientID: TraktAccount.clientID, connection: TrackerConnection {
        access(await trakt.validAccessToken(), isSignedIn: await trakt.isSignedIn)
      }), integration: .trakt, isSignedIn: { trakt.isSignedIn }),
      Connected(tracker: WetrakrTracker(clientID: WetrakrAccount.clientID, connection: TrackerConnection {
        access(await wetrakr.validAccessToken(), isSignedIn: await wetrakr.isSignedIn)
      }), integration: .wetrakr, isSignedIn: { wetrakr.isSignedIn }),
      // Its token is pasted once and never renewed: none means signed out.
      Connected(tracker: MyShowsTracker(connection: TrackerConnection {
        access(await myShows.token, isSignedIn: false)
      }), integration: .myShows, isSignedIn: { myShows.isSignedIn }),
      Connected(tracker: CubAccount.tracker, integration: .cub, isSignedIn: { CubAccount.shared.isSignedIn }),
    ]
  }()

  /// No token to send with, while signed in: its renewal did not get through.
  private nonisolated static func access(_ token: String?, isSignedIn: Bool) -> TrackerAccess {
    token.map { .token($0) } ?? (isSignedIn ? .renewing : .signedOut)
  }

  /// The services told what plays as it happens.
  static var scrobbling: [Connected] { trackers.filter { $0.tracker.scrobbles && $0.takesWatched } }

  /// `duration`: the stream's, in seconds, when it has just been played.
  static func markWatched(kinopubID: Int, season: Int?, episode: Int?, isSeries: Bool, duration: TimeInterval?) async {
    let item = TrackerScrobbler.Item(kinopubID: kinopubID, season: isSeries ? (season ?? 1) : nil,
                                     episode: isSeries ? episode : nil, duration: duration)
    TrackerScrobbler.shared.finished(item: item)
    let services = trackers.filter { !$0.tracker.scrobbles && $0.takesWatched }.map(\.tracker.id)
    TrackerOutbox.shared.enqueue(services, item: item, watchedAt: Date())
  }

  /// One job of the outbox.
  static func send(_ job: TrackerJob) async -> TrackerOutcome {
    guard let ids = await titleIDs(kinopubID: job.kinopubID) else { return .retry }
    guard let to = trackers.first(where: { $0.tracker.id == job.service }) else {
      // A plugin's list that can't be read now (a locked device) is not a plugin removed.
      return AddonStore.shared.isUnreadable ? .retry : .drop
    }
    // The switch may have been turned off while the rating waited.
    if job.score != nil, !to.isTracking(.ratings) { return .drop }
    return await to.tracker.send(job, ids: ids)
  }

  // MARK: Our ids

  private static var idCache: [Int: [String: String]] = [:]

  static func titleIDs(kinopubID: Int) async -> [String: String]? {
    if let cached = idCache[kinopubID] { return cached }
    struct Answer: Decodable {
      struct Result: Decodable { let ids: [String: String]? }
      let results: [Result]?
    }
    guard let base = ShikimoriAccount.workerURL,
          var components = URLComponents(url: base.appending(path: "v1/title"), resolvingAgainstBaseURL: false)
    else { return nil }
    // A title Кинопаб does not have: its page's id stands for a TMDB one.
    let external = ExternalTitle(itemID: kinopubID)
    components.queryItems = [URLQueryItem(name: "any", value: external.map { "tmdb:\($0.tmdbKey)" } ?? "kinopub:\(kinopubID)")]
    guard let url = components.url,
          let (data, response) = try? await URLSession.shared.data(from: url),
          (response as? HTTPURLResponse)?.statusCode == 200,
          let answer = try? JSONDecoder().decode(Answer.self, from: data),
          let ids = answer.results?.first?.ids ?? external.map({ ["tmdb": $0.tmdbKey] }) else { return nil }
    idCache[kinopubID] = ids
    return ids
  }
}

// MARK: - Scrobbling

/// What plays, told to Trakt, WeTrakr and MyShows as it happens: start (play, resume), pause,
/// stop (leaving the player), and the end (Sasha, 2026-12-18). All log a play when a stop comes
/// at 80 % or more. A live call that fails is dropped, except the end, which goes to
/// `TrackerOutbox` so the play is logged once the network is back.
@MainActor
final class TrackerScrobbler {
  static let shared = TrackerScrobbler()

  typealias Item = ScrobbleItem
  typealias Action = ScrobbleAction

  private var last: (action: Action, item: Item)?
  /// Calls go out in order, each after the one before.
  private var chain: Task<Void, Never>?

  func report(_ action: Action, item: Item, progress: Double) {
    let trackers = TrackerSync.scrobbling
    guard !trackers.isEmpty, progress.isFinite else { return }
    // A pause or stop of what was never started, or the same call twice, says nothing new.
    let isSame = last?.item.isSame(as: item) == true
    if isSame, last?.action == action { return }
    if action != .start, !isSame || last?.action == .stop { return }
    last = (action, item)
    let progress = min(max(progress, 0), 100)
    enqueue { _ = await Self.send(action, item: item, progress: progress, to: trackers) }
  }

  /// The end: a stop at 100 %, which logs the play. What did not get through is kept for later.
  func finished(item: Item) {
    let trackers = TrackerSync.scrobbling
    last = (.stop, item)
    guard !trackers.isEmpty else { return }
    enqueue {
      let failed = await Self.send(.stop, item: item, progress: 100, to: trackers)
      guard !failed.isEmpty else { return }
      TrackerOutbox.shared.enqueue(failed, item: item, watchedAt: Date())
    }
  }

  private func enqueue(_ work: @escaping @MainActor () async -> Void) {
    let previous = chain
    chain = Task { await previous?.value; await work() }
  }

  /// The services that refused or could not be reached (to retry the end later).
  private static func send(_ action: Action, item: Item, progress: Double,
                           to trackers: [TrackerSync.Connected]) async -> [ProviderID] {
    guard let ids = await TrackerSync.titleIDs(kinopubID: item.kinopubID) else { return trackers.map(\.tracker.id) }
    var failed: [ProviderID] = []
    for one in trackers {
      let outcome = await one.tracker.scrobble(action, item: item, progress: progress, ids: ids)
      if outcome == .retry { failed.append(one.tracker.id) }
    }
    return failed
  }
}

// MARK: - Outbox

/// Watched marks that still have to reach a tracker, kept on disk and retried with growing
/// pauses (Sasha, 2026-12-18: «общая очередь»): Simkl, Shikimori and AniList get every finished
/// film or episode here; Trakt, WeTrakr and MyShows only an end their scrobble could not deliver.
/// A job is dropped when the service refuses it for good, when the viewer signed out, after 12 tries or
/// after two weeks.
@MainActor
final class TrackerOutbox {
  static let shared = TrackerOutbox()

  typealias Job = TrackerJob

  private(set) var jobs: [Job]
  private var flushing: Task<Void, Never>?
  private static let maxAttempts = 12
  private static let maxAge: TimeInterval = 14 * 86_400

  static var fileURL: URL? {
    guard let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appending(path: "Trackers", directoryHint: .isDirectory) else { return nil }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.appending(path: "outbox.json")
  }

  private let fileURL: URL?

  /// - Parameter isHeld: a test copy. The file is the viewer's, and signed out of everything
  ///   it would drop each mark waiting there: it neither reads nor writes it.
  init(fileURL: URL? = TrackerOutbox.fileURL, isHeld: Bool = BackgroundCopy.isOn) {
    self.fileURL = isHeld ? nil : fileURL
    jobs = self.fileURL.flatMap { try? Data(contentsOf: $0) }
      .flatMap { try? JSONDecoder().decode([Job].self, from: $0) } ?? []
  }

  func enqueue(_ services: [ProviderID], item: TrackerScrobbler.Item, watchedAt: Date) {
    guard !services.isEmpty else { return }
    for service in services {
      let job = Job(service: service, kinopubID: item.kinopubID, season: item.season, episode: item.episode,
                    watchedAt: watchedAt)
      // One mark per episode and service is enough.
      if !jobs.contains(where: job.repeats) { jobs.append(job) }
    }
    save()
    flush()
  }

  /// Ratings and dated marks: the viewer's last word replaces one still waiting.
  func enqueue(_ new: [Job]) {
    guard !new.isEmpty else { return }
    jobs.removeAll { old in new.contains(where: old.repeats) }
    jobs += new
    save()
    flush()
  }

  func removeJobs(for service: ProviderID) {
    guard jobs.contains(where: { $0.service == service }) else { return }
    jobs.removeAll { $0.service == service }
    save()
  }

  /// Sends what is due, one job at a time. Called on enqueue and when the app comes forward.
  func flush() {
    guard flushing == nil, jobs.contains(where: { $0.notBefore <= Date() }) else { return }
    flushing = Task {
      defer { flushing = nil }
      // Read afresh each time: a job may be added, or replaced, while one is on its way.
      while let job = jobs.first(where: { $0.notBefore <= Date() }) {
        let outcome = job.watchedAt.timeIntervalSinceNow < -Self.maxAge ? .drop : await TrackerSync.send(job)
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { continue }
        switch outcome {
        case .done, .drop:
          jobs.remove(at: index)
        case .retry:
          jobs[index].attempts += 1
          if jobs[index].attempts >= Self.maxAttempts {
            Logger.app.error("Tracker outbox: \(job.service.rawValue, privacy: .public) gave up after \(Self.maxAttempts) tries")
            jobs.remove(at: index)
          } else {
            // 1, 2, 4… minutes, at most six hours.
            let pause = min(60 * pow(2, Double(jobs[index].attempts - 1)), 6 * 3600)
            jobs[index].notBefore = Date().addingTimeInterval(pause)
          }
        }
        save()
      }
    }
  }

  private func save() {
    guard let url = fileURL, let data = try? JSONEncoder().encode(jobs) else { return }
    try? data.write(to: url, options: .atomic)
  }
}
