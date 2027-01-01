//
//  SeasonsRailView+EpisodeList.swift
//  Piratic
//
//  Every episode of the series as one list (`EpisodeBlockList`): a block per season, the
//  rows the rail's own entries, with the rail's menus, marks and Info (Sasha, 2026-12-23,
//  four screenshots of another app: «гвоздь программы это серии с сезонами»). A long show
//  has its best episodes under «Лучшие», a star before the seasons over the rail (not in the
//  list: Sasha, 2026-12-25), and TMDB's specials are a folded block over the first season.
//  iPhone, iPad and Mac.
//

import SwiftUI
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticMetadata
import PiraticUI

#if !os(tvOS)

/// Where the list opens.
enum EpisodeListStart: String, Identifiable {
  /// On the episode Play opens.
  case next
#if DEBUG
  /// On the specials, unfolded: `-PIRATICOpenEpisodeList specials`, for screenshots.
  case specials
#endif

  var id: String { rawValue }
}

/// One row: the rail's entry with everything the list says about it.
struct EpisodeListItem: Identifiable {
  let id: String
  let entry: SeasonsRailView.RailEntry
  let schedule: EpisodeSchedule?
  var badges: [EpisodeListBadge] = []
  let title: String
  let date: String?
  let score: EpisodeScore?
  let runtime: String?
  /// Nil while nothing is known of the episode but its number.
  let mark: EpisodeListMark?
  /// What pressing the still does, in its glass circle.
  let glyph: LandscapePlayGlyph
  /// Episodes before it are not watched: its mark asks whether they are too.
  var hasUnwatchedBefore = false
}

extension EpisodeListItem {
  /// Out, so it can have been watched.
  var isOut: Bool { mark != nil && mark != .upcoming }

  /// Кинопаб's episode; nil for one it lacks (a skeleton TMDB only counts has a made-up id).
  var kinoEpisode: (season: Season, episode: Episode)? {
    switch entry {
    case .playable(let season, let episode, _): (season, episode)
    case .placeholder(let season, let episode): episode.id > 0 ? (season, episode) : nil
    case .unavailable, .missingSeasons: nil
    }
  }
}

/// The list's blocks.
struct EpisodeListContent {
  /// A season's block beside what its head does.
  struct Season {
    let season: KinoPubBackend.Season
    let number: Int
    let mark: EpisodeListMark?
    /// Of the episodes that are out.
    let watched: Int
    let total: Int
  }

  /// The one block folded when the list opens.
  static let specialsBlockID = "specials"

  var blocks: [EpisodeListBlock<EpisodeListItem>] = []
  var noun: EpisodeNoun = .episode
  var seasons: [String: Season] = [:]
  var upcomingTab: SeasonTab?
  /// «2 сезона · 13 серий».
  var subtitle: String?
  /// The row the list opens on.
  var nextID: String?
}

// MARK: - The rail's side

extension SeasonsRailView {

  static func listID(_ entryID: Int) -> String { "episode-\(entryID)" }
  private static func blockID(_ season: Season) -> String {
    season.number == 0 ? EpisodeListContent.specialsBlockID : "season-\(season.id)"
  }

  /// Enough episodes for «Лучшие серии» to be worth a place in the menu.
  var isLongShow: Bool {
    max(seasons.reduce(0) { $0 + $1.episodes.count }, externalMetadata.numberOfEpisodes ?? 0)
      >= EpisodeHighlights.minimumRatedForBest
  }

  /// The iPhone's «…» at the season line: the list of all episodes.
  @ViewBuilder
  var episodeListMenuItems: some View {
    Button { episodeListStart = .next } label: {
      Label("TitleStatus_AllEpisodes".localized(noun), systemImage: "list.bullet")
    }
    .accessibilityIdentifier("piratic.title.episodeList")
    Divider()
  }

  /// The scores of the whole series, for the badges of seasons whose schedule is not in
  /// yet and for the best of a long show. Two cached answers.
  func loadEpisodeScores() async {
    guard episodeScores.isEmpty || episodeServiceScores.isEmpty, let seriesEpisodeScores else {
      episodeScoresAnswered = true
      return
    }
    async let services = seriesServiceScores?() ?? [:]
    let scores = episodeScores.isEmpty ? await seriesEpisodeScores() : [:]
    let serviceScores = await services
    guard !Task.isCancelled else { return }
    if !scores.isEmpty { episodeScores = scores }
    if !serviceScores.isEmpty { episodeServiceScores = serviceScores }
    // No season on the page yet: the seasons ask again when they come.
    if !seasons.isEmpty { episodeScoresAnswered = true }
  }

  // MARK: Specials

