//
//  RememberedSourcePlayback.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging

/// **A card's Play in the source the title was last watched from.** The title page knows its
/// sources because it loads them all; a card has no page, so this asks only the one
/// remembered (`VersionSourceMemory`), through a title without a page
/// (`RememberedTitle`). When that source gives nothing in time — signed out of
/// it on this device, the episode missing there, a server down — the card plays kino.pub as
/// it always did, and the viewer's pick stays for the next time.
///
/// It lives as long as the player may need it (`PlaybackAlternatives.setCard`): for
/// kino.pub's copy when the source fails to start, and for the next episode.
@MainActor
final class RememberedSourcePlayback {
  /// The longest a card waits for the source before it plays kino.pub.
  static let budget: Swift.Duration = .seconds(10)

  private let sourceID: String
  private let title: RememberedTitle

  private init(sourceID: String, item: MediaItem) {
    self.sourceID = sourceID
    title = RememberedTitle(item)
  }

  /// The remembered source's copy of `playable`, the film or episode of `item` a card plays.
  /// Nil: play `playable` itself.
  static func copy(of item: MediaItem, playing playable: any PlayableItem) async -> ExternalVideo? {
    guard let sourceID = VersionSourceMemory.last(for: item.id), sourceID != VersionSourceMemory.kinoPub,
          let target = Target(playable, of: item) else { return nil }
    // A downloaded copy plays from the device, as «Продолжить» on the page does.
    let place = playable.metadata
    guard AppContext.shared.downloadsCenter
      .downloadedTitle(itemID: item.id, season: place.season, video: place.video) == nil else { return nil }

    let playback = RememberedSourcePlayback(sourceID: sourceID, item: item)
    let started = ContinuousClock.now
    let video = await withinBudget { await playback.video(for: target) }
    guard !Task.isCancelled else { return nil }
    let took = String(describing: started.duration(to: .now))
    guard let video else {
      Logger.app.notice("card play: item \(item.id) has no copy on \(sourceID, privacy: .public) after \(took, privacy: .public); playing kino.pub")
      VersionSourceStore.shared.noteStandIn(VersionSourceMemory.kinoPub, for: item.id)
      return nil
    }
    Logger.app.notice("card play: item \(item.id) goes on from \(sourceID, privacy: .public) after \(took, privacy: .public)")
    SubtitlePool.shared.attach(playback.title.resolver)
    PlaybackAlternatives.shared.setCard(titleID: item.id,
                                        provider: { playback.alternatives(for: $0) },
                                        advance: { await playback.next(after: $0) })
    return video
  }

  /// The film or the episode a viewer's own server would go on with, from that server and
  /// its place there. Nil when the server gives nothing in time.
  static func copy(of place: MediaServerPlace, on source: TVSource, item: MediaItem) async -> ExternalVideo? {
    let sourceID = source.kind.rawValue
    let playback = RememberedSourcePlayback(sourceID: sourceID, item: item)
    let video = await withinBudget {
      await playback.title.prepare(place, on: source)
      return await playback.title.playCopy(from: sourceID, season: place.season, episode: place.episode)
    }
    guard !Task.isCancelled, let video else { return nil }
    Logger.app.notice("card play: item \(item.id) goes on from its place on \(sourceID, privacy: .public)")
    SubtitlePool.shared.attach(playback.title.resolver)
    PlaybackAlternatives.shared.setCard(titleID: item.id,
                                        provider: { playback.alternatives(for: $0) },
                                        advance: { await playback.next(after: $0) })
    return video
  }

  /// A watched mark set from a card, on the viewer's Plex and Jellyfin. The title is looked up
  /// there as a card's Play looks for it. No `episode`: the whole season; no `season`: a film,
  /// or every episode of a series.
  static func markOnServers(itemID: Int, watched: Bool, season: Int? = nil, episode: Int? = nil,
                            using service: VideoContentService) async {
    guard MediaServerReports.isEnabled, let server = TVSourceStore.shared.servers.first,
          var item = try? await service.fetchDetails(for: "\(itemID)", excludeLinks: true).item else { return }
    item.stampSeasons()
    let title = RememberedTitle(item)
    let seasons = (item.seasons ?? []).filter { season == nil || $0.number == season }
    // Any server's id finds the title on all of them.
    await title.prepare(from: server.kind.rawValue, kinoSeason: seasons.first?.number)
    guard item.isSeries else { return title.markOnServers(watched: watched) }
    title.markOnServers(watched: watched, episodes: seasons.flatMap { one in
      one.episodes.filter { episode == nil || $0.number == episode }.map { (one.number, $0.number) }
    })
  }

