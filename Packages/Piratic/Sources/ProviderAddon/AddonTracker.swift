import CoreModels
import Foundation

/// **A plugin told what is watched**: the protocol's `player` (start, pause, stop) and
/// `library` (marked watched). It takes no ratings and no dates.
public struct AddonTracker: Tracker {
  public let addon: Addon
  public var id: ProviderID { addon.id }
  public var scrobbles: Bool { addon.manifest.offers(.player) }

  /// The protocol's limit for one call.
  private static let episodesPerCall = 100

  init(_ addon: Addon) { self.addon = addon }

  public func rates(_ subject: TrackerSubject) -> Bool { false }

  public func marks(_ job: TrackerJob, of subject: TrackerSubject, plays: [EpisodeNumber],
                    at moment: WatchedMoment) -> [TrackerJob] {
    // It would write today for a film watched years ago.
    guard moment == .now, addon.manifest.offers(.library), !subject.isSeries || !plays.isEmpty else { return [] }
    var job = job
    job.plays = plays
    return [job]
  }

  public func send(_ job: TrackerJob, ids: [String: String]) async -> TrackerOutcome {
    guard job.score == nil else { return .drop }
    // No IMDb id yet: our catalogue may learn one.
    guard let imdb = Addon.imdb(ids["imdb"]) else { return .retry }
    var episodes = job.plays ?? []
    if episodes.isEmpty, let season = job.season {
      guard let episode = job.episode else { return .drop }
      episodes = [EpisodeNumber(season: season, episode: episode)]
    }
    let isSeries = job.isSeries == true || !episodes.isEmpty
    guard isSeries else { return await watched(.movie, imdb, videos: []) }
    guard !episodes.isEmpty else { return .drop }
    // A call that fails has the whole mark sent again: watched twice is still watched.
    for start in stride(from: 0, to: episodes.count, by: Self.episodesPerCall) {
      let part = episodes[start..<min(start + Self.episodesPerCall, episodes.count)]
      let outcome = await watched(.series, imdb,
                                  videos: part.map { Addon.video(imdb, season: $0.season, episode: $0.episode) })
      if outcome != .done { return outcome }
    }
    return .done
  }

  public func scrobble(_ action: ScrobbleAction, item: ScrobbleItem, progress: Double,
                       ids: [String: String]) async -> TrackerOutcome {
    // The protocol counts in milliseconds, not in per cent.
    guard let duration = item.duration, duration.isFinite, duration > 0 else { return .drop }
    guard let imdb = Addon.imdb(ids["imdb"]) else { return .retry }
    let kind: AddonManifest.Kind
    let video: String
    if let season = item.season {
      guard let episode = item.episode else { return .drop }
      (kind, video) = (.series, Addon.video(imdb, season: season, episode: episode))
    } else {
      (kind, video) = (.movie, imdb)
    }
    let total = Int((duration * 1000).rounded())
    let position = Int((duration * 1000 * min(max(progress, 0), 100) / 100).rounded())
    return await tell(.player, kind, id: video, [
      ("action", action.rawValue), ("currentTime", String(position)), ("duration", String(total)),
    ])
  }

  private func watched(_ kind: AddonManifest.Kind, _ imdb: String, videos: [String]) async -> TrackerOutcome {
    var extra = [(name: "action", value: "watched")]
    if !videos.isEmpty { extra.append(("videoId", videos.joined(separator: ","))) }
    return await tell(.library, kind, id: imdb, extra)
  }

  private func tell(_ resource: AddonManifest.Resource, _ kind: AddonManifest.Kind, id: String,
                    _ extra: [(name: String, value: String)]) async -> TrackerOutcome {
    guard addon.manifest.answers(resource, kind, id: id),
          let url = addon.address.url(resource.rawValue, type: kind.rawValue, id: id, extra: extra) else { return .drop }
    guard let status = try? await addon.send(Addon.request(url)).1 else { return .retry }
    switch status {
    case 200..<300: return .done
    case 400..<500 where status != 429: return .drop
    default: return .retry
    }
  }
}
