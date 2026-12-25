//
//  PlaybackResolver+Filmix.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// Filmix: found by the worker's strict match, played with the viewer's token.
extension PlaybackResolver {
  /// Finds the title on Filmix (worker, strict match) and reads its voices as a guest.
  /// Only explicit playback uses the saved account token. A miss leaves `filmixPost` nil.
  ///
  /// Asked again each time the title's ids or names become known. What was found stays until
  /// the new answer is in: dropped meanwhile, it took «Где смотреть» and the focus on its card
  /// with it (Sasha, 2026-12-25). No answer at all changes nothing either.
  func loadFilmix() {
    guard let identity, !isConcert else {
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
    let files = if let season, let episode { post.files(season: season, episode: episode) } else { post.movie }
    return files.filter { !$0.isUkrainian } + files.filter(\.isUkrainian)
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
    switch offer.provider.id {
    case "soap4me": Self.hasSoap4meAccess ? nil : .soap4me
    case WatchOffer.filmix.provider.id:
      FilmixAccount.shared.isSignedIn || filmixRowFiles.contains { $0.best(upTo: FilmixClient.guestQuality) != nil }
        ? nil : .filmix
    default: nil
    }
  }
#endif

  /// The voice `filmixPlay` opens without a pick — the remembered one, else the first — and
  /// the quality it opens in for this viewer: the file's best within what the account plays.
  /// Nil when every file starts above that.
  func filmixOpening(season: Int? = nil, episode: Int? = nil) -> (file: FilmixFile, quality: Int)? {
    Self.filmixOpening(of: filmixFiles(season: season, episode: episode), limit: FilmixAccount.shared.qualityLimit,
                       voice: VersionSourceMemory.voice(for: titleID)
                         ?? UserDefaults.standard.string(forKey: Self.filmixVoiceKey))
  }

  /// The same for «Где смотреть»'s row.
  var filmixRowOpening: (file: FilmixFile, quality: Int)? {
    let next = filmixEpisodeToPlay
    return filmixOpening(season: next?.season, episode: next?.episode)
  }

  nonisolated static func filmixOpening(of files: [FilmixFile], limit: Int,
                                        voice: String?) -> (file: FilmixFile, quality: Int)? {
    let playable = files.compactMap { file in file.best(upTo: limit).map { (file: file, quality: $0) } }
    return playable.first { FilmixFile.voiceKey($0.file.translation) == voice } ?? playable.first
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
  /// without an account, 720 with one, all with PRO).
  ///
  /// The file is checked before the player gets it: Filmix's CDN answers 429 for a file it
  /// limits for this address (per file, not per host: on one host some voices answer 206,
  /// others 429 for up to 10 h), which AVPlayer only shows as a timeout. Without a picked
  /// voice the next voice is tried (at most four checks), only on 429: a check that merely
  /// failed (no answer, another status) doesn't veto the file, which goes to the player as
  /// before.
  func filmixPlay(season: Int? = nil, episode: Int? = nil, translation: String? = nil) async -> FilmixPlayOutcome {
    guard let id = filmixPost?.id else { return FilmixPlayOutcome() }
    let defaults = UserDefaults.standard
    if let translation {
      let key = FilmixFile.voiceKey(translation)
      VersionSourceMemory.recordVoice(key, for: titleID)
      defaults.set(key, forKey: Self.filmixVoiceKey)
    }
    // The limit that goes with the token the links are asked with (a sign-in may finish meanwhile).
    let limit = FilmixAccount.shared.qualityLimit
    guard let fresh = try? await FilmixClient.post(id: id, token: FilmixAccount.storedToken,
                                                   deviceID: FilmixAccount.deviceID) else { return FilmixPlayOutcome() }
    filmixPost = fresh
    // Only files this account may play: above the limit Filmix serves a placeholder.
    let files = filmixFiles(season: season, episode: episode).filter { $0.best(upTo: limit) != nil }
    let wanted = translation.map(FilmixFile.voiceKey)
      ?? VersionSourceMemory.voice(for: titleID)
      ?? defaults.string(forKey: Self.filmixVoiceKey)
    guard let first = files.first(where: { FilmixFile.voiceKey($0.translation) == wanted }) ?? files.first else {
      return FilmixPlayOutcome()
    }
    func video(_ file: FilmixFile, _ url: URL) -> ExternalVideo {
      FilmixPageMemory.record(id, for: titleID)
      let name = episode == nil ? "Filmix · \(file.displayName)" : file.displayName
      return asTitle(ExternalVideo(titleID: titleID, titleName: titleName, name: name,
                                   streamURL: url, userAgent: nil,
                                   sourceKey: "filmix-\(id)-\(season ?? 0)-\(episode ?? 0)-\(FilmixFile.voiceKey(file.translation))",
                                   isHLS: false, pageURL: fresh.pageURL),
                     season: season, episode: episode)
    }
    // A picked voice is played or reported, never swapped for another.
    let candidates = translation != nil ? [first] : [first] + files.filter { $0 != first }
    var limited = false
    var retryAfter: TimeInterval?
    var checks = 0
    for file in candidates where checks < 4 {
      guard let quality = file.best(upTo: limit), let url = file.url(quality: quality) else { continue }
      checks += 1
      switch await FilmixClient.check(url) {
      case .ok:
        return FilmixPlayOutcome(video: video(file, url))
      case let .rateLimited(seconds):
        limited = true
        if let seconds, seconds > 0, seconds <= 7 * 86_400 { retryAfter = min(retryAfter ?? seconds, seconds) }
      case .failed:
        // No verdict: the player gets the file, as before the check.
        return FilmixPlayOutcome(video: video(file, url))
      }
    }
    return FilmixPlayOutcome(failure: limited ? Self.filmixRateLimitedText(retryAfter: retryAfter) : nil)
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
