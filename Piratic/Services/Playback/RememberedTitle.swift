//
//  RememberedTitle.swift
//  Piratic
//

import CoreMediaServers
import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// **A title played without its page**: a card's Play in the source remembered for it
/// (`RememberedSourcePlayback`), another source's subtitles (`SubtitlePool`), a mark for the
/// viewer's servers. It asks the one source named and reads only what lines its episodes up
/// with Кинопаб's; reviews, ratings, trailers and the other sources are the page's.
@MainActor
final class RememberedTitle: PlaybackTitle {
  let mediaItem: MediaItem
  let resolver: PlaybackResolver
  private(set) var identity: MediaIdentity?
  private(set) var externalMetadata = TitleMetadata()
  private(set) var officialEpisodes: [EpisodeSchedule] = []
  private(set) var watchOffers: [WatchOffer]?
  /// The worker title's ids are the page's to ask for.
  let catalogIDs: [String: String] = [:]

  private let external: ExternalTitle?
  private let metadataService: MetadataService
  private var metadataLoaded = false
  private var loadedSeasons = Set<Int>()
  private var requestedSeasons = Set<Int>()

  var isExternal: Bool { external != nil }

  init(_ item: MediaItem, metadataService: MetadataService = AppContext.shared.metadataService) {
    var item = item
    external = ExternalTitle(itemID: item.id)
    // Кинопаб's titles only: the watched episodes of this device, and the copy the player reads.
    if external == nil { AppContext.shared.localProgressStore.takeUp(&item) }
    mediaItem = item
    self.metadataService = metadataService
    resolver = PlaybackResolver(metadataService: metadataService)
    resolver.resolve(for: self)
#if DEBUG
    // `-PIRATICDetailFixture`: the stand-in's own episodes, as its page has them.
    if DebugLaunch.slowMetadata == nil, let fixture = DetailFixture.launched, fixture.itemID == item.id {
      officialEpisodes = fixture.allSchedules
      loadedSeasons = Set(officialEpisodes.map(\.seasonNumber))
    }
#endif
  }

  /// Nothing on screen shows the answers.
  func sourceChanged(_ source: PlaybackResolver.Source) {}

  // MARK: Looking it up

  /// Finds this title in one source and nothing else. `kinoSeason`: the kino.pub season
  /// block of the episode to play, whose official numbers the sources go by.
  func prepare(from sourceID: String, kinoSeason: Int?) async {
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled else { return }
    var asking = MediaIdentity(mediaItem: mediaItem)
    if let external {
      // Its stand-in id says nothing to the worker or a server; its TMDB id does.
      asking = asking.withLinked(imdb: asking.imdb, tmdb: external.tmdbKey)
    } else if asking.imdb == nil, let linked = await metadataService.linkedIdentity(for: asking) {
      asking = linked
    }
    identity = asking
    async let copy: Void = findCopy(on: sourceID, identity: asking)
    if let kinoSeason {
      await loadOfficialMetadata(asking, sourceID: sourceID)
      await ensureSeasonSchedule(kinoSeason)
    } else if external != nil, asking.imdb == nil {
      // A server may know the film by its IMDb id alone.
      await loadOfficialMetadata(asking, sourceID: sourceID)
    }
    await copy
    // The episode's numbers came with more of the title's ids.
    if MediaServers.sourceIDs.contains(sourceID), resolver.serverTitles.isEmpty { await resolver.findServerTitles() }
    if sourceID == "soap4me" {
      // Its answer about the series can be older than the series there: «Где смотреть» knows.
      if asking.isSeries, resolver.soap4meID == nil { watchOffers = await offers(asking) }
      await resolver.findSoap4meFiles()
    }
  }

