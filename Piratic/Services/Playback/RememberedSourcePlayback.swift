//
//  RememberedSourcePlayback.swift
//  Piratic
//

import CoreMediaServers
import Foundation
import KinoPubBackend
import KinoPubCards
import OSLog
import PiraticLogging
import PiraticUI

/// The source a card goes on in gave nothing. The other sources that have the title are asked
/// for with `PlaybackAlternatives` by a `DeferredCardPlayback` of the card.
struct SourceUnavailable: LocalizedError {
  /// Why, by its real reason.
  let text: String
  var errorDescription: String? { text }
}

/// **A card's Play in the source the title was last watched from.** The title page knows its
/// sources because it loads them all; a card has no page, so this asks only the one
/// remembered (`VersionSourceMemory`), through a title without a page (`RememberedTitle`).
/// When that source gives nothing in time — signed out of it on this device, the episode
/// missing there, a server off — the viewer is told so and picks another; nothing else plays
/// by itself (Sasha, 2026-12-25: «не знаем где откроется и откроется ли»).
///
/// It lives as long as the player may need it (`PlaybackAlternatives.setCard`): for the other
/// sources when this one fails, and for the next episode.
@MainActor
final class RememberedSourcePlayback {
  /// The longest a card waits for the source.
  static let budget: Swift.Duration = .seconds(10)

  /// What Play on a card opens.
  enum Answer {
    /// Кинопаб's own: no other source is remembered, or the title is downloaded.
    case own
    case copy(ExternalVideo)
    case unavailable(SourceUnavailable)
  }

  private enum Found {
    case play(ExternalVideo)
    case failed(String)
  }

  /// The official season and episode; nil for a film.
  typealias Numbers = (season: Int, episode: Int)

  private let sourceID: String
  private let title: RememberedTitle
  /// Кинопаб's own copy of what the card plays, as its answer comes.
  private var kinoPub: (@MainActor () async -> (any PlayableItem)?)?
  /// What was to play when the source gave nothing.
  private var wanted: Numbers?

  private init(sourceID: String, item: MediaItem, kinoPub: (@MainActor () async -> (any PlayableItem)?)?) {
    self.sourceID = sourceID
    self.kinoPub = kinoPub
    title = RememberedTitle(item)
  }

  /// The source a card of this title goes on in, when it is not Кинопаб.
  static func source(for titleID: Int) -> String? {
    VersionSourceMemory.last(for: titleID).flatMap { $0 == VersionSourceMemory.kinoPub ? nil : $0 }
  }

  /// The remembered source's copy of `playable`, the film or episode of `item` a card plays.
  static func open(_ item: MediaItem, playing playable: any PlayableItem,
                   kinoPub: @escaping @MainActor () async -> (any PlayableItem)?) async -> Answer {
    guard let sourceID = source(for: item.id), let target = Target(playable, of: item) else { return .own }
    // A downloaded copy plays from the device, as «Продолжить» on the page does.
    let place = playable.metadata
    if let kept = AppContext.shared.downloadsCenter
      .downloadedTitle(itemID: item.id, season: place.season, video: place.video) {
      return kept.meta.asExternalVideo(at: kept.localURL).map(Answer.copy) ?? .own
    }
    let playback = RememberedSourcePlayback(sourceID: sourceID, item: item, kinoPub: kinoPub)
    return await playback.answer { await playback.find(target) }
  }

  /// The film or the episode a viewer's own server would go on with, from that server and
  /// its place there.
  static func open(_ place: MediaServerPlace, on source: TVSource, item: MediaItem,
                   kinoPub: (@MainActor () async -> (any PlayableItem)?)?) async -> Answer {
    let sourceID = source.kind.rawValue
    let playback = RememberedSourcePlayback(sourceID: sourceID, item: item, kinoPub: kinoPub)
    if let season = place.season, let episode = place.episode { playback.wanted = (season, episode) }
    return await playback.answer {
      if let kept = playback.title.resolver.downloadedCopy(from: sourceID, season: place.season, episode: place.episode) {
        return .play(kept)
      }
      guard await MediaServers.shared.answers(source) else { return .failed(Self.noAnswer(sourceID)) }
      await playback.title.prepare(place, on: source)
      return await playback.play(from: sourceID, playback.wanted)
    }
  }

