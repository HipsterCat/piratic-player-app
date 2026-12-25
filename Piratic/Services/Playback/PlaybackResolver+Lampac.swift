//
//  PlaybackResolver+Lampac.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// A result belongs to one playable on this device. Lampac's online check only
/// means that the provider found a match, and several providers share a proxy host.
@MainActor @Observable
final class LampacPlaybackHistory {
  static let shared = LampacPlaybackHistory()
  enum Result: Int { case played, unknown, failed, incompatible }
  private var results: [String: (Result, Date)] = [:]

  func record(_ result: Result, key: String, now: Date = Date()) {
    results = results.filter { now.timeIntervalSince($0.value.1) < StreamHostHealth.memory }
    results[key] = (result, now)
  }

  func result(_ key: String, now: Date = Date()) -> Result {
    guard let (result, date) = results[key], now.timeIntervalSince(date) < StreamHostHealth.memory else { return .unknown }
    return result
  }

  func clear() { results.removeAll() }
}

extension LampacBalancer {
  func playbackKey(_ id: Int, season: Int? = nil, episode: Int? = nil) -> String {
    "lampac-\(self.id)-\(id)-\(season ?? 0)-\(episode ?? 0)"
  }

  @MainActor
  func menuName(_ id: Int, season: Int? = nil, episode: Int? = nil) -> String {
    guard let status = menuStatus(id, season: season, episode: episode) else { return name }
    return name + " · " + status
  }

  /// How this source did last time for this film or episode, or nil when it hasn't been tried.
  @MainActor
  func menuStatus(_ id: Int, season: Int? = nil, episode: Int? = nil) -> String? {
    switch LampacPlaybackHistory.shared.result(playbackKey(id, season: season, episode: episode)) {
    case .unknown: nil
    case .played: String(localized: "Lampac_Played")
    case .failed: String(localized: "Lampac_Failed")
    case .incompatible: String(localized: "Lampac_Incompatible")
    }
  }
}

extension MediaIdentity {
  /// What Lampac is asked by: the title's names and ids, the Kinopoisk one included.
  var lampacKey: String { "\(filmixKey)|\(kinopoisk ?? 0)" }
}

/// What one Lampac source has for the film or an episode, for «Выберите версию».
struct LampacSourceFacts: Equatable {
  enum State: Equatable { case checking, found, missing, noAnswer }
  var state: State
  var voices = 0
  /// The dubs' own names («LostFilm», «ColdFilm»), in the source's order.
  var voiceNames: [String] = []
  /// The dub it plays unless another was picked, by the source's label.
  var openingVoice: String?
  var subtitles = false
  /// The files behind `subtitles`, for another source's video (`SubtitlePool`).
  var subtitleFiles: [Subtitle] = []
  var quality: String?
  /// The source's seasons (numbers), and how many episodes the asked season has.
  var seasons: [Int] = []
  var episodes = 0

  static let checking = LampacSourceFacts(state: .checking)
  static let missing = LampacSourceFacts(state: .missing)
  static let noAnswer = LampacSourceFacts(state: .noAnswer)
}

/// A video Lampac found for a «Где смотреть» service, and the source that found it.
struct LampacOffer {
  let balancer: LampacBalancer
  let file: LampacFile
}

