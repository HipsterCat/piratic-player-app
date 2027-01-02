//
//  PlaybackResolver+Filmix.swift
//  Piratic
//

import CoreModels
import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI
import ProviderFilmix

/// Filmix: found by the worker's strict match, played with the viewer's token.
extension PlaybackResolver {
  /// Finds the title on Filmix (worker, strict match) and reads its voices as a guest.
  /// Only explicit playback uses the saved account token. A miss leaves `filmixPost` nil.
  ///
  /// Asked again each time the title's ids or names become known. What was found stays until
  /// the new answer is in: dropped meanwhile, it took «Где смотреть» and the focus on its card
  /// with it (Sasha, 2026-12-25). No answer at all changes nothing either.
  func loadFilmix() {
    // Filmix has no ids: a title not out yet is there only by the page a person saved.
    guard let identity, !isConcert, isReleased || catalogIDs["filmix"].flatMap(FilmixClient.pageID) != nil else {
      filmixAsking = nil
      if filmixPost != nil { filmixPost = nil }
      return
    }
    // A saved page is the title's own whatever names it has: names that come later do not
    // open it again (it was opened twice in 5 openings of 6, 2026-12-25).
    let ask = filmixPage.map(FilmixAsk.page) ?? .names(identity.filmixKey)
    guard filmixAsking != ask else { return }
    if let page = filmixPage, filmixPost?.id == page { return }
    filmixAskedPage = filmixPage
    filmixAsking = ask
    // A search by names still out would end by opening the same page a second time.
    filmixLoad?.cancel()
    filmixLoad = track { [weak self] in
      // Filmix leaves some requests without an answer (3 pages of 15 opened, 2026-12-25), and
      // the title then had no Filmix until it was opened again: asked twice more.
      for pause in [0, 2, 5] {
        if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
        guard !Task.isCancelled, self?.filmixAsking == ask else { return }
        let post: FilmixPost?
        do { post = try await Self.askFilmix(identity, page: ask.pageID) } catch { continue }
        guard let self, self.filmixAsking == ask else { return }
        self.filmixAsking = nil
        // The page it played from is gone: the title is searched for as before.
        if post == nil, self.forgetFilmixPage() { return self.loadFilmix() }
        if self.filmixPost != post { self.filmixPost = post }
        if post != nil { FilmixAccount.shared.refreshProfile() }
        return
      }
      if self?.filmixAsking == ask { self?.filmixAsking = nil }
    }
  }

  /// What Filmix is asked for: the title by its names, or its saved page.
  enum FilmixAsk: Equatable {
    case names(String)
    case page(Int)

    var pageID: Int? {
      if case .page(let id) = self { id } else { nil }
    }
  }

  /// The number of the title's page on Filmix: set by a person in Title IDs, else the one it
  /// was last played from here.
  var filmixPage: Int? {
    catalogIDs["filmix"].flatMap(FilmixClient.pageID) ?? FilmixPageMemory.page(for: titleID)
  }

  /// The remembered page has nothing. False when none was remembered.
  func forgetFilmixPage() -> Bool {
    guard catalogIDs["filmix"].flatMap(FilmixClient.pageID) == nil, FilmixPageMemory.page(for: titleID) != nil else { return false }
    FilmixPageMemory.record(nil, for: titleID)
    return true
  }

  /// The title's ids came or changed: a page saved for Filmix is opened, not searched for
  /// (Sasha 2026-12-25: «вставил ссылку на филмикс … а она не появилась в где смотреть»).
  func reloadFilmixForPage() {
    if filmixPage != filmixAskedPage { loadFilmix() }
  }

  static func findFilmix(_ identity: MediaIdentity, page: Int? = nil) async -> FilmixPost? {
    (try? await askFilmix(identity, page: page)) ?? nil
  }

  /// Nil: Filmix does not carry the title. Throws when it could not be asked. `page`: the
  /// title's own page, known; the worker's match by names is not asked then.
  static func askFilmix(_ identity: MediaIdentity, page: Int? = nil) async throws -> FilmixPost? {
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled else { return nil }
    if let page {
      let post = try await FilmixClient.post(id: page, token: nil, deviceID: FilmixAccount.deviceID)
      return post.isEmpty ? nil : post
    }
    guard identity.year > 0,
          let base = workerBase,
          let entry = try await FilmixClient.lookup(
            base: base, imdb: identity.imdb, kinopoisk: identity.kinopoisk,
            nameRu: identity.title, nameOriginal: identity.originalTitle, year: identity.year,
            isSeries: identity.isSeries, runtime: identity.runtimeMinutes) else { return nil }
    let post = try await FilmixClient.post(id: entry.id, token: nil, deviceID: FilmixAccount.deviceID)
    return post.isEmpty ? nil : post
  }

