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

/// What a list knows a viewer's server by: its service («plex»), or, where two servers of one
/// service have the same film or episodes, that very server («plex@…»). What is remembered of a
/// title and kept on the device names the service alone: the server's id is this device's own.
struct ServerSourceID: Hashable {
  let service: String
  var serverID: UUID?

  init(_ source: TVSource, separately: Bool) {
    service = source.kind.rawValue
    serverID = separately ? source.id : nil
  }

  init(service: String) { self.service = service }

  /// Nil for a source that is not a server.
  init?(_ id: String) {
    let parts = id.split(separator: "@", maxSplits: 1).map(String.init)
    guard let service = parts.first, MediaServers.sourceIDs.contains(service) else { return nil }
    self.service = service
    guard parts.count > 1 else { return }
    guard let serverID = UUID(uuidString: parts[1]) else { return nil }
    self.serverID = serverID
  }

  var id: String { serverID.map { "\(service)@\($0.uuidString)" } ?? service }

  func covers(_ source: TVSource) -> Bool {
    source.kind.rawValue == service && (serverID == nil || serverID == source.id)
  }

  static func covers(_ id: String, _ source: TVSource) -> Bool { ServerSourceID(id)?.covers(source) == true }

  /// `id` without the server: any other source's id as it is.
  static func service(of id: String) -> String { ServerSourceID(id)?.service ?? id }

  /// Whether the row `id` is the source `remembered` for the title: of two servers of that
  /// service, the one it was played from.
  @MainActor
  static func isRemembered(_ id: String, as remembered: String?, titleID: Int?) -> Bool {
    guard let remembered else { return false }
    guard id != remembered else { return true }
    guard let server = ServerSourceID(id), server.service == remembered, let serverID = server.serverID else { return false }
    return titleID.flatMap { MediaServerPicks.shared.played(for: $0) }?.serverID == serverID
  }
}

/// A server's card in «Где смотреть» and its row in «Выберите версию».
struct ServerRow: Hashable {
  let id: String
  let title: MediaServerTitle
}

extension TVSource {
  /// The service and the server's own name: «Plex · Гостиная» (Sasha 2027-01-01: «не просто какой
  /// то желлифин а вот этот вот»). A name that says the service already stands alone.
  var label: String {
    let own = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !own.isEmpty else { return kind.title }
    return own.localizedCaseInsensitiveContains(kind.title) ? own : "\(kind.title) · \(own)"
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
    if let sourceID, known.contains(where: { ServerSourceID.covers(sourceID, $0.source) }) { return setServerTitles(known) }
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
      guard let now = Self.fileHolder(key, in: found) else { return false }
      return now == Self.fileHolder(key, in: before)
    }
    serverEpisodes = ConnectedEpisodes.index(found)
    serverRows = Self.rows(of: found)
    var kinds = Set<TVSource.Kind>()
    serverTitles = found.filter { kinds.insert($0.source.kind).inserted }
  }

  /// The server and its items `key`'s files are read from.
  private static func fileHolder(_ key: ServerFileKey, in titles: [MediaServerTitle]) -> [String]? {
    titles.first { ServerSourceID.covers(key.sourceID, $0.source) && !$0.items(season: key.season, episode: key.episode).isEmpty }
      .map { [$0.source.id.uuidString] + $0.items(season: key.season, episode: key.episode) }
  }

  /// A row a service; a row each for two servers of one service that have the same film or
  /// episodes. Servers that share a series out between them stay one row, with every episode.
  static func rows(of titles: [MediaServerTitle]) -> [ServerRow] {
    var separate = Set<TVSource.Kind>()
    for (kind, own) in Dictionary(grouping: titles, by: \.source.kind) where own.count > 1 {
      var seen = Set<String>()
      let doubled = own.contains { title in
        let episodes = Set(ConnectedEpisodes.index([title]).keys)
        defer { seen.formUnion(episodes) }
        return episodes.isEmpty || !seen.isDisjoint(with: episodes)
      }
      if doubled { separate.insert(kind) }
    }
    var listed = Set<String>()
    return titles.compactMap { title in
      let id = ServerSourceID(title.source, separately: separate.contains(title.source.kind)).id
      return listed.insert(id).inserted ? ServerRow(id: id, title: title) : nil
    }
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
      ServerSourceID.covers(sourceID, $0.source) && !$0.items(season: season, episode: episode).isEmpty
    }
    guard holders.count > 1, let played = MediaServerPicks.shared.played(for: titleID) else { return holders.first }
    return holders.first { $0.source.id == played.serverID } ?? holders.first
  }

  func serverHas(_ sourceID: String, season: Int?, episode: Int?) -> Bool {
    serverTitle(sourceID, season: season, episode: episode) != nil
  }

  /// The seasons of a series on this service, and how many episodes `season` has there.
  func serverExtent(_ sourceID: String, season: Int) -> (seasons: [Int], episodes: Int) {
    let episodes = allServerTitles.filter { ServerSourceID.covers(sourceID, $0.source) }.flatMap(\.episodes)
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
    var ids = serverRows.map(\.id)
    if let service { ids = [service] + ids.filter { $0 != service && ServerSourceID.service(of: $0) == service } }
    for sourceID in ids {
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
        // The title was looked up again meanwhile: the answer stands while it is of the same
        // item. Comparing the whole title dropped it when Plex had only moved to another address
        // or the series had got an episode, and the row stayed «Проверяю…» for good.
        guard let self, let now = Self.fileHolder(key, in: self.allServerTitles),
              now == [holder.source.id.uuidString] + holder.items(season: season, episode: episode) else { return }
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
    if file == nil, let kept = downloadedCopy(from: ServerSourceID.service(of: sourceID), season: season, episode: episode) { return .play(kept) }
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
      return .failed(ServerPlayFailure(source: PlaybackSources.of(sourceID).name, reason: .noFile))
    }
    guard await MediaServers.shared.answers(title.source) else {
      return .failed(ServerPlayFailure(source: title.source.label, reason: .noAnswer))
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
    let keys = allServerTitles.filter { ServerSourceID.covers(sourceID, $0.source) }.flatMap(\.episodes)
      .map { "\($0.season)x\($0.episode)" }
    return Self.episodeToPlay(in: keys, last: ExternalTitleProgress.last(titleID: titleID))
  }
}

