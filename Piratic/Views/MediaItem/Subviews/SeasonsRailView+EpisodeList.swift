//
//  SeasonsRailView+EpisodeList.swift
//  Piratic
//
//  Every episode of the series as one list (`EpisodeBlockList`): a block per season, the
//  rows the rail's own entries, with the rail's menus, marks and Info (Sasha, 2026-12-23,
//  four screenshots of another app: «гвоздь программы это серии с сезонами»). A long show
//  has its best episodes under a tab of their own («best episodes у шоу где дофига
//  всякого», «в плашках табах»), and TMDB's specials are a folded block over the first
//  season. iPhone, iPad and Mac.
//

import SwiftUI
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

#if !os(tvOS)

/// Where the list opens.
enum EpisodeListStart: String, Identifiable {
  /// On the episode Play opens.
  case next
  /// On «Лучшие серии».
  case best
#if DEBUG
  /// On the specials, unfolded: `-PIRATICOpenEpisodeList specials`, for screenshots.
  case specials
#endif

  var id: String { rawValue }
}

/// One row: the rail's entry with everything the list says about it.
struct EpisodeListItem: Identifiable {
  var id: String
  let entry: SeasonsRailView.RailEntry
  let schedule: EpisodeSchedule?
  var badges: [EpisodeListBadge] = []
  /// «3 сезон, 4 серия», where no season stands over the row («Лучшие серии»).
  var eyebrow: String? = nil
  var title: String
  /// The name alone, under an eyebrow that has the number.
  let name: String?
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
    case .unavailable, .missingSeasons, .upcomingSeason: nil
    }
  }
}

/// The list's blocks and what «Перейти к…» offers.
struct EpisodeListContent {
  struct Destination: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let systemImage: String
  }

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
  var seasons: [String: Season] = [:]
  /// «Лучшие серии»: empty for a short show.
  var best: [EpisodeListItem] = []
  var upcomingTab: SeasonTab?
  /// «2 сезона · 13 серий».
  var subtitle: String?
  var nextID: String?
  /// The next episode, the coming one, the last out.
  var episodes: [Destination] = []
  var seasonDestinations: [Destination] = []
}

// MARK: - The rail's side

extension SeasonsRailView {

  static func listID(_ entryID: Int) -> String { "episode-\(entryID)" }
  private static func blockID(_ season: Season) -> String {
    season.number == 0 ? EpisodeListContent.specialsBlockID : "season-\(season.id)"
  }

  /// Enough episodes for «Лучшие серии» to be worth a place in the menu.
  private var isLongShow: Bool {
    max(seasons.reduce(0) { $0 + $1.episodes.count }, externalMetadata.numberOfEpisodes ?? 0)
      >= EpisodeHighlights.minimumRatedForBest
  }

  /// The iPhone's «…» at the season line: the list, and on a long show its best episodes.
  @ViewBuilder
  var episodeListMenuItems: some View {
    Button { episodeListStart = .next } label: {
      Label("TitleStatus_AllEpisodes", systemImage: "list.bullet")
    }
    .accessibilityIdentifier("piratic.title.episodeList")
    if isLongShow, !episodeScores.isEmpty {
      Button { episodeListStart = .best } label: {
        Label("EpisodeList_Best", systemImage: "trophy")
      }
    }
    Divider()
  }

  /// The scores of the whole series, for the badges of seasons whose schedule is not in
  /// yet and for the best of a long show. Two cached answers.
  func loadEpisodeScores() async {
    guard episodeScores.isEmpty || episodeServiceScores.isEmpty, let seriesEpisodeScores else { return }
    async let services = seriesServiceScores?() ?? [:]
    let scores = episodeScores.isEmpty ? await seriesEpisodeScores() : [:]
    let serviceScores = await services
    guard !Task.isCancelled else { return }
    if !scores.isEmpty { episodeScores = scores }
    if !serviceScores.isEmpty { episodeServiceScores = serviceScores }
  }

  // MARK: Specials