  /// Filmix's seasons of the series, and how many episodes `season` has there.
  func filmixExtent(season: Int) -> (seasons: [Int], episodes: Int) {
    guard let post = filmixPost else { return ([], 0) }
    return (post.episodes.keys.sorted(), post.episodes[season]?.count ?? 0)
  }

  /// The voices Filmix offers for a film, or an episode (TMDB / TVmaze numbering), Russian
  /// first (Filmix lists Ukrainian ones beside them).
  func filmixFiles(season: Int? = nil, episode: Int? = nil) -> [FilmixFile] {
    guard let post = filmixPost else { return [] }
    return post.voices(of: Self.filmixEpisode(season: season, episode: episode))
  }

  private static func filmixEpisode(season: Int?, episode: Int?) -> FilmixProvider.Video.Episode? {
    guard let season, let episode else { return nil }
    return .init(season: season, number: episode)
  }

  /// The episode a series' Filmix row opens: the one Кинопаб's Play would; without Кинопаб the
  /// one after what was last watched here, among Filmix's own. Nil for a film.
  var filmixEpisodeToPlay: (season: Int, episode: Int)? {
    guard isSeriesTitle, let post = filmixPost else { return nil }
    if let numbers = title?.primaryEpisodeNumbers { return numbers }
    let keys = post.episodes.flatMap { season, episodes in episodes.keys.map { "\(season)x\($0)" } }
    return Self.episodeToPlay(in: keys, last: ExternalTitleProgress.last(titleID: titleID))
  }

  /// The voices of what «Где смотреть»'s Filmix row opens: the film, or that episode. An
  /// episode Filmix lacks still leaves the series its row, by one voice of another episode:
  /// the press then says which episode is not there.
  /// Without the voices only PRO opens: Filmix gives a ten-second clip in their place
  /// («Дюна: Часть вторая», only «HEVC 4K AC3», 2026-12-25), so with nothing else there is no row.
  var filmixRowFiles: [FilmixFile] { Self.filmixWithinReach(filmixRowVoices) }

  /// The files this viewer plays, or would once signed in.
  static func filmixWithinReach(_ files: [FilmixFile]) -> [FilmixFile] {
    let limit = max(FilmixAccount.shared.qualityLimit, FilmixClient.accountQuality)
    return files.filter { $0.best(upTo: limit) != nil }
  }

  private var filmixRowVoices: [FilmixFile] {
    guard isSeriesTitle else { return filmixFiles() }
    if let next = filmixEpisodeToPlay {
      let files = filmixFiles(season: next.season, episode: next.episode)
      if !files.isEmpty { return files }
    }
    guard let post = filmixPost, let season = post.episodes.keys.min(),
          let episode = post.episodes[season]?.keys.min() else { return [] }
    return Array(filmixFiles(season: season, episode: episode).prefix(1))
  }

#if os(tvOS)
  /// The title plays from Filmix now, or will once the viewer signs in: a guest gets 480p at
  /// most, and many films start higher.
  var listsFilmix: Bool {
    let limit = max(FilmixAccount.shared.qualityLimit, FilmixClient.accountQuality)
    return filmixRowFiles.contains { $0.best(upTo: limit) != nil }
  }

  /// The account a «Где смотреть» service needs before it plays here.
  func watchSignIn(for offer: WatchOffer) -> WatchSignIn? {
    PlaybackSources.of(offer.provider.id).signIn(in: self)
  }
#endif

  /// The voice `filmixPlay` opens without a pick — the remembered one, else the first — and
  /// the quality it opens in for this viewer: the file's best within what the account plays.
  /// Nil when every file starts above that.
  func filmixOpening(season: Int? = nil, episode: Int? = nil) -> (file: FilmixFile, quality: Int)? {
    filmixFiles(season: season, episode: episode)
      .opening(upTo: FilmixAccount.shared.qualityLimit, voice: filmixVoice)
  }

  /// The same for «Где смотреть»'s row.
  var filmixRowOpening: (file: FilmixFile, quality: Int)? {
    let next = filmixEpisodeToPlay
    return filmixOpening(season: next?.season, episode: next?.episode)
  }

  /// The voice remembered for the title, else the last one picked, as `FilmixFile.voiceKey`.
  private var filmixVoice: String? {
    VersionSourceMemory.voice(for: titleID) ?? UserDefaults.standard.string(forKey: Self.filmixVoiceKey)
  }

  /// What one `filmixPlay` call gave: the video, or why not (nil: the generic «не отдал»).
  struct FilmixPlayOutcome {
    var video: ExternalVideo?
    var failure: String?
  }

