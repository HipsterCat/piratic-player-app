//
//  PlaybackResolver.swift
//  Piratic
//

import CoreMediaServers
import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI
import ProviderAddon
import ProviderFilmix
import ProviderLampac
import ProviderOnlineVideo

/// **What `PlaybackResolver` knows a title by**: its ids, names and official episodes. The
/// title page is one (`MediaItemModel`); a card's Play, which has no page, is the other
/// (`RememberedTitle`).
@MainActor
protocol PlaybackTitle: AnyObject {
  /// Owned by the title, which it holds weakly.
  var resolver: PlaybackResolver { get }
  var mediaItem: MediaItem { get }
  /// Кинопаб does not have it: opened by its TMDB id.
  var isExternal: Bool { get }
  /// Not out yet, or shown only at festivals, by the page's own rule (`ExternalTitle.isUnreleased`):
  /// no source is believed by the title's name.
  var isUnreleased: Bool { get }
  /// The ids the sources are asked by; nil until known.
  var identity: MediaIdentity? { get }
  var externalMetadata: TitleMetadata { get }
  /// The worker title's own ids (`/v1/title`).
  var catalogIDs: [String: String] { get }
  var officialEpisodes: [EpisodeSchedule] { get }
  /// «Где смотреть»: soap4.me's film id comes with its offer.
  var watchOffers: [WatchOffer]? { get }
  /// Reads one official season into `officialEpisodes`, unless it is there.
  func ensureOfficialSeasonSchedule(_ seasonNumber: Int) async
  /// A source answered, or its answer was dropped.
  func sourceChanged(_ source: PlaybackResolver.Source)
}

extension PlaybackTitle {
  /// A card's Play opens what was already watched.
  var isUnreleased: Bool { false }

  // Asked of the title, not of its resolver: the caller may hold nothing else, and the
  // resolver finds nothing once the title is gone.

  func playCopy(from sourceID: String, season: Int? = nil, episode: Int? = nil) async -> ExternalVideo? {
    await resolver.playCopy(from: sourceID, season: season, episode: episode)
  }

  func soap4meSubtitleFiles(season: Int?, episode: Int?) async -> [Subtitle] {
    await resolver.soap4meSubtitleFiles(season: season, episode: episode)
  }

  func markOnServers(watched: Bool, episodes: [(season: Int, episode: Int)]? = nil) {
    resolver.markOnServers(watched: watched, episodes: episodes)
  }

  /// The episode Кинопаб's Play opens, in the official numbering; nil for a film and until
  /// the grid lines up.
  var primaryEpisodeNumbers: (season: Int, episode: Int)? {
    guard let (season, episode) = mediaItem.primaryEpisode else { return nil }
    let alignment = KinoEpisodeGrid.alignment(seasons: mediaItem.seasons ?? [], official: officialEpisodes)
    return alignment.hit(blockID: season.id, number: episode.number).map { ($0.official.season, $0.official.number) }
  }

  /// kino.pub's place for a film, or for an episode in the official numbering (lined up
  /// with kino.pub's season blocks the way the rail lines them up). Nil when kino.pub
  /// doesn't carry it, or the episode didn't line up.
  func kinoPubMark(season: Int?, episode: Int?) -> WatchingMetadata? {
    guard !isExternal else { return nil }
    guard let season, let episode else {
      guard !mediaItem.isSeries, !(mediaItem.videos ?? []).isEmpty else { return nil }
      return mediaItem.metadata
    }
    let seasons = mediaItem.seasons ?? []
    let alignment = KinoEpisodeGrid.alignment(seasons: seasons, official: officialEpisodes)
    guard let hit = alignment.hits.first(where: { $0.official.season == season && $0.official.number == episode }),
          let block = seasons.first(where: { $0.id == hit.kino.blockID }),
          let found = block.episodes.first(where: { $0.number == hit.kino.number }) else { return nil }
    return found.stamped(season: block.number, mediaId: block.mediaId ?? mediaItem.id, seriesTitle: mediaItem.displayTitle).metadata
  }

  /// kino.pub's own episode for an episode in the official numbering, ready to play (the
  /// player's failure alert offers it when another source failed). Nil when it didn't line up.
  func kinoPubEpisode(season: Int, episode: Int) -> Episode? {
    guard !isExternal else { return nil }
    return PlaybackResolver.kinoPubEpisode(season: season, episode: episode, in: mediaItem, official: officialEpisodes)
  }

