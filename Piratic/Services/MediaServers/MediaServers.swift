//
//  MediaServers.swift
//  Piratic
//
//  The viewer's Plex, Jellyfin and Emby servers as sources of films and series, beside soap4.me
//  and Filmix: which of them has a title, what they have of it, and the video our player
//  opens. The servers themselves are `TVSourceStore`'s (one sign-in for channels and films).
//

import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging

@MainActor
final class MediaServers {
  static let shared = MediaServers()

  /// «Где смотреть», «Выберите версию» and the remembered source know a server by its kind.
  nonisolated static let sourceIDs: Set<String> = Set([TVSource.Kind.plex, .jellyfin, .emby].map(\.rawValue))

  private struct IndexKey: Hashable {
    let sourceID: UUID
    let isSeries: Bool
  }

  /// A library is read again after this long; till then a title is looked up in memory.
  private static let freshness: TimeInterval = 10 * 60
  /// A server that did not answer is left alone for this long: every page would wait for it.
  private static let silence: TimeInterval = 60

  /// What the servers have, known between launches too.
  private let cache = MediaServerCache()
  private var loading: [IndexKey: Task<MediaServerIndex, Error>] = [:]
  private var silentUntil: [UUID: Date] = [:]
  private var answeredAt: [UUID: Date] = [:]
  private var relocating: [UUID: Task<TVSource?, Never>] = [:]
  /// When a server used away from home was last looked for nearer.
  private var lookedNearer: [UUID: Date] = [:]
  private static let nearerInterval: TimeInterval = 5 * 60
  private var marking: Task<Void, Never>?

  // MARK: - Finding

  /// Reads what is kept of the servers' libraries, so that `knownTitles` can answer.
  func readKept() async {
    await cache.load(TVSourceStore.shared.servers.map(\.id))
  }

  /// The title on every server known to have it, without asking any.
  func knownTitles(for ids: MediaServerIDs) -> [MediaServerTitle] {
    TVSourceStore.shared.servers.compactMap { knownTitle(for: ids, on: $0) }
  }

  private func knownTitle(for ids: MediaServerIDs, on source: TVSource) -> MediaServerTitle? {
    guard let items = cache.index(isSeries: ids.isSeries, on: source.id)?.value.items(for: ids), !items.isEmpty else { return nil }
    guard ids.isSeries else { return MediaServerTitle(source: source, itemIDs: items) }
    let episodes = items.flatMap { cache.episodes(ofSeries: $0, on: source.id) ?? [] }
    return episodes.isEmpty ? nil : MediaServerTitle(source: source, itemIDs: items, episodes: episodes)
  }

  /// What is known of the film's or the episode's files, the biggest picture first; empty
  /// until they were read once.
  func knownCopies(of title: MediaServerTitle, season: Int?, episode: Int?) -> [MediaServerCopy] {
    Self.sorted(title.items(season: season, episode: episode).flatMap { cache.copies(of: $0, on: title.source.id) ?? [] })
  }

  /// The title on every connected server that has it, in the order they were added. One that
  /// does not answer is still known to have what it had. `rereading`: what is known turned out
  /// wrong, the servers' lists are read again.
  func titles(for ids: MediaServerIDs, rereading: Bool = false) async -> [MediaServerTitle] {
    guard !ids.keys.isEmpty else { return [] }
    await readKept()
    let sources = TVSourceStore.shared.servers
    for source in sources { returnNearer(source) }
    let found = await withTaskGroup(of: (Int, MediaServerTitle?).self) { group in
      for (offset, source) in sources.enumerated() {
        group.addTask { (offset, await self.title(for: ids, on: source, rereading: rereading)) }
      }
      var found: [Int: MediaServerTitle] = [:]
      for await (offset, title) in group { found[offset] = title }
      return found
    }
    return sources.indices.compactMap { found[$0] }
  }