  /// A film or an episode from Filmix as a video our player opens (trailer mode: nothing is
  /// reported to kino.pub). `translation` is a voice picked in the menu, which is remembered;
  /// without one, the remembered voice, else Filmix's first Russian one. Links are asked
  /// again here: Filmix issues them per request. Quality: the best this account plays (480p
  /// without an account, 720 with one, all with PRO); `maxLines`: the one chosen for downloads.
  func filmixPlay(season: Int? = nil, episode: Int? = nil, translation: String? = nil,
                  maxLines: Int? = nil) async -> FilmixPlayOutcome {
    guard let id = filmixPost?.id else { return FilmixPlayOutcome() }
    let picked = translation.map(FilmixFile.voiceKey)
    if let picked {
      VersionSourceMemory.recordVoice(picked, for: titleID)
      UserDefaults.standard.set(picked, forKey: Self.filmixVoiceKey)
    }
    // The limit goes with the token the links are asked with (a sign-in may finish meanwhile).
    let account = FilmixProvider.Account(token: FilmixAccount.storedToken, deviceID: FilmixAccount.deviceID,
                                         qualityLimit: FilmixAccount.shared.qualityLimit)
    let provider = FilmixProvider(account: account, voice: filmixVoice)
    guard let fresh = try? await provider.post(page: id) else { return FilmixPlayOutcome() }
    filmixPost = fresh
    let request: PlaybackRequest
    do {
      let video = FilmixProvider.Video(page: id, episode: Self.filmixEpisode(season: season, episode: episode), voice: picked)
      request = try await provider.playback(of: video, in: fresh, lines: maxLines)
    } catch FilmixProvider.Failure.rateLimited(let retryAfter) {
      return FilmixPlayOutcome(failure: Self.filmixRateLimitedText(retryAfter: retryAfter))
    } catch {
      return FilmixPlayOutcome()
    }
    FilmixPageMemory.record(id, for: titleID)
    let voice = request.stream.voice
    let voiceName = voice?.name ?? ""
    return FilmixPlayOutcome(video: asTitle(
      ExternalVideo(titleID: titleID, titleName: titleName, name: episode == nil ? "Filmix · \(voiceName)" : voiceName,
                    streamURL: request.url, userAgent: nil,
                    sourceKey: "filmix-\(id)-\(season ?? 0)-\(episode ?? 0)-\(voice?.id ?? "")",
                    isHLS: false, pageURL: fresh.pageURL),
      season: season, episode: episode))
  }

  static func filmixRateLimitedText(retryAfter: TimeInterval?) -> String {
    guard let retryAfter, retryAfter > 0 else { return String(localized: "MediaItem_FilmixRateLimited") }
    let wait = Swift.Duration.seconds(max(60, retryAfter))
      .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 1, fractionalPart: .hide(rounded: .up)))
    return String(format: String(localized: "MediaItem_FilmixRateLimitedFor"), wait)
  }

  /// The Filmix voice last picked (any title), as `FilmixFile.voiceKey`.
  static let filmixVoiceKey = "filmixVoice"
}

struct FilmixPlaybackSource: PlaybackSource {
  let id = "filmix"
  let name = "Filmix"
  let keyPrefix = "filmix"
  var playFailedText: String { String(localized: "MediaItem_FilmixPlayFailed") }

  /// It plays for a guest too.
  @MainActor var isConnected: Bool { true }

#if os(tvOS)
  @MainActor func signIn(in resolver: PlaybackResolver) -> WatchSignIn? {
    FilmixAccount.shared.isSignedIn || resolver.filmixRowFiles.contains { $0.best(upTo: FilmixClient.guestQuality) != nil }
      ? nil : .filmix
  }
#endif

  @MainActor func find(_ identity: MediaIdentity, in resolver: PlaybackResolver, loadOffers: @MainActor () async -> Void) async {
    resolver.filmixPost = await PlaybackResolver.findFilmix(identity, page: resolver.filmixPage)
    if resolver.filmixPost == nil, resolver.forgetFilmixPage() {
      resolver.filmixPost = await PlaybackResolver.findFilmix(identity, page: resolver.filmixPage)
    }
    // Lampac has a Filmix of its own.
    if resolver.filmixPost == nil { await resolver.findLampacCopy(on: id, identity: identity) }
  }

  @MainActor func plays(_ offer: WatchOffer, in resolver: PlaybackResolver) -> Bool { !resolver.filmixRowFiles.isEmpty }