  /// TMDB's season 0, when it has one and Кинопаб has none of its own.
  private var specialsSummary: SeasonSummary? {
    guard !seasons.contains(where: { $0.number == 0 }) else { return nil }
    return externalMetadata.seasonSummaries.first { $0.seasonNumber == 0 && ($0.episodeCount ?? 0) > 0 }
  }

  /// The specials as the rail's own kind of entry, one there is nothing to play for: their
  /// menu, Info and marks are the same. Not in `entries`: the rail, the count of seasons and
  /// episodes, Play and the next episode know nothing of them.
  var specialEntries: [RailEntry] {
    guard let season = ExternalTitle.specialsSeason, specialsSummary != nil else { return [] }
    let rows = Dictionary(grouping: specials, by: \.episodeNumber)
    return rows.keys.sorted().compactMap { number in
      guard let same = rows[number], let first = same.first,
            var schedule = Self.enrichedSchedule(first, from: same) else { return nil }
      schedule.name = KinoEpisodeGrid.preferredName(same.compactMap(\.name), number: number)
      return .unavailable(season: season, schedule: schedule)
    }
  }

  func loadSpecialEpisodes() async {
    guard specials.isEmpty, specialsSummary != nil, let loadSpecials else { return }
    let rows = await loadSpecials()
    guard !Task.isCancelled, !rows.isEmpty else { return }
    specials = rows
  }

  /// Does what belongs to the page — plays, leads to «Где смотреть», opens another sheet —
  /// after the list has gone; at once when there is none.
  func leaveEpisodeList(then action: @escaping () -> Void) {
    guard episodeListStart != nil else { return action() }
    afterEpisodeList = action
    episodeListStart = nil
  }

  func runAfterEpisodeList() {
    let action = afterEpisodeList
    afterEpisodeList = nil
    action?()
  }

#if DEBUG
  /// `-PIRATICOpenEpisodeList next|specials`: the list opens by itself, for screenshots.
  func debugOpenEpisodeList() async {
    guard !debugOpenedEpisodeList,
          let start = UserDefaults.standard.string(forKey: "PIRATICOpenEpisodeList")
            .flatMap(EpisodeListStart.init(rawValue:)) else { return }
    try? await Task.sleep(for: .seconds(4))
    guard !Task.isCancelled, !debugOpenedEpisodeList else { return }
    debugOpenedEpisodeList = true
    episodeListStart = start
  }
#endif

  func episodeListSheet(_ start: EpisodeListStart) -> some View {
    EpisodeListSheet(
      title: seriesTitle,
      start: start,
      content: episodeListContent(),
      chrome: episodeListChrome,
      card: { listCard(for: $0) },
      menuEntries: { listMenuEntries(for: $0) },
      seasonMenu: { block in AnyView(listSeasonMenu(block)) },
      actions: EpisodeListSheet.Actions(
        appeared: { item in
          if let season = item.entry.season, season.id != ExternalTitle.specialsSeason?.id {
            hydrate(around: season.id)
          }
        },
        press: { pressListItem($0) },
        info: { presentEpisodeInfo(entryID: $0.entry.id) },
        mark: { pressListMark($0) },
        markUpTo: { markWatched(upTo: $0) },
        markSeason: { pressSeasonMark($0) },
        close: { episodeListStart = nil }))
      .task(id: specialsSummary != nil) { await loadSpecialEpisodes() }
  }

  // MARK: Content