  /// What a card plays, as the other sources see it.
  enum Target: Equatable {
    case film
    /// kino.pub's own numbers: its season block and the episode there.
    case episode(season: Int, episode: Int)

    /// Nil for what other sources don't carry: a concert's part, a video of several.
    init?(_ playable: any PlayableItem, of item: MediaItem) {
      if playable is Episode {
        guard let season = playable.metadata.season, let episode = playable.metadata.video else { return nil }
        self = .episode(season: season, episode: episode)
      } else if !item.isSeries, playable is MediaItem || item.isMultiVersion {
        self = .film
      } else {
        return nil
      }
    }
  }

  private func video(for target: Target) async -> ExternalVideo? {
    switch target {
    case .film:
      await title.prepare(from: sourceID, kinoSeason: nil)
      return await title.playCopy(from: sourceID)
    case let .episode(season, episode):
      await title.prepare(from: sourceID, kinoSeason: season)
      guard let official = title.officialNumbers(kinoSeason: season, episode: episode) else { return nil }
      return await title.playCopy(from: sourceID, season: official.season, episode: official.episode)
    }
  }

  /// The source failed in the player: kino.pub's own copy of the same film or episode.
  private func alternatives(for failed: any PlayableItem) -> [PlaybackAlternatives.Alternative] {
    guard let video = failed as? ExternalVideo, video.isTitle, let own = kinoPubCopy(of: video.officialEpisode)
    else { return [] }
    return [PlaybackAlternatives.Alternative(id: VersionSourceMemory.kinoPub,
                                             title: String(localized: "Player_FailurePlayOnKinoPub")) {
      .play(own, .media)
    }]
  }

  /// The next episode where this one played; kino.pub's when the source hasn't got it.
  private func next(after finished: any PlayableItem) async -> PlaybackAlternatives.Outcome? {
    guard let current = (finished as? ExternalVideo)?.officialEpisode else { return nil }
    let policy = PlaybackPreferences.policy
    if policy.autoPlayNextSeason { await title.ensureOfficialSeasonSchedule(current.season + 1) }
    guard let next = OfficialEpisodeAdvance.next(afterSeason: current.season, episode: current.episode,
                                                 schedule: title.officialEpisodes, policy: policy) else { return nil }
    if VersionSourceMemory.last(for: title.mediaItem.id) == sourceID {
      if let video = await title.playCopy(from: sourceID, season: next.season, episode: next.episode) {
        return .play(video, .trailer)
      }
      VersionSourceStore.shared.noteStandIn(VersionSourceMemory.kinoPub, for: title.mediaItem.id)
    }
    return kinoPubCopy(of: next).map { .play($0, .media) }
  }

  private func kinoPubCopy(of numbers: (season: Int, episode: Int)?) -> (any PlayableItem)? {
    if let numbers { return title.kinoPubEpisode(season: numbers.season, episode: numbers.episode) }
    let item = title.mediaItem
    return item.isSeries || (item.videos ?? []).isEmpty ? nil : item
  }

  /// `work`'s answer, or nil once the budget is spent.
  private static func withinBudget(_ work: @escaping @MainActor () async -> ExternalVideo?) async -> ExternalVideo? {
    let lookup = Task { @MainActor in await work() }
    let timer = Task { @MainActor in
      try? await Task.sleep(for: budget)
      if !Task.isCancelled { lookup.cancel() }
    }
    defer { timer.cancel() }
    return await withTaskCancellationHandler {
      let video = await lookup.value
      // Spent: an answer that came with the cancel is late.
      return lookup.isCancelled ? nil : video
    } onCancel: {
      lookup.cancel()
    }
  }
}

extension PlayableItem {
  /// How the player opens this film or episode: another source's copy comes through the
  /// trailer route (`PlayerManager.externalTitle`), kino.pub's own through `.media`.
  var titleWatchMode: WatchMode { self is ExternalVideo ? .trailer : .media }
}

extension Route {
  /// The player for a film or episode a card resolved to, whichever source has it.
  static func titlePlayer(_ item: any PlayableItem, token: UUID) -> Route {
    item.titleWatchMode == .trailer ? .trailerPlayer(item, token: token) : .player(item, token: token)
  }
}