/// The viewer's servers of one kind, Plex, Jellyfin or Emby, or one of them (`ServerSourceID`).
struct ServerPlaybackSource: PlaybackSource {
  /// The service is `TVSource.Kind`'s, and its plugin's in `MediaServerPlugins`.
  let source: ServerSourceID
  var id: String { source.id }
  var name: String { TVSource.Kind(rawValue: source.service)?.title ?? source.service }
  var keyPrefix: String { "\(source.service)-" }
  /// They hold what the viewer downloaded themselves.
  let tier = 1
  let listsOwnFiles = true

  @MainActor var isConnected: Bool { TVSourceStore.shared.servers.contains(where: source.covers) }
  @MainActor func answers() async -> Bool { await MediaServers.shared.answers(id) }
  @MainActor var noAnswerText: String { String(format: String(localized: "ServerPlay_NoAnswer"), name) }

  @MainActor func find(_ identity: MediaIdentity, in resolver: PlaybackResolver, loadOffers: @MainActor () async -> Void) async {
    await resolver.findServerTitles(on: id)
  }

  @MainActor func finishFinding(_ identity: MediaIdentity, in resolver: PlaybackResolver,
                                loadOffers: @MainActor () async -> Void) async {
    if resolver.serverTitles.isEmpty { await resolver.findServerTitles() }
  }

  /// In the shape of Кинопаб's: quality, the voice, CC, once its file is known; with several
  /// files, each is a row.
  @MainActor func row(_ query: SourceQuery, in resolver: PlaybackResolver) -> VersionSource? {
    let (season, episode) = (query.season, query.episode)
    let lacksIt = episode == nil ? "VersionPicker_NoFilm".localized : "VersionPicker_NoEpisode".localized(resolver.episodeNoun)
    var row = VersionSource(
      id: id, name: label(season: season, episode: episode, in: resolver), opening: opening(season: season, episode: episode, in: resolver),
      extent: query.countsSeries ? season.flatMap { extent(season: $0, in: resolver)?.text } : nil,
      resolve: resolver.press { await open(season: season, episode: episode, in: $0) })
    guard resolver.serverHas(id, season: season, episode: episode) else {
      row.detail = lacksIt
      row.status = .missing
      return row
    }
    switch resolver.serverFiles[.init(sourceID: id, season: season, episode: episode)] {
    case .missing:
      row.detail = lacksIt
      row.status = .missing
    case .noAnswer:
      row.detail = String(localized: "VersionPicker_NoAnswer")
      row.status = .missing
    case .checking:
      row.detail = String(localized: "VersionPicker_Checking")
      row.status = .checking
    case .found(let copies):
      guard let best = MediaServerCopy.best(copies) else { break }
      row.facts = Self.facts(best, titleID: resolver.titleID, quality: best.qualityMark)
      guard copies.count > 1 else { break }
      row.files = zip(copies, MediaServerCopy.notes(copies, voices: false)).map { copy, note in
        // «HD» is said of 1080 and 720 lines alike: beside other files the smaller says its own.
        var facts = Self.facts(copy, titleID: resolver.titleID,
                               quality: copy.lines == 720 ? TitlePlaybackItems.typedQuality : copy.qualityMark)
        facts.note = note
        return VersionSourceFile(id: copy.id, edition: copy.edition, facts: facts, resolve: resolver.press {
          await $0.serverPlay(id, season: season, episode: episode, file: copy).alternative
        })
      }
    case nil:
      break
    }
    return row
  }