  @MainActor func row(_ query: SourceQuery, in resolver: PlaybackResolver) -> VersionSource? {
    let opening = resolver.filmixOpening(season: query.season, episode: query.episode)
    let files = PlaybackResolver.filmixWithinReach(resolver.filmixFiles(season: query.season, episode: query.episode))
    guard let file = opening?.file ?? files.first else { return nil }
    var facts = TitlePlaybackFacts(sourceQuality: opening.map { TitlePlaybackFacts.mark(lines: $0.quality) }, captions: false)
    facts.say(OpeningVoice(label: file.displayName, language: file.isUkrainian ? "uk" : nil))
    return VersionSource(
      id: id, name: name, facts: facts, detail: file.displayName, voices: files.count,
      extent: query.countsSeries ? query.season.flatMap { SourceExtent(resolver.filmixExtent(season: $0), resolver.episodeNoun).text } : nil,
      resolve: resolver.press { await open(season: query.season, episode: query.episode, in: $0) })
  }

  @MainActor func openCard(in resolver: PlaybackResolver) async -> PlaybackAlternatives.Outcome {
    await openCard(voice: nil, in: resolver)
  }

  /// `voice`: the `translation` picked in the popup, where each voice is a row.
  @MainActor func openCard(voice: String?, in resolver: PlaybackResolver) async -> PlaybackAlternatives.Outcome {
    // A series: the episode Play opens, never another one.
    let numbers = resolver.filmixEpisodeToPlay
    if let numbers, resolver.filmixFiles(season: numbers.season, episode: numbers.episode).isEmpty {
      return .failed(String(format: "MediaItem_ServerNoEpisode".localized(resolver.episodeNoun), name, numbers.season, numbers.episode))
    }
    let outcome = await resolver.filmixPlay(season: numbers?.season, episode: numbers?.episode, translation: voice)
    return .init(outcome.video, orFailed: outcome.failure ?? playFailedText)
  }

  @MainActor func has(season: Int, episode: Int, in resolver: PlaybackResolver) -> Bool? {
    resolver.filmixPost == nil ? nil : !resolver.filmixFiles(season: season, episode: episode).isEmpty
  }

  @MainActor func episodes(in resolver: PlaybackResolver) -> [EpisodeSchedule] {
    (resolver.filmixPost?.episodes ?? [:]).flatMap { season, episodes in
      episodes.keys.map { EpisodeSchedule(episodeNumber: $0, seasonNumber: season) }
    }
  }

  @MainActor func play(season: Int?, episode: Int?, in resolver: PlaybackResolver) async -> SourcePlayOutcome {
    guard resolver.filmixPost != nil else {
      return await LampacPlaybackSource(id: id).play(season: season, episode: episode, in: resolver)
    }
    let outcome = await resolver.filmixPlay(season: season, episode: episode)
    return outcome.video.map(SourcePlayOutcome.play) ?? .failed(outcome.failure)
  }

  @MainActor func hasDownloads(in resolver: PlaybackResolver) -> Bool { !resolver.filmixRowFiles.isEmpty }

  @MainActor func hasDownload(season: Int?, episode: Int?, in resolver: PlaybackResolver) -> Bool {
    resolver.filmixFiles(season: season, episode: episode).contains { $0.best(upTo: FilmixAccount.shared.qualityLimit) != nil }
  }

  @MainActor func download(season: Int?, episode: Int?, maxLines: Int?, withSubtitles: Bool,
                           in resolver: PlaybackResolver) async -> SourceDownloadOutcome {
    guard resolver.filmixPost != nil else {
      return await resolver.downloadAsPlayed(from: id, season: season, episode: episode, maxLines: maxLines)
    }
    let outcome = await resolver.filmixPlay(season: season, episode: episode, maxLines: maxLines)
    guard let video = outcome.video else { return .failed(outcome.failure.map { .init(text: $0) }) }
    return .found(await PlaybackResolver.measured(PlaybackResolver.stream(of: video)))
  }
}

/// The Filmix page a title was last played from, on this device: the next play opens it
/// without searching Filmix by the title's names again.
@MainActor
enum FilmixPageMemory {
  private struct Kept: Codable {
    let titleID: Int
    let page: Int
  }

  private static let storageKey = "filmixPages.v1"
  private static let limit = 200
  /// The latest last.
  private static var kept: [Kept] = UserDefaults.standard.data(forKey: storageKey)
    .flatMap { try? JSONDecoder().decode([Kept].self, from: $0) } ?? []

  static func page(for titleID: Int) -> Int? { kept.last { $0.titleID == titleID }?.page }

  static func record(_ page: Int?, for titleID: Int) {
    guard titleID != 0, self.page(for: titleID) != page else { return }
    kept.removeAll { $0.titleID == titleID }
    if let page { kept.append(Kept(titleID: titleID, page: page)) }
    kept.removeFirst(max(0, kept.count - limit))
    if let data = try? JSONEncoder().encode(kept) { UserDefaults.standard.set(data, forKey: storageKey) }
  }
}