  private func title(for ids: MediaServerIDs, on source: TVSource, rereading: Bool) async -> MediaServerTitle? {
    let known = knownTitle(for: ids, on: source)
    // Silent a moment ago: what is known of it, without the wait.
    if !rereading, known != nil, let until = silentUntil[source.id], until > Date() { return known }
    do {
      let items = try await items(for: ids, on: source, rereading: rereading)
      guard ids.isSeries else { return items.isEmpty ? nil : MediaServerTitle(source: source, itemIDs: items) }
      if let title = try await series(items, on: source) { return title }
      // The series known by these items may have been added anew under others.
      guard known != nil, !rereading else { return nil }
      return try await series(try await self.items(for: ids, on: source, rereading: true), on: source)
    } catch {
      guard !Self.isCancelled(error) else { return known }
      Logger.app.info("media server \(source.kind.rawValue, privacy: .public): lookup failed (\(Self.reason(error), privacy: .public))")
      return known
    }
  }

  /// The series with its episodes; nil when the server has none under these items.
  private func series(_ items: [String], on source: TVSource) async throws -> MediaServerTitle? {
    var title = MediaServerTitle(source: source, itemIDs: items)
    for item in items {
      do {
        title.episodes += try await readEpisodes(ofSeries: item, on: source)
      } catch let error where Self.failure(error) == .noFile {
        cache.keep([], ofSeries: item, on: source.id)
      }
    }
    return title.episodes.isEmpty ? nil : title
  }

  private func readEpisodes(ofSeries item: String, on source: TVSource) async throws -> [MediaServerEpisode] {
    let episodes = try await ask(source) { try await $0.episodes(ofSeries: item) }
    cache.keep(episodes, ofSeries: item, on: source.id)
    return episodes
  }

  /// A known item is answered from memory, however old, while a stale list is read again
  /// behind it; one not in a stale list waits for the fresh one (it may have just been added).
  private func items(for ids: MediaServerIDs, on source: TVSource, rereading: Bool) async throws -> [String] {
    let key = IndexKey(sourceID: source.id, isSeries: ids.isSeries)
    if !rereading, let kept = cache.index(isSeries: ids.isSeries, on: source.id) {
      let known = kept.value.items(for: ids)
      if Date().timeIntervalSince(kept.readAt) < Self.freshness { return known }
      if !known.isEmpty {
        Task { _ = try? await index(key, of: source) }
        return known
      }
    }
    if let until = silentUntil[source.id], until > Date() { throw URLError(.cannotConnectToHost) }
    // A server that looks the title up itself spares the first page a big library's index. An
    // error other than the network's (an old version) leaves it to the index.
    do {
      let found = try await ask(source) { try await $0.lookup(ids) }
      if !found.isEmpty {
        cache.keep(items: found, for: ids, on: source.id)
        return found
      }
    } catch let error where !(error is URLError || error is CancellationError) {}
    return try await index(key, of: source).items(for: ids)
  }

  private func index(_ key: IndexKey, of source: TVSource) async throws -> MediaServerIndex {
    if let task = loading[key] { return try await task.value }
    if let until = silentUntil[source.id], until > Date() { throw URLError(.cannotConnectToHost) }
    let task = Task { try await self.ask(source) { try await $0.index(isSeries: key.isSeries) } }
    loading[key] = task
    defer { loading[key] = nil }
    let index = try await task.value
    // Counts alone: names and addresses of the viewer's servers stay out of the log.
    Logger.app.info("media server \(source.kind.rawValue, privacy: .public): \(index.items.count) ids of \(key.isSeries ? "series" : "films", privacy: .public)")
    cache.keep(index, isSeries: key.isSeries, on: source.id)
    return index
  }

  /// The files of the film (no numbers) or the episode on this server, the biggest picture first.
  func copies(of title: MediaServerTitle, season: Int?, episode: Int?) async throws -> [MediaServerCopy] {
    var copies: [MediaServerCopy] = []
    for item in title.items(season: season, episode: episode) {
      let found = try await ask(title.source) { try await $0.copies(of: item) }
      cache.keep(found, of: item, on: title.source.id)
      copies += found
    }
    return Self.sorted(copies)
  }

  private static func sorted(_ copies: [MediaServerCopy]) -> [MediaServerCopy] {
    copies.enumerated().sorted { lhs, rhs in
      let left = lhs.element.lines ?? 0, right = rhs.element.lines ?? 0
      return left == right ? lhs.offset < rhs.offset : left > right
    }.map(\.element)
  }

  // MARK: - Continue Watching