  private func answer(_ work: @escaping @MainActor () async -> Found) async -> Answer {
    let started = ContinuousClock.now
    let found = await Self.withinBudget(work)
    guard !Task.isCancelled else { return .unavailable(SourceUnavailable(text: Self.noAnswer(sourceID))) }
    PlaybackAlternatives.shared.setCard(titleID: title.mediaItem.id,
                                        provider: { self.alternatives(for: $0) },
                                        advance: { await self.next(after: $0) },
                                        series: .init(title: title) { await self.open($1, $2, insteadOf: $0) })
    let took = String(describing: started.duration(to: .now))
    switch found {
    case .play(let video):
      Logger.app.notice("card play: item \(self.title.mediaItem.id) goes on from \(self.sourceID, privacy: .public) after \(took, privacy: .public)")
      SubtitlePool.shared.attach(title.resolver)
      return .copy(video)
    case .failed(let text):
      Logger.app.notice("card play: item \(self.title.mediaItem.id) has no copy on \(self.sourceID, privacy: .public) after \(took, privacy: .public)")
      return .unavailable(SourceUnavailable(text: text))
    case nil:
      Logger.app.notice("card play: item \(self.title.mediaItem.id) got no answer from \(self.sourceID, privacy: .public) in \(took, privacy: .public)")
      return .unavailable(SourceUnavailable(text: Self.noAnswer(sourceID)))
    }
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
    // What is known of the one server is enough to play, not to mark on every one.
    await title.resolver.askEveryServer()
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

  // MARK: - Finding

  private func find(_ target: Target) async -> Found {
    guard Self.isConnected(sourceID) else {
      return .failed(String(format: String(localized: "SourceUnavailable_NotConnected"), VersionSourceMemory.name(of: sourceID)))
    }
    if MediaServers.sourceIDs.contains(sourceID), await !MediaServers.shared.answers(sourceID) {
      return .failed(Self.noAnswer(sourceID))
    }
    switch target {
    case .film:
      await title.prepare(from: sourceID, kinoSeason: nil)
      return await play(from: sourceID, nil)
    case let .episode(season, episode):
      await title.prepare(from: sourceID, kinoSeason: season)
      guard let official = title.officialNumbers(kinoSeason: season, episode: episode) else { return .failed(Self.noVideo(sourceID)) }
      wanted = official
      return await play(from: sourceID, official)
    }
  }

  private func play(from sourceID: String, _ numbers: Numbers?) async -> Found {
    let resolver = title.resolver
    if !Self.usesFixtureStream {
      if MediaServers.sourceIDs.contains(sourceID) {
        switch await resolver.serverPlay(sourceID, season: numbers?.season, episode: numbers?.episode) {
        case .play(let video): return .play(video)
        case .failed(let failure): return .failed(failure.text)
        }
      }
      if sourceID == "filmix", resolver.filmixPost != nil {
        let outcome = await resolver.filmixPlay(season: numbers?.season, episode: numbers?.episode)
        return outcome.video.map(Found.play) ?? .failed(outcome.failure ?? Self.noVideo(sourceID))
      }
    }
    let video = await title.playCopy(from: sourceID, season: numbers?.season, episode: numbers?.episode)
    if video == nil, resolver.addonAnswer(sourceID, season: numbers?.season, episode: numbers?.episode) == .noAnswer {
      return .failed(Self.noAnswer(sourceID))
    }
    return video.map(Found.play) ?? .failed(Self.noVideo(sourceID))
  }

  /// `-PIRATICFixtureSourceStream` stands in for every source.
  private static var usesFixtureStream: Bool {
#if DEBUG
    DebugLaunch.fixtureSourceStream != nil
#else
    false
#endif
  }

  /// Set up on this device: the pick may have come from another one.
  static func isConnected(_ sourceID: String) -> Bool {
    if usesFixtureStream { return true }
    if MediaServers.sourceIDs.contains(sourceID) {
      return TVSourceStore.shared.servers.contains { $0.kind.rawValue == sourceID }
    }
    if VersionSourceMemory.isAddon(sourceID) {
      return AddonStore.shared.active.contains { $0.id.rawValue == sourceID && $0.provider != nil }
    }
    switch sourceID {
    case "soap4me": return PlaybackResolver.hasSoap4meAccess
    // Filmix plays for a guest too; VK Видео and Rutube need no account.
    case "filmix", "vkvideo", "rutube": return true
    default: return LampacAccount.storedServer != nil
    }
  }

  static func noAnswer(_ sourceID: String) -> String {
    let format = MediaServers.sourceIDs.contains(sourceID) ? String(localized: "ServerPlay_NoAnswer")
      : String(localized: "SourceUnavailable_NoAnswer")
    return String(format: format, VersionSourceMemory.name(of: sourceID))
  }

  static func noVideo(_ sourceID: String) -> String {
    String(format: String(localized: "SourceUnavailable_NoVideo"), VersionSourceMemory.name(of: sourceID))
  }

  // MARK: - Other sources

  /// This source failed, before the player or in it: the viewer's other servers that are known
  /// to have the same film or episode, then Кинопаб.
  private func alternatives(for failed: any PlayableItem) -> [PlaybackAlternatives.Alternative] {
    let video = failed as? ExternalVideo
    guard video?.isTitle ?? true else { return [] }
    let numbers = video.map(\.officialEpisode) ?? wanted
    // A series' episode without its official numbers is one only Кинопаб can name.
    let isKnown = !title.mediaItem.isSeries || numbers != nil
    let failedID = video.flatMap { VersionSourceMemory.id(forSourceKey: $0.sourceKey) } ?? sourceID
    var found: [PlaybackAlternatives.Alternative] = []
    if isKnown, let ids = title.resolver.currentServerIDs {
      let known = MediaServers.shared.knownTitles(for: ids)
      var kinds = Set([failedID])
      for server in known where !server.items(season: numbers?.season, episode: numbers?.episode).isEmpty {
        let id = server.source.kind.rawValue
        guard kinds.insert(id).inserted else { continue }
        found.append(.init(id: id, title: String(format: String(localized: "Player_FailurePlayOn"), server.source.kind.title),
                           needsPick: true) {
          self.title.resolver.setServerTitles(known)
          switch await self.play(from: id, numbers) {
          case .play(let video):
            self.standIn(id)
            return .play(video, .trailer)
          case .failed(let text): return .failed(text)
          }
        })
      }
    }
    let isWanted = numbers?.season == wanted?.season && numbers?.episode == wanted?.episode
    if !title.isExternal, failedID != VersionSourceMemory.kinoPub, (isWanted && kinoPub != nil) || kinoPubCopy(of: numbers) != nil {
      found.append(.init(id: VersionSourceMemory.kinoPub, title: String(localized: "Player_FailurePlayOnKinoPub"), needsPick: true) {
        // Кинопаб's fresh answer has fresh links; the kept title's may be old.
        let fresh = isWanted ? await self.kinoPub?() : nil
        guard let own = fresh ?? self.kinoPubCopy(of: numbers) else { return .failed("No playable link for this item".localized) }
        self.standIn(VersionSourceMemory.kinoPub)
        return .play(own, .media)
      })
    }
    return found
  }

  /// The other source plays this once: the title goes on in its own when that is back. With
  /// the own one not set up on this device, the pick is the new place to go on.
  private func standIn(_ sourceID: String) {
    guard Self.isConnected(self.sourceID) else { return }
    VersionSourceStore.shared.noteStandIn(sourceID, for: title.mediaItem.id)
  }

  /// The next episode where this one played. The source hasn't got it: the player says so and
  /// offers the others, as at a card's Play.
  private func next(after finished: any PlayableItem) async -> PlaybackAlternatives.Outcome? {
    guard let current = (finished as? ExternalVideo)?.officialEpisode else { return nil }
    let policy = PlaybackPreferences.policy
    if policy.autoPlayNextSeason { await title.ensureOfficialSeasonSchedule(current.season + 1) }
    guard let next = OfficialEpisodeAdvance.next(afterSeason: current.season, episode: current.episode,
                                                 schedule: title.officialEpisodes, policy: policy) else { return nil }
    let own = title.kinoPubEpisode(season: next.season, episode: next.episode)
    guard VersionSourceMemory.last(for: title.mediaItem.id) == sourceID else { return own.map { .play($0, .media) } }
    switch await play(from: sourceID, next) {
    case .play(let video): return .play(video, .trailer)
    case .failed(let text):
      guard let own else { return nil }
      wanted = next
      kinoPub = nil
      let card = MediaCard(episode: own, title: title.mediaItem.displayTitle)
      return .play(DeferredCardPlayback(card: card, failure: SourceUnavailable(text: text)), .media)
    }
  }

  /// Another episode of the series, from the source `playing` came from.
  private func open(_ season: Int, _ episode: Int, insteadOf playing: ExternalVideo) async -> PlaybackAlternatives.Outcome {
    let id = VersionSourceMemory.id(forSourceKey: playing.sourceKey) ?? sourceID
    // Its name and Кинопаб's place for it come with the season.
    await title.ensureOfficialSeasonSchedule(season)
    switch await play(from: id, (season, episode)) {
    case .play(let video): return .play(video, .trailer)
    case .failed(let text): return .failed(text)
    }
  }

  private func kinoPubCopy(of numbers: Numbers?) -> (any PlayableItem)? {
    if let numbers { return title.kinoPubEpisode(season: numbers.season, episode: numbers.episode) }
    let item = title.mediaItem
    return item.isSeries || (item.videos ?? []).isEmpty ? nil : item
  }

  /// `work`'s answer, or nil once the budget is spent.
  private static func withinBudget(_ work: @escaping @MainActor () async -> Found) async -> Found? {
    let lookup = Task { @MainActor in await work() }
    let timer = Task { @MainActor in
      try? await Task.sleep(for: budget)
      if !Task.isCancelled { lookup.cancel() }
    }
    defer { timer.cancel() }
    return await withTaskCancellationHandler {
      let found = await lookup.value
      // Spent: an answer that came with the cancel is late.
      return lookup.isCancelled ? nil : found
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
