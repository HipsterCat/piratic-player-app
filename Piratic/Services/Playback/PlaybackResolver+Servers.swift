//
//  PlaybackResolver+Servers.swift
//  Piratic
//

import CoreMediaServers
import ProviderPlex
import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// Which connected source has an episode (TMDB / TVmaze numbering): the viewer's servers and
/// soap4.me. A value, so the episode rail redraws when a source answers.
struct ConnectedEpisodes {
  /// Service ids by `Soap4meSource.episodeKey`.
  var servers: [String: [String]] = [:]
  /// Кинопаб's, on a page opened without it.
  var kinoPub: Set<String> = []
  var soap4me: [String: [Soap4mePlayback.File]] = [:]
  /// The source last picked for the title goes first, as with the page's main Play.
  var last: String?

  func source(season: Int, episode: Int) -> String? {
    let key = Soap4meSource.episodeKey(season: season, episode: episode)
    let ids = (servers[key] ?? []) + (kinoPub.contains(key) ? [VersionSourceMemory.kinoPub] : [])
      + (soap4me[key]?.isEmpty == false ? ["soap4me"] : [])
    return ids.first { $0 == last } ?? ids.first
  }

  static func index(_ titles: [MediaServerTitle]) -> [String: [String]] {
    var index: [String: [String]] = [:]
    for title in titles {
      let id = title.source.kind.rawValue
      for file in title.episodes {
        // One file may hold several episodes.
        for number in file.episode...max(file.episode, file.lastEpisode ?? file.episode) {
          let key = Soap4meSource.episodeKey(season: file.season, episode: number)
          if index[key]?.contains(id) != true { index[key, default: []].append(id) }
        }
      }
    }
    return index
  }
}

/// The viewer's own servers: Plex, Jellyfin, Emby.
extension PlaybackResolver {
  struct ServerFileKey: Hashable {
    let sourceID: String
    let season: Int?
    let episode: Int?
  }

  enum ServerFile: Equatable {
    case checking, missing, noAnswer
    /// Its files there, never empty.
    case found([MediaServerCopy])
  }

  /// The title's ids as they come in: kino.pub's, the linked TMDB title, the worker's.
  var currentServerIDs: MediaServerIDs? {
    guard let identity else { return nil }
    let ids = externalMetadata.catalogIDs
    return MediaServerIDs(imdb: identity.imdb ?? externalMetadata.linkedIMDb ?? externalMetadata.tmdbIMDb ?? ids["imdb"],
                          linkedTMDB: identity.linkedTMDB, tmdb: externalMetadata.tmdbId,
                          tvdb: ids["tvdb"].flatMap(Int.init), plex: externalMetadata.plexID, isSeries: identity.isSeries)
  }

  /// Looks the title up on the viewer's servers, again when another of its ids turned up. What
  /// is kept of their libraries answers first, the servers themselves correct it.
  func loadServerTitles() {
    guard let ids = currentServerIDs, ids != serverIDs, !TVSourceStore.shared.servers.isEmpty else { return }
    serverIDs = ids
    track { [weak self] in
      await MediaServers.shared.readKept()
      if let self, self.serverIDs == ids, self.allServerTitles.isEmpty {
        self.setServerTitles(MediaServers.shared.knownTitles(for: ids))
      }
      let found = await MediaServers.shared.titles(for: ids)
      guard let self, self.serverIDs == ids else { return }
      self.setServerTitles(found)
    }
  }

  /// The same, answered before it returns: a card's Play waits for it. `sourceID`: a server
  /// of this service known to have the title is enough, none is asked.
  func findServerTitles(on sourceID: String? = nil) async {
    guard let ids = currentServerIDs, ids != serverIDs else { return }
    serverIDs = ids
    await MediaServers.shared.readKept()
    let known = MediaServers.shared.knownTitles(for: ids)
    if let sourceID, known.contains(where: { $0.source.kind.rawValue == sourceID }) { return setServerTitles(known) }
    setServerTitles(await MediaServers.shared.titles(for: ids))
  }

  /// The title on every server, by their own answers.
  func askEveryServer() async {
    guard let ids = currentServerIDs else { return }
    serverIDs = ids
    setServerTitles(await MediaServers.shared.titles(for: ids))
  }