/// The viewer's Lampac server and the sources behind it.
extension PlaybackResolver {
  /// Asks the viewer's Lampac server which sources carry the title. Ones it lists but the app
  /// can't play are left out: `pidtor` (torrents) and the ones Lampac answers only through
  /// Lampa's own websocket client (RCH: kinogo, animevost…), found at play time.
  func loadLampac() {
    lampacBalancers = []
    lampacOffers = [:]
    lampacFacts = [:]
    lampacAnswers = [:]
    lampacFactsServer = nil
    lampacPickerOpen = false
    guard let server = LampacAccount.storedServer, let identity, identity.year > 0 else { return }
    let key = identity.lampacKey
    let pages = ServiceCatalog.shared.lampacPages(catalogIDs)
    let query = Self.lampacQuery(identity, pages: pages)
    lampacPages = pages
    lampacSearching = true
    track { [weak self] in
      // Sources come in as Lampac's check finds them, each with its checked quality.
      try? await LampacClient.liveBalancers(for: query, server: server) { [weak self] found in
        guard let self, self.identity?.lampacKey == key, self.lampacPages == pages else { return }
        // A concert: only Lampac's VK Видео and Rutube searches.
        self.lampacBalancers = Self.lampacOrdered(found.filter {
          !Self.lampacSkipped.contains($0.id) && (!self.isConcert || Self.lampacOfferIDs[$0.id] != nil)
        })
        if self.lampacPickerOpen { self.probeLampac(season: self.lampacProbeEpisode?.season,
                                                    episode: self.lampacProbeEpisode?.episode) }
        // A film's «Где смотреть» names the sources that really have it: each one's page is
        // walked as they come in (Sasha 2026-12-23: «Смотреть» found nothing, HDVB had it).
        else if !identity.isSeries { self.probeLampacFilm() }
      }
      guard let self, self.identity?.lampacKey == key, self.lampacPages == pages else { return }
      self.lampacSearching = false
      await self.checkLampacOffers(server: server, key: key)
    }
  }

  func reloadLampacForPages() {
    guard LampacAccount.storedServer != nil,
          ServiceCatalog.shared.lampacPages(catalogIDs) != lampacPages else { return }
    loadLampac()
  }

  static func lampacQuery(_ identity: MediaIdentity, pages: [String: URLQueryItem]) -> LampacQuery {
    LampacQuery(kinopoiskID: identity.kinopoisk, imdbID: identity.imdb,
                tmdbID: identity.linkedTMDB.flatMap { $0.split(separator: "/").last.flatMap { Int($0) } },
                title: identity.title, originalTitle: identity.originalTitle,
                year: identity.year, isSeries: identity.isSeries,
                originalLanguage: identity.isAnime ? "ja" : nil, pages: pages)
  }

  /// Lampac lists Rutube, VK Видео and AniLiberty for every film; a service has it only when a
  /// video it found is named as the film (Rutube and VK search the title and year; films only).
  static let lampacOfferIDs = ["rutubemovie": "rutube", "vkmovie": "vkvideo", "aniliberty": "anilibria"]

  func checkLampacOffers(server: LampacServer, key: String) async {
    guard let identity, !identity.isSeries else { return }
    let titles = [identity.title, identity.originalTitle].filter { !$0.isEmpty }
    let year = identity.year
    await withTaskGroup(of: (String, LampacOffer)?.self) { group in
      for balancer in lampacBalancers {
        guard let offer = Self.lampacOfferIDs[balancer.id] else { continue }
        group.addTask {
          guard case let .movie(_, files) = try? await LampacClient.page(balancer.url, server: server),
                // `translate` is the video's own name; `title` is ours with it in brackets.
                let file = files.first(where: { file in
                  file.label.map { LampacTitleMatch.matches($0, titles: titles, year: year) } ?? false
                }) else { return nil }
          return (offer, LampacOffer(balancer: balancer, file: file))
        }
      }
      for await found in group {
        guard let found, self.identity?.lampacKey == key else { continue }
        lampacOffers[found.0] = found.1
      }
    }
  }

