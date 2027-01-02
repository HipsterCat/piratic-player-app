//
//  SeasonsRailView.swift
//  Piratic
//

import SwiftUI
import Synchronization
import PiraticUI
import KinoPubBackend
import KinoPubCards
import PiraticMetadata
import PiraticMedia
import OSLog
import PiraticLogging
#if canImport(UIKit)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

/// Season tabs over one continuous horizontal rail of every episode in the series —
/// S1E1 through the finale — the way the Apple TV app presents a show. Tabs scroll the
/// rail to that season's first episode rather than swapping the content out. Opens
/// scrolled to the first unfinished episode.
///
/// The tabs are «Сезон» and a stop per season, numbers only. Past kino.pub's last season
/// the strip shows a calendar for the announced season and a lock for missing seasons.
///
/// tvOS: tabs and rail are one TVUIKit controller, `TVSeasonRail` — the tabs are system
/// list cells, and where the remote lands between hero, tabs and episodes is decided
/// there (see its header). It opens on the episode the hero's main button plays.
/// iOS / macOS: `SeasonTabStrip` over a SwiftUI rail.
///
/// DESIGN: season-level "clear progress" → `UserActionsService.clearHistoryForSeason`
/// (`POST /v1/history/clear-for-season`). Episode hide/toggle-watched stay as they are.
/// The rail's selection, held by the page's model so a page rebuilt on coming back
/// stands on the same season (`MediaItemModelCache`).
@Observable
final class SeasonsRailMemory {
  var selectedTabID: Int?
  var seasonEntryEpisodeID: Int?
  var didScrollToUnseen = false
  /// The entry the opening position was last put on (iOS / macOS). A page kept on the
  /// stack whose rail nobody moved opens on where Play is now, set before its first frame.
  /// A rail on screen is never moved by code: no jump (Sasha, 2026-12-20).
  var openingPlacedID: Int?
  /// The rail was moved by hand: a swipe, the paging arrows, a pill, a season folded.
  /// From then on the rail stays where it was put (iOS / macOS).
  var railMovedByUser = false
  /// The first episode showing at the rail's leading edge.
  var leadingEntryID: Int?
  /// The first card showing at the leading edge, season cards included (iOS / macOS):
  /// a page rebuilt on coming back stands on the same card, not on the episode after it.
  var leadingAnchor: String?
  /// Seasons folded down to their card: a click on it, or «Свернуть серии».
  var collapsedSeasonIDs: Set<Int> = []
  /// Seasons whose episode cards are fully built. Everything else keeps placeholder
  /// cells sized from kino.pub's episode counts so L/R scroll stays continuous without
  /// materialising every season on appear (KP-70).
  var hydratedSeasonIDs: Set<Int> = []
  /// The hero's synopsis asks for this kino.pub episode's Info: the rail owns the popup
  /// with its «Сериал | Сезон | Серия» tabs (Sasha, 2026-11-29).
  var episodeInfoRequest: Int?
  /// «Лучшие» is picked: the rail holds the best episodes instead of the seasons.
  var showsBest = false
  /// Those episodes' `RailEntry.id`s, best first. Empty for a short show: no such pill.
  var bestEntryIDs: [Int] = []
  /// What was known of those episodes when they were picked, by `RailEntry.id`: their scores,
  /// for a card whose season's schedule is not in.
  var bestSchedules: [Int: EpisodeSchedule] = [:]
  /// How «Лучшие» stand, and the order they were last shuffled into.
  var bestOrder: BestEpisodesOrder = .episodes
  var shuffledBestIDs: [Int] = []
  /// Whether the series has a best is known: until then a long show keeps the star's place.
  var bestIsSettled = false
}

/// What the episode rail has on screen, kept out of SwiftUI's dependency tracking.
final class RailVisibility {
  var anchors: Set<String> = []
  /// How the rail is scrolled, from its own scroll geometry.
  var scroll: RailScrollReading?
  /// The card a jump (the opening episode, a pill, a rebuilt page) put at the leading
  /// edge, until the rail is scrolled by hand. While it is set the rail stands where the
  /// code put it, so no card the visibility reports may pick the season instead.
  var landing: String?
  /// The card at the margin while the rail stands at its end with `landing` in view further
  /// along (S1E5 of ten, S1E7 the one to watch, on a wide iPad): cards that come later leave
  /// the rail standing on it.
  var standing: String?
  /// The rail grew while a pill's jump was still in flight; its correction runs when the
  /// jump ends.
  var grewDuringJump = false
  /// The scroll view has its real content insets (the page margin, the sidebar under it).
  var hasFinalInsets = false
  /// How many times the rail got longer while it stood at its end, and the card that was at
  /// the margin before the last of them.
  var growths = 0
  var standingBeforeGrowth: String?

  /// Files a new reading. `standing` answers for it what card the rail stands on.
  func note(_ reading: RailScrollReading, hasFinalInsets ready: Bool,
            standing card: (RailScrollReading) -> String?) {
    let hadFinalInsets = hasFinalInsets
    hasFinalInsets = ready
    guard reading != scroll else { return }
    let old = scroll
    let held = standing
    scroll = reading
    standing = card(reading)
    guard hadFinalInsets, landing != nil, let old, old.isPinnedAtEnd,
          reading.contentWidth > old.contentWidth + 0.5 else { return }
    growths += 1
    standingBeforeGrowth = held
  }
}

/// What the episode rail has to act on in its scroll geometry. The readings themselves go to
/// `RailVisibility`: the lazy row's first layout changes its width and offset several times in
/// one frame, and an observer of those is what SwiftUI warns about («OnScrollGeometryChange
/// tried to update multiple times per frame»).
struct RailScrollEvent: Equatable {
  var hasFinalInsets: Bool
  var growths: Int
  /// The first card on the page once someone scrolls the rail; nil while it stands where a
  /// jump put it.
  var leading: String?
}

/// The episode rail's scroll geometry, in the terms the rail asks about.
struct RailScrollReading: Equatable {
  /// Where the rail's own strip begins, in content coordinates: past the leading content
  /// margin, which on the Mac runs under the glass sidebar.
  var visibleLeadingX: CGFloat
  var contentWidth: CGFloat
  /// The rail cannot scroll further toward its end. A jump to a card near the end of what
  /// is built stops here, short of putting that card on the page margin.
  var isPinnedAtEnd: Bool
  /// What the rail shows of its content, the parts under the content margins included.
  var visibleX: ClosedRange<CGFloat> = 0...0

  init(visibleLeadingX: CGFloat, contentWidth: CGFloat, isPinnedAtEnd: Bool) {
    self.visibleLeadingX = visibleLeadingX
    self.contentWidth = contentWidth
    self.isPinnedAtEnd = isPinnedAtEnd
  }

  init(_ geometry: ScrollGeometry) {
    visibleLeadingX = geometry.contentOffset.x + geometry.contentInsets.leading
    contentWidth = geometry.contentSize.width
    // `containerSize` is the frame less both content insets, and the offset starts at
    // -insets.leading (measured on the Mac 2026-12-02: frame 1472, insets 260 / 40,
    // container 1172, the rail stopped at 3122 - 1172 - 260 = 1690).
    let maxOffset = geometry.contentSize.width - geometry.containerSize.width
      - geometry.contentInsets.leading
    isPinnedAtEnd = geometry.contentOffset.x >= maxOffset - 1
    let visible = geometry.visibleRect
    visibleX = visible.minX...max(visible.minX, visible.maxX)
  }

  /// The cells at least half in view. Worked out from the cells' known places instead of
  /// `onScrollTargetVisibilityChange`, whose list changes with every pass of the lazy row's
  /// first layout («ScrollTargetVisibilityChange tried to update multiple times per frame»).
  func visibleCells(_ cells: [ClosedRange<CGFloat>]) -> [Int] {
    cells.indices.filter { index in
      let cell = cells[index]
      let shown = min(cell.upperBound, visibleX.upperBound) - max(cell.lowerBound, visibleX.lowerBound)
      return shown > 0 && shown >= (cell.upperBound - cell.lowerBound) / 2
    }
  }

  /// The first of them on the page. The leading content margin runs under the glass sidebar
  /// on the Mac: a card there is in view, but it is not the first card on the page. S1's last
  /// episode under the sidebar flipped the strip to «1 сезон» (Sasha, 2026-12-02).
  func leadingCell(_ cells: [ClosedRange<CGFloat>]) -> Int? {
    let visible = visibleCells(cells)
    return visible.first { pastLeadingMargin((cells[$0].lowerBound + cells[$0].upperBound) / 2) } ?? visible.first
  }

  /// Of the cards SwiftUI reports visible, those that show at least half of themselves
  /// past the leading content margin. `midX` is a card's middle in content coordinates.
  func pastLeadingMargin(_ midX: CGFloat) -> Bool {
    midX >= visibleLeadingX - 1
  }
}

/// kino.pub episodes and an official grid, in the shape `EpisodeGridMatch` scores.
enum KinoEpisodeGrid {

  /// The rail's getters (tabs, entries, selected tab) and the page model all ask for
  /// this on every render; a long show is ~800 × ~900 pairs. The last few answers are
  /// kept and reused while the inputs are equal.
  static func alignment(seasons: [Season], official: [EpisodeSchedule]) -> EpisodeGridMatch.Result {
    // Key without building kino/official arrays — those used to run titleSeasonNumber
    // regex for every episode on every paint before the memo could hit.
    let key = AlignmentKey(seasons: seasons, official: official)
    return memo.result(key: key) {
      let kino = kinoEpisodes(seasons)
      let grid = official.map(self.official)
      return EpisodeGridMatch.align(kino: kino, official: grid)
    }
  }

  private static let memo = AlignmentMemo()

  private struct AlignmentKey: Hashable {
    let seasonIDs: [Int]
    let episodeCounts: [Int]
    let titled: [Int]
    // The same slots can be refreshed with new names and other metadata.
    let official: [EpisodeSchedule]

    init(seasons: [Season], official: [EpisodeSchedule]) {
      seasonIDs = seasons.map(\.id)
      episodeCounts = seasons.map(\.episodes.count)
      titled = seasons.map { $0.titleSeasonNumber ?? -1 }
      self.official = official
    }
  }

  private final class AlignmentMemo: Sendable {
    private struct Entry {
      let key: AlignmentKey
      let result: EpisodeGridMatch.Result
    }
    private let entries = Mutex<[Entry]>([])

    func result(key: AlignmentKey, compute: () -> EpisodeGridMatch.Result) -> EpisodeGridMatch.Result {
      if let hit = entries.withLock({ $0.first { $0.key == key } }) { return hit.result }
      let result = compute()
      entries.withLock { entries in
        entries.insert(Entry(key: key, result: result), at: 0)
        if entries.count > 4 { entries.removeLast() }
      }
      return result
    }
  }

  static func kinoEpisodes(_ seasons: [Season]) -> [EpisodeGridMatch.KinoEpisode] {
    seasons.flatMap { season in
      season.episodes.map { episode in
        EpisodeGridMatch.KinoEpisode(
          blockID: season.id,
          blockNumber: season.number,
          titledNumber: season.titleSeasonNumber,
          number: episode.number,
          title: episode.title,
          runtimeMinutes: episode.duration >= 60 ? episode.duration / 60 : nil)
      }
    }
  }

  static func official(_ schedule: EpisodeSchedule) -> EpisodeGridMatch.OfficialEpisode {
    var official = EpisodeGridMatch.OfficialEpisode(
      source: .tmdb,
      season: schedule.seasonNumber,
      number: schedule.episodeNumber,
      title: schedule.name ?? "",
      runtimeMinutes: schedule.runtime,
      airDate: schedule.airDate,
      still: schedule.still,
      overview: schedule.overview,
      voteAverage: schedule.voteAverage,
      voteCount: schedule.voteCount,
      isSeasonFinale: schedule.isSeasonFinale)
    official.hasAirTime = schedule.hasAirTime
    official.airDates = schedule.airDates
    return official
  }

  /// `number` is the episode's in the list the titles came from.
  static func preferredName(_ titles: some Sequence<String>, number: Int?) -> String? {
    let names = titles.compactMap { EpisodeTitle.meaningful($0, number: number) }
    return MediaLanguage.current == .en ? names.last : names.first
  }

  /// Leaves every episode's shown name where the player finds it (`EpisodeNames`).
  /// Matched as the rail matches: by the grid, else by the season's number and the episode's.
  static func rememberNames(seasons: [Season], official: [EpisodeSchedule],
                            alignment: EpisodeGridMatch.Result) {
    struct Slot: Hashable { let season: Int, number: Int }
    var matched: [Slot: String] = [:]
    for hit in alignment.hits {
      matched[Slot(season: hit.kino.blockID, number: hit.kino.number)] = preferredName(hit.official.titles,
                                                                                          number: hit.official.number)
    }
    let numbered = Dictionary(grouping: official) { Slot(season: $0.seasonNumber, number: $0.episodeNumber) }
    var answers: [EpisodeNames.Answer] = []
    for season in seasons {
      let shownSeason = alignment.displaySeason(blockID: season.id, titledNumber: season.titleSeasonNumber)
        ?? KinoPubMediaMapping.seasonNumber(season)
      for episode in season.episodes {
        let metadata = matched[Slot(season: season.id, number: episode.number)]
          ?? numbered[Slot(season: shownSeason, number: episode.number)]
            .flatMap { preferredName($0.compactMap(\.name), number: episode.number) }
        guard let metadata else { continue }
        answers.append(.init(id: episode.id, supplied: episode.title,
                             shown: EpisodeTitle.preferred(kinopub: episode.title, metadata: metadata,
                                                           number: episode.number)))
      }
    }
    EpisodeNames.shared.remember(answers)
  }

  /// A season's names from TMDB's Russian and English lists alone, without the title page's
  /// full grid: only where kino.pub's name reads as one of TMDB's for that episode («You've Gotta…» is
  /// «You Gotta…»), so a season
  /// numbered differently there never lends a wrong name.
  static func translatedNames(season: Season, rows: [EpisodeSchedule],
                              language: MediaLanguage = .current) -> [EpisodeNames.Answer] {
    let byNumber = Dictionary(grouping: rows, by: \.episodeNumber)
    return season.episodes.compactMap { episode in
      guard let supplied = EpisodeTitle.localized(episode.title, number: episode.number, language: language),
            !EpisodeTitle.isWritten(supplied, in: language),
            let names = byNumber[episode.number]?.compactMap({ EpisodeTitle.meaningful($0.name, number: $0.episodeNumber) }),
            EpisodeGridMatch.titleScore(supplied, names) >= 60,
            let shown = names.first(where: { EpisodeTitle.isWritten($0, in: language) }) else { return nil }
      return EpisodeNames.Answer(id: episode.id, supplied: episode.title, shown: shown)
    }
  }

  static func schedule(_ episode: EpisodeGridMatch.OfficialEpisode) -> EpisodeSchedule {
    var schedule = EpisodeSchedule(episodeNumber: episode.number,
                    seasonNumber: episode.season,
                    name: preferredName(episode.titles, number: episode.number),
                    overview: episode.overview,
                    airDate: episode.airDate,
                    runtime: episode.runtimeMinutes,
                    still: episode.still,
                    voteAverage: episode.voteAverage,
                    voteCount: episode.voteCount,
                    isSeasonFinale: episode.isSeasonFinale)
    schedule.hasAirTime = episode.hasAirTime
    schedule.airDates = episode.airDates
    return schedule
  }
}

struct SeasonsRailView: View {

  let seasons: [Season]
  /// The page's `SeasonsRailMemory`; nil (previews) keeps the rail's own.
  var memory: SeasonsRailMemory? = nil
  let linkProvider: NavigationLinkProvider
  /// Filled into every episode handed to the player, so its transport bar can show the
  /// series name rather than just the episode's own title.
  let seriesTitle: String
  /// False while the hero/trailer is up — season tabs stay out of the way.
  var showsChrome: Bool = true
  /// The episode the hero's main button plays (`MediaItem.primaryEpisode`): where the rail
  /// opens and where Down from the hero lands. Read on tvOS.
  var openingEpisodeID: Int? = nil
  /// The next episode has a date. With everything watched the rail then stands on the
  /// last episode watched, not on the first one Replay would play (Sasha, 2026-10-11).
  /// Read on tvOS.
  var awaitsNextEpisode: Bool = false
  /// The official episode grid has not answered yet: episodes after the last one kino.pub
  /// has (S2E6–E10 of a show on S2E5) are still to come. The rail keeps a viewport of room
  /// after its last card meanwhile, so the opening episode can stand on the page margin
  /// from the first frame instead of the rail stopping short and moving once they land
  /// (Sasha, 2026-12-02).
  var awaitsEpisodeGrid: Bool = false
  /// Pressing an episode there is nothing to play for — the page turns the message and
  /// its glyph (a clock: "not out yet") into a toast.
  var onUnavailableSelected: ((_ message: String, _ systemImage: String) -> Void)? = nil
  /// The series is followed (kino.pub's «Подписки»): an episode not out yet wears the
  /// filled bell, and pressing it says when it airs.
  var isFollowing: Bool = false
  /// Follow or stop following the series. The bell on an episode not out yet offers it
  /// on hover / focus, and its menu toggles it (Sasha, 2026-11-29). Nil: no bell.
  var onToggleFollow: (() -> Void)? = nil
  /// Lead to «Где смотреть» for that episode (TMDB / TVmaze numbering): the magnifying glass
  /// on an aired episode kino.pub does not have. Nil: that press does nothing.
  var onFindElsewhere: ((_ season: Int, _ episode: Int) -> Void)? = nil
  /// That press is waiting for the IP address's country before «Где смотреть» opens: the
  /// glyph is a spinner meanwhile (Sasha, 2026-12-07).
  var findElsewhereWaits = false
  /// The whole title is not on kino.pub (a page built from TMDB): its episodes do not each
  /// say «Нет на Кинопабе».
  var isCatalogOnly: Bool = false
  var onHide: ((Episode, Season) -> Void)?
  var onToggleWatched: ((Episode, Season) -> Void)?
  /// Watched, this episode and every one before it.
  var onMarkWatchedUpTo: ((Episode, Season) -> Void)? = nil
  /// Watched or not, of episodes kino.pub does not have, by TMDB's numbers.
  var onMarkMissing: ((_ episodes: [EpisodeNumber], _ watched: Bool) -> Void)? = nil
  /// Full TMDB season schedules keyed by kino.pub season number. Previews still pass
  /// these. A loaded title passes `officialEpisodes` instead — every official season,
  /// aligned by title and runtime rather than by the block index.
  var seasonSchedules: [Int: [EpisodeSchedule]] = [:]
  /// Official episodes for the whole show (configured language and English).
  var officialEpisodes: [EpisodeSchedule] = []
  /// Title metadata for missing seasons and premiere dates.
  var externalMetadata: TitleMetadata = TitleMetadata()
  /// The series' own backdrop: the picture of an episode that has no still of its own
  /// yet (announced, or not on kino.pub) instead of an empty plate (Sasha, 2026-10-30).
  /// Best first: a new series often has no backdrop at all, only kino.pub's wide cover, the
  /// one its trailer wears (Sasha, 2026-12-25).
  var seriesBackdropURLs: [URL] = []
  /// A season's poster at a pixel width: the worker's `/img/poster/by/kinopub/{id}?s=`.
  /// Nil (no worker) falls back to TMDB's season poster. iOS / macOS season cards.
  var seasonPosterURL: ((_ seasonNumber: Int, _ pixelWidth: Int) -> URL?)? = nil
  /// An episode still at a pixel width: `/img/thumbnail/by/kinopub/{id}?w=&s=&e=`.
  /// Same logo-parity pattern as the banner logo — always a URL so Artwork kicks the
  /// worker fetch; a 404 is the confirmed miss, not a blank while metadata is cold.
  /// `kinopubThumb` is the episode's staticpop URL when the payload has one — the worker
  /// seeds and resizes it when TMDB has no still yet (`?src=`).
  /// `tmdbStill` is the still TMDB's episode list shows for it (see
  /// `TitleImageRoute.episodeStill`).
  var episodeStillURL: ((_ seasonNumber: Int, _ episodeNumber: Int, _ pixelWidth: Int,
                         _ kinopubThumb: String?, _ tmdbStill: URL?) -> URL?)? = nil
  /// The season menu (a season card, a season tab), iOS / macOS: watched for all of it, or
  /// none of it when it is all watched already.
  var onToggleSeasonWatched: ((Season) -> Void)? = nil
  /// Download the season; offered only with `FeatureFlags.downloadsEnabled`.
  var onDownloadSeason: ((Season) -> Void)? = nil
  /// The title the rail belongs to, for the viewer's ratings (`UserRatingStore`).
  var itemID: Int = 0
  /// «серия», or a TV show's «выпуск».
  var noun: EpisodeNoun { .of(itemID) }
  /// «Оценить» of an episode or a season. Nil: no such row.
  var onRate: ((RatingTarget) -> Void)? = nil
  /// Downloads one episode (its best file), from the episode's menu, right under Play.
  var onDownloadEpisode: ((Episode, Season) -> Void)? = nil
  /// Every TMDB poster of a season (its number on TMDB), for «Изменить изображение».
  var seasonPosters: ((_ seasonNumber: Int) async -> [URL])? = nil
  /// MyShows' score and comments for an episode (TMDB / TVmaze numbering), for its Info.
  var myShowsEpisode: ((_ season: Int, _ episode: Int) async -> MyShowsEpisodeInfo?)? = nil
  /// soap4.me's score for an episode (TMDB / TVmaze numbering), for its Info.
  var soap4meEpisode: ((_ season: Int, _ episode: Int) async -> Soap4meEpisodeInfo?)? = nil
  /// The connected sources that have each episode: soap4.me, the viewer's Plex, Jellyfin and
  /// Emby. An episode kino.pub lacks plays from there.
  var connectedEpisodes = ConnectedEpisodes()
  /// An episode (TMDB / TVmaze numbering) from one of them, for our player.
  var playFromSource: ((_ sourceID: String, _ season: Int, _ episode: Int) async -> PlaybackAlternatives.Outcome)? = nil
  /// The viewer's server gave no stream of the episode: the page says why.
  var onServerFailure: ((ServerPlayFailure) -> Void)? = nil
  /// TMDB's frames of an episode (TMDB / TVmaze numbering), for its Info.
  var episodeStills: ((_ season: Int, _ episode: Int) async -> [URL])? = nil
  /// Rotten Tomatoes' and Metacritic's scores of one episode (worker), for its Info sheet.
  var episodeSiteRatings: ((_ season: Int, _ episode: Int) async -> EpisodeSiteRatings?)? = nil
  /// TMDB's page of a season (its number on TMDB): description, date, networks and people,
  /// for the «Сезон» tab.
  var seasonDetails: ((_ seasonNumber: Int) async -> SeasonDetails?)? = nil
  /// The series' own Info: the «Сериал» tab of the episode and season popups.
  var seriesInfo: SeriesInfoPopupContent.Model? = nil
  /// The series' IMDb number, for the season's page there in «Открыть в».
  var imdbID: Int? = nil
  /// IMDb's scores of every episode of the series at once, for the episode list.
  var seriesEpisodeScores: (() async -> [IMDbEpisodeScores.Key: IMDbEpisodeScores.Score])? = nil
  /// The other services' scores of the whole series, so an episode's one score is the same
  /// before its season's schedule is in, and on «Оценки серий».
  var seriesServiceScores: (@MainActor @Sendable () async -> [EpisodeServiceScores.Key: [EpisodeServiceScore]])? = nil
  /// TMDB's specials (its season 0), for the episode list alone.
  var loadSpecials: (() async -> [EpisodeSchedule])? = nil
  /// What the page's sheets wear around the episode list: the questions a download asks.
  var episodeListChrome: ((AnyView) -> AnyView)? = nil
#if os(tvOS)
  /// «Все серии» was pressed: every episode on a page of its own.
  var onOpenAll: (() -> Void)? = nil
  /// That page: the same episodes in a grid.
  var isWholePage = false
#endif
  /// Ask the model to fetch schedule for a season number (kino.pub season.number).
  var onSeasonVisible: ((Int) -> Void)? = nil
  /// A season kino.pub lacks came into view: TMDB's episodes of that TMDB season number.
  var onOfficialSeasonVisible: ((Int) -> Void)? = nil
#if !os(tvOS)
  /// A season's cast and videos for the «Сезон» tab. The second argument opens a page from
  /// there: the popup closes first. Nil: the people are named in the tab's text.
  var seasonCompany: ((SeasonCardInfo, @escaping (any Hashable) -> Void) -> AnyView?)? = nil
#endif

  @Environment(ErrorHandler.self) private var errorHandler
  @Environment(NavigationState.self) private var navigationState
  @Environment(\.openURL) private var openURL
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.displayScale) private var displayScale
  /// Playback push for TVUIKit rails and context-menu Play on every platform.
  @Environment(\.mediaNavigation) private var mediaNavigation
#if os(macOS)
  @Environment(\.openWindow) private var openWindow
#endif
  /// Settings › Ratings, observed: a service switched off leaves the large cards at once.
  @AppStorage(TitleScoresPreference.showsAllKey) private var scoresShowAll = true
  @AppStorage(TitleScoresPreference.hiddenKey) private var scoresHidden = ""
  var scoresPreference: TitleScoresPreference {
    TitleScoresPreference(showsAll: scoresShowAll, hidden: scoresHidden, ordersManually: false, order: "")
  }
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  /// Measured rail width, so cards land on the same `ShelfMetrics` grid as every
  /// other landscape shelf (Continue Watching, History) rather than a fixed size.
  @State private var railWidth: CGFloat = SeasonsRailView.referenceWidth
  /// The block under the pointer / holding the keyboard: lights the season line.
  @State private var blockEngagement = SeasonBlockEngagement()
  @State private var ownMemory = SeasonsRailMemory()
  var rail: SeasonsRailMemory { memory ?? ownMemory }
  /// The selected `SeasonTab.id`: a `Season.id`, or the id of a trailing card.
  private var selectedTabID: Int? {
    get { rail.selectedTabID }
    nonmutating set { rail.selectedTabID = newValue }
  }
  /// The episode `defaultFocus`/scroll should land on for the *currently selected*
  /// tab. Regressed in `38c6d07` ("Episodes and seasons rail"): the original
  /// `c1bd46f` scrolled straight to the first-unseen episode's own anchor; that commit
  /// routed the initial jump through the tab picker, which only ever knew "that
  /// season's first episode" — so resuming a show mid-season correctly picked the right
  /// *season* tab but always landed on its episode 1. Tracked separately from
  /// `selectedTabID` because manual tab clicks/switches still want "season's first
  /// episode" (unchanged), only the initial resume jump wants the specific episode.
  private var seasonEntryEpisodeID: Int? {
    get { rail.seasonEntryEpisodeID }
    nonmutating set { rail.seasonEntryEpisodeID = newValue }
  }
  private var didScrollToUnseen: Bool {
    get { rail.didScrollToUnseen }
    nonmutating set { rail.didScrollToUnseen = newValue }
  }
  /// True while a tab-driven scroll is in flight, so a stray episode focus update
  /// doesn't yank the selected tab back mid-jump.
  @State private var isScrollingFromTab = false
  @State private var showsEpisodeInfo = false
#if !os(tvOS)
  /// «Где смотреть» pressed in an episode's Info: opened once the Info popup is gone (on
  /// iPhone and iPad both are sheets, and the second one asked for meanwhile never comes).
  @State private var findsElsewhereAfterInfo: EpisodeInfoContent?
  /// «Оценить» pressed in an Info: its sheet too waits until the popup is gone.
  @State private var ratesAfterInfo: RatingTarget?
  /// A page opened from an Info (a person, all the videos): pushed once the popup is gone.
  @State private var pageAfterInfo: (any Hashable)?
#endif
  /// The popup's name for VoiceOver; the bar shows the tabs.
  @State private var episodeInfoTitle = ""
  /// The episode's Info. Nil for a season's: that popup has no «Серия» tab.
  @State private var episodeInfoContent: EpisodeInfoContent? = nil
  /// The season the «Сезон» tab shows.
  @State private var infoSeason: SeasonCardInfo? = nil
  @State private var infoTab: InfoTab = .episode
  /// What the «Сезон» tab fetched for each season (TMDB number): its page and posters,
  /// loaded when the tab is first shown.
  @State private var seasonExtras: [Int: SeasonInfoExtras] = [:]
#if DEBUG
  @State private var debugOpenedEpisodeInfo = false
#endif
#if !os(tvOS)
  /// The episode rail's own position — unlike the reader's proxy, moving it does not
  /// drag the page along. Used to put a rebuilt rail back where it stood.
  @State private var railPosition = ScrollPosition(idType: String.self)
  /// This view's own copy of the rail has already been put back where the page's memory
  /// says it stood. Once per appearance: `entries` changes many times after that (a season
  /// window hydrates, TMDB schedules add the episodes kino.pub lacks), and putting the rail
  /// back on each change dragged a season pill's scroll back to wherever the rail stood
  /// mid-flight — S1 pressed, the rail jerked and stopped on S1E7 (Sasha, 2026-11-26).
  @State private var didRestorePosition = false
  /// Season plates and episode cards at least half on screen. A pill animates the
  /// rail only when the season it is moving to is already in this set. Read only by
  /// `selectTab`, so it lives in a reference the body does not depend on: as `@State`,
  /// every visibility change (the rail scrolling, or the page scrolling it into and out
  /// of view) re-ran this body and rebuilt every episode card (Sasha's trace, 2026-11-28).
  @State private var railVisibility = RailVisibility()
  /// The opening card, waiting for the rail's real insets before the rail is scrolled to it
  /// (see `placeOpeningPosition`). The cards stay transparent meanwhile.
  @State private var pendingLanding: String?
  /// The «Лучшие» row's own position.
  @State private var bestPosition = ScrollPosition(idType: String.self)
  /// The identity of the episode row, stepped when it has to be laid out anew (see
  /// `rebuildRowIfSeasonCardsCameFirst`).
  @State private var rowGeneration = 0
  /// Bumps on every pill scroll so an older jump cannot scroll back over a newer one.
  @State private var tabScrollGeneration = 0
  /// The season whose TMDB posters are being looked through.
  @State private var browsingSeason: SeasonCardInfo?
  /// The list of all episodes (`SeasonsRailView+EpisodeList`), and where it opens.
  @State var episodeListStart: EpisodeListStart?
  /// What was pressed in the list and belongs to the page: done once the list is gone.
  @State var afterEpisodeList: (() -> Void)?
  @State var episodeScores: [IMDbEpisodeScores.Key: IMDbEpisodeScores.Score] = [:]
  /// The whole series' scores were asked for and answered, or never will be.
  @State var episodeScoresAnswered = false
  @State var episodeServiceScores: [EpisodeServiceScores.Key: [EpisodeServiceScore]] = [:]
  /// TMDB's specials, a row per language, asked for with the episode list.
  @State var specials: [EpisodeSchedule] = []
#if DEBUG
  @State var debugOpenedEpisodeList = false
#endif
#endif

  enum RailEntry: Identifiable {
    case playable(season: Season, episode: Episode, schedule: EpisodeSchedule?)
    /// On TMDB but not on kino.pub: announced, or aired and not uploaded — sometimes
    /// years ago. `MissingEpisodeAirState` says which.
    case unavailable(season: Season, schedule: EpisodeSchedule)
    /// A known kino.pub episode whose season is not hydrated yet — same id as the
    /// eventual `.playable`, so the collection can fill the cell in place.
    case placeholder(season: Season, episode: Episode)
    /// Whole seasons between kino.pub's last and the next announced one — one dark
    /// info card instead of a row of untappable tabs.
    case missingSeasons(from: Int, to: Int, episodes: Int?, firstAir: Date?, lastAir: Date?)

    var id: Int {
      switch self {
      case .playable(_, let episode, _), .placeholder(_, let episode):
        return episode.id
      case .unavailable(let season, let schedule):
        // Negative synthetic id — outside kino.pub's positive media ids. The official
        // season is in there too: a year block can hold holes from two seasons that
        // share an episode number.
        return -(schedule.seasonNumber * 1_000_000 + season.number * 1_000 + schedule.episodeNumber)
      case .missingSeasons(let from, let to, _, _, _):
        return -(2_000_000_000 + from * 1_000 + to)
      }
    }

    var season: Season? {
      switch self {
      case .playable(let season, _, _), .unavailable(let season, _), .placeholder(let season, _):
        return season
      case .missingSeasons:
        return nil
      }
    }

    /// The `SeasonTab` the entry sits under: its season's. The trailing cards are seasons
    /// of their own, and stand for themselves.
    var tabID: Int { season.map { SeasonsRailView.stripTabID($0.id) } ?? id }

    var episodeNumber: Int {
      switch self {
      case .playable(_, let episode, _), .placeholder(_, let episode): return episode.number
      case .unavailable(_, let schedule): return schedule.episodeNumber
      case .missingSeasons: return .max
      }
    }

    var schedule: EpisodeSchedule? {
      switch self {
      case .playable(_, _, let schedule): return schedule
      case .unavailable(_, let schedule): return schedule
      case .placeholder, .missingSeasons: return nil
      }
    }

    var isPlayable: Bool {
      if case .playable = self { return true }
      return false
    }

    var isPlaceholder: Bool {
      if case .placeholder = self { return true }
      return false
    }
  }

  private var gridAlignment: EpisodeGridMatch.Result {
    let kino = kinoSeasons
    let schedules = officialEpisodes.isEmpty
      ? kino.flatMap { seasonSchedules[$0.number] ?? [] }
      : officialEpisodes
    return KinoEpisodeGrid.alignment(seasons: kino, official: schedules)
  }

  // MARK: - Seasons kino.pub lacks

  /// The seasons kino.pub has (or TMDB's, on a page built from TMDB): `seasons` without the
  /// stand-ins for the run it lacks.
  var kinoSeasons: [Season] {
    seasons.contains { Self.isGapSeason($0.id) } ? seasons.filter { !Self.isGapSeason($0.id) } : seasons
  }

  /// Whether each season's run has its own card in front: from two seasons that have come
  /// out. An announced second season stands in the rail of a page built from TMDB, and the
  /// first one's poster in front of it said nothing (Sasha, 2026-12-26, «Задача трёх тел»).
  private var showsSeasonCards: Bool { Self.showsSeasonCards(seasons: seasons, metadata: externalMetadata) }

  /// A season with Кинопаб's episodes is out; any other only when TMDB dates it in the
  /// past, or has no date for it on a show that has ended. Specials are not a season.
  static func showsSeasonCards(seasons: [Season], metadata: TitleMetadata, now: Date = Date()) -> Bool {
    guard seasons.count > 1 else { return false }
    let hasEnded = metadata.status.map { ["ended", "canceled", "cancelled"].contains($0.lowercased()) } ?? false
    let out = seasons.filter { season in
      guard season.number > 0 else { return false }
      guard season.episodes.isEmpty else { return true }
      let date = metadata.seasonSummaries.first { $0.seasonNumber == season.number }?.airDate
      return date.map { $0 <= now } ?? hasEnded
    }
    return out.count > 1
  }

  /// Stand-in ids for the seasons between kino.pub's last and the announced one: below
  /// every other id the rail makes up (`RailEntry.id` uses −2 000 000 000 and down), and
  /// carrying the run's first number so all of them answer to the one «4–7» pill.
  private nonisolated static let gapSeasonIDBase = 1_950_000_000

  private nonisolated static func gapSeasonID(first: Int, number: Int) -> Int {
    -(gapSeasonIDBase + first * 1_000 + number)
  }

  nonisolated static func isGapSeason(_ id: Int) -> Bool {
    -id >= gapSeasonIDBase && -id < 2_000_000_000
  }

  /// The strip's pill for a season: its own, or the run's for a season kino.pub lacks.
  nonisolated static func stripTabID(_ seasonID: Int) -> Int {
    guard isGapSeason(seasonID) else { return seasonID }
    let first = (-seasonID - gapSeasonIDBase) / 1_000
    return gapSeasonID(first: first, number: first)
  }

  /// The seasons TMDB has between kino.pub's last and the announced one, as empty seasons
  /// whose episodes come from TMDB like a hole's: each with its own card and its episodes,
  /// as 1–3 have, where the rail used to have one dark «4–7» card (Sasha, 2026-12-08). Same
  /// run as that card: only when a next season is announced. Not on tvOS (its rail draws
  /// its own trailing cards).
  static func gapSeasons(after kino: [Season], metadata: TitleMetadata) -> [Season] {
#if os(tvOS)
    return []
#else
    guard let last = kino.last, !kino.allSatisfy({ $0.episodes.isEmpty }) else { return [] }
    let lastNumber = last.titleSeasonNumber ?? last.number
    guard let next = announcedSeason(after: lastNumber, metadata: metadata) else { return [] }
    let run = metadata.seasonSummaries
      .filter { $0.seasonNumber > lastNumber && $0.seasonNumber < next.number }
    guard let first = run.map(\.seasonNumber).min(),
          let standIns = ExternalTitle.seasons(run) else { return [] }
    return standIns.map {
      Season(id: gapSeasonID(first: first, number: $0.number), title: "", number: $0.number,
             watching: $0.watching, episodes: [])
    }
#endif
  }

  var entries: [RailEntry] {
    Self.buildEntries(
      seasons: seasons,
      hydratedSeasonIDs: rail.hydratedSeasonIDs,
      selectedTabID: selectedTabID,
      alignment: gridAlignment,
      officialEpisodeCounts: officialEpisodeCounts,
      awaitsEpisodeGrid: awaitsEpisodeGrid,
      trailingCards: trailingCards)
  }

  /// The rail's entries and the specials only the episode list shows.
  private var allEntries: [RailEntry] {
#if os(tvOS)
    entries
#else
    entries + specialEntries
#endif
  }

  private func entry(id: Int) -> RailEntry? { allEntries.first { $0.id == id } }

  /// TMDB's episode count per season number, from the title's season list. It is on the
  /// page before any season's schedule. Not on tvOS: its rail owns its own cells.
  private var officialEpisodeCounts: [Int: Int] {
#if os(tvOS)
    [:]
#else
    var counts: [Int: Int] = [:]
    for summary in externalMetadata.seasonSummaries {
      if let count = summary.episodeCount, count > 0 { counts[summary.seasonNumber] = count }
    }
    return counts
#endif
  }

  /// Continuous rail across every kino.pub season. Hydrated seasons get real cards;
  /// the rest keep one placeholder per known episode (`season.episodes.count`) so L/R
  /// scroll never hits a hard end, and TMDB is only asked for the window that is open.
  private static func buildEntries(
    seasons: [Season],
    hydratedSeasonIDs: Set<Int>,
    selectedTabID: Int?,
    alignment: EpisodeGridMatch.Result,
    officialEpisodeCounts: [Int: Int] = [:],
    awaitsEpisodeGrid: Bool = false,
    trailingCards: [RailEntry]
  ) -> [RailEntry] {
    let hydrated = effectiveHydratedIDs(
      seasons: seasons,
      hydrated: hydratedSeasonIDs,
      selectedTabID: selectedTabID)
    var episodeEntries: [RailEntry] = []
    episodeEntries.reserveCapacity(seasons.reduce(0) { $0 + $1.episodes.count })
    for season in seasons {
      if hydrated.contains(season.id) {
        let built = materialize(season, alignment: alignment)
        episodeEntries.append(contentsOf: built)
        episodeEntries.append(contentsOf: pendingPlaceholders(
          season, after: built,
          officialCount: officialEpisodeCounts[season.number]
            ?? provisionalEpisodeCount(for: season, in: seasons,
                                       officialCounts: officialEpisodeCounts,
                                       awaitsEpisodeGrid: awaitsEpisodeGrid)))
      } else if season.episodes.isEmpty {
        // A season of a title kino.pub does not have: TMDB's count, until its grid comes.
        episodeEntries.append(contentsOf: pendingPlaceholders(
          season, after: [], officialCount: officialEpisodeCounts[season.number]))
      } else {
        // Totals come from the item payload — no prefetch, no empty gap.
        episodeEntries.append(contentsOf: season.episodes.map {
          .placeholder(season: season, episode: $0)
        })
      }
    }
    return episodeEntries + trailingCards
  }

  /// Skeletons for the episodes TMDB counts in a season beyond what the rail has yet —
  /// their names and dates come with the season's schedule, a moment after the page.
  /// The rail is as long as it will be from the first paint, so the opening jump can put
  /// the next episode on the page margin: with only S2E1–E6 built, the jump to S2E5 ran
  /// out of rail (Sasha, 2026-12-02: «пусть рисует плейсхолдеры»). Each one has the id of
  /// the `.unavailable` card that replaces it, so the cell fills in place.
  /// While the episode grid is loading and TMDB's count for the last season is not known
  /// yet: as many episodes as the season before it had, and at least 8 — a season still
  /// airing usually runs that long (Sasha, 2026-12-02: «до того же количества что и у
  /// первого сезона… минимальное чтобы 8»). The grid's answer replaces the guess.
  static func provisionalEpisodeCount(for season: Season, in seasons: [Season],
                                      officialCounts: [Int: Int],
                                      awaitsEpisodeGrid: Bool) -> Int? {
#if os(tvOS)
    // tvOS's rail owns its own cells.
    return nil
#else
    guard awaitsEpisodeGrid, season.id == seasons.last?.id else { return nil }
    let index = seasons.count - 1
    let previous = index > 0 ? seasons[index - 1] : nil
    let previousCount = previous.map { officialCounts[$0.number] ?? $0.episodes.count } ?? 0
    return max(previousCount, 8)
#endif
  }

  /// Whether the rail keeps a viewport of room after its last card while the grid is
  /// asked: only when nobody knows how long the last season is. With its count known (TMDB's
  /// list, on the page or kept from the last visit), or already as many episodes as a season
  /// usually has, the row is as long as it will be: the room stood the last episodes at the
  /// margin over an empty row, and they jumped to their place once the grid answered
  /// (Sasha, 2026-12-23: «выравнивание кривое каждый раз»).
  static func keepsTrailingRoom(in seasons: [Season], officialCounts: [Int: Int],
                                awaitsEpisodeGrid: Bool) -> Bool {
    guard let last = seasons.last, officialCounts[last.number] == nil,
          let guess = provisionalEpisodeCount(for: last, in: seasons, officialCounts: officialCounts,
                                              awaitsEpisodeGrid: awaitsEpisodeGrid)
    else { return false }
    return last.episodes.count < guess
  }

  private static func pendingPlaceholders(
    _ season: Season,
    after built: [RailEntry],
    officialCount: Int?
  ) -> [RailEntry] {
    // Only a block that is TMDB's season of the same number: a block matched to another
    // official season (year blocks) would take the wrong season's count.
    // Synthetic ids below stay unique and non-overflowing only for season numbers 0…999.
    guard let officialCount, officialCount <= 500, (0...999).contains(season.number),
          built.allSatisfy({ $0.schedule.map { $0.seasonNumber == season.number } ?? true })
    else { return [] }
    let last = max(0, built.map(\.episodeNumber).max() ?? 0)
    guard officialCount > last else { return [] }
    return (last + 1...officialCount).map { number in
      let id = -(season.number * 1_000_000 + season.number * 1_000 + number)
      let episode = Episode(id: id, title: "", thumbnail: "", duration: 0, tracks: 0,
                            number: number, ac3: 0, audios: [], watched: 0,
                            watching: EpisodeWatching(status: -1, time: 0),
                            subtitles: [], files: [])
      return .placeholder(season: season, episode: episode)
    }
  }

  private static func materialize(
    _ season: Season,
    alignment: EpisodeGridMatch.Result
  ) -> [RailEntry] {
    // A season with nothing of kino.pub's in it (a title kino.pub does not have): every
    // episode TMDB lists for that number, each one there is nothing to play for.
    if season.episodes.isEmpty {
      return alignment.official
        .filter { $0.season == season.number }
        .sorted { $0.number < $1.number }
        .map { .unavailable(season: season, schedule: KinoEpisodeGrid.schedule($0)) }
    }
    let rows = alignment.rows(for: season.id)
    if rows.isEmpty {
      return season.episodes.map { .playable(season: season, episode: $0, schedule: nil) }
    }
    return rows.compactMap { row -> RailEntry? in
      switch row {
      case .matched(let hit):
        guard let episode = season.episodes.first(where: { $0.number == hit.kino.number }) else { return nil }
        return .playable(season: season, episode: episode,
                         schedule: KinoEpisodeGrid.schedule(hit.official))
      case .extra(let extra):
        guard let episode = season.episodes.first(where: { $0.number == extra.number }) else { return nil }
        return .playable(season: season, episode: episode, schedule: nil)
      case .hole(let official):
        return .unavailable(season: season, schedule: KinoEpisodeGrid.schedule(official))
      }
    }
  }

  /// Persisted hydrations, or a seed window around the opening tab before the first
  /// `hydrate` commits — so the first paint already has real cards where Down lands.
  static func effectiveHydratedIDs(
    seasons: [Season],
    hydrated: Set<Int>,
    selectedTabID: Int?,
    radius: Int = 1
  ) -> Set<Int> {
    if !hydrated.isEmpty { return hydrated }
    let seed = selectedTabID
      ?? preferredOpeningTabID(seasons: seasons)
      ?? seasons.first?.id
    guard let seed else { return [] }
    return neighborSeasonIDs(around: seed, seasons: seasons, radius: radius)
  }

  static func neighborSeasonIDs(around seasonID: Int, seasons: [Season], radius: Int) -> Set<Int> {
    guard let index = seasons.firstIndex(where: { $0.id == seasonID }) else {
      return seasons.contains(where: { $0.id == seasonID }) ? [seasonID] : []
    }
    var ids = Set<Int>()
    for offset in -radius...radius {
      let i = index + offset
      if seasons.indices.contains(i) { ids.insert(seasons[i].id) }
    }
    return ids
  }

  /// Expand the hydrated window around a season the remote / scroll just reached.
  static func expandingHydration(
    displayedSeasonID: Int,
    seasons: [Season],
    hydrated: Set<Int>,
    radius: Int = 1
  ) -> Set<Int> {
    hydrated.union(neighborSeasonIDs(around: displayedSeasonID, seasons: seasons, radius: radius))
  }

  /// Commit the window into memory and ask the model for schedules of newly opened seasons.
  func hydrate(around seasonID: Int) {
    let before = rail.hydratedSeasonIDs
    let seed = before.isEmpty
      ? Self.effectiveHydratedIDs(seasons: seasons, hydrated: before, selectedTabID: seasonID)
      : before
    let next = Self.expandingHydration(
      displayedSeasonID: seasonID,
      seasons: seasons,
      hydrated: seed)
    let newly = next.subtracting(before)
    guard !newly.isEmpty || before.isEmpty else { return }
    rail.hydratedSeasonIDs = next
    for id in (before.isEmpty ? next : newly) {
      if let season = seasons.first(where: { $0.id == id }) {
        // A stand-in's number is TMDB's own, not a kino.pub block's.
        if Self.isGapSeason(season.id), let onOfficialSeasonVisible {
          onOfficialSeasonVisible(season.number)
        } else {
          onSeasonVisible?(season.number)
        }
      }
    }
  }

  private func noteDisplayed(entryID: Int) {
#if os(tvOS)
    // Season plate in front of a run (tvOS synthetic id).
    if let season = seasons.first(where: { Self.seasonCardItemID($0.id) == entryID }) {
      hydrate(around: season.id)
      return
    }
#endif
    guard let entry = entries.first(where: { $0.id == entryID }),
          let season = entry.season else { return }
    hydrate(around: season.id)
  }

  /// Only skipped seasons get a trailing card. Announcements live in the strip.
  private var trailingCards: [RailEntry] {
    let kino = kinoSeasons
    guard let lastKino = kino.last,
          let next = Self.announcedSeason(after: lastKino.titleSeasonNumber ?? lastKino.number,
                                          metadata: externalMetadata)
    else { return [] }

    let lastKinoNumber = lastKino.titleSeasonNumber ?? lastKino.number
    var cards: [RailEntry] = []

    let gap = externalMetadata.seasonSummaries
      .filter { $0.seasonNumber > lastKinoNumber && $0.seasonNumber < next.number }
    // Stand-in seasons draw the run themselves (`gapSeasons`).
    if kino.count == seasons.count, let first = gap.first, let last = gap.last {
      let episodes = gap.reduce(0) { $0 + ($1.episodeCount ?? 0) }
      cards.append(.missingSeasons(from: first.seasonNumber,
                                   to: last.seasonNumber,
                                   episodes: episodes > 0 ? episodes : nil,
                                   firstAir: first.airDate,
                                   lastAir: last.airDate))
    }

    return cards
  }

  /// The first season past `lastNumber` that is coming: the next episode's, when it is
  /// dated ahead; else one TMDB lists with no episodes or a premiere ahead; else one
  /// TVmaze announces (often undated). Nil when nothing is announced.
  static func announcedSeason(after lastNumber: Int, metadata: TitleMetadata,
                              now: Date = Date()) -> (number: Int, date: Date?, year: Int?)? {
    let both = metadata.seasonSummaries + metadata.announcedSeasons
    if let next = metadata.nextEpisode, let date = next.airDate, date > now,
       next.seasonNumber > lastNumber {
      return (next.seasonNumber, date, Calendar.current.component(.year, from: date))
    }
    // An ended or cancelled show announces nothing, whatever empty season a list keeps.
    if let status = metadata.status?.lowercased(), ["ended", "canceled", "cancelled"].contains(status) {
      return nil
    }
    // TMDB: a season with no episodes yet, or one dated ahead. TVmaze: any season past
    // its last aired one, unless its day has already gone by.
    let tmdb = metadata.seasonSummaries.filter { season in
      guard season.seasonNumber > lastNumber else { return false }
      if let air = season.airDate { return air > now }
      return season.episodeCount == 0
    }
    // A season TMDB dates in the past has aired, whatever TVmaze still lacks for it. An
    // undated TMDB count may be placeholder episodes, so it decides nothing.
    let airedOnTMDB = Set(metadata.seasonSummaries
      .filter { $0.airDate.map { $0 <= now } ?? false }
      .map(\.seasonNumber))
    let tvmaze = metadata.announcedSeasons.filter { season in
      season.seasonNumber > lastNumber && !airedOnTMDB.contains(season.seasonNumber)
        && (season.airDate.map { $0 > now } ?? true)
    }
    guard let number = (tmdb + tvmaze).map(\.seasonNumber).min() else { return nil }
    let rows = both.filter { $0.seasonNumber == number }
    let date = rows.compactMap(\.airDate).first { $0 > now }
    let year = date.map { Calendar.current.component(.year, from: $0) }
      ?? rows.compactMap(\.premiereYear).first { $0 >= Calendar(identifier: .gregorian).component(.year, from: now) }
    return (number, date, year)
  }

  /// The day (or year) of season `number`, when none of it is out yet. Nil for one on the air:
  /// its next episode is dated ahead too, but is not its first.
  static func premiereAhead(of number: Int, metadata: TitleMetadata,
                            now: Date = Date()) -> (date: Date?, year: Int?)? {
    if let next = metadata.nextEpisode, next.seasonNumber == number, next.episodeNumber > 1 { return nil }
    let aired = metadata.seasonSummaries.contains {
      $0.seasonNumber == number && ($0.airDate.map { $0 <= now } ?? false)
    }
    guard number > 0, !aired,
          let soon = announcedSeason(after: number - 1, metadata: metadata, now: now),
          soon.number == number, soon.date != nil || soon.year != nil else { return nil }
    return (soon.date, soon.year)
  }

  /// The announced season has a calendar tab without a corresponding rail item.
  var tabs: [SeasonTab] {
    // The number, never the name: kino.pub's titles («Сезон 14», or none) are not drawn here,
    // and its re-numbering from 1 must not sit beside TMDB's numbers on the trailing tabs.
    // Years and TMDB production/episode-group indices are not chips — kino.pub / Netflix
    // display counts win, with collision avoidance so two blocks never both say «1».
    let alignment = gridAlignment
    var claimed = Set<Int>()
    let kino = kinoSeasons.map { season -> SeasonTab in
      let number = Self.chipNumber(for: season, alignment: alignment, claimed: &claimed)
      // A page built from TMDB has the announced season among its own: its day goes on the
      // pill there too, as past Кинопаб's last season.
      if isCatalogOnly, season.id != seasons.first(where: { $0.number > 0 })?.id,
         let soon = Self.premiereAhead(of: number, metadata: externalMetadata) {
        return SeasonTab(id: season.id, first: number, last: number, status: .soon,
                         premiereDate: soon.date, premiereYear: soon.year)
      }
      return SeasonTab(id: season.id, first: number, last: number, status: .available)
    }
    // The stand-ins for the seasons kino.pub lacks: one «4–7» pill however many.
    let gap = seasons.filter { Self.isGapSeason($0.id) }
    let gapTab = gap.first.flatMap { first in
      gap.last.map { SeasonTab(id: first.id, first: first.number, last: $0.number, status: .unavailable) }
    }
    let beyond = trailingCards.compactMap { entry -> SeasonTab? in
      switch entry {
      case .missingSeasons(let from, let to, _, _, _):
        return SeasonTab(id: entry.id, first: from, last: to, status: .unavailable)
      case .playable, .unavailable, .placeholder:
        return nil
      }
    }
    var result = kino + (gapTab.map { [$0] } ?? []) + beyond
    if let last = kinoSeasons.last,
       let next = Self.announcedSeason(after: last.titleSeasonNumber ?? last.number, metadata: externalMetadata) {
      result.append(SeasonTab(id: -(2_100_000_000 + next.number), first: next.number, last: next.number,
                              status: .soon, premiereDate: next.date, premiereYear: next.year))
    }
    return result
  }

  /// Display chip for one kino.pub block. Never a calendar year; never a duplicate of
  /// another chip on this strip.
  private static func chipNumber(for season: Season,
                                 alignment: EpisodeGridMatch.Result,
                                 claimed: inout Set<Int>) -> Int {
    let candidates: [Int] = [
      alignment.displaySeason(blockID: season.id, titledNumber: season.titleSeasonNumber),
      season.titleSeasonNumber.flatMap { Season.isCalendarYear($0) ? nil : $0 },
      season.number,
    ].compactMap { $0 }.filter { !Season.isCalendarYear($0) }
    for candidate in candidates where claimed.insert(candidate).inserted {
      return candidate
    }
    var n = max(season.number, 1)
    while !claimed.insert(n).inserted { n += 1 }
    return n
  }

  private var selectedTab: SeasonTab? {
    // Before onAppear picks the tab, the season it is about to pick: the strip is drawn
    // a few times before that, and falling back to the first tab drew «1 сезон» and then
    // morphed to «2 сезон» for a page opened on S2E5 (measured on the Mac, 2026-12-02).
    let id = selectedTabID ?? openingEpisodeSeasonID ?? Self.preferredOpeningTabID(seasons: seasons)
    return tabs.first { $0.id == id } ?? tabs.first
  }

  // MARK: - Metrics (shared with every other landscape shelf)

  /// Bleeding page (`PageMargins`): the columns are laid out in the width nothing
  /// covers — beside the iPad's sidebar, between the iPhone's notch and its edge.
  @Environment(\.pageMargins) private var pageMargins
  private var layoutWidth: CGFloat { pageMargins?.contentWidth ?? railWidth }

  private var metrics: ShelfMetrics {
    Self.cardMetrics(width: layoutWidth, typeSize: typeSize)
  }

  /// Settings › Appearance › Episode cards. Never on tvOS.
  static var showsLargeCards: Bool {
    MediaCardDisplaySettings.shared.snapshot.episodeStyle == .large
  }

  /// The rail's grid, and its placeholder's.
  static func cardMetrics(width: CGFloat, typeSize: DynamicTypeSize) -> ShelfMetrics {
    let base = ShelfMetrics.landscape(width: width, typeSize: typeSize)
    return showsLargeCards ? base.enlarged(in: width) : base
  }

  private var cardWidth: CGFloat {
    metrics.cardWidth(in: layoutWidth)
  }

  /// The title page's side margin, the one the hero and every section under it start at.
  /// The shelf grid's own (40 pt on a Mac) put the seasons and episodes further right
  /// than everything else on the page (Sasha, 2026-10-30).
  private var pageInset: CGFloat { pageMargins?.leading ?? MediaItemLayout.horizontalInset }

  private var stillHeight: CGFloat {
    cardWidth / CardAspect.landscape.ratio
  }

  /// First unfinished playable episode walking seasons in order, else the very first rail item.
  /// First unfinished episode that is actually **watchable** — an unaired one is
  /// skipped. Landing the opening scroll on a future episode put the rail somewhere
  /// with nothing playable to the left of it and no visible context, which reads as
  /// the rail being broken rather than as "you're up to date".
  var firstUnseen: RailEntry? {
    entries.first {
      guard case .playable(_, let episode, let schedule) = $0 else { return false }
      // Unwatched is `-1` on the payload, not `0`. Matching only zero sent a series
      // nobody had started to its last episode.
      return !episode.isWatched && !Self.clocksOut(episode, schedule)
    }
    ?? entries.first { $0.isPlayable }
    ?? entries.first
  }

  /// The kino.pub season holding the episode the hero's Play opens.
  private var openingEpisodeSeasonID: Int? {
    guard let openingEpisodeID else { return nil }
    return seasons.first { season in season.episodes.contains { $0.id == openingEpisodeID } }?.id
  }

  /// Tab to open on without materialising every season's rail entries.
  private static func preferredOpeningTabID(seasons: [Season]) -> Int? {
    for season in seasons {
      if season.episodes.contains(where: { !$0.isWatched }) { return season.id }
    }
    return seasons.first?.id
  }

  /// Rail item to land on when Down crosses from the season tabs into the rail — the
  /// tracked resume/entry episode when there is one, else the selected tab's first (its
  /// season's first episode, or its trailing card).
  private var entryItemForSelectedTab: Int? {
    if let seasonEntryEpisodeID, entries.contains(where: { $0.id == seasonEntryEpisodeID }) {
      return seasonEntryEpisodeID
    }
    if let selectedTabID,
       let first = entries.first(where: { $0.tabID == selectedTabID }) {
      return first.id
    }
    return entries.first?.id
  }

  var body: some View {
#if os(tvOS)
    // Tabs and episodes are one UIKit controller on tvOS: where the remote lands between
    // the hero, the tabs and the rail is the focus engine's call (`TVSeasonRail`).
    Group {
      if isWholePage { episodesPage } else { seasonRail }
    }
    .infoPopup(Text(episodeInfoTitle),
               isPresented: $showsEpisodeInfo, contentHasHeading: true, contentHasStops: true,
               refreshKey: infoPopupKey) {
      infoPopupBody
    }
    .task(id: rail.episodeInfoRequest) { answerEpisodeInfoRequest() }
    .onChange(of: officialEpisodes.count) { refreshEpisodeInfoFromGrid() }
#if DEBUG
    .task(id: officialEpisodes.count) { openRatingForScreenshot() }
#endif
    .task(id: seasonExtrasRequest) { await loadSeasonExtras() }
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await cardMenu.refreshFolders()
      }
      .mediaCardNewFolderAlert(cardMenu)
#if DEBUG
      .task(id: entries.count) { await debugOpenEpisodeInfo() }
#endif
#else
    ScrollViewReader { proxy in
      VStack(alignment: .leading, spacing: showsChrome ? Self.stripToRailSpacing : 0) {
        // The line is there for one season too — «Сезон 1», nothing to press and exactly
        // as tall as with pills, so the rail does not jump between titles. A lone *pill*
        // would be an empty focus stop on the way up out of the rail; the strip draws
        // none for one season.
        if showsChrome {
          SeasonTabStrip(tabs: stripTabs,
                         selectedID: showsBest ? SeasonTab.best.id : selectedTab?.id,
                         inset: pageInset,
                         title: stripTitle,
                         count: stripCount, noun: noun,
                         onSelect: { tab in pick(tab, proxy: proxy) },
                         tabMenu: { tab in tabMenu(tab) },
                         block: blockEngagement,
                         edge: MediaItemPhoneSections.isOn ? .fades : .clips)
            .modifier(SeasonLineMenu(inset: pageMargins?.trailing ?? MediaItemLayout.horizontalInset, noun: noun,
                                     showsList: { episodeListStart = .next }) {
              episodeListMenuItems
              if !showsBest, let selectedTab { tabMenu(selectedTab) }
            })
            .transition(.opacity)
        }

        if showsBest { bestRail } else { episodeRail }
      }
      // Any episode under the pointer or holding the keyboard, or the line's whole width,
      // lights the pills — not only the pills' own run (Sasha, 2026-12-07).
      .onHover { [blockEngagement] hovering in blockEngagement.isHovered = hovering }
      .onKeyboardCardFocusWithin { [blockEngagement] holds in blockEngagement.holdsKeyboard = holds }
      .animation(.easeOut(duration: 0.25), value: showsChrome)
      .onGeometryChange(for: CGFloat.self) { proxy in
        proxy.size.width
      } action: { width in
        if width > 0 { railWidth = width }
      }
      .onAppear {
        if selectedTabID == nil {
          // Cheap opener: do not build every season's rail just to pick a tab. The season
          // of the episode Play opens first — that is where the rail is scrolled to, and a
          // pill picked otherwise slid over to it a moment later, «1 се2н 3» on the way
          // (Sasha, 2026-12-01).
          selectedTabID = openingEpisodeSeasonID
            ?? Self.preferredOpeningTabID(seasons: seasons) ?? tabs.first?.id
        }
        if let seed = selectedTabID ?? seasons.first?.id {
          hydrate(around: seed)
        }
#if !os(tvOS)
        placeOpeningPosition()
#endif
      }
      // Keyed on the rail's contents, not fired once on appear: the detail payload and
      // the TMDB schedules land *after* this view first renders, so a plain `.task` ran
      // against an empty `entries`, bailed, and never came back — leaving the opening
      // position to whatever the collection view happened to do.
      .task(id: entries.map(\.id)) {
        await scrollToFirstUnseen(proxy: proxy)
      }
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await cardMenu.refreshFolders()
      }
      .mediaCardNewFolderAlert(cardMenu)
      .modifier(infoPopup(inList: false))
      .task(id: rail.episodeInfoRequest) { answerEpisodeInfoRequest() }
      .onChange(of: officialEpisodes.count) { refreshEpisodeInfoFromGrid() }
#if DEBUG
    .task(id: officialEpisodes.count) { openRatingForScreenshot() }
#endif
    .task(id: seasonExtrasRequest) { await loadSeasonExtras() }
#if DEBUG
      .task(id: entries.count) { await debugOpenEpisodeInfo() }
      .task(id: entries.count) { await debugOpenEpisodeList() }
      .task(id: tabs.count) { await debugOpenSeason() }
#endif
      .task(id: seasons.count) { await loadEpisodeScores() }
      .task(id: bestEpisodesKey) { updateBestEpisodes() }
#if DEBUG
      .task(id: rail.bestEntryIDs.isEmpty) { debugShowBest() }
#endif
      .sheet(item: $episodeListStart, onDismiss: runAfterEpisodeList) { start in
        episodeListSheet(start)
          .modifier(infoPopup(inList: true))
#if os(macOS)
          // Outside the popup's modifier, which reads it: Info over the list is a sheet of
          // its own, not a panel on the page under it.
          .environment(\.infoPopupHost, nil)
#endif
          .pageColorScheme()
      }
      .sheet(item: $browsingSeason) { info in
        SeasonImageBrowserSheet(title: info.title) {
          await seasonPosters?(info.number) ?? []
        }
        .pageColorScheme()
      }
    }
#endif
  }

#if !os(tvOS)
  /// The Info popup with its tabs, over the page or, with the episode list up, over that:
  /// a sheet asked of the page then would never come.
  private func infoPopup(inList: Bool) -> some ViewModifier {
    InfoPopupPresenterModifier(
      title: episodeInfoTitle,
      isPresented: Binding(get: { showsEpisodeInfo && (episodeListStart != nil) == inList },
                           set: { if !$0, (episodeListStart != nil) == inList { showsEpisodeInfo = false } }),
      onDismiss: {
        if let target = ratesAfterInfo {
          ratesAfterInfo = nil
          leaveEpisodeList { onRate?(target) }
        }
        if let page = pageAfterInfo {
          pageAfterInfo = nil
          leaveEpisodeList { mediaNavigation?(page) }
        }
        guard let content = findsElsewhereAfterInfo else { return }
        findsElsewhereAfterInfo = nil
        guard let season = content.tmdbSeason, let episode = content.tmdbEpisode else { return }
        leaveEpisodeList { onFindElsewhere?(season, episode) }
      },
      header: infoHeader,
      menu: AnyView(infoLinksMenu),
      refreshKey: infoPopupKey,
      content: { AnyView(infoPopupBody) })
  }

  private struct InfoPopupPresenterModifier: ViewModifier {
    let title: String
    @Binding var isPresented: Bool
    let onDismiss: () -> Void
    let header: AnyView?
    let menu: AnyView
    let refreshKey: InfoPopupKey
    let content: () -> AnyView

    func body(content page: Content) -> some View {
      page.infoPopup(Text(title), isPresented: $isPresented, onDismiss: onDismiss,
                     header: header, menu: menu, refreshKey: refreshKey) {
        content()
      }
    }
  }

  /// iPhone: «…» at the trailing end of the seasons' line, with what a long press on the
  /// selected season offers (Sasha, 2026-12-23: «три точки у эпизодов справа чтобы действия
  /// открыть»). The pills scroll beside it, not under it.
  /// iPad / Mac: all episodes as a list, in the same place; the rest is a right click away.
  private struct SeasonLineMenu<Items: View>: ViewModifier {
    let inset: CGFloat
    let noun: EpisodeNoun
    let showsList: () -> Void
    @ViewBuilder let items: () -> Items

    func body(content: Content) -> some View {
      if MediaItemPhoneSections.isOn {
        HStack(spacing: 0) {
          content
          Menu {
            DeferredMenuContent { items() }
          } label: {
            Label("More", systemImage: "ellipsis")
              .labelStyle(.iconOnly)
              .font(SeasonTabMetrics.font)
              .foregroundStyle(Color.Piratic.text)
              .frame(width: SeasonTabMetrics.menuSide, height: SeasonTabMetrics.menuSide)
              .background(Circle().fill(SeasonTabMetrics.restingFill))
              .contentShape(Circle().inset(by: -6))
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("piratic.title.seasonMenu")
          .padding(.leading, 8)
          .padding(.trailing, inset)
        }
      } else {
        HStack(spacing: 0) {
          content
          Button(action: showsList) {
            Label("TitleStatus_AllEpisodes".localized(noun), systemImage: "list.bullet")
              .labelStyle(.iconOnly)
              .font(TypeScale.rowCount.weight(.semibold))
              .foregroundStyle(Color.Piratic.text)
              .frame(width: SeasonTabMetrics.menuSide, height: SeasonTabMetrics.menuSide)
              .background(Circle().fill(SeasonTabMetrics.restingFill))
              .contentShape(Circle().inset(by: -4))
          }
          .buttonStyle(.plain)
          .help(Text(verbatim: "TitleStatus_AllEpisodes".localized(noun)))
          .accessibilityIdentifier("piratic.title.episodeList")
          .padding(.leading, 8)
          .padding(.trailing, inset)
        }
      }
    }
  }
#endif

  // MARK: - Season tabs

  /// A pill was pressed. The selected one too: it takes the rail back to the start of its
  /// season (Sasha, 2026-10-30).
  private func pick(_ tab: SeasonTab, proxy: ScrollViewProxy) {
#if !os(tvOS)
    if tab.status == .best {
      if !showsBest { bestPosition = ScrollPosition(idType: String.self) }
      rail.showsBest = true
      return
    }
    // One season kino.pub lacks («4 🔒», or the announced «5 📅»): its Info, on «Сезон».
    // A run («4–7») goes to its seasons' cards (Sasha, 2026-12-08).
    if tab.status != .available, tab.first == tab.last {
      presentSeasonInfo(standInInfo(for: tab))
      return
    }
    markRailMovedByUser()
    if showsBest {
      leaveBest(for: tab, proxy: proxy)
      return
    }
#endif
    selectTab(tab.id, proxy: proxy, animated: true)
  }

#if !os(tvOS)
  // MARK: «Лучшие»

  /// On a long show the best episodes are a star before the seasons, and the rail shows them
  /// in place of the seasons (Sasha, 2026-12-26). The scores come later than the page, so the
  /// star stands there from the start: arriving after them it would push the seasons.
  private var stripTabs: [SeasonTab] {
    let hasBest = !rail.bestEntryIDs.isEmpty || (isLongShow && !rail.bestIsSettled)
    return hasBest && !tabs.isEmpty ? [.best] + tabs : tabs
  }

  var showsBest: Bool { rail.showsBest && !rail.bestEntryIDs.isEmpty }

  /// Back to the seasons, at the one picked. The row is a new one, so it is placed as the
  /// page's opening is: once its insets are real, the cards transparent until then.
  private func leaveBest(for tab: SeasonTab, proxy: ScrollViewProxy) {
    railVisibility.hasFinalInsets = false
    railVisibility.scroll = nil
    railVisibility.standing = nil
    railVisibility.anchors = []
    railPosition = ScrollPosition(idType: String.self)
    rail.showsBest = false
    selectTab(tab.id, proxy: proxy, animated: false)
    pendingLanding = railVisibility.landing
  }

  /// The best episodes on the rail's own grid, with the rail's own cards.
  private var bestRail: some View {
    let best = arrangedBest(entries)
    return ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: metrics.gutter) {
        ForEach(best) { entry in
          railCard(for: entry, namesSeason: true)
            .frame(width: cardWidth)
            .buttonStyle(MediaCardButtonStyle())
            .id(Self.episodeAnchor(entry.id))
        }
      }
      .scrollTargetLayout()
      .padding(.vertical, Metrics.landscapeFocusPadding)
      .environment(\.mediaCardTitleFont, TypeScale.episodeCardTitle)
    }
    .keyboardFocusRail()
    .horizontalPagingArrows(position: $bestPosition,
                            artwork: (top: Metrics.landscapeFocusPadding, height: stillHeight))
    .pageContentMargins(fallback: pageInset)
    .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
    .scrollPosition($bestPosition, anchor: .leading)
    .modifier(ContextMenuLiftRoom())
    .accessibilityIdentifier("piratic.title.bestEpisodes")
    .task(id: bestSchedulesRequest(best)) { askBestSchedules(best) }
  }

  /// The picked star's menu: how the best episodes stand.
  @ViewBuilder
  private var bestOrderMenu: some View {
    ForEach(BestEpisodesOrder.allCases, id: \.self) { order in
      // A toggle, not a picker: «Вперемешку» pressed again shuffles again.
      Toggle(isOn: Binding(get: { rail.bestOrder == order }, set: { _ in arrangeBest(order) })) {
        Label(order.title, systemImage: order.symbol)
      }
    }
  }

  private func arrangeBest(_ order: BestEpisodesOrder) {
    if order == .shuffled { rail.shuffledBestIDs = rail.bestEntryIDs.shuffled() }
    withAnimation(.smooth(duration: 0.35)) {
      rail.bestOrder = order
      bestPosition.scrollTo(edge: .leading)
    }
  }

#if DEBUG
  /// `-PIRATICShowBestEpisodes YES`: «Лучшие» is picked once there is one, for screenshots.
  private func debugShowBest() {
    guard UserDefaults.standard.bool(forKey: "PIRATICShowBestEpisodes"), !rail.bestEntryIDs.isEmpty else { return }
    rail.showsBest = true
  }
#endif
#endif

#if !os(tvOS)
  /// The «Сезон» Info of a season kino.pub lacks: a stand-in's with its TMDB episodes, or
  /// the announced one's from TMDB's season list alone.
  func standInInfo(for tab: SeasonTab) -> SeasonCardInfo {
    let info = seasonCardInfo(seasonID: tab.id, number: tab.first,
                              entries: entries.filter { $0.season?.id == tab.id },
                              posterWidth: seasonCardWidth)
    // The announced season has no episodes in the rail: TMDB's count, and the premiere
    // day the pill shows («22 янв. 2027») in place of the year alone.
    let count = externalMetadata.seasonSummaries.first { $0.seasonNumber == tab.first }?.episodeCount ?? 0
    let useCount = info.episodes == nil && count > 0
    return SeasonCardInfo(seasonID: info.seasonID, number: info.number, title: info.title,
                          overview: info.overview,
                          episodes: useCount ? EpisodesLeftText(count, noun: noun)?.formatted() : info.episodes,
                          episodesShort: useCount
                            ? "\(count) \("MediaItem_EpisodesShort".localized(noun))" : info.episodesShort,
                          years: tab.status == .soon ? (tab.premiereDateLabel ?? info.years) : info.years,
                          posterURL: info.posterURL, fallbackPosterURL: info.fallbackPosterURL,
                          scores: info.scores, premiere: info.premiere, noun: noun)
  }
#endif

  /// The line's word. Several seasons: «Сезон» before the tabs. One: its own name when TMDB
  /// gives it one, else «Все серии»: the only season is not named on the series' own page
  /// (Sasha, 2026-12-26).
  static func stripTitle(tabs: [SeasonTab], metadata: TitleMetadata, noun: EpisodeNoun) -> String {
    guard tabs.count == 1, let only = tabs.first else { return "Season".localized }
    let name = metadata.seasonSummaries.first { $0.seasonNumber == only.first }?.name
    if seasonName(name, number: only.first) != seasonName(nil, number: only.first) {
      return seasonName(name, number: only.first)
    }
    // A later season alone is worth naming: the earlier ones are not here.
    return only.first == 1 ? "TitleStatus_AllEpisodes".localized(noun) : seasonName(nil, number: only.first)
  }

  /// Seasons known of the series, an announced one too: one, and its number goes unsaid
  /// (`EpisodeText`); a second, and an episode shown apart from its series names its season.
  private var knownSeasonCount: Int { Self.knownSeasonCount(tabs: tabs, metadata: externalMetadata) }

  static func knownSeasonCount(tabs: [SeasonTab], metadata: TitleMetadata) -> Int {
    max(tabs.filter { $0.status != .best }.count,
        metadata.seasonSummaries.filter { $0.seasonNumber > 0 }.count,
        metadata.nextEpisode?.seasonNumber ?? 0)
  }

  /// One season: how many episodes it has, beside the word as every section header has its
  /// count. Several seasons: the tabs are the line.
  private var stripCount: String? {
    guard tabs.count == 1 else { return nil }
    let count = knownEpisodeCount(entries.filter { $0.season != nil })
    return count > 0 ? "\(count)" : nil
  }

#if !os(tvOS)
  private var stripTitle: String { Self.stripTitle(tabs: tabs, metadata: externalMetadata, noun: noun) }

  /// A season tab's menu: the season card's own. Only seasons kino.pub has get one.
  @ViewBuilder
  private func tabMenu(_ tab: SeasonTab) -> some View {
    if tab.status == .best {
      if showsBest { bestOrderMenu }
    } else if tab.status == .available, let season = seasons.first(where: { $0.id == tab.id }) {
      seasonMenu(season: season, number: tab.first)
    } else if tab.first == tab.last {
      Button { presentSeasonInfo(standInInfo(for: tab)) } label: {
        Label("Season Details", systemImage: "info.circle")
      }
      if let season = seasons.first(where: { $0.id == tab.id }), let mark = pageSeasonMark(season) {
        seasonMarkButton(mark)
      }
    }
  }

  private func seasonMarkButton(_ mark: (isWatched: Bool, toggle: () -> Void)) -> some View {
    Button(action: mark.toggle) {
      mark.isWatched
        ? Label("Menu_MarkUnwatched", systemImage: MediaCardContextMenus.unwatchedGlyph)
        : Label("MediaAction_MarkWatchedMenu", systemImage: "checkmark")
    }
  }

  /// What a season card and a season tab offer (Sasha, 2026-11-09): its description, folding
  /// its episodes, watched, download, a look through its posters, and its pages elsewhere.
  /// - Parameter inList: opened from the episode list, which folds its own blocks.
  /// - Parameter mark: the episode list's own mark, which counts the episodes kino.pub lacks.
  @ViewBuilder
  func seasonMenu(season: Season, number: Int, inList: Bool = false,
                  mark: (isWatched: Bool, toggle: () -> Void)? = nil) -> some View {
    let info = { [self] in
      let inSeason = entries.filter { $0.season?.id == season.id }
      return seasonCardInfo(seasonID: season.id, number: number, entries: inSeason,
                            posterWidth: seasonCardWidth)
    }
    Button { presentSeasonInfo(info()) } label: {
      Label("Season Details", systemImage: "info.circle")
    }
    if showsSeasonCards, !inList {
      let collapsed = rail.collapsedSeasonIDs.contains(season.id)
      Button { toggleCollapsed(season.id) } label: {
        collapsed
          ? Label("Expand Episodes".localized(noun), systemImage: "rectangle.expand.vertical")
          : Label("Collapse Episodes".localized(noun), systemImage: "rectangle.compress.vertical")
      }
    }
    if let mark = mark ?? (inList ? nil : pageSeasonMark(season)) {
      seasonMarkButton(mark)
    }
    if let onRate, let target = seasonRatingTarget(info()) {
      Button { leaveEpisodeList { onRate(target) } } label: { RateLabel(score: ownScore(target)) }
    }
    if FeatureFlags.downloadsEnabled, let onDownloadSeason, !Self.isGapSeason(season.id),
       AppContext.shared.downloadsCenter.lacksSome(of: season.episodes, itemID: itemID, season: season.number) {
      Button { onDownloadSeason(season) } label: {
        Label("Download Season", systemImage: "arrow.down.circle")
      }
    }
    if seasonPosters != nil {
      Button { leaveEpisodeList { browsingSeason = info() } } label: {
        Label("Change Image", systemImage: "photo.on.rectangle")
      }
    }
    let links = SeasonLinks.links(season: number, metadata: externalMetadata, imdbID: imdbID)
    if !links.isEmpty {
      Menu {
        ForEach(links) { link in
          Button(link.name) { openURL(link.url) }
        }
      } label: {
        Label("Go To", systemImage: "arrow.up.forward.app")
      }
    }
  }

#endif
  /// The season's watched mark: Кинопаб's own for a season it has. A season it lacks (every
  /// one of a page built from TMDB) is marked by its episodes that are out, as each of them
  /// is from its own menu; nil while none is known to be out.
  private func pageSeasonMark(_ season: Season) -> (isWatched: Bool, toggle: () -> Void)? {
    if let onToggleSeasonWatched, !Self.isGapSeason(season.id) {
      return (!season.episodes.isEmpty && season.episodes.allSatisfy(\.isWatched), { onToggleSeasonWatched(season) })
    }
    guard let onMarkMissing else { return nil }
    let out = entries.compactMap { entry -> EpisodeNumber? in
      guard case .unavailable(let own, let schedule) = entry, own.id == season.id,
            isOut(schedule) || playsElsewhere(schedule) else { return nil }
      return Self.number(schedule)
    }
    guard let change = Self.missingSeasonMark(out: out, marked: EpisodeMarkStore.shared.watched(itemID: itemID))
    else { return nil }
    return (change.isWatched, { onMarkMissing(change.numbers, !change.isWatched) })
  }

  /// Whether all the episodes that are out are marked, and the ones a press changes: those
  /// not marked yet, or all of them once every one is.
  static func missingSeasonMark(out: [EpisodeNumber],
                                marked: Set<EpisodeNumber>) -> (isWatched: Bool, numbers: [EpisodeNumber])? {
    guard !out.isEmpty else { return nil }
    let unmarked = out.filter { !marked.contains($0) }
    return unmarked.isEmpty ? (true, out) : (false, unmarked)
  }

  /// Folds a season down to its card, or opens it again, keeping the card where it stands.
  private func toggleCollapsed(_ seasonID: Int) {
#if !os(tvOS)
    // The rail is being rearranged by hand: the visibility picks the season again.
    railVisibility.landing = nil
    markRailMovedByUser()
#endif
    withAnimation(.snappy(duration: 0.3)) {
      if rail.collapsedSeasonIDs.remove(seasonID) == nil {
        rail.collapsedSeasonIDs.insert(seasonID)
      }
    }
  }

  /// «10 серий · 2020–2021» under the season's name in «Подробности».
  static func detailsSubtitle(_ info: SeasonCardInfo) -> String? {
    let parts = [info.episodes, info.years].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  // MARK: - Season cards

  /// What a season's card says: its poster, its name, how many episodes and which years.
  struct SeasonCardInfo: Equatable, Identifiable {
    let seasonID: Int
    /// The season's number as the tabs show it (TMDB's when the grid matched).
    let number: Int
    let title: String
    /// TMDB's description of the season, for «Подробности».
    let overview: String?
    /// «10 серий»: a chip on the poster, where the episode cards carry their runtime.
    let episodes: String?
    /// «10 эп.», where «10 серий» does not fit the chip (tvOS).
    let episodesShort: String?
    /// «2020» / «2020–2021»: the line under the name.
    let years: String?
    let posterURL: URL?
    /// TMDB's season poster, for when the worker has none (it answers 404).
    let fallbackPosterURL: URL?
    /// The season's episodes, for the Info popup's «Сезон» tab.
    var episodeLines: [SeasonEpisodeLine] = []
    /// The season's own scores for that tab: TMDB's, then each source's per-season one (Must).
    var scores: MediaScores = .empty
    /// TMDB's page of the season, once the tab has fetched it.
    var details: SeasonDetails? = nil
    /// The season's TMDB posters, the app's language first.
    var posters: [URL] = []
    /// Who aired it: the season's networks, else the series'.
    var networks: [ProductionCompany] = []
    /// The first episode's day as its card has it. TMDB's own is the network's day, one
    /// before the viewer's for an evening premiere in the US.
    var premiere: Date? = nil
    var noun: EpisodeNoun = .episode

    var id: Int { seasonID }
    /// «2 сезон»: what the plate of a season not in view says first.
    var numberTitle: String { SeasonText(number).formatted(.long) }
  }

  /// Episodes the counts may name: the provisional skeletons stand in for a season length
  /// nobody has told us yet, so they hold room on the rail but are not counted.
  func knownEpisodeCount(_ entries: [RailEntry]) -> Int {
    let official = officialEpisodeCounts
    return entries.reduce(0) { total, entry in
      if case .placeholder(let season, let episode) = entry,
         episode.id < 0, official[season.number] == nil {
        return total
      }
      return total + 1
    }
  }

  /// - Parameter posterWidth: the card's width in points, for the worker's `w`.
  func seasonCardInfo(seasonID: Int, number: Int, entries: [RailEntry],
                              posterWidth: CGFloat) -> SeasonCardInfo {
    let summary = externalMetadata.seasonSummaries.first { $0.seasonNumber == number }
    let title = Self.seasonName(summary?.name, number: number)
    let dates = entries.compactMap { $0.schedule?.airDate }
    let episodeCount = knownEpisodeCount(entries)
    // A width that follows the window would ask the worker for a new file on every
    // resize: rounded up to whole hundreds of pixels.
    let pixels = Int((posterWidth * displayScale / 100).rounded(.up)) * 100
    // The worker's route has no season 0: it would answer with the series' own poster.
    let worker = number > 0 ? seasonPosterURL?(number, pixels) : nil
    return SeasonCardInfo(seasonID: seasonID,
                          number: number,
                          title: title,
                          overview: (summary?.overview?.trimmingCharacters(in: .whitespacesAndNewlines))
                            .flatMap { $0.isEmpty ? nil : $0 },
                          episodes: EpisodesLeftText(episodeCount, noun: noun)?.formatted(),
                          episodesShort: episodeCount == 0 ? nil
                            : "\(episodeCount) \("MediaItem_EpisodesShort".localized(noun))",
                          years: Self.yearsText(first: dates.min() ?? summary?.airDate, last: dates.max()),
                          posterURL: worker ?? summary?.poster,
                          fallbackPosterURL: worker == nil ? nil : summary?.poster,
                          scores: Self.seasonScores(tmdb: summary?.voteAverage,
                                                    imdb: externalMetadata.seasonIMDb[number]?.rating, imdbVotes: externalMetadata.seasonIMDb[number]?.votes,
                                                    ratings: externalMetadata.seasonRatings[number] ?? []),
                          premiere: entries.lazy.compactMap(\.schedule).first { $0.episodeNumber == 1 }?.airDate)
  }

  /// A season's scores: IMDb by its episodes (weighted by votes), TMDB's average (no count on
  /// the season), then the sources that rate seasons themselves, MyShows and Must, each on
  /// 0…10 with its votes (Sasha, 2026-12-01).
  static func seasonScores(tmdb: Double?, imdb: Double? = nil, imdbVotes: Int? = nil,
                           ratings: [ExternalRating]) -> MediaScores {
    let extras: [MediaScores.Extra] = ratings.compactMap { rating in
      let source: MediaScoreLogo.Source
      switch rating.kind {
      case .must: source = .must
      case .myShows: source = .myShows
      case .soap4me: source = .soap4me
      default: return nil
      }
      return MediaScores.Extra(source: source, score: rating.score10, votes: rating.votes)
    }
    return MediaScores(imdb: imdb, imdbVotes: imdb == nil ? nil : imdbVotes,
                       tmdb: tmdb.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }, extras: extras)
  }

  /// TMDB's name for the season when it is one («Книга первая: Вода»); «N сезон» when it is
  /// only the number spelled out, or there is none.
  nonisolated static func seasonName(_ name: String?, number: Int) -> String {
    // TMDB's word for season 0 is «Спецматериалы».
    guard number != 0 else { return SeasonText(0).formatted(.long) }
    let fallback = String(format: "MediaItem_SeasonSingle".localized, number)
    guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
      return fallback
    }
    let words = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      .split { !$0.isLetter && !$0.isNumber }
      .filter { !$0.allSatisfy(\.isNumber) }
      .map(String.init)
    // TMDB names a miniseries' one season «Miniseries» / «Limited Series»: a kind, not a name.
    let numbering: Set<String> = ["сезон", "season", "staffel", "saison", "temporada", "stagione",
                                  "miniseries", "limited", "series", "мини", "сериал"]
    return words.allSatisfy(numbering.contains) ? fallback : name
  }

  static func seasonCardCornerRadius(stillRadius: CGFloat) -> CGFloat {
    stillRadius * CardAspect.poster.ratio / CardAspect.landscape.ratio * (showsLargeCards ? 2 : 1)
  }

  // MARK: - Episode Info sheet

#if DEBUG
  /// `-PIRATICOpenEpisodeInfo 3` (with `-PIRATICOpenItem <id>`): the third episode of the
  /// opening season shows its Info once the rail has it, for screenshots.
  private func debugOpenEpisodeInfo() async {
    let number = UserDefaults.standard.integer(forKey: "PIRATICOpenEpisodeInfo")
    guard number > 0, !debugOpenedEpisodeInfo else { return }
    // TMDB's schedule and the title's metadata land after the rail's first entries, and
    // the sheet reads them once: wait for the schedule (20 s at most), then a moment more.
    for _ in 0..<20 where officialEpisodes.isEmpty {
      try? await Task.sleep(for: .seconds(1))
      if Task.isCancelled { return }
    }
    try? await Task.sleep(for: .seconds(3))
    guard !Task.isCancelled, !debugOpenedEpisodeInfo else { return }
    let tab = selectedTabID ?? Self.preferredOpeningTabID(seasons: seasons)
    let match = entries.first { entry in
      switch entry {
      case .playable(let season, let episode, _):
        return episode.number == number && (tab == nil || season.id == tab)
      case .unavailable(let season, let schedule):
        return schedule.episodeNumber == number && (tab == nil || season.id == tab)
      default:
        return false
      }
    }
    guard let match else { return }
    debugOpenedEpisodeInfo = true
    presentEpisodeInfo(entryID: match.id)
    // `-PIRATICOpenInfoTab season` / `series`: on the «Сезон» / «Сериал» tab.
    switch UserDefaults.standard.string(forKey: "PIRATICOpenInfoTab") {
    case "season": infoTab = .season
    case "series": infoTab = .series
    default: break
    }
#if !os(tvOS)
    // `-PIRATICOpenEpisodeWhereToWatch YES`: then its «Где смотреть», as if pressed.
    if UserDefaults.standard.bool(forKey: "PIRATICOpenEpisodeWhereToWatch") {
      try? await Task.sleep(for: .seconds(4))
      if let content = episodeInfoContent { whereToWatchAction(content)?() }
    }
#endif
  }

#endif
  // MARK: Info tabs

  /// What the episode and season popups switch between in their bar, in place of a title
  /// (Sasha, 2026-11-29): the series and the season are a tab away, with no links and no
  /// back and forth inside the popup.
  enum InfoTab: Hashable, CaseIterable {
    case series, season, episode

    func title(_ noun: EpisodeNoun) -> String {
      switch self {
      case .series: "MediaItem_InfoTabSeries".localized
      case .season: "Season".localized
      case .episode: "Episode".localized(noun)
      }
    }
  }

  /// The tabs this popup has: «Сериал | Сезон | Серия» for an episode, «Сериал | Сезон»
  /// for a season.
  private var infoTabs: [InfoTab] {
    var tabs: [InfoTab] = []
    if seriesInfo != nil { tabs.append(.series) }
    if infoSeason != nil { tabs.append(.season) }
    if episodeInfoContent != nil { tabs.append(.episode) }
    return tabs
  }

  /// The selected tab, or the popup's own subject when that one is not here.
  private var shownInfoTab: InfoTab {
    let tabs = infoTabs
    return tabs.contains(infoTab) ? infoTab : (tabs.last ?? .episode)
  }

#if !os(tvOS)
  /// The segmented control of Library › «Недосмотрено», centred in the bar. Not on tvOS: the
  /// popup shows what was opened, an episode's with the series' plot at its end; a season is
  /// in its card's menu (Sasha, 2026-12-27: «на твос избавляемся от этого»).
  private var infoHeader: AnyView? {
    let tabs = infoTabs
    guard tabs.count > 1 else { return nil }
    return AnyView(
      Picker("Show", selection: Binding(get: { shownInfoTab }, set: { infoTab = $0 })) {
        ForEach(tabs, id: \.self) { tab in
          Text(verbatim: tab.title(noun)).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
    )
  }

  /// The bar's «…»: the shown tab's pages elsewhere — the episode on TMDB, IMDb, TVmaze,
  /// Trakt, MyShows, else its season's or the series' (Sasha 2026-12-15). Only what the page
  /// already holds: nothing is fetched for it. The «…» stays in the bar on every tab, its
  /// items follow the tab.
  @ViewBuilder
  private var infoLinksMenu: some View {
    let links = infoLinks
    // An episode's rating is here, not a button beside «Где смотреть» (Sasha, 2026-12-26).
    if let target = infoRating, let rate = rateFromInfo(target) {
      Section {
        Button(action: rate) { RateLabel(score: ownScore(target)) }
          .accessibilityIdentifier("piratic.info.rate")
      }
    }
    Section("Go To") {
      ForEach(links) { link in
        Button(link.name) { openURL(link.url) }
      }
    }
  }

  /// What the «…» rates: the episode on its own tab.
  private var infoRating: RatingTarget? {
    guard showsEpisodeInfo, shownInfoTab == .episode, let content = episodeInfoContent else { return nil }
    return episodeRatingTarget(entryID: content.episodeID)
  }

  private var infoLinks: [SeasonLinks.Link] {
    switch shownInfoTab {
    case .series:
      return TitleLinks.links(metadata: externalMetadata, isSeries: true, imdbID: imdbID)
    case .season:
      guard let number = infoSeason?.number else { return [] }
      return SeasonLinks.links(season: number, metadata: externalMetadata, imdbID: imdbID)
    case .episode:
      guard let content = episodeInfoContent else { return [] }
      // Not matched to TMDB's list yet (the grid comes later): the series' pages, not a
      // guess from kino.pub's numbers.
      guard let season = content.tmdbSeason, let episode = content.tmdbEpisode else {
        return TitleLinks.links(metadata: externalMetadata, isSeries: true, imdbID: imdbID)
      }
      return EpisodeLinks.links(season: season, episode: episode, metadata: externalMetadata,
                                imdbID: imdbID,
                                imdbEpisode: imdbEpisodeID(season: season, episode: episode),
                                myShows: content.myShows?.page)
    }
  }
#endif

  /// The episode's own IMDb id from the official list (the card's and IMDb's datasets lay
  /// it on the rows), TMDB numbering.
  private func imdbEpisodeID(season: Int, episode: Int) -> String? {
    officialEpisodes.first {
      $0.seasonNumber == season && $0.episodeNumber == episode && $0.imdbID != nil
    }?.imdbID
  }

  /// What the popup is drawn from: the Mac's page-hosted copy is redrawn when it changes.
  private struct InfoPopupKey: Equatable {
    var content: EpisodeInfoContent?
    var season: SeasonCardInfo?
    var tab: InfoTab
    var seasonExtras: SeasonInfoExtras?
    var episodeLines: [SeasonEpisodeLine] = []
#if !os(tvOS)
    /// The «…»'s pages: metadata that lands after the popup opened (Trakt, TVmaze, IMDb's
    /// episode ids) adds them, and the Mac's hosted copy must show them.
    var links: [SeasonLinks.Link] = []
    /// The «…»'s «Оценить» says the viewer's score.
    var ownScore: Int?
#endif
  }

  private var infoPopupKey: InfoPopupKey {
    var key = InfoPopupKey(content: currentEpisodeInfo, season: infoSeason, tab: shownInfoTab,
                           seasonExtras: infoSeason.flatMap { seasonExtras[$0.number] })
    if showsEpisodeInfo, shownInfoTab == .season, let infoSeason {
      key.episodeLines = currentEpisodeLines(infoSeason)
    }
#if !os(tvOS)
    key.links = infoLinks
    key.ownScore = infoRating.flatMap(ownScore)
#endif
    return key
  }

  /// What the «Сезон» tab fetched for one season.
  struct SeasonInfoExtras: Equatable {
    var details: SeasonDetails?
    var posters: [URL]
  }

  /// The season whose page the popup needs now: only while its «Сезон» tab is on screen,
  /// and until TMDB has answered. A failed fetch is tried again on the next open, not in a
  /// loop: the request stays the same while the popup is up.
  private var seasonExtrasRequest: Int? {
    guard showsEpisodeInfo, shownInfoTab == .season, let number = infoSeason?.number,
          seasonExtras[number]?.details == nil else { return nil }
    return number
  }

  /// TMDB's page of the season and its posters; kept for the next open.
  private func loadSeasonExtras() async {
    guard let number = seasonExtrasRequest else { return }
    // One after the other on the main actor: the closures are not Sendable, and both
    // answers come from the metadata cache after the first open.
    let details = await seasonDetails?(number)
    var posters = await seasonPosters?(number) ?? []
    if posters.isEmpty { posters = seasonExtras[number]?.posters ?? [] }
    let extras = SeasonInfoExtras(details: details, posters: posters)
    guard !Task.isCancelled else { return }
    seasonExtras[number] = extras
  }

  private func company(of info: SeasonCardInfo) -> AnyView? {
#if os(tvOS)
    nil
#else
    seasonCompany?(info) { page in
      pageAfterInfo = page
      showsEpisodeInfo = false
    }
#endif
  }

  /// Only the selected tab is built: the series' facts and the season's text wait until
  /// they are asked for.
  @ViewBuilder
  private var infoPopupBody: some View {
    switch shownInfoTab {
    case .series:
      if let seriesInfo { SeriesInfoPopupContent(model: seriesInfo) }
    case .season:
      if let infoSeason {
        let target = seasonRatingTarget(infoSeason)
        let info = withCurrentScores(infoSeason)
        SeasonInfoPopupContent(info: info, ownScore: ownScore(target),
                               onRate: rateFromInfo(target), company: company(of: info))
      }
    case .episode:
      if let content = currentEpisodeInfo {
        EpisodeInfoPopupContent(content: content, series: seriesInfo, onWhereToWatch: whereToWatchAction(content),
                                onToggleWatched: watchedAction(content))
      }
    }
  }

  /// The popup's episode with its watched mark and time left as they are now: both can
  /// change while it is up.
  private var currentEpisodeInfo: EpisodeInfoContent? {
    guard showsEpisodeInfo, var content = episodeInfoContent else { return episodeInfoContent }
    switch entry(id: content.episodeID) {
    case .playable(_, let episode, _):
      content.isWatched = episode.showsWatched
      content.fullRuntime = Self.infoRuntime(content.durationSeconds, progress: episode.watchProgress.resumeFraction)
    case .unavailable(_, let schedule):
      content.isWatched = missingIsWatched(schedule)
    default:
      break
    }
    return content
  }

  /// «58 мин», or «Ещё 12 мин» while under way.
  private static func infoRuntime(_ seconds: Int?, progress: Double?) -> String? {
    guard let seconds else { return nil }
    guard let progress else { return RuntimeText(seconds: seconds).formatted(.medium) }
    return RemainingText(progress: progress, durationSeconds: seconds).formatted(.medium)
  }

  /// The Info's check: this episode alone, as in its card's menu. Nil on tvOS, where the
  /// menus have it, and for an episode that is not out.
  private func watchedAction(_ content: EpisodeInfoContent) -> (() -> Void)? {
#if os(tvOS)
    return nil
#else
    guard content.isOut else { return nil }
    switch entry(id: content.episodeID) {
    case .playable(let season, let episode, _):
      guard let onToggleWatched else { return nil }
      return { onToggleWatched(episode, season) }
    case .unavailable(_, let schedule):
      guard let onMarkMissing else { return nil }
      return { onMarkMissing([Self.number(schedule)], !content.isWatched) }
    default:
      return nil
    }
#endif
  }

  // MARK: - The viewer's rating

  /// An episode's rating, once it is out. Settings › Spoilers holds here too: no name, a
  /// blurred frame for one not started.
  private func episodeRatingTarget(entryID: Int) -> RatingTarget? {
    guard onRate != nil else { return nil }
    switch entry(id: entryID) {
    case .playable(let season, let episode, let schedule):
      guard !Self.clocksOut(episode, schedule) else { return nil }
      let shown = card(for: episode, in: season, schedule: schedule)
      let number = tabs.first { $0.id == season.id }?.first ?? KinoPubMediaMapping.seasonNumber(season)
      let numbers = EpisodeText(season: number, number: episode.number, seasonCount: knownSeasonCount,
                                noun: noun).formatted(.long)
      let name = EpisodeSpoilers.hidesTitle(of: episode) ? nil
        : Self.displayTitle(episode: episode, schedule: schedule).nilIfEmpty
      return RatingTarget(itemID: itemID, isSeries: true, season: season.number, episode: episode.number,
                          official: schedule.map { EpisodeNumber(season: $0.seasonNumber, episode: $0.episodeNumber) },
                          heading: name == nil ? seriesTitle : numbers, name: name ?? numbers,
                          detail: schedule?.airDate.map { Self.absoluteAirDate($0, fullMonth: true) },
                          artwork: shown.artworkLadder, isWatched: episode.showsWatched)
    case .unavailable(let season, let schedule):
      // Beside a Кинопаб extra of the same number both would share one stored rating.
      guard isOut(schedule),
            !season.episodes.contains(where: { $0.number == schedule.episodeNumber }) else { return nil }
      let numbers = EpisodeText(season: schedule.seasonNumber, number: schedule.episodeNumber,
                                seasonCount: knownSeasonCount, noun: noun).formatted(.long)
      let name = EpisodeTitle.meaningful(schedule.name, number: schedule.episodeNumber)
      return RatingTarget(itemID: itemID, isSeries: true, season: season.number, episode: schedule.episodeNumber,
                          official: EpisodeNumber(season: schedule.seasonNumber, episode: schedule.episodeNumber),
                          heading: name == nil ? seriesTitle : numbers, name: name ?? numbers,
                          detail: schedule.airDate.map { Self.absoluteAirDate($0, fullMonth: true) },
                          artwork: [schedule.still].compactMap(\.self) + seriesBackdropURLs, isMarkable: false)
    default:
      return nil
    }
  }

  /// A season's rating, once any of it is out.
  private func seasonRatingTarget(_ info: SeasonCardInfo) -> RatingTarget? {
    guard onRate != nil, let season = seasons.first(where: { $0.id == info.seasonID }) else { return nil }
    // Nil: no cards yet, only the item's own list to go by.
    var isOut: Bool?
    for entry in entries where isOut != true {
      switch entry {
      case .playable(let own, let episode, let schedule) where own.id == season.id:
        isOut = !Self.clocksOut(episode, schedule)
      case .unavailable(let own, let schedule) where own.id == season.id:
        isOut = MissingEpisodeAirState(airDate: schedule.airDate).isAired
      default:
        continue
      }
    }
    guard isOut ?? !season.episodes.isEmpty else { return nil }
    return RatingTarget(itemID: itemID, isSeries: true, season: season.number,
                        official: EpisodeNumber(season: info.number, episode: 0),
                        heading: seriesTitle, name: info.title, detail: Self.detailsSubtitle(info),
                        artwork: [info.posterURL, info.fallbackPosterURL].compactMap(\.self),
                        isWatched: !season.episodes.isEmpty && season.episodes.allSatisfy(\.isWatched),
                        isMarkable: !season.episodes.isEmpty)
  }

#if DEBUG
  /// `-PIRATICOpenRating season|episode`: the sheet of the first one that can be rated.
  private func openRatingForScreenshot() {
    let asked = UserDefaults.standard.string(forKey: "PIRATICOpenRating")
    guard asked == "season" || asked == "episode", !Self.openedRatingForScreenshot else { return }
    let target = asked == "episode"
      ? entries.lazy.compactMap { episodeRatingTarget(entryID: $0.id) }.first
      : seasons.lazy.compactMap { season in
          seasonRatingTarget(infoSeason(for: season, number: tabs.first { $0.id == season.id }?.first ?? season.number))
        }.first
    guard let target else { return }
    Self.openedRatingForScreenshot = true
    onRate?(target)
  }
  private static var openedRatingForScreenshot = false
#endif

  private func ownScore(_ target: RatingTarget?) -> Int? {
    target.flatMap { UserRatingStore.shared.score(itemID: $0.itemID, season: $0.season, episode: $0.episode) }
  }

  private func rateEntry(_ target: RatingTarget?) -> MediaCardContextEntry? {
    guard let target, let onRate else { return nil }
    let score = ownScore(target)
    return .action(MediaCardContextAction(id: "rate", title: RateLabel.title(score),
                                          systemImage: RateLabel.symbol(score)) { onRate(target) })
  }

  /// The Info's own button; on tvOS the menus have it.
  private func rateFromInfo(_ target: RatingTarget?) -> (() -> Void)? {
#if os(tvOS)
    return nil
#else
    guard let target else { return nil }
    return {
      ratesAfterInfo = target
      showsEpisodeInfo = false
    }
#endif
  }

  /// The Info's «Где смотреть»: this episode's other sources (Sasha 2026-12-22: «как серию
  /// посмотреть на другом источнике? В информации хотя бы»). Only an episode that is out,
  /// and matched to TMDB's list: the other sources are asked by its numbers. Nil on tvOS,
  /// where the popup it opens does not exist.
  private func whereToWatchAction(_ content: EpisodeInfoContent) -> (() -> Void)? {
#if os(tvOS)
    return nil
#else
    guard onFindElsewhere != nil, content.isOut,
          content.tmdbSeason != nil, content.tmdbEpisode != nil else { return nil }
    return {
      findsElsewhereAfterInfo = content
      showsEpisodeInfo = false
    }
#endif
  }

#if !os(tvOS)
#if DEBUG
  /// `-PIRATICOpenSeason 2` (with `-PIRATICOpenTMDB …`): that season's Info opens by
  /// itself, for screenshots.
  private func debugOpenSeason() async {
    let number = UserDefaults.standard.integer(forKey: "PIRATICOpenSeason")
    guard number > 0, !Self.debugOpenedSeason else { return }
    try? await Task.sleep(for: .seconds(4))
    guard !Task.isCancelled, !Self.debugOpenedSeason,
          let tab = tabs.first(where: { ($0.first...max($0.first, $0.last)).contains(number) }) else { return }
    Self.debugOpenedSeason = true
    if let season = seasons.first(where: { $0.id == tab.id }) {
      presentSeasonInfo(seasonCardInfo(seasonID: season.id, number: number,
                                       entries: entries.filter { $0.season?.id == season.id }, posterWidth: seasonCardWidth))
    } else {
      presentSeasonInfo(standInInfo(for: tab))
    }
  }
  private static var debugOpenedSeason = false
#endif

#endif

  /// A season's Info: «Сериал | Сезон», on «Сезон».
  func presentSeasonInfo(_ info: SeasonCardInfo) {
    episodeInfoContent = nil
    infoSeason = info
    infoTab = .season
    episodeInfoTitle = info.title
    showsEpisodeInfo = true
#if !os(tvOS)
    // A season nobody has scrolled to yet, or one that is only announced: ask for its episodes.
    if seasons.contains(where: { $0.id == info.seasonID }) {
      hydrate(around: info.seasonID)
    } else if info.number > 0 {
      onOfficialSeasonVisible?(info.number)
    }
#endif
  }

  /// The season tab of an episode's popup.
  /// The tab keeps the season it was opened on, but its scores follow the metadata: MyShows,
  /// Must and the card's IMDb numbers arrive after an early open (the rail's first frames).
  private func withCurrentScores(_ info: SeasonCardInfo) -> SeasonCardInfo {
    var info = info
    let summary = externalMetadata.seasonSummaries.first { $0.seasonNumber == info.number }
    info.scores = Self.seasonScores(tmdb: summary?.voteAverage,
                                    imdb: externalMetadata.seasonIMDb[info.number]?.rating,
                                    imdbVotes: externalMetadata.seasonIMDb[info.number]?.votes,
                                    ratings: externalMetadata.seasonRatings[info.number] ?? [])
    if let extras = seasonExtras[info.number] {
      info.details = extras.details
      info.posters = extras.posters
    }
    let own = info.details?.networks ?? []
    info.networks = own.isEmpty ? externalMetadata.productionCompanies : own
    info.episodeLines = currentEpisodeLines(info)
    info.premiere = currentPremiere(info) ?? info.premiere
    return info
  }

  /// The first episode's day as it is now: an early open has no episodes yet, and TMDB's
  /// own season day is the network's.
  private func currentPremiere(_ info: SeasonCardInfo) -> Date? {
    guard info.number > 0, !seasons.contains(where: { $0.id == info.seasonID }) else {
      return allEntries.lazy.filter { $0.season?.id == info.seasonID }
        .compactMap(\.schedule).first { $0.episodeNumber == 1 }?.airDate
    }
    return Self.announcedPremiere(officialEpisodes, season: info.number)
  }

  static func announcedPremiere(_ official: [EpisodeSchedule], season: Int) -> Date? {
    official.lazy.filter { $0.seasonNumber == season && $0.episodeNumber == 1 }
      .compactMap(\.airDate).first
  }

  private func infoSeason(for season: Season, number: Int) -> SeasonCardInfo {
    seasonCardInfo(seasonID: season.id, number: number,
                   entries: allEntries.filter { $0.season?.id == season.id }, posterWidth: 0)
  }

  /// The tab's episodes as they are now: names and dates land after an early open. An
  /// announced season has no cards of its own, so TMDB's dated episodes stand for them.
  private func currentEpisodeLines(_ info: SeasonCardInfo) -> [SeasonEpisodeLine] {
    guard info.number > 0, !seasons.contains(where: { $0.id == info.seasonID }) else {
      return seasonEpisodeLines(seasonID: info.seasonID)
    }
    return Self.announcedLines(officialEpisodes, season: info.number)
  }

  /// One line per dated episode: the grid holds a row per language, Russian first.
  static func announcedLines(_ official: [EpisodeSchedule], season: Int) -> [SeasonEpisodeLine] {
    Dictionary(grouping: official.filter { $0.seasonNumber == season }, by: \.episodeNumber)
      .sorted { $0.key < $1.key }
      .compactMap { number, rows in
        guard let date = rows.lazy.compactMap(\.airDate).first else { return nil }
        return SeasonEpisodeLine(id: number, number: number,
                                 name: KinoEpisodeGrid.preferredName(rows.compactMap(\.name), number: number),
                                 date: absoluteAirDate(date), isWatched: false, isAvailable: false)
      }
  }

  /// The season's episodes for its tab: number, name, date, ✓ — so the tab says something
  /// when TMDB has no words for the season (Sasha, 2026-11-30: the tab must always be there).
  private func seasonEpisodeLines(seasonID: Int) -> [SeasonEpisodeLine] {
    allEntries.compactMap { entry -> SeasonEpisodeLine? in
      switch entry {
      case .playable(let season, let episode, let schedule) where season.id == seasonID:
        return SeasonEpisodeLine(id: entry.id, number: episode.number,
                                 name: Self.displayTitle(episode: episode, schedule: schedule).nilIfEmpty,
                                 date: schedule?.airDate.map { Self.absoluteAirDate($0) },
                                 isWatched: episode.showsWatched, isAvailable: true)
      case .unavailable(let season, let schedule) where season.id == seasonID:
        return SeasonEpisodeLine(id: entry.id, number: schedule.episodeNumber,
                                 name: EpisodeTitle.meaningful(schedule.name, number: schedule.episodeNumber),
                                 date: schedule.airDate.map { Self.absoluteAirDate($0) },
                                 isWatched: missingIsWatched(schedule), isAvailable: false)
      default:
        return nil
      }
    }
  }

  /// The hero's synopsis was pressed: this episode's Info, on «Серия».
  private func answerEpisodeInfoRequest() {
    guard let episodeID = rail.episodeInfoRequest else { return }
    rail.episodeInfoRequest = nil
    let match = entries.first { entry in
      guard case .playable(_, let episode, _) = entry else { return false }
      return episode.id == episodeID
    }
    guard let match else { return }
    presentEpisodeInfo(entryID: match.id)
  }

  /// An episode TMDB counts and whose own row has not come: its number, and the season's first
  /// day for the first one. Nil for any other entry, and for a card that only guesses how long
  /// the season will be.
  func pendingSchedule(for entry: RailEntry) -> EpisodeSchedule? {
    guard case .placeholder(let season, let episode) = entry, episode.id < 0,
          let count = externalMetadata.seasonSummaries.first(where: { $0.seasonNumber == season.number })?.episodeCount,
          episode.number <= count else { return nil }
    return OfficialSeasons.dated([EpisodeSchedule(episodeNumber: episode.number, seasonNumber: season.number)],
                                 metadata: externalMetadata).first
  }

  /// Whether a pending episode is known to be ahead: its season has not started.
  func isPendingAhead(_ schedule: EpisodeSchedule) -> Bool {
    Self.premiereAhead(of: schedule.seasonNumber, metadata: externalMetadata) != nil
      || OfficialSeasons.startDate(ofSeason: schedule.seasonNumber, metadata: externalMetadata)
        .map { !MissingEpisodeAirState(airDate: $0).isAired } == true
  }

  /// The day of a pending episode as its card and Info say it: «Позже» only when it is known to be
  /// ahead, since an aired one has a day that has not come yet.
  func pendingState(_ schedule: EpisodeSchedule) -> MissingEpisodeAirState? {
    schedule.airDate != nil || isPendingAhead(schedule) ? MissingEpisodeAirState(airDate: schedule.airDate) : nil
  }

  /// Dense episode Info: still + synopsis + air date + rating + audio/subs/quality.
  /// Title+«2 серия» alone was rejected (Sasha, 2026-11-14).
  func presentEpisodeInfo(entryID: Int) {
    switch entry(id: entryID) {
    case .playable(let season, let episode, let schedule):
      presentEpisodeInfo(episode: episode, season: season, schedule: schedule)
    case .unavailable(let season, let schedule):
      presentEpisodeInfo(missing: schedule, season: season, entryID: entryID)
    case .placeholder(let season, let episode):
      guard let schedule = pendingSchedule(for: .placeholder(season: season, episode: episode)) else {
#if os(tvOS)
        select(entryID: entryID)
#endif
        return
      }
      presentEpisodeInfo(missing: schedule, season: season, entryID: entryID)
      episodeInfoContent?.isPending = true
      if pendingState(schedule) == nil { episodeInfoContent?.dateLabel = nil }
    default:
#if os(tvOS)
      select(entryID: entryID)
#endif
      return
    }
  }

  /// The sheet opened before TMDB's episode list came (Sasha 2026-12-07, Breaking Bad 1x03:
  /// MyShows only, no name, date, runtime or TMDB/IMDb score): it is built again from the
  /// list once it lands, keeping what already arrived after it opened.
  private func refreshEpisodeInfoFromGrid() {
    guard showsEpisodeInfo, let shown = episodeInfoContent,
          shown.isPending || (shown.tmdbScore == nil && shown.imdbScore == nil && shown.dateText == nil)
    else { return }
    // Built again whichever tab is up; the viewer stays on it.
    let selectedTab = infoTab
    presentEpisodeInfo(entryID: shown.episodeID)
    infoTab = selectedTab
    guard episodeInfoContent?.episodeID == shown.episodeID else { return }
    episodeInfoContent?.myShows = episodeInfoContent?.myShows ?? shown.myShows
    episodeInfoContent?.soap4me = episodeInfoContent?.soap4me ?? shown.soap4me
    episodeInfoContent?.siteRatings = episodeInfoContent?.siteRatings ?? shown.siteRatings
    // Frames already shown; blurred ones come again from the load (a second blur is wrong).
    if episodeInfoContent?.blursStills == false { episodeInfoContent?.addStills(shown.stills) }
  }

  /// The same sheet for an episode kino.pub does not have: TMDB's name, date, runtime,
  /// synopsis and frames, with no sound or picture to list (Sasha, 2026-11-29: there was
  /// no menu at all on these).
  private func presentEpisodeInfo(missing schedule: EpisodeSchedule, season: Season, entryID: Int) {
    let schedule = scored(Self.enrichedSchedule(schedule, from: officialEpisodes)) ?? schedule
    let seasonNumber = tabs.first { $0.id == season.id }?.first ?? schedule.seasonNumber
    episodeInfoTitle = EpisodeText(season: seasonNumber, number: schedule.episodeNumber,
                                   seasonCount: knownSeasonCount, noun: noun).formatted(.long)
    var date = isOutUndated(schedule) ? nil
      : MissingEpisodeAirState(airDate: schedule.airDate).caption(withTime: schedule.hasAirTime)
    if schedule.isSeasonFinale {
      date = [date, "MediaItem_SeasonFinale".localized].compactMap { $0 }.joined(separator: " · ")
    }
    let runtime = schedule.runtime.flatMap { $0 > 0 ? $0 * 60 : nil }
    // The episode's own frame or none: the show's key art is not this episode (Sasha 2026-12-02).
    let still = schedule.still
    let tmdbScore = schedule.voteAverage.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }
    episodeInfoContent = EpisodeInfoContent(
      episodeID: entryID,
      name: EpisodeTitle.meaningful(schedule.name, number: schedule.episodeNumber),
      numberLine: episodeInfoTitle,
      originalName: Self.originalEpisodeName(kinopub: nil, number: schedule.episodeNumber, schedule: schedule, official: officialEpisodes,
                                             shown: EpisodeTitle.meaningful(schedule.name, number: schedule.episodeNumber)),
      dateLabel: date,
      fullDate: schedule.airDate.map { day in
        let full = Self.fullAirDate(day, withTime: schedule.hasAirTime)
        return schedule.isSeasonFinale ? "\(full) · \("MediaItem_SeasonFinale".localized)" : full
      },
      airDates: Self.airDateSources(schedule),
      fullRuntime: Self.infoRuntime(runtime, progress: nil),
      durationSeconds: runtime,
      isWatched: missingIsWatched(schedule),
      stills: still.map { [$0] } ?? [],
      stillNames: Set([still, schedule.still].compactMap { $0?.lastPathComponent }),
      synopsis: schedule.overview?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
      synopsisSource: schedule.overview?.nilIfEmpty == nil ? nil : (schedule.overviewSource ?? "TMDB"),
      tmdbScore: tmdbScore,
      tmdbVotes: tmdbScore == nil ? nil : schedule.voteCount,
      playback: EpisodePlaybackBadges(),
      audioLines: [],
      subtitleNames: [],
      qualityLines: []
    )
    episodeInfoContent?.applyStoredScores(schedule)
    episodeInfoContent?.tmdbSeason = schedule.seasonNumber
    episodeInfoContent?.tmdbEpisode = schedule.episodeNumber
    episodeInfoContent?.isOut = isOut(schedule) || playsElsewhere(schedule)
    infoSeason = infoSeason(for: season, number: seasonNumber)
    infoTab = .episode
    showsEpisodeInfo = true
    loadEpisodeInfoExtras(season: schedule.seasonNumber, episode: schedule.episodeNumber, shownID: entryID)
  }

  /// The sheet's bar: «1 сезон, 3 серия» over the rail card's own date and its time chip
  /// («4 окт. · ✓ 24м»); the name in full under it, then the synopsis, the scores and
  /// badges, the frames, MyShows' comments, sound and picture (Sasha, 2026-11-29: the
  /// name did not fit the bar).
  private func presentEpisodeInfo(episode: Episode, season: Season, schedule: EpisodeSchedule?) {
    let matchedToGrid = schedule != nil
    let isOut = !Self.clocksOut(episode, schedule)
    let schedule = scored(Self.enrichedSchedule(schedule, from: officialEpisodes,
                                                fallbackSeason: KinoPubMediaMapping.seasonNumber(season),
                                                fallbackEpisode: episode.number))
    let name = Self.displayTitle(episode: episode, schedule: schedule)
    let seasonNumber = tabs.first { $0.id == season.id }?.first ?? KinoPubMediaMapping.seasonNumber(season)
    episodeInfoTitle = EpisodeText(season: seasonNumber, number: episode.number,
                                   seasonCount: knownSeasonCount, noun: noun).formatted(.long)
    let durationSeconds: Int? = {
      if episode.duration >= 60 { return episode.duration }
      if let minutes = schedule?.runtime, minutes > 0 { return minutes * 60 }
      return nil
    }()
    // The card's own picture, not TMDB's first choice of today: our worker keeps the still it
    // took first, and the sheet opened on another one than the card that was pressed.
    let still = stillURL(episode: episode, schedule: schedule, seasonNumber: season.number)
    // Settings › Spoilers, for an episode not started yet: no synopsis, no name, a blurred frame.
    let synopsis = EpisodeSpoilers.hidesDescription(of: episode) ? nil : schedule?.overview?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .nilIfEmpty
    let tmdbScore = schedule?.voteAverage.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }
    let hidesName = EpisodeSpoilers.hidesTitle(of: episode)
    let blursStill = EpisodeSpoilers.blursStill(of: episode)
    episodeInfoContent = EpisodeInfoContent(
      episodeID: episode.id,
      name: hidesName ? nil : name.nilIfEmpty,
      numberLine: episodeInfoTitle,
      originalName: hidesName ? nil : Self.originalEpisodeName(kinopub: episode.title, number: episode.number, schedule: schedule,
                                                               official: officialEpisodes, shown: name.nilIfEmpty),
      dateLabel: Self.dateLabel(episode: episode, schedule: schedule,
                                isSeasonFinale: schedule?.isSeasonFinale == true),
      fullDate: schedule?.airDate.map { date in
        let full = Self.fullAirDate(date, withTime: schedule?.hasAirTime == true)
        return schedule?.isSeasonFinale == true ? "\(full) · \("MediaItem_SeasonFinale".localized)" : full
      },
      airDates: schedule.map(Self.airDateSources) ?? [],
      fullRuntime: Self.infoRuntime(durationSeconds, progress: episode.watchProgress.resumeFraction),
      durationSeconds: durationSeconds,
      isWatched: episode.showsWatched,
      stills: still.map { [blursStill ? EpisodeSpoilers.blurred($0) : $0] } ?? [],
      stillNames: Set([still].compactMap { $0?.lastPathComponent }),
      cardStillFile: still.flatMap(Artwork.servedFile(of:)),
      kinopubStillFile: URL(string: episode.thumbnail).map(StillImage.workerFileName(of:)),
      kinopubStill: episode.thumbnail.isEmpty ? nil
        : URL(string: blursStill ? EpisodeSpoilers.blurred(episode.thumbnail) : episode.thumbnail),
      synopsis: synopsis,
      synopsisSource: synopsis == nil ? nil : (schedule?.overviewSource ?? "TMDB"),
      tmdbScore: tmdbScore,
      tmdbVotes: tmdbScore == nil ? nil : schedule?.voteCount,
      playback: EpisodePlaybackBadges(episode: filled(episode, in: season)),
      audioLines: Self.audioLines(for: episode),
      subtitleNames: Self.subtitleNames(for: episode),
      qualityLines: Self.qualityLines(for: episode)
    )
    episodeInfoContent?.applyStoredScores(schedule)
    episodeInfoContent?.blursStills = blursStill
    episodeInfoContent?.isOut = isOut
    let tmdbSeason = schedule?.seasonNumber ?? KinoPubMediaMapping.seasonNumber(season)
    let tmdbEpisode = schedule?.episodeNumber ?? episode.number
    if matchedToGrid {
      episodeInfoContent?.tmdbSeason = tmdbSeason
      episodeInfoContent?.tmdbEpisode = tmdbEpisode
    }
    infoSeason = infoSeason(for: season, number: seasonNumber)
    infoTab = .episode
    showsEpisodeInfo = true
    loadEpisodeInfoExtras(season: tmdbSeason, episode: tmdbEpisode, shownID: episode.id)
  }

  /// MyShows and TMDB's frames answer after the sheet is up; each joins it when it does.
  private func loadEpisodeInfoExtras(season tmdbSeason: Int, episode tmdbEpisode: Int, shownID: Int) {
    if let myShowsEpisode {
      Task { @MainActor in
        let info = await myShowsEpisode(tmdbSeason, tmdbEpisode)
        guard let info, showsEpisodeInfo, episodeInfoContent?.episodeID == shownID else {
          Logger.app.info("episode Info MyShows s\(tmdbSeason)e\(tmdbEpisode) dropped: info=\(info != nil) shown=\(showsEpisodeInfo) same=\(episodeInfoContent?.episodeID == shownID)")
          return
        }
        episodeInfoContent?.myShows = info
      }
    }
    if let soap4meEpisode {
      Task { @MainActor in
        guard let info = await soap4meEpisode(tmdbSeason, tmdbEpisode),
              showsEpisodeInfo, episodeInfoContent?.episodeID == shownID else { return }
        episodeInfoContent?.soap4me = info
      }
    }
    if let episodeSiteRatings {
      Task { @MainActor in
        guard let ratings = await episodeSiteRatings(tmdbSeason, tmdbEpisode),
              showsEpisodeInfo, episodeInfoContent?.episodeID == shownID else { return }
        episodeInfoContent?.siteRatings = ratings
      }
    }
    if let episodeStills {
      Task { @MainActor in
        let frames = await episodeStills(tmdbSeason, tmdbEpisode)
        guard !frames.isEmpty, showsEpisodeInfo, episodeInfoContent?.episodeID == shownID else { return }
        episodeInfoContent?.addStills(frames)
      }
    }
  }

  /// The episode's name in the original, small after «1 сезон, 6 серия» (Sasha,
  /// 2026-11-29): the official grid's English row, else kino.pub's «Русское / Original».
  /// Nil when it is the name already shown, or the app is in English.
  static func originalEpisodeName(kinopub: String?, number: Int, schedule: EpisodeSchedule?,
                                  official: [EpisodeSchedule], shown: String?) -> String? {
    guard MediaLanguage.current != .en else { return nil }
    var candidates: [String] = []
    if let schedule {
      // The grid holds a row per language for one episode, Russian first.
      let rows = official.filter {
        $0.seasonNumber == schedule.seasonNumber && $0.episodeNumber == schedule.episodeNumber
      }
      candidates += rows.compactMap { EpisodeTitle.meaningful($0.name, number: $0.episodeNumber) }.reversed()
    }
    if let international = EpisodeTitle.localized(kinopub, number: number, language: .en) {
      candidates.insert(international, at: 0)
    }
    let shownKey = shown?.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    return candidates.first { name in
      let key = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      return key != shownKey && name.unicodeScalars.contains { $0.properties.isAlphabetic && $0.isASCII }
    }
  }

  /// Prefer the full TMDB row (overview / votes) when the rail schedule lost them.
  /// When the rail had no schedule (unmatched extra), still look up by season+number.
  static func enrichedSchedule(_ schedule: EpisodeSchedule?,
                               from official: [EpisodeSchedule],
                               fallbackSeason: Int? = nil,
                               fallbackEpisode: Int? = nil) -> EpisodeSchedule? {
    let seed = schedule ?? {
      guard let fallbackEpisode else { return nil as EpisodeSchedule? }
      if let fallbackSeason {
        return official.first {
          $0.seasonNumber == fallbackSeason && $0.episodeNumber == fallbackEpisode
        }
      }
      let matches = official.filter { $0.episodeNumber == fallbackEpisode }
      return matches.count == 1 ? matches[0] : nil
    }()
    guard let seed else { return nil }
    let matching = official.lazy.filter {
      $0.seasonNumber == seed.seasonNumber && $0.episodeNumber == seed.episodeNumber
    }
    guard let full = matching.first else { return seed }
    var merged = seed
    if merged.overview?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        || merged.overviewSource == "IMDb" {
      // The viewer's language first; TMDB often has only the English synopsis of a new
      // episode for days (Sasha 2026-12-02), and English beats an empty sheet.
      // IMDb's plot is the last rung: any other source's synopsis (TMDB's English row) first.
      let written = matching.filter {
        $0.overview?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
      }
      if let row = written.first(where: { $0.overviewSource != "IMDb" }) ?? written.first {
        merged.overview = row.overview
        merged.overviewSource = row.overviewSource
      }
    }
    if merged.still == nil { merged.still = full.still }
    if merged.airDate == nil { merged.airDate = full.airDate }
    if full.hasAirTime, !merged.hasAirTime, let air = full.airDate {
      merged.airDate = air
      merged.hasAirTime = true
    }
    if merged.airDates.isEmpty { merged.airDates = full.airDates }
    if merged.voteAverage == nil { merged.voteAverage = full.voteAverage }
    if merged.voteCount == nil { merged.voteCount = full.voteCount }
    if merged.imdbRating == nil {
      merged.imdbRating = full.imdbRating
      merged.imdbVotes = full.imdbVotes
    }
    if merged.soapRating == nil {
      merged.soapRating = full.soapRating
      merged.soapVotes = full.soapVotes
    }
    if merged.soapComments == nil { merged.soapComments = full.soapComments }
    if merged.tvmazeRating == nil { merged.tvmazeRating = full.tvmazeRating }
    if merged.serviceScores.isEmpty { merged.serviceScores = full.serviceScores }
    if merged.runtime == nil { merged.runtime = full.runtime }
    if full.isSeasonFinale { merged.isSeasonFinale = true }
    merged.name = EpisodeTitle.meaningful(schedule?.name, number: full.episodeNumber)
      ?? KinoEpisodeGrid.preferredName(matching.compactMap(\.name), number: full.episodeNumber)
    return merged
  }

  private static func audioLines(for episode: Episode) -> [String] {
    let tracks = AudioTracks.catalog(episode.audios)
    return AudioTracks.languageGroups(for: tracks).map { group in
      let detail = group.detailLines.joined(separator: ", ")
      return detail.isEmpty ? group.name : "\(group.name): \(detail)"
    }
  }

  private static func subtitleNames(for episode: Episode) -> [String] {
    SubtitleTracks.languageGroups(for: SubtitleTracks.catalog(episode.subtitles)).map(\.name)
  }

  private static func qualityLines(for episode: Episode) -> [String] {
    let files = episode.files.dedupedByQuality
    var lines: [String] = []
    var seen = Set<String>()
    let maxH = files.map(\.downloadRank).max() ?? 0
    if maxH >= 2160 { lines.append("4K") }
    else if maxH >= 720 { lines.append("HD") }
    else if maxH > 0 { lines.append("SD") }
    let mentionsHDR = files.contains {
      $0.codec.localizedCaseInsensitiveContains("hdr")
        || $0.quality.localizedCaseInsensitiveContains("hdr")
    }
    if mentionsHDR { lines.append("HDR") }
    for file in files {
      var parts: [String] = []
      let label = file.honestQualityLabel
      if !label.isEmpty { parts.append(label) }
      if file.w > 0, file.h > 0 { parts.append("\(file.w)×\(file.h)") }
      if !file.codec.isEmpty { parts.append(file.codec.uppercased()) }
      let line = parts.joined(separator: " · ")
      guard !line.isEmpty, seen.insert(line).inserted else { continue }
      lines.append(line)
    }
    return lines
  }

  // MARK: - Episode rail

#if os(tvOS)
  /// The season tabs and the episodes, as one TVUIKit controller (`TVSeasonRail`). The
  /// episodes are the **same component** as Continue Watching — the system's wide
  /// media-item cell on Home's still row — because it is literally the same tile in the
  /// product ("keep watching this episode" and "here are the episodes").
  ///
  /// Everything the SwiftUI strip drew by hand is a property on the configuration or a
  /// case of `TVUIKitMediaItemStatus` — progress, watched, unaired, announced-with-a-date
  /// — which is why the five states were modelled there in the first place.
  private var seasonRail: some View {
    let entries = entries
    let tabs = tabs
    let railItems = tvRailItems(entries, tabs: tabs)
    let cardSeason = { (id: Int) in seasons.first { Self.seasonCardItemID($0.id) == id } }
    return TVSeasonRail(
      id: "episodes",
      title: Self.stripTitle(tabs: tabs, metadata: externalMetadata, noun: noun),
      count: stripCount,
      tabs: tabs.map { tab in
        TVSeasonTab(id: tab.id, label: tab.label, selectedLabel: tab.selectedLabel,
                    symbol: tab.status.symbol,
                    detail: tab.status == .soon ? tab.premiereDateLabel : nil,
                    isAvailable: tab.status != .soon, accessibilityLabel: tab.spokenLabel(noun))
      },
      items: railItems.items,
      tabOfItem: railItems.tabOfItem,
      entryByTab: tvEntryByTab(entries),
      openingItemID: tvOpeningItemID(entries),
      contentInset: TVHIGGrid.sideInset,
      // Home's still row, size and all (Sasha, 2026-10-04).
      columns: MainView.stillColumns,
      onSelect: { id in
        // Select on a season's card folds or opens its episodes (Sasha, 2026-11-10).
        if let season = cardSeason(id) { toggleCollapsed(season.id) } else { select(entryID: id) }
      },
      onTitleSelect: onOpenAll,
      onTabSelected: { id in
        // Only a season kino.pub has can be asked about: there is no schedule to fetch
        // for a number it does not carry.
        if seasons.contains(where: { $0.id == id }) {
          hydrate(around: id)
        }
      },
      onItemDisplayed: { id in
        noteDisplayed(entryID: id)
      },
      contextMenuProvider: { id in
        if let season = cardSeason(id) { return seasonContextEntries(season, entries: entries) }
        return episodeMenu(id, entries: entries)
      },
      tabMenuProvider: { id in
        // The season card's own menu; only a season kino.pub has gets one.
        guard let season = seasons.first(where: { $0.id == id }) else { return [] }
        return seasonContextEntries(season, entries: entries)
      }
    )
    .onAppear {
      let seed = selectedTabID
        ?? Self.preferredOpeningTabID(seasons: seasons)
        ?? seasons.first?.id
      if let seed { hydrate(around: seed) }
    }
  }

  private func episodeMenu(_ id: Int, entries: [RailEntry]) -> [MediaCardContextEntry] {
    guard let entry = entries.first(where: { $0.id == id }) else { return [] }
    let own = seasonSection(of: entry, entries: entries)
    if case .playable(let season, let episode, let schedule) = entry, !Self.clocksOut(episode, schedule) {
      return contextEntries(for: episode, season: season) + own
    }
    return waitingContextEntries(for: entry) + own
  }

  /// What «Все серии» opens: the rail's own episodes, all in sight.
  private var episodesPage: some View {
    let entries = entries
    let tabs = tabs
    return TVPage(
      sections: [
        .masthead(id: "all-episodes-header",
                  TVPageMasthead(style: .collection, eyebrow: seriesTitle,
                                 title: Self.stripTitle(tabs: tabs, metadata: externalMetadata, noun: noun),
                                 count: stripCount)),
        .media(id: "all-episodes", columns: MainView.stillColumns, items: tvRailItems(entries, tabs: tabs).items)
      ],
      accessibilityID: "piratic.page.allEpisodes",
      onSelect: { _, item in
        if case .media(let still) = item { select(entryID: still.id) }
      },
      mediaMenuProvider: { episodeMenu($0, entries: entries) },
      prefersFirstPosterFocus: true
    )
  }

  /// A folded season keeps only its card: its tab, and an opening inside it, land there.
  private func tvEntryByTab(_ entries: [RailEntry]) -> [Int: Int] {
    var result = Self.entryByTab(entries)
    for id in rail.collapsedSeasonIDs where result[id] != nil && showsSeasonCards {
      result[id] = Self.seasonCardItemID(id)
    }
    return result
  }

  private func tvOpeningItemID(_ entries: [RailEntry]) -> Int? {
    guard let opening = openingEntry(in: entries) else { return nil }
    if showsSeasonCards, let season = opening.season, rail.collapsedSeasonIDs.contains(season.id) {
      return Self.seasonCardItemID(season.id)
    }
    return opening.id
  }

  /// The season's own actions in its episodes' menus, where an announced season leaves the
  /// one that is out without a card (`showsSeasonCards`): the pills have no menu on tvOS.
  private func seasonSection(of entry: RailEntry, entries: [RailEntry]) -> [MediaCardContextEntry] {
    guard seasons.count > 1, !showsSeasonCards, let season = entry.season else { return [] }
    let number = tabs.first { $0.id == season.id }?.first ?? KinoPubMediaMapping.seasonNumber(season)
    let actions = seasonContextEntries(season, entries: entries).compactMap { entry -> MediaCardContextAction? in
      if case .action(let action) = entry { return action }
      return nil
    }
    return [.section(id: "season", title: SeasonText(number).formatted(.long), actions: actions)]
  }

  /// The season card's menu on tvOS: the iOS / macOS card's, less what tvOS has no place
  /// for yet (the image browser, links out of the app).
  private func seasonContextEntries(_ season: Season, entries: [RailEntry]) -> [MediaCardContextEntry] {
    let number = tabs.first { $0.id == season.id }?.first ?? KinoPubMediaMapping.seasonNumber(season)
    var result: [MediaCardContextEntry] = []
    let info = seasonCardInfo(seasonID: season.id, number: number,
                              entries: entries.filter { $0.season?.id == season.id }, posterWidth: 0)
    result.append(.action(.init(id: "season.details", title: "Season Details".localized,
                                systemImage: "info.circle") { [self] in
      presentSeasonInfo(info)
    }))
    if showsSeasonCards {
      let collapsed = rail.collapsedSeasonIDs.contains(season.id)
      result.append(.action(.init(id: "season.fold",
                                  title: (collapsed ? "Expand Episodes" : "Collapse Episodes").localized(noun),
                                  systemImage: collapsed ? "rectangle.expand.vertical"
                                    : "rectangle.compress.vertical") { [self] in
        toggleCollapsed(season.id)
      }))
    }
    if let mark = pageSeasonMark(season) {
      result.append(.action(.init(id: "season.watched",
                                  title: (mark.isWatched ? "Menu_MarkUnwatched" : "MediaAction_MarkWatchedMenu").localized,
                                  systemImage: mark.isWatched ? MediaCardContextMenus.unwatchedGlyph : "checkmark",
                                  handler: mark.toggle)))
    }
    if let rate = rateEntry(seasonRatingTarget(info)) { result.append(rate) }
    if FeatureFlags.downloadsEnabled, let onDownloadSeason, !Self.isGapSeason(season.id),
       AppContext.shared.downloadsCenter.lacksSome(of: season.episodes, itemID: itemID, season: season.number) {
      result.append(.action(.init(id: "season.download", title: "Download Season".localized,
                                  systemImage: "arrow.down.circle") {
        onDownloadSeason(season)
      }))
    }
    return result
  }

  /// The episodes in media-item terms, with a season's portrait card in front of each
  /// season's run when the show has more than one out (Sasha, 2026-11-09). The card sits under
  /// its season's tab, so it steps back with the season and picking the tab shows it.
  private func tvRailItems(_ entries: [RailEntry],
                           tabs: [SeasonTab]) -> (items: [TVUIKitMediaItem], tabOfItem: [Int: Int]) {
    var items: [TVUIKitMediaItem] = []
    var tabOfItem: [Int: Int] = [:]
    let numbers = Dictionary(tabs.map { ($0.id, $0.first) }, uniquingKeysWith: { first, _ in first })
    // Home's still row at the page's width: the card is as tall as a still, 2:3 across.
    let still = TVHIGGrid.resolve(columns: MainView.stillColumns,
                                  contentWidth: railWidth - TVHIGGrid.sideInset * 2).cardWidth
    let posterWidth = still / CardAspect.landscape.ratio * CardAspect.poster.ratio
    let showsCards = showsSeasonCards
    var opened = Set<Int>()
    for entry in entries {
      if showsCards, let season = entry.season, opened.insert(season.id).inserted {
        let number = numbers[season.id] ?? KinoPubMediaMapping.seasonNumber(season)
        let info = seasonCardInfo(seasonID: season.id, number: number,
                                  entries: entries.filter { $0.season?.id == season.id },
                                  posterWidth: posterWidth)
        let id = Self.seasonCardItemID(season.id)
        items.append(TVUIKitMediaItem(id: id, seasonCard: .init(
          posterURL: info.posterURL,
          fallbackPosterURL: info.fallbackPosterURL,
          captions: [info.years.map { "\(info.title) · \($0)" }, info.title].compactMap { $0 },
          chips: [info.episodes, info.episodesShort].compactMap { $0 })))
        tabOfItem[id] = season.id
      }
      // A folded season is its card alone.
      if showsCards, let season = entry.season, rail.collapsedSeasonIDs.contains(season.id) { continue }
      items.append(railItem(for: entry))
      if tabOfItem[entry.id] == nil { tabOfItem[entry.id] = entry.tabID }
    }
    return (items, tabOfItem)
  }

  /// Below every rail entry's id (`RailEntry.id`), so a card never shares one.
  private static func seasonCardItemID(_ seasonID: Int) -> Int { -(3_000_000_000 + seasonID) }

  /// Where picking a tab takes the rail: the season's first unfinished aired episode, else
  /// its first entry — a trailing card stands for itself.
  private static func entryByTab(_ entries: [RailEntry]) -> [Int: Int] {
    var result: [Int: Int] = [:]
    for entry in entries where result[entry.tabID] == nil {
      let inTab = entries.filter { $0.tabID == entry.tabID }
      let unseen = inTab.first {
        guard case .playable(_, let episode, let schedule) = $0 else { return false }
        return !episode.isWatched && !Self.clocksOut(episode, schedule)
      }
      result[entry.tabID] = (unseen ?? entry).id
    }
    return result
  }

  /// One rail entry in media-item terms. The status carries what used to be an opacity
  /// and a bespoke card: an unaired episode is `.upcoming` with its date in the badge,
  /// not a dimmed copy of a playable one.
  ///
  /// The caption is `7. "Episode Name"` — same `EpisodeText.listItem` / `.episodeTile`
  /// ruleset as iPhone, macOS, and future/unavailable tiles. The season is already named
  /// by the tab above; the air date lives in the badge rather than under the artwork.
  private func railItem(for entry: RailEntry) -> TVUIKitMediaItem {
    switch entry {
    case .playable(let season, let episode, let schedule):
      let schedule = railSchedule(schedule, for: episode, in: season)
      let card = card(for: episode, in: season, schedule: schedule)
      let base = TVUIKitMediaItem(card: card)
      let title = EpisodeSpoilers.hidesTitle(of: episode)
        ? "" : Self.displayTitle(episode: episode, schedule: schedule)
      let isFinale = schedule?.isSeasonFinale == true
      let finaleMark = isFinale ? "MediaItem_SeasonFinale".localized : nil
      // One line: «7. Name» / «7 серия». Do not park the number in secondaryText —
      // it does not render on these cells (TVUIKitCardText).
      var caption = EpisodeText(season: nil, number: episode.number,
                                name: title.isEmpty ? nil : title, noun: noun)
        .text(for: .episodeTile)
      if let finaleMark {
        caption = "\(caption) · \(finaleMark)"
      }
      let status = Self.tileStatus(base: base.status, episode: episode, schedule: schedule)
      let playable = !Self.clocksOut(episode, schedule)
      let unique = uniqueStillURL(episode: episode, schedule: schedule, seasonNumber: season.number)
      // Raw staticpop is a last-rung ladder only; the worker URL already carries `src=`
      // when the payload has a catalogue thumb, so this rarely fires.
      let kinopub = episode.thumbnail.isEmpty ? nil : URL(string: episode.thumbnail)
      // Finale is a corner badge when premiere / date is not already occupying it.
      let statusOwnsBadge: Bool = {
        switch status {
        case .premiere, .upcoming, .unavailable: return true
        case .ready, .inProgress, .watched: return false
        }
      }()
      let finaleBadge = isFinale && !statusOwnsBadge
        ? "MediaItem_SeasonFinale".localized : nil
      // Primary art is unique still only — never series backdrop (that skipped the
      // plate → backdrop → unique ladder, Sasha 2026-11-14). Settings › Spoilers
      // marks both rungs the same way the player's Episodes tab does.
      let marked = EpisodeSpoilers.markedStills(of: episode, unique: unique, kinopub: kinopub)
      return .episodeRail(
        id: entry.id,
        uniqueStill: marked.primary,
        kinopubStill: marked.fallback,
        backdrop: seriesBackdropURLs.first,
        fallbackBackdrop: seriesBackdropURLs.dropFirst().first,
        caption: caption,
        status: status,
        timeLabel: base.timeLabel,
        badgeText: base.badgeText ?? finaleBadge,
        focusGlyph: playable ? .play : waitingGlyph(for: entry))

    case .unavailable(_, let schedule):
      // An episode kino.pub has not uploaded must not read differently from one it has —
      // only the corner says so: its date while it is still ahead («Позже» with none).
      // Once it has aired there is no lock (Sasha, 2026-12-26): Кинопаб is one source of
      // several, and the press plays it from another or opens «Где смотреть».
      let status: TVUIKitMediaItemStatus = MissingEpisodeAirState(airDate: schedule.airDate)
        .badgeText.map { .upcoming($0) } ?? .ready
      // Same factory as a playable episode and the player's Episodes tab: unique still,
      // series backdrop as the last rung — never as the primary (that skipped the empty
      // plate, Sasha 2026-11-14).
      return .episodeRail(
        id: entry.id,
        uniqueStill: schedule.still,
        kinopubStill: nil,
        backdrop: seriesBackdropURLs.first,
        fallbackBackdrop: seriesBackdropURLs.dropFirst().first,
        caption: [EpisodeText(season: nil, number: schedule.episodeNumber,
                              name: schedule.name, noun: noun)
                    .text(for: .episodeTile),
                  schedule.isSeasonFinale ? "MediaItem_SeasonFinale".localized : nil]
          .compactMap { $0 }.joined(separator: " · "),
        status: status,
        timeLabel: schedule.runtime.flatMap {
          (1...1_000).contains($0) ? RuntimeText(seconds: $0 * 60).text(for: .timeBadge) : nil
        },
        focusGlyph: waitingGlyph(for: entry))

    case .missingSeasons(let from, let to, let episodes, _, _):
      // Same strings `MissingSeasonsCard` prints on the other platforms — the tile
      // changed, the words must not.
      var caption = String(format: "MediaItem_SeasonsRange".localized, from, to)
      if let episodes {
        caption += " · \(episodes) \("MediaItem_EpisodesShort".localized(noun))"
      }
      return TVUIKitMediaItem(id: entry.id,
                              tint: TVUIKitTileArtwork.tint(for: "seasons-\(from)"),
                              symbol: "rectangle.stack",
                              caption: caption,
                              status: .unavailable)

    case .placeholder(_, let episode):
      // Exact-geometry skeleton: focusable so L/R never dead-ends while the season loads.
      // No tint: the tile draws an episode's empty plate itself (KP-23).
      return TVUIKitMediaItem(id: entry.id,
                              symbol: "play.rectangle.on.rectangle",
                              caption: EpisodeText(season: nil, number: episode.number, noun: noun).formatted(.short),
                              status: .ready)
    }
  }

  /// Enter on a rail entry. Only a playable, aired episode opens the player; everything
  /// else says why it cannot be watched, which is the same contract the dimmed-but-
  /// focusable SwiftUI card had — a non-focusable tile would wall off the rail's tail.
  private func select(entryID: Int) {
    guard let entry = entries.first(where: { $0.id == entryID }) else { return }
    switch entry {
    case .playable(let season, let episode, let schedule) where !Self.clocksOut(episode, schedule):
      // A UIKit cell cannot host a `PlayerLink`: the environment hook the other TVUIKit
      // rails push through carries the identical route.
      mediaNavigation?(linkProvider.player(for: filled(episode, in: season)))
    case .playable(_, _, let schedule):
      pressWaiting(entry, message: Self.unavailableMessage(date: schedule?.airDate,
                                                            withTime: schedule?.hasAirTime == true),
                   systemImage: "clock")
    case .unavailable(_, let schedule):
      let message = MissingEpisodeAirState(airDate: schedule.airDate).message(withTime: schedule.hasAirTime)
      pressWaiting(entry, message: message?.text, systemImage: message?.systemImage ?? "clock")
    case .placeholder(let season, _):
      hydrate(around: season.id)
    case .missingSeasons:
      break
    }
  }

#else
  /// One cell of the iOS / macOS rail: an episode (or trailing card), or the season's own
  /// card that opens its run of episodes.
  private enum RailCell: Identifiable {
    case season(SeasonCardInfo)
    case entry(RailEntry)

    var anchor: String {
      switch self {
      case .season(let info): return SeasonsRailView.seasonAnchor(info.seasonID)
      case .entry(let entry): return SeasonsRailView.episodeAnchor(entry.id)
      }
    }

    var id: String { anchor }
  }

  /// The rail with a portrait season card in front of each season's episodes — only for a
  /// show with more than one season out (Sasha, 2026-11-09; `showsSeasonCards`). The episode cards keep their
  /// width: the card is extra, so the trailers rail below still lines up with them.
  private func railCells(_ entries: [RailEntry]) -> [RailCell] {
    guard showsSeasonCards else { return entries.map(RailCell.entry) }
    let numbers = Dictionary(tabs.map { ($0.id, $0.first) }, uniquingKeysWith: { first, _ in first })
    var cells: [RailCell] = []
    var opened = Set<Int>()
    for entry in entries {
      if let season = entry.season, opened.insert(season.id).inserted {
        let number = numbers[season.id] ?? KinoPubMediaMapping.seasonNumber(season)
        let inSeason = entries.filter { $0.season?.id == season.id }
        cells.append(.season(seasonCardInfo(seasonID: season.id, number: number, entries: inSeason,
                                            posterWidth: seasonCardWidth)))
      }
      if let season = entry.season, rail.collapsedSeasonIDs.contains(season.id) { continue }
      cells.append(.entry(entry))
    }
    return cells
  }

  /// An episode card with nothing in it, only to take an episode card's height: the caption
  /// always reserves the same lines (`MediaCardView.reservedCaptionLines`).
  private static var captionTemplate: MediaCard {
    var card = MediaCard(unavailableEpisodeID: -1, number: 1, title: nil, episodeLabel: nil,
                         dateLabel: nil, stillURL: nil)
    if showsLargeCards { card.episodeCaption = .blank }
    return card
  }

  /// The season card is as tall as an episode's still and a poster's 2:3 across.
  var seasonCardWidth: CGFloat {
    (stillHeight * CardAspect.poster.ratio).rounded()
  }

  private var episodeRail: some View {
    let entries = entries
    let cells = railCells(entries)
    return ScrollView(.horizontal, showsIndicators: false) {
      // Same lazy landscape strip as `MediaPosterShelf`: width from `ShelfMetrics`,
      // vertical room for the focus lift, nothing bespoke about the cards.
      LazyHStack(alignment: .top, spacing: metrics.gutter) {
        ForEach(cells) { cell in
          switch cell {
          case .season(let info):
            ZStack(alignment: .topLeading) {
              // As tall as an episode card, caption and all, though the card itself has
              // no words: the lazy row takes its height from the first card it lays out,
              // and a still-high season card there cut every episode's caption off
              // (Sasha, 2026-11-10).
              MediaCardView(card: Self.captionTemplate, caption: .always)
                .frame(width: cardWidth)
                .frame(width: seasonCardWidth, alignment: .leading)
                .hidden()
                .accessibilityHidden(true)
              SeasonRailCard(info: info, posterHeight: stillHeight,
                             cornerRadius: Self.seasonCardCornerRadius(stillRadius: Metrics.cardCornerRadius),
                             isCollapsed: rail.collapsedSeasonIDs.contains(info.seasonID),
                             onToggle: { toggleCollapsed(info.seasonID) })
                .keyboardFocusCard(Self.seasonAnchor(info.seasonID),
                                   look: .ring,
                                   shape: RoundedRectangle(
                                     cornerRadius: Self.seasonCardCornerRadius(stillRadius: Metrics.cardCornerRadius),
                                     style: .continuous)) {
                  toggleCollapsed(info.seasonID)
                }
                .contextMenu { DeferredMenuContent {
                  if let season = seasons.first(where: { $0.id == info.seasonID }) {
                    seasonMenu(season: season, number: info.number)
                  }
                }}
            }
              .frame(width: seasonCardWidth)
              .id(cell.anchor)
          case .entry(let entry):
            railCard(for: entry)
              .frame(width: cardWidth)
              .buttonStyle(MediaCardButtonStyle())
              .id(cell.anchor)
          }
        }
        if Self.keepsTrailingRoom(in: seasons, officialCounts: officialEpisodeCounts,
                                  awaitsEpisodeGrid: awaitsEpisodeGrid) {
          // Room for the episodes the grid is about to add (see `awaitsEpisodeGrid`).
          Color.clear
            .frame(width: max(0, railWidth - cardWidth), height: 1)
            .accessibilityHidden(true)
        }
      }
      .scrollTargetLayout()
      .opacity(pendingLanding == nil ? 1 : 0)
      .padding(.vertical, Metrics.landscapeFocusPadding)
      .environment(\.mediaCardTitleFont, TypeScale.episodeCardTitle)
    }
    .keyboardFocusRail()
    .horizontalPagingArrows(position: $railPosition,
                            artwork: (top: Metrics.landscapeFocusPadding, height: stillHeight))
    // Content margins, not padding: `scrollTo(anchor: .leading)` would otherwise park
    // the first episode of a season under the page inset instead of beside it.
    .pageContentMargins(fallback: pageInset)
    .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
    .scrollPosition($railPosition, anchor: .leading)
    .modifier(ContextMenuLiftRoom())
    .onScrollReading(for: RailScrollEvent.self) { geometry in
      let ready = geometry.contentInsets.leading > 0 || geometry.contentInsets.trailing > 0
      railVisibility.note(RailScrollReading(geometry), hasFinalInsets: ready) {
        standingAnchor(in: cells, reading: $0)
      }
      return RailScrollEvent(hasFinalInsets: ready, growths: railVisibility.growths,
                             leading: leadingByHand(in: cells))
    } action: { old, new in
      if new.hasFinalInsets { applyPendingLanding() }
      if let leading = new.leading, leading != old.leading { adoptLeading(leading, in: entries) }
      // A jump to an episode near the end of what was built stopped at the rail's end:
      // the opening S2E5 with only S2E1–E6 there yet, the strip on «1 сезон» and the
      // season dimmed (Sasha, 2026-12-02). Once the TMDB schedule adds the episodes after
      // it, the rail can put that card on the page margin — so it does, unless someone
      // has scrolled the rail since, or the card was in view all along: then the rail stays
      // as it stood (Sasha, 2026-12-23).
      guard new.growths != old.growths, let landing = railVisibility.landing else { return }
      guard !isScrollingFromTab else {
        railVisibility.grewDuringJump = true
        return
      }
      let standing = railVisibility.standingBeforeGrowth
      if let standing { stand(on: standing) }
      scrollRail(to: standing ?? landing, animated: false)
    }
    // A new row whose insets were real from its first layout: nothing changes above.
    .task(id: pendingLanding) {
      if railVisibility.hasFinalInsets { applyPendingLanding() }
    }
    .onScrollPhaseChange { _, phase in
      // Scrolled by hand (a swipe, the paging arrows): the visibility picks the season
      // from here on. A pill's own animated scroll keeps its landing.
      guard phase != .idle, !isScrollingFromTab else {
        // The last reading may have come before the phase did.
        if phase == .idle, let leading = leadingByHand(in: cells) { adoptLeading(leading, in: entries) }
        return
      }
      railVisibility.landing = nil
      // A finger resting on the rail (`.tracking`) has not moved it; a swipe, its glide
      // and the paging arrows' animated scroll have. The opening placement runs with
      // animations off and a pill's jump is excluded above.
      if phase != .tracking { markRailMovedByUser() }
    }
    .id(rowGeneration)
    .onChange(of: cells.first?.anchor) { old, new in
      rebuildRowIfSeasonCardsCameFirst(old: old, new: new)
    }
  }

  /// The first card on the page, when it is for the viewer's scrolling to say. Not during a
  /// pill's jump: hydrating a passed season would build every season between here and the
  /// target, and adopting its tab would step the selection. And not where a jump put the
  /// rail and nobody has scrolled it since: the card it went to is the leading one, even
  /// when the rail ran out of room before it reached the margin.
  private func leadingByHand(in cells: [RailCell]) -> String? {
    guard railVisibility.hasFinalInsets, pendingLanding == nil, !isScrollingFromTab,
          railVisibility.landing == nil, let scroll = railVisibility.scroll else { return nil }
    return scroll.leadingCell(cellSpans(cells)).map { cells[$0].anchor }
  }

  private func adoptLeading(_ anchor: String, in entries: [RailEntry]) {
    guard let entry = Self.entry(at: anchor, in: entries) else { return }
    // Observable writes notify even when the value is the same.
    if rail.leadingEntryID != entry.id { rail.leadingEntryID = entry.id }
    if rail.leadingAnchor != anchor { rail.leadingAnchor = anchor }
    if let season = entry.season {
      hydrate(around: season.id)
    }
    guard entry.tabID != selectedTabID else { return }
    selectedTabID = entry.tabID
  }

  /// A season card stands for its season's first entry.
  private static func entry(at anchor: String, in entries: [RailEntry]) -> RailEntry? {
    entries.first { $0.season.map { seasonAnchor($0.id) } == anchor || episodeAnchor($0.id) == anchor }
  }

  /// What is in view as a pill is pressed. Another pill's jump still in flight passes seasons
  /// that are not where it goes: recording those would make the next hop look like a short
  /// one, so they count only once its own season is in front.
  private func noteVisibleAnchors() {
    guard let scroll = railVisibility.scroll else { return }
    let shown = entries
    let cells = railCells(shown)
    let spans = cellSpans(cells)
    guard let leading = scroll.leadingCell(spans) else { return }
    if isScrollingFromTab, Self.entry(at: cells[leading].anchor, in: shown)?.tabID != selectedTabID { return }
    railVisibility.anchors = Set(scroll.visibleCells(spans).map { cells[$0].anchor })
  }

  private func cellSpans(_ cells: [RailCell]) -> [ClosedRange<CGFloat>] {
    Self.cellSpans(cells, cardWidth: cardWidth, seasonCardWidth: seasonCardWidth, spacing: metrics.gutter)
  }

  /// The card at the margin becomes the one the rail holds, here and when the page is drawn
  /// again.
  private func stand(on anchor: String) {
    railVisibility.landing = anchor
    rail.leadingAnchor = anchor
  }

  private func standingAnchor(in cells: [RailCell], reading: RailScrollReading) -> String? {
    guard railVisibility.hasFinalInsets, pendingLanding == nil, !isScrollingFromTab,
          reading.isPinnedAtEnd, let landing = railVisibility.landing else { return nil }
    let mids = cellSpans(cells).map { ($0.lowerBound + $0.upperBound) / 2 }
    guard let index = Self.standingIndex(midXs: mids, reading: reading,
                                         landing: cells.firstIndex { $0.anchor == landing }),
          case .entry(let entry) = cells[index], entry.isPlayable, entry.tabID == selectedTabID
    else { return nil }
    return cells[index].anchor
  }

  /// The first cell past the margin, when the landing card is at it or after it.
  static func standingIndex(midXs: [CGFloat], reading: RailScrollReading, landing: Int?) -> Int? {
    guard let landing, let first = midXs.firstIndex(where: { reading.pastLeadingMargin($0) }),
          first <= landing else { return nil }
    return first
  }

  /// Season cards that come in front of the episodes (the seasons were not known on the
  /// first opening) leave the lazy row standing on an estimate of their width: the offset
  /// is right, the cards are drawn half a card aside, and no scroll puts them back
  /// (2026-12-24). A new row opens at the card the way the page itself does. Not once
  /// someone has scrolled: `landing` is nil then.
  private func rebuildRowIfSeasonCardsCameFirst(old: String?, new: String?) {
    guard old?.hasPrefix("episode-") == true, new?.hasPrefix("season-") == true,
          let landing = railVisibility.landing, !isScrollingFromTab else { return }
    let standing = railVisibility.standing
    if let standing { stand(on: standing) }
    railVisibility.hasFinalInsets = false
    railVisibility.scroll = nil
    railVisibility.standing = nil
    pendingLanding = standing ?? landing
    railPosition = ScrollPosition(idType: String.self)
    rowGeneration += 1
  }
#endif

  /// The words of a large episode card, nil with the usual ones.
  ///
  /// `hidesSummary` is Settings › Spoilers' «Hide descriptions», the rule the episode's
  /// Info and the hero follow: only an episode not started yet keeps its synopsis back.
  ///
  /// - Parameter season: named on the card, where it stands beside other seasons' («Лучшие»).
  private func largeCaption(season: String? = nil, number: Int, name: String?, schedule: EpisodeSchedule?,
                            durationSeconds: Int?, date: String?, isAhead: Bool = false,
                            hidesSummary: Bool) -> EpisodeCardCaption? {
    guard Self.showsLargeCards else { return nil }
    let overview = schedule?.overview?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    let summary: EpisodeCardCaption.Summary = if hidesSummary {
      .none
    } else if let overview {
      .text(overview)
    } else {
      awaitsEpisodeGrid ? .awaited : .none
    }
    return EpisodeCardCaption(number: number, name: name, noun: noun, isFinale: schedule?.isSeasonFinale == true,
                              season: season, summary: summary,
                              score: Self.cardScore(schedule, scores: scoresPreference),
                              comments: Self.commentCount(schedule), durationSeconds: durationSeconds,
                              date: date, isAhead: isAhead)
  }

  /// The viewers' votes of a sheet's scores together, as `episodeScore` adds them up for the
  /// card, without Rotten Tomatoes' and Metacritic's, asked an episode at a time, which no card
  /// has. Nil for a single service, which speaks for itself.
  static func overallScore(_ scores: MediaScores, preference: TitleScoresPreference) -> EpisodeScore? {
    let shown = scores.keeping(preference.isShown)
    let sheetOnly: [TitleScoreFamily?] = [.rottenTomatoes, .metacritic, .metacriticUser]
    let rated = [EpisodeScore(shown.imdbScore, votes: shown.imdbVotes), EpisodeScore(shown.tmdbScore, votes: shown.tmdbVotes)]
      + shown.extras.filter { !sheetOnly.contains(TitleScoreFamily.family(of: $0.source)) }.map { EpisodeScore($0.score, votes: $0.votes) }
    let known = rated.compactMap(\.self)
    return known.count > 1 ? EpisodeScore.combined(known) : nil
  }

  /// Every service's comments on the episode together.
  static func commentCount(_ schedule: EpisodeSchedule?) -> Int? {
    guard let schedule else { return nil }
    let count = schedule.serviceScores.reduce(schedule.soapComments ?? 0) { $0 + ($1.comments ?? 0) }
    return count > 0 ? count : nil
  }

  /// The services' scores of a season whose schedule came without them: the page asks for the
  /// whole series' at once (`loadEpisodeScores`).
  private func scored(_ schedule: EpisodeSchedule?) -> EpisodeSchedule? {
#if os(tvOS)
    return schedule
#else
    guard var schedule, schedule.serviceScores.isEmpty,
          let scores = episodeServiceScores[.init(season: schedule.seasonNumber, episode: schedule.episodeNumber)]
    else { return schedule }
    schedule.serviceScores = scores
    return schedule
#endif
  }

  static func cardScore(_ schedule: EpisodeSchedule?, scores: TitleScoresPreference,
                        now: Date = Date()) -> Double? {
    episodeScore(schedule, scores: scores, now: now)?.value
  }

  /// An episode's one score, the star of the large card and of the episode list: every
  /// service's votes together, without a service switched off in Settings › Ratings. None
  /// before the episode airs: those are votes for nothing seen.
  static func episodeScore(_ schedule: EpisodeSchedule?, scores: TitleScoresPreference,
                           now: Date = Date()) -> EpisodeScore? {
    guard let schedule else { return nil }
    // With the minute known, an episode due tonight is still ahead this morning.
    let isAhead = if schedule.hasAirTime, let airDate = schedule.airDate {
      airDate > now
    } else {
      schedule.isUpcoming
    }
    guard !isAhead else { return nil }
    var rated: [(source: MediaScoreLogo.Source, score: EpisodeScore?)] = [
      (.imdb, EpisodeScore(schedule.imdbRating, votes: schedule.imdbVotes)),
      (.tmdb, EpisodeScore(schedule.voteAverage, votes: schedule.voteCount)),
      (.soap4me, EpisodeScore(schedule.soapRating, votes: schedule.soapVotes)),
      (.tvmaze, EpisodeScore(schedule.tvmazeRating)),
    ]
    // The worker's table repeats some of the above.
    for service in schedule.serviceScores {
      guard let source = service.logo.flatMap(MediaScoreLogo.Source.init(rawValue:)),
            let score = EpisodeScore(service.score, votes: service.votes),
            !rated.contains(where: { $0.source == source && $0.score != nil }) else { continue }
      rated.append((source, score))
    }
    return EpisodeScore.combined(rated.filter { scores.isShown($0.source) }.compactMap(\.score))
  }

  /// A focusable card for something that has not aired. Not dimmed: the date or the lock
  /// on it says so, and a half-transparent card read as broken (Sasha, 2026-10-30). Uses
  /// the stock card style so the focus treatment is the platform's, not ours.
  ///
  /// Off tvOS it splits like a playable episode's (`PlayerSplitCard`): the still does the
  /// waiting press (bell, «Где смотреть», the toast), the caption opens the episode's Info
  /// and fades under the pointer on its own (Sasha, 2026-12-02: the caption did what the
  /// still did, with no hover of its own).
  @ViewBuilder
  private func unavailableCard(
    entry: RailEntry,
    message: String?,
    systemImage: String = "clock",
    help: String? = nil,
    card: MediaCard
  ) -> some View {
    let glyph = waitingGlyph(for: entry) ?? .play
    let press = { pressWaiting(entry, message: message, systemImage: systemImage) }
#if os(tvOS)
    Button(action: press) {
      MediaCardView(card: card, caption: .always, playGlyph: glyph)
    }
    .buttonStyle(DetailTileStyle.buttonStyle)
    .modifier(MediaCardContextMenuModifier(
      isEnabled: true,
      entriesProvider: { waitingContextEntries(for: entry) },
      previewCard: card,
      previewSurface: .episodeRail
    ))
#else
    VStack(alignment: .center, spacing: Metrics.cardCaptionSpacing) {
      Button(action: press) {
        MediaCardView(card: card, caption: .none, playGlyph: glyph)
      }
      .railCardInnerControl()
      .buttonStyle(DetailTileStyle.buttonStyle)
      MediaCardCaptionLink(card: card, caption: .always, isRailCell: true,
                           menu: { waitingContextEntries(for: entry) }) {
        presentEpisodeInfo(entryID: entry.id)
      }
      .environment(\.mediaCardDateHelp, help)
    }
    .episodeCardHover(card)
    .keyboardFocusCard(Self.episodeAnchor(entry.id), action: press)
    .modifier(MediaCardContextMenuModifier(
      isEnabled: true,
      entriesProvider: { waitingContextEntries(for: entry) },
      previewCard: card,
      previewSurface: .episodeRail
    ))
#endif
  }

  /// Where the date under an episode comes from, on hover (Sasha, 2026-11-29): TVmaze's
  /// minute, with the time in the network's own zone when that differs from the viewer's;
  /// else TMDB's day.
  private func airDateHelp(_ schedule: EpisodeSchedule?) -> String? {
    guard let schedule, let date = schedule.airDate else { return nil }
    guard schedule.hasAirTime else { return String(format: "MediaItem_AirDateSource".localized, "TMDB") }
    var lines = [String(format: "MediaItem_AirTimeSource".localized, "TVmaze")]
    if let id = externalMetadata.tvmaze?.timezone, let zone = TimeZone(identifier: id),
       zone.secondsFromGMT(for: date) != TimeZone.current.secondsFromGMT(for: date) {
      var calendar = Calendar.current
      calendar.timeZone = zone
      let there = Self.absoluteAirDate(date, calendar: calendar, withTime: true)
      let name = date.formatted(Date.FormatStyle(timeZone: zone).timeZone(.specificName(.short)))
      lines.append(String(format: "MediaItem_AirTimeOriginal".localized, "\(there) \(name)"))
    }
    // One short line: a multi-line tooltip read as giant (Sasha, 2026-12-07).
    return lines.joined(separator: " · ")
  }

  /// «Перейти в»: the episode's own page where the site has one (TMDB, TVmaze, Trakt),
  /// else the season's or the series' (Sasha, 2026-11-29; «Открыть в» is for players).
  /// TMDB numbering.
  private func episodeGoToEntry(season: Int?, episode: Int?) -> MediaCardContextEntry? {
#if os(tvOS)
    return nil
#else
    let links: [SeasonLinks.Link]
    if let season, let episode {
      links = EpisodeLinks.links(season: season, episode: episode,
                                 metadata: externalMetadata, imdbID: imdbID,
                                 imdbEpisode: imdbEpisodeID(season: season, episode: episode))
    } else {
      links = TitleLinks.links(metadata: externalMetadata, isSeries: true, imdbID: imdbID)
    }
    guard !links.isEmpty else { return nil }
    return .submenu(id: "go-to", title: "Go To".localized, systemImage: "arrow.up.forward.app",
                    children: links.map { link in
                      MediaCardContextAction(id: "go-to-\(link.id)", title: link.name,
                                             systemImage: "arrow.up.forward") { openURL(link.url) }
                    },
                    footer: [])
#endif
  }

  /// What hovering / focusing an episode with nothing to play offers, in Play's glass
  /// circle (Sasha, 2026-11-29): the bell while it is ahead — following the series is
  /// how you hear it is out — and the magnifying glass once it has aired and kino.pub
  /// still lacks it, leading to «Где смотреть». Nil: no glyph.
  func waitingGlyph(for entry: RailEntry) -> LandscapePlayGlyph? {
    let follow: LandscapePlayGlyph? = onToggleFollow == nil ? nil : (isFollowing ? .following : .follow)
    switch entry {
    case .playable(_, let episode, let schedule) where Self.clocksOut(episode, schedule):
      return follow
    case .unavailable(_, let schedule):
      // A connected source already has it: Play, from there.
      if playsElsewhere(schedule) { return .play }
      guard isOut(schedule) else { return follow }
      guard onFindElsewhere != nil else { return nil }
      // Pressed before the IP address's country is known: a spinner until the popup opens.
      return findElsewhereWaits ? .loading : .findElsewhere
    case .placeholder:
      return pendingSchedule(for: entry).map { isPendingAhead($0) } == true ? follow : nil
    default:
      return nil
    }
  }

  /// The connected source an episode kino.pub lacks plays from, nil when none has it.
  func connectedSource(_ schedule: EpisodeSchedule) -> String? {
    guard playFromSource != nil else { return nil }
    return connectedEpisodes.source(season: schedule.seasonNumber, episode: schedule.episodeNumber)
  }

  func playsElsewhere(_ schedule: EpisodeSchedule) -> Bool { connectedSource(schedule) != nil }

  /// Whether an episode kino.pub lacks is out.
  func isOut(_ schedule: EpisodeSchedule) -> Bool {
    MissingEpisodeAirState(airDate: schedule.airDate).isAired || isOutUndated(schedule)
  }

  /// TMDB often has no date for an old special (Breaking Bad's sixth): one with a length, a
  /// score or an aired special after it is out, not «Позже».
  func isOutUndated(_ schedule: EpisodeSchedule) -> Bool {
#if os(tvOS)
    // Only the episode list shows specials, and tvOS has none.
    return false
#else
    guard schedule.seasonNumber == 0, schedule.airDate == nil else { return false }
    return (schedule.runtime ?? 0) > 0 || (schedule.voteAverage ?? 0) > 0 || specials.contains {
      $0.episodeNumber > schedule.episodeNumber && MissingEpisodeAirState(airDate: $0.airDate).isAired
    }
#endif
  }

  /// The viewer's own mark on an episode kino.pub does not have.
  func missingIsWatched(_ schedule: EpisodeSchedule) -> Bool {
    EpisodeMarkStore.shared.watched(itemID: itemID).contains(Self.number(schedule))
  }

  static func number(_ schedule: EpisodeSchedule) -> EpisodeNumber {
    EpisodeNumber(season: schedule.seasonNumber, episode: schedule.episodeNumber)
  }

  /// Pressing an episode with nothing to play does what its glyph shows. The filled bell
  /// (already followed) and no glyph keep the toast with the date.
  private func pressWaiting(_ entry: RailEntry, message: String?, systemImage: String) {
    let glyph = waitingGlyph(for: entry)
    if glyph == nil, entry.isPlaceholder {
      presentEpisodeInfo(entryID: entry.id)
      return
    }
    switch glyph {
    case .play:
      if case .unavailable(_, let schedule) = entry {
        playFromConnectedSource(schedule)
      }
    case .follow: onToggleFollow?()
    case .findElsewhere:
      if case .unavailable(_, let schedule) = entry {
        onFindElsewhere?(schedule.seasonNumber, schedule.episodeNumber)
      }
    case .loading: break
    default:
      if let message { onUnavailableSelected?(message, systemImage) }
    }
  }

  /// The menu of an episode with nothing to play: its Info, and «Где смотреть» once it has
  /// aired (Sasha, 2026-11-29: these had no menu at all). Following is the series', offered by
  /// its page and by cards that stand for it elsewhere, never here (Sasha, 2026-12-26).
  func waitingContextEntries(for entry: RailEntry) -> [MediaCardContextEntry] {
    switch entry {
    case .playable, .unavailable: break
    case .placeholder where pendingSchedule(for: entry) != nil: break
    default: return []
    }
    let id = entry.id
    var items: [MediaCardContextEntry] = [
      .action(MediaCardContextAction(id: "info", title: "Info".localized, systemImage: "info",
                                     handler: { presentEpisodeInfo(entryID: id) }))
    ]
    if case .unavailable(_, let schedule) = entry,
       isOut(schedule), let onFindElsewhere {
      items.append(.action(MediaCardContextAction(id: "where-to-watch",
                                                  title: "MediaItem_WhereToWatch".localized,
                                                  systemImage: "magnifyingglass",
                                                  handler: {
        onFindElsewhere(schedule.seasonNumber, schedule.episodeNumber)
      })))
    }
    if case .unavailable(_, let schedule) = entry,
       isOut(schedule), let onMarkMissing {
      let isWatched = missingIsWatched(schedule)
      items.append(.action(MediaCardContextAction(
        id: "toggle-watched",
        title: (isWatched ? "Menu_MarkUnwatched" : "MediaAction_MarkWatchedMenu").localized,
        systemImage: isWatched ? MediaCardContextMenus.unwatchedGlyph : "checkmark",
        handler: { onMarkMissing([Self.number(schedule)], !isWatched) })))
    }
    if let rate = rateEntry(episodeRatingTarget(entryID: id)) { items.append(rate) }
    // TMDB's numbers only once the grid matched the episode; before that, the series' pages.
    let goTo: MediaCardContextEntry? = {
      switch entry {
      case .unavailable(_, let schedule):
        return episodeGoToEntry(season: schedule.seasonNumber, episode: schedule.episodeNumber)
      case .playable(_, _, let schedule):
        return episodeGoToEntry(season: schedule?.seasonNumber, episode: schedule?.episodeNumber)
      case .placeholder:
        let schedule = pendingSchedule(for: entry)
        return episodeGoToEntry(season: schedule?.seasonNumber, episode: schedule?.episodeNumber)
      default: return nil
      }
    }()
    if let goTo {
      items.append(goTo)
    }
    return items
  }

  private static func unavailableMessage(date: Date?, withTime: Bool = false) -> String {
    guard let date else { return "MediaItem_NotAvailableYet".localized }
    return String(format: "MediaItem_AirsOn".localized, airDateLabel(date, withTime: withTime))
  }

  /// - Parameter namesSeason: the card says its season («Лучшие»), and not that it is the
  ///   finale: the line has no room for both.
  @ViewBuilder
  private func railCard(for entry: RailEntry, namesSeason: Bool = false) -> some View {
    switch entry {
    case .playable(let season, let episode, let schedule) where !Self.clocksOut(episode, schedule):
      // Still plays, caption opens the episode's Info, as Continue Watching's cards split
      // (Sasha, 2026-12-02).
      PlayerSplitCard(route: linkProvider.player(for: filled(episode, in: season)),
                      item: filled(episode, in: season),
                      mode: .media,
                      card: card(for: episode, in: season, schedule: schedule, namesSeason: namesSeason),
                      keyboardID: Self.episodeAnchor(entry.id),
                      menu: { contextEntries(for: episode, season: season) },
                      onCaption: { presentEpisodeInfo(entryID: entry.id) })
      .modifier(MediaCardContextMenuModifier(
        isEnabled: true,
        entriesProvider: { contextEntries(for: episode, season: season) },
        previewCard: card(for: episode, in: season, schedule: schedule, namesSeason: namesSeason),
        previewSurface: .episodeRail
      ))

    case .playable(let season, let episode, let schedule):
      // Announced but not out yet. Still a real control: on tvOS a
      // non-focusable card is a wall — the remote cannot travel past it, so the whole
      // tail of the rail becomes unreachable. The bell on it follows the series; once
      // followed, pressing it says when it airs.
      let card = card(for: episode, in: season, schedule: schedule,
                      primaryAction: .openDetail)
      let timed = railSchedule(schedule, for: episode, in: season)
      unavailableCard(
        entry: entry,
        message: Self.unavailableMessage(date: timed?.airDate, withTime: timed?.hasAirTime == true),
        help: airDateHelp(timed),
        card: card
      )

    case .unavailable(let season, let schedule):
      let state = MissingEpisodeAirState(airDate: schedule.airDate)
      let isWatched = missingIsWatched(schedule)
      let day = state.caption(withTime: false)
      let base = MediaCard(unavailableEpisodeID: entry.id,
                           number: schedule.episodeNumber,
                           noun: noun,
                           title: schedule.name,
                           episodeLabel: episodeLabel(number: schedule.episodeNumber),
                           // The card says the day only; the minute is in the episode Info
                           // (Sasha, 2026-12-01).
                           // …and the finale, as a Kinopub episode's caption says it.
                           dateLabel: [namesSeason ? seasonNote(season) : nil, day,
                                       schedule.isSeasonFinale && !namesSeason ? "MediaItem_SeasonFinale".localized : nil]
                             .compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
                           stillURL: schedule.still?.absoluteString,
                           backdropURLs: seriesBackdropURLs.map(\.absoluteString),
                           // TMDB's runtime: the same duration chip a Kinopub episode wears.
                           durationSeconds: schedule.runtime.flatMap { (1...1_000).contains($0) ? $0 * 60 : nil },
                           // Not beside a Play that plays it from another source, nor over the check.
                           unavailableNotice: state.isAired && !isCatalogOnly && !playsElsewhere(schedule) && !isWatched
                             ? "MediaItem_NotOnKinoPubChip".localized : nil,
                           isWatched: isWatched,
                           playsElsewhere: playsElsewhere(schedule))
      let card = base.withEpisodeCaption(largeCaption(
        season: namesSeason ? seasonNote(season) : nil, number: schedule.episodeNumber, name: schedule.name,
        schedule: Self.showsLargeCards
          ? withBestScores(scored(Self.enrichedSchedule(schedule, from: officialEpisodes)), entryID: entry.id) : nil,
        durationSeconds: base.durationSeconds, date: day, isAhead: !state.isAired,
        hidesSummary: EpisodeSpoilers.hidesDescriptions))
      let message = state.message(withTime: schedule.hasAirTime)
      unavailableCard(
        entry: entry,
        message: message?.text,
        systemImage: message?.systemImage ?? "clock",
        help: airDateHelp(schedule),
        card: card
      )

    case .missingSeasons(let from, let to, let episodes, let firstAir, let lastAir):
      MissingSeasonsCard(from: from,
                         to: to,
                         episodes: episodes,
                         firstAir: firstAir,
                         lastAir: lastAir,
                         noun: noun,
                         stillHeight: stillHeight)

    case .placeholder(let season, let episode):
      // While the season window expands, or TMDB counts an episode its schedule has not
      // brought yet: an episode card with its number and nothing else, the size of the
      // real one — the still, the corners, the caption lines. A still-high plate with a
      // whole card drawn over it overflowed both ways: the grey boxes Sasha saw
      // (2026-12-02). The real card fills it in place (same id).
      //
      // One TMDB counts is a whole card already, as in the episode list: the series' picture,
      // Info under the caption and on right-click, the day when the season's start gives it
      // (Sasha, 2026-12-26: «даже название серии не тыкнуть», «пкм не работает»).
      let pending = pendingSchedule(for: entry)
      let state = pending.flatMap { pendingState($0) }
      let day = state?.caption(withTime: false)
      let card = MediaCard(unavailableEpisodeID: episode.id,
                           number: episode.number,
                           noun: noun,
                           title: nil,
                           episodeLabel: episodeLabel(number: episode.number),
                           dateLabel: day,
                           stillURL: nil,
                           backdropURLs: pending == nil ? [] : seriesBackdropURLs.map(\.absoluteString))
        .withEpisodeCaption(largeCaption(number: episode.number, name: nil,
                                         schedule: nil, durationSeconds: nil, date: day,
                                         hidesSummary: false))
      Group {
        if pending != nil {
          let message = (state ?? .undated).message
          unavailableCard(entry: entry, message: message?.text,
                          systemImage: message?.systemImage ?? "clock", card: card)
        } else {
          MediaCardView(card: card, caption: .always)
        }
      }
      .onAppear {
        // A jump past the viewport can still materialise the placeholders it
        // crosses. Hydrating those opens every season in between. The destination
        // window was already opened in `selectTab`.
        guard !isScrollingFromTab else { return }
        hydrate(around: season.id)
      }
    }
  }

  /// A pill scroll animates only when it is a short move onto content already on
  /// screen: the same season's landing card, or a neighboring season that is already
  /// in the viewport. Skipping a season, or jumping to one that is off screen, cuts
  /// straight there so the lazy row does not build every season the animation would
  /// pass (Sasha, 2026-11-26).
  ///
  /// `targetSeasonVisible` includes the landing card. `landingVisible` is that card
  /// alone — a same-season return to the start stays instant when the start is off screen.
  static func animatesSeasonJump(
    tabDistance: Int?,
    landingVisible: Bool,
    targetSeasonVisible: Bool
  ) -> Bool {
    guard let tabDistance, tabDistance <= 1 else { return false }
    if tabDistance == 1 { return targetSeasonVisible }
    return landingVisible
  }

  /// How many stops apart two pills are. Nil when either id is not on the strip.
  static func tabDistance(from: Int?, to: Int, in tabs: [SeasonTab]) -> Int? {
    guard let from,
          let fromIndex = tabs.firstIndex(where: { $0.id == from }),
          let toIndex = tabs.firstIndex(where: { $0.id == to }) else { return nil }
    return abs(toIndex - fromIndex)
  }

  /// Selects a tab and scrolls the rail to its first item: a season's first episode, or
  /// the trailing card of a missing season. Used by tab focus, tab
  /// activation, and the initial jump to the first unfinished episode. Not tvOS: there
  /// `TVSeasonRail` owns tabs, rail and where focus lands.
  /// - Parameter entryEpisodeID: the specific episode to land the rail on. Defaults to
  ///   that tab's first item — correct for a manual tab click/switch. Only the
  ///   initial resume jump (`scrollToFirstUnseen`) passes a specific target here.
  private func selectTab(_ tabID: Int, entryEpisodeID: Int? = nil, proxy: ScrollViewProxy, animated: Bool) {
    guard tabs.contains(where: { $0.id == tabID }) else { return }
    let previousTabID = selectedTabID
#if !os(tvOS)
    noteVisibleAnchors()
#endif
    // Hydrate first so the destination season has cards (or stable-id placeholders) to
    // scroll to — a far tab used to land on an empty rail when only one season was built.
    // Radius 1 only: the seasons in between stay placeholders until the jump has settled.
    if seasons.contains(where: { $0.id == tabID }) {
      hydrate(around: tabID)
    }
    guard let first = entries.first(where: { $0.tabID == tabID }) else { return }
    let target = entryEpisodeID.flatMap { id in entries.first(where: { $0.id == id }) } ?? first
    selectedTabID = tabID
    seasonEntryEpisodeID = target.id
    var anchor = Self.episodeAnchor(target.id)
#if !os(tvOS)
    // The season itself was picked: its card opens the run, so it goes to the edge.
    // A folded season has only its card.
    if showsSeasonCards, seasons.contains(where: { $0.id == tabID }),
       target.id == first.id || rail.collapsedSeasonIDs.contains(tabID) {
      anchor = Self.seasonAnchor(tabID)
    }
#endif
    isScrollingFromTab = true
#if os(tvOS)
    if animated {
      withAnimation(.easeOut(duration: 0.2)) {
        proxy.scrollTo(anchor, anchor: .leading)
      }
    } else {
      proxy.scrollTo(anchor, anchor: .leading)
    }
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(250))
      proxy.scrollTo(anchor, anchor: .leading)
      try? await Task.sleep(for: .milliseconds(100))
      isScrollingFromTab = false
    }
#else
    // Where the rail stands from now on, so a rebuilt page comes back here and not to a
    // card the scroll passed on the way.
    rail.leadingEntryID = target.id
    rail.leadingAnchor = anchor
    railVisibility.landing = anchor
    tabScrollGeneration += 1
    let generation = tabScrollGeneration
    let distance = Self.tabDistance(from: previousTabID, to: tabID, in: tabs)
    let landingVisible = railVisibility.anchors.contains(anchor)
    let shown = entries
    let targetSeasonVisible = railVisibility.anchors.contains { candidate in
      Self.anchor(candidate, belongsTo: tabID, entries: shown)
    }
    // The caller may ask for the short animation. A far jump never takes it: animating
    // `scrollTo` walks the lazy row through every season in between.
    let railAnimated = animated && Self.animatesSeasonJump(
      tabDistance: distance,
      landingVisible: landingVisible,
      targetSeasonVisible: targetSeasonVisible)
    // The rail's own position, not the reader's proxy: `proxy.scrollTo(_, anchor: .leading)`
    // also scrolls the page so the rail sits mid-height — the page jerked on every pill
    // press. And an id position stays on its card while cards before it change (a hydrated
    // season's holes), where a one-off offset jump is left behind.
    scrollRail(to: anchor, animated: railAnimated)
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(250))
      guard generation == tabScrollGeneration else { return }
      // Again, once the lazy row has laid out the cards around the target: a jump from
      // far away landed on an estimate and left the season's first card short of the
      // edge (Sasha, 2026-10-30). Never animated — this correction must not sweep.
      scrollRail(to: anchor, animated: false)
      try? await Task.sleep(for: .milliseconds(100))
      guard generation == tabScrollGeneration else { return }
      isScrollingFromTab = false
      if railVisibility.grewDuringJump {
        railVisibility.grewDuringJump = false
        if let landing = railVisibility.landing { scrollRail(to: landing, animated: false) }
      }
    }
#endif
  }

#if !os(tvOS)
  /// Each rail cell's place along the row, in content coordinates. Every cell has a fixed
  /// width (an episode card's, or a season card's), so this is exact without measuring.
  private static func cellSpans(_ cells: [RailCell], cardWidth: CGFloat, seasonCardWidth: CGFloat,
                                spacing: CGFloat) -> [ClosedRange<CGFloat>] {
    var x: CGFloat = 0
    return cells.map { cell in
      let width: CGFloat
      switch cell {
      case .season: width = seasonCardWidth
      case .entry: width = cardWidth
      }
      defer { x += width + spacing }
      return x...(x + max(0, width))
    }
  }

  /// `candidate` is a visible rail anchor (`season-` / `episode-`).
  private static func anchor(_ candidate: String, belongsTo tabID: Int, entries: [RailEntry]) -> Bool {
    if candidate == seasonAnchor(tabID) { return true }
    guard let id = episodeID(from: candidate) else { return false }
    return entries.first(where: { $0.id == id })?.tabID == tabID
  }

  /// The rail's own position. A far jump disables the implicit animation so the offset
  /// is not interpolated across the seasons in between.
  private func scrollRail(to anchor: String, animated: Bool) {
    let scroll = {
      railPosition.scrollTo(id: anchor, anchor: .leading)
    }
    if animated {
      withAnimation(.easeOut(duration: 0.2)) { scroll() }
    } else {
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) { scroll() }
    }
  }
#endif

  /// Where the rail stands and Down from the hero lands: the episode the hero's main
  /// button plays. With everything kino.pub has watched and the next episode dated, the
  /// last one watched — Replay's episode 1 is not what someone following a show is
  /// after (Sasha, 2026-10-11).
  private func openingEntry(in entries: [RailEntry]) -> RailEntry? {
    let playable = entries.filter(\.isPlayable)
    let allWatched = !playable.isEmpty && playable.allSatisfy {
      if case .playable(_, let episode, _) = $0 { return episode.isWatched }
      return false
    }
    if allWatched, awaitsNextEpisode, let last = playable.last {
      return last
    }
    if let openingEpisodeID, let entry = entries.first(where: { $0.id == openingEpisodeID }) {
      return entry
    }
    return firstUnseen
  }

#if !os(tvOS)
  /// The rail's opening position, set before its first frame: the season of the episode
  /// Play opens, and that episode on the page margin. The jump used to come from a task a
  /// beat after the rail was drawn — first «1 сезон» at the start of the rail, then the
  /// strip morphing to «2 сезон», then the rail jumping (Sasha, 2026-12-02). A page
  /// rebuilt on coming back stands where it stood, the same way.
  private func placeOpeningPosition() {
    if didScrollToUnseen {
      // A page kept from an earlier visit whose rail nobody moved: where Play is now, not
      // where it was then.
      if !rail.railMovedByUser, let target = openingEntry(in: entries),
         target.id != rail.openingPlacedID {
        placeOpening(on: target, in: entries, replacing: true)
        return
      }
      guard !didRestorePosition,
            let id = rail.leadingEntryID, entries.contains(where: { $0.id == id }) else { return }
      didRestorePosition = true
      let anchor = rail.leadingAnchor ?? Self.episodeAnchor(id)
      railVisibility.landing = anchor
      if railVisibility.hasFinalInsets {
        railPosition = ScrollPosition(id: anchor, anchor: .leading)
      } else {
        pendingLanding = anchor
      }
      return
    }
    let shown = entries
    guard let target = openingEntry(in: shown) else { return }
    placeOpening(on: target, in: shown, replacing: false)
  }

  private func markRailMovedByUser() {
    // Observable writes notify even when the value is the same.
    if !rail.railMovedByUser { rail.railMovedByUser = true }
  }

  /// Puts the rail on `target`: its season selected, the card on the page margin.
  /// `replacing`: the rail may already stand elsewhere (a stale opening, a kept page), so
  /// the first entry is scrolled to as well instead of being left where the rail opens.
  private func placeOpening(on target: RailEntry, in shown: [RailEntry], replacing: Bool) {
    didScrollToUnseen = true
    didRestorePosition = true
    rail.openingPlacedID = target.id
    selectedTabID = target.tabID
    seasonEntryEpisodeID = target.id
    if let season = seasons.first(where: { $0.id == target.tabID }) {
      // A season other than the one built on appear gets its cards before the jump.
      if replacing { hydrate(around: season.id) }
      onSeasonVisible?(season.number)
    }
    guard target.id != shown.first?.id else {
      guard replacing else { return }
      // Back to where the rail opens, season card and all.
      rail.leadingEntryID = target.id
      rail.leadingAnchor = nil
      railVisibility.landing = nil
      pendingLanding = nil
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) { railPosition.scrollTo(edge: .leading) }
      return
    }
    let anchor = Self.episodeAnchor(target.id)
    rail.leadingEntryID = target.id
    rail.leadingAnchor = anchor
    railVisibility.landing = anchor
    // The rail's first layout passes run before the scroll view has its real insets
    // (measured on the Mac, 2026-12-02: 0 / 0 in a 1200 pt frame, then 260 / 40 in 1500).
    // A position resolved in those passes is put back by the lazy row one pass after the
    // right one: S2E5 stood at the margin, then two cards to the right of it for a
    // quarter of a second (the jump Sasha saw). Resolved once the insets are real, the
    // row lands on the card in one pass and stays; the cards are transparent until then.
    if railVisibility.hasFinalInsets {
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) { railPosition = ScrollPosition(id: anchor, anchor: .leading) }
    } else {
      pendingLanding = anchor
    }
  }

  private func applyPendingLanding() {
    guard let anchor = pendingLanding else { return }
    pendingLanding = nil
    railPosition = ScrollPosition(id: anchor, anchor: .leading)
  }
#endif

  private func scrollToFirstUnseen(proxy: ScrollViewProxy) async {
#if !os(tvOS)
    // Opened before (the page was rebuilt on coming back): stand where it stood.
    if didScrollToUnseen {
      guard !didRestorePosition else { return }
      guard let id = rail.leadingEntryID, entries.contains(where: { $0.id == id }) else { return }
      didRestorePosition = true
      let anchor = rail.leadingAnchor ?? Self.episodeAnchor(id)
      railVisibility.landing = anchor
      railPosition.scrollTo(id: anchor, anchor: .leading)
      return
    }
#endif
    guard !didScrollToUnseen, let target = openingEntry(in: entries) else { return }
    try? await Task.sleep(for: .milliseconds(120))
    guard !Task.isCancelled else { return }
    // Only now: bailing above must leave this false so a later payload gets its turn.
    didScrollToUnseen = true
#if !os(tvOS)
    didRestorePosition = true
    rail.openingPlacedID = target.id
#endif
    // The first episode is already where the rail opens. `scrollTo` would also drag
    // the page down onto the episodes, and there is nothing to reveal.
    guard target.id != entries.first?.id else {
      selectedTabID = target.tabID
      // The opening season's schedule — its episodes' names and dates — at once, not
      // when the rail is first scrolled (Sasha, 2026-10-30).
      if let season = seasons.first(where: { $0.id == target.tabID }) {
        onSeasonVisible?(season.number)
      }
      return
    }
    selectTab(target.tabID, entryEpisodeID: target.id, proxy: proxy, animated: false)
  }

  private static func episodeID(from anchor: String) -> Int? {
    guard anchor.hasPrefix("episode-") else { return nil }
    return Int(anchor.dropFirst("episode-".count))
  }

  func contextEntries(for episode: Episode, season: Season) -> [MediaCardContextEntry] {
    let card = card(for: episode, in: season, schedule: nil)
    // Episode rail: Play / watched / Info only. Bookmarks, Follow and Hide belong on
    // the series (and on Continue Watching), not on a single episode tile.
    var entries = MediaCardContextMenus.entries(
      for: card,
      surface: .episodeRail,
      onPlay: { playEpisodeFromMenu(id: episode.id) },
      onGoToTitle: { presentEpisodeInfoFromMenu(id: episode.id) },
      onToggleWatched: { onToggleWatched?(episode, season) },
      onOpenImageURL: { openURL($0) }
    )
    if let rate = rateEntry(episodeRatingTarget(entryID: episode.id)) {
      // With the watched mark, else before Info.
      let at = entries.firstIndex { $0.id == "toggle-watched" }.map { $0 + 1 }
        ?? entries.firstIndex { $0.id == "info" } ?? entries.endIndex
      entries.insert(rate, at: at)
    }
    // The episode's place in TMDB's list as the grid matched it; none yet → the series' pages.
    let row = self.entries.lazy.compactMap { entry -> EpisodeSchedule? in
      guard case .playable(_, let shown, let schedule) = entry, shown.id == episode.id else { return nil }
      return schedule
    }.first
    if let goTo = episodeGoToEntry(season: row?.seasonNumber, episode: row?.episodeNumber) {
      // Right after Info, in its group.
      let at = entries.firstIndex { $0.id == "info" }.map { $0 + 1 } ?? entries.endIndex
      entries.insert(goTo, at: at)
    }
#if !os(tvOS)
    // «Скачать» right under Play. Not the other sources: where to download from is not a
    // question before a download fails, and Downloads asks it then (Sasha, 2026-12-27).
    // On the Mac, where a press on the still plays, there is no Play and these come first.
    let afterPlay = entries.firstIndex(where: { $0.id == "play" }).map { $0 + 1 } ?? 0
    if FeatureFlags.downloadsEnabled, let onDownloadEpisode,
       !AppContext.shared.downloadsCenter.holds(itemID: itemID, season: season.number, video: episode.number) {
      entries.insert(.action(MediaCardContextAction(id: "download", title: "Download".localized,
                                                    systemImage: "arrow.down") {
        onDownloadEpisode(episode, season)
      }), at: afterPlay)
    }
#endif
#if !os(tvOS)
    // «Открыть в» right under Play: the same episode in another player.
    let players = ExternalPlayer.installed
    if !players.isEmpty {
      let stamped = filled(episode, in: season)
      entries.insert(.submenu(id: "open-in", title: "Open In".localized, systemImage: "arrow.up.forward.app",
                              children: players.map { player in
                                player.menuAction {
                                  Task { @MainActor in
                                    let ready = await MediaLinksResolver.shared.filled(
                                      stamped, using: AppContext.shared.contentService)
                                    player.open(ready.files)
                                  }
                                }
                              },
                              footer: []),
                     at: afterPlay)
    }
#endif
    return entries
  }

  func playFromConnectedSource(_ schedule: EpisodeSchedule) {
    guard let playFromSource, let sourceID = connectedSource(schedule) else { return }
    Task { @MainActor in
      switch await playFromSource(sourceID, schedule.seasonNumber, schedule.episodeNumber) {
      case .failed(let text):
        errorHandler.setMessage(text)
      case .serverFailed(let failure):
        onServerFailure?(failure)
      case .play(let item, _):
        guard let video = item as? ExternalVideo else {
          mediaNavigation?(linkProvider.player(for: item))
          return
        }
#if os(macOS)
        PlaybackWindowState.shared.show(item: video, mode: .trailer, from: navigationState)
        openWindow(id: PlaybackWindowState.windowID)
#else
        mediaNavigation?(linkProvider.trailerPlayer(for: video))
#endif
      }
    }
  }

  /// Context-menu Play — same route as tapping the card (`PlayerLink` / tvOS select).
  func playEpisodeFromMenu(id: Int) {
#if os(tvOS)
    select(entryID: id)
#else
    guard case .playable(let season, let episode, let schedule)? = entries.first(where: { $0.id == id }),
          !Self.clocksOut(episode, schedule) else { return }
    mediaNavigation?(linkProvider.player(for: filled(episode, in: season)))
#endif
  }

  /// Context-menu Info — the same dense sheet the tvOS description focus opens.
  private func presentEpisodeInfoFromMenu(id: Int) {
    presentEpisodeInfo(entryID: id)
  }

  /// A kino.pub episode with a file or a runtime stays interactive. A future premiere
  /// only blocks an episode the service does not have. «Премьера» is the early-drop
  /// badge, past the lag window — Dexter's "tomorrow" is inside it.
  static func clocksOut(_ episode: Episode, _ schedule: EpisodeSchedule?) -> Bool {
    guard let schedule, schedule.isUpcoming else { return false }
    return !EpisodePlayability.onService(fileCount: episode.files.count, durationSeconds: episode.duration)
  }

  private static func premiereText(episode: Episode, schedule: EpisodeSchedule?) -> String? {
    guard EpisodePlayability.onService(fileCount: episode.files.count, durationSeconds: episode.duration),
          case .playable(true) = EpisodePlayability.decision(onService: true, airDate: schedule?.airDate)
    else { return nil }
    return NSLocalizedString("TVMediaItem_Premiere",
                             comment: "Badge on an episode already playable, well before its published premiere")
  }

  /// A future date on a playable episode is not a caption. Lag says nothing; an early
  /// drop says «Премьера». A date in the past still does.
  static func dateLabel(episode: Episode, schedule: EpisodeSchedule?,
                                isSeasonFinale: Bool = false) -> String? {
    var parts: [String] = []
    if clocksOut(episode, schedule),
       let ahead = MissingEpisodeAirState(airDate: schedule?.airDate)
         .caption(withTime: false) {
      // Not out yet and nothing to play: the day it airs. The minute is in the episode
      // Info's full date, not on the card (Sasha, 2026-12-01).
      parts.append(ahead)
    } else if let badge = premiereText(episode: episode, schedule: schedule) {
      parts.append(badge)
    } else if let date = schedule?.airDate,
              Calendar.current.startOfDay(for: date) <= Calendar.current.startOfDay(for: Date()) {
      parts.append(airDateLabel(date))
    }
    if isSeasonFinale {
      parts.append("MediaItem_SeasonFinale".localized)
    }
    guard !parts.isEmpty else { return nil }
    return parts.joined(separator: " · ")
  }

#if os(tvOS)
  static func tileStatus(base: TVUIKitMediaItemStatus,
                         episode: Episode,
                         schedule: EpisodeSchedule?) -> TVUIKitMediaItemStatus {
    if clocksOut(episode, schedule) {
      return schedule?.airDate.map { .upcoming(airDateLabel($0, context: .beginningOfSentence)) } ?? .unavailable
    }
    if case .ready = base, let badge = premiereText(episode: episode, schedule: schedule) {
      return .premiere(badge)
    }
    return base
  }
#endif

  /// Episodes arrive without their season/media context, which playback needs.
  private func filled(_ episode: Episode, in season: Season) -> Episode {
    episode.stamped(season: season.number, mediaId: season.mediaId, seriesTitle: seriesTitle)
  }

  private func railSchedule(_ schedule: EpisodeSchedule?, for episode: Episode,
                            in season: Season) -> EpisodeSchedule? {
    withBestScores(scored(Self.enrichedSchedule(
      schedule, from: officialEpisodes,
      fallbackSeason: tabs.first { $0.id == season.id }?.first
        ?? KinoPubMediaMapping.seasonNumber(season),
      fallbackEpisode: episode.number)), entryID: episode.id)
  }

  /// One of «Лучшие» always shows the score it was picked by, also before its season's
  /// schedule is in (Sasha, 2026-12-26).
  private func withBestScores(_ schedule: EpisodeSchedule?, entryID: Int) -> EpisodeSchedule? {
    guard let best = rail.bestSchedules[entryID] else { return schedule }
    guard var schedule else { return best }
    if schedule.imdbRating == nil {
      schedule.imdbRating = best.imdbRating
      schedule.imdbVotes = best.imdbVotes
    }
    if schedule.serviceScores.isEmpty { schedule.serviceScores = best.serviceScores }
    return schedule
  }

  /// The rail's card — the same landscape `MediaCard` History and Continue Watching
  /// draw, captioned "EPISODE 9 · 5 Mar" where the poster shelves caption "S2, E5".
  func card(for episode: Episode,
            in season: Season,
            schedule: EpisodeSchedule?,
            primaryAction: MediaCardPrimaryAction = .play,
            namesSeason: Bool = false) -> MediaCard {
    let schedule = railSchedule(schedule, for: episode, in: season)
    // Ladder: unique still (worker / TMDB) first; kino.pub + series backdrop are
    // fallbacks — MediaCardView paints iconic → backdrop → unique → kinopub on 404.
    let unique = uniqueStillURL(episode: episode, schedule: schedule, seasonNumber: season.number)
    let kinopub = episode.thumbnail.isEmpty ? nil : episode.thumbnail
    // Primary still: unique → kinopub. Series backdrop is a ladder interim only —
    // stuffing it into landscapeImageURL painted backdrop as the "unique" and skipped
    // the iconic plate (Sasha, 2026-11-14).
    var card = MediaCard(episode: episode,
              in: season,
              title: Self.displayTitle(episode: episode, schedule: schedule),
              episodeLabel: episodeLabel(number: episode.number,
                                             seasonNumber: seasons.count > 1
                                               ? (tabs.first { $0.id == season.id }?.first
                                                  ?? KinoPubMediaMapping.seasonNumber(season))
                                               : nil),
              dateLabel: [namesSeason ? seasonNote(season) : nil,
                          Self.dateLabel(episode: episode, schedule: schedule,
                                         isSeasonFinale: schedule?.isSeasonFinale == true && !namesSeason)]
                .compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
              stillURL: unique?.absoluteString ?? kinopub,
              primaryAction: primaryAction)
    // First, as the copy it makes keeps none of the fallbacks set below.
    card = card.withBackdropURL(seriesBackdropURLs.first?.absoluteString)
    card.fallbackBackdropURL = seriesBackdropURLs.dropFirst().first?.absoluteString
    // Spoilers: the 404 rung is this episode's frame too, so it is blurred with the first.
    let blurs = EpisodeSpoilers.blursStill(of: episode)
    if let kinopub, kinopub != card.landscapeImageURL,
       EpisodeSpoilers.blurred(kinopub) != card.landscapeImageURL {
      card.fallbackLandscapeURL = blurs ? EpisodeSpoilers.blurred(kinopub) : kinopub
    }
    let runtime = schedule?.runtime.flatMap { (1...1_000).contains($0) ? $0 * 60 : nil }
    card.episodeCaption = largeCaption(
      season: namesSeason ? seasonNote(season) : nil, number: episode.number,
      name: EpisodeSpoilers.hidesTitle(of: episode) ? nil : Self.displayTitle(episode: episode, schedule: schedule),
      schedule: schedule, durationSeconds: card.durationSeconds ?? runtime,
      date: Self.dateLabel(episode: episode, schedule: schedule), isAhead: Self.clocksOut(episode, schedule),
      hidesSummary: EpisodeSpoilers.hidesDescription(of: episode))
    return card
  }

  /// «5 сезон» before the date, where cards of different seasons stand side by side.
  private func seasonNote(_ season: Season) -> String? {
    guard seasons.count > 1 else { return nil }
    return SeasonText(tabs.first { $0.id == season.id }?.first ?? KinoPubMediaMapping.seasonNumber(season))
      .formatted(.long)
  }

  /// kino.pub's name, else TMDB's — and neither when it is only the number spelled out
  /// («Эпизод 1»): the caption already says which episode it is (`EpisodeTitle`).
  static func displayTitle(episode: Episode, schedule: EpisodeSchedule?) -> String {
    EpisodeTitle.preferred(kinopub: episode.displayName, metadata: schedule?.name, number: episode.number) ?? ""
  }

  /// Unique still only (worker, then TMDB). kino.pub thumb and series backdrop are
  /// fallbacks — see `card(for:)` / TVUIKit ladder. `seasonNumber` must be the
  /// kino.pub block index (`season.number`), never a year from the title.
  private func uniqueStillURL(episode: Episode, schedule: EpisodeSchedule?,
                              seasonNumber: Int) -> URL? {
    // Slot pixels, not "round up to the next 100" — that asked w=600 for a ~584 px
    // iPhone tile and oversize staticpop masters when the worker missed.
    let pixels = Self.stillPixelWidth(cardWidth: cardWidth, scale: displayScale)
    let thumb = episode.thumbnail.isEmpty ? nil : episode.thumbnail
    if let worker = episodeStillURL?(seasonNumber, episode.number, pixels, thumb, schedule?.still) {
      return worker
    }
    return schedule?.still
  }

  /// Pixel width for `/img/thumbnail?w=`. Cap at the worker's practical top bucket;
  /// floor at 300 so a tiny slot does not ask for a postage-stamp face crop.
  static func stillPixelWidth(cardWidth: CGFloat, scale: CGFloat) -> Int {
    TitleImageRoute.episodeStillPixelWidth(points: Double(cardWidth), scale: Double(scale))
  }

  /// Preferred photograph for callers that want one URL (Info sheet, rivulet).
  private func stillURL(episode: Episode, schedule: EpisodeSchedule?,
                        seasonNumber: Int) -> URL? {
    if let unique = uniqueStillURL(episode: episode, schedule: schedule,
                                   seasonNumber: seasonNumber) {
      return unique
    }
    if !episode.thumbnail.isEmpty { return URL(string: episode.thumbnail) }
    return nil
  }

  private func episodeLabel(number: Int, seasonNumber: Int? = nil) -> String {
    // Multi-season shows put the season in the grey line («1 сезон, 6 серия»).
    EpisodeText(season: seasonNumber, number: number, noun: noun).formatted(.short)
  }

  /// Inside a week either way the date is relative — "in 3 days", "7 days ago", and
  /// "tomorrow" / "yesterday" for the ends. Further out it is an absolute date, with the
  /// year only when it is not this year (Sasha, 2026-10-04).
  ///
  /// `context` is where the words land: `.beginningOfSentence` on a card's badge
  /// («Завтра»), mid-sentence in a toast («Выходит завтра»).
  static func airDateLabel(_ date: Date,
                           now: Date = Date(),
                           context: Formatter.Context = .middleOfSentence,
                           locale: Locale = .current,
                           withTime: Bool = false,
                           withWeekday: Bool = true) -> String {
    let days = calendarDays(from: now, to: date)
    var day = abs(days) > 7
      ? absoluteAirDate(date, now: now, locale: locale)
      : relativeDays(days, context: context, locale: locale)
    // Ahead past tomorrow, the weekday too: «Послезавтра, пт», «15 дек., пт» (Sasha
    // 2026-12-02). Today and tomorrow need none; a past date is history.
    if withWeekday, days >= 2 {
      day = String(format: "MediaItem_DateWithWeekday".localized, day, weekday(date, locale: locale))
    }
    guard withTime else { return day }
    // «Завтра в 16:00»: the viewer's own clock, no zone suffix (Sasha, 2026-12-01).
    return String(format: "MediaItem_DayAtTime".localized, day, airClock(date, locale: locale))
  }

  /// «пт»: the short weekday in the interface language.
  static func weekday(_ date: Date, locale: Locale = .current, calendar: Calendar = .current) -> String {
    let day = date.formattedForDisplay(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
      .weekday(.abbreviated))
    // macOS 27 says «Пт» in every formatting context; mid-line Russian writes «пт».
    guard locale.language.languageCode?.identifier == "ru" else { return day }
    return day.lowercased(with: locale)
  }

  /// The episode Info's date written out, with its weekday and, where the source knows
  /// it, the minute in the viewer's zone: «4 декабря 2026, пт», «4 декабря 2026, пт в 16:00».
  static func fullAirDate(_ date: Date,
                          withTime: Bool,
                          locale: Locale = .current,
                          calendar: Calendar = .current) -> String {
    let day = String(format: "MediaItem_DateWithWeekday".localized,
                     absoluteAirDate(date, locale: locale, calendar: calendar, fullMonth: true),
                     weekday(date, locale: locale, calendar: calendar))
    guard withTime else { return day }
    return String(format: "MediaItem_DayAtTime".localized, day,
                  airClock(date, locale: locale, timeZone: calendar.timeZone))
  }

  /// Every source's day for the episode Info. A row nobody laid another source over is
  /// TMDB's (TVmaze's own rows carry `airDates`); one with a minute can only be TVmaze's.
  static func airDateSources(_ schedule: EpisodeSchedule) -> [EpisodeAirDate] {
    if !schedule.airDates.isEmpty { return schedule.airDates }
    guard let date = schedule.airDate else { return [] }
    return [EpisodeAirDate(source: schedule.hasAirTime ? "TVmaze" : "TMDB", date: date,
                           hasTime: schedule.hasAirTime)]
  }

  /// «4:00 PM» / «16:00»: the minute in the viewer's time zone, on the system's clock.
  static func airClock(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
    let style = Date.FormatStyle(locale: locale.systemClock, timeZone: timeZone)
    return date.formattedForDisplay(style.hour().minute())
  }

  /// "today", "yesterday", "the day before yesterday" (ru «позавчера»), "in 3 days" —
  /// the locale's own named days where it has them.
  static func relativeDays(_ days: Int,
                           context: Formatter.Context = .middleOfSentence,
                           locale: Locale = .current) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = locale
    formatter.dateTimeStyle = .named
    formatter.unitsStyle = .full
    formatter.formattingContext = context
    return formatter.localizedString(from: DateComponents(day: days))
  }

  /// "12 Mar" this year, "12 Mar 2023" any other — see `airDateLabel`.
  /// `withTime` adds the hour and minute where the source knows them (TVmaze), in the
  /// viewer's time zone: "7 Dec, 05:00".
  static func absoluteAirDate(_ date: Date,
                              now: Date = Date(),
                              locale: Locale = .current,
                              calendar: Calendar = .current,
                              fullMonth: Bool = false,
                              withTime: Bool = false) -> String {
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    // `fullMonth`: the date written out, year included — where a line has the room for it
    // (the episode Info bar on iPad, Mac and TV, Sasha 2026-11-29).
    var style = Date.FormatStyle(locale: withTime ? locale.systemClock : locale,
                                 calendar: calendar, timeZone: calendar.timeZone)
      .day().month(fullMonth ? .wide : .abbreviated)
    if fullMonth || !sameYear { style = style.year() }
    if withTime { style = style.hour().minute() }
    return date.formattedForDisplay(style)
  }

  /// Whole local calendar days from `now` to `date`; negative in the past.
  static func calendarDays(from now: Date, to date: Date, calendar: Calendar = .current) -> Int {
    calendar.dateComponents([.day],
                            from: calendar.startOfDay(for: now),
                            to: calendar.startOfDay(for: date)).day ?? 0
  }

  private nonisolated static func episodeAnchor(_ id: Int) -> String { "episode-\(id)" }
  private nonisolated static func seasonAnchor(_ seasonID: Int) -> String { "season-\(seasonID)" }

  /// «2020», or «2020–2021» for a run over the new year. Season cards and the missing-
  /// seasons card say years the same way.
  static func yearsText(first: Date?, last: Date?) -> String? {
    guard let first else { return nil }
    let calendar = Calendar.current
    let firstYear = calendar.component(.year, from: first)
    let lastYear = last.map { calendar.component(.year, from: $0) } ?? firstYear
    return lastYear > firstYear ? "\(firstYear)–\(lastYear)" : String(firstYear)
  }

  /// Between the season line and the rail. The air there used to measure 11 pt on tvOS (2 here,
  /// the rest the rail's own top inset); Sasha asked for twice that (2026-10-11), so 22.
#if os(tvOS)
  private static let stripToRailSpacing: CGFloat = 13
#elseif os(macOS)
     private static let stripToRailSpacing: CGFloat = 4
#else
     private static let stripToRailSpacing: CGFloat = 4
     #endif
#if os(tvOS)
  /// Width to lay out with until the rail has measured itself.
  static let referenceWidth: CGFloat = 1920
#elseif os(macOS)
  static let referenceWidth: CGFloat = 1100
#else
  static let referenceWidth: CGFloat = 390
#endif
}

#if !os(tvOS)
extension SeasonsRailView {
  /// Where the seasons go, while the details that list them are on the way: a series is
  /// known from its card, the number of seasons is not. The season line's height kept
  /// empty and a rail of episode cards with nothing in them yet, on the rail's own grid —
  /// so the real one takes their place instead of pushing everything under it down
  /// (Sasha, 2026-12-01). What our own sources already know of the seasons, «Календарь» for a
  /// series opened from it, is on the line at once (Sasha, 2026-12-25).
  struct Placeholder: View {
    var metadata = TitleMetadata()
    var noun: EpisodeNoun = .episode

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.pageMargins) private var pageMargins
    @State private var railWidth: CGFloat = SeasonsRailView.referenceWidth

    private var layoutWidth: CGFloat { pageMargins?.contentWidth ?? railWidth }
    private var metrics: ShelfMetrics { SeasonsRailView.cardMetrics(width: layoutWidth, typeSize: typeSize) }
    private var pageInset: CGFloat { pageMargins?.leading ?? MediaItemLayout.horizontalInset }

    /// An episode card with an empty caption line: the caption's height, no words. The
    /// caption template said «1 серия» under every card (Sasha, 2026-12-05).
    static var blankCard: MediaCard {
      var card = MediaCard(id: -1, posterURL: "", title: "\u{00A0}",
                           landscapeImageURL: "", isSeries: true)
      if SeasonsRailView.showsLargeCards { card.episodeCaption = .blank }
      return card
    }

    /// The numbered seasons; one whose first episode is still ahead has its calendar and day.
    static func tabs(_ metadata: TitleMetadata) -> [SeasonTab] {
      metadata.seasonSummaries.filter { $0.seasonNumber > 0 && ($0.episodeCount ?? 0) > 0 }
        .sorted { $0.seasonNumber < $1.seasonNumber }
        .map { season in
          let premiere = metadata.nextEpisode.flatMap {
            $0.seasonNumber == season.seasonNumber && $0.episodeNumber == 1 ? $0.airDate : nil
          }.flatMap { $0 > Date() ? $0 : nil }
          return SeasonTab(id: season.seasonNumber, first: season.seasonNumber, last: season.seasonNumber,
                           status: premiere == nil ? .available : .soon,
                           premiereDate: premiere)
        }
    }

    private static func episodeCount(_ tab: SeasonTab, _ metadata: TitleMetadata) -> Int? {
      metadata.seasonSummaries.first { $0.seasonNumber == tab.first }?.episodeCount
    }

    /// The season that is on now: the next episode's, else the last one out.
    static func openingTab(_ tabs: [SeasonTab], _ metadata: TitleMetadata) -> SeasonTab? {
      let out = tabs.filter { $0.status == .available }
      return out.first { $0.first == metadata.nextEpisode?.seasonNumber } ?? out.last ?? tabs.last
    }

    var body: some View {
      VStack(alignment: .leading, spacing: SeasonsRailView.stripToRailSpacing) {
        let tabs = Self.tabs(metadata)
        if tabs.isEmpty {
          // The season line's height, with nothing in it: how many seasons is not known.
          SeasonTabStrip(tabs: [], selectedID: nil, inset: pageInset, title: " ", onSelect: { _ in })
            .hidden()
        } else {
          SeasonTabStrip(tabs: tabs, selectedID: Self.openingTab(tabs, metadata)?.id, inset: pageInset,
                         title: tabs.count == 1 ? SeasonsRailView.stripTitle(tabs: tabs, metadata: metadata, noun: noun) : nil,
                         count: tabs.count == 1 ? Self.episodeCount(tabs[0], metadata).map(String.init) : nil,
                         onSelect: { _ in })
        }
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(alignment: .top, spacing: metrics.gutter) {
            ForEach(0..<max(metrics.columns, 1) + 1, id: \.self) { _ in
              MediaCardView(card: Self.blankCard, caption: .always)
                .frame(width: metrics.cardWidth(in: layoutWidth))
            }
          }
          .padding(.vertical, Metrics.landscapeFocusPadding)
          .environment(\.mediaCardTitleFont, TypeScale.episodeCardTitle)
        }
        .pageContentMargins(fallback: pageInset)
        .scrollDisabled(true)
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .onGeometryChange(for: CGFloat.self) { proxy in
        proxy.size.width
      } action: { width in
        if width > 0 { railWidth = width }
      }
    }
  }
}
#endif

// MARK: - Episodes kino.pub does not have

/// Where an episode TMDB lists and kino.pub does not have stands, by its air date in
/// local calendar days. One rule for the card's badge, its lock and what Select says,
/// on the TVUIKit rail and the SwiftUI cards alike. Product rules (Sasha, 2026-10-03,
/// corner rule 2026-10-04): the corner holds the date while the episode is ahead
/// («Позже» with no date) and the lock once it has aired — never both.
enum MissingEpisodeAirState: Equatable {
  /// Air date ahead: the badge says when.
  case upcoming(Date)
  /// Aired today or up to `recentDays` ago and not uploaded yet.
  case justAired(Date, daysAgo: Int)
  /// Aired before that — kino.pub simply does not have it.
  case aired(Date)
  /// TMDB lists the episode without a date.
  case undated

  /// How far back an aired episode still gets its day on the card.
  static let recentDays = 3

  // `@MainActor` like the rail's date helpers it words itself with (a `View`'s statics).
  @MainActor
  init(airDate: Date?, now: Date = Date(), calendar: Calendar = .current) {
    guard let airDate else {
      self = .undated
      return
    }
    let days = SeasonsRailView.calendarDays(from: now, to: airDate, calendar: calendar)
    if days > 0 {
      self = .upcoming(airDate)
    } else if -days <= Self.recentDays {
      self = .justAired(airDate, daysAgo: -days)
    } else {
      self = .aired(airDate)
    }
  }

  /// The corner's date, capitalised because it starts the chip. Nil once the episode has
  /// aired.
  @MainActor var badgeText: String? { badge() }

  /// Aired, and kino.pub does not have it: the lock and «Недоступно» on the still (iOS, macOS).
  var isAired: Bool {
    switch self {
    case .justAired, .aired: true
    case .upcoming, .undated: false
    }
  }

  /// The caption's date on iOS / macOS: when it airs while it is ahead, when it aired once
  /// it has (the lock says the rest), «Позже» with none.
  @MainActor var captionDate: String? {
    switch self {
    case .upcoming, .undated: badgeText
    case .justAired(let date, _), .aired(let date): SeasonsRailView.airDateLabel(date)
    }
  }

  @MainActor
  func badge(now: Date = Date(), locale: Locale = .current) -> String? {
    switch self {
    case .upcoming(let date):
      return SeasonsRailView.airDateLabel(date, now: now, context: .beginningOfSentence, locale: locale)
    case .justAired, .aired:
      return nil
    case .undated:
      return "MediaItem_Later".localized
    }
  }

  /// The caption with the minute it airs, when the source knows it (TVmaze):
  /// «Завтра в 16:00 (MSK)». Otherwise `captionDate`.
  @MainActor func caption(withTime: Bool) -> String? {
    if withTime, case .upcoming(let date) = self {
      return SeasonsRailView.airDateLabel(date, context: .beginningOfSentence, withTime: true)
    }
    return captionDate
  }

  /// `message` with the minute it airs, when the source knows it.
  @MainActor func message(withTime: Bool) -> (text: String, systemImage: String)? {
    if withTime, case .upcoming(let date) = self {
      return (String(format: "MediaItem_AirsOn".localized,
                     SeasonsRailView.airDateLabel(date, withTime: true)), "clock")
    }
    return message
  }

  /// What pressing the card says, and the toast's glyph. Nil once it has aired: the press
  /// plays it from another source or opens «Где смотреть».
  @MainActor var message: (text: String, systemImage: String)? {
    switch self {
    case .upcoming(let date):
      return (String(format: "MediaItem_AirsOn".localized, SeasonsRailView.airDateLabel(date)), "clock")
    case .justAired, .aired:
      return nil
    case .undated:
      return ("MediaItem_NotAvailableYet".localized, "clock")
    }
  }
}

// MARK: - Missing seasons

/// One dark slot for whole seasons between kino.pub's last and the next announced
/// one — "Сезоны 6–13 · 2013–2021 · 120 эп." — instead of a strip of dead tabs.
private struct MissingSeasonsCard: View {
  let from: Int
  let to: Int
  let episodes: Int?
  let firstAir: Date?
  let lastAir: Date?
  var noun: EpisodeNoun = .episode
  /// Artwork height of the neighbouring episode cards, so the slot lines up with them.
  let stillHeight: CGFloat

  private var yearsText: String? {
    SeasonsRailView.yearsText(first: firstAir, last: lastAir)
  }

  private var subtitle: String? {
    var parts: [String] = []
    if let yearsText { parts.append(yearsText) }
    if let episodes { parts.append("\(episodes) \("MediaItem_EpisodesShort".localized(noun))") }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  var body: some View {
    VStack(spacing: 10) {
      Text(String(format: "MediaItem_SeasonsRange".localized, from, to))
        .font(TypeScale.cardTitle)
        .foregroundStyle(Color.Piratic.text)
        .multilineTextAlignment(.center)

      if let subtitle {
        Text(subtitle)
          .font(TypeScale.cardMeta)
          .foregroundStyle(Color.Piratic.subtitle)
          .multilineTextAlignment(.center)
      }
    }
    .padding(.horizontal, 0)
    .frame(maxWidth: .infinity)
    .frame(height: stillHeight)
    .background(
      RoundedRectangle(cornerRadius: Metrics.cardCornerRadius, style: .continuous)
        .fill(.tertiary)
    )
  }
}

/// What the episode Info sheet shows (Sasha, 2026-11-14; laid out again 2026-11-29).
struct EpisodeInfoContent: Equatable {
  /// The kino.pub episode the sheet is about: a late answer for another one is dropped.
  var episodeID: Int
  /// kino.pub's or TMDB's name, large at the top — it did not fit the bar's title.
  var name: String?
  /// «1 сезон, 6 серия», under the name.
  var numberLine: String = ""
  /// The episode in TMDB's numbering, for its pages elsewhere in the bar's «…».
  var tmdbSeason: Int? = nil
  var tmdbEpisode: Int? = nil
  /// On kino.pub or already aired: there is something to look for on other sources.
  var isOut = false
  /// Opened from a card whose own row had not come: built again from the row once it lands.
  var isPending = false
  /// The name in the original, after the numbers: «1 сезон, 6 серия · Pilot».
  var originalName: String? = nil
  /// The rail card's own caption: «4 окт.», «вчера», «4 окт. · Финал сезона».
  var dateLabel: String?
  /// The same date written out, with its weekday and the time when there is one:
  /// «16 ноября 2026, пн в 19:30».
  var fullDate: String?
  /// Each source's day (TMDB, TVmaze; MyShows' joins from `myShows`). Listed with their
  /// sources in place of `fullDate` when they name different days (Sasha 2026-12-02).
  var airDates: [EpisodeAirDate] = []
  /// The runtime in words, or the time left while under way: «7 мин», «Ещё 12 мин».
  var fullRuntime: String?
  /// What `fullRuntime` is worked out from.
  var durationSeconds: Int? = nil
  var isWatched = false
  /// Frames: the rail card's picture, then TMDB's others when they come.
  var stills: [URL]
  /// File names already in `stills` — the worker's still is usually TMDB's first frame
  /// under another URL.
  var stillNames: Set<String> = []
  /// The worker's name for the file behind the rail card's picture, which the row starts with
  /// (`X-Piratic-File`). Nil when the card's copy came without one.
  var cardStillFile: String? = nil
  /// The same name for kino.pub's frame: the card may be showing that one.
  var kinopubStillFile: String? = nil
  /// kino.pub's own frame of the episode. It joins the row after TMDB's frames, so both
  /// are there to look at (Sasha 2026-12-02); before they come the worker's still stands
  /// in, and that may be this very frame.
  var kinopubStill: URL? = nil
  var synopsis: String?
  /// Who wrote the synopsis: «TMDB», «TVmaze».
  var synopsisSource: String? = nil
  /// TMDB's 0…10 average and its voters.
  var tmdbScore: Double?
  var tmdbVotes: Int?
  /// The title page's playback badges, for this episode's files and tracks.
  var playback: EpisodePlaybackBadges
  var audioLines: [String]
  var subtitleNames: [String]
  var qualityLines: [String]
  /// MyShows' own score and comments for the episode, once they arrive.
  var myShows: MyShowsEpisodeInfo? = nil
  /// IMDb's score and voters (the worker's copy of IMDb's datasets, with the card).
  var imdbScore: Double? = nil
  var imdbVotes: Int? = nil
  /// soap4.me's score as the worker stored it, there when the sheet opens.
  var storedSoapScore: Double? = nil
  var storedSoapVotes: Int? = nil
  /// TVmaze's viewers' average, with the episode list (no vote count).
  var tvmazeScore: Double? = nil
  /// soap4.me's score and comments for the episode, once they arrive.
  var soap4me: Soap4meEpisodeInfo? = nil
  /// Rotten Tomatoes' critics and Metacritic's users for the episode, once they arrive.
  var siteRatings: EpisodeSiteRatings? = nil
  /// Every other service's score the worker keeps for the episode (Trakt, MyAnimeList…).
  var serviceScores: [EpisodeServiceScore] = []

  /// IMDb's and soap4.me's numbers the title card carried for this episode.
  mutating func applyStoredScores(_ schedule: EpisodeSchedule?) {
    imdbScore = schedule?.imdbRating.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }
    imdbVotes = imdbScore == nil ? nil : schedule?.imdbVotes
    storedSoapScore = schedule?.soapRating.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }
    storedSoapVotes = storedSoapScore == nil ? nil : schedule?.soapVotes
    tvmazeScore = schedule?.tvmazeRating.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }
    serviceScores = schedule?.serviceScores ?? []
  }

  /// Settings › Spoilers: the episode is not started, so its frames arrive blurred.
  var blursStills = false

  mutating func addStills(_ frames: [URL]) {
    // The card's picture is usually one of these under the worker's URL (`/img/thumbnail/…`):
    // that frame takes its place at the head of the row, and the picture is not there twice.
    let twin = cardStillFile.flatMap { file in
      frames.first { StillImage.workerFileName(of: $0) == file }
    }
    // A picture TMDB does not have (TheTVDB's, a service's) stays, first as on the card.
    let isOnlyOnCard = cardStillFile != nil && twin == nil && cardStillFile != kinopubStillFile
    if !isOnlyOnCard { stills.removeAll { $0.path.contains("/img/thumbnail/") } }
    let ordered = [twin].compactMap { $0 } + frames.filter { $0 != twin }
    for frame in ordered where stillNames.insert(frame.lastPathComponent).inserted {
      stills.append(blursStills ? EpisodeSpoilers.blurred(frame) : frame)
    }
    if let kinopubStill, !stills.contains(kinopubStill) {
      stills.append(kinopubStill)
    }
  }

  /// IMDb's, TMDB's, MyShows', soap4.me's, Rotten Tomatoes' and Metacritic users' scores in the title line's marks.
  var scores: MediaScores {
    var extras: [MediaScores.Extra] = []
    if let rating = myShows?.rating, rating > 0 {
      extras.append(.init(source: .myShows, score: rating * 2, votes: myShows?.votes))
    }
    if let rating = soap4me?.rating {
      extras.append(.init(source: .soap4me, score: rating, votes: soap4me?.votes))
    } else if let rating = storedSoapScore {
      extras.append(.init(source: .soap4me, score: rating, votes: storedSoapVotes))
    }
    if let rating = tvmazeScore {
      extras.append(.init(source: .tvmaze, score: rating))
    }
    // The marks' colours as on the title page (MediaItemDetailSections.externalScoreItems).
    if let rt = siteRatings?.rottenTomatoes {
      let logo = MediaScoreLogo.Source.tomatometer(rt)
      // The marks print 0…10 as a percent (×10).
      extras.append(.init(source: logo, score: rt / 10, votes: siteRatings?.rottenTomatoesVotes))
    }
    if let mc = siteRatings?.metacriticUser {
      let logo: MediaScoreLogo.Source = mc >= 7.5 ? .metacriticUserFavorable
        : mc >= 5 ? .metacriticUser : .metacriticUserUnfavorable
      extras.append(.init(source: logo, score: mc, votes: siteRatings?.metacriticUserVotes))
    }
    // The worker's other services (Trakt, MyAnimeList…), each once, after the marks above.
    // A service the app has no mark for yet is kept with the episode, not shown.
    var shown = Set(extras.map(\.source))
    for service in serviceScores {
      guard let score = service.score, let raw = service.logo,
            let logo = MediaScoreLogo.Source(rawValue: raw),
            logo != .imdb, logo != .tmdb, !shown.contains(logo) else { continue }
      extras.append(.init(source: logo, score: score, votes: service.votes))
      shown.insert(logo)
    }
    return MediaScores(imdb: imdbScore ?? serviceScores.first(where: { $0.source == "imdb" })?.score,
                       imdbVotes: imdbScore != nil ? imdbVotes : serviceScores.first(where: { $0.source == "imdb" })?.votes,
                       tmdb: tmdbScore, tmdbVotes: tmdbVotes,
                       extras: extras)
  }

  /// The runtime, before the badges, written out everywhere: «✓ 40 мин», «Ещё 12 мин»
  /// (Sasha, 2026-11-30: the iPhone's «40м» had the room, and the line wraps when not).
  @MainActor var runtimeText: Text? {
    let mark = Image(systemName: "checkmark")
    return switch (isWatched, fullRuntime) {
    case (true, let runtime?): Text("\(mark) \(runtime)")
    case (true, nil): Text(mark)
    case (false, let runtime?): Text(verbatim: runtime)
    case (false, nil): nil
    }
  }

  /// The date, after the badges, written out with the time when there is one:
  /// «16 ноября 2026, 19:30».
  var dateText: String? { fullDate ?? dateLabel }

  /// «4 декабря 2026, пт · TVmaze (Paramount+), MyShows» and «6 декабря 2026, вс · TMDB»:
  /// one line a day, earliest first — only when the sources disagree.
  @MainActor var airDateSourceLines: [String] {
    var all = airDates
    if let day = myShows?.airDate { all.append(EpisodeAirDate(source: "MyShows", date: day)) }
    return all.disagreeingDays().map { group in
      let names = group.entries
        .map { entry in entry.network.map { "\(entry.source) (\($0))" } ?? entry.source }
        .joined(separator: ", ")
      // A source that knows the minute keeps it: «7 декабря 2026, пн в 05:00 · TVmaze».
      let timed = group.entries.first(where: \.hasTime)
      let date = SeasonsRailView.fullAirDate(timed?.date ?? group.day, withTime: timed != nil)
      return "\(date) · \(names)"
    }
  }
}

/// The title page's playback badges for one episode: quality, the voice it opens with,
/// its kind, CC (`MediaItemHeroView.playbackLine`, one format everywhere).
struct EpisodePlaybackBadges: Equatable {
  var quality: [String] = []
  /// «Рус», and the studio after it (`OpeningVoice`).
  var languages: [String] = []
  var studio: String?
  var voicing: String?
  var captions = false

  var isEmpty: Bool { quality.isEmpty && languages.isEmpty && studio == nil && voicing == nil && !captions }

  /// None: an episode kino.pub does not have.
  init() {}

  /// `episode` stamped with its series, whose remembered voice counts.
  @MainActor
  init(episode: Episode, languages titleLanguages: TitleLanguages = TitleLanguages()) {
    let tracks = episode.audioTracks
    if MediaItemDisplayPreferences.showQualityBadges {
      // By the width too: a wide 4K picture is 3840×1740, and read «HD» here while the line
      // above Play said «4K» («Гарри Поттер», 2026-12-25).
      let files = episode.files
      if files.contains(where: { $0.h >= 2160 || $0.w >= 3840 }) {
        quality.append("4K")
      } else if files.contains(where: { $0.h >= 720 || $0.w >= 1280 }) {
        quality.append("HD")
      } else if files.contains(where: { $0.h > 0 }) {
        quality.append("SD")
      }
      if tracks.contains(where: \.isAudioDescription) { quality.append("AD") }
    }
    var seen = Set<String>()
    let viewer = mediaItemPreferredLanguages().map(SubtitleTracks.languageKey).filter { seen.insert($0).inserted }
    let voice = OpeningVoice(of: episode, tracks: tracks, languages: titleLanguages)
    languages = [voice?.language].compactMap { $0 }
    studio = voice?.studio
    voicing = MediaItemDisplayPreferences.showVoicingBadges ? voice?.voicing : nil
    if MediaItemDisplayPreferences.showCaptionsBadge {
      let subtitleKeys = Set(SubtitleTracks.catalog(episode.subtitles).map { SubtitleTracks.languageKey($0.lang) })
      captions = viewer.contains(where: subtitleKeys.contains)
    }
  }
}

/// Full name, synopsis, scores and badges, frames, MyShows' comments, then sound,
/// subtitles and picture (Sasha, 2026-11-29).
struct EpisodeInfoPopupContent: View {
  let content: EpisodeInfoContent
  /// Its plot stands before the comments on tvOS, which has no «Сериал» tab.
  var series: SeriesInfoPopupContent.Model? = nil
  /// Opens the episode's «Где смотреть». Nil: no button.
  var onWhereToWatch: (() -> Void)? = nil
  /// Marks the episode watched, or takes the mark off. Nil: no check.
  var onToggleWatched: (() -> Void)? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
        InfoPopupHeading(title: content.name ?? content.numberLine,
                         subtitle: numbersLine)

        if let synopsis = content.synopsis {
          InfoPopupDescription(text: synopsis, source: content.synopsisSource)
        }

        scoresAndBadges
      }
      .infoPopupStop()

#if !os(tvOS)
      if onWhereToWatch != nil || onToggleWatched != nil {
        EpisodeInfoActions(isWatched: content.isWatched, onWhereToWatch: onWhereToWatch,
                           onToggleWatched: onToggleWatched)
      }
#endif

      if !content.stills.isEmpty {
        EpisodeFramesRow(stills: content.stills,
                         title: content.name ?? content.numberLine,
                         subtitle: [content.name == nil ? nil : content.numberLine.nilIfEmpty, "TMDB"]
                           .compactMap { $0 }.joined(separator: " · "))
      }

#if !os(tvOS)
      if let comments = EpisodeComments(myShows: content.myShows, soap4me: content.soap4me) {
        comments
      }
#endif

      if !content.audioLines.isEmpty {
        InfoPopupSection(Text("Audio")) {
          Text(verbatim: content.audioLines.joined(separator: "\n"))
            .font(InfoPopupMetrics.bodyFont)
            .foregroundStyle(Color.Piratic.text)
            .fixedSize(horizontal: false, vertical: true)
        }
        .infoPopupStop()
      }

      if !content.subtitleNames.isEmpty {
        InfoPopupSection(Text("Subtitles")) {
          Text(verbatim: content.subtitleNames.joined(separator: ", "))
            .font(InfoPopupMetrics.bodyFont)
            .foregroundStyle(Color.Piratic.text)
            .fixedSize(horizontal: false, vertical: true)
        }
        .infoPopupStop()
      }

      if !content.qualityLines.isEmpty {
        InfoPopupSection(Text("MediaItem_SpecVideo")) {
          Text(verbatim: content.qualityLines.joined(separator: "\n"))
            .font(InfoPopupMetrics.bodyFont)
            .foregroundStyle(Color.Piratic.text)
            .fixedSize(horizontal: false, vertical: true)
        }
        .infoPopupStop()
      }

#if os(tvOS)
      // The hero opens this popup while it shows the episode's words: the series' own are here.
      if let series, !series.plot.isEmpty {
        InfoPopupSection(Text("MediaItem_InfoTabSeries")) {
          InfoPopupDescription(text: series.plot, source: series.source,
                               extras: series.summary.mediaItem.plotExtras)
        }
        .infoPopupStop()
      }
      // Last: every comment is here, a popular episode has a hundred, and nothing under them
      // could be reached with the remote.
      if let comments = EpisodeComments(myShows: content.myShows, soap4me: content.soap4me) {
        comments
      }
#endif
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// «1 сезон, 6 серия · Pilot» under the name; just the numbers when the name is missing
  /// (they are the heading then).
  private var numbersLine: String? {
    let numbers = content.name == nil ? nil : content.numberLine.nilIfEmpty
    let parts = [numbers, content.originalName].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// The title page's two lines, the episode's own: scores with their marks, then the
  /// runtime, the playback badges and the date (Sasha, 2026-11-29).
  @ViewBuilder
  private var scoresAndBadges: some View {
    let scores = content.scores
    let badges = content.playback
    let runtime = content.runtimeText
    let sourceDates = content.airDateSourceLines
    // Sources that disagree list their days below instead of one date in the line.
    let date = sourceDates.isEmpty ? content.dateText : nil
    if scores.hasDisplayableScore || !badges.isEmpty || runtime != nil || date != nil || !sourceDates.isEmpty {
      VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing * 0.4) {
        if scores.hasDisplayableScore {
          // The scores' layout tells no baseline; its lines are as high as this label.
          HStack(alignment: .top, spacing: MediaItemHeroView.metaSpacing) {
            OverallScoreLabel(scores: scores)
            MediaScoresView(scores, showsVotes: true, phoneLine: true, phoneLineAllCounts: true, wraps: true)
          }
        }
        // Wraps rather than drop the voice or the date on a narrow sheet.
        AboutFlowLayout(spacing: MediaItemHeroView.metaSpacing, lineSpacing: 6) {
          if let runtime {
            runtime.lineLimit(1)
          }
          if !badges.isEmpty {
            playbackBadges(badges)
          }
          if let date {
            Text(verbatim: date).lineLimit(1)
          }
        }
        ForEach(sourceDates, id: \.self) { line in
          Text(verbatim: line)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .font(InfoPopupMetrics.subtitleFont)
      .foregroundStyle(Color.Piratic.subtitle)
    }
  }

  private func playbackBadges(_ badges: EpisodePlaybackBadges) -> some View {
    HStack(spacing: MediaItemHeroView.metaSpacing) {
      if !badges.quality.isEmpty {
        MediaBadgeImages(badges.quality)
      }
      if !badges.languages.isEmpty || badges.studio != nil {
        HStack(spacing: MediaItemHeroView.glyphSpacing) {
          Image(systemName: MediaItemHeroView.voicingSymbol)
          Text(verbatim: (badges.languages + [badges.studio].compactMap { $0 }).joined(separator: " "))
        }
      }
      if let voicing = badges.voicing {
        if let asset = MediaItemHeroView.voicingBadgeAssets[voicing] {
          MediaBadgeImages([asset])
        } else {
          PlaybackTag(voicing)
        }
      }
      if badges.captions {
        MediaBadgeImages(["CC"])
      }
    }
    .lineLimit(1)
    .fixedSize()
  }
}

/// The card's «★ 8.4» in front of the services it is made of; nothing where there is one.
private struct OverallScoreLabel: View {
  let scores: MediaScores

  var body: some View {
    if let score = SeasonsRailView.overallScore(scores, preference: .current) {
      EpisodeScoreLabel(score.value)
        .fontWeight(.semibold)
        .foregroundStyle(Color.Piratic.text)
        .fixedSize()
    }
  }
}

#if !os(tvOS)
/// «Где смотреть» and the watched check, over the sheet's whole width. One of them has its
/// words, the other is a circle as in the hero: «Где смотреть» until the episode is watched,
/// then the check (Sasha, 2026-12-26).
struct EpisodeInfoActions: View {
  let isWatched: Bool
  var onWhereToWatch: (() -> Void)?
  var onToggleWatched: (() -> Void)?

#if os(macOS)
  @ScaledMetric(relativeTo: .body) private var height: CGFloat = 34
#else
  @ScaledMetric(relativeTo: .body) private var height: CGFloat = 44
#endif
  private static let spacing: CGFloat = 8

  var body: some View {
    piraticGlassGroup(spacing: Self.spacing) {
      HStack(spacing: Self.spacing) {
        if let onWhereToWatch {
          button("MediaItem_WhereToWatch".localized, symbol: "magnifyingglass",
                 showsTitle: !isWatched || onToggleWatched == nil, action: onWhereToWatch)
            .accessibilityIdentifier("piratic.episodeInfo.whereToWatch")
        }
        if let onToggleWatched {
          button((isWatched ? "Watched" : "MediaAction_MarkWatchedMenu").localized, symbol: "checkmark",
                 showsTitle: isWatched || onWhereToWatch == nil, action: onToggleWatched)
            .accessibilityAddTraits(isWatched ? .isSelected : [])
            .accessibilityIdentifier("piratic.episodeInfo.watched")
        }
      }
    }
    .animation(.smooth(duration: 0.35), value: isWatched)
  }

  private func button(_ title: String, symbol: String, showsTitle: Bool,
                      action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 6) {
        // The label says it; the checkmark's own trait called an unwatched episode «selected».
        Image(systemName: symbol)
          .accessibilityHidden(true)
        if showsTitle {
          Text(verbatim: title)
            .lineLimit(1)
            // Gone before the button is a circle, there once it has the room.
            .transition(.asymmetric(insertion: .opacity.animation(.easeIn(duration: 0.2).delay(0.12)),
                                    removal: .opacity.animation(.easeOut(duration: 0.12))))
        }
      }
      .font(.body.weight(.medium))
      .foregroundStyle(Color.Piratic.text)
      .padding(.horizontal, showsTitle ? 14 : 0)
      .frame(maxWidth: showsTitle ? .infinity : height)
      .frame(height: height)
      // The words travel with their button and end at its edge: on their own they stayed
      // where they were and lay over the other button's.
      .geometryGroup()
      .clipShape(.capsule)
      .contentShape(.capsule)
      .piraticGlass(in: .capsule, interactive: true)
    }
    .buttonStyle(.plain)
    .help(title)
    .accessibilityLabel(Text(verbatim: title))
  }
}

struct InfoRateButton: View {
  let score: Int?
  let action: () -> Void

  var body: some View {
    Button(action: action) { RateLabel(score: score) }
      .buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .controlSize(.large)
      .accessibilityIdentifier("piratic.info.rate")
  }
}
#endif

/// The season's tab, as TMDB's page of the season (Sasha, 2026-12-02): its name large,
/// «10 серий · 2020–2021», the season's scores, its description, its posters, when and where
/// it aired, the people who made it, then its episodes.
struct SeasonInfoPopupContent: View {
  let info: SeasonsRailView.SeasonCardInfo
  var ownScore: Int? = nil
  var onRate: (() -> Void)? = nil
  /// The season's cast and videos (`SeasonPopupCompany`), in place of the names in words.
  var company: AnyView? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
        InfoPopupHeading(title: info.title, subtitle: SeasonsRailView.detailsSubtitle(info))
        if info.scores.hasDisplayableScore {
          VStack(alignment: .leading, spacing: 4) {
            // Four scores with their counts can be wider than the sheet, and a wider row pushed
            // the whole tab's inset in: the counts go first, then the row is cut at the edge.
            ViewThatFits(in: .horizontal) {
              HStack(spacing: MediaItemHeroView.metaSpacing) {
                OverallScoreLabel(scores: info.scores)
                MediaScoresView(info.scores, showsVotes: true, phoneLine: true, phoneLineAllCounts: true)
              }
              HStack(spacing: MediaItemHeroView.metaSpacing) {
                OverallScoreLabel(scores: info.scores)
                MediaScoresView(info.scores, showsVotes: false, phoneLine: true)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            if info.scores.imdb != nil {
              Text(verbatim: "MediaItem_SeasonIMDbByEpisodes".localized(info.noun))
                .font(.caption)
                .foregroundStyle(Color.Piratic.subtitle)
            }
          }
        }
#if !os(tvOS)
        if let onRate { InfoRateButton(score: ownScore, action: onRate) }
#endif
        if let overview = info.overview ?? info.details?.overview {
          InfoPopupDescription(text: overview, source: "TMDB")
        }
      }
      .infoPopupStop()
      if !info.posters.isEmpty {
        EpisodeFramesRow(stills: info.posters, title: info.title, subtitle: "TMDB", aspect: .poster)
      }
      let facts = Self.facts(info)
      if !facts.isEmpty {
        InfoPopupSection(Text("Information")) {
          ForEach(facts, id: \.label) { fact in
            InfoPopupFact(Text(verbatim: fact.label), value: fact.value)
          }
        }
        .infoPopupStop()
      }
      if let company {
        company
      } else if let details = info.details {
        SeasonPeopleText(details: details)
          .infoPopupStop()
      }
      if !info.episodeLines.isEmpty {
        InfoPopupSection(Text(verbatim: "Episodes".localized(info.noun))) {
          VStack(alignment: .leading, spacing: 8) {
            // A few rows to a stop on tvOS: a long season is taller than the popup.
            ForEach(Array(stride(from: 0, to: info.episodeLines.count, by: Self.linesPerStop)), id: \.self) { start in
              VStack(alignment: .leading, spacing: 8) {
                ForEach(info.episodeLines.dropFirst(start).prefix(Self.linesPerStop)) { line in
                  row(line)
                }
              }
              .infoPopupStop()
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private static let linesPerStop = 6

  typealias Fact = (label: String, value: String)

  /// «Дата выхода · 30 ноября 2026», «Телесеть · Prime Video».
  static func facts(_ info: SeasonsRailView.SeasonCardInfo) -> [Fact] {
    var rows: [Fact] = []
    if let date = info.premiere ?? info.details?.airDate {
      rows.append(("Air Date".localized, SeasonsRailView.absoluteAirDate(date, fullMonth: true)))
    }
    let networks = info.networks.map(\.name)
    if !networks.isEmpty {
      rows.append(((networks.count == 1 ? "SeasonInfo_Network" : "SeasonInfo_Networks").localized,
                   networks.joined(separator: ", ")))
    }
    return rows
  }

  /// The season's key people as TMDB credits them for the season itself, the most episodes
  /// first: «В ролях», then directing, writing, producing, camera, editing, music.
  static func people(_ details: SeasonDetails) -> [Fact] {
    let shown = 6
    func names(_ credits: [SeasonDetails.Credit]) -> [String] {
      var seen = Set<String>()
      return credits.compactMap { seen.insert($0.name).inserted ? $0.name : nil }
    }
    var rows: [Fact] = []
    let cast = names(details.cast)
    if !cast.isEmpty {
      rows.append(("Starring.short".localized, cast.prefix(shown).joined(separator: ", ")))
    }
    for group in crewGroups {
      let people = names(details.crew.filter { group.jobs.contains($0.part ?? "") })
      guard !people.isEmpty else { continue }
      rows.append(((people.count == 1 ? group.one : group.many).localized,
                   people.prefix(shown).joined(separator: ", ")))
    }
    return rows
  }

  /// The jobs worth naming, in the order they are named.
  nonisolated static let crewGroups: [(jobs: Set<String>, one: String, many: String)] = [
    (["Director", "Co-Director", "Series Director"], "Person_Role_Director", "MediaItem_Directors"),
    (["Writer", "Screenplay", "Teleplay", "Story", "Novel", "Author", "Head Writer"],
     "Person_Role_Writer", "SeasonInfo_Writers"),
    (["Executive Producer"], "SeasonInfo_ExecutiveProducer", "SeasonInfo_ExecutiveProducers"),
    (["Producer", "Co-Producer", "Series Producer"], "Person_Role_Producer", "SeasonInfo_Producers"),
    (["Director of Photography", "Cinematography"], "Person_Role_Cinematographer", "SeasonInfo_Cinematographers"),
    (["Editor"], "Person_Role_Editor", "SeasonInfo_Editors"),
    (["Original Music Composer", "Composer", "Music"], "Person_Role_Composer", "SeasonInfo_Composers"),
  ]

  /// «3  Название             16 нояб. ✓»; dimmed when kino.pub does not have it.
  private func row(_ line: SeasonEpisodeLine) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(verbatim: "\(line.number)")
        .monospacedDigit()
        .foregroundStyle(Color.Piratic.subtitle)
        .frame(minWidth: 24, alignment: .trailing)
      Text(verbatim: line.name ?? EpisodeText(season: nil, number: line.number, noun: info.noun).formatted(.long))
        .foregroundStyle(Color.Piratic.text)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let date = line.date {
        Text(verbatim: date)
          .foregroundStyle(Color.Piratic.subtitle)
      }
      if line.isWatched {
        Image(systemName: "checkmark")
          .foregroundStyle(Color.Piratic.subtitle)
      }
    }
    .font(InfoPopupMetrics.bodyFont)
    .lineLimit(1)
    .opacity(line.isAvailable ? 1 : 0.5)
  }
}

/// The season's people in words: «В ролях», «Режиссёры»…
struct SeasonPeopleText: View {
  let details: SeasonDetails

  var body: some View {
    let people = SeasonInfoPopupContent.people(details)
    if !people.isEmpty {
      InfoPopupSection(Text("MediaItem_CastAndCrew")) {
        ForEach(people, id: \.label) { fact in
          InfoPopupFact(Text(verbatim: fact.label), value: fact.value)
        }
      }
    }
  }
}

/// One episode in the season tab's list.
struct SeasonEpisodeLine: Equatable, Identifiable {
  let id: Int
  let number: Int
  let name: String?
  let date: String?
  let isWatched: Bool
  let isAvailable: Bool
}

/// A short row of the episode's frames — not one still across the sheet: TMDB's frames
/// are small, and stretched they showed it (Sasha, 2026-11-29). iPhone, iPad and Mac
/// scroll it; tvOS shows three and a bit. Each opens the full-screen gallery.
/// Also a person's portraits in their Info (`aspect: .poster`).
struct EpisodeFramesRow: View {
  let stills: [URL]
  /// The gallery's bar: the episode's name, then its numbers and the source.
  let title: String
  let subtitle: String?
  var aspect: CardAspect = .landscape

#if os(tvOS)
  private static let visibleFrames = 10
  private static let frameSpan = 3
  private static let spacing: CGFloat = 32
  /// Room for the focused frame's lift inside the row, taken back outside it.
  private static let liftRoom: CGFloat = 72
#else
  /// Two and a half frames across the sheet: the half says there is more.
  private static let visibleFrames = 5
  private static let frameSpan = 2
  private static let spacing: CGFloat = 8
#endif

  var body: some View {
#if os(tvOS)
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Self.spacing) {
        ForEach(stills.indices, id: \.self) { index in
          Button {
            galleryIndex = index
            galleryOpen = true
          } label: { frame(stills[index], at: index) }
            .buttonStyle(.card)
            .focused($focusedFrame, equals: index)
            .containerRelativeFrame(.horizontal, count: Self.visibleFrames, span: Self.frameSpan,
                                    spacing: Self.spacing)
            .accessibilityLabel(Text(verbatim: "\(title), \(index + 1) / \(stills.count)"))
            .accessibilityIdentifier("piratic.info.frame.\(index)")
        }
      }
      .padding(.vertical, Self.liftRoom)
    }
    .contentMargins(.horizontal, InfoPopupMetrics.padding, for: .scrollContent)
    .modifier(loadsFramesSeen)
    .padding(.horizontal, -InfoPopupMetrics.padding)
    .padding(.vertical, -Self.liftRoom)
    .focusSection()
    // Down from the text goes to the first frame, not the one under the text's middle; later
    // to the one opened last.
    .defaultFocus($focusedFrame, galleryIndex, priority: .userInitiated)
    // The page's own gallery. UIKit gives the focus back to the frame that opened it.
    .fullScreenCover(isPresented: $galleryOpen) {
      TVImageGallery(items: stills.map { GalleryImage(url: Self.fullSize($0), previewURL: $0) },
                     initialIndex: galleryIndex, title: title)
        .ignoresSafeArea()
    }
#else
    ScrollViewReader { proxy in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Self.spacing) {
          ForEach(stills.indices, id: \.self) { index in
            Button {
              galleryIndex = index
              galleryOpen = true
            } label: { frame(stills[index], at: index) }
              .buttonStyle(.plain)
              .imageGallerySource(index: index, in: galleryNamespace,
                                  cornerRadius: InfoPopupMetrics.frameCornerRadius)
              .containerRelativeFrame(.horizontal, count: visibleFrames, span: Self.frameSpan,
                                      spacing: Self.spacing)
              .id(index)
          }
        }
      }
      .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
      // Edge to edge like every rail: out to the sheet's sides, the first frame on the
      // sheet's margin, cut only by the sheet (Sasha, 2026-11-29).
      .contentMargins(.horizontal, InfoPopupMetrics.padding, for: .scrollContent)
      .modifier(loadsFramesSeen)
      .padding(.horizontal, -InfoPopupMetrics.padding)
      // The frame the gallery is on stays in view, so it closes back into it.
      .onChange(of: galleryIndex) { _, now in
        guard galleryOpen else { return }
        // Only as far as it takes: an anchor scrolled the tapped one to the middle
        // under the picture as it flew out.
        proxy.scrollTo(now)
      }
    }
    // Over everything, a frame at a time, out of the tapped frame (Sasha, 2026-11-30).
    .imageGallery(isPresented: $galleryOpen,
                  images: stills.map { GalleryImage(url: Self.fullSize($0), previewURL: $0) },
                  index: $galleryIndex,
                  title: title,
                  subtitle: subtitle,
                  transition: galleryNamespace)
#endif
  }

  private var loadsFramesSeen: FramesSeen {
    FramesSeen(count: stills.count) { last in
      let through = last + Self.loadsAhead
      if through > loadedThrough { loadedThrough = through }
    }
  }

  /// Tells the last frame on screen. One reading for the row, settled: a popup is first laid out
  /// far too narrow, where every frame is on screen, and each frame's own
  /// `onScrollVisibilityChange` said so in the same frame it took it back («onScrollVisibility
  /// action tried to update multiple times per frame», 2027-01-02).
  private struct FramesSeen: ViewModifier {
    let count: Int
    let action: (Int) -> Void

    func body(content: Content) -> some View {
      content.onSettledScroll(for: Int.self) { [count] geometry in
        guard count > 0, geometry.contentSize.width > 0 else { return 0 }
        let frame = geometry.contentSize.width / CGFloat(count)
        return min(max(Int(geometry.visibleRect.maxX / frame), 0), count - 1)
      } action: { action($0) }
    }
  }

  /// Frames asked for past the last one seen.
  private static let loadsAhead = 2
  /// The last frame whose picture is asked for: those the sheet opens on and the next ones.
  /// The whole row used to go out at once, 17 pictures over one connection with the first
  /// frames behind the ones off screen: those timed out and stood grey until the sheet was
  /// closed (Sasha's Mac, 2027-01-01).
  @State private var loadedThrough = 4
  @State private var galleryOpen = false
  @State private var galleryIndex = 0
#if os(tvOS)
  @FocusState private var focusedFrame: Int?
#else
  @Namespace private var galleryNamespace

  /// Portraits are narrower: three and a half across instead of two and a half.
  private var visibleFrames: Int { aspect == .poster ? 7 : Self.visibleFrames }
#endif

  /// TMDB's frame at its own size (they are 1280–1920 wide; the row asks for w780).
  static func fullSize(_ url: URL) -> URL {
    // Any TMDB width: the rail's own still is w300.
    URL(string: url.absoluteString.replacingOccurrences(
      of: #"/t/p/w\d+/"#, with: "/t/p/original/", options: .regularExpression)) ?? url
  }

  private func frame(_ url: URL, at index: Int) -> some View {
    ArtworkPlate()
      .aspectRatio(aspect.ratio, contentMode: .fit)
      .overlay {
        CachedRemoteImage(url: index <= loadedThrough ? url : nil, contentMode: .fill)
      }
      .clipShape(RoundedRectangle(cornerRadius: InfoPopupMetrics.frameCornerRadius, style: .continuous))
  }
}

/// A few comments under the app's own section header — the title, its count, a chevron
/// (Sasha, 2026-12-01: the header was as big as the episode's name). The header opens all
/// of them: pushed in the sheet on iPhone and iPad, so ✕ turns into Back and the bar says
/// what is shown; a sheet of its own on the Mac. tvOS has no second layer: all of them here.
/// One list of every service, the most liked first, with no service in its title (Sasha,
/// 2026-12-26: «не надо делить… мол майшоус только»). Lines between the comments, no faces:
/// those are in the whole list.
private struct EpisodeComments: View {
  private let title = String(localized: "MediaItem_EpisodeComments")
  let count: Int
  let comments: [Review]
  /// MyShows' own, by its comments' ids.
  let replies: [Int: [Review]]
  /// The episode's comments on MyShows. soap4.me's page opens for subscribers only.
  let page: URL?

  init?(myShows: MyShowsEpisodeInfo?, soap4me: Soap4meEpisodeInfo?) {
    let myShows = myShows.flatMap { $0.comments.isEmpty ? nil : $0 }
    let soap4me = soap4me.flatMap { $0.comments.isEmpty ? nil : $0 }
    let all = (myShows?.comments ?? []) + (soap4me?.comments ?? [])
    guard !all.isEmpty else { return nil }
    comments = all.enumerated().sorted {
      let (first, second) = (Self.liked($0.element), Self.liked($1.element))
      return first == second ? $0.offset < $1.offset : first > second
    }.map(\.element)
    count = max(myShows?.commentsCount ?? 0, myShows?.comments.count ?? 0)
      + max(soap4me?.commentsCount ?? 0, soap4me?.comments.count ?? 0)
    replies = myShows?.replies ?? [:]
    page = myShows?.page
  }

  private static func liked(_ comment: Review) -> Int { comment.helpfulVotes - comment.unhelpfulVotes }

  /// Comments in the episode's sheet itself; the rest behind the header.
  private static let shownInSheet = 5

#if os(macOS)
  @State private var showsAll = false
#endif

  var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing * 0.75) {
      header
      ForEach(Array(shown.enumerated()), id: \.element.id) { index, comment in
        if index > 0 { Divider() }
        EpisodeCommentRow(comment: comment, replies: replies, page: page, showsAvatar: false)
          .infoPopupStop()
      }
    }
  }

  private var shown: [Review] {
#if os(tvOS)
    comments
#else
    Array(comments.prefix(Self.shownInSheet))
#endif
  }

  private var sectionHeader: SectionHeader {
    SectionHeader(title: title, count: count > 0 ? count.formatted() : nil, showsChevron: hasMore)
  }

  /// The header leads somewhere only when there is more than the sheet shows, or a page.
  private var hasMore: Bool {
#if os(tvOS)
    false
#else
    comments.count > Self.shownInSheet || page != nil
#endif
  }

  @ViewBuilder
  private var header: some View {
#if os(iOS) || os(visionOS)
    if hasMore {
      NavigationLink {
        EpisodeCommentsPage(title: title, comments: comments, replies: replies, page: page)
      } label: {
        sectionHeader
      }
      .buttonStyle(.plain)
    } else {
      sectionHeader
    }
#elseif os(macOS)
    if hasMore {
      Button { showsAll = true } label: { sectionHeader }
        .buttonStyle(.plain)
        .sheet(isPresented: $showsAll) {
          InfoPopupView(title: Text(verbatim: title), pageLink: page.map(myShowsPageLink)) {
            EpisodeCommentsList(comments: comments, replies: replies, page: page)
          }
          .frame(idealWidth: InfoPopupMetrics.maxWidth)
          .pageColorScheme()
        }
    } else {
      sectionHeader
    }
#else
    sectionHeader
#endif
  }
}

#if !os(tvOS)
/// Every comment fetched, pushed in the episode's sheet; Back returns to the episode.
private struct EpisodeCommentsPage: View {
  let title: String
  let comments: [Review]
  let replies: [Int: [Review]]
  let page: URL?

  var body: some View {
    ScrollView(.vertical) {
      EpisodeCommentsList(comments: comments, replies: replies, page: page)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, InfoPopupMetrics.padding)
        .padding(.vertical, InfoPopupMetrics.padding * 0.5)
    }
    .navigationTitle(Text(verbatim: title))
#if os(iOS) || os(visionOS)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let page {
        ToolbarItem(placement: .primaryAction) { myShowsPageLink(page) }
      }
    }
#endif
  }
}

/// The episode's comments on MyShows, the arrow in the bar's corner over the comments and
/// over one opened whole (Sasha, 2026-12-25).
@MainActor
private func myShowsPageLink(_ page: URL) -> InfoPopupPageLink {
  InfoPopupPageLink(Text("MediaItem_MyShowsAllComments"), url: page)
}

private struct EpisodeCommentsList: View {
  let comments: [Review]
  let replies: [Int: [Review]]
  let page: URL?

  var body: some View {
    LazyVStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      ForEach(comments) { comment in
        EpisodeCommentRow(comment: comment, replies: replies, page: page)
      }
    }
  }
}
#endif

/// One comment as the reviews show it (Sasha, 2026-12-01): the author's picture, name and
/// date, the text, the votes and the replies. No chevron: the comment itself opens whole,
/// with its replies under it.
private struct EpisodeCommentRow: View {
  let comment: Review
  let replies: [Review]
  /// The episode's comments on the service this one is from.
  let page: URL?
  let showsAvatar: Bool

  /// - Parameters:
  ///   - replies: MyShows' for the whole episode, by its comments' ids.
  ///   - page: MyShows' too.
  init(comment: Review, replies: [Int: [Review]], page: URL?, showsAvatar: Bool = true) {
    let isMyShows = comment.source == .myShows
    self.comment = comment
    self.replies = isMyShows ? comment.sourceId.flatMap { replies[$0] } ?? [] : []
    self.page = isMyShows ? page : nil
    self.showsAvatar = showsAvatar
  }

#if os(macOS)
  @State private var showsWhole = false
#endif

  /// Lines of a comment before it is cut and opened whole.
  private static let previewLines = 4

  var body: some View {
#if os(tvOS)
    EpisodeCommentView(comment: comment, lineLimit: nil, showsAvatar: showsAvatar)
#elseif os(iOS) || os(visionOS)
    NavigationLink {
      ScrollView(.vertical) {
        whole
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(InfoPopupMetrics.padding)
      }
      .navigationTitle(Text("MediaItem_CommentTitle"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if let page {
          ToolbarItem(placement: .primaryAction) { myShowsPageLink(page) }
        }
      }
    } label: {
      EpisodeCommentView(comment: comment, lineLimit: Self.previewLines, showsAvatar: showsAvatar)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
#else
    Button { showsWhole = true } label: {
      EpisodeCommentView(comment: comment, lineLimit: Self.previewLines, showsAvatar: showsAvatar)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .popover(isPresented: $showsWhole, arrowEdge: .trailing) {
      ScrollView(.vertical) {
        whole
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(InfoPopupMetrics.padding)
      }
      .frame(width: InfoPopupMetrics.maxWidth * 0.7)
      .frame(maxHeight: InfoPopupMetrics.maxWidth)
    }
#endif
  }

#if !os(tvOS)
  /// The comment whole, then its replies, answers to answers too, oldest first.
  private var whole: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
#if os(macOS)
      // The popover has no bar: its top corner is the end of the comment's first line.
      EpisodeCommentView(comment: comment, lineLimit: nil, pageLink: page.map(myShowsPageLink))
#else
      EpisodeCommentView(comment: comment, lineLimit: nil)
#endif
      if !replies.isEmpty {
        InfoPopupSection(Text("MediaItem_ReviewReplies")) {
          VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing * 0.75) {
            ForEach(replies) { reply in
              EpisodeCommentView(comment: reply, lineLimit: nil)
            }
          }
        }
      }
    }
  }
#endif
}

/// Picture, name and date, the text, the reactions — the review card's parts, at the
/// sheet's sizes.
private struct EpisodeCommentView: View {
  let comment: Review
  let lineLimit: Int?
  var showsAvatar = true
  /// Where the comment is on the web, at the first line's end.
  var pageLink: InfoPopupPageLink? = nil

  @Environment(\.locale) private var locale
  @ScaledMetric(relativeTo: .body) private var avatarDiameter: CGFloat = 36

  var body: some View {
    let presentation = ReviewPresentation(comment, locale: locale)
    HStack(alignment: .top, spacing: 10) {
      if showsAvatar {
        CastAvatarView(name: comment.author, photoURL: comment.authorAvatar,
                       style: .circle, diameter: avatarDiameter)
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 4) {
        byline
        // One paragraph, Markdown read: a comment that opens with blank lines left an
        // empty row, and «~~…~~» showed raw (Sasha, 2026-11-29).
        Text(lineLimit == nil ? presentation.body : presentation.previewText)
          .font(InfoPopupMetrics.bodyFont)
          .foregroundStyle(Color.Piratic.text)
          .lineLimit(lineLimit)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
        // A row of the list leaves out reactions nobody has left (Sasha, 2026-12-25).
        if lineLimit == nil ? presentation.hasCounters : presentation.hasCountedCounters {
          ReviewCounters(review: presentation, countedOnly: lineLimit != nil, spread: true)
            .font(InfoPopupMetrics.captionFont)
            .foregroundStyle(.secondary)
            .padding(.top, 2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var byline: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      if !comment.author.isEmpty {
        Text(verbatim: comment.author)
          .font(InfoPopupMetrics.captionFont.weight(.semibold))
          .foregroundStyle(Color.Piratic.text)
          .lineLimit(1)
      }
      if let date {
        Text(verbatim: date)
          .font(InfoPopupMetrics.captionFont)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      if let pageLink {
        Spacer(minLength: 0)
        pageLink
          .buttonStyle(.plain)
      }
    }
  }

  /// «27 нояб. 2024, 13:53», as MyShows dates its comments.
  private var date: String? {
    guard let postedAt = comment.postedAt else { return comment.date.map { String($0.prefix(10)) } }
    return postedAt.formattedForDisplay(
      .dateTime.day().month(.abbreviated).year().hour().minute().locale(locale.systemClock))
  }
}

private extension String {
  var nilIfEmpty: String? {
    let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

#if !os(tvOS)
/// The card in front of a season's episodes: its poster as tall as an episode's still, and
/// no words on it (Sasha, 2026-11-09). A click folds the season's episodes down to the card
/// or opens them again; its menu is the season's (`SeasonsRailView.seasonMenu`).
private struct SeasonRailCard: View {
  let info: SeasonsRailView.SeasonCardInfo
  /// Artwork height of the neighbouring episode cards, so the poster lines up with them.
  let posterHeight: CGFloat
  let cornerRadius: CGFloat
  let isCollapsed: Bool
  let onToggle: () -> Void

  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
  }

  var body: some View {
    Button(action: onToggle) {
      poster
        .frame(maxWidth: .infinity)
        .frame(height: posterHeight)
        .clipShape(shape)
        .piraticGlassRim(in: shape)
        .contentShape(shape)
    }
    // The cell around it is the keyboard stop (`keyboardFocusCard`).
    .railCardInnerControl()
    .buttonStyle(MediaCardButtonStyle())
    .accessibilityLabel(Text(verbatim: [info.title, info.episodes, info.years]
      .compactMap { $0 }.joined(separator: ", ")))
    .accessibilityHint(Text(verbatim: (isCollapsed ? "Expand Episodes" : "Collapse Episodes").localized(info.noun)))
  }

  private var plateContent: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(info.numberTitle)
        .font(TypeScale.episodeCardTitle)
        .foregroundStyle(.primary)
      if let episodes = info.episodes {
        Text(episodes)
          .font(TypeScale.cardMeta)
          .foregroundStyle(.secondary)
      }
      if let years = info.years {
        Text(years)
          .font(TypeScale.cardMeta)
          .foregroundStyle(.secondary)
      }
    }
    .lineLimit(1)
    .minimumScaleFactor(0.7)
    .padding(8)
  }

  /// The worker's season poster; TMDB's when the worker has none. Placeholder is the
  /// same plate (number / count / years) until artwork paints — not an empty episode.
  private var poster: some View {
    let placeholder = ArtworkPlate()
      .overlay(alignment: .bottomLeading) { plateContent }
    return CachedRemoteImage(
      url: info.posterURL,
      contentMode: .fill,
      placeholder: { placeholder },
      failure: {
        CachedRemoteImage(
          url: info.fallbackPosterURL,
          contentMode: .fill,
          placeholder: { placeholder },
          failure: { placeholder }
        )
      }
    )
  }
}

/// A season's pages elsewhere, for «Открыть в»: straight to the season where the site has
/// a page for one (TMDB, IMDb, Trakt, Rotten Tomatoes, Metacritic, Plex), else the series' page.
enum SeasonLinks {
  struct Link: Identifiable, Equatable {
    let name: String
    let url: URL
    var id: String { name }
  }

  static func links(season number: Int, metadata: TitleMetadata, imdbID: Int?) -> [Link] {
    var links: [Link] = []
    func add(_ name: String, _ string: String?) {
      guard let string, let url = URL(string: string),
            !links.contains(where: { $0.name == name }) else { return }
      links.append(Link(name: name, url: url))
    }
    if let tmdb = metadata.tmdbId {
      add("TMDB", "https://www.themoviedb.org/tv/\(tmdb)/season/\(number)")
    }
    if let imdbID, imdbID > 0 {
      add("IMDb", "https://www.imdb.com/title/tt\(String(format: "%07d", imdbID))/episodes/?season=\(number)")
    }
    if let trakt = metadata.traktURL {
      add(ExternalLink.Site.trakt.name, trakt.appendingPathComponent("seasons/\(number)").absoluteString)
    }
    if let kinopoisk = metadata.kinopoiskID {
      add(ExternalLink.Site.kinopoisk.name, kinopoiskPageURL(kinopoisk, "episodes/")?.absoluteString)
    }
    // Season 0 is «Specials»: these sites number no such season, the series' page then.
    if number > 0 {
      if let page = seriesPage("rottentomatoes", .rottenTomatoes, metadata) {
        add(ExternalLink.Site.rottenTomatoes.name, page + "/s\(twoDigits(number))")
      }
      if let page = seriesPage("metacritic", .metacritic, metadata) {
        add(ExternalLink.Site.metacritic.name, page + "/season-\(number)/")
      }
      if let page = seriesPage("plex_slug", .plex, metadata) {
        add(ExternalLink.Site.plex.name, page + "/season/\(number)")
      }
    }
    for link in metadata.externalLinks {
      add(link.site.name, link.url.absoluteString)
    }
    return links
  }

  /// The series' own page on a site whose season and episode addresses are built from their
  /// numbers, with no slash, season or query after it: the title's id (Title IDs, typed by
  /// hand too) first, else the metadata's link.
  static func seriesPage(_ key: String, _ site: ExternalLink.Site, _ metadata: TitleMetadata) -> String? {
    let known = TitleLinks.catalogLinks(metadata.catalogIDs.filter { $0.key == key }, isSeries: true).first?.1
      ?? metadata.externalLinks.first { $0.site == site }?.url
    guard let known, let scheme = known.scheme, let host = known.host() else { return nil }
    let path = known.path().split(separator: "/")
    // «tv/frisco_king», «show/breaking-bad»; a film's page has no seasons.
    guard path.count >= 2, path[0] == "tv" || path[0] == "show" else { return nil }
    return "\(scheme)://\(host)/\(path[0])/\(path[1])"
  }

  static func twoDigits(_ number: Int) -> String { String(format: "%02d", number) }
}

/// A title's pages elsewhere, for «Перейти в» in its «…» menu: TMDB, IMDb, Trakt,
/// Кинопоиск, TVmaze, then every other site the metadata links.
enum TitleLinks {
  /// - Parameter kinopubID: the title's kino.pub id, first in the list: its page there.
  static func links(metadata: TitleMetadata, isSeries: Bool, imdbID: Int?,
                    kinopubID: Int? = nil) -> [SeasonLinks.Link] {
    var links: [SeasonLinks.Link] = []
    func add(_ name: String, _ url: URL?) {
      guard let url, !links.contains(where: { $0.name == name }) else { return }
      links.append(SeasonLinks.Link(name: name, url: url))
    }
    if let kinopubID {
      add("Collection_SourceName".localized, kinopubWebURL(itemID: kinopubID))
    }
    // The show's own site, as TMDB lists it (Sasha, 2026-12-07: southpark.cc.com). A
    // streaming service's page is named as that service: «Официальный сайт» led to Prime
    // Video, which does not open in Russia (Sasha, 2026-12-20).
    if let homepage = metadata.homepage, let scheme = homepage.scheme?.lowercased(),
       scheme == "http" || scheme == "https" {
      add(Self.streamingServiceName(homepage) ?? "InfoSheet_Homepage".localized, homepage)
    }
    if let tmdb = metadata.tmdbId {
      add("TMDB", tmdbPageURL(tmdbID: tmdb, isSeries: isSeries, metadata: metadata))
    }
    if let imdbID, imdbID > 0 {
      add("IMDb", URL(string: "https://www.imdb.com/title/tt\(String(format: "%07d", imdbID))/"))
    }
    add(ExternalLink.Site.trakt.name, metadata.traktURL)
    if let kinopoisk = metadata.kinopoiskID {
      add(ExternalLink.Site.kinopoisk.name, kinopoiskPageURL(kinopoisk))
    }
    add("TVmaze", metadata.tvmaze?.url.flatMap(URL.init(string:)))
    for link in metadata.externalLinks {
      add(link.site.name, link.url)
    }
    // Then every id our worker's title holds, the hand-set ones of Title IDs too (Sasha
    // 2026-12-06: Letterboxd, Кинопоиск, Metacritic were set yet missing here).
    for (name, url) in catalogLinks(metadata.catalogIDs, isSeries: isSeries) {
      add(name, url)
    }
    // Its pages on social sites last, TMDB `external_ids`.
    func profile(_ base: String, _ handle: String?) -> URL? {
      guard let handle = handle?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
            !handle.isEmpty, !handle.contains("/") else { return nil }
      return URL(string: base + handle)
    }
    add("Facebook", profile("https://www.facebook.com/", metadata.facebookID))
    add("Instagram", profile("https://www.instagram.com/", metadata.instagramID))
    add("X", profile("https://x.com/", metadata.twitterID))
    return links
  }

  /// The service a homepage belongs to, when TMDB's «homepage» is a store's page, not the
  /// show's own site. Nil for any other host.
  static func streamingServiceName(_ url: URL) -> String? {
    guard let host = url.host?.lowercased() else { return nil }
    let services: [(String, String)] = [
      ("primevideo.com", "Prime Video"), ("amazon.com", "Prime Video"), ("amazon.co.uk", "Prime Video"),
      ("netflix.com", "Netflix"), ("tv.apple.com", "Apple TV+"), ("disneyplus.com", "Disney+"),
      ("hulu.com", "Hulu"), ("max.com", "HBO Max"), ("hbomax.com", "HBO Max"),
      ("paramountplus.com", "Paramount+"), ("peacocktv.com", "Peacock"),
      ("crunchyroll.com", "Crunchyroll"), ("tving.com", "TVING"), ("wavve.com", "Wavve"),
      ("coupangplay.com", "Coupang Play"), ("viki.com", "Viki"), ("iq.com", "iQIYI"),
      ("ivi.ru", "Иви"), ("hd.kinopoisk.ru", "Кинопоиск HD"), ("okko.tv", "Okko"),
      ("start.ru", "START"), ("wink.ru", "Wink"), ("premier.one", "PREMIER"), ("kion.ru", "KION"),
      ("amediateka.ru", "Амедиатека"), ("more.tv", "more.tv"),
    ]
    return services.first { host == $0.0 || host.hasSuffix("." + $0.0) }?.1
  }

  /// The sites' pages from `/v1/title` ids, in the Title IDs sheet's order. Ids are tidied as
  /// the sheet saves them, so an older «film/slug» still makes one Letterboxd link.
  static func catalogLinks(_ ids: [String: String], isSeries: Bool,
                           catalog: ServiceCatalog = .shared) -> [(String, URL)] {
    func id(_ key: String) -> String? {
      guard let raw = ids[key] else { return nil }
      let value = TitleIDInput.normalized(key, raw)
      return value.isEmpty || value.contains("://") ? nil : value
    }
    let show = isSeries ? "tv" : "movie"
    let entries: [(String, String, (String) -> String)] = [
      ("imdb", "IMDb", { "https://www.imdb.com/title/\($0)/" }),
      ("tmdb", "TMDB", { "https://www.themoviedb.org/\($0)" }),
      ("kinopoisk", ExternalLink.Site.kinopoisk.name, { "https://www.kinopoisk.ru/film/\($0)/" }),
      ("tvdb", ExternalLink.Site.tvdb.name, { "https://thetvdb.com/dereferrer/\(isSeries ? "series" : "movie")/\($0)" }),
      ("tvmaze", "TVmaze", { "https://www.tvmaze.com/shows/\($0)" }),
      ("wikidata", ExternalLink.Site.wikidata.name, { "https://www.wikidata.org/wiki/\($0)" }),
      ("rottentomatoes", ExternalLink.Site.rottenTomatoes.name, { "https://www.rottentomatoes.com/\($0)" }),
      ("metacritic", ExternalLink.Site.metacritic.name, { "https://www.metacritic.com/\($0)/" }),
      ("letterboxd", ExternalLink.Site.letterboxd.name, { "https://letterboxd.com/film/\($0)/" }),
      ("trakt_slug", ExternalLink.Site.trakt.name, { "https://trakt.tv/\(isSeries ? "shows" : "movies")/\($0)" }),
      ("myshows", ExternalLink.Site.myShows.name, { "https://myshows.me/\(isSeries ? "view" : "movie")/\($0)/" }),
      ("must", "Must", { "https://mustapp.com/p/\($0)" }),
      ("simkl", "Simkl", { "https://simkl.com/\(isSeries ? "tv" : "movies")/\($0)" }),
      ("douban", ExternalLink.Site.douban.name, { "https://movie.douban.com/subject/\($0)/" }),
      ("mal", ExternalLink.Site.myAnimeList.name, { "https://myanimelist.net/anime/\($0)" }),
      ("anilist", ExternalLink.Site.aniList.name, { "https://anilist.co/anime/\($0)" }),
      ("anidb", ExternalLink.Site.aniDB.name, { "https://anidb.net/anime/\($0)" }),
      ("kitsu", ExternalLink.Site.kitsu.name, { "https://kitsu.app/anime/\($0)" }),
      ("plex_slug", ExternalLink.Site.plex.name, { "https://watch.plex.tv/\(show == "tv" ? "show" : "movie")/\($0)" }),
      ("sakhtv", "SakhTV", { "https://sakh.tv/\($0)/" }),
      ("okko", "Okko", { "https://okko.tv/\($0)" }),
      ("tvoe_alias", "TVOE", { "https://tvoe.live/p/\($0)" }),
    ]
    var links: [(String, URL)] = entries.compactMap { key, name, page in
      guard let value = id(key), let url = URL(string: page(value)) else { return nil }
      return (name, url)
    }
    // Every other id the title holds whose page the worker's table knows (Wink, KION, Иви,
    // Амедиатека, VK Видео, aniSearch…; Sasha 2026-12-19: «все делать кликабельным всегда»).
    let fixed = Set(entries.map(\.0)).union(["kinopub", "shikimori", "trakt", "plex", "apple"])
    for service in catalog.services where !fixed.contains(service.key) {
      guard let raw = ids[service.key], let url = catalog.page(service.key, value: raw, series: isSeries),
            !links.contains(where: { $0.0 == service.name }) else { continue }
      links.append((service.name, url))
    }
    return links
  }
}

/// An episode's pages elsewhere, for «Перейти в»: the episode itself where the site has a
/// page for one (TMDB, TVmaze, Trakt, Rotten Tomatoes, Plex), else the season's, else the
/// series'. TMDB numbering. Metacritic's episode address holds the episode's name, which we do
/// not keep: its season's page (Sasha, 2026-12-23).
enum EpisodeLinks {
  /// - Parameters:
  ///   - imdbEpisode: the episode's own «tt…» (`EpisodeSchedule.imdbID`), its IMDb page.
  ///   - myShows: MyShows' page of the episode, once its Info has the episode's MyShows id.
  static func links(season: Int, episode: Int, metadata: TitleMetadata, imdbID: Int?,
                    imdbEpisode: String? = nil, myShows: URL? = nil) -> [SeasonLinks.Link] {
    // Seasons regrouped from TMDB's production groups: the numbers are the group's, not
    // TMDB's own (its S1E54 shows as S1E2), so no page is built from them — the series'.
    if metadata.usesEpisodeGroupSeasons {
      return TitleLinks.links(metadata: metadata, isSeries: true, imdbID: imdbID)
    }
    var links: [SeasonLinks.Link] = []
    func add(_ name: String, _ url: URL?) {
      guard let url, !links.contains(where: { $0.name == name }) else { return }
      links.append(SeasonLinks.Link(name: name, url: url))
    }
    if let tmdb = metadata.tmdbId {
      add("TMDB", URL(string: "https://www.themoviedb.org/tv/\(tmdb)/season/\(season)/episode/\(episode)"))
    }
    if let imdbEpisode, imdbEpisode.hasPrefix("tt") {
      add("IMDb", URL(string: "https://www.imdb.com/title/\(imdbEpisode)/"))
    }
    if let show = metadata.tvmaze {
      let own = show.episodes.first { $0.season == season && $0.number == episode }
      add("TVmaze", own.flatMap { URL(string: "https://www.tvmaze.com/episodes/\($0.id)") }
        ?? show.url.flatMap(URL.init(string:)))
    }
    if let trakt = metadata.traktURL {
      add(ExternalLink.Site.trakt.name, trakt.appendingPathComponent("seasons/\(season)/episodes/\(episode)"))
    }
    add(ExternalLink.Site.myShows.name, myShows)
    if season > 0 {
      if let page = SeasonLinks.seriesPage("rottentomatoes", .rottenTomatoes, metadata) {
        add(ExternalLink.Site.rottenTomatoes.name,
            URL(string: "\(page)/s\(SeasonLinks.twoDigits(season))/e\(SeasonLinks.twoDigits(episode))"))
      }
      if let page = SeasonLinks.seriesPage("plex_slug", .plex, metadata) {
        add(ExternalLink.Site.plex.name, URL(string: "\(page)/season/\(season)/episode/\(episode)"))
      }
    }
    // Everything else has no page per episode: the season's or the series'.
    for link in SeasonLinks.links(season: season, metadata: metadata, imdbID: imdbID) {
      add(link.name, link.url)
    }
    return links
  }
}
#endif

/// The versions of one film — 24 / 48 fps, colour / black-and-white, director's cut —
/// as the same landscape rail the episodes use.
///
/// It lives beside `SeasonsRailView` because it *is* that rail with a simpler spine: no
/// season tabs, no schedules, no hide/watched actions. What it must never be is the
/// episodes rail itself — kino.pub ships these as `videos` on a `subtype: "multi"` movie,
/// and dropping them in among real episodes is exactly the confusion the playable graph
/// in ROADMAP.md exists to prevent.
///
/// Before this, `videos.first` was the only version the app could reach; the other one
/// existed in the payload and nowhere in the UI.
struct VersionsRailView: View {

  let variants: [PlaybackVariant]
  let linkProvider: NavigationLinkProvider
  /// The film's own artwork, for versions kino.pub gives no thumbnail of their own.
  var stillURL: String? = nil
  /// False while the hero owns the page — the header stays out from under the artwork,
  /// the same rule the season tabs follow.
  var showsChrome: Bool = true
  /// What the rail is called (`MediaPresentationProfile`). The count, when there is
  /// more than one, is part of that title — not a number beside it.
  var titleKey: String = "MediaItem_Versions"
  /// Where focus lands when it enters the rail, and where the rail parks — the hero's
  /// «+ ещё N» sets it to the first version that had no pill. Nil at rest, so the rail
  /// starts at the first version.
  var entryVariantID: Int? = nil

  @Environment(\.dynamicTypeSize) private var typeSize
#if os(tvOS)
  @Environment(\.mediaNavigation) private var mediaNavigation
#endif
  @State private var railWidth: CGFloat = SeasonsRailView.referenceWidth

  @Environment(\.pageMargins) private var pageMargins
  private var layoutWidth: CGFloat { pageMargins?.contentWidth ?? railWidth }
  private var metrics: ShelfMetrics { .landscape(width: layoutWidth, typeSize: typeSize) }
  private var cardWidth: CGFloat { metrics.cardWidth(in: layoutWidth) }
  /// The title page's side margin, as for the episodes (`SeasonsRailView.pageInset`).
  private var pageInset: CGFloat {
#if os(tvOS)
    metrics.inset
#else
    pageMargins?.leading ?? MediaItemLayout.horizontalInset
#endif
  }

  var body: some View {
    VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
      if showsChrome {
        SectionHeader(title: videosRailHeading(titleKey: titleKey, count: variants.count),
                      leadingInset: pageInset)
          .transition(.opacity)
      }
      rail
    }
    .animation(.easeOut(duration: 0.25), value: showsChrome)
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      if width > 0 { railWidth = width }
    }
  }

#if os(tvOS)
  /// The system wide media-item cell, like every other rail on this platform — a
  /// hand-assembled tile here would be the banned shape even if it looked right.
  private var rail: some View {
    TVUIKitMediaItemRail(
      items: variants.map(railItem(for:)),
      contentInset: metrics.inset,
      columns: MainView.stillColumns,
      entryItemID: entryVariantID,
      onSelect: { id in
        guard let variant = variants.first(where: { $0.id == id }) else { return }
        // A UIKit cell cannot host a `NavigationLink`; the same environment hook the
        // other TVUIKit rails push through carries the identical route.
        mediaNavigation?(linkProvider.player(for: variant))
      }
    )
//    .background(.red)
//    .focusSection()
  }

  private func railItem(for variant: PlaybackVariant) -> TVUIKitMediaItem {
    let progress = variant.watchProgress
    let status: TVUIKitMediaItemStatus = {
      if variant.isWatched { return .watched }
      // `fraction` is nil when the duration is unusable, and a progress bar drawn from a
      // guessed denominator is worse than none.
      if progress.hasStarted, let fraction = progress.fraction { return .inProgress(fraction) }
      return .ready
    }()
    return TVUIKitMediaItem(
      id: variant.id,
      imageURL: URL(string: variant.thumbnail.isEmpty ? (stillURL ?? "") : variant.thumbnail),
      caption: variant.title,
      status: status,
      timeLabel: variant.duration >= 60
        ? RuntimeText(seconds: variant.duration).text(for: .timeBadge)
        : nil,
      focusGlyph: .play
    )
  }
#else
  private var rail: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: metrics.gutter) {
        ForEach(variants) { variant in
          PlayerLink(route: linkProvider.player(for: variant),
                     item: variant,
                     mode: .media,
                     keyboardID: variant.id) {
            MediaCardView(card: MediaCard(variant: variant, stillURL: stillURL),
                          caption: .always)
          }
          .frame(width: cardWidth)
          .buttonStyle(MediaCardButtonStyle())
        }
      }
      .padding(.vertical, Metrics.landscapeFocusPadding)
    }
    .keyboardFocusRail()
    .horizontalPagingArrows(artwork: (top: Metrics.landscapeFocusPadding,
                                      height: cardWidth / CardAspect.landscape.ratio))
    .pageContentMargins(fallback: pageInset)
  }
#endif
}

/// The title's trailers, teasers and other videos, as the same landscape rail the versions
/// and a single season's episodes use (Sasha, 2026-11-04). First kino.pub's own trailer,
/// played in our player; then TMDB's videos, which open YouTube — in the app's language,
/// English and the original language, nothing else (`TrailerRef.forTitlePage`).
struct TrailersRailView: View {

  let item: MediaItem
  let videos: [TrailerRef]
  let linkProvider: NavigationLinkProvider
  /// The title's own wide artwork, best first, for kino.pub's trailer, which has no still
  /// of its own: the hero's backdrop (already in the image cache), then kino.pub's `wide`.
  /// A single guessed `/item/wide/` URL left the card blank when kino.pub has none
  /// (Sasha, 2026-11-30).
  var stillURLs: [URL] = []
  /// False while the hero owns the page, as for the versions.
  var showsChrome: Bool = true
  /// The videos page (`MediaItemVideosPage`): every card in a grid instead of the rail; on
  /// Apple TV the whole page, its header included.
  var isGrid: Bool = false
  /// There are videos, none ready to show yet: cards with nothing in them, of the same height.
  var isPlaceholder: Bool = false
  /// Every video the header counts, those whose stills are not checked yet included;
  /// nil counts the cards.
  var totalCount: Int? = nil
  /// YouTube videos not checked yet and the vertical ones, handed to the videos page.
  var pendingVideos: [TrailerRef] = []
  /// A card came on screen (its index in the rail): the page checks the stills of the
  /// next few (`MediaItemModel.titlePageVideoShown`).
  var onCardShown: (@MainActor (Int) -> Void)? = nil
  /// False for a season's videos: the title's own trailer is not among them.
  var showsTitleTrailer = true

  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.openURL) private var openURL
#if os(tvOS)
  @Environment(\.mediaNavigation) private var mediaNavigation
#else
  @Environment(NavigationState.self) private var navigationState
#endif
#if os(macOS)
  @Environment(\.openWindow) private var openWindow
#endif
  @State private var railWidth: CGFloat = SeasonsRailView.referenceWidth
  /// The YouTube video whose stream is being resolved: its card shows the spinner in a
  /// glass Play (`FeatureFlags.youTubeInAppPlayerEnabled`).
  @State private var resolvingKey: String?
  @State private var resolveTask: Task<Void, Never>?
  /// How long kino.pub's own trailer runs: its payload does not say, the stream does.
  @State private var titleTrailerSeconds: Double?
  /// How long a press waits for the stream before it hands the video to YouTube instead.
  static let resolveDeadline: Swift.Duration = .seconds(10)
  /// One card of the rail: kino.pub's trailer, or a video somewhere else.
  enum Entry: Identifiable {
    case kinopub
    case external(TrailerRef)

    var id: String {
      switch self {
      case .kinopub: return "kinopub"
      case .external(let video): return video.key
      }
    }
  }

  /// Everything the rail would show — empty means no rail.
  static func entries(item: MediaItem, videos: [TrailerRef], showsTitleTrailer: Bool = true) -> [Entry] {
    (showsTitleTrailer && item.trailerURL != nil ? [.kinopub] : []) + videos.map { .external($0) }
  }

  private var entries: [Entry] { Self.entries(item: item, videos: videos, showsTitleTrailer: showsTitleTrailer) }

  @Environment(\.pageMargins) private var pageMargins
  private var layoutWidth: CGFloat { pageMargins?.contentWidth ?? railWidth }
  private var metrics: ShelfMetrics { .landscape(width: layoutWidth, typeSize: typeSize) }
  private var cardWidth: CGFloat { metrics.cardWidth(in: layoutWidth) }
  private var pageInset: CGFloat {
#if os(tvOS)
    metrics.inset
#else
    pageMargins?.leading ?? MediaItemLayout.horizontalInset
#endif
  }

  var body: some View {
    content
      .task(id: showsTitleTrailer ? item.trailerURL : nil) {
        guard showsTitleTrailer, let url = item.trailerURL else { return titleTrailerSeconds = nil }
        titleTrailerSeconds = await TrailerStreamProbe.seconds(of: url)
      }
  }

  @ViewBuilder
  private var content: some View {
#if os(tvOS)
    if isGrid { page } else { rail }
#else
    VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
      if showsChrome {
        header
          .transition(.opacity)
      }
      if isGrid {
        grid
      } else {
        ZStack(alignment: .topLeading) {
          if isPlaceholder {
            placeholderRail.transition(.opacity)
          } else {
            rail.transition(.opacity)
          }
        }
        .animation(.easeOut(duration: 0.25), value: isPlaceholder)
      }
    }
    .animation(.easeOut(duration: 0.25), value: showsChrome)
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      if width > 0 { railWidth = width }
    }
#endif
  }

#if !os(tvOS)
  /// The page's standard header: the count, and the chevron to every video in a grid, as the
  /// cast and the reviews have it (Sasha, 2026-12-01).
  private var header: some View {
    MediaItemSectionHeader("MediaItem_TrailersAndVideos",
                           count: isPlaceholder ? nil : countText,
                           destination: isPlaceholder ? nil : wholePage)
  }
#endif

  private var countText: String { headerCount.formatted(.number.grouping(.automatic)) }

  /// Every video in a grid.
  private var wholePage: any Hashable {
    linkProvider.videos(TitleVideos(item: item, videos: videos, stillURLs: stillURLs,
                                    pending: pendingVideos, showsTitleTrailer: showsTitleTrailer))
  }

  private var headerCount: Int {
    guard let totalCount else { return entries.count }
    return (showsTitleTrailer && item.trailerURL != nil ? 1 : 0) + totalCount
  }

  private func caption(for entry: Entry) -> String {
    let name: String
    switch entry {
    case .kinopub:
      name = "Trailer".localized
    case .external(let video):
      // Played here, it no longer leaves the app: no arrow (Sasha, 2026-11-30).
      let prefix = playsInApp(video) ? "" : Self.leavesAppPrefix
      if let title = video.name?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
        name = prefix + title
      } else {
        name = prefix + video.type
      }
    }
#if os(tvOS)
    // One line on tvOS: kino.pub's and the services' all play here, so the source is what
    // tells two trailer cards apart.
    if let source = tvCaptionSource(of: entry) {
      return "\(name) \(source)"
    }
#endif
    return name
  }

#if os(tvOS)
  /// «Кинопаб» / «TVOE» / «Иви» on the rail caption. YouTube keeps the video's own name.
  private func tvCaptionSource(of entry: Entry) -> String? {
    switch entry {
    case .kinopub:
      return "MediaItem_VideoSourceKinopub".localized
    case .external(let video):
      return video.streamURL != nil ? video.site : nil
    }
  }
#endif

  /// Written into the title of a video that opens outside the app, the way an episode's
  /// number is written into its title (Sasha, 2026-11-05).
  static let leavesAppPrefix = "↗\u{FE0E} "

  /// «Кинопаб» / «YouTube» — where the video plays, as the card's second line.
  private func source(of entry: Entry) -> String {
    switch entry {
    case .kinopub: return "MediaItem_VideoSourceKinopub".localized
    case .external(let video) where video.streamURL != nil:
      // Whose it is, now that several services' trailers stand side by side (Sasha, 2026-12-26).
      let date = video.publishedAt.map { SeasonsRailView.airDateLabel($0, context: .middleOfSentence) }
      return [video.site, date].compactMap { $0 }.joined(separator: " · ")
    case .external(let video):
      // Played here, the card reads like the kino.pub one: when it came out, not where
      // (Sasha, 2026-11-30). TMDB gives every video a date; «YouTube» only if not.
      if playsInApp(video), let date = video.publishedAt {
        return SeasonsRailView.airDateLabel(date, context: .beginningOfSentence)
      }
      return "YouTube"
    }
  }

  /// How long the video runs, for the time chip on the still, where an episode has it
  /// (Sasha, 2027-01-01), not in the words under it. A teaser under a minute counts as one:
  /// the chip leaves anything shorter out.
  private func duration(of entry: Entry) -> Int? {
    let seconds: Double?
    switch entry {
    case .kinopub: seconds = titleTrailerSeconds
    case .external(let video): seconds = video.seconds
    }
    guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
    return max(60, Int(seconds.rounded()))
  }

  private func imageURL(for entry: Entry) -> URL? {
    switch entry {
    case .kinopub: return stillURLs.first
    case .external(let video):
      // A service without a still of its own: the title's picture, as kino.pub's trailer.
#if os(tvOS)
      // One address there, with nothing after it: a frame of the film's is sure to load.
      return video.thumbnailURL ?? borrowedStill ?? stillURLs.first
#else
      return video.thumbnailURL ?? stillURLs.first ?? borrowedStill
#endif
    }
  }

  /// Another video's still, for a trailer without one on a title that has no wide picture:
  /// «Живая книга» showed Kinopoisk's and Film.ru's as grey tiles beside ivi's frame.
  private var borrowedStill: URL? {
    videos.lazy.compactMap(\.stillURL).first ?? videos.lazy.compactMap(\.thumbnailURL).first
  }

  /// YouTube: on tvOS its app (there is no browser), elsewhere the web link, which iOS
  /// hands to the YouTube app when it is installed.
  ///
  /// Not `openURL(_:completion:)`: on a Mac LaunchServices calls that completion on its own
  /// queue, and the closure, formed on the main actor, trapped there
  /// (`_dispatch_assert_queue_fail`, Sasha 2026-11-04). UIKit's completion runs on main.
  /// A YouTube card's press. With `youTubeInAppPlayer` on: resolve the stream on the
  /// device and open it in our player; the card spins meanwhile. A failure, or no answer
  /// within `resolveDeadline`, opens YouTube as before. A second press on the spinning
  /// card does nothing; a press on another card takes over.
  private func press(_ video: TrailerRef) {
    // A stream of its own (TVOE's HLS): straight into our player, like kino.pub's trailer.
    if let stream = video.streamURL {
      resolveTask?.cancel()
      resolvingKey = nil
      return play(ExternalVideo(titleID: item.id, titleName: item.localizedTitle, name: video.name,
                                streamURL: stream, userAgent: nil, sourceKey: video.key,
                                isHLS: video.isHLS, pageURL: video.webURL))
    }
    guard FeatureFlags.youTubeInAppPlayerEnabled, video.isYouTube else { return openWithoutStream(video) }
    guard resolvingKey != video.key else { return }
    resolveTask?.cancel()
    resolvingKey = video.key
    resolveTask = Task { @MainActor in
      defer { if resolvingKey == video.key { resolvingKey = nil } }
      let answer = await YouTubeStreamResolver.shared.answer(for: video.key, within: Self.resolveDeadline)
      guard !Task.isCancelled else { return }
      let stream: YouTubeStream
      switch answer {
      case .stream(let found): stream = found
      // The embedded player would be refused too: no second wait, YouTube at once.
      case .signIn: return open(video)
      case .nothing: return openWithoutStream(video)
      }
      play(ExternalVideo(titleID: item.id, titleName: item.localizedTitle,
                         name: video.name, streamURL: stream.masterURL,
                         userAgent: stream.userAgent, sourceKey: video.key,
                         isHLS: stream.isHLS, pageURL: video.webURL))
    }
  }

  private func play(_ video: any PlayableItem) {
#if os(tvOS)
    mediaNavigation?(linkProvider.trailerPlayer(for: video))
#elseif os(macOS)
    PlaybackWindowState.shared.show(item: video, mode: .trailer, from: navigationState)
    openWindow(id: PlaybackWindowState.windowID)
#else
    navigationState.push(Route.trailerPlayer(video, token: UUID()))
#endif
  }

  /// YouTube videos open in our player (`youTubeInAppPlayer`): the card then wears the
  /// kino.pub trailer's glass Play, not YouTube's button (Sasha, 2026-11-30).
  private func playsInApp(_ video: TrailerRef) -> Bool {
    video.streamURL != nil || FeatureFlags.youTubeInAppPlayerEnabled
  }

  private func glyph(for video: TrailerRef) -> LandscapePlayGlyph {
    if resolvingKey == video.key { return .loading }
    return playsInApp(video) ? .play : .youtube
  }

  /// A video our player has no stream for: YouTube's embedded player inside the app on
  /// iPhone, iPad and the Mac (`YouTubeEmbedPlayer`), YouTube's app on Apple TV.
  private func openWithoutStream(_ video: TrailerRef) {
#if os(tvOS)
    open(video)
#else
    guard video.isYouTube else { return open(video) }
    YouTubeEmbedPlayer.open(video, titleName: item.localizedTitle)
#endif
  }

  private func open(_ video: TrailerRef) {
#if os(tvOS)
    Task { await WatchServiceApp.openYouTube(video) }
#else
    guard let url = video.webURL else { return }
    openURL(url)
#endif
  }

  /// The card's long-press / right-click menu, shaped like an episode card's: Play first,
  /// a YouTube video's own link after, and (DEBUG) the picture's URL rows with copy
  /// (Sasha, 2026-11-30: the trailer cards had no menu at all). Over them the video's full
  /// name, which the card cuts short. It opens over a card that is still loading, too.
  private func menuEntries(for entry: Entry, artwork: [URL]) -> [MediaCardContextEntry] {
    var entries: [MediaCardContextEntry] = []
    switch entry {
    case .kinopub:
      entries.append(.action(playAction { play(item) }))
    case .external(let video):
      var actions = [playAction { press(video) }]
      if let url = video.webURL {
        actions.append(MediaCardContextMenus.openInYouTube {
          // The press that is still resolving must not open our player under YouTube.
          resolveTask?.cancel()
          resolvingKey = nil
          open(video)
        })
#if !os(tvOS)
        actions.append(MediaCardContextAction(id: "copy-link",
                                              title: String(localized: "Copy Link"),
                                              systemImage: "link",
                                              handler: { Self.copy(url.absoluteString) }))
#endif
      }
      if let name = video.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
        entries.append(.section(id: "video", title: name, actions: actions))
      } else {
        entries += actions.map { .action($0) }
      }
    }
    let imageRows = MediaCardContextMenus.debugImageEntries(urls: artwork, openURL: { openURL($0) })
    if !imageRows.isEmpty {
      entries.append(.divider(id: "image-urls"))
      entries.append(contentsOf: imageRows)
    }
    return entries
  }

  private func playAction(_ handler: @escaping () -> Void) -> MediaCardContextAction {
    MediaCardContextAction(id: "play", title: "Play".localized, systemImage: "play.fill", handler: handler)
  }

#if os(tvOS)
  /// The episodes' own row without its tabs: the title counts the videos and opens them all.
  private var rail: some View {
    let entries = entries
    return TVSeasonRail(
      id: "trailers",
      title: "MediaItem_TrailersAndVideos".localized,
      count: countText,
      items: stills(entries),
      contentInset: metrics.inset,
      columns: MainView.stillColumns,
      onSelect: { select($0, of: entries) },
      onTitleSelect: { mediaNavigation?(wholePage) },
      // UIKit's willDisplay, on the main thread.
      onItemDisplayed: { index in MainActor.assumeIsolated { onCardShown?(index) } },
      contextMenuProvider: { menu($0, of: entries) }
    )
    .focusSection()
  }

  private var page: some View {
    let entries = entries
    return TVPage(
      sections: [
        .masthead(id: "title-videos-header",
                  TVPageMasthead(style: .collection, eyebrow: item.displayTitle,
                                 title: "MediaItem_TrailersAndVideos".localized, count: countText)),
        .media(id: "title-videos", columns: MainView.stillColumns, items: stills(entries))
      ],
      accessibilityID: "piratic.page.titleVideos",
      onSelect: { _, item in
        if case .media(let still) = item { select(still.id, of: entries) }
      },
      mediaMenuProvider: { menu($0, of: entries) },
      prefersFirstPosterFocus: true
    )
  }

  /// A still's id is its place among the entries.
  private func stills(_ entries: [Entry]) -> [TVUIKitMediaItem] {
    entries.enumerated().map { index, entry in
      // One line: kino.pub's trailer has Play in the centre, as Continue Watching has.
      let glyph: LandscapePlayGlyph
      if case .external(let video) = entry { glyph = self.glyph(for: video) } else { glyph = .play }
      return TVUIKitMediaItem(id: index, imageURL: imageURL(for: entry), caption: caption(for: entry),
                              status: .ready,
                              timeLabel: duration(of: entry).flatMap { RuntimeText(seconds: $0).text(for: .timeBadge) },
                              focusGlyph: glyph)
    }
  }

  private func select(_ index: Int, of entries: [Entry]) {
    guard entries.indices.contains(index) else { return }
    switch entries[index] {
    case .kinopub: mediaNavigation?(linkProvider.trailerPlayer(for: item))
    case .external(let video): press(video)
    }
  }

  private func menu(_ index: Int, of entries: [Entry]) -> [MediaCardContextEntry] {
    entries.indices.contains(index) ? menuEntries(for: entries[index], artwork: []) : []
  }
#else
  /// Snaps card to card, as the episodes rail above it (`SeasonsRailView`).
  private var rail: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: metrics.gutter) {
        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
          cardView(for: entry, index: index)
            .frame(width: cardWidth)
            .onAppear { onCardShown?(index) }
        }
      }
      .scrollTargetLayout()
      .padding(.vertical, Metrics.landscapeFocusPadding)
    }
    .keyboardFocusRail()
    .horizontalPagingArrows(artwork: (top: Metrics.landscapeFocusPadding,
                                      height: cardWidth / CardAspect.landscape.ratio))
    // Content margins, not padding, so a snapped card lands on the page margin.
    .pageContentMargins(fallback: pageInset)
    .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
    .modifier(ContextMenuLiftRoom())
  }

  /// The rail before its videos: the cards' own height, captions included.
  private var placeholderRail: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(alignment: .top, spacing: metrics.gutter) {
        ForEach(0..<max(metrics.columns, 1) + 1, id: \.self) { _ in
          MediaCardView(card: Self.blankCard, caption: .always)
            .frame(width: cardWidth)
        }
      }
      .padding(.vertical, Metrics.landscapeFocusPadding)
    }
    .pageContentMargins(fallback: pageInset)
    .scrollDisabled(true)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private static let blankCard = MediaCard(id: -1, posterURL: "", title: "\u{00A0}",
                                           landscapeImageURL: "", overlayLabel: "\u{00A0}")

  /// Every video, the rail's columns wrapped into rows.
  private var grid: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: metrics.gutter, alignment: .top),
                             count: metrics.columns),
              alignment: .leading,
              spacing: metrics.gutter) {
      ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
        cardView(for: entry, index: index)
      }
    }
    .padding(.horizontal, pageInset)
  }

  private func cardView(for entry: Entry, index: Int) -> some View {
    let card = card(for: entry, index: index)
    return Group {
      switch entry {
      case .kinopub:
        PlayerLink(route: linkProvider.trailerPlayer(for: item), item: item, mode: .trailer,
                   keyboardID: entry.id) {
          MediaCardView(card: card, caption: .always, plateShowsTitle: false)
        }
      case .external(let video):
        // No `.help` with the link: a URL tooltip over the still read as debris.
        Button { press(video) } label: {
          MediaCardView(card: card, caption: .always, playGlyph: glyph(for: video),
                        plateShowsTitle: false)
        }
        .railCardInnerControl()
        .keyboardFocusCard(entry.id) { press(video) }
      }
    }
    .buttonStyle(MediaCardButtonStyle())
    .modifier(MediaCardContextMenuModifier(isEnabled: true,
                                           entriesProvider: { menuEntries(for: entry, artwork: card.artworkLadder) }))
  }

  private func card(for entry: Entry, index: Int) -> MediaCard {
    var card = MediaCard(id: index,
                         posterURL: imageURL(for: entry)?.absoluteString ?? "",
                         title: caption(for: entry),
                         landscapeImageURL: imageURL(for: entry)?.absoluteString ?? "",
                         // The line under the title: where the video plays.
                         overlayLabel: source(of: entry),
                         durationSeconds: duration(of: entry),
                         primaryAction: .play)
    switch entry {
    case .kinopub:
      card.fallbackLandscapeURL = (stillURLs.count > 1 ? stillURLs[1] : borrowedStill)?.absoluteString
    case .external(let video) where video.thumbnailURL == nil:
      card.fallbackLandscapeURL = borrowedStill?.absoluteString
    case .external(let video):
      // YouTube's 16:9 still did not load: the one every upload has.
      if video.stillURL != nil { card.fallbackLandscapeURL = video.plainYouTubeStillURL?.absoluteString }
    }
    return card
  }

  private static func copy(_ string: String) {
#if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
#else
    UIPasteboard.general.string = string
#endif
  }
#endif
}

/// «Трейлеры и видео» opened from its header: the title page's videos, every one, in a grid.
struct MediaItemVideosPage: View {
  let payload: TitleVideos
  let linkProvider: NavigationLinkProvider
  /// The rail's videos plus the ones it had not checked yet, as their stills check out.
  @State private var checked: [TrailerRef]?

  private var grid: some View {
    TrailersRailView(item: payload.item,
                     videos: checked ?? payload.videos,
                     linkProvider: linkProvider,
                     stillURLs: payload.stillURLs,
                     showsChrome: false,
                     isGrid: true,
                     totalCount: checked?.count ?? payload.videos.count + payload.pending.count,
                     showsTitleTrailer: payload.showsTitleTrailer)
  }

  var body: some View {
    content
    .task {
      // The whole grid shows, so every remaining still is checked, a few at a time.
      // The whole grid: the worker is waited for, so every card has its length.
      let shown = await YouTubeThumbnailProbe.lateWord(on: payload.videos)
      if shown != payload.videos { checked = shown }
      guard !payload.pending.isEmpty else { return }
      let more = await YouTubeThumbnailProbe.available(payload.pending, patience: nil)
      // Vertical ones (Shorts) after the rest.
      checked = shown + more.filter { !$0.isVertical } + more.filter(\.isVertical)
    }
#if !os(tvOS)
    .navigationTitle(Text("MediaItem_TrailersAndVideos"))
#endif
#if os(macOS)
    .macSolidToolbar()
#endif
#if os(iOS) || os(visionOS)
    .navigationBarTitleDisplayMode(.inline)
#endif
  }

  @ViewBuilder
  private var content: some View {
#if os(tvOS)
    grid.ignoresSafeArea(.container, edges: [.horizontal, .bottom])
#else
    ScrollView {
      grid.padding(.vertical, MediaItemLayout.pageSpacing)
    }
#endif
  }
}

// MARK: - Previews

#if DEBUG
/// Fixtures for the previews below. Dates are relative to "now" so every air state
/// (ahead, just aired, long gone, undated) stays true whenever the preview is opened.
private enum RailPreviewFixtures {

  static func day(_ offset: Int) -> Date {
    Calendar.current.date(byAdding: .day, value: offset, to: Date()) ?? Date()
  }

  /// `progress` is seconds watched; `watched` is the server's explicit flag.
  static func episode(_ number: Int, season: Int, title: String? = nil,
                      watched: Bool = false, progress: Int = 0) -> Episode {
    Episode(id: season * 100 + number,
            title: title ?? "Episode title \(number)",
            thumbnail: "",
            duration: 2_700,
            tracks: 1,
            number: number,
            ac3: 0,
            audios: [],
            watched: watched ? 1 : 0,
            watching: EpisodeWatching(status: watched ? 1 : (progress > 0 ? 0 : -1), time: progress),
            subtitles: [],
            files: [])
  }

  static func season(_ number: Int, episodes: [Episode]) -> Season {
    // `SeasonWatching` has no public initialiser; it only ever comes off the wire.
    // swiftlint:disable:next force_try
    let watching = try! JSONDecoder().decode(SeasonWatching.self, from: Data(#"{"status": 0}"#.utf8))
    var season = Season(id: number, title: "", number: number,
                        watching: watching, episodes: episodes)
    season.mediaId = 1
    return season
  }

  /// Season 1 fully watched, season 2 half-way through, season 3 untouched.
  static var threeSeasons: [Season] {
    [
      season(1, episodes: (1...6).map { episode($0, season: 1, watched: true) }),
      season(2, episodes: [
        episode(1, season: 2, watched: true),
        episode(2, season: 2, watched: true),
        episode(3, season: 2, progress: 1_200),
        episode(4, season: 2),
        episode(5, season: 2),
      ]),
      season(3, episodes: (1...4).map { episode($0, season: 3) }),
    ]
  }

  static var oneSeason: [Season] {
    [season(1, episodes: (1...5).map { episode($0, season: 1, watched: $0 < 3) })]
  }

  /// TMDB knows two episodes kino.pub lacks (one ahead, one aired long ago) plus a
  /// third just aired and one with no date at all.
  static var schedules: [Int: [EpisodeSchedule]] {
    [3: [
      EpisodeSchedule(episodeNumber: 3, seasonNumber: 3, name: "Aired, not uploaded", airDate: day(-60)),
      EpisodeSchedule(episodeNumber: 4, seasonNumber: 3, name: "Aired two days ago", airDate: day(-2)),
      EpisodeSchedule(episodeNumber: 5, seasonNumber: 3, name: "Tomorrow", airDate: day(1)),
      EpisodeSchedule(episodeNumber: 6, seasonNumber: 3, name: "Next month", airDate: day(30)),
      EpisodeSchedule(episodeNumber: 7, seasonNumber: 3, name: "No date yet"),
    ]]
  }

  /// Season 3 is kino.pub's last; `upcoming` is the announced one, with `gap` seasons
  /// skipped in between.
  static func metadata(upcoming: Int, gap: [Int] = []) -> TitleMetadata {
    var metadata = TitleMetadata()
    metadata.nextEpisode = EpisodeRef(seasonNumber: upcoming, episodeNumber: 1, airDate: day(45))
    metadata.seasonSummaries = gap.map {
      SeasonSummary(seasonNumber: $0, episodeCount: 10, airDate: day(-365 * (upcoming - $0)))
    } + [SeasonSummary(seasonNumber: upcoming, episodeCount: 8, airDate: day(45))]
    return metadata
  }

  static func variant(_ number: Int, title: String, watched: Bool = false,
                      progress: Int = 0, duration: Int = 7_200) -> PlaybackVariant {
    let json = """
    {"id": \(900 + number), "title": "\(title)", "thumbnail": "", "duration": \(duration),
     "tracks": 1, "number": \(number), "ac3": 0, "audios": [],
     "watched": \(watched ? 1 : 0),
     "watching": {"status": \(progress > 0 ? 0 : -1), "time": \(progress)},
     "subtitles": [], "files": []}
    """
    // A decode of a literal this file owns; a typo should fail loudly in the canvas.
    // swiftlint:disable:next force_try
    let video = try! JSONDecoder().decode(Video.self, from: Data(json.utf8))
    return PlaybackVariant(video: video, mediaId: 1, movieTitle: "Preview Movie")
  }
}

/// Environment the rails read, so a preview does not crash on a missing object.
private struct RailPreviewHost<Content: View>: View {
  @ViewBuilder var content: () -> Content

  var body: some View {
    content()
      .padding(.vertical)
      .environment(ErrorHandler())
      .environment(NavigationState())
  }
}

#Preview("Seasons rail · single season (reads «Season 1», no pills)") {
  RailPreviewHost {
    SeasonsRailView(seasons: RailPreviewFixtures.oneSeason,
                    linkProvider: AppRoutesLinkProvider(),
                    seriesTitle: "Preview Series")
  }
}

#Preview("Seasons rail · watched / in progress / new") {
  RailPreviewHost {
    SeasonsRailView(seasons: RailPreviewFixtures.threeSeasons,
                    linkProvider: AppRoutesLinkProvider(),
                    seriesTitle: "Preview Series")
  }
}

#Preview("Seasons rail · hero up (chrome hidden)") {
  RailPreviewHost {
    SeasonsRailView(seasons: RailPreviewFixtures.threeSeasons,
                    linkProvider: AppRoutesLinkProvider(),
                    seriesTitle: "Preview Series",
                    showsChrome: false)
  }
}

#Preview("Seasons rail · TMDB schedule (every air state)") {
  RailPreviewHost {
    SeasonsRailView(seasons: RailPreviewFixtures.threeSeasons,
                    linkProvider: AppRoutesLinkProvider(),
                    seriesTitle: "Preview Series",
                    seasonSchedules: RailPreviewFixtures.schedules)
  }
}

#Preview("Seasons rail · upcoming season tab") {
  RailPreviewHost {
    SeasonsRailView(seasons: RailPreviewFixtures.threeSeasons,
                    linkProvider: AppRoutesLinkProvider(),
                    seriesTitle: "Preview Series",
                    externalMetadata: RailPreviewFixtures.metadata(upcoming: 4))
  }
}

#Preview("Seasons rail · skipped seasons + upcoming") {
  RailPreviewHost {
    SeasonsRailView(seasons: RailPreviewFixtures.threeSeasons,
                    linkProvider: AppRoutesLinkProvider(),
                    seriesTitle: "Preview Series",
                    seasonSchedules: RailPreviewFixtures.schedules,
                    externalMetadata: RailPreviewFixtures.metadata(upcoming: 8, gap: [4, 5, 6, 7]))
  }
}

#Preview("Missing seasons card · every shape") {
  VStack(spacing: 16) {
    // Years and episode count, spanning years.
    MissingSeasonsCard(from: 6, to: 13, episodes: 120,
                       firstAir: RailPreviewFixtures.day(-365 * 8),
                       lastAir: RailPreviewFixtures.day(-365),
                       stillHeight: 120)
    // Both ends in the same year → one year, not a range.
    MissingSeasonsCard(from: 4, to: 4, episodes: 8,
                       firstAir: RailPreviewFixtures.day(-10),
                       lastAir: RailPreviewFixtures.day(-10),
                       stillHeight: 120)
    // Years only.
    MissingSeasonsCard(from: 4, to: 5, episodes: nil,
                       firstAir: RailPreviewFixtures.day(-800),
                       lastAir: RailPreviewFixtures.day(-300),
                       stillHeight: 120)
    // Episode count only.
    MissingSeasonsCard(from: 4, to: 5, episodes: 20, firstAir: nil, lastAir: nil, stillHeight: 120)
    // Nothing but the range.
    MissingSeasonsCard(from: 4, to: 5, episodes: nil, firstAir: nil, lastAir: nil, stillHeight: 120)
  }
  .padding()
}

#Preview("Missing episode air state · badge and toast") {
  let cases: [(String, MissingEpisodeAirState)] = [
    ("Upcoming", .upcoming(RailPreviewFixtures.day(5))),
    ("Upcoming, far", .upcoming(RailPreviewFixtures.day(90))),
    ("Just aired", .justAired(RailPreviewFixtures.day(-1), daysAgo: 1)),
    ("Aired long ago", .aired(RailPreviewFixtures.day(-400))),
    ("Undated", .undated),
  ]
  return VStack(alignment: .leading, spacing: 12) {
    ForEach(cases, id: \.0) { name, state in
      VStack(alignment: .leading, spacing: 2) {
        Text(name).font(.headline)
        Text("badge: \(state.badgeText ?? "—")")
        if let message = state.message { Label(message.text, systemImage: message.systemImage) }
      }
    }
  }
  .padding()
}

#Preview("Versions rail · mixed progress") {
  RailPreviewHost {
    VersionsRailView(variants: [
      RailPreviewFixtures.variant(1, title: "24 fps"),
      RailPreviewFixtures.variant(2, title: "48 fps", progress: 2_400),
      RailPreviewFixtures.variant(3, title: "Black & white", watched: true),
    ], linkProvider: AppRoutesLinkProvider())
  }
}

#Preview("Versions rail · two versions") {
  RailPreviewHost {
    VersionsRailView(variants: [
      RailPreviewFixtures.variant(1, title: "24 fps"),
      RailPreviewFixtures.variant(2, title: "48 fps"),
    ], linkProvider: AppRoutesLinkProvider())
  }
}

#Preview("Versions rail · unnamed and short (chrome hidden)") {
  RailPreviewHost {
    VersionsRailView(variants: [
      RailPreviewFixtures.variant(1, title: ""),
      RailPreviewFixtures.variant(2, title: "Teaser cut", duration: 45),
    ], linkProvider: AppRoutesLinkProvider(), showsChrome: false)
  }
}
#endif
