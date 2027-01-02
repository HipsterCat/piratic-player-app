//
//  PlaybackResolver+Lampac.swift
//  Piratic
//

import CoreModels
import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI
import ProviderLampac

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
    lampacProving = []
    guard let server = LampacAccount.shared.server, let identity, identity.year > 0 else { return }
    let key = identity.lampacKey
    let pages = ServiceCatalog.shared.lampacPages(catalogIDs)
    let query = Self.lampacQuery(identity, pages: pages)
    lampacPages = pages
    let released = isReleased
    lampacSearching = true
    track { [weak self] in
      // Sources come in as Lampac's check finds them, each with its checked quality.
      try? await LampacClient.liveBalancers(for: query, server: server) { [weak self] found in
        guard let self, self.identity?.lampacKey == key, self.lampacPages == pages, self.isReleased == released else { return }
        // A concert: only Lampac's VK Видео and Rutube searches.
        let found = found.filter {
          !Self.lampacSkipped.contains($0.id) && (!self.isConcert || Self.lampacOfferIDs[$0.id] != nil)
        }
        guard released else { return self.proveLampac(found, server: server) }
        self.lampacBalancers = Self.lampacOrdered(found)
        if self.lampacPickerOpen { self.probeLampac(season: self.lampacProbeEpisode?.season,
                                                    episode: self.lampacProbeEpisode?.episode) }
        // A film's «Где смотреть» names the sources that really have it: each one's page is
        // walked as they come in (Sasha 2026-12-23: «Смотреть» found nothing, HDVB had it).
        else if !identity.isSeries { self.probeLampacFilm() }
      }
      guard let self, self.identity?.lampacKey == key, self.lampacPages == pages, self.isReleased == released else { return }
      self.lampacSearching = false
      await self.checkLampacOffers(server: server, key: key)
    }
  }

  /// A title not out yet, or shown only at festivals: a source is listed once it has shown that
  /// it has this very title, so Play, Download and «Где смотреть» never see the others (Sasha
  /// 2027-01-01, The Surgeon: «некорректные видео нашлись по фильму который еще не вышел»).
  private func proveLampac(_ found: [LampacBalancer], server: LampacServer) {
    let (id, key, target) = (titleID, identity?.lampacKey, lampacTarget())
    for balancer in found where lampacProving.insert(balancer.id).inserted {
      track { [weak self] in
        let facts = await LampacProvider(balancer, server: server).facts(for: target)
        guard let self, self.identity?.lampacKey == key, !self.isReleased,
              facts.state == .found || !facts.seasons.isEmpty else { return }
        if self.identity?.isSeries == false { self.lampacFacts[balancer.playbackKey(id)] = facts }
        self.lampacFactsServer = server
        self.lampacBalancers = Self.lampacOrdered(self.lampacBalancers + [balancer])
      }
    }
  }

  func reloadLampacForPages() {
    guard LampacAccount.shared.server != nil,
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
    // Found by name alone, which proves nothing of a film not out yet.
    guard let identity, !identity.isSeries, isReleased else { return }
    let target = lampacTarget()
    await withTaskGroup(of: (String, LampacOffer)?.self) { group in
      for balancer in lampacBalancers {
        guard let offer = Self.lampacOfferIDs[balancer.id] else { continue }
        group.addTask {
          guard let file = await LampacProvider(balancer, server: server).namedFilm(for: target) else { return nil }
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
    guard let server = LampacAccount.shared.server else { return }
    let id = titleID
    let target = lampacTarget(season: season, episode: episode)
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
        let facts = await LampacProvider(balancer, server: server).facts(for: target)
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

  private func lampacTarget(season: Int? = nil, episode: Int? = nil) -> LampacTarget {
    LampacTarget(titles: [identity?.title, identity?.originalTitle].compactMap { $0 }.filter { !$0.isEmpty },
                 year: identity?.year ?? 0, season: season, episode: episode,
                 minutes: episode == nil ? externalMetadata.runtime ?? identity?.runtimeMinutes : nil,
                 isReleased: isReleased)
  }

  /// `probeLampac` for the film itself, without opening the version picker's state.
  func probeLampacFilm() {
    guard let server = LampacAccount.shared.server else { return }
    let id = titleID
    let target = lampacTarget()
    let key = identity?.lampacKey
    for balancer in lampacFilmBalancers where Self.lampacOfferIDs[balancer.id] == nil
      && lampacFacts[balancer.playbackKey(id)] == nil {
      lampacFacts[balancer.playbackKey(id)] = .checking
      track { [weak self] in
        let facts = await LampacProvider(balancer, server: server).facts(for: target)
        guard let self, self.identity?.lampacKey == key else { return }
        self.lampacFacts[balancer.playbackKey(id)] = facts
        self.lampacFactsServer = server
      }
    }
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
  /// From memory, not the Keychain: a title page's body asks once per service on every pass.
  static var hasLampac: Bool { LampacAccount.shared.isSignedIn }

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

  /// Whether a site's card plays the title through the viewer's Lampac server: on Apple TV,
  /// which has no browser for it.
  static func playsThroughLampac(_ offer: WatchOffer) -> Bool {
#if os(tvOS)
    isLampacSite(offer) && hasLampac && !offer.isComing
#else
    false
#endif
  }

  /// The film a «Где смотреть» card found through Lampac, in our player.
  func lampacPlay(offer: LampacOffer) async -> ExternalVideo? {
    guard let server = LampacAccount.shared.server,
          let playback = await LampacProvider(offer.balancer, server: server).playback(of: offer.file) else { return nil }
    let path = playback.url.path.lowercased()
    return asTitle(ExternalVideo(titleID: titleID, titleName: titleName, name: LampacPlaybackSource.displayName(offer.balancer),
                                 streamURL: playback.url, userAgent: nil,
                                 sourceKey: offer.balancer.playbackKey(titleID),
                                 isHLS: !path.hasSuffix(".mp4") && !path.hasSuffix(".mkv"), pageURL: nil,
                                 subtitleFiles: Self.subtitles(playback.subtitles)))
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
  /// where the pressed row says so itself. `maxLines`: the quality chosen for downloads.
  func lampacPlay(balancer: LampacBalancer? = nil, season: Int? = nil, episode: Int? = nil,
                  announces: Bool = true, maxLines: Int? = nil) async -> ExternalVideo? {
    guard let server = LampacAccount.shared.server else { return nil }
    let id = titleID
    let history = LampacPlaybackHistory.shared
    let now = Date()
    let candidates = balancer.map { [$0] } ?? Array(lampacBalancers.sorted {
      history.result($0.playbackKey(id, season: season, episode: episode), now: now).rawValue
        < history.result($1.playbackKey(id, season: season, episode: episode), now: now).rawValue
    }.prefix(4))
    defer { if announces { lampacStatus = nil } }
    let found = await Self.lampacVideo(candidates[...], server: server, id: id, title: titleName,
                                       target: lampacTarget(season: season, episode: episode), maxLines: maxLines) { [weak self] name in
      guard announces else { return }
      self?.lampacStatus = String(format: String(localized: "Lampac_Checking"), name)
    }
    return found.map { asTitle($0, season: season, episode: episode) }
  }

  static func lampacVideo(_ candidates: ArraySlice<LampacBalancer>, server: LampacServer, id: Int,
                          title: String, target: LampacTarget, maxLines: Int? = nil,
                          progress: @escaping ExternalVideo.Fallback.Progress) async -> ExternalVideo? {
    for index in candidates.indices {
      guard !Task.isCancelled else { return nil }
      let candidate = candidates[index]
      let key = candidate.playbackKey(id, season: target.season, episode: target.episode)
      progress(LampacPlaybackSource.displayName(candidate))
      let wantedVoice = VersionSourceMemory.voice(for: id) ?? UserDefaults.standard.string(forKey: Self.lampacVoiceKey)
      guard let found = try? await LampacProvider(candidate, server: server, voice: wantedVoice)
              .playback(of: target, lines: maxLines),
            !Task.isCancelled else {
        guard !Task.isCancelled else { return nil }
        LampacPlaybackHistory.shared.record(.failed, key: key)
        continue
      }
      let remaining = candidates[(index + 1)...]
      let fallback = remaining.isEmpty ? nil : ExternalVideo.Fallback { report in
        await lampacVideo(remaining, server: server, id: id, title: title, target: target, maxLines: maxLines, progress: report)
      }
      // «Не требуется» / «По умолчанию» is no voice: not shown, and not remembered over a real one.
      let voice = found.stream.voice.flatMap { LampacVoiceLabel.isPlaceholder($0.id) ? nil : $0.id }
      if let voice {
        VersionSourceMemory.recordVoice(voice, for: id)
        UserDefaults.standard.set(voice, forKey: Self.lampacVoiceKey)
      }
      var name = LampacPlaybackSource.displayName(candidate)
      if let voice { name += " · \(voice)" }
      let path = found.url.path.lowercased()
      return ExternalVideo(titleID: id, titleName: title, name: name,
                           streamURL: found.url, userAgent: nil,
                           sourceKey: key,
                           isHLS: !path.hasSuffix(".mp4") && !path.hasSuffix(".mkv"), fallback: fallback,
                           subtitleFiles: subtitles(found.subtitles))
    }
    return nil
  }

  /// Lampac names its sources one by one as it checks them: no need to wait past ours.
  func findLampacCopy(on service: String, identity: MediaIdentity) async {
    guard let server = LampacAccount.shared.server, identity.year > 0 else { return }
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
    guard let server = lampacFactsServer, server == LampacAccount.shared.server else { return [] }
    return lampacBalancers.flatMap { balancer -> [PooledSubtitle] in
      let key = balancer.playbackKey(titleID, season: season, episode: episode)
      guard key != sourceKey, let facts = lampacFacts[key] else { return [] }
      return Self.subtitles(facts.subtitleFiles).map { PooledSubtitle(sourceID: balancer.id, sourceName: LampacPlaybackSource.displayName(balancer), file: $0) }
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

/// One source behind the viewer's Lampac server: any id the others don't own.
struct LampacPlaybackSource: PlaybackSource {
  private static let prefix = "lampac-"

  /// The service's, which several modules of Lampac may share.
  let id: String
  var name: String {
    switch id {
    case "hdrezka": "Rezka"
    case "anilibria": "AniLibria"
    default: id.prefix(1).uppercased() + id.dropFirst()
    }
  }
  var keyPrefix: String { Self.prefix + id }

  static func id(ofKey key: String) -> String? {
    guard key.hasPrefix(prefix) else { return nil }
    return id(ofModule: key.dropFirst(prefix.count).split(separator: "-").first.map(String.init) ?? "")
  }

  static func id(ofModule module: String) -> String {
    switch module {
    case "rezka", "hdrezka", "pizdatoehd": "hdrezka"
    case "aniliberty", "anilibria": "anilibria"
    case "rutubemovie": "rutube"
    case "vkmovie": "vkvideo"
    case "alloha", "phantom", "aladin", "spectre", "mirage": "alloha"
    default: module
    }
  }

  @MainActor var isConnected: Bool { LampacAccount.shared.server != nil }

  @MainActor func find(_ identity: MediaIdentity, in resolver: PlaybackResolver, loadOffers: @MainActor () async -> Void) async {
    await resolver.findLampacCopy(on: id, identity: identity)
  }

  var playFailedText: String { String(localized: "MediaItem_LampacPlayFailed") }

  /// A row for each source behind the server that may have the film or the episode, in the
  /// server's order, two of one service included.
  @MainActor static func rows(_ query: SourceQuery, in resolver: PlaybackResolver) -> [VersionSource] {
    let (season, episode) = (query.season, query.episode)
    let facts = { (balancer: LampacBalancer) in
      resolver.lampacFacts[balancer.playbackKey(resolver.titleID, season: season, episode: episode)]
    }
    let modules = episode == nil ? resolver.lampacFilmBalancers : resolver.lampacBalancers
    return oneAllohaRow(modules, facts: facts).compactMap { balancer in
      let service = PlaybackSources.of(id(ofModule: balancer.id))
      // Rutube and VK search by name: a row only when a video named as the film turned up.
      if service.isFoundByName { return episode == nil ? service.row(query, in: resolver) : nil }
      return row(of: balancer, facts(balancer), query, in: resolver)
    }
  }

  /// The row's name is always the service, a dub's studio is in its line (Sasha 2026-12-23:
  /// «колдфилм это студия озвучки как раз а vibix видимо сервис»).
  @MainActor private static func row(of balancer: LampacBalancer, _ found: LampacSourceFacts?, _ query: SourceQuery,
                                     in resolver: PlaybackResolver) -> VersionSource {
    let failure = String(localized: "MediaItem_LampacPlayFailed")
    var row = VersionSource(id: id(ofModule: balancer.id), name: rowName(balancer), voices: found?.voices ?? 0)
    row.viaLampac = true
    let play = { @MainActor (resolver: PlaybackResolver, announces: Bool) async -> PlaybackAlternatives.Outcome in
      .init(await resolver.lampacPlay(balancer: balancer, season: query.season, episode: query.episode,
                                      announces: announces), orFailed: failure)
    }
    // The list's row spins and says what went wrong: no toast under it.
    row.resolve = resolver.press { await play($0, false) }
    row.resolveAloud = resolver.press { await play($0, true) }
    guard let found else {
      row.status = .checking
      return row
    }
    if query.countsSeries, found.state == .found || !found.seasons.isEmpty {
      row.extent = SourceExtent((seasons: found.seasons, episodes: found.episodes), resolver.episodeNoun).text
    }
    switch found.state {
    case .checking:
      row.status = .checking
      row.detail = String(localized: "VersionPicker_Checking")
    case .missing:
      row.status = .missing
      row.detail = query.episode == nil ? "VersionPicker_NoFilm".localized
        : "VersionPicker_NoEpisode".localized(resolver.episodeNoun)
    case .noAnswer:
      row.status = .missing
      row.detail = String(localized: "VersionPicker_NoAnswer")
    case .found:
      // Quality (Lampac's check, else the source's files), the voice it opens with, CC.
      var facts = TitlePlaybackFacts(sourceQuality: found.quality.map(TitlePlaybackFacts.mark(label:)), captions: found.subtitles)
      facts.say(openingVoice(resolver.lampacOpeningVoice(found), balancer: balancer,
                             originalLanguage: resolver.externalMetadata.titleLanguages.originalKey))
      row.facts = facts.isEmpty ? nil : facts
    }
    return row
  }

  /// The voice as Кинопаб's row says it. The source's own name is no studio.
  @MainActor static func openingVoice(_ label: String?, balancer: LampacBalancer, originalLanguage: String? = nil) -> OpeningVoice? {
    let english = balancer.isEnglishPlayer || englishSuffix(in: balancer.name) != nil
    guard let label else { return english ? OpeningVoice(language: OpeningVoice.shortLanguage("en")) : nil }
    return OpeningVoice(label: label, language: english ? LampacVoiceLabel.dubLanguage(label, fallback: "en") : nil,
                        titleOriginal: english ? "en" : originalLanguage,
                        besides: [balancer.name, rowName(balancer)])
  }

  /// Phantom, Aladin, Spectre and Mirage are four ways into one catalogue, Alloha's
  /// (api.apbugall.org in Lampac's modules): one row «Alloha» with the best of them.
  private static func isAlloha(_ balancer: LampacBalancer) -> Bool { id(ofModule: balancer.id) == "alloha" }

  static func rowName(_ balancer: LampacBalancer) -> String {
    isAlloha(balancer) ? "Alloha" : displayName(balancer)
  }

  static func displayName(_ balancer: LampacBalancer) -> String {
    guard let suffix = englishSuffix(in: balancer.name), suffix.lowerBound > balancer.name.startIndex
    else { return balancer.name }
    return String(balancer.name[..<suffix.lowerBound])
  }

  private static func englishSuffix(in name: String) -> Range<String.Index>? {
    name.range(of: #"\s*\(ENG\)\s*$"#, options: [.regularExpression, .caseInsensitive])
  }

  /// Keeps one Alloha module, at the first one's place: the one that found the most (found,
  /// then its quality), else one still checking, else the first.
  @MainActor private static func oneAllohaRow(_ balancers: [LampacBalancer],
                                              facts: (LampacBalancer) -> LampacSourceFacts?) -> [LampacBalancer] {
    let family = balancers.filter(isAlloha)
    guard family.count > 1 else { return balancers }
    func score(_ balancer: LampacBalancer) -> Int {
      let found = facts(balancer)
      switch found?.state {
      case .found:
        let quality = found?.quality.map(TitlePlaybackFacts.mark(label:))
        return 100 + TitlePlaybackFacts.rank(TitlePlaybackFacts(sourceQuality: quality, captions: false))
      case .checking, nil: return 50
      case .missing, .noAnswer: return 0
      }
    }
    var best = family[0]
    for candidate in family.dropFirst() where score(candidate) > score(best) { best = candidate }
    var placed = false
    return balancers.compactMap { balancer in
      guard isAlloha(balancer) else { return balancer }
      guard !placed else { return nil }
      placed = true
      return best
    }
  }

  @MainActor func play(season: Int?, episode: Int?, in resolver: PlaybackResolver) async -> SourcePlayOutcome {
    // A page lists every source behind the server: only this one's.
    for balancer in resolver.lampacBalancers.filter({ Self.id(ofModule: $0.id) == id }).prefix(3) {
      if let video = await resolver.lampacPlay(balancer: balancer, season: season, episode: episode) { return .play(video) }
    }
    return .failed(nil)
  }
}