  /// What the server would go on with; nil when it did not answer.
  func places(on source: TVSource) async -> [MediaServerPlace]? {
    if let until = silentUntil[source.id], until > Date() { return nil }
    do {
      let places = try await ask(source) { try await $0.places() }
      Logger.app.info("media server \(source.kind.rawValue, privacy: .public): \(places.count) to continue")
      return places
    } catch {
      if !Self.isCancelled(error) {
        Logger.app.info("media server \(source.kind.rawValue, privacy: .public): Continue Watching failed (\(Self.reason(error), privacy: .public))")
      }
      return nil
    }
  }

  func episodes(ofSeries itemID: String, on source: TVSource) async -> [MediaServerEpisode] {
    (try? await readEpisodes(ofSeries: itemID, on: source)) ?? []
  }

  // MARK: - The library on the device

  /// A library read at the last launch is good enough for this long; a title that is not in it
  /// is looked for anyway.
  private static let libraryAge: TimeInterval = 6 * 3600
  /// The row shows a dozen cards; the files of the first are read ahead.
  private static let aheadLimit = 8

  /// Behind «Продолжить»: the servers' lists, when they are old, and the episodes and files of
  /// the places on the row, so that their cards and pages open from what is known.
  func readAhead(_ places: [(source: TVSource, place: MediaServerPlace)]) async {
    await readKept()
    for (source, place) in places.prefix(Self.aheadLimit) {
      if let until = silentUntil[source.id], until > Date() { continue }
      if let series = place.seriesID, cache.episodes(ofSeries: series, on: source.id) == nil {
        _ = await episodes(ofSeries: series, on: source)
      }
      if cache.copies(of: place.itemID, on: source.id) == nil,
         let copies = try? await ask(source, { try await $0.copies(of: place.itemID) }) {
        cache.keep(copies, of: place.itemID, on: source.id)
      }
    }
    for source in TVSourceStore.shared.servers {
      for isSeries in [false, true] {
        let readAt = cache.index(isSeries: isSeries, on: source.id)?.readAt ?? .distantPast
        // The connection is the player's while something plays.
        guard Date().timeIntervalSince(readAt) > Self.libraryAge, PlaybackSession.shared.currentManager == nil else { continue }
        _ = try? await index(IndexKey(sourceID: source.id, isSeries: isSeries), of: source)
      }
    }
  }

  /// The server was removed from this device: nothing of it stays.
  func forget(_ id: UUID) { cache.forget(id) }

  // MARK: - Is it on

  /// Whether a server of this service answers at all, told within seconds: a press must not
  /// wait out a whole request to one that is off. Plex is looked for at its other addresses.
  func answers(_ sourceID: String) async -> Bool {
    let sources = TVSourceStore.shared.servers.filter { $0.kind.rawValue == sourceID }
    return await withTaskGroup(of: Bool.self) { group in
      for source in sources { group.addTask { await self.answers(source) } }
      for await answer in group where answer {
        group.cancelAll()
        return true
      }
      return false
    }
  }

  func answers(_ source: TVSource) async -> Bool {
    let current = TVSourceStore.shared.source(id: source.id) ?? source
    // Asked without the token, as the address may belong to another machine by now.
    var request = URLRequest(url: current.url.appending(path: current.kind == .plex ? "identity" : "System/Info/Public"))
    request.timeoutInterval = Self.answerTime
    if let answeredAt = answeredAt[source.id], Date().timeIntervalSince(answeredAt) < Self.answerHolds { return true }
    silentUntil[source.id] = nil
    do {
      _ = try await URLSession.shared.data(for: request, delegate: NoDowngradeRedirects.shared)
      answeredAt[source.id] = Date()
      return true
    } catch {
      guard !Self.isCancelled(error), !Task.isCancelled else { return false }
      if current.kind == .plex, await relocate(current) != nil { return true }
      silentUntil[source.id] = Date() + Self.silence
      return false
    }
  }

  private static let answerTime: TimeInterval = 4
  /// A card asks before it looks the title up, and its video asks again.
  private static let answerHolds: TimeInterval = 10

  // MARK: - Playing

