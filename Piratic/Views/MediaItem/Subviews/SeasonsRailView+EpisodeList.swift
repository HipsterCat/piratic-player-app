//
//  SeasonsRailView+EpisodeList.swift
//  Piratic
//
//  Every episode of the series as one list (`EpisodeBlockList`): a block per season, the
//  rows the rail's own entries, with the rail's menus, marks and Info (Sasha, 2026-12-23,
//  four screenshots of another app: «гвоздь программы это серии с сезонами»). A long show
//  gets its best episodes as a block of their own on top («best episodes у шоу где дофига
//  всякого»). iPhone, iPad and Mac.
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

  var id: String { rawValue }
}

/// One row: the rail's entry with everything the list says about it.
struct EpisodeListItem: Identifiable {
  let id: String
  let entry: SeasonsRailView.RailEntry
  let schedule: EpisodeSchedule?
  var badges: [EpisodeListBadge] = []
  /// «3 сезон, 4 серия», where no season stands over the row («Лучшие серии»).
  var eyebrow: String? = nil
  let title: String
  /// The name alone, under an eyebrow that has the number.
  let name: String?
  let date: String?
  let scores: MediaScores?
  let runtime: String?
  /// Nil while nothing is known of the episode but its number.
  let mark: EpisodeListMark?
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
  }

  static let bestBlockID = "best"

  var blocks: [EpisodeListBlock<EpisodeListItem>] = []
  var seasons: [String: Season] = [:]
  var upcomingTab: SeasonTab?
  /// «2 сезона · 13 серий».
  var subtitle: String?
  var nextID: String?
  /// The next episode, the coming one, the last out, the best.
  var episodes: [Destination] = []
  var seasonDestinations: [Destination] = []

  var hasBest: Bool { blocks.first?.id == Self.bestBlockID }
}

// MARK: - The rail's side

extension SeasonsRailView {

  static func listID(_ entryID: Int) -> String { "episode-\(entryID)" }
  private static func blockID(_ seasonID: Int) -> String { "season-\(seasonID)" }