  func episodeListContent() -> EpisodeListContent {
    let tabs = tabs
    let chips = seasonNumbers(tabs)
    let rows = listRows(chips: chips)
    let bySeason = Dictionary(grouping: rows.episodes + rows.specials) { $0.entry.season?.id }
    var content = EpisodeListContent()
    content.noun = noun

    func add(_ season: Season, number: Int, count: Int? = nil) {
      let items = bySeason[season.id] ?? []
      let info = seasonCardInfo(seasonID: season.id, number: number, entries: items.map(\.entry),
                                posterWidth: PickerSheetThumb.poster.size.width)
      let episodes = info.episodes ?? count.flatMap { EpisodesLeftText($0, noun: noun)?.formatted() }
      let block = Self.listBlock(id: Self.blockID(season), info: info, episodes: episodes, rows: items)
      let out = items.filter(\.isOut)
      let watched = out.filter { $0.mark == .watched }.count
      let mark: EpisodeListMark? = if out.isEmpty {
        !items.isEmpty && items.allSatisfy { $0.mark == .upcoming } ? .upcoming : nil
      } else if watched == 0 || watched == out.count {
        watched == 0 ? .unwatched : .watched
      } else {
        .partly(Double(watched) / Double(out.count))
      }
      content.blocks.append(block)
      content.seasons[block.id] = .init(season: season, number: number, mark: mark, watched: watched, total: out.count)
    }

    if let summary = specialsSummary, let season = ExternalTitle.specialsSeason {
      add(season, number: 0, count: summary.episodeCount)
    }
    for season in seasons.filter({ $0.number == 0 }) + seasons.filter({ $0.number != 0 }) {
      add(season, number: Self.isGapSeason(season.id) ? season.number : chips[season.id] ?? season.number)
    }

    // Specials are no season and none of its episodes. Counted as the season's card counts:
    // the seasons whose names have not come yet too.
    let count = knownEpisodeCount(rows.episodes.map(\.entry))
    let seasonCount = seasons.filter { $0.number != 0 && (!$0.episodes.isEmpty || isCatalogOnly) }.count
    content.subtitle = [SeasonCountText(seasonCount)?.formatted(), EpisodesLeftText(count, noun: noun)?.formatted()]
      .compactMap { $0 }.joined(separator: " · ").nilIfEmpty

    // On a page built from TMDB the announced season is one of `seasons`, listed above.
    if let tab = tabs.last, tab.status == .soon, !seasons.contains(where: { $0.id == tab.id }) {
      let info = standInInfo(for: tab)
      let block = Self.listBlock(id: "season-\(tab.id)", info: info, episodes: info.episodes, rows: [])
      content.upcomingTab = tab
      content.blocks.append(block)
    }
    content.nextID = nextItem(in: rows.episodes)?.id
    return content
  }

  private static func listBlock(id: String, info: SeasonCardInfo, episodes: String?,
                                rows: [EpisodeListItem]) -> EpisodeListBlock<EpisodeListItem> {
    EpisodeListBlock(id: id, title: info.title,
                     subtitle: [info.years, episodes].compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
                     posters: [info.posterURL, info.fallbackPosterURL].compactMap { $0 }, rows: rows)
  }

  /// The number each season's pill shows, by `Season.id`.
  private func seasonNumbers(_ tabs: [SeasonTab]) -> [Int: Int] {
    Dictionary(tabs.map { ($0.id, $0.first) }, uniquingKeysWith: { first, _ in first })
  }

  /// Every row in order. The specials are apart: they are neither counted, nor rated beside
  /// the series' episodes, nor «previous» to any of them.
  private func listRows(chips: [Int: Int]) -> (episodes: [EpisodeListItem], specials: [EpisodeListItem]) {
    let all = listItems(entries + specialEntries, chips: chips)
    let episodes = badged(all.filter { $0.entry.season?.number != 0 })
    return (Self.notingUnwatched(episodes), Self.notingUnwatched(all.filter { $0.entry.season?.number == 0 }))
  }

  private static func notingUnwatched(_ items: [EpisodeListItem]) -> [EpisodeListItem] {
    var unwatchedBefore = false
    return items.map { item in
      var item = item
      item.hasUnwatchedBefore = unwatchedBefore
      if item.mark != .watched, item.mark != .upcoming { unwatchedBefore = true }
      return item
    }
  }

  /// Where the list opens: the episode Play opens, else the first not watched, else, with
  /// everything watched, the last one out.
  private func nextItem(in all: [EpisodeListItem]) -> EpisodeListItem? {
    func isUnwatched(_ item: EpisodeListItem) -> Bool {
      guard case .partly = item.mark else { return item.mark == .unwatched }
      return true
    }
    let opening = openingEpisodeID.flatMap { id in all.first { $0.entry.id == id } }
    if let next = opening.flatMap({ isUnwatched($0) ? $0 : nil }) ?? all.first(where: isUnwatched) { return next }
    return all.contains { $0.mark == .watched } ? all.last(where: \.isOut) : nil
  }

  // MARK: Rows

  private struct OfficialKey: Hashable {
    let season: Int
    let episode: Int
  }

  private func listItems(_ entries: [RailEntry], chips: [Int: Int]) -> [EpisodeListItem] {
    // `enrichedSchedule` looks through every row it is given: once per episode over a long
    // show's whole list is a hang, so each gets its own rows.
    let official = Dictionary(grouping: officialEpisodes) {
      OfficialKey(season: $0.seasonNumber, episode: $0.episodeNumber)
    }
    let marked = EpisodeMarkStore.shared.watched(itemID: itemID)
    let shown = entries.filter { $0.season != nil }
    let schedules = shown.map { entry -> EpisodeSchedule in
      let own = entry.schedule
      let fallback = entry.season.map { chips[$0.id] ?? KinoPubMediaMapping.seasonNumber($0) } ?? 0
      let key = OfficialKey(season: own?.seasonNumber ?? fallback, episode: own?.episodeNumber ?? entry.episodeNumber)
      return Self.enrichedSchedule(own, from: official[key] ?? [],
                                   fallbackSeason: key.season, fallbackEpisode: key.episode)
        ?? pendingSchedule(for: entry)
        ?? EpisodeSchedule(episodeNumber: key.episode, seasonNumber: key.season)
    }
    // The seasons whose schedule has not been asked for yet have their scores already.
    let scored = EpisodeServiceScores.overlay(IMDbEpisodeScores.overlay(schedules, with: episodeScores),
                                              with: episodeServiceScores)
    return zip(shown, scored).map { listItem($0, schedule: $1, marked: marked) }
  }