  /// What was known of the title turned out wrong: the servers are asked.
  private func findServerTitlesAgain() async {
    guard let ids = currentServerIDs else { return }
    serverIDs = ids
    // A series' episodes are read with it; a film's file is only missed when it is opened.
    setServerTitles(await MediaServers.shared.titles(for: ids, rereading: !ids.isSeries))
  }

  /// A server was connected or signed out while the page is open.
  func serversChanged() {
    serverIDs = nil
    if TVSourceStore.shared.servers.isEmpty { setServerTitles([]) } else { loadServerTitles() }
  }

  func setServerTitles(_ found: [MediaServerTitle]) {
    guard found != allServerTitles else { return }
    let before = allServerTitles
    allServerTitles = found
    // The files of what is still the same item stay: the row does not go back to «Проверяю».
    serverFiles = serverFiles.filter { key, _ in
      func holder(_ titles: [MediaServerTitle]) -> [String]? {
        titles.first { $0.source.kind.rawValue == key.sourceID && !$0.items(season: key.season, episode: key.episode).isEmpty }
          .map { [$0.source.id.uuidString] + $0.items(season: key.season, episode: key.episode) }
      }
      guard let now = holder(found) else { return false }
      return now == holder(before)
    }
    serverEpisodes = ConnectedEpisodes.index(found)
    var kinds = Set<TVSource.Kind>()
    serverTitles = found.filter { kinds.insert($0.source.kind).inserted }
  }

  /// What the episode rail and list play when Кинопаб lacks an episode.
  var connectedEpisodes: ConnectedEpisodes {
    ConnectedEpisodes(servers: serverEpisodes, soap4me: canPlayFromSoap4me ? soap4meFiles : [:],
                      last: VersionSourceMemory.last(for: titleID))
  }

  /// The server of this service that has the film or the episode: the one it was last played
  /// from, else the first.
  func serverTitle(_ sourceID: String, season: Int?, episode: Int?) -> MediaServerTitle? {
    let holders = allServerTitles.filter {
      $0.source.kind.rawValue == sourceID && !$0.items(season: season, episode: episode).isEmpty
    }
    guard holders.count > 1, let played = MediaServerPicks.shared.played(for: titleID) else { return holders.first }
    return holders.first { $0.source.id == played.serverID } ?? holders.first
  }

  func serverHas(_ sourceID: String, season: Int?, episode: Int?) -> Bool {
    serverTitle(sourceID, season: season, episode: episode) != nil
  }

  /// The seasons of a series on this service, and how many episodes `season` has there.
  func serverExtent(_ sourceID: String, season: Int) -> (seasons: [Int], episodes: Int) {
    let episodes = allServerTitles.filter { $0.source.kind.rawValue == sourceID }.flatMap(\.episodes)
    let numbers = episodes.filter { $0.season == season }
      .flatMap { Array($0.episode...max($0.episode, $0.lastEpisode ?? $0.episode)) }
    return (Set(episodes.map(\.season)).filter { $0 > 0 }.sorted(), Set(numbers).count)
  }

  /// What the server's Play opens of the film or episode: the file and the picture asked for.
  /// Nil until `probeServers` has its answer.
  func serverOpening(_ sourceID: String, season: Int?, episode: Int?) -> (copy: MediaServerCopy, quality: MediaServerQuality?)? {
    let key = ServerFileKey(sourceID: sourceID, season: season, episode: episode)
    guard case .found(let copies) = serverFiles[key],
          let opening = MediaServers.opening(of: copies, titleID: titleID) else { return nil }
    guard let source = serverTitle(sourceID, season: season, episode: episode)?.source,
          (TVSourceStore.shared.source(id: source.id) ?? source).place == .relay else { return opening }
    // Plex's relay sends its own small picture, whatever was asked for.
    return (opening.copy, PlexServerClient.relayQuality(for: opening.copy))
  }