  /// Which of the files opens without a pick on the spot, and the smaller picture asked of the
  /// server (nil: the file's own). The title page names the same before Play.
  static func opening(of copies: [MediaServerCopy], titleID: Int, picks: MediaServerPicks = .shared,
                      maxLines: Int? = StreamQuality.current.maxHeight) -> (copy: MediaServerCopy, quality: MediaServerQuality?)? {
    let file = picks.file(for: titleID)
    // Not picked, but watched: a better file that came to the server meanwhile does not take
    // its place in the middle of a film.
    let watched = file == nil ? copies.first { $0.id == picks.played(for: titleID)?.id && $0.fits(maxLines) } : nil
    guard let copy = watched ?? MediaServerCopy.chosen(from: copies, picked: file, maxLines: maxLines) else { return nil }
    if let pick = picks.quality(for: titleID) {
      return (copy, MediaServerQuality.steps(for: copy).first { $0.id == pick })
    }
    return (copy, file == nil ? MediaServerQuality.fitting(copy, maxLines: maxLines) : nil)
  }

  /// The film or the episode as a video our player opens. The file and the quality are the
  /// viewer's picks (`MediaServerPicks`), else the best within Settings. `voice`: a pick of
  /// the viewer's (a voice's id or its `key`), else the one remembered for the title, else by
  /// the audio languages in Settings.
  func video(of title: MediaServerTitle, item: MediaItem, season: Int?, episode: Int?,
             voice picked: String? = nil) async -> ServerPlayOutcome {
    var file: ExternalVideo.OriginalFile?
    do {
      let copies = try await copies(of: title, season: season, episode: episode)
      guard let (copy, quality) = Self.opening(of: copies, titleID: item.id) else {
        return .failed(ServerPlayFailure(source: title.source.kind.title, reason: .noFile))
      }
      file = original(copy, on: title.source)
      let video = try await video(copy, among: copies, quality: quality, of: title, item: item, season: season,
                                  episode: episode, picked: picked, file: file)
      MediaServerPicks.shared.recordPlayed(copy, on: title.source.id, for: item.id)
      return .play(video)
    } catch {
      if !Self.isCancelled(error) {
        Logger.app.info("media server \(title.source.kind.rawValue, privacy: .public): no stream (\(Self.reason(error), privacy: .public))")
      }
      return .failed(ServerPlayFailure(source: title.source.kind.title, reason: Self.failure(error), file: file))
    }
  }

  /// The film or the episode as a file or a stream to keep on the device: the same file and
  /// voice Play would take, within `maxLines`. Nothing of it is reported to the server.
  func download(of title: MediaServerTitle, item: MediaItem, season: Int?, episode: Int?, maxLines: Int?,
                withSubtitles: Bool) async -> Result<SourceDownloads.Stream, SourceDownloads.Failure> {
    let source = title.source
    func failed(_ reason: ServerPlayFailure.Reason) -> Result<SourceDownloads.Stream, SourceDownloads.Failure> {
      .failure(.init(text: ServerPlayFailure(source: source.kind.title, reason: reason).text))
    }
    // A whole film does not fit through Plex's relay.
    if (TVSourceStore.shared.source(id: source.id) ?? source).place == .relay {
      return .failure(.init(text: "Downloads_Source_Relay".localized))
    }
    do {
      let copies = try await copies(of: title, season: season, episode: episode)
      guard let (copy, quality) = Self.opening(of: copies, titleID: item.id, maxLines: maxLines) else { return failed(.noFile) }
      let voice = copy.voice(picked: VersionSourceMemory.voice(for: item.id), languages: PlaybackLanguageList.languages(.audio))
      let subtitles = withSubtitles ? PlaybackLanguageList.languages(.subtitles) : []
      let stream = try await ask(source) {
        try await $0.open(copy, voice: voice, quality: quality, subtitles: subtitles)
      }
      Logger.app.info("media server \(source.kind.rawValue, privacy: .public): download as \(stream.isHLS ? "HLS" : "file", privacy: .public) of \(copy.container ?? "?", privacy: .public) \(copy.videoCodec ?? "?", privacy: .public)/\(voice?.codec ?? "?", privacy: .public) \(copy.qualityMark ?? "?", privacy: .public) quality=\(quality?.id ?? MediaServerQuality.originalID, privacy: .public)")
      let bytes = quality.map { Int64(Double($0.bitrate) / 8 * (copy.duration ?? 0)) } ?? copy.size ?? 0
      return .success(.init(url: stream.url, isHLS: stream.isHLS, bytes: bytes,
                            lines: quality?.lines ?? copy.lines, duration: copy.duration,
                            subtitles: Self.files(copy.subtitles)))
    } catch {
      Logger.app.info("media server \(source.kind.rawValue, privacy: .public): no download (\(Self.reason(error), privacy: .public))")
      return failed(Self.failure(error))
    }
  }