  /// - Parameter marked: the watched among the episodes Кинопаб does not have.
  private func listItem(_ entry: RailEntry, schedule: EpisodeSchedule,
                        marked: Set<EpisodeNumber>) -> EpisodeListItem {
    let number = entry.episodeNumber
    let minutes = schedule.runtime.flatMap { (1...1_000).contains($0) ? $0 : nil }
    var name: String?
    var date: String?
    var seconds = minutes.map { $0 * 60 }
    var mark: EpisodeListMark?
    switch entry {
    case .playable(_, let episode, _), .placeholder(_, let episode):
      // A skeleton TMDB only counts has a made-up id, and nothing but its number
      // and the day its season starts.
      guard episode.id > 0 else {
        if let pending = pendingSchedule(for: entry) {
          date = pendingState(pending)?.caption(withTime: false)
          if isPendingAhead(pending) { mark = .upcoming }
        }
        break
      }
      name = EpisodeSpoilers.shownTitle(Self.displayTitle(episode: episode, schedule: schedule), of: episode)
      date = Self.dateLabel(episode: episode, schedule: schedule)
      if episode.duration >= 60 { seconds = episode.duration }
      mark = Self.clocksOut(episode, schedule) ? .upcoming
        : episode.watchProgress.resumeFraction.map { .partly($0) }
        ?? (episode.showsWatched ? .watched : .unwatched)
    case .unavailable:
      let state = MissingEpisodeAirState(airDate: schedule.airDate)
      name = EpisodeTitle.meaningful(schedule.name, number: schedule.episodeNumber)
      date = isOutUndated(schedule) ? nil : state.caption(withTime: false)
      mark = marked.contains(Self.number(schedule)) ? .watched
        : isOut(schedule) || playsElsewhere(schedule) ? .unwatched : .upcoming
    case .missingSeasons:
      break
    }
    return EpisodeListItem(id: Self.listID(entry.id), entry: entry, schedule: schedule,
                           title: EpisodeText(season: nil, number: number, name: name, noun: noun).listItem(),
                           date: date,
                           score: mark == .upcoming ? nil : Self.episodeScore(schedule, scores: scoresPreference),
                           runtime: seconds.flatMap { RuntimeText(seconds: $0).formatted(.medium) },
                           mark: mark,
                           glyph: mark == .upcoming ? .play : waitingGlyph(for: entry) ?? .play)
  }

  private static func ranked(_ items: [EpisodeListItem]) -> [EpisodeHighlights.Episode] {
    items.compactMap { .init(id: $0.id, score: $0.score) }
  }

  /// The series' best and worst episode by its score, and every season's finale.
  private func badged(_ items: [EpisodeListItem]) -> [EpisodeListItem] {
    let extremes = EpisodeHighlights.extremes(of: Self.ranked(items),
                                              episodeCount: items.filter { $0.mark != .upcoming }.count)
    return items.map { item in
      var item = item
      if item.id == extremes.highest { item.badges.append(.highestRated) }
      if item.id == extremes.lowest { item.badges.append(.lowestRated) }
      if item.schedule?.isSeasonFinale == true { item.badges.append(.seasonFinale) }
      return item
    }
  }

  // MARK: «Лучшие»

  /// What the best are worked out from. Not again while they are on screen: cards would
  /// change places under the finger as a season's schedule comes in.
  struct BestEpisodesKey: Equatable {
    let isShown: Bool
    let isAnswered: Bool
    let episodes: Int
    let official: Int
    let scores: Int
    let serviceScores: Int
    let preference: TitleScoresPreference
  }

  var bestEpisodesKey: BestEpisodesKey {
    BestEpisodesKey(isShown: showsBest, isAnswered: episodeScoresAnswered,
                    episodes: seasons.reduce(0) { $0 + $1.episodes.count },
                    official: officialEpisodes.count, scores: episodeScores.count,
                    serviceScores: episodeServiceScores.count, preference: scoresPreference)
  }