  /// Asks every server what file it has of the film or this episode: quality, voices,
  /// subtitles, for its row in «Выберите версию». What is known of the files is shown at once,
  /// then the server's answer. `only`: one service, the one Play opens.
  func probeServers(season: Int?, episode: Int?, only service: String? = nil) {
    for title in serverTitles where service == nil || title.source.kind.rawValue == service {
      let sourceID = title.source.kind.rawValue
      let key = ServerFileKey(sourceID: sourceID, season: season, episode: episode)
      // One that did not answer is asked again with the next opening.
      switch serverFiles[key] {
      case .checking, .missing, .found: continue
      case .noAnswer, nil: break
      }
      guard let holder = serverTitle(sourceID, season: season, episode: episode) else {
        serverFiles[key] = .missing
        continue
      }
      let known = MediaServers.shared.knownCopies(of: holder, season: season, episode: episode)
      serverFiles[key] = known.isEmpty ? .checking : .found(known)
      track { [weak self] in
        let answer: ServerFile
        do {
          let copies = try await MediaServers.shared.copies(of: holder, season: season, episode: episode)
          answer = copies.isEmpty ? .missing : .found(copies)
        } catch {
          answer = .noAnswer
        }
        // Another id of the same title may have come meanwhile; the file is still its own.
        guard let self, self.allServerTitles.contains(holder) else { return }
        self.serverFiles[key] = answer
      }
    }
  }

  /// The film or an episode (TMDB / TheTVDB numbering) from the viewer's server. `file`: the
  /// one of its files picked in «Выберите версию».
  func serverPlay(_ sourceID: String, season: Int? = nil, episode: Int? = nil,
                  file: MediaServerCopy? = nil) async -> ServerPlayOutcome {
    if let file { MediaServerPicks.shared.record(file, for: titleID) }
    // A file picked by hand is that file; without a pick the copy on the device is it.
    if file == nil, let kept = downloadedCopy(from: sourceID, season: season, episode: episode) { return .play(kept) }
    let first = await openOnServer(sourceID, season: season, episode: episode)
    guard case .failed(let failure) = first, failure.reason == .noFile else { return first }
    // Opened by what was known of the server: the file was added anew, or the episode is new.
    let before = serverTitle(sourceID, season: season, episode: episode)
    await findServerTitlesAgain()
    guard let now = serverTitle(sourceID, season: season, episode: episode), now != before else { return first }
    return await openOnServer(sourceID, season: season, episode: episode)
  }

  private func openOnServer(_ sourceID: String, season: Int?, episode: Int?) async -> ServerPlayOutcome {
    guard let item = self.title?.mediaItem,
          let title = serverTitle(sourceID, season: season, episode: episode) else {
      return .failed(ServerPlayFailure(source: TVSource.Kind(rawValue: sourceID)?.title ?? sourceID, reason: .noFile))
    }
    guard await MediaServers.shared.answers(title.source) else {
      return .failed(ServerPlayFailure(source: title.source.kind.title, reason: .noAnswer))
    }
    switch await MediaServers.shared.video(of: title, item: item, season: season, episode: episode) {
    case .play(let video): return .play(asTitle(video, season: season, episode: episode))
    case .failed(let failure): return .failed(failure)
    }
  }

  /// A mark the viewer set by hand goes to their servers too. `episodes`: kino.pub's own
  /// numbers, nil for a film. One whose official number is unknown is left out, never guessed.
  func markOnServers(watched: Bool, episodes: [(season: Int, episode: Int)]? = nil) {
    let titles = allServerTitles
    guard !titles.isEmpty else { return }
    guard let episodes else { return MediaServers.shared.setWatched(watched, titles: titles) }
    guard let title else { return }
    // The viewer's own act: it holds the title and runs to its end after Back.
    Task { @MainActor in
      for season in Set(episodes.map(\.season)).sorted() { await title.ensureOfficialSeasonSchedule(season) }
      let official = episodes.compactMap { title.officialNumbers(kinoSeason: $0.season, episode: $0.episode) }
      guard !official.isEmpty else { return }
      MediaServers.shared.setWatched(watched, titles: titles, episodes: official)
    }
  }

  /// The episode a series' row of this service opens: the one Кинопаб's Play would; without
  /// Кинопаб the one after what was last watched here, among the server's own.
  func serverEpisodeToPlay(_ sourceID: String) -> (season: Int, episode: Int)? {
    if let numbers = title?.primaryEpisodeNumbers { return numbers }
    let keys = allServerTitles.filter { $0.source.kind.rawValue == sourceID }.flatMap(\.episodes)
      .map { "\($0.season)x\($0.episode)" }
    return Self.episodeToPlay(in: keys, last: ExternalTitleProgress.last(titleID: titleID))
  }
}