  /// Asks every Lampac source, in parallel, what it has for the film or this episode:
  /// whether it has it, how many voices, subtitles, quality (Sasha 2026-12-13: «важно
  /// понимать че там по сабам аудио и звуку с качеством для сравнения и серии»). Lampac's
  /// own check says only that a source found the title and its quality; the rest is on the
  /// source's pages, as Lampa shows them once a source is open. Asked once per page visit.
  /// `only`: one service's modules, the one «Продолжить» goes on in; no list is open then.
  /// `opensPicker` false: for the page's own «Где смотреть» row.
  func probeLampac(season: Int?, episode: Int?, only service: String? = nil, opensPicker: Bool = true) {
    if service == nil, opensPicker {
      lampacPickerOpen = true
      lampacProbeEpisode = episode.map { (season ?? 0, $0) }
    }
    guard let server = LampacAccount.storedServer else { return }
    let id = titleID
    let year = identity?.year ?? 0
    let titles = lampacTitles
    let pending = lampacBalancers.filter {
      (service == nil || VersionSourceMemory.lampacServiceID($0.id) == service)
        && lampacFacts[$0.playbackKey(id, season: season, episode: episode)] == nil
    }
    guard !pending.isEmpty else { return }
    var asked = lampacFacts
    for balancer in pending {
      asked[balancer.playbackKey(id, season: season, episode: episode)] = .checking
    }
    lampacFacts = asked
    let key = identity?.lampacKey
    for balancer in pending {
      track { [weak self] in
        let facts = await Self.lampacFacts(balancer, server: server, titles: titles, year: year, season: season, episode: episode)
        guard let self, self.identity?.lampacKey == key else { return }
        self.settle([balancer.playbackKey(id, season: season, episode: episode): facts], from: server)
      }
    }
  }