  private func video(_ copy: MediaServerCopy, among copies: [MediaServerCopy], quality: MediaServerQuality?,
                     of title: MediaServerTitle, item: MediaItem, season: Int?, episode: Int?,
                     picked: String?, file: ExternalVideo.OriginalFile?) async throws -> ExternalVideo {
    let source = title.source
    let voice = copy.voice(picked: picked ?? VersionSourceMemory.voice(for: item.id),
                           languages: PlaybackLanguageList.languages(.audio))
    let subtitles = PlaybackLanguageList.languages(.subtitles)
    let stream = try await ask(source) {
      try await $0.open(copy, voice: voice, quality: quality, subtitles: subtitles)
    }
    Logger.app.info("media server \(source.kind.rawValue, privacy: .public): \(stream.isHLS ? "HLS" : "file", privacy: .public) of \(copy.container ?? "?", privacy: .public) \(copy.videoCodec ?? "?", privacy: .public)/\(voice?.codec ?? "?", privacy: .public) \(copy.qualityMark ?? "?", privacy: .public) quality=\(quality?.id ?? MediaServerQuality.originalID, privacy: .public) files=\(copies.count) voices=\(copy.voices.count) subtitles=\(copy.subtitles.count)+\(copy.embeddedSubtitles.count)")
    let name = source.kind.title
    // Asked for the server's address when it is used: it may have moved since.
    let session = ExternalVideo.Session { state, position, duration in
      guard let current = await TVSourceStore.shared.source(id: source.id) else { return }
      await Self.library(of: current)?.report(stream, state: state, seconds: position, duration: duration)
    }
    // Every pick opens the title anew, its files read again: the voice now playing is the
    // server's own choice there. The voice stays through a change of file or quality.
    let again: @MainActor @Sendable (String?) async -> ExternalVideo? = { [weak self] voice in
      await self?.video(of: title, item: item, season: season, episode: episode, voice: voice).video
    }
    // The file itself brings all its voices to the player's own menu; the server's stream
    // carries the one it was opened with.
    let voices: ExternalVideo.Choice? = !stream.isHLS || copy.voices.count < 2 ? nil
      : ExternalVideo.Choice(all: Self.titled(copy.voices), current: voice?.id) { id in
        guard let pick = copy.voices.first(where: { $0.id == id }) else { return nil }
        VersionSourceMemory.recordVoice(pick.key, for: item.id)
        return await again(id)
      }
    let files: ExternalVideo.Choice? = copies.count < 2 ? nil
      : ExternalVideo.Choice(all: Self.listed(copies), current: copy.id) { id in
        guard let pick = copies.first(where: { $0.id == id }) else { return nil }
        MediaServerPicks.shared.record(pick, for: item.id)
        return await again(voice?.key)
      }
    // Plex's relay carries one quality alone.
    let steps = TVSourceStore.shared.source(id: source.id)?.place == .relay ? [] : MediaServerQuality.steps(for: copy)
    let qualities: ExternalVideo.Choice? = steps.isEmpty ? nil
      : ExternalVideo.Choice(all: [Self.original(copy)] + steps.map { .init(id: $0.id, title: $0.title) },
                             current: quality?.id ?? MediaServerQuality.originalID) { id in
        MediaServerPicks.shared.recordQuality(id, for: item.id)
        return await again(voice?.id)
      }
    return ExternalVideo(titleID: item.id, titleName: item.displayTitle, name: name,
                         streamURL: stream.url, userAgent: nil,
                         sourceKey: "\(source.kind.rawValue)-\(copy.id)",
                         isHLS: stream.isHLS, resumeAt: copy.resumeAt,
                         subtitleFiles: Self.files(copy.subtitles),
                         voices: voices, files: files, qualities: qualities, session: session,
                         originalFile: file,
                         skipMarks: ExternalVideo.SkipMarks { [weak self] in
                           (try? await self?.ask(source) { try await $0.skipMarks(of: copy.itemID) }) ?? []
                         })
  }