  /// A place of the viewer's own server: its copy is known, nothing is looked up. The
  /// official schedule lines the episode up with kino.pub's, which keeps the resume point
  /// and the watched mark; a title kino.pub lacks needs it only for the episode after this
  /// one, so playing does not wait for it.
  func prepare(_ place: MediaServerPlace, on source: TVSource) async {
    let known = MediaIdentity(mediaItem: mediaItem)
    let asking = external.map { known.withLinked(imdb: known.imdb, tmdb: $0.tmdbKey) } ?? known
    identity = asking
    let itemIDs = [place.seriesID ?? place.itemID]
    guard let seriesID = place.seriesID, let season = place.season, let episode = place.episode else {
      resolver.setServerTitles([MediaServerTitle(source: source, itemIDs: itemIDs)])
      return
    }
    resolver.setServerTitles([MediaServerTitle(source: source, itemIDs: itemIDs,
                                               episodes: [MediaServerEpisode(season: season, episode: episode,
                                                                             itemID: place.itemID)])])
    // The rest of the series, for the next episode.
    resolver.track { [weak resolver] in
      let episodes = await MediaServers.shared.episodes(ofSeries: seriesID, on: source)
      guard let resolver, episodes.contains(where: { $0.itemID == place.itemID }) else { return }
      resolver.setServerTitles([MediaServerTitle(source: source, itemIDs: itemIDs, episodes: episodes)])
    }
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled else { return }
    let schedule = resolver.track { [weak self] in
      guard let self else { return }
      await self.loadOfficialMetadata(asking, sourceID: source.kind.rawValue)
      await self.ensureOfficialSeasonSchedule(season)
    }
    if external == nil { await schedule.value }
  }

  private func findCopy(on sourceID: String, identity: MediaIdentity) async {
    guard sourceID == "soap4me" else { return await resolver.findCopy(on: sourceID, identity: identity) }
    // A series is found by its id (`loadOfficialMetadata`), a film through the owner's
    // worker by the title's ids; the viewer's own account wants soap4.me's film id.
    guard !identity.isSeries, Soap4meAccount.shared.isSignedIn else { return }
    watchOffers = await offers(identity)
  }

  /// Russia's list, whatever country Settings name: soap4.me is only there.
  private func offers(_ identity: MediaIdentity) async -> [WatchOffer]? {
    await metadataService.whereToWatch?.offers(
      WatchQuery(item: mediaItem, kinopub: isExternal ? nil : mediaItem.id, identity: identity, metadata: externalMetadata,
                 country: "RU"))
  }

  private func loadOfficialMetadata(_ identity: MediaIdentity, sourceID: String) async {
    // soap4.me's id for the series comes with its scores.
    let sources: Set<MetadataSourceID> = sourceID == "soap4me" ? [.tmdb, .soap4me] : [.tmdb]
    var found = await metadataService.metadata(for: identity, only: sources, excluding: [], base: nil)
    // TMDB does not know this IMDb id; the worker may hold the TMDB id itself.
    if found.tmdbId == nil, identity.linkedTMDB == nil,
       let linked = await metadataService.linkedIdentity(for: identity), linked.linkedTMDB != nil {
      self.identity = linked
      found = await metadataService.metadata(for: linked, only: sources, excluding: [], base: nil)
    }
    externalMetadata = found
    metadataLoaded = true
  }

  // MARK: Official episodes

  private func ensureSeasonSchedule(_ kinoSeason: Int) async {
    let seasons = OfficialSeasons.wanted(forKinoSeason: kinoSeason, of: mediaItem, isExternal: isExternal,
                                         metadata: externalMetadata).subtracting(loadedSeasons)
    guard !seasons.isEmpty, let fresh = await schedule(of: seasons) else { return }
    loadedSeasons.formUnion(OfficialSeasons.settled(seasons, by: fresh, isExternal: isExternal, metadata: externalMetadata))
    add(fresh)
  }

  func ensureOfficialSeasonSchedule(_ seasonNumber: Int) async {
    guard !loadedSeasons.contains(seasonNumber), requestedSeasons.insert(seasonNumber).inserted else { return }
    defer { requestedSeasons.remove(seasonNumber) }
    guard let fresh = await schedule(of: [seasonNumber]), !fresh.isEmpty else { return }
    loadedSeasons.insert(seasonNumber)
    add(fresh)
  }

