//
//  PlaybackResolver+Soap4me.swift
//  Piratic
//

import AVFoundation
import CoreModels
import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging
import PiraticMedia
import PiraticMetadata
import PiraticUI
import ProviderSoap4me

/// soap4.me: the viewer's own account, else the worker's on the owner's devices.
extension PlaybackResolver {
  /// Whether this series can play from soap4.me: soap4.me carries it, and the viewer signed
  /// in with their own soap4.me account (Sasha 2026-12-13: friends while Кинопаб is down) or
  /// this device holds the worker's admin token (the owner's paid account, 2026-11-29).
  var canPlayFromSoap4me: Bool {
    soap4meID != nil && Self.hasSoap4meAccess
  }

  /// The series on soap4.me: from its own answer about the title, else from «Где смотреть»'s
  /// card. The first can be older than the series there: «Гарри Поттер» was listed, and its
  /// card led a signed-in viewer to Settings (Sasha 2026-12-25).
  var soap4meID: Int? {
    externalMetadata.soap4meID ?? watchOffers?.first { $0.provider.id == "soap4me" }?.soap4meSeriesID
  }

  /// The viewer's own soap4.me account, else the worker's on the owner's devices.
  static var hasSoap4meAccess: Bool {
    Soap4meAccount.shared.isSignedIn || WorkerImageAdminTokenStore.isConfigured
  }

  /// soap4.me with one of the two accounts; nil when this device lacks it. Its files are the
  /// ones known here.
  /// - Parameter isOwn: the viewer's own account, straight from the device (its subscription,
  ///   its progress), not the worker's.
  private func soap4meProvider(isOwn: Bool) -> Soap4meProvider? {
    let account: Soap4meProvider.Account
    if isOwn {
      guard let client = Soap4meAccount.client else { return nil }
      account = .viewer(client)
    } else {
      guard let token = WorkerImageAdminTokenStore.token else { return nil }
      account = .worker(.init(
        episode: { [metadataService] in
          await metadataService.soap4mePlayback(sid: $0, season: $1, episode: $2, eid: $3, adminToken: token)
        },
        film: { [metadataService] in
          await metadataService.soap4meMoviePlayback(imdb: $0, kp: $1, adminToken: token)
        }))
    }
    let defaults = UserDefaults.standard
    return Soap4meProvider(
      account: account,
      preference: .init(voice: VersionSourceMemory.voice(for: titleID).flatMap(Int.init)
                          ?? defaults.object(forKey: Self.soap4meTranslateKey) as? Int,
                        quality: defaults.object(forKey: Self.soap4meQualityKey) as? Int),
      files: { [files = soap4meFiles] _ in files })
  }

  /// A play with the viewer's own account that soap4.me refused as signed out: the session
  /// goes, so Settings offers to sign in again.
  private func soap4meRequest(_ video: Soap4meProvider.Video, isOwn: Bool) async -> PlaybackRequest? {
    guard let provider = soap4meProvider(isOwn: isOwn) else { return nil }
    do {
      return try await provider.playback(of: provider.stream(of: video))
    } catch Soap4meAccountClient.Failure.signedOut {
      if case .viewer(let client) = provider.account { Soap4meAccount.shared.expire(token: client.session.token) }
      return nil
    } catch {
      return nil
    }
  }

  /// The same, answered before it returns: a card's Play waits for it.
  func findSoap4meFiles() async {
    guard canPlayFromSoap4me, let sid = soap4meID else { return }
    let files = await soap4meAvailableFiles(sid: sid)
    guard soap4meID == sid else { return }
    soap4meFilesSeries = sid
    soap4meFiles = files
  }

  private func soap4meAvailableFiles(sid: Int) async -> [String: [Soap4mePlayback.File]] {
    guard let client = Soap4meAccount.client else { return await metadataService.soap4meFiles(sid: sid) }
    do {
      let episodes = try await client.availableEpisodes(sid: sid)
      return Dictionary(episodes.map { (Soap4meSource.episodeKey(season: $0.season, episode: $0.episode), $0.files) },
                        uniquingKeysWith: { first, _ in first })
    } catch Soap4meAccountClient.Failure.signedOut {
      Soap4meAccount.shared.expire(token: client.session.token)
    } catch {}
    return [:]
  }

