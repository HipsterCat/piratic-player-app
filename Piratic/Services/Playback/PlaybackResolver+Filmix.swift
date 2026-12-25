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
      if filmixPost != nil { filmixPost = nil }
      return
    }
    let key = identity.filmixKey
    track { [weak self] in
      let post: FilmixPost?
      do { post = try await Self.askFilmix(identity) } catch { return }
      guard let self, self.identity?.filmixKey == key, self.filmixPost != post else { return }
      self.filmixPost = post
    }
  }

  static func findFilmix(_ identity: MediaIdentity) async -> FilmixPost? {
    (try? await askFilmix(identity)) ?? nil
  }

  /// Nil: Filmix does not carry the title. Throws when it could not be asked.
  static func askFilmix(_ identity: MediaIdentity) async throws -> FilmixPost? {
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled, identity.year > 0,
          let base = workerBase,
          let entry = try await FilmixClient.lookup(
            base: base, imdb: identity.imdb, kinopoisk: identity.kinopoisk,
            nameRu: identity.title, nameOriginal: identity.originalTitle, year: identity.year,
            isSeries: identity.isSeries, runtime: identity.runtimeMinutes) else { return nil }
    let post = try await FilmixClient.post(id: entry.id, token: nil, deviceID: FilmixAccount.deviceID)
    return post.isEmpty ? nil : post
  }

  /// The voices Filmix offers for a film, or an episode (TMDB / TVmaze numbering), Russian
  /// first (Filmix lists Ukrainian ones beside them).
  /// Filmix's seasons of the series, and how many episodes `season` has there.
  func filmixExtent(season: Int) -> (seasons: [Int], episodes: Int) {
    guard let post = filmixPost else { return ([], 0) }
    return (post.episodes.keys.sorted(), post.episodes[season]?.count ?? 0)
  }

  func filmixFiles(season: Int? = nil, episode: Int? = nil) -> [FilmixFile] {
    guard let post = filmixPost else { return [] }
    let files = if let season, let episode { post.files(season: season, episode: episode) } else { post.movie }
    return files.filter { !$0.isUkrainian } + files.filter(\.isUkrainian)
  }

#if os(tvOS)
  /// The film plays from Filmix now, or will once the viewer signs in: a guest gets 480p at
  /// most, and many films start higher.
  var listsFilmixFilm: Bool {
    let limit = max(FilmixAccount.shared.qualityLimit, FilmixClient.accountQuality)
    return filmixFiles().contains { $0.best(upTo: limit) != nil }
  }

  /// The account a «Где смотреть» service needs before it plays here.
  func watchSignIn(for offer: WatchOffer) -> WatchSignIn? {
    switch offer.provider.id {
    case "soap4me": Self.hasSoap4meAccess ? nil : .soap4me
    case WatchOffer.filmix.provider.id:
      FilmixAccount.shared.isSignedIn || filmixFiles().contains { $0.best(upTo: FilmixClient.guestQuality) != nil }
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