  /// Answers come two dozen within seconds and each redraws the page: the ones close together
  /// are written at once.
  private func settle(_ facts: [String: LampacSourceFacts], from server: LampacServer) {
    lampacFactsServer = server
    let isFirst = lampacAnswers.isEmpty
    lampacAnswers.merge(facts) { $1 }
    guard isFirst else { return }
    track { [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      guard let self else { return }
      let answers = self.lampacAnswers
      self.lampacAnswers = [:]
      guard !answers.isEmpty else { return }
      self.lampacFacts.merge(answers) { $1 }
    }
  }

  /// The names a source's list is matched by.
  var lampacTitles: [String] {
    [identity?.title, identity?.originalTitle].compactMap { $0 }.filter { !$0.isEmpty }
  }

  /// `probeLampac` for the film itself, without opening the version picker's state.
  func probeLampacFilm() {
    guard let server = LampacAccount.storedServer else { return }
    let id = titleID
    let year = identity?.year ?? 0
    let titles = lampacTitles
    let key = identity?.lampacKey
    for balancer in lampacFilmBalancers where Self.lampacOfferIDs[balancer.id] == nil
      && lampacFacts[balancer.playbackKey(id)] == nil {
      lampacFacts[balancer.playbackKey(id)] = .checking
      track { [weak self] in
        let facts = await Self.lampacFacts(balancer, server: server, titles: titles, year: year, season: nil, episode: nil)
        guard let self, self.identity?.lampacKey == key else { return }
        self.lampacFacts[balancer.playbackKey(id)] = facts
        self.lampacFactsServer = server
      }
    }
  }

  /// Walks a source's pages to the film or the episode without resolving a stream.
  static func lampacFacts(_ balancer: LampacBalancer, server: LampacServer, titles: [String], year: Int,
                          season: Int?, episode: Int?) async -> LampacSourceFacts {
    var url = balancer.url
    var seasonNumbers: [Int] = []
    for _ in 0..<4 {
      guard let page = try? await LampacClient.page(url, server: server) else { return .noAnswer }
      switch page {
      case .empty:
        return .missing
      case let .similar(matches):
        guard let match = LampacTitleMatch.pick(matches, titles: titles, year: year)
        else { return .missing }
        url = match.url
      case let .seasons(_, seasons):
        seasonNumbers = seasons.compactMap(\.number).sorted()
        guard let season, let next = seasons.first(where: { $0.number == season }) else {
          var missing = LampacSourceFacts.missing
          missing.seasons = seasonNumbers
          return missing
        }
        url = next.url
      case let .movie(voices, files), let .episodes(voices, files):
        let episodeCount = Set(files.compactMap(\.episode)).count
        var pool = files
        if let episode { pool = pool.filter { $0.episode == episode && ($0.season == nil || season == nil || $0.season == season) } }
        guard !pool.isEmpty else { return .missing }
        // A film's page lists one row per voice; an episode's page switches voices by `voice`.
        let named = Set(pool.compactMap { episode == nil ? ($0.label ?? $0.voiceName) : $0.voiceName })
        // Only the episode's own files: Lampac's check measures the source's best file,
        // not this episode (Filmix «- 2160p», this episode 480p).
        let quality = pool.lazy.compactMap { $0.maxQuality ?? $0.qualities.first?.label }.first
        // The voice switch's names, else the files' own (a film lists one row per voice).
        var seen = Set<String>()
        let names = (voices.isEmpty ? pool.compactMap { episode == nil ? ($0.label ?? $0.voiceName) : $0.voiceName } : voices.map(\.name))
          .map { $0.trimmingCharacters(in: .whitespaces) }
          .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        // As `lampacStream` names what it plays.
        let active = voices.first(where: \.active)?.name
        let opening = episode == nil ? (pool.first?.label ?? active) : (active ?? pool.first?.voiceName)
        return LampacSourceFacts(state: .found, voices: max(voices.count, named.count), voiceNames: names,
                                 openingVoice: opening,
                                 subtitles: pool.contains { !$0.subtitles.isEmpty },
                                 subtitleFiles: Self.subtitles(pool.flatMap(\.subtitles)),
                                 quality: quality.map { $0 == "2160p" ? "4K" : $0 },
                                 seasons: seasonNumbers, episodes: episodeCount)
      }
    }
    return .missing
  }

#if os(tvOS)
  /// Sites that are only pages to watch on (Kinogo, HDRezka, Kinobase, Seasonvar), which Apple
  /// TV has no browser for: a press looks the title up through the viewer's Lampac server and
  /// plays it here (Sasha, 2026-12-25: «киного это ж источник просто»), so without a server
  /// they are not listed.
  static func isLampacSite(_ offer: WatchOffer) -> Bool {
    let service = ServiceCatalog.shared.service(watchName: offer.provider.name)
    return service?.lampac != nil || lampacSites.contains(service?.key ?? offer.provider.id.lowercased())
  }

  private static let lampacSites: Set<String> = ["kinogo", "hdrezka", "kinobase", "seasonvar"]
  static var hasLampac: Bool { LampacAccount.storedServer != nil }

  /// The title as that site's press plays it: from the site's own module when Lampac's search
  /// finds it there, else from any other source that has it.
  func lampacSitePlay(_ offer: WatchOffer, season: Int?, episode: Int?) async -> ExternalVideo? {
    let service = ServiceCatalog.shared.service(watchName: offer.provider.name)
    let modules = Set(service?.lampac?.modules ?? [service?.key ?? offer.provider.id])
    // The search is under way since the page opened; its sources come in one by one.
    let deadline = ContinuousClock.now.advanced(by: .seconds(15))
    while lampacSearching, !lampacBalancers.contains(where: { modules.contains($0.id) }), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(200))
      if Task.isCancelled { return nil }
    }
    for own in lampacBalancers.filter({ modules.contains($0.id) }) {
      if let video = await lampacPlay(balancer: own, season: season, episode: episode, announces: false) { return video }
      if Task.isCancelled { return nil }
    }
    return await lampacPlay(season: season, episode: episode, announces: false)
  }