  func loadSoap4meFiles() {
    guard canPlayFromSoap4me, let sid = soap4meID else {
      soap4meFilesAsking = false
      soap4meFilesLoad = nil
      soap4meFiles = [:]
      return
    }
    // Another series' episodes say nothing of this one's.
    if let known = soap4meFilesSeries, known != sid { soap4meFiles = [:] }
    soap4meFilesSeries = sid
    soap4meFilesAsking = true
    soap4meFilesLoad = track { [weak self] in
      guard let self else { return }
      let files = await self.soap4meAvailableFiles(sid: sid)
      if self.soap4meFilesSeries == sid { self.soap4meFilesAsking = false }
      guard self.soap4meID == sid else { return }
      self.soap4meFiles = files
    }
  }

  /// «Где смотреть»'s row asks for the episodes' files when it has none: the list is fetched
  /// only as soap4.me's id changes, so one that came while the page was being built, or a
  /// fetch that failed, left the card without its quality and voice for good (Sasha
  /// 2026-12-30: «почему без качества соап»). Asked again with the row's next change.
  func probeSoap4me() {
    guard isSeriesTitle, canPlayFromSoap4me, soap4meFiles.isEmpty, !soap4meFilesAsking else { return }
    loadSoap4meFiles()
  }

  /// One episode from soap4.me, as a video our player opens (trailer mode: it reports
  /// nothing to kino.pub; its progress goes to soap4.me, and it opens where soap4.me says
  /// the viewer stopped). `eid` is a file picked in the menu, which is remembered; without
  /// one, the remembered voice and quality (`Soap4meSource.pick`), else the worker's best.
  /// Numbered as TMDB / TVmaze number it.
  func soap4mePlay(season: Int, episode: Int, eid: Int? = nil) async -> ExternalVideo? {
    if eid == nil, let kept = downloadedCopy(from: "soap4me", season: season, episode: episode) { return kept }
    guard let sid = soap4meID else { return nil }
    let files = soap4meFiles[Soap4meSource.episodeKey(season: season, episode: episode)] ?? []
    let defaults = UserDefaults.standard
    if let eid, let picked = files.first(where: { $0.eid == eid }) {
      VersionSourceMemory.recordVoice(String(picked.translate), for: titleID)
      defaults.set(picked.translate, forKey: Self.soap4meTranslateKey)
      defaults.set(picked.quality, forKey: Self.soap4meQualityKey)
    }
    guard let playback = await soap4mePlayback(sid: sid, season: season, episode: episode, eid: eid),
          case .episode(_, _, _, let played?) = Soap4meProvider.Video(key: playback.stream.key) else { return nil }
    return asTitle(ExternalVideo(titleID: titleID, titleName: titleName, name: nil,
                                 streamURL: playback.url, userAgent: nil, sourceKey: "soap4me-\(played)",
                                 isHLS: Self.isPlaylist(playback.url),
                                 resumeAt: playback.resumeAt,
                                 progressKey: Soap4meSource.progressKey(sid: sid, season: season, episode: episode,
                                                                        eid: played),
                                 pageURL: soap4mePageURL, subtitleFiles: Self.subtitles(playback.subtitles)),
                   season: season, episode: episode, sourceEpisodeName: playback.title)
  }

  /// soap4.me hands out films as HLS and episodes as MP4, or the other way round; only the
  /// link says which.
  nonisolated static func isPlaylist(_ url: URL) -> Bool {
    url.path.lowercased().contains(".m3u8")
  }

  /// The episode a series' soap4.me row opens (official numbering): the one Кинопаб's Play
  /// would. A series Кинопаб does not have goes on from what was last watched here, from
  /// soap4.me's own list.
  func soap4meEpisodeToPlay() async -> (season: Int, episode: Int)? {
    if let numbers = title?.primaryEpisodeNumbers { return numbers }
    guard title?.isExternal == true else { return nil }
    await soap4meFilesLoad?.value
    return soap4meNextEpisode
  }