  private func original(_ copy: MediaServerCopy, on source: TVSource) -> ExternalVideo.OriginalFile? {
    let current = TVSourceStore.shared.source(id: source.id) ?? source
    return Self.library(of: current)?.fileAddress(of: copy).map { .init(url: $0, format: copy.formatName) }
  }

  /// The player's list of files: «4K · HDR10», «1080p · 8 ГБ».
  private static func listed(_ copies: [MediaServerCopy]) -> [ExternalVideo.Choice.Option] {
    zip(copies, MediaServerCopy.titles(copies)).map { copy, title in
      .init(id: copy.id, title: title)
    }
  }

  private static func original(_ copy: MediaServerCopy) -> ExternalVideo.Choice.Option {
    let speed = copy.bitrate.flatMap { $0 > 0 ? MediaServerQuality.speed($0) : nil }
    return .init(id: MediaServerQuality.originalID,
                 title: ["Player_QualityOriginal".localized, speed].compactMap { $0 }.joined(separator: " · "))
  }

  // MARK: - Marks

  /// «Отметить просмотр» / «Убрать просмотр» on every server that has the film (no `episodes`)
  /// or the episodes, in the servers' own numbering. One after another, so a mark and its undo
  /// arrive in that order. A server that is off misses the mark.
  func setWatched(_ watched: Bool, titles: [MediaServerTitle], episodes: [(season: Int, episode: Int)]? = nil) {
    guard MediaServerReports.isEnabled, !titles.isEmpty else { return }
    let previous = marking
    marking = Task {
      await previous?.value
      for title in titles {
        let items = episodes.map { $0.flatMap { title.itemsToMark(watched: watched, season: $0.season, episode: $0.episode) } }
          ?? title.itemsToMark(watched: watched, season: nil, episode: nil)
        var sent = Set<String>()
        for item in items where sent.insert(item).inserted {
          do {
            try await ask(title.source) { try await $0.setWatched(watched, itemID: item) }
          } catch {
            Logger.app.info("media server \(title.source.kind.rawValue, privacy: .public): watched mark failed (\(Self.reason(error), privacy: .public))")
            if error is URLError { break }
          }
        }
      }
    }
  }

  /// Subtitle files in kino.pub's shape. Signs-only ones are left out and captions go last,
  /// as with Lampac's: nothing in the shape says which is which.
  private static func files(_ subtitles: [MediaServerCopy.SubtitleFile]) -> [Subtitle] {
    let whole = subtitles.filter { !$0.isForced }
    return (whole.filter { !$0.isCaptions } + whole.filter(\.isCaptions)).map {
      Subtitle(lang: $0.language, shift: 0, embed: false, url: $0.url.absoluteString)
    }
  }