  /// The best of a long show for the pill beside the seasons, best first; none for a short
  /// one. Kept in the rail's memory: a page opened again has the pill from its first frame.
  func updateBestEpisodes() {
    guard !showsBest else { return }
    defer {
      if episodeScoresAnswered {
        rail.bestIsSettled = true
        // The star was pressed before anybody knew, and there is nothing under it.
        if rail.bestEntryIDs.isEmpty { rail.showsBest = false }
      }
    }
    guard isLongShow, !(episodeScores.isEmpty && episodeServiceScores.isEmpty) else { return }
    let items = listItems(entries, chips: seasonNumbers(tabs)).filter { $0.entry.season?.number != 0 }
    let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let best = EpisodeHighlights.best(of: Self.ranked(items)).compactMap { byID[$0] }
    rail.bestSchedules = Dictionary(best.compactMap { item in item.schedule.map { (item.entry.id, $0) } },
                                    uniquingKeysWith: { first, _ in first })
    let ids = best.map(\.entry.id)
    if rail.bestEntryIDs != ids { rail.bestEntryIDs = ids }
  }

  /// The best among `entries`, as the star's menu has them stand.
  func arrangedBest(_ entries: [RailEntry]) -> [RailEntry] {
    let picked = Set(rail.bestEntryIDs)
    let byID = Dictionary(entries.filter { picked.contains($0.id) }.map { ($0.id, $0) },
                          uniquingKeysWith: { first, _ in first })
    return rail.bestOrder.arranged(best: rail.bestEntryIDs, shuffled: rail.shuffledBestIDs, listed: entries.map(\.id))
      .compactMap { byID[$0] }
  }

  /// The seasons whose schedule «Лучшие» still lack, and what an ask waits for: one made
  /// before the title's metadata was in came to nothing.
  struct BestSchedulesRequest: Equatable {
    let seasons: [Int]
    let knownSeasons: Int
    let awaitsGrid: Bool
  }

  func bestSchedulesRequest(_ best: [RailEntry]) -> BestSchedulesRequest {
    BestSchedulesRequest(seasons: seasonsWithoutSchedule(best).map(\.id),
                         knownSeasons: externalMetadata.seasonSummaries.count, awaitsGrid: awaitsEpisodeGrid)
  }

  /// The best stand in seasons nobody scrolled to, so their dates and synopses are asked for
  /// here (Sasha, 2026-12-26). Those seasons alone: `hydrate` opens the neighbours too.
  func askBestSchedules(_ best: [RailEntry]) {
    let missing = seasonsWithoutSchedule(best)
    guard !missing.isEmpty else { return }
    rail.hydratedSeasonIDs.formUnion(missing.map(\.id))
    for season in missing {
      if Self.isGapSeason(season.id), let onOfficialSeasonVisible {
        onOfficialSeasonVisible(season.number)
      } else {
        onSeasonVisible?(season.number)
      }
    }
  }

  private func seasonsWithoutSchedule(_ best: [RailEntry]) -> [Season] {
    var seen = Set<Int>()
    return best.filter { $0.schedule == nil }.compactMap(\.season).filter { seen.insert($0.id).inserted }
  }

  // MARK: Marks

  /// «Просмотрено 3 из 8».
  static func watchedCount(_ watched: Int, of total: Int) -> String {
    String(format: "EpisodeList_WatchedCount".localized, watched, total)
  }

  /// This episode alone.
  private func pressListMark(_ item: EpisodeListItem) {
    switch item.entry {
    case .playable(let season, let episode, _), .placeholder(let season, let episode):
      onToggleWatched?(episode, season)
    case .unavailable(_, let schedule):
      onMarkMissing?([Self.number(schedule)], item.mark != .watched)
    case .missingSeasons:
      break
    }
  }

  /// This episode and all before it: Кинопаб's go up to the last of them it has, the rest by
  /// their numbers — those of seasons whose names have not come yet too.
  private func markWatched(upTo item: EpisodeListItem) {
    let rows = listRows(chips: seasonNumbers(tabs))
    let list = item.entry.season?.number == 0 ? rows.specials : rows.episodes
    guard let end = list.firstIndex(where: { $0.entry.id == item.entry.id }) else { return }
    let marked = list[...end].filter { $0.mark != .upcoming }
    onMarkMissing?(Self.missingNumbers(marked, watched: true), true)
    let last = marked.last { $0.kinoEpisode != nil }
    if let (season, episode) = last?.kinoEpisode { onMarkWatchedUpTo?(episode, season) }
  }