  /// The official season and episode of kino.pub's own episode (its season block's number and
  /// the episode's number there), lined up the way the rail lines them up.
  func officialNumbers(kinoSeason: Int, episode: Int) -> (season: Int, episode: Int)? {
    let seasons = mediaItem.seasons ?? []
    guard let block = seasons.first(where: { $0.number == kinoSeason }) else { return nil }
    let alignment = KinoEpisodeGrid.alignment(seasons: seasons, official: officialEpisodes)
    guard let hit = alignment.hits.first(where: { $0.kino.blockID == block.id && $0.kino.number == episode })
    else { return nil }
    return (hit.official.season, hit.official.number)
  }

  /// A concert lives on VK Видео, Rutube and Яндекс, not on the film sites (Sasha 2026-12-23:
  /// «не думаю что концерты где-то еще будут»): Filmix and Lampac's film sources are not asked.
  var isConcert: Bool { mediaItem.presentation.showsSetlist }
}

/// **Where a film or an episode plays from, and its stream.** Asks every source the viewer
/// connected (soap4.me, Filmix, Lampac, Plex and Jellyfin, VK Видео and Rutube) and turns
/// the picked one into the `ExternalVideo` our player opens. It knows no page: what it needs
/// of the title comes through `PlaybackTitle`, and views read its answers from here.
///
/// Each source has its file, `PlaybackResolver+….swift`. The answers below are written only
/// there.
@MainActor
@Observable
final class PlaybackResolver {
  /// Whose answer changed (`PlaybackTitle.sourceChanged`).
  enum Source { case servers, filmix, lampacOffers }

  /// The title this resolves; it owns the resolver, so weak. Without it nothing is found.
  @ObservationIgnored
  private(set) weak var title: (any PlaybackTitle)?
  @ObservationIgnored
  let metadataService: MetadataService

  // MARK: Answers

  /// soap4.me's files of each episode (audio × quality), keyed `Soap4meSource.episodeKey`,
  /// for «Смотреть на soap4.me» in the episode's menu. Read once soap4.me is known to carry
  /// the series and this device may play from it.
  var soap4meFiles: [String: [Soap4mePlayback.File]] = [:]
  /// What soap4.me's file of the film is, read from the file itself (`probeSoap4meFilm`).
  var soap4meFilmFile: Soap4meFilmFile?
  /// The title on the viewer's Plex and Jellyfin servers, one per service: the first server
  /// that has it.
  var serverTitles: [MediaServerTitle] = [] {
    didSet { title?.sourceChanged(.servers) }
  }
  /// Their cards and rows in the lists. Set before `serverTitles`, which tells the page.
  var serverRows: [ServerRow] = []
  /// The services whose servers have each episode, by `Soap4meSource.episodeKey`.
  var serverEpisodes: [String: [String]] = [:]
  /// Their files of the film or an episode, asked as «Выберите версию» opens.
  var serverFiles: [ServerFileKey: ServerFile] = [:]
  /// What Filmix plays of this title (its voices; links are asked again at play time), nil
  /// while unknown or when Filmix does not carry it surely.
  var filmixPost: FilmixPost? {
    didSet { title?.sourceChanged(.filmix) }
  }
  /// The sources the viewer's own Lampac server lists for this title (Rezka's voices through
  /// phantom, Collaps, Kodik…), best first; empty without a server or while unknown.
  var lampacBalancers: [LampacBalancer] = []
  /// The source being checked, by name, while Lampac looks for a stream.
  var lampacStatus: String?
  /// «Где смотреть» services Lampac found this film on, by offer id (`rutube`, `vkvideo`,
  /// `anilibria`): their cards play that video here instead of searching the site.
  var lampacOffers: [String: LampacOffer] = [:] {
    didSet { title?.sourceChanged(.lampacOffers) }
  }
  /// What each Lampac source has for the film or the episode Play opens, asked when
  /// «Выберите версию» opens (`probeLampac`), by `LampacBalancer.playbackKey`.
  var lampacFacts: [String: LampacSourceFacts] = [:]
  /// Lampac is still checking which of its sources have the title.
  var lampacSearching = false
  /// What the viewer's plugins have of the film or an episode, asked with the lists of sources
  /// (`probeAddons`).
  var addonAnswers: [AddonKey: AddonAnswer] = [:]
  /// The series' episodes on VK Видео and Rutube, from its playlists (worker
  /// `/v1/online/episodes`, Sasha 2026-12-14). Nil until asked, for films and without a worker.
  var onlineEpisodes: OnlineEpisodes?