  /// Nil when the title can't be asked about yet.
  private func schedule(of seasons: Set<Int>) async -> [EpisodeSchedule]? {
    guard metadataLoaded, let identity, identity.imdb != nil || identity.linkedTMDB != nil else { return nil }
    if externalMetadata.usesEpisodeGroupSeasons, !externalMetadata.episodeGroupSchedule.isEmpty {
      return seasons.sorted().flatMap { externalMetadata.episodeGroupSchedule[$0] ?? [] }
    }
    return await metadataService.episodeGrid(for: identity, seasons: Array(seasons))
  }

  private func add(_ fresh: [EpisodeSchedule]) {
    officialEpisodes = OfficialSeasons.merging(officialEpisodes, fresh)
    let seasons = mediaItem.seasons ?? []
    KinoEpisodeGrid.rememberNames(seasons: seasons, official: officialEpisodes,
                                  alignment: KinoEpisodeGrid.alignment(seasons: seasons, official: officialEpisodes))
  }
}

/// Which official seasons stand behind a kino.pub season block, and how new episodes join the
/// known ones: one rule for the title page and for `RememberedTitle`.
enum OfficialSeasons {
  /// A mapped block loads one season. Unmapped / year-titled never loads every remaining
  /// summary — that was the 15-season hang on open (Sasha, 2026-11-14). Guess one season by
  /// episode count, or the same index when TMDB has it; otherwise wait for the next tab.
  static func wanted(forKinoSeason kinoNumber: Int?, of item: MediaItem, isExternal: Bool,
                     metadata: TitleMetadata) -> Set<Int> {
    guard let kinoNumber else { return [] }
    // TMDB's own seasons: the number is TMDB's.
    if isExternal { return [kinoNumber] }
    if let tmdb = tmdbNumber(forKinoSeason: kinoNumber, of: item, metadata: metadata) { return [tmdb] }
    let season = item.seasons?.first { $0.number == kinoNumber }
    let summaries = metadata.seasonSummaries.map { (number: $0.seasonNumber, episodeCount: $0.episodeCount) }
    let own = season.map { $0.titleSeasonNumber ?? $0.number } ?? kinoNumber
    if own > (summaries.map(\.number).max() ?? 0), SeriesFacts.isPastTMDB(item, metadata) {
      // A season TMDB has not heard of: asked by its own number, and whichever source has
      // it answers (`MetadataService.schedule`), never a TMDB season of the same length.
      return [own]
    }
    return Set(TMDBSeasonMatch.unmappedSeasonCandidates(kinoNumber: kinoNumber,
                                                        kinoEpisodeCount: season?.episodes.count,
                                                        summaries: summaries))
  }

  /// The rule itself is `TMDBSeasonMatch`, shared with the player.
  static func tmdbNumber(forKinoSeason kinoNumber: Int, of item: MediaItem, metadata: TitleMetadata) -> Int? {
    guard let season = item.seasons?.first(where: { $0.number == kinoNumber }) else { return nil }
    return TMDBSeasonMatch.tmdbSeason(kinoNumber: kinoNumber, titleNumber: season.titleSeasonNumber,
                                      tmdbSeasons: Set(metadata.seasonSummaries.map(\.seasonNumber)))
  }

  /// The identity the seasons are asked by: with the TMDB id the metadata was found under. Until
  /// the metadata pass ends, a reopened page has only kino.pub's ids, and TMDB often does not
  /// know a new series' IMDb id.
  static func asking(_ identity: MediaIdentity, metadata: TitleMetadata) -> MediaIdentity {
    guard identity.linkedTMDB == nil, identity.isSeries, let id = metadata.tmdbId,
          !metadata.seasonSummaries.isEmpty else { return identity }
    return identity.withLinked(imdb: nil, tmdb: "tv/\(id)")
  }