  /// Enough episodes for «Лучшие серии» to be worth a place in the menu.
  private var isLongShow: Bool {
    seasons.reduce(0) { $0 + $1.episodes.count } >= EpisodeHighlights.minimumRatedForBest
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

  /// IMDb's scores of the whole series, for the badges of seasons whose schedule is not in
  /// yet and for the best of a long show. One cached answer.
  func loadEpisodeScores() async {
    guard episodeScores.isEmpty, let seriesEpisodeScores else { return }
    let scores = await seriesEpisodeScores()
    guard !Task.isCancelled, !scores.isEmpty else { return }
    episodeScores = scores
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
  /// `-PIRATICOpenEpisodeList next|best`: the list opens by itself, for screenshots.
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
          if let season = item.entry.season { hydrate(around: season.id) }
        },
        press: { pressListItem($0) },
        info: { presentEpisodeInfo(entryID: $0.entry.id) },
        mark: { pressListMark($0) },
        markSeason: onToggleSeasonWatched,
        close: { episodeListStart = nil }))
  }

  // MARK: Content

  func episodeListContent() -> EpisodeListContent {
    let entries = entries
    let tabs = tabs
    let chips = Dictionary(tabs.map { ($0.id, $0.first) }, uniquingKeysWith: { first, _ in first })
    let rows = listItems(entries, chips: chips)
    let bySeason = Dictionary(grouping: rows) { $0.entry.season?.id }
    let poster = PickerSheetThumb.poster.size.width

    var content = EpisodeListContent()
    // A season's page lists that season alone.
    let listed = page.map { page in seasons.filter { $0.id == page.seasonID } } ?? seasons
    for season in listed {
      let items = badged(bySeason[season.id] ?? [])
      let number = Self.isGapSeason(season.id) ? season.number : chips[season.id] ?? season.number
      let info = seasonCardInfo(seasonID: season.id, number: number, entries: items.map(\.entry), posterWidth: poster)
      let id = Self.blockID(season.id)
      content.blocks.append(EpisodeListBlock(
        id: id, title: info.title,
        subtitle: [info.years, info.episodes].compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
        art: .poster([info.posterURL, info.fallbackPosterURL].compactMap { $0 }),
        rows: items))
      let mark = seasonMark(season, items: items)
      content.seasons[id] = .init(season: season, number: number, mark: mark)
      content.seasonDestinations.append(.init(id: id, title: info.title,
                                              subtitle: Self.watchedCount(season) ?? info.episodes,
                                              systemImage: mark == .watched ? "checkmark" : ""))
    }

    let count = knownListCount(content)
    let kinoCount = listed.filter { !$0.episodes.isEmpty || isCatalogOnly }.count
    content.subtitle = [SeasonCountText(kinoCount)?.formatted(), EpisodesLeftText(count)?.formatted()]
      .compactMap { $0 }.joined(separator: " · ").nilIfEmpty

    let all = content.blocks.flatMap(\.rows)
    if page == nil, let tab = tabs.last, tab.status == .soon {
      let info = standInInfo(for: tab)
      let id = Self.blockID(tab.id)
      content.upcomingTab = tab
      content.blocks.append(EpisodeListBlock(
        id: id, title: info.title,
        subtitle: [info.years, info.episodes].compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
        art: .poster([info.posterURL, info.fallbackPosterURL].compactMap { $0 }), rows: []))
      content.seasonDestinations.append(.init(id: id, title: info.title, subtitle: info.years, systemImage: ""))
    }

    let best = bestItems(all, chips: chips)
    if !best.isEmpty {
      content.blocks.insert(EpisodeListBlock(id: EpisodeListContent.bestBlockID,
                                             title: "EpisodeList_Best".localized,
                                             subtitle: "EpisodeList_BestSubtitle".localized,
                                             art: .symbol("trophy.fill"), rows: best), at: 0)
    }
    addDestinations(&content, all: all)
    return content
  }

  /// Provisional skeletons hold room, they are not counted.
  private func knownListCount(_ content: EpisodeListContent) -> Int {
    content.blocks.flatMap(\.rows).filter { $0.mark != nil }.count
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
    // Watched through opens on the last one out; with nothing here to watch, on the first
    // season, the best episodes above it.
    let hasWatched = all.contains { $0.mark == .watched }
    content.nextID = (next ?? (hasWatched ? latest : nil))?.id
      ?? content.blocks.first { $0.id != EpisodeListContent.bestBlockID }?.id

    func destination(_ item: EpisodeListItem, _ title: String, _ image: String) -> EpisodeListContent.Destination {
      let season = content.seasons.count > 1
        ? content.seasons[Self.blockID(item.entry.season?.id ?? 0)]?.number : nil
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
    if content.hasBest {
      content.episodes.append(.init(id: EpisodeListContent.bestBlockID, title: "EpisodeList_Best".localized,
                                    subtitle: nil, systemImage: "trophy"))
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
    let scored = IMDbEpisodeScores.overlay(schedules, with: episodeScores)
    return zip(shown, scored).map { listItem($0, schedule: $1) }
  }

  private func listItem(_ entry: RailEntry, schedule: EpisodeSchedule) -> EpisodeListItem {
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
      date = state.caption(withTime: false)
      mark = soap4meHas(schedule) ? .unwatched
        : !state.isAired ? .upcoming
        : onFindElsewhere != nil ? .findElsewhere : .missing
    case .missingSeasons, .upcomingSeason:
      break
    }
    return EpisodeListItem(id: Self.listID(entry.id), entry: entry, schedule: schedule,
                           title: EpisodeText(season: nil, number: number, name: name).listItem(),
                           name: name,
                           date: date,
                           scores: mark == .upcoming ? nil : listScores(schedule),
                           runtime: seconds.flatMap { RuntimeText(seconds: $0).formatted(.medium) },
                           mark: mark)
  }

  /// One score a row: IMDb's, else TMDB's, skipping one switched off in Settings › Ratings.
  private func listScores(_ schedule: EpisodeSchedule) -> MediaScores? {
    if scoresPreference.isShown(.imdb), let imdb = schedule.imdbRating, imdb > 0 {
      return MediaScores(imdb: imdb, imdbVotes: schedule.imdbVotes)
    }
    if scoresPreference.isShown(.tmdb), let tmdb = schedule.voteAverage, tmdb > 0, tmdb <= 10 {
      return MediaScores(tmdb: tmdb, tmdbVotes: schedule.voteCount)
    }
    return nil
  }

  private static func ranked(_ item: EpisodeListItem) -> EpisodeHighlights.Episode {
    EpisodeHighlights.Episode(
      id: item.id,
      imdb: .init(item.schedule?.imdbRating, votes: item.schedule?.imdbVotes),
      tmdb: .init(item.schedule?.voteAverage, votes: item.schedule?.voteCount))
  }

  /// The season's best and worst episode by its score, and its finale.
  private func badged(_ items: [EpisodeListItem]) -> [EpisodeListItem] {
    let extremes = EpisodeHighlights.extremes(of: items.filter { $0.scores != nil }.map(Self.ranked))
    return items.map { item in
      var item = item
      if item.id == extremes?.highest { item.badges.append(.highestRated) }
      if item.id == extremes?.lowest { item.badges.append(.lowestRated) }
      if item.schedule?.isSeasonFinale == true { item.badges.append(.seasonFinale) }
      return item
    }
  }

  private func bestItems(_ items: [EpisodeListItem], chips: [Int: Int]) -> [EpisodeListItem] {
    let best = EpisodeHighlights.best(of: items.filter { $0.scores != nil }.map(Self.ranked))
    guard !best.isEmpty else { return [] }
    let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return best.compactMap { id in
      guard let item = byID[id], let season = item.entry.season else { return nil }
      let number = chips[season.id] ?? season.number
      return EpisodeListItem(id: "best-\(item.id)", entry: item.entry, schedule: item.schedule,
                             eyebrow: EpisodeText(season: number, number: item.entry.episodeNumber).formatted(.long),
                             title: item.name ?? item.title, name: item.name, date: item.date, scores: item.scores,
                             runtime: item.runtime, mark: item.mark)
    }
  }

  // MARK: Marks

  /// Episodes that can be watched: what a season's mark counts.
  private static func watchable(_ season: Season) -> [Episode] {
    season.episodes.filter(\.isOnService)
  }

  private func seasonMark(_ season: Season, items: [EpisodeListItem]) -> EpisodeListMark? {
    let episodes = Self.watchable(season)
    guard !episodes.isEmpty else {
      return !items.isEmpty && items.allSatisfy { $0.mark == .upcoming } ? .upcoming : nil
    }
    let watched = episodes.filter(\.isWatched).count
    if watched == episodes.count { return .watched }
    return watched == 0 ? .unwatched : .partly(Double(watched) / Double(episodes.count))
  }

  /// «Просмотрено 3 из 8», nil with nothing watched yet.
  private static func watchedCount(_ season: Season) -> String? {
    let episodes = watchable(season)
    let watched = episodes.filter(\.isWatched).count
    return watched == 0 ? nil : String(format: "EpisodeList_WatchedCount".localized, watched, episodes.count)
  }

  // MARK: Presses

  /// The still: plays; an episode kino.pub lacks goes where its mark says, or shows its Info.
  private func pressListItem(_ item: EpisodeListItem) {
    switch item.entry {
    case .playable where item.mark != .upcoming, .placeholder where item.mark != nil && item.mark != .upcoming:
      leaveEpisodeList { playEpisodeFromMenu(id: item.entry.id) }
    case .unavailable(_, let schedule) where soap4meHas(schedule):
      leaveEpisodeList { playFromSoap4me(season: schedule.seasonNumber, episode: schedule.episodeNumber, eid: nil) }
    case .unavailable(_, let schedule) where item.mark == .findElsewhere:
      leaveEpisodeList { onFindElsewhere?(schedule.seasonNumber, schedule.episodeNumber) }
    default:
      presentEpisodeInfo(entryID: item.entry.id)
    }
  }

  private func pressListMark(_ item: EpisodeListItem) {
    switch item.entry {
    case .playable(let season, let episode, _), .placeholder(let season, let episode):
      onToggleWatched?(episode, season)
    default:
      pressListItem(item)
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
      seasonMenu(season: block.season, number: block.number, inList: true)
    } else if let tab = content.upcomingTab, blockID != EpisodeListContent.bestBlockID {
      Button { openSeason(standInInfo(for: tab)) } label: {
        Label("Season Details", systemImage: "info.circle")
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
      return MediaCard(unavailableEpisodeID: item.entry.id, number: item.entry.episodeNumber,
                       title: item.schedule?.name, episodeLabel: nil, dateLabel: nil,
                       stillURL: (item.schedule?.still ?? seriesBackdropURL)?.absoluteString)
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
    /// Nil: nothing to mark (a page built from TMDB).
    let markSeason: ((Season) -> Void)?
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

  @State private var collapsed: Set<String> = []
  @State private var target: EpisodeListTarget?
  /// The season whose mark was pressed with some of it watched: asked first, those marks
  /// would not come back.
  @State private var asksAbout: Season?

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
      list
        .pickerSheetPage(title, subtitle: content.subtitle, close: actions.close)
        .confirmationDialog(asksAbout.map(question) ?? "",
                            isPresented: Binding(get: { asksAbout != nil }, set: { if !$0 { asksAbout = nil } }),
                            titleVisibility: .visible, presenting: asksAbout) { season in
          Button(season.isWatchedThrough ? "Mark Season Unwatched" : "Mark Season Watched") {
            actions.markSeason?(season)
          }
          Button("Cancel", role: .cancel) {}
        })
    return chrome.map { $0(list) } ?? list
  }

  private func question(_ season: Season) -> String {
    let watched = season.episodes.filter(\.isWatched).count
    return String(format: "EpisodeList_WatchedCount".localized, watched, season.episodes.count)
  }

  private var list: some View {
    EpisodeBlockList(
      blocks: content.blocks,
      collapsed: $collapsed,
      target: $target,
      initialID: start == .best ? EpisodeListContent.bestBlockID : content.nextID,
      row: { row($0) },
      trailing: { seasonControl($0) },
      menu: { seasonMenu($0.id) })
    .episodeListBar(isShown: hasBar) { bar }
    .accessibilityIdentifier("piratic.episodeList")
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
      scores: item.scores, runtime: item.runtime,
      onPicture: { actions.press(item) },
      onText: { if item.mark != nil { actions.info(item) } },
      picture: {
        MediaCardView(card: card(item), caption: .none)
          .environment(\.mediaCardHidesWatchedMark, true)
          .accessibilityLabel(Text("Play"))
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
    case .missing:
      EpisodeListMarkView(.missing).accessibilityLabel(Text("MediaItem_NotOnKinoPub"))
    case .some(let mark):
      Button { actions.mark(item) } label: { EpisodeListMarkView(mark) }
        .buttonStyle(.plain)
        .accessibilityLabel(mark == .findElsewhere ? Text("MediaItem_WhereToWatch")
          : Text(mark == .watched ? "Mark as Unwatched" : "Mark as Watched"))
    }
  }

  // MARK: Seasons

  @ViewBuilder
  private func seasonControl(_ block: EpisodeListBlock<EpisodeListItem>) -> some View {
    if let season = content.seasons[block.id], let mark = season.mark {
      if mark == .upcoming || actions.markSeason == nil {
        EpisodeListMarkView(mark).accessibilityHidden(true)
      } else {
        Button {
          // Nothing watched yet: nothing to lose, and the same press takes it back.
          if mark == .unwatched { actions.markSeason?(season.season) } else { asksAbout = season.season }
        } label: {
          EpisodeListMarkView(mark)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(mark == .watched ? "Mark Season Unwatched" : "Mark Season Watched"))
      }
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

private extension Season {
  var isWatchedThrough: Bool { !episodes.isEmpty && episodes.allSatisfy(\.isWatched) }
}

#endif