  /// TMDB's season 0, when it has one and Кинопаб has none of its own.
  private var specialsSummary: SeasonSummary? {
    guard page == nil, !seasons.contains(where: { $0.number == 0 }) else { return nil }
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
      schedule.name = KinoEpisodeGrid.preferredName(same.compactMap(\.name))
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
  /// `-PIRATICOpenEpisodeList next|best|specials`: the list opens by itself, for screenshots.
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
    // A season's page lists that season alone.
    let episodes = page.map { page in rows.episodes.filter { $0.entry.season?.id == page.seasonID } } ?? rows.episodes
    let bySeason = Dictionary(grouping: episodes + rows.specials) { $0.entry.season?.id }
    var content = EpisodeListContent()

    func add(_ season: Season, number: Int, count: Int? = nil) {
      let items = bySeason[season.id] ?? []
      let info = seasonCardInfo(seasonID: season.id, number: number, entries: items.map(\.entry),
                                posterWidth: PickerSheetThumb.poster.size.width)
      let episodes = info.episodes ?? count.flatMap { EpisodesLeftText($0)?.formatted() }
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
      content.seasonDestinations.append(.init(id: block.id, title: info.title,
                                              subtitle: watched == 0 ? episodes : Self.watchedCount(watched, of: out.count),
                                              systemImage: mark == .watched ? "checkmark" : ""))
    }

    if let summary = specialsSummary, let season = ExternalTitle.specialsSeason {
      add(season, number: 0, count: summary.episodeCount)
    }
    let listed = page.map { page in seasons.filter { $0.id == page.seasonID } } ?? seasons
    for season in listed.filter({ $0.number == 0 }) + listed.filter({ $0.number != 0 }) {
      add(season, number: Self.isGapSeason(season.id) ? season.number : chips[season.id] ?? season.number)
    }

    // Specials are no season and none of its episodes. Counted as the season's card counts:
    // the seasons whose names have not come yet too.
    let count = knownEpisodeCount(episodes.map(\.entry))
    let seasonCount = listed.filter { $0.number != 0 && (!$0.episodes.isEmpty || isCatalogOnly) }.count
    content.subtitle = [SeasonCountText(seasonCount)?.formatted(), EpisodesLeftText(count)?.formatted()]
      .compactMap { $0 }.joined(separator: " · ").nilIfEmpty

    if page == nil, let tab = tabs.last, tab.status == .soon {
      let info = standInInfo(for: tab)
      let block = Self.listBlock(id: "season-\(tab.id)", info: info, episodes: info.episodes, rows: [])
      content.upcomingTab = tab
      content.blocks.append(block)
      content.seasonDestinations.append(.init(id: block.id, title: info.title, subtitle: info.years, systemImage: ""))
    }
    // The series' best are the series' own tab.
    if page == nil { content.best = bestItems(episodes, chips: chips) }
    addDestinations(&content, all: episodes)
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
  /// the series' episodes, nor «previous» to any of them. A season's page weighs its episodes
  /// against the whole series' too: one best, and «previous» reaches into earlier seasons.
  private func listRows(chips: [Int: Int]) -> (episodes: [EpisodeListItem], specials: [EpisodeListItem]) {
    let all = listItems(seriesEntries + specialEntries, chips: chips)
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

  private func addDestinations(_ content: inout EpisodeListContent, all: [EpisodeListItem]) {
    func isUnwatched(_ item: EpisodeListItem) -> Bool {
      guard case .partly = item.mark else { return item.mark == .unwatched }
      return true
    }
    let opening = openingEpisodeID.flatMap { id in all.first { $0.entry.id == id } }
    let next = opening.flatMap { isUnwatched($0) ? $0 : nil } ?? all.first(where: isUnwatched)
    let latest = all.last { item in
      switch item.mark {
      case .upcoming, nil: false
      default: true
      }
    }
    // Watched through opens on the last one out.
    let hasWatched = all.contains { $0.mark == .watched }
    content.nextID = (next ?? (hasWatched ? latest : nil))?.id

    func destination(_ item: EpisodeListItem, _ title: String, _ image: String) -> EpisodeListContent.Destination {
      let season = content.seasons.count > 1
        ? item.entry.season.flatMap { content.seasons[Self.blockID($0)]?.number } : nil
      return .init(id: item.id, title: title.localized,
                   subtitle: EpisodeText(season: season, number: item.entry.episodeNumber).formatted(.long),
                   systemImage: image)
    }
    if let next { content.episodes.append(destination(next, "EpisodeList_GoToNext", "play")) }
    if let coming = all.first(where: { $0.mark == .upcoming }) {
      content.episodes.append(destination(coming, "EpisodeList_GoToUpcoming", "calendar"))
    }
    if let latest, latest.id != next?.id {
      content.episodes.append(destination(latest, "EpisodeList_GoToLatest", "sparkles.tv"))
    }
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
      // A skeleton TMDB only counts has a made-up id, and nothing but its number.
      guard episode.id > 0 else { break }
      name = EpisodeSpoilers.shownTitle(Self.displayTitle(episode: episode, schedule: schedule), of: episode)
      date = Self.dateLabel(episode: episode, schedule: schedule)
      if episode.duration >= 60 { seconds = episode.duration }
      mark = Self.clocksOut(episode, schedule) ? .upcoming
        : episode.watchProgress.resumeFraction.map { .partly($0) }
        ?? (episode.showsWatched ? .watched : .unwatched)
    case .unavailable:
      let state = MissingEpisodeAirState(airDate: schedule.airDate)
      name = EpisodeTitle.meaningful(schedule.name)
      date = isOutUndated(schedule) ? nil : state.caption(withTime: false)
      mark = marked.contains(Self.number(schedule)) ? .watched
        : isOut(schedule) || soap4meHas(schedule) ? .unwatched : .upcoming
    case .missingSeasons, .upcomingSeason:
      break
    }
    return EpisodeListItem(id: Self.listID(entry.id), entry: entry, schedule: schedule,
                           title: EpisodeText(season: nil, number: number, name: name).listItem(),
                           name: name,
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

  private func bestItems(_ items: [EpisodeListItem], chips: [Int: Int]) -> [EpisodeListItem] {
    let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return EpisodeHighlights.best(of: Self.ranked(items)).compactMap { id in
      guard var item = byID[id], let season = item.entry.season else { return nil }
      item.id = "best-\(item.id)"
      item.eyebrow = EpisodeText(season: chips[season.id] ?? season.number, number: item.entry.episodeNumber)
        .formatted(.long)
      item.title = item.name ?? item.title
      item.badges = []
      return item
    }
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
    case .missingSeasons, .upcomingSeason:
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
    case .unavailable(_, let schedule) where soap4meHas(schedule):
      leaveEpisodeList { playFromSoap4me(season: schedule.seasonNumber, episode: schedule.episodeNumber, eid: nil) }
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
    case .playable, .unavailable:
      entries = waitingContextEntries(for: item.entry)
    default:
      return []
    }
    return entries.map(leavingList)
  }

  /// Entries that work with the list up; anything else (Play, «Где смотреть», a sheet) is
  /// the page's and waits for the list to go.
  private static let staysInList: Set = ["info", "download", "toggle-watched", "toggle-watchlist"]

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
      Button { openSeason(standInInfo(for: tab)) } label: {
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
      return card(for: episode, in: season, schedule: schedule, fallbackStill: seriesBackdropURL,
                  primaryAction: item.mark == .upcoming ? .openDetail : .play)
    case .placeholder(let season, let episode) where episode.id > 0:
      return card(for: episode, in: season, schedule: nil, fallbackStill: seriesBackdropURL)
    default:
      var fromSoap4me = false
      if case .unavailable(_, let schedule) = item.entry { fromSoap4me = soap4meHas(schedule) }
      return MediaCard(unavailableEpisodeID: item.entry.id, number: item.entry.episodeNumber,
                       title: item.schedule?.name, episodeLabel: nil, dateLabel: nil,
                       stillURL: (item.schedule?.still ?? seriesBackdropURL)?.absoluteString,
                       playsElsewhere: fromSoap4me)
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

  private enum Tab { case all, best }

  @State private var tab: Tab
  @State private var collapsed: Set<String>
  @State private var target: EpisodeListTarget?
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
    _tab = State(initialValue: start == .best ? .best : .all)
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
      // Info over this sheet is a sheet of its own, not a panel on the page under it.
      .environment(\.infoPopupHost, nil)
#else
    NavigationStack { page }
#endif
  }

  private var page: some View {
    let list = AnyView(
      shownList
        .safeAreaBar(edge: .top, spacing: 0) {
          if !content.best.isEmpty { tabs }
        }
        .pickerSheetPage(title, subtitle: content.subtitle, close: actions.close)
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

  /// «Все серии | Лучшие», on a show long enough to have the second.
  private var tabs: some View {
    Picker("Show", selection: $tab) {
      Text("TitleStatus_AllEpisodes").tag(Tab.all)
      Text("EpisodeList_BestTab").tag(Tab.best)
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
    .padding(.bottom, 8)
    .frame(maxWidth: .infinity)
    .accessibilityIdentifier("piratic.episodeList.tabs")
  }

  @ViewBuilder
  private var shownList: some View {
    if tab == .best, !content.best.isEmpty {
      EpisodeBlockList(
        blocks: [EpisodeListBlock(id: "best", title: "", rows: content.best, showsHeader: false)],
        collapsed: .constant([]),
        row: { row($0) },
        trailing: { _ in EmptyView() },
        menu: { _ in EmptyView() })
      .accessibilityIdentifier("piratic.episodeList.best")
    } else {
      list
    }
  }

  private var list: some View {
    EpisodeBlockList(
      blocks: content.blocks,
      collapsed: $collapsed,
      target: $target,
      initialID: initialID,
      row: { row($0) },
      trailing: { seasonControl($0) },
      menu: { seasonMenu($0.id) })
    .episodeListBar(isShown: hasBar) { bar }
    .accessibilityIdentifier("piratic.episodeList")
  }

  private var initialID: String? {
#if DEBUG
    if start == .specials { return nil }
#endif
    return content.nextID
  }

  private var bar: some View {
    EpisodeListBar(isAllCollapsed: isAllCollapsed, toggleAll: foldable.count > 1 ? { toggleAll() } : nil) {
      EpisodeListDestinations(episodes: content.episodes, seasons: content.seasonDestinations) { id in
        target = EpisodeListTarget(id)
      }
    }
  }

  // MARK: Rows

  private func row(_ item: EpisodeListItem) -> some View {
    EpisodeListRow(
      badges: item.badges, eyebrow: item.eyebrow, title: item.title, date: item.date,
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
          Button("EpisodeList_OnlyThis", systemImage: "checkmark.circle") { actions.mark(item) }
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

  /// One short season fits the sheet: nowhere to go and nothing to fold.
  private var hasBar: Bool {
    foldable.count > 1 || content.blocks.reduce(0) { $0 + $1.rows.count } > 8
  }

  private func toggleAll() {
    withAnimation(.snappy(duration: 0.3)) {
      collapsed = isAllCollapsed ? [] : foldable
    }
  }
}

/// «Перейти к…»: the episodes worth finding, then the seasons.
struct EpisodeListDestinations: View {
  let episodes: [EpisodeListContent.Destination]
  let seasons: [EpisodeListContent.Destination]
  let go: (String) -> Void

  var body: some View {
    Section { ForEach(episodes) { row($0) } }
    if seasons.count > 1 {
      Section { ForEach(seasons) { row($0) } }
    }
  }

  private func row(_ destination: EpisodeListContent.Destination) -> some View {
    Button { go(destination.id) } label: {
      Text(verbatim: destination.title)
      if let subtitle = destination.subtitle { Text(verbatim: subtitle) }
      if !destination.systemImage.isEmpty { Image(systemName: destination.systemImage) }
    }
  }
}

private extension String {
  var nilIfEmpty: String? { isEmpty ? nil : self }
}

#endif