  /// The server the row speaks of, by name.
  @MainActor private func label(season: Int?, episode: Int?, in resolver: PlaybackResolver) -> String {
    (resolver.serverTitle(id, season: season, episode: episode) ?? titles(in: resolver).first)?.source.label ?? name
  }

  /// What the server opens without a pick: the very file and picture, with its length. Nil
  /// until it has answered (`probeServers`).
  @MainActor func opening(season: Int?, episode: Int?, in resolver: PlaybackResolver) -> TitlePlaybackFacts? {
    guard let (copy, quality) = resolver.serverOpening(id, season: season, episode: episode) else { return nil }
    var facts = Self.facts(copy, titleID: resolver.titleID,
                           quality: quality.map { TitlePlaybackFacts.mark(lines: $0.lines) } ?? copy.qualityMark)
    // A picture the server makes smaller loses its HDR.
    if quality != nil { facts.range = nil }
    facts.runtime = TitlePlaybackFacts.runtimeText(copy.duration)
    return facts
  }

  /// A file as marks: its quality and HDR, the voice it opens with, CC.
  @MainActor private static func facts(_ copy: MediaServerCopy, titleID: Int, quality: String?) -> TitlePlaybackFacts {
    var line = TitlePlaybackFacts(sourceQuality: quality, captions: copy.hasSubtitles)
    line.range = copy.range
    // The voice `MediaServers.video` asks for.
    let voice = copy.voice(picked: VersionSourceMemory.voice(for: titleID), languages: PlaybackLanguageList.languages(.audio))
    line.say(copy.openingVoice(voice))
    return line
  }

  @MainActor func extent(season: Int, in resolver: PlaybackResolver) -> SourceExtent? {
    SourceExtent(resolver.serverExtent(id, season: season), resolver.episodeNoun)
  }

  @MainActor func lead(next: EpisodeNumbers?, in resolver: PlaybackResolver) -> SourceLead? {
    var episode: EpisodeNumbers?
    if resolver.isSeriesTitle {
      guard let own = resolver.serverEpisodeToPlay(id),
            resolver.serverHas(id, season: own.season, episode: own.episode) else { return nil }
      episode = EpisodeNumbers(season: own.season, episode: own.episode)
    }
    return SourceLead(episode: episode, resolve: resolver.press { await openCard(in: $0) })
  }

  @MainActor func openCard(in resolver: PlaybackResolver) async -> PlaybackAlternatives.Outcome {
    guard resolver.isSeriesTitle else { return await open(season: nil, episode: nil, in: resolver) }
    guard let numbers = resolver.serverEpisodeToPlay(id) else {
      return .failed(String(format: String(localized: "MediaItem_ServerPlayFailed"), name))
    }
    guard resolver.serverHas(id, season: numbers.season, episode: numbers.episode) else {
      return .failed(String(format: "MediaItem_ServerNoEpisode".localized(resolver.episodeNoun), name, numbers.season, numbers.episode))
    }
    return await open(season: numbers.season, episode: numbers.episode, in: resolver)
  }

  /// With the server's own reason, and its file for another player.
  @MainActor func open(season: Int?, episode: Int?, in resolver: PlaybackResolver) async -> PlaybackAlternatives.Outcome {
    await resolver.serverPlay(id, season: season, episode: episode).alternative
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
    source.serverID == nil ? resolver.serverTitles.filter { source.covers($0.source) }
      : resolver.serverRows.filter { $0.id == id }.map(\.title)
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
      source.covers($0) && $0.url.host() == url.host() && $0.url.port == url.port
    }), let token = server.token else { return [:] }
    return switch server.kind {
    case .plex: ["X-Plex-Token": token]
    case .emby: ["X-Emby-Token": token]
    // Jellyfin 12 answers 401 to the old header names (checked on 12.4).
    default: ["Authorization": "MediaBrowser Token=\"\(token)\""]
    }
  }
}