  /// The season's mark: all of it watched, or none once all of it is.
  private func pressSeasonMark(_ blockID: String) {
    let content = episodeListContent()
    guard let head = content.seasons[blockID],
          let rows = content.blocks.first(where: { $0.id == blockID })?.rows else { return }
    let watched = head.mark != .watched
    let own = head.season.episodes
    if !own.isEmpty, own.allSatisfy(\.isWatched) != watched { onToggleSeasonWatched?(head.season) }
    onMarkMissing?(Self.missingNumbers(rows.filter(\.isOut), watched: watched), watched)
  }

  /// The numbers, as TMDB has them, of the episodes Кинопаб lacks that the mark changes.
  private static func missingNumbers(_ items: [EpisodeListItem], watched: Bool) -> [EpisodeNumber] {
    items.compactMap { item in
      guard (item.mark == .watched) != watched, item.kinoEpisode == nil else { return nil }
      if case .unavailable(_, let schedule) = item.entry { return number(schedule) }
      return item.entry.season.map { EpisodeNumber(season: $0.number, episode: item.entry.episodeNumber) }
    }
  }

  // MARK: Presses

  /// The still: plays; an episode kino.pub lacks leads to «Где смотреть», or shows its Info.
  private func pressListItem(_ item: EpisodeListItem) {
    switch item.entry {
    case .playable where item.mark != .upcoming, .placeholder where item.mark != nil && item.mark != .upcoming:
      leaveEpisodeList { playEpisodeFromMenu(id: item.entry.id) }
    case .unavailable(_, let schedule) where playsElsewhere(schedule):
      leaveEpisodeList { playFromConnectedSource(schedule) }
    case .unavailable(_, let schedule) where item.isOut && onFindElsewhere != nil:
      leaveEpisodeList { onFindElsewhere?(schedule.seasonNumber, schedule.episodeNumber) }
    default:
      presentEpisodeInfo(entryID: item.entry.id)
    }
  }

  private func listMenuEntries(for item: EpisodeListItem) -> [MediaCardContextEntry] {
    let entries: [MediaCardContextEntry]
    switch item.entry {
    case .playable(let season, let episode, _) where item.mark != .upcoming:
      entries = contextEntries(for: episode, season: season)
    case .playable, .unavailable, .placeholder:
      entries = waitingContextEntries(for: item.entry)
    default:
      return []
    }
    return entries.map(leavingList)
  }

  /// Entries that work with the list up; anything else (Play, «Где смотреть», a sheet) is
  /// the page's and waits for the list to go.
  private static let staysInList: Set = ["info", "download", "toggle-watched"]

  private func leavingList(_ entry: MediaCardContextEntry) -> MediaCardContextEntry {
    guard case .action(let action) = entry,
          !Self.staysInList.contains(action.id) else { return entry }
    return .action(MediaCardContextAction(id: action.id, title: action.title, systemImage: action.systemImage,
                                          role: action.role, isSelection: action.isSelection, isOn: action.isOn,
                                          shareURL: action.shareURL) {
      leaveEpisodeList { action.handler() }
    })
  }

  @ViewBuilder
  private func listSeasonMenu(_ blockID: String) -> some View {
    let content = episodeListContent()
    if let block = content.seasons[blockID] {
      let mark = block.total > 0 ? (isWatched: block.mark == .watched, toggle: { pressSeasonMark(blockID) }) : nil
      if block.season.id == ExternalTitle.specialsSeason?.id {
        specialsMenu(block.season, mark: mark)
      } else {
        seasonMenu(season: block.season, number: block.number, inList: true, mark: mark)
      }
    } else if let tab = content.upcomingTab {
      Button { presentSeasonInfo(standInInfo(for: tab)) } label: {
        Label("Season Details", systemImage: "info.circle")
      }
    }
  }

  /// No download, rating or pages elsewhere: none of them knows a season 0.
  @ViewBuilder
  private func specialsMenu(_ season: Season, mark: (isWatched: Bool, toggle: () -> Void)?) -> some View {
    Button {
      presentSeasonInfo(seasonCardInfo(seasonID: season.id, number: 0, entries: specialEntries,
                                       posterWidth: PickerSheetThumb.poster.size.width))
    } label: {
      Label("Season Details", systemImage: "info.circle")
    }
    if let mark {
      Button(action: mark.toggle) {
        mark.isWatched
          ? Label("Menu_MarkUnwatched", systemImage: MediaCardContextMenus.unwatchedGlyph)
          : Label("MediaAction_MarkWatchedMenu", systemImage: "checkmark")
      }
    }
  }

  // MARK: Still

  private func listCard(for item: EpisodeListItem) -> MediaCard {
    var card = stillCard(for: item)
    // The row has the words; with them the still would drop its Play chip.
    card.episodeCaption = nil
    return card
  }