/// The viewer's servers of one kind: Plex, Jellyfin or Emby.
struct ServerPlaybackSource: PlaybackSource {
  /// `TVSource.Kind`'s, and its plugin's in `MediaServerPlugins`.
  let id: String
  var name: String { TVSource.Kind(rawValue: id)?.title ?? id }
  var keyPrefix: String { "\(id)-" }
  /// They hold what the viewer downloaded themselves.
  let tier = 1

  @MainActor var isConnected: Bool { TVSourceStore.shared.servers.contains { $0.kind.rawValue == id } }
  @MainActor func answers() async -> Bool { await MediaServers.shared.answers(id) }
  @MainActor var noAnswerText: String { String(format: String(localized: "ServerPlay_NoAnswer"), name) }

  @MainActor func find(_ identity: MediaIdentity, in resolver: PlaybackResolver, loadOffers: @MainActor () async -> Void) async {
    await resolver.findServerTitles(on: id)
  }

  @MainActor func finishFinding(_ identity: MediaIdentity, in resolver: PlaybackResolver,
                                loadOffers: @MainActor () async -> Void) async {
    if resolver.serverTitles.isEmpty { await resolver.findServerTitles() }
  }

  @MainActor func plays(_ offer: WatchOffer, in resolver: PlaybackResolver) -> Bool { !titles(in: resolver).isEmpty }

  @MainActor func has(season: Int, episode: Int, in resolver: PlaybackResolver) -> Bool? {
    resolver.serverTitles.isEmpty ? nil : resolver.serverHas(id, season: season, episode: episode)
  }

  @MainActor func episodes(in resolver: PlaybackResolver) -> [EpisodeSchedule] {
    titles(in: resolver).flatMap(\.episodes).flatMap { file in
      (file.episode...max(file.episode, file.lastEpisode ?? file.episode)).map {
        EpisodeSchedule(episodeNumber: $0, seasonNumber: file.season)
      }
    }
  }

  @MainActor private func titles(in resolver: PlaybackResolver) -> [MediaServerTitle] {
    resolver.serverTitles.filter { $0.source.kind.rawValue == id }
  }

  @MainActor func play(season: Int?, episode: Int?, in resolver: PlaybackResolver) async -> SourcePlayOutcome {
    switch await resolver.serverPlay(id, season: season, episode: episode) {
    case .play(let video): .play(video)
    case .failed(let failure): .failed(failure.text)
    }
  }

  @MainActor func hasDownloads(in resolver: PlaybackResolver) -> Bool { !titles(in: resolver).isEmpty }

  @MainActor func hasDownload(season: Int?, episode: Int?, in resolver: PlaybackResolver) -> Bool {
    resolver.serverHas(id, season: season, episode: episode)
  }

  @MainActor func download(season: Int?, episode: Int?, maxLines: Int?, withSubtitles: Bool,
                           in resolver: PlaybackResolver) async -> SourceDownloadOutcome {
    if resolver.serverTitle(id, season: season, episode: episode) == nil { await resolver.askEveryServer() }
    guard let item = resolver.title?.mediaItem,
          let holder = resolver.serverTitle(id, season: season, episode: episode) else { return .failed(nil) }
    switch await MediaServers.shared.download(of: holder, item: item, season: season, episode: episode,
                                              maxLines: maxLines, withSubtitles: withSubtitles) {
    case .success(let stream): return .found(stream)
    case .failure(let failure): return .failed(failure)
    }
  }

  /// The key of the server the file lies on, as the server is connected now.
  @MainActor func downloadHeaders(for url: URL) -> [String: String] {
    guard let server = TVSourceStore.shared.servers.first(where: {
      $0.kind.rawValue == id && $0.url.host() == url.host() && $0.url.port == url.port
    }), let token = server.token else { return [:] }
    return switch server.kind {
    case .plex: ["X-Plex-Token": token]
    case .emby: ["X-Emby-Token": token]
    // Jellyfin 12 answers 401 to the old header names (checked on 12.4).
    default: ["Authorization": "MediaBrowser Token=\"\(token)\""]
    }
  }
}