  // MARK: What was asked

  /// The plugins at work.
  @ObservationIgnored var addons: @MainActor () -> [Addon] = { AddonStore.shared.active }
  /// The episode list being fetched, for who can't take «not there yet» for «not there».
  @ObservationIgnored
  var soap4meFilesLoad: Task<Void, Never>?
  /// That fetch has not answered yet.
  @ObservationIgnored var soap4meFilesAsking = false
  /// The film's file was asked what it is, once a page.
  @ObservationIgnored var soap4meFilmAsked = false
  /// The series `soap4meFiles` lists.
  @ObservationIgnored var soap4meFilesSeries: Int?
  /// Every server that has it: a series may be split between two of one service.
  @ObservationIgnored
  var allServerTitles: [MediaServerTitle] = []
  /// What the servers were last asked for.
  @ObservationIgnored
  var serverIDs: MediaServerIDs?
  /// Answers about to join `lampacFacts`.
  @ObservationIgnored
  var lampacAnswers: [String: LampacSourceFacts] = [:]
  /// The sources asked to prove that they have a title not out yet (`proveLampac`).
  @ObservationIgnored
  var lampacProving: Set<String> = []
  /// The server `lampacFacts` came from.
  @ObservationIgnored
  var lampacFactsServer: LampacServer?
  /// «Выберите версию» was opened on this page: sources arriving later are asked too.
  @ObservationIgnored
  var lampacPickerOpen = false
  @ObservationIgnored
  var lampacProbeEpisode: (season: Int, episode: Int)?
  /// The pages Lampac was last asked by. A page saved in Title IDs, or read after the first
  /// ask, asks again.
  @ObservationIgnored
  var lampacPages: [String: URLQueryItem] = [:]
  /// The saved Filmix page `filmixPost` was asked with, nil when it was looked up by names.
  @ObservationIgnored var filmixAskedPage: Int?
  /// The ask still out, so the same one is not sent twice and an older one is dropped.
  @ObservationIgnored var filmixAsking: FilmixAsk?
  @ObservationIgnored var filmixLoad: Task<Void, Never>?
  @ObservationIgnored
  var lampacSearch: Task<Void, Never>?
  @ObservationIgnored
  private var tasks: [UUID: Task<Void, Never>] = [:]

  init(metadataService: MetadataService) {
    self.metadataService = metadataService
  }

  /// Set once by the title, at the end of its own `init`.
  func resolve(for title: any PlaybackTitle) { self.title = title }

  isolated deinit { cancel() }

  /// The title is gone: every search still out stops.
  func cancel() {
    tasks.values.forEach { $0.cancel() }
    tasks.removeAll()
    filmixAsking = nil
    soap4meFilesLoad?.cancel()
    soap4meFilesLoad = nil
    soap4meFilesAsking = false
    lampacSearch?.cancel()
    lampacSearch = nil
  }

  @discardableResult
  func track(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    let id = UUID()
    let task = Task { @MainActor [weak self] in
      defer { self?.tasks.removeValue(forKey: id) }
      guard !Task.isCancelled else { return }
      await operation()
    }
    tasks[id] = task
    return task
  }

  // MARK: The title

  var identity: MediaIdentity? { title?.identity }
  var externalMetadata: TitleMetadata { title?.externalMetadata ?? TitleMetadata() }
  var officialEpisodes: [EpisodeSchedule] { title?.officialEpisodes ?? [] }
  var watchOffers: [WatchOffer]? { title?.watchOffers }
  var catalogIDs: [String: String] { title?.catalogIDs ?? [:] }
  var titleID: Int { title?.mediaItem.id ?? 0 }
  /// «серия», or a TV show's «выпуск».
  var episodeNoun: EpisodeNoun { .of(titleID) }
  var titleName: String { title?.mediaItem.displayTitle ?? "" }
  var isSeriesTitle: Bool { title?.mediaItem.isSeriesTitle ?? false }
  var isConcert: Bool { title?.isConcert ?? false }
  var isReleased: Bool { !(title?.isUnreleased ?? false) }

  // MARK: Asking every source, as a page does