  private func stillCard(for item: EpisodeListItem) -> MediaCard {
    switch item.entry {
    case .playable(let season, let episode, let schedule):
      return card(for: episode, in: season, schedule: schedule,
                  primaryAction: item.mark == .upcoming ? .openDetail : .play)
    case .placeholder(let season, let episode) where episode.id > 0:
      return card(for: episode, in: season, schedule: nil)
    default:
      var fromSource = false
      if case .unavailable(_, let schedule) = item.entry { fromSource = playsElsewhere(schedule) }
      return MediaCard(unavailableEpisodeID: item.entry.id, number: item.entry.episodeNumber, noun: noun,
                       title: item.schedule?.name, episodeLabel: nil, dateLabel: nil,
                       stillURL: item.schedule?.still?.absoluteString,
                       backdropURLs: seriesBackdropURLs.map(\.absoluteString),
                       playsElsewhere: fromSource)
    }
  }
}

// MARK: - The sheet

struct EpisodeListSheet: View {
  struct Actions {
    /// The row came into view: its season's names, dates and stills are asked for.
    let appeared: (EpisodeListItem) -> Void
    let press: (EpisodeListItem) -> Void
    let info: (EpisodeListItem) -> Void
    let mark: (EpisodeListItem) -> Void
    let markUpTo: (EpisodeListItem) -> Void
    /// By the season's block.
    let markSeason: (String) -> Void
    let close: () -> Void
  }

  let title: String
  let start: EpisodeListStart
  let content: EpisodeListContent
  let chrome: ((AnyView) -> AnyView)?
  let card: (EpisodeListItem) -> MediaCard
  let menuEntries: (EpisodeListItem) -> [MediaCardContextEntry]
  let seasonMenu: (String) -> AnyView
  let actions: Actions

  @State private var collapsed: Set<String>
  /// The season's block whose mark was pressed with some of it watched: asked first, those
  /// marks would not come back.
  @State private var asksAbout: String?

  init(title: String, start: EpisodeListStart, content: EpisodeListContent, chrome: ((AnyView) -> AnyView)?,
       card: @escaping (EpisodeListItem) -> MediaCard,
       menuEntries: @escaping (EpisodeListItem) -> [MediaCardContextEntry],
       seasonMenu: @escaping (String) -> AnyView, actions: Actions) {
    self.title = title
    self.start = start
    self.content = content
    self.chrome = chrome
    self.card = card
    self.menuEntries = menuEntries
    self.seasonMenu = seasonMenu
    self.actions = actions
    var folded: Set = [EpisodeListContent.specialsBlockID]
#if DEBUG
    if start == .specials { folded = [] }
#endif
    _collapsed = State(initialValue: folded)
  }

  var body: some View {
#if os(macOS)
    page
      .frame(minWidth: 500, idealWidth: 600, minHeight: 460, idealHeight: 700)
#else
    NavigationStack { page }
#endif
  }

  private var page: some View {
    let list = AnyView(
      list
        .pickerSheetPage(title, subtitle: content.subtitle,
                         foldAll: PickerSheetFoldAll(isAllCollapsed: isAllCollapsed,
                                                     toggle: foldable.count > 1 ? { toggleAll() } : nil),
                         close: actions.close)
        .confirmationDialog(question, isPresented: Binding(get: { asksAbout != nil }, set: { if !$0 { asksAbout = nil } }),
                            titleVisibility: .visible, presenting: asksAbout) { id in
          Button(content.seasons[id]?.mark == .watched ? "Mark Season Unwatched" : "Mark Season Watched") {
            actions.markSeason(id)
          }
          Button("Cancel", role: .cancel) {}
        })
    return chrome.map { $0(list) } ?? list
  }

  private var question: String {
    guard let season = asksAbout.flatMap({ content.seasons[$0] }) else { return "" }
    return SeasonsRailView.watchedCount(season.watched, of: season.total)
  }

  private var list: some View {
    EpisodeBlockList(
      blocks: content.blocks,
      collapsed: $collapsed,
      initialID: initialID,
      row: { row($0) },
      trailing: { seasonControl($0) },
      menu: { seasonMenu($0.id) })
    .accessibilityIdentifier("piratic.episodeList")
  }

  private var initialID: String? {
#if DEBUG
    if start == .specials { return nil }
#endif
    return content.nextID
  }

  // MARK: Rows