#endif

  /// The film a «Где смотреть» card found through Lampac, in our player.
  func lampacPlay(offer: LampacOffer) async -> ExternalVideo? {
    guard let server = LampacAccount.storedServer,
          let (url, subtitles) = await Self.lampacPlayable(offer.file, server: server) else { return nil }
    let path = url.path.lowercased()
    return asTitle(ExternalVideo(titleID: titleID, titleName: titleName, name: offer.balancer.name,
                                 streamURL: url, userAgent: nil,
                                 sourceKey: offer.balancer.playbackKey(titleID),
                                 isHLS: !path.hasSuffix(".mp4") && !path.hasSuffix(".mkv"), pageURL: nil,
                                 subtitleFiles: Self.subtitles(subtitles)))
  }

  /// The sources for a film's menu and «Где смотреть». A series' episode menus name no
  /// source (Sasha, 2026-12-13): other sources come from the player's error and the
  /// episode's «Где смотреть».
  var lampacFilmBalancers: [LampacBalancer] { identity?.isSeries == false ? lampacBalancers : [] }

  /// Played elsewhere or not by AVPlayer: torrents.
  static let lampacSkipped: Set<String> = ["pidtor"]

  /// Prefer sources that reached playback in AVPlayer. A valid master alone is
  /// insufficient (Phantom: incompatible asset, Collaps: empty variant playlists).
  static let lampacPreferred = ["veoveo", "filmix", "aniliberty", "anidub", "phantom", "collaps",
                                        "hdvb", "vibix", "cdnvideohub", "lift", "kodik", "rutubemovie", "vkmovie"]

  /// Lampac names a dub in another language in brackets: «UaKino (Украинский)».
  static func isOtherLanguage(_ name: String) -> Bool {
    guard let open = name.lastIndex(of: "("), name.hasSuffix(")") else { return false }
    let word = name[name.index(after: open)..<name.index(before: name.endIndex)].lowercased()
    return word.hasSuffix("ский") && word != "русский"
  }

  static func lampacOrdered(_ balancers: [LampacBalancer]) -> [LampacBalancer] {
    func rank(_ balancer: LampacBalancer) -> Int {
      // Sources in another language («Eneyida (Украинский)», «Kinoflix (Грузинский)») go last
      // (Sasha 2026-12-13: «пусть будут в конце»).
      if isOtherLanguage(balancer.name) { return lampacPreferred.count + 1 }
      return lampacPreferred.firstIndex(of: balancer.id) ?? lampacPreferred.count
    }
    return balancers.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
  }

  /// A film or an episode (TMDB numbering) from Lampac as a video for our player (trailer
  /// mode). `balancer` is the one picked in the menu; nil tries the listed ones in order, at
  /// most four, until one gives a stream. The voice last played through Lampac is kept when
  /// the source has it. `announces`: the page's toast names the source being checked; false
  /// where the pressed row says so itself.
  func lampacPlay(balancer: LampacBalancer? = nil, season: Int? = nil, episode: Int? = nil,
                  announces: Bool = true) async -> ExternalVideo? {
    guard let server = LampacAccount.storedServer else { return nil }
    let id = titleID
    let history = LampacPlaybackHistory.shared
    let now = Date()
    let candidates = balancer.map { [$0] } ?? Array(lampacBalancers.sorted {
      history.result($0.playbackKey(id, season: season, episode: episode), now: now).rawValue
        < history.result($1.playbackKey(id, season: season, episode: episode), now: now).rawValue
    }.prefix(4))
    defer { if announces { lampacStatus = nil } }
    let found = await Self.lampacVideo(candidates[...], server: server, id: id, title: titleName,
                                       titles: lampacTitles, year: identity?.year ?? 0, season: season, episode: episode) { [weak self] name in
      guard announces else { return }
      self?.lampacStatus = String(format: String(localized: "Lampac_Checking"), name)
    }
    return found.map { asTitle($0, season: season, episode: episode) }
  }

  static func lampacVideo(_ candidates: ArraySlice<LampacBalancer>, server: LampacServer, id: Int,
                          title: String, titles: [String], year: Int, season: Int?, episode: Int?,
                          progress: @escaping ExternalVideo.Fallback.Progress) async -> ExternalVideo? {
    for index in candidates.indices {
      guard !Task.isCancelled else { return nil }
      let candidate = candidates[index]
      progress(candidate.name)
      guard let found = await lampacStream(candidate, server: server, titleID: id, titles: titles, year: year, season: season, episode: episode),
            !Task.isCancelled else {
        guard !Task.isCancelled else { return nil }
        LampacPlaybackHistory.shared.record(.failed, key: candidate.playbackKey(id, season: season, episode: episode))
        continue
      }
      let remaining = candidates[(index + 1)...]
      let fallback = remaining.isEmpty ? nil : ExternalVideo.Fallback { report in
        await lampacVideo(remaining, server: server, id: id, title: title, titles: titles, year: year,
                          season: season, episode: episode, progress: report)
      }
      // «Не требуется» / «По умолчанию» is no voice: not shown, and not remembered over a real one.
      let voice = found.voice.flatMap { LampacVoiceLabel.isPlaceholder($0) ? nil : $0 }
      if let voice {
        VersionSourceMemory.recordVoice(voice, for: id)
        UserDefaults.standard.set(voice, forKey: Self.lampacVoiceKey)
      }
      var name = "\(candidate.name)"
      if let voice { name += " · \(voice)" }
      let path = found.url.path.lowercased()
      return ExternalVideo(titleID: id, titleName: title, name: name,
                           streamURL: found.url, userAgent: nil,
                           sourceKey: candidate.playbackKey(id, season: season, episode: episode),
                           isHLS: !path.hasSuffix(".mp4") && !path.hasSuffix(".mkv"), fallback: fallback,
                           subtitleFiles: subtitles(found.subtitles))
    }
    return nil
  }

  /// Walks one source's pages to a stream: the closest match when it isn't sure, the season,
  /// the remembered voice when offered, then the film's or the episode's file.
  static func lampacStream(_ balancer: LampacBalancer, server: LampacServer, titleID: Int, titles: [String], year: Int,
                                   season: Int?, episode: Int?) async -> (url: URL, voice: String?, subtitles: [LampacSubtitle])? {
    let wantedVoice = VersionSourceMemory.voice(for: titleID)
      ?? UserDefaults.standard.string(forKey: Self.lampacVoiceKey)
    var url = balancer.url
    var switchedVoice = false
    for _ in 0..<5 {
      guard !Task.isCancelled, let page = try? await LampacClient.page(url, server: server) else { return nil }
      switch page {
      case .empty:
        return nil
      case let .similar(matches):
        guard let match = LampacTitleMatch.pick(matches, titles: titles, year: year)
        else { return nil }
        url = match.url
      case let .seasons(_, seasons):
        guard let season, let next = seasons.first(where: { $0.number == season }) else { return nil }
        url = next.url
      case let .movie(voices, files), let .episodes(voices, files):
        if !switchedVoice, let wantedVoice, let other = voices.first(where: { !$0.active && $0.name == wantedVoice }) {
          switchedVoice = true
          url = other.url
          continue
        }
        let activeVoice = voices.first(where: \.active)?.name
        var pool = files
        if let episode { pool = pool.filter { $0.episode == episode && ($0.season == nil || season == nil || $0.season == season) } }
        // A voice row on a film's page names its voice in `label`.
        let ordered = pool.filter { wantedVoice != nil && ($0.label == wantedVoice || $0.voiceName == wantedVoice) }
          + pool.filter { !(wantedVoice != nil && ($0.label == wantedVoice || $0.voiceName == wantedVoice)) }
        var dash: (URL, String?, [LampacSubtitle])?
        for file in ordered.prefix(3) {
          guard !Task.isCancelled else { return nil }
          if let (stream, subtitles) = await lampacPlayable(file, server: server) {
            let voice = episode == nil ? (file.label ?? activeVoice) : (activeVoice ?? file.voiceName)
            if stream.pathExtension.lowercased() != "mpd" { return (stream, voice, subtitles) }
            if dash == nil { dash = (stream, voice, subtitles) }
          }
        }
        return dash
      }
    }
    return nil
  }

  /// A higher quality may be DASH-only. Prefer a native rendition, keeping
  /// the manifest for an explicit external handoff if no alternative exists.
  static func lampacStreamURL(_ options: [URL]) -> URL? {
    let streams = options.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host != nil }
    return streams.first { $0.pathExtension.lowercased() != "mpd" } ?? streams.first
  }

  static func lampacPlayable(_ file: LampacFile, server: LampacServer) async -> (URL, [LampacSubtitle])? {
    var options: [URL] = []
    var subtitles = file.subtitles
    switch file.method {
    case .link:
      return nil
    case .play:
      options = file.qualities.map(\.url) + [file.url]
    case .call:
      if let resolved = try? await LampacClient.resolve(file, server: server), resolved.method == .play {
        options = resolved.qualities.map(\.url) + [resolved.url]
        subtitles = resolved.subtitles
      }
      if let stream = file.stream { options.append(stream) }
    }
    return lampacStreamURL(options).map { (server.playable($0), subtitles) }
  }

  /// Lampac names its sources one by one as it checks them: no need to wait past ours.
  func findLampacCopy(on service: String, identity: MediaIdentity) async {
    guard let server = LampacAccount.storedServer, identity.year > 0 else { return }
    let query = Self.lampacQuery(identity, pages: ServiceCatalog.shared.lampacPages(catalogIDs))
    let search = track { [weak self] in
      _ = try? await LampacClient.liveBalancers(for: query, server: server) { [weak self] found in
        guard let self else { return }
        self.lampacBalancers = Self.lampacOrdered(found.filter { VersionSourceMemory.lampacServiceID($0.id) == service })
        if !self.lampacBalancers.isEmpty { self.lampacSearch?.cancel() }
      }
    }
    lampacSearch = search
    await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
  }

  /// The files Lampac's sources showed for the film or the episode while the version list
  /// was open: walking every source's pages for them alone would cost dozens of requests.
  /// Nothing from a server the viewer has since disconnected or replaced.
  func lampacSubtitleFiles(season: Int?, episode: Int?, excluding sourceKey: String?) -> [PooledSubtitle] {
    guard let server = lampacFactsServer, server == LampacAccount.storedServer else { return [] }
    return lampacBalancers.flatMap { balancer -> [PooledSubtitle] in
      let key = balancer.playbackKey(titleID, season: season, episode: episode)
      guard key != sourceKey, let facts = lampacFacts[key] else { return [] }
      return facts.subtitleFiles.map { PooledSubtitle(sourceID: balancer.id, sourceName: balancer.name, file: $0) }
    }
  }

  /// Lampac's subtitle files in kino.pub's shape. Signs-only files are left out: nothing in
  /// the shape says so, and one would pass for the whole dialogue. Captions for the hard of
  /// hearing go last for the same reason: a plain file of the language is met first.
  static func subtitles(_ files: [LampacSubtitle]) -> [Subtitle] {
    var seen = Set<URL>()
    return (files.filter { !$0.isCaptions } + files.filter(\.isCaptions)).compactMap { file in
      guard !file.isForced, let language = file.language, seen.insert(file.url).inserted else { return nil }
      return Subtitle(lang: language, shift: 0, embed: false, url: file.url.absoluteString)
    }
  }

  /// The label of the voice a Lampac source plays without a pick: the remembered one where
  /// the source has it, else the source's own first.
  func lampacOpeningVoice(_ found: LampacSourceFacts) -> String? {
    let wanted = VersionSourceMemory.voice(for: titleID)
      ?? UserDefaults.standard.string(forKey: Self.lampacVoiceKey)
    if let wanted, found.voiceNames.contains(wanted) { return wanted }
    return found.openingVoice ?? found.voiceNames.first
  }

  static let lampacVoiceKey = "lampacVoice"
}