  /// Which of the `asked` seasons need no second ask. A failed fetch reads the same as an empty
  /// season, so an empty answer counts only where TMDB lists no episodes for that season:
  /// recorded as loaded, the rail stood on bare «3 серия» plates for the whole visit
  /// (Sasha, 2026-12-25).
  static func settled(_ asked: Set<Int>, by fresh: [EpisodeSchedule], isExternal: Bool,
                      metadata: TitleMetadata) -> Set<Int> {
    if !fresh.isEmpty { return asked }
    guard !isExternal, metadata.tmdbId != nil else { return [] }
    return asked.subtracting(metadata.seasonSummaries.filter { ($0.episodeCount ?? 0) > 0 }.map(\.seasonNumber))
  }

  /// Of the `asked` seasons that brought nothing, those TMDB counts episodes in: the fetch failed,
  /// so they are asked again.
  static func unanswered(_ asked: Set<Int>, by fresh: [EpisodeSchedule], metadata: TitleMetadata) -> Set<Int> {
    guard fresh.isEmpty else { return [] }
    return asked.intersection(metadata.seasonSummaries.filter { ($0.episodeCount ?? 0) > 0 }.map(\.seasonNumber))
  }

  /// The pauses before a season that brought nothing is asked again.
  static let retryPauses: [Swift.Duration] = [.seconds(4), .seconds(15), .seconds(60)]

  /// The day a season's first episode airs when the episode itself has none: the season's own
  /// day, and for the first season the series' premiere (Sasha, 2026-12-26: «не предположить
  /// что сериал 3 марта 2027 первая серия выйдет 3 марта??»).
  static func startDate(ofSeason number: Int, metadata: TitleMetadata) -> Date? {
    guard number > 0 else { return nil }
    return metadata.seasonSummaries.first { $0.seasonNumber == number }?.airDate
      ?? (number == 1 ? metadata.firstAirDate : nil)
  }

  /// The first episodes without a day of their own take ``startDate(ofSeason:metadata:)``. The
  /// others stay undated: only a source can name their day.
  static func dated(_ episodes: [EpisodeSchedule], metadata: TitleMetadata) -> [EpisodeSchedule] {
    episodes.map { episode in
      guard episode.episodeNumber == 1, episode.airDate == nil,
            let day = startDate(ofSeason: episode.seasonNumber, metadata: metadata) else { return episode }
      var dated = episode
      dated.airDate = day
      return dated
    }
  }

  /// `fresh` over `existing`: an episode asked again replaces its old copy.
  static func merging(_ existing: [EpisodeSchedule], _ fresh: [EpisodeSchedule]) -> [EpisodeSchedule] {
    func key(_ episode: EpisodeSchedule) -> String {
      "\(episode.seasonNumber):\(episode.episodeNumber):\(episode.name ?? "")"
    }
    let refreshed = Set(fresh.map(key))
    return existing.filter { !refreshed.contains(key($0)) } + fresh
  }
}

extension WatchQuery {
  /// «Где смотреть» for a title by every id known of it. `kinopub`: nil when Кинопаб lacks it.
  init(item: MediaItem, kinopub: Int?, identity: MediaIdentity, metadata: TitleMetadata, country: String) {
    let tmdb = metadata.tmdbId.map { "\(identity.isSeries ? "tv" : "movie")/\($0)" } ?? identity.linkedTMDB
    self.init(tmdb: tmdb,
              imdb: identity.imdb ?? metadata.linkedIMDb,
              kinopoisk: identity.kinopoisk,
              kinopub: kinopub,
              title: identity.originalTitle.isEmpty ? identity.title : identity.originalTitle,
              ru: item.localizedTitle.isEmpty ? nil : item.localizedTitle,
              year: identity.year,
              country: country,
              near: WhereToWatchPreferences.near(for: country))
  }
}