  /// The same on a page without Кинопаб, among the files known so far.
  var soap4meNextEpisode: (season: Int, episode: Int)? {
    Self.episodeToPlay(in: soap4meFiles.filter { !$0.value.isEmpty }.map(\.key),
                       last: ExternalTitleProgress.last(titleID: titleID))
  }

  /// The seasons of the series on soap4.me, and how many episodes `season` has there.
  func soap4meExtent(season: Int) -> (seasons: [Int], episodes: Int) {
    let keys = soap4meFiles.keys.compactMap { key -> (Int, Int)? in
      let parts = key.split(separator: "x").compactMap { Int($0) }
      return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
    return (Array(Set(keys.map(\.0))).sorted(), keys.filter { $0.0 == season }.count)
  }

  /// The last watched episode while it is unfinished, else the next one there is; the first
  /// when nothing was watched. Specials (season 0) only while in them.
  nonisolated static func episodeToPlay(in keys: [String], last: ExternalTitleProgress.Last?)
    -> (season: Int, episode: Int)? {
    let all = keys.compactMap { key -> (season: Int, episode: Int)? in
      let parts = key.split(separator: "x").compactMap { Int($0) }
      return parts.count == 2 ? (parts[0], parts[1]) : nil
    }.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
    let first = all.first { $0.season > 0 } ?? all.first
    guard let last else { return first }
    if !last.isFinished, all.contains(where: { $0 == (last.season, last.episode) }) {
      return (last.season, last.episode)
    }
    return all.first { $0 > (last.season, last.episode) } ?? first
  }

  /// What soap4.me answers for the episode: the stream, its files, its subtitles.
  func soap4mePlayback(sid: Int, season: Int, episode: Int, eid: Int?) async -> PlaybackRequest? {
    await soap4meRequest(.episode(sid: sid, season: season, episode: episode, eid: eid), isOwn: Soap4meAccount.shared.isSignedIn)
  }

  /// Whether this model has found soap4.me's copy, so its subtitles can be asked for.
  var knowsSoap4meCopy: Bool {
    isSeriesTitle ? soap4meID != nil : watchOffers != nil
  }

  /// soap4.me's subtitle files for the film or the episode (official numbering), for
  /// another source's video (`SubtitlePool`).
  func soap4meSubtitleFiles(season: Int?, episode: Int?) async -> [Subtitle] {
    guard isSeriesTitle else { return Self.subtitles(await soap4meMoviePlayback()?.subtitles ?? []) }
    await soap4meFilesLoad?.value
    // Only the episode soap4.me has, never another one.
    guard let season, let episode, let sid = soap4meID,
          soap4meDefaultFile(season: season, episode: episode) != nil else { return [] }
    return Self.subtitles(await soap4mePlayback(sid: sid, season: season, episode: episode, eid: nil)?.subtitles ?? [])
  }

  /// Whether «Где смотреть»'s soap4.me card plays this title here: soap4.me carries it (its
  /// offer is listed) and this device may play from it.
  func playsSoap4meInApp(_ offer: WatchOffer) -> Bool {
    guard offer.provider.id == "soap4me", !offer.isComing else { return false }
    // A series plays its episode from soap4.me where this device may (Sasha 2026-12-15: the
    // card opened soap4.me's description and «Войдите…» on the owner's own iPhone).
    if isSeriesTitle { return canPlayFromSoap4me }
    return WorkerImageAdminTokenStore.isConfigured || (Soap4meAccount.shared.isSignedIn && offer.soap4meMovieID != nil)
  }

  /// The film from soap4.me as a video our player opens: from where soap4.me says the viewer
  /// stopped, its progress going back there (Sasha, 2026-11-30: «делаем всё … внутри»).
  func soap4mePlayMovie() async -> ExternalVideo? {
    if let kept = downloadedCopy(from: "soap4me", season: nil, episode: nil) { return kept }
    guard let playback = await soap4meMoviePlayback(),
          case .film(let id) = Soap4meProvider.Video(key: playback.stream.key) else { return nil }
    return asTitle(ExternalVideo(titleID: titleID, titleName: titleName, name: "soap4.me",
                                 streamURL: playback.url, userAgent: nil,
                                 sourceKey: "soap4me-movie-\(id)",
                                 isHLS: Self.isPlaylist(playback.url),
                                 resumeAt: playback.resumeAt,
                                 progressKey: Soap4meSource.movieProgressKey(id: id),
                                 pageURL: soap4mePageURL, subtitleFiles: Self.subtitles(playback.subtitles)))
  }

  func soap4meMoviePlayback() async -> PlaybackRequest? {
    guard !isSeriesTitle else { return nil }
    if Soap4meAccount.shared.isSignedIn,
       let id = watchOffers?.first(where: { $0.provider.id == "soap4me" })?.soap4meMovieID {
      // The viewer's own account, by soap4.me's id on «Где смотреть»'s card.
      return await soap4meRequest(.film(id: id), isOwn: true)
    }
    return await soap4meRequest(.filmByIDs(imdb: identity?.imdb, kinopoisk: identity?.kinopoisk), isOwn: false)
  }

  /// The show's page on soap4.me, as its score links it: what the player's Share hands out
  /// for a soap4.me video. Nil (the title's own page then) when soap4.me gave none.
  var soap4mePageURL: URL? {
    externalMetadata.externalRatings.first { $0.kind == .soap4me }?.url
  }

  /// soap4.me's subtitle files in kino.pub's shape, which the player's subtitle decision
  /// reads (a file without a language is taken as English: soap4.me subtitles foreign shows).
  static func subtitles(_ files: [PlaybackRequest.Subtitle]) -> [Subtitle] {
    files.map { Subtitle(lang: $0.language ?? "en", shift: 0, embed: false, url: $0.url.absoluteString) }
  }

  /// The file `soap4mePlay` opens for an episode without a pick: the remembered voice and
  /// quality, else the best. Nil when soap4.me has none for it or this device can't play it.
  func soap4meDefaultFile(season: Int, episode: Int) -> Soap4mePlayback.File? {
    guard canPlayFromSoap4me else { return nil }
    let files = soap4meFiles[Soap4meSource.episodeKey(season: season, episode: episode)] ?? []
    let defaults = UserDefaults.standard
    let translate = VersionSourceMemory.voice(for: titleID).flatMap(Int.init)
      ?? defaults.object(forKey: Self.soap4meTranslateKey) as? Int
    return Soap4meSource.pick(files, translate: translate,
                              quality: defaults.object(forKey: Self.soap4meQualityKey) as? Int)
  }

  /// A film on soap4.me is one file, and soap4.me names neither its quality nor its sound
  /// before it plays, so its «Где смотреть» card had nothing to say but «В Пиратике · по
  /// подписке» (Sasha 2026-12-30: «почему без качества соап»), and the line above Play only
  /// the length (Sasha 2027-01-01: «а где тут звук и сс»). The file says it itself: its
  /// description gives the link (no viewing is counted: that is a call of its own), and the
  /// playlist or the head of the MP4 the picture's size, the sounds and the subtitles. Once a page.
  func probeSoap4meFilm() {
    guard !isSeriesTitle, !soap4meFilmAsked else { return }
    guard (watchOffers ?? []).contains(where: { playsSoap4meInApp($0) }) else {
      if let offer = watchOffers?.first(where: { $0.provider.id == "soap4me" }) {
        Logger.app.notice("soap4me film: listed, not playable here (film id \(offer.soap4meMovieID.map(String.init) ?? "none", privacy: .public), signed in \(Soap4meAccount.shared.isSignedIn), owner \(WorkerImageAdminTokenStore.isConfigured))")
      }
      return
    }
    soap4meFilmAsked = true
    _ = track { [weak self] in
      guard let self else { return }
      guard let playback = await self.soap4meMoviePlayback() else {
        Logger.app.notice("soap4me film: no link to its file")
        self.soap4meFilmAsked = false
        return
      }
      var file = await Self.soap4meFile(playback.url)
      let named = file.audio.map { "\($0.typeTitle ?? "") [\($0.lang)]" }.joined(separator: ", ")
      Logger.app.notice("soap4me film: \(file.quality ?? "no size", privacy: .public), sounds: \(named.isEmpty ? "none named" : named, privacy: .public), subtitles: \(file.hasSubtitles ? "in the file" : "not in the file", privacy: .public) + \(playback.subtitles.count), host \(playback.url.host() ?? "", privacy: .public)")
      guard !Task.isCancelled else { return }
      file.hasSubtitles = file.hasSubtitles || !playback.subtitles.isEmpty
      self.soap4meFilmFile = file.isEmpty ? nil : file
      // Nothing read: asked again with the row's next change, not kept as an answer.
      if file.isEmpty { self.soap4meFilmAsked = false }
    }
  }

  /// What soap4.me's file of the film says of itself, as marks: its quality, the voice the
  /// player opens it with, CC. Worked out when asked: the voice follows the viewer's last pick.
  var soap4meFilmFacts: TitlePlaybackFacts? {
    guard let file = soap4meFilmFile else { return nil }
    var facts = TitlePlaybackFacts(sourceQuality: file.quality, captions: file.hasSubtitles)
    // Sounds without a language say nothing: one of them is not «the original» for that.
    if let item = title?.mediaItem, file.audio.contains(where: { !AudioTracks.isUnnamedLanguage($0.lang) }) {
      facts.say(OpeningVoice(of: item, tracks: file.audio, title: item, languages: externalMetadata.titleLanguages))
    }
    return facts.isEmpty ? nil : facts
  }

  /// A film's file, read from its header (or, for a playlist, from its list of tracks); empty
  /// where it does not answer in time. soap4.me's storage takes seconds a request, and a
  /// header is several of them.
  nonisolated static func soap4meFile(_ url: URL) async -> Soap4meFilmFile {
    let kind = url.pathExtension.lowercased()
    let started = Date()
    let read: Soap4meFilmFile? = await withTaskGroup(of: Soap4meFilmFile?.self) { group in
      group.addTask { kind == "m3u8" ? await soap4mePlaylistFile(url) : await soap4meHeaderFile(url) }
      group.addTask {
        try? await Task.sleep(for: .seconds(40))
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
    let seconds = Int(Date().timeIntervalSince(started))
    Logger.app.notice("soap4me film: \(read == nil ? "no answer" : "read", privacy: .public) in \(seconds) s, file kind \(kind.isEmpty ? "none" : kind, privacy: .public)")
    return read ?? Soap4meFilmFile()
  }

  private nonisolated static func soap4meHeaderFile(_ url: URL) async -> Soap4meFilmFile {
    let asset = AVURLAsset(url: url)
    var file = Soap4meFilmFile()
    let tracks: [AVAssetTrack]
    do {
      tracks = try await asset.load(.tracks)
    } catch {
      Logger.app.notice("soap4me film: its header did not read: \(String(describing: error), privacy: .public)")
      return file
    }
    if let video = tracks.first(where: { $0.mediaType == .video }), let size = try? await video.load(.naturalSize) {
      file.quality = soap4meMark(width: Int(size.width), height: Int(size.height))
    }
    // A playlist under a link without an extension has no tracks of its own, only variants.
    if file.quality == nil, let variants = try? await asset.load(.variants) {
      let sizes = variants.compactMap { $0.videoAttributes?.presentationSize }
      if let size = sizes.max(by: { $0.width * $0.height < $1.width * $1.height }) {
        file.quality = soap4meMark(width: Int(size.width), height: Int(size.height))
      }
    }
    // The player's own lists: every sound and every subtitle the file offers.
    if let group = try? await asset.loadMediaSelectionGroup(for: .audible) {
      await RenditionNames.load(group)
      file.audio = soap4meSounds(group.options.map {
        (name: $0.renditionName, language: $0.renditionLanguageCode, describesVideo: $0.describesVideoForAccessibility)
      })
    }
    if file.audio.isEmpty, let audio = tracks.first(where: { $0.mediaType == .audio }),
       let code = try? await audio.load(.languageCode) {
      file.audio = soap4meSounds([(name: "", language: code, describesVideo: false)])
    }
    if let group = try? await asset.loadMediaSelectionGroup(for: .legible) {
      file.hasSubtitles = group.options.contains { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
    }
    return file
  }

  private nonisolated static func soap4mePlaylistFile(_ url: URL) async -> Soap4meFilmFile {
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    request.httpMethod = "GET"
    guard let (data, _) = try? await URLSession.shared.data(for: request),
          let text = String(data: data, encoding: .utf8) else { return Soap4meFilmFile() }
    return soap4mePlaylistFile(text)
  }

  /// What a master playlist offers: its largest picture, every sound, subtitles that are more
  /// than the signs.
  nonisolated static func soap4mePlaylistFile(_ text: String) -> Soap4meFilmFile {
    let manifest = HLSManifestParser.parse(text)
    let sizes = manifest.variants.compactMap { variant -> (width: Int, height: Int)? in
      let size = (variant.resolution ?? "").split(separator: "x").compactMap { Int($0) }
      return size.count == 2 ? (size[0], size[1]) : nil
    }
    let best = sizes.max { $0.width * $0.height < $1.width * $1.height }
    let audio = manifest.renditions.filter { $0.type == "AUDIO" }
    return Soap4meFilmFile(
      quality: best.flatMap { soap4meMark(width: $0.width, height: $0.height) },
      audio: soap4meSounds(audio.map {
        (name: $0.name ?? "", language: ExternalSubtitleInjection.languageKey(of: $0) ?? "", describesVideo: false)
      }),
      hasSubtitles: manifest.renditions.contains { $0.type == "SUBTITLES" && !$0.forced })
  }

  private struct Soap4meSound: AudioRendition {
    let renditionName: String
    let renditionLanguageCode: String
    let describesVideoForAccessibility: Bool
  }

  /// The sounds as the player's menu reads them (`AudioRenditions.menu`), a group repeated for
  /// every picture size once. A dub named without its language is in the one its name says,
  /// Russian unless it names another (`LampacVoiceLabel`).
  private nonisolated static func soap4meSounds(
    _ sounds: [(name: String, language: String, describesVideo: Bool)]
  ) -> [AudioTrackInfo] {
    var seen = Set<String>()
    let distinct = sounds.compactMap { sound -> Soap4meSound? in
      var language = sound.language
      // An option without a code answers with its display name.
      if AudioTracks.isUnnamedLanguage(language) || !LanguageNames.isStandardCode(language) {
        language = LampacVoiceLabel.kindTag(sound.name) == nil ? "" : LampacVoiceLabel.dubLanguage(sound.name)
      }
      guard seen.insert("\(language)|\(sound.name)").inserted else { return nil }
      return Soap4meSound(renditionName: sound.name, renditionLanguageCode: language,
                          describesVideoForAccessibility: sound.describesVideo)
    }
    return AudioRenditions.menu(from: distinct)
  }

  /// 4K by the width as well: a wide film's 3840×1600 has no 2160 lines.
  nonisolated static func soap4meMark(width: Int, height: Int) -> String? {
    guard width > 0, height > 0 else { return nil }
    if width >= 3800 || height >= 2160 { return "4K" }
    return width >= 1280 || height >= 720 ? "HD" : "SD"
  }

  /// The voice-over kind and quality last picked for soap4.me (any series).
  static let soap4meTranslateKey = "soap4meTranslate"

  static let soap4meQualityKey = "soap4meQuality"
}

/// What a film's file on soap4.me holds (`PlaybackResolver.probeSoap4meFilm`).
struct Soap4meFilmFile: Equatable, Sendable {
  /// «4K», «HD», «SD».
  var quality: String?
  var audio: [AudioTrackInfo] = []
  var hasSubtitles = false

  var isEmpty: Bool { self == Soap4meFilmFile() }
}

struct Soap4mePlaybackSource: PlaybackSource {
  let id = "soap4me"
  let name = "soap4.me"
  let keyPrefix = "soap4me"
  let tier = 2
  let listsOwnFiles = true
  /// Its id for a series comes with its scores.
  let metadataSources: Set<MetadataSourceID> = [.soap4me]

  /// Asked for every title (Sasha 2026-12-22: «зачем показывать не нашлось?»: gone once it
  /// lacks it).
  let isNamedWhileAsked = true
  var playFailedText: String { String(localized: "MediaItem_Soap4mePlayFailed") }

  @MainActor var isConnected: Bool { PlaybackResolver.hasSoap4meAccess }
  @MainActor var needsSignIn: Bool { !PlaybackResolver.hasSoap4meAccess }

#if os(tvOS)
  @MainActor func signIn(in resolver: PlaybackResolver) -> WatchSignIn? {
    PlaybackResolver.hasSoap4meAccess ? nil : .soap4me
  }
#endif

  /// A series is found by its id, which comes with the metadata, a film through the owner's
  /// worker by the title's ids; the viewer's own account wants soap4.me's film id.
  @MainActor func find(_ identity: MediaIdentity, in resolver: PlaybackResolver, loadOffers: @MainActor () async -> Void) async {
    guard !identity.isSeries, Soap4meAccount.shared.isSignedIn else { return }
    await loadOffers()
  }

  @MainActor func finishFinding(_ identity: MediaIdentity, in resolver: PlaybackResolver,
                                loadOffers: @MainActor () async -> Void) async {
    // Its answer about the series can be older than the series there: «Где смотреть» knows.
    if identity.isSeries, resolver.soap4meID == nil { await loadOffers() }
    await resolver.findSoap4meFiles()
  }

  @MainActor func plays(_ offer: WatchOffer, in resolver: PlaybackResolver) -> Bool {
    resolver.playsSoap4meInApp(offer) || PlaybackResolver.playsThroughLampac(offer)
  }

  /// What the episode has on soap4.me (Sasha 2026-12-14: «по соап4ме озвучки не пишешь»): its
  /// best quality, voice-over and/or original, subtitles; and the seasons.
  @MainActor func row(_ query: SourceQuery, in resolver: PlaybackResolver) -> VersionSource? {
    guard let season = query.season, let episode = query.episode else {
      guard playsFilm(in: resolver) else { return nil }
      return VersionSource(id: id, name: name, facts: resolver.soap4meFilmFacts,
                           resolve: resolver.press { await open(season: nil, episode: nil, in: $0) })
    }
    guard let file = resolver.soap4meDefaultFile(season: season, episode: episode) else { return nil }
    let files = resolver.soap4meFiles[Soap4meSource.episodeKey(season: season, episode: episode)] ?? [file]
    return VersionSource(
      id: id, name: name, facts: Self.facts(files, opening: file, in: resolver),
      opening: Self.facts([file], opening: file, in: resolver),
      extent: query.countsSeries ? extent(season: season, in: resolver)?.text : nil,
      resolve: resolver.press { await open(season: season, episode: episode, in: $0) })
  }

  @MainActor func opening(season: Int?, episode: Int?, in resolver: PlaybackResolver) -> TitlePlaybackFacts? {
    guard let season, let episode else { return resolver.soap4meFilmFacts }
    guard let file = resolver.soap4meDefaultFile(season: season, episode: episode) else { return nil }
    return Self.facts([file], opening: file, in: resolver)
  }

  @MainActor func extent(season: Int, in resolver: PlaybackResolver) -> SourceExtent? {
    SourceExtent(resolver.soap4meExtent(season: season), resolver.episodeNoun)
  }

  @MainActor func lead(next: EpisodeNumbers?, in resolver: PlaybackResolver) -> SourceLead? {
    var episode: EpisodeNumbers?
    if resolver.isSeriesTitle {
      guard resolver.canPlayFromSoap4me, resolver.soap4meFiles.contains(where: { !$0.value.isEmpty }) else { return nil }
      episode = resolver.soap4meNextEpisode.map { EpisodeNumbers(season: $0.season, episode: $0.episode) }
    } else if !playsFilm(in: resolver) {
      return nil
    }
    return SourceLead(episode: episode, resolve: resolver.press { await openCard(in: $0) })
  }

  /// A series: the episode Play opens, only when soap4.me has that episode; else its number is
  /// named, never another episode (Sasha 2026-12-15: «посмотреть не могу»; soap4.me lists Stick
  /// 2x01–2x06 only).
  @MainActor func openCard(in resolver: PlaybackResolver) async -> PlaybackAlternatives.Outcome {
    guard resolver.isSeriesTitle else { return await open(season: nil, episode: nil, in: resolver) }
    await resolver.soap4meFilesLoad?.value
    // The list never came, or the viewer signed in on this page: asked now.
    if resolver.soap4meFiles.isEmpty { await resolver.findSoap4meFiles() }
    guard let (season, episode) = await resolver.soap4meEpisodeToPlay(), !resolver.soap4meFiles.isEmpty else {
      return .failed(playFailedText)
    }
    guard resolver.soap4meDefaultFile(season: season, episode: episode) != nil else {
      return .failed(String(format: "MediaItem_Soap4meNoEpisode".localized(resolver.episodeNoun), season, episode))
    }
    return await open(season: season, episode: episode, in: resolver)
  }

  /// The best quality and the subtitles of `files`, the voice of the one that opens. Written
  /// like Кинопаб's (Sasha: «DUB Рус»): soap4.me's voice-over is a Russian dub, «Рус · DUB»;
  /// the original sound by its own short name («Eng»), or «Ориг».
  @MainActor private static func facts(_ files: [Soap4mePlayback.File], opening file: Soap4mePlayback.File,
                                       in resolver: PlaybackResolver) -> TitlePlaybackFacts {
    let quality: String? = switch files.map(\.quality).max() ?? file.quality {
    case 4: "4K"
    case 2, 3: "HD"
    case 1: "SD"
    default: nil
    }
    var facts = TitlePlaybackFacts(sourceQuality: quality, captions: files.contains { $0.translate == 2 || $0.translate == 3 })
    let voiced = file.translate == 3 || file.translate == 4
    facts.say(voiced ? OpeningVoice(language: OpeningVoice.shortLanguage("ru"), voicing: "DUB")
                : OpeningVoice(language: resolver.externalMetadata.titleLanguages.originalKey
                                 .flatMap(OpeningVoice.shortLanguage) ?? AudioTracks.originalLanguageShortName))
    return facts
  }

  @MainActor func saysItLacks(season: Int, episode: Int, in resolver: PlaybackResolver) -> Bool {
    resolver.canPlayFromSoap4me && has(season: season, episode: episode, in: resolver) == false
  }

  @MainActor func has(season: Int, episode: Int, in resolver: PlaybackResolver) -> Bool? {
    resolver.soap4meFiles.isEmpty ? nil : resolver.soap4meDefaultFile(season: season, episode: episode) != nil
  }

  @MainActor func episodes(in resolver: PlaybackResolver) -> [EpisodeSchedule] {
    resolver.soap4meFiles.filter { !$0.value.isEmpty }.keys.compactMap { key in
      let numbers = key.split(separator: "x").compactMap { Int($0) }
      return numbers.count == 2 ? EpisodeSchedule(episodeNumber: numbers[1], seasonNumber: numbers[0]) : nil
    }
  }

  @MainActor func play(season: Int?, episode: Int?, in resolver: PlaybackResolver) async -> SourcePlayOutcome {
    guard let season, let episode else { return .init(await resolver.soap4mePlayMovie()) }
    // Only the episode soap4.me has, never another one.
    guard resolver.soap4meDefaultFile(season: season, episode: episode) != nil else { return .failed(nil) }
    return .init(await resolver.soap4mePlay(season: season, episode: episode))
  }

  @MainActor func hasDownloads(in resolver: PlaybackResolver) -> Bool {
    resolver.isSeriesTitle ? resolver.canPlayFromSoap4me && !resolver.soap4meFiles.isEmpty : playsFilm(in: resolver)
  }

  @MainActor func hasDownload(season: Int?, episode: Int?, in resolver: PlaybackResolver) -> Bool {
    guard let season, let episode else { return playsFilm(in: resolver) }
    return resolver.soap4meDefaultFile(season: season, episode: episode) != nil
  }

  @MainActor private func playsFilm(in resolver: PlaybackResolver) -> Bool {
    (resolver.watchOffers ?? []).contains { resolver.playsSoap4meInApp($0) }
  }

  @MainActor func download(season: Int?, episode: Int?, maxLines: Int?, withSubtitles: Bool,
                           in resolver: PlaybackResolver) async -> SourceDownloadOutcome {
    guard let stream = await resolver.soap4meDownload(season: season, episode: episode, maxLines: maxLines) else { return .failed(nil) }
    return .found(await PlaybackResolver.measured(stream))
  }
}