  private func row(_ item: EpisodeListItem) -> some View {
    EpisodeListRow(
      badges: item.badges, title: item.title, date: item.date,
      score: item.score?.value, runtime: item.runtime,
      onPicture: { actions.press(item) },
      onText: { if item.mark != nil { actions.info(item) } },
      picture: {
        MediaCardView(card: card(item), caption: .none, playGlyph: item.glyph)
          .environment(\.mediaCardHidesWatchedMark, true)
          .accessibilityLabel(Text(item.glyph == .findElsewhere ? "MediaItem_WhereToWatch" : "Play"))
      },
      trailing: { mark(item) })
    .modifier(MediaCardContextMenuModifier(isEnabled: item.mark != nil, entriesProvider: { menuEntries(item) }))
    .onAppear { actions.appeared(item) }
    .accessibilityIdentifier("piratic.episodeList.\(item.id)")
  }

  @ViewBuilder
  private func mark(_ item: EpisodeListItem) -> some View {
    switch item.mark {
    case .none:
      EmptyView()
    case .upcoming:
      EpisodeListMarkView(.upcoming).accessibilityHidden(true)
    case .some(let mark) where mark != .watched && item.hasUnwatchedBefore:
      Menu {
        Section {
          Button("EpisodeList_OnlyThis".localized(content.noun), systemImage: "checkmark.circle") { actions.mark(item) }
          Button("EpisodeList_PreviousToo", systemImage: "text.badge.checkmark") { actions.markUpTo(item) }
        } header: {
          Text(verbatim: item.title)
        }
      } label: {
        // A menu is pressed by its label's frame alone: the finger's room is in the frame,
        // and taken back outside so the row stays as it is.
        EpisodeListMarkView(mark)
          .padding(EpisodeListMetrics.markTouchInset)
          .contentShape(Rectangle())
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
      .fixedSize()
      .padding(-EpisodeListMetrics.markTouchInset)
      .accessibilityLabel(Text("MediaAction_MarkWatchedMenu"))
    case .some(let mark):
      // Watched, or the first one not watched: there is nothing to ask.
      Button { actions.mark(item) } label: { EpisodeListMarkView(mark) }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(mark == .watched ? "Menu_MarkUnwatched" : "MediaAction_MarkWatchedMenu"))
    }
  }

  // MARK: Seasons

  @ViewBuilder
  private func seasonControl(_ block: EpisodeListBlock<EpisodeListItem>) -> some View {
    if let season = content.seasons[block.id], let mark = season.mark {
      if mark == .upcoming {
        EpisodeListMarkView(mark).accessibilityHidden(true)
      } else {
        Button {
          // Nothing watched yet: nothing to lose, and the same press takes it back.
          if mark == .unwatched { actions.markSeason(block.id) } else { asksAbout = block.id }
        } label: {
          EpisodeListMarkView(mark)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(mark == .watched ? "Mark Season Unwatched" : "Mark Season Watched"))
      }
    } else if content.seasons[block.id] != nil, let first = block.rows.first {
      // Folded, it has no rows to ask for its episodes, and without them no mark: its head asks.
      Color.clear
        .frame(width: EpisodeListMetrics.markSide, height: EpisodeListMetrics.markSide)
        .accessibilityHidden(true)
        .onAppear { actions.appeared(first) }
    } else if block.id == content.blocks.last?.id, content.upcomingTab != nil {
      EpisodeListMarkView(.upcoming).accessibilityHidden(true)
    }
  }

  private var foldable: Set<String> { Set(content.blocks.filter { !$0.rows.isEmpty }.map(\.id)) }
  private var isAllCollapsed: Bool { foldable.isSubset(of: collapsed) }

  private func toggleAll() {
    withAnimation(.snappy(duration: 0.3)) {
      collapsed = isAllCollapsed ? [] : foldable
    }
  }
}

private extension String {
  var nilIfEmpty: String? { isEmpty ? nil : self }
}

#endif

/// How «Лучшие» stand in the rail: as they aired unless the star's menu says otherwise.
enum BestEpisodesOrder: CaseIterable {
  case episodes, rating, shuffled

  var title: String {
    switch self {
    case .episodes: "EpisodeList_BestInOrder".localized
    case .rating: "EpisodeList_BestByRating".localized
    case .shuffled: "EpisodeList_BestShuffled".localized
    }
  }

  var symbol: String {
    switch self {
    case .episodes: "list.number"
    case .rating: "star"
    case .shuffled: "shuffle"
    }
  }

  /// - Parameters:
  ///   - best: best first.
  ///   - shuffled: the last shuffle; of an older set of the best, it only says what it knows.
  ///   - listed: every episode of the rail, first to last.
  func arranged(best: [Int], shuffled: [Int], listed: [Int]) -> [Int] {
    switch self {
    case .rating:
      return best
    case .episodes:
      let picked = Set(best)
      return listed.filter(picked.contains)
    case .shuffled:
      let (picked, known) = (Set(best), Set(shuffled))
      return shuffled.filter(picked.contains) + best.filter { !known.contains($0) }
    }
  }
}