  /// The title's names or ids changed: the sources matched by them are asked again.
  func identityChanged(from old: MediaIdentity?) {
    if identity?.filmixKey != old?.filmixKey {
      loadFilmix()
      loadOnlineEpisodes()
    }
    // Lampac again once the Kinopoisk id comes (a TMDB page learns it late): HDVB and
    // others search by that id alone, by the name only without it, and «Home Sweet Home»
    // has many namesakes (2026-12-23).
    if identity?.lampacKey != old?.lampacKey { loadLampac() }
    if identity != old { loadServerTitles() }
  }

  /// The page learned that the title is out, or is not: what was found by its name is asked
  /// again or dropped.
  func releaseChanged() {
    loadFilmix()
    loadOnlineEpisodes()
    loadLampac()
  }

  // MARK: Asking one source, as a card's Play does

  /// Finds this title in one source and nothing else. `loadOffers`: `PlaybackSource.find`.
  func findCopy(on sourceID: String, identity: MediaIdentity, loadOffers: @MainActor () async -> Void) async {
    await PlaybackSources.of(sourceID).find(identity, in: self, loadOffers: loadOffers)
  }

  static func kinoPubEpisode(season: Int, episode: Int, in item: MediaItem,
                             official: [EpisodeSchedule]) -> Episode? {
    let seasons = item.seasons ?? []
    let alignment = KinoEpisodeGrid.alignment(seasons: seasons, official: official)
    guard let hit = alignment.hits.first(where: { $0.official.season == season && $0.official.number == episode }),
          let block = seasons.first(where: { $0.id == hit.kino.blockID }),
          let found = block.episodes.first(where: { $0.number == hit.kino.number }) else { return nil }
    return found.stamped(season: block.number, mediaId: block.mediaId ?? item.id, seriesTitle: item.displayTitle)
  }

  /// Whether the popup's row of a service plays the title in our player here: soap4.me where
  /// this device may, Filmix and Lampac where they have it.
  func playsInPiratic(_ offer: WatchOffer) -> Bool {
    PlaybackSources.of(offer.provider.id).plays(offer, in: self)
  }

  /// Another source's copy of this film (no numbers) or of an episode (official numbering)
  /// as the title itself: the player then treats it as it treats kino.pub's stream —
  /// subtitles and the dub decided, skip times, and the resume point and the watched mark
  /// kept in kino.pub's place for it, when kino.pub carries it (Sasha, 2026-12-13: «почему
  /// разные плееры такие?»).
  /// `sourceEpisodeName`: what the source itself calls the episode, shown only when the page
  /// has no name for it (soap4.me gives English names, the card a Russian one).
  func asTitle(_ video: ExternalVideo, season: Int? = nil, episode: Int? = nil,
               sourceEpisodeName: String? = nil) -> ExternalVideo {
    guard let title else { return video }
    var line: String?
    if let season, let episode {
      line = Self.episodeLine(season: season, episode: episode, official: officialEpisodes,
                              sourceName: sourceEpisodeName, noun: episodeNoun)
    }
    return video.with(content: .title(season: season, episode: episode),
                      kinoPubMark: title.kinoPubMark(season: season, episode: episode),
                      title: title.mediaItem, episodeLine: line)
  }

  /// An episode's number and the name its card shows, for the player.
  static func episodeLine(season: Int, episode: Int, official: [EpisodeSchedule], sourceName: String?,
                          noun: EpisodeNoun = .episode) -> String {
    let names = official.filter { $0.seasonNumber == season && $0.episodeNumber == episode }.compactMap(\.name)
    return EpisodeText(season: season, number: episode, name: KinoEpisodeGrid.preferredName(names, number: episode) ?? sourceName,
                       noun: noun)
      .formatted(.long)
  }

  /// The film or episode (official numbering) from the source `findCopy` found it in.
  func playCopy(from sourceID: String, season: Int? = nil, episode: Int? = nil) async -> ExternalVideo? {
    await play(from: sourceID, season: season, episode: episode).video
  }

  /// The same, with the reason when it does not play. A copy kept on the device goes first.
  func play(from sourceID: String, season: Int?, episode: Int?) async -> SourcePlayOutcome {
#if DEBUG
    if let stream = DebugLaunch.fixtureSourceStream {
      return .play(asTitle(ExternalVideo(titleID: titleID, titleName: titleName, name: sourceID,
                                         streamURL: stream, userAgent: nil, sourceKey: "\(sourceID)-fixture"),
                           season: season, episode: episode))
    }
#endif
    if let kept = downloadedCopy(from: sourceID, season: season, episode: episode) { return .play(kept) }
    return await PlaybackSources.of(sourceID).play(season: season, episode: episode, in: self)
  }
}