  /// «Русский · LostFilm»; two alike are told apart by the sound («AC3»), then by number.
  static func titled(_ voices: [MediaServerCopy.Voice]) -> [ExternalVideo.Choice.Option] {
    func plain(_ voice: MediaServerCopy.Voice) -> String {
      let language = voice.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
        .map { $0.prefix(1).uppercased() + $0.dropFirst() }
      return [language, voice.name].compactMap { $0 }.joined(separator: " · ")
    }
    let names = voices.map(plain)
    var used: [String: Int] = [:]
    return zip(voices, names).map { voice, name in
      var title = name
      if name.isEmpty || names.filter({ $0 == name }).count > 1 {
        title = [name, voice.codec?.uppercased() ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
      }
      let count = (used[title] ?? 0) + 1
      used[title] = count
      if title.isEmpty || count > 1 { title = [title, String(count)].filter { !$0.isEmpty }.joined(separator: " ") }
      return ExternalVideo.Choice.Option(id: voice.id, title: title)
    }
  }

  // MARK: - Asking

  nonisolated static func library(of source: TVSource) -> (any MediaServerLibrary)? {
    guard let token = source.token else { return nil }
    switch source.kind {
    case .playlist: return nil
    case .plex: return PlexServerClient(baseURL: source.url, token: token, isRelay: source.place == .relay)
    case .jellyfin, .emby: return JellyfinClient(source)
    }
  }

  /// One request to a server. A Plex server that does not answer at the address it was
  /// connected at is looked for at its others (at home, away, Plex's relay) and asked again.
  private func ask<Value: Sendable>(_ source: TVSource,
                                    _ request: @Sendable (any MediaServerLibrary) async throws -> Value) async throws -> Value {
    let current = TVSourceStore.shared.source(id: source.id) ?? source
    guard let library = Self.library(of: current) else { throw URLError(.userAuthenticationRequired) }
    do {
      let value = try await request(library)
      silentUntil[source.id] = nil
      return value
    } catch let error as URLError where error.code != .cancelled {
      guard current.kind == .plex, let moved = await relocate(current), let library = Self.library(of: moved) else {
        silentUntil[source.id] = Date() + Self.silence
        throw error
      }
      return try await request(library)
    }
  }

  private func relocate(_ source: TVSource) async -> TVSource? {
    if let task = relocating[source.id] { return await task.value }
    if let until = silentUntil[source.id], until > Date() { return nil }
    let task = Task { () -> TVSource? in
      guard let token = PlexAccount.storedToken,
            let server = try? await PlexServerClient.servers(accountToken: token).first(where: { $0.id == source.accountID }),
            // Plain HTTP only where the viewer already agreed to it.
            let address = await PlexServerClient.reachable(
              server.candidates(allowsInsecure: source.allowsInsecure), of: server),
            address.url != source.url else { return nil }
      TVSourceStore.shared.updateAddress(source.id, to: address.url, place: address.place)
      return TVSourceStore.shared.source(id: source.id)
    }
    relocating[source.id] = task
    defer { relocating[source.id] = nil }
    return await task.value
  }

  /// A Plex server answers at its remote address and through the relay at home too, so nothing
  /// fails there and `relocate` never runs: while one of those is in use, a nearer address is
  /// looked for now and then, behind whatever was asked.
  private func returnNearer(_ source: TVSource) {
    guard source.kind == .plex, source.place != .home, let token = PlexAccount.storedToken,
          relocating[source.id] == nil,
          lookedNearer[source.id].map({ Date().timeIntervalSince($0) > Self.nearerInterval }) ?? true else { return }
    lookedNearer[source.id] = Date()
    Task {
      guard let server = try? await PlexServerClient.servers(accountToken: token).first(where: { $0.id == source.accountID })
      else { return }
      let nearer = await PlexServerClient.reachable(
        server.candidates(nearerThan: source.url, allowsInsecure: source.allowsInsecure), of: server)
      guard let address = nearer ?? server.connections.first(where: { $0.url == source.url }),
            // Moved or signed out meanwhile.
            TVSourceStore.shared.source(id: source.id)?.url == source.url else { return }
      TVSourceStore.shared.updateAddress(source.id, to: address.url, place: address.place)
      if nearer != nil { Logger.app.info("media server plex: nearer address (\(address.place.rawValue, privacy: .public))") }
    }
  }

  private static func isCancelled(_ error: Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
  }

  static func failure(_ error: Error) -> ServerPlayFailure.Reason {
    switch error {
    case is URLError: .noAnswer
    case PlexServerClient.ClientError.http(401), JellyfinClient.ClientError.http(401): .signedOut
    case PlexServerClient.ClientError.http(404), JellyfinClient.ClientError.http(404): .noFile
    case PlexServerClient.ClientError.http(let code), JellyfinClient.ClientError.http(let code): .refused(code)
    case PlexServerClient.ClientError.noStream, JellyfinClient.ClientError.noStream,
         JellyfinClient.ClientError.playback: .notPrepared
    default: .unreadable
    }
  }

  /// The error's kind alone: its text names the server's address.
  private static func reason(_ error: Error) -> String {
    switch error {
    case let error as URLError: "network \(error.code.rawValue)"
    case PlexServerClient.ClientError.http(let code): "HTTP \(code)"
    case JellyfinClient.ClientError.http(let code): "HTTP \(code)"
    case is DecodingError: "unreadable answer"
    default: String(describing: type(of: error))
    }
  }
}
