//
//  HomeFeed.swift
//  Piratic
//
//  Home after its own rows: every part of the app in turn, then ready collections and ideas
//  for as long as the page is scrolled (Sasha, 2026-12-25: «она должна суммаризировать по всем
//  разделам и быть бесконечной лентой»). The same for a guest and a viewer with Кинопаб.
//  `docs/product/service-pages.md`.
//

import FeatureLiveTVCore
import Foundation
import KinoPubBackend
import Observation
import PiraticMedia
import PiraticMetadata
import PiraticUI
import SwiftUI

@MainActor
@Observable
final class HomeFeed {
  /// A row that is not of titles.
  enum Places {
    case services([Service])
    case streaming([StreamingService])
    case studios([CatalogHub])
    case people([TitleSearch.Person])
    /// All that is known, on air or not: the row picks by the clock as it is drawn.
    case broadcasts(TVBroadcasts.Moment, [TVBroadcast])

    var count: Int {
      switch self {
      case .services(let services): services.count
      case .streaming(let services): services.count
      case .studios(let hubs): hubs.count
      case .people(let people): people.count
      case .broadcasts(let moment, let all): TVBroadcasts.at(moment, of: all, now: Date(), varied: true).count
      }
    }
  }

  /// A service to look into.
  struct Service: Identifiable {
    let page: ServicePage
    /// Кинопаб without an account: its card connects it.
    let needsConnecting: Bool
    var id: String { page.rawValue }
  }

  private(set) var rows: [MediaRow] = []
  private(set) var hasMore = true
  /// The last ask was answered by nobody.
  private(set) var didFail = false
  private var cursors: [String: Cursor] = [:]

  @ObservationIgnored private(set) var places: [String: Places] = [:]
  @ObservationIgnored private(set) var capsules: [String: HomeFeedEntry.Capsule] = [:]
  @ObservationIgnored private var lists: [String: HomeCatalog.GuestList] = [:]
  @ObservationIgnored private var items: [Int: MediaItem] = [:]
  @ObservationIgnored private var calendarIDs: Set<Int> = []
  /// What is still to be shown, in order; nil until the first ask.
  @ObservationIgnored private var entries: [HomeFeedEntry]?
  @ObservationIgnored private var position = 0
  /// Ready collections that came after the feed had begun without them.
  @ObservationIgnored private var lateCollections: [CatalogTitlesClient.ListEntry]?
  /// How many times a late row was moved further down.
  @ObservationIgnored private var putOff: [String: Int] = [:]
  @ObservationIgnored private var isGuest = false
  /// A guest page is also shown to an account whose Кинопаб is silent: nothing to connect then.
  @ObservationIgnored private var isSignedIn = false
  @ObservationIgnored private var digitalOnly = false
  /// Answers asked for before a `reset` belong to a feed that is gone.
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

  @ObservationIgnored private let contentType: MediaType?
  @ObservationIgnored private let metadata: MetadataService
  @ObservationIgnored private let contentService: VideoContentService
  @ObservationIgnored private let store: ContentStore

  private struct Cursor {
    var loaded: Int
    var isWhole: Bool
    var isLoading = false
    var didFail = false
  }

  /// Few at first, to be on screen soon; then more, or a held Down gets to the end (12 rows a second).
  private var batch: Int { rows.count < 24 ? 4 : 8 }
  /// How long the page waits for a row, and how many rows later a late one is asked for again
  /// (its answer is kept by then).
  private static let patience: Swift.Duration = .seconds(8)
  private static let putOffBy = 8
  private static let mostPutOffs = 3
  /// Fewer titles than this is not a shelf.
  private static let fewestCards = 5
  private static let fewestBroadcasts = 3
  /// iOS 26's page keeps every row it has made (`MediaRowsView.stack`), so there the feed
  /// ends; the others drop what is far away.
  private static let mostRows: Int = {
#if os(iOS)
    if #available(iOS 27, *) { return .max }
    return 60
#else
    return .max
#endif
  }()

  /// `contentType`: under Movies or Series, films or series alone; nil on Home.
  init(metadata: MetadataService, contentService: VideoContentService, store: ContentStore, contentType: MediaType? = nil) {
    self.contentType = contentType
    self.metadata = metadata
    self.contentService = contentService
    self.store = store
  }

  isolated deinit {
    for task in tasks.values { task.cancel() }
  }

  func reset() {
    generation += 1
    for task in tasks.values { task.cancel() }
    tasks = [:]
    if !rows.isEmpty { rows = [] }
    hasMore = true
    cursors = [:]
    places = [:]
    Self.sectionSeeds = [:]
    capsules = [:]
    putOff = [:]
    didFail = false
    lists = [:]
    items = [:]
    calendarIDs = []
    entries = nil
    position = 0
    lateCollections = nil
  }

  func owns(_ rowID: String) -> Bool { rowID.hasPrefix(HomeFeedEntry.idPrefix) }

  func item(for cardID: Int) -> MediaItem? { items[cardID] }

  /// A card of the calendar's row: it stands for a day, and its id is of its own.
  func isOnCalendar(_ card: MediaCard) -> Bool { calendarIDs.contains(card.id) }

  // MARK: - Down the page

  /// The next few rows. `head`: the rows above the feed, which the first ones do not repeat;
  /// `taken`: the lists those are made of. False when nothing answered, and the same rows are
  /// asked for next time.
  func loadNext(under head: [MediaRow], besides taken: Set<String>, isGuest: Bool, isSignedIn: Bool,
                digitalOnly: Bool) async -> Bool {
    guard hasMore, let lookup = metadata.catalogTitles else { return false }
    self.isGuest = isGuest
    self.isSignedIn = isSignedIn
    self.digitalOnly = digitalOnly
    let current = generation
    if entries == nil, let contentType {
      entries = HomeFeedEntry.feed(of: contentType, taken: taken, titles: Set(head.map(\.title)))
        .filter { admits($0) }
    } else if entries == nil {
      // The ready collections come last in the feed, so nothing waits long for them: late
      // ones join what is still to be shown.
      let asking = Task {
        (await lookup.listSections()?.flatMap(\.lists) ?? [])
          .filter { !(AnimeVisibility.isHidden && AnimeVisibility.namesAnime($0.title)) }
      }
      let collections = await Self.inTime { await asking.value }
      guard current == generation, !Task.isCancelled else { return false }
      entries = HomeFeedEntry.feed(collections: collections ?? [], taken: taken).filter { admits($0) }
      if collections == nil {
        tasks["collections"] = Task { [weak self] in
          let late = await asking.value
          guard let self, current == self.generation, !Task.isCancelled, !late.isEmpty else { return }
          self.lateCollections = late
        }
      }
    } else if let late = lateCollections, let shown = entries {
      lateCollections = nil
      entries = HomeFeedEntry.rejoined(shown, at: position, with: HomeFeedEntry.feed(collections: late, taken: taken).filter { admits($0) })
    }
    guard let entries else { return false }
    let next = Array(entries.dropFirst(position).prefix(batch))
    guard !next.isEmpty else {
      hasMore = false
      return false
    }

    let asked = next.enumerated().compactMap { index, entry -> (index: Int, list: HomeCatalog.GuestList)? in
      if case .list(let list) = entry.kind { return (index, list) }
      return nil
    }
    // Nothing waits for a service that is slow: its row is left out.
    async let openings = HomeCatalog.openings(of: asked, hasRows: true, digitalOnly: digitalOnly, limitsAll: true, lookup: lookup)
    let drawn = next.enumerated().compactMap { index, entry -> (index: Int, row: Task<PlacesRow?, Never>)? in
      if case .list = entry.kind { return nil }
      return (index, Task { await Self.inTime { await self.placesRow(for: entry, lookup: lookup) } ?? nil })
    }
    let answers = await openings
    var made: [Int: MediaRow] = [:]
    var found: [PlacesRow] = []
    for (index, task) in drawn {
      guard let answer = await task.value else { continue }
      made[index] = answer.row
      found.append(answer)
    }
    guard current == generation, !Task.isCancelled else { return false }
    // The network is gone, not these rows.
    didFail = answers.isEmpty && made.isEmpty
    if didFail { return false }
    for answer in found {
      places[answer.row.id] = answer.places
      for capsule in answer.capsules { capsules[capsule.id] = capsule }
      if case .calendar = answer.kind { calendarIDs = Set(answer.row.cards.map(\.id)) }
    }

    for (index, list) in asked {
      guard let opening = answers[index] else { continue }
      let found = HomeCatalog.listEntries(opening.shown, images: metadata.images, isGuest: isGuest)
      guard found.count >= Self.fewestCards else { continue }
      for entry in found { if let item = entry.item { items[entry.card.id] = item } }
      lists[list.id] = list
      if !list.coming {
        cursors[list.id] = Cursor(loaded: opening.pages, isWhole: opening.isWhole)
      }
      if let service = list.service {
        made[index] = Self.row(of: service, id: list.id, cards: found.map(\.card))
        continue
      }
      let title = list.titleKey.localized
      made[index] = MediaRow(id: list.id, title: title, cards: found.map(\.card),
                             destination: Route.tmdbList(path: list.path, title: title, coming: list.coming, fromRow: true))
      seedPage(of: list, cards: found.map(\.card))
    }
    // Late, not empty: again further down.
    let late = next.enumerated().filter { index, entry in
      made[index] == nil && answers[index] == nil && putOff[entry.id, default: 0] < Self.mostPutOffs
    }.map(\.element)
    for entry in late { putOff[entry.id, default: 0] += 1 }
    position += next.count
    if !late.isEmpty {
      self.entries?.insert(contentsOf: late, at: min(position + Self.putOffBy, entries.count))
    }
    let fresh = made.sorted { $0.key < $1.key }.map(\.value)
    if !fresh.isEmpty {
      let above = (head + rows).suffix(6)
      rows += HomeCatalog.withoutRepeats(above + fresh).suffix(fresh.count)
    }
    if position >= (self.entries?.count ?? 0) || rows.count >= Self.mostRows { hasMore = false }
    return true
  }

  /// «Digital releases only»: nothing that cinemas show now or that is still to come.
  /// «Hide anime»: no row made of it.
  private func admits(_ entry: HomeFeedEntry) -> Bool {
    guard case .list(let list) = entry.kind else { return true }
    if AnimeVisibility.isHidden, AnimeVisibility.isAnimeList(list.path) || AnimeVisibility.namesAnime(list.titleKey) { return false }
    return !digitalOnly || (!list.coming && !list.isInCinemas)
  }

  /// A row that is not a list, with what is kept for it once the page takes it.
  @MainActor
  private struct PlacesRow {
    let kind: HomeFeedEntry.Kind
    let row: MediaRow
    var places: Places?
    var capsules: [HomeFeedEntry.Capsule] = []
  }

  /// The work's answer, or nil once the page has waited enough; the work goes on and its
  /// answers stay in the metadata cache.
  private static func inTime<Value: Sendable>(_ work: @escaping @MainActor () async -> Value) async -> Value? {
    let (answers, answer) = AsyncStream.makeStream(of: Value?.self)
    Task { answer.yield(await work()) }
    let clock = Task {
      try? await Task.sleep(for: patience)
      answer.yield(nil)
    }
    defer { clock.cancel() }
    for await value in answers { return value }
    return nil
  }

  private func placesRow(for entry: HomeFeedEntry, lookup: CatalogTitlesClient) async -> PlacesRow? {
    func row(_ content: Places, title: String, destination: Route) -> PlacesRow {
      PlacesRow(kind: entry.kind,
                row: MediaRow(id: entry.id, title: title.localized, cards: [], destination: destination,
                              places: .drawnByPage),
                places: content)
    }
    let current = generation
    func row(_ content: Places, of section: HomeSection) -> PlacesRow {
      // An answer from before a reset is nobody's any more.
      if current == generation, contentType == nil { Self.sectionSeeds[section] = content }
      return row(content, title: section.titleKey, destination: .homePlace(.section(section)))
    }
    switch entry.kind {
    case .list:
      return nil
    case .capsules(let section, let capsules):
      // The lines of tags further down are other ones than the first.
      let title = section == .themes && !entry.isFirstThemes ? "HomeFeed_OtherThemes" : section.titleKey
      let row = MediaRow(id: entry.id, title: title.localized, cards: [],
                         destination: Route.homePlace(.section(section)), places: .capsules(capsules.map(\.link)))
      return PlacesRow(kind: entry.kind, row: row, capsules: capsules)
    case .kinopub:
      let cards = isGuest ? [] : store.cards(.homeSection(HomeMix.novelties.kinopubSection))
        .filter { !(AnimeVisibility.isHidden && AnimeVisibility.isAnime($0)) }
      guard cards.count >= Self.fewestCards else { return nil }
      return PlacesRow(kind: entry.kind, row: Self.row(of: .kinopub, id: entry.id, cards: cards))
    case .calendar:
      return await calendarRow(id: entry.id, lookup: lookup).map { PlacesRow(kind: entry.kind, row: $0) }
    case .services:
      return row(.services(services), of: .services)
    case .streaming:
      // On Movies the services with films, on Series those with series, as the viewer ticked them.
      let services = contentType == nil ? StreamingService.all
        : ServiceListStore.shared.visible(StreamingService.all, on: .streaming, id: \.id)
          .filter { $0.path(for: contentType) != nil }
      return services.isEmpty ? nil : row(.streaming(services), of: .streaming)
    case .studios(let ids):
      let hubs = await studios(ids, lookup: lookup)
      return hubs.isEmpty ? nil : row(.studios(hubs), of: .studios)
    case .people:
      let people = await people(lookup: lookup)
      return people.isEmpty ? nil : row(.people(people), of: .people)
    case .broadcasts(let moment):
      let content = Places.broadcasts(moment, await broadcasts())
      guard content.count >= Self.fewestBroadcasts else { return nil }
      return row(content, of: moment == .onAir ? .onAir : .comingUp)
    }
  }

  /// A service's row: its mark and name, and its page behind them (Sasha, 2026-12-26).
  private static func row(of service: ServicePage, id: String, cards: [MediaCard]) -> MediaRow {
    MediaRow(id: id, title: service.title, mark: service.rowMark, cards: cards,
             destination: Route.homePlace(.service(service)))
  }

  /// What the rows on Home hold: a section's page opens on it.
  private static var sectionSeeds: [HomeSection: Places] = [:]

  /// What a section's page opens on, and whether that is all of it.
  static func seed(of section: HomeSection, isGuest: Bool) -> (places: Places, isWhole: Bool)? {
    guard let places = sectionSeeds[section] else { return nil }
    // Кинопаб's card is another one with an account: the row may still be from before.
    if case .services(let services) = places,
       services.contains(where: { $0.page == .kinopub && $0.needsConnecting != isGuest }) { return nil }
    // Broadcasts end: their page asks again behind the row's.
    return (places, ![.studios, .onAir, .comingUp].contains(section))
  }

  /// A section of cards for its own page, and whether all of it came; nil when nothing answered.
  func whole(_ section: HomeSection, isGuest: Bool) async -> (places: Places, isWhole: Bool)? {
    guard let lookup = metadata.catalogTitles else { return nil }
    self.isGuest = isGuest
    isSignedIn = !isGuest // Here a guest is who has no account, whether Кинопаб answers or not.
    switch section {
    case .onAir, .comingUp:
      return (.broadcasts(section == .onAir ? .onAir : .comingUp, await broadcasts()), true)
    case .services:
      return (.services(services), true)
    case .streaming:
      return (.streaming(StreamingService.all), true)
    case .studios:
      let wanted = HomeFeedEntry.studios + HomeFeedEntry.moreStudios
      let hubs = await studios(wanted, lookup: lookup)
      return hubs.isEmpty ? nil : (.studios(hubs), hubs.count == wanted.count)
    case .people:
      let people = await people(lookup: lookup)
      return people.isEmpty ? nil : (.people(people), true)
    case .themes, .genres, .countries, .decades:
      return nil // `HomeFeedEntry.whole`: nothing to ask for.
    }
  }

  private func people(lookup: CatalogTitlesClient) async -> [TitleSearch.Person] {
    (await lookup.searchTrending()?.people ?? []).map { TitleSearch.person($0, images: metadata.images) }
  }

  /// The coming episodes of what is followed; no row for a viewer who follows nothing.
  private func calendarRow(id: String, lookup: CatalogTitlesClient) async -> MediaRow? {
    let calendar = SubscriptionCalendar.shared
    let followed = calendar.following.isEmpty && !isGuest ? store.cards(.watchlist) : calendar.following
    await calendar.refresh(cards: isGuest ? [] : followed, client: lookup)
    let cards = calendar.cards(following: isGuest ? [] : followed, images: metadata.images)
    guard !cards.isEmpty else { return nil }
    return MediaRow(id: id, title: "Library_Calendar".localized, cards: cards, destination: Route.calendar)
  }

  /// Every service there is, ticked in the menu or not: the row is for looking into them.
  private var services: [Service] {
    ServicePage.allCases.filter { !(AnimeVisibility.isHidden && $0.isOfAnime) }.map { Service(page: $0, needsConnecting: $0 == .kinopub && !isSignedIn) }
  }

  private func studios(_ ids: [Int], lookup: CatalogTitlesClient) async -> [CatalogHub] {
    await withTaskGroup(of: (Int, CatalogTitlesClient.Company?).self) { group in
      for id in ids { group.addTask { (id, await lookup.company(id: id, isNetwork: false)) } }
      var found: [Int: CatalogTitlesClient.Company] = [:]
      for await (id, company) in group { found[id] = company }
      return ids.compactMap { id in
        found[id].map { CatalogHub(kind: .company, key: String(id), name: $0.name, logoURL: $0.logoURL) }
      }
    }
  }

  /// What Кинопаб's channels show, then those of the viewer's own sources that play at once.
  private func broadcasts() async -> [TVBroadcast] {
    let sources = TVSourceStore.shared
    let own = TVBroadcasts.own(sources.channelSources.flatMap { sources.channels[$0.id] ?? [] },
                               schedules: sources.schedules)
    let isRussian = AppLanguage.lookupLocale.language.languageCode?.identifier == "ru"
#if DEBUG
    // `-PIRATICHomeBroadcasts YES`: the real guide without an account; every channel plays a sample.
    if UserDefaults.standard.bool(forKey: "PIRATICHomeBroadcasts") {
      let channels = TVChannelCatalog.channels.map {
        TVChannel(id: $0.id, title: $0.title, name: $0.name, logo: $0.logo,
                  stream: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8")
      }
      return TVBroadcasts.resolve(await EPGServiceImpl.shared.events(), channels: channels, isRussian: isRussian)
    }
#endif
    guard !isGuest else { return own }
    async let events = EPGServiceImpl.shared.events()
    let channels = (try? await contentService.fetchTVChannels()) ?? []
    return TVBroadcasts.resolve(await events, channels: channels, isRussian: isRussian) + own
  }

  // MARK: - Along a row

  func paginationState(rowID: String, loadedCount: Int) -> PaginationState {
    guard let cursor = cursors[rowID] else { return .idle }
    if cursor.isLoading { return PaginationState(phase: .loading, loadedCount: loadedCount) }
    if cursor.didFail { return PaginationState(phase: .failed, loadedCount: loadedCount) }
    if cursor.isWhole || cursor.loaded >= HomeCatalog.guestLastPage {
      return PaginationState(phase: .complete, loadedCount: loadedCount)
    }
    return .idle
  }

  func retry(rowID: String) {
    cursors[rowID]?.didFail = false
    loadMore(rowID: rowID)
  }

  func loadMore(rowID: String) {
    guard let cursor = cursors[rowID], let list = lists[rowID], !cursor.isLoading, !cursor.didFail,
          !cursor.isWhole, cursor.loaded < HomeCatalog.guestLastPage else { return }
    cursors[rowID]?.isLoading = true
    tasks[rowID] = Task { [weak self] in await self?.fetchMore(of: list) }
  }

  /// The next page after what the row shows; one that adds nothing asks for the one after it.
  private func fetchMore(of list: HomeCatalog.GuestList) async {
    let current = generation
    defer { if current == generation { cursors[list.id]?.isLoading = false } }
    while let cursor = cursors[list.id], !cursor.isWhole, cursor.loaded < HomeCatalog.guestLastPage {
      let page = await metadata.catalogTitles?.tmdbListPage(list.path, page: cursor.loaded + 1)
      guard current == generation, !Task.isCancelled else { return }
      guard let page else {
        cursors[list.id]?.didFail = true
        return
      }
      cursors[list.id]?.loaded += 1
      cursors[list.id]?.isWhole = page.isLast
      guard let index = rows.firstIndex(where: { $0.id == list.id }) else { return }
      let row = rows[index]
      let seen = Set(row.cards.map(\.id))
      let shown = HomeCatalog.guestShown(page.titles, coming: false, digitalOnly: digitalOnly,
                                         hidesAnime: AnimeVisibility.hides(inList: list.path))
      let fresh = HomeCatalog.listEntries(shown, images: metadata.images, isGuest: isGuest)
        .filter { !seen.contains($0.card.id) }
      guard !fresh.isEmpty else { continue }
      for entry in fresh { if let item = entry.item { items[entry.card.id] = item } }
      rows[index] = row.holding(row.cards + fresh.map(\.card))
      if list.service == nil { seedPage(of: list, cards: rows[index].cards) }
      return
    }
  }

  /// The row's «›» page opens on what the row holds and goes on from there.
  private func seedPage(of list: HomeCatalog.GuestList, cards: [MediaCard]) {
    // With kino.pub the cards have no item for the page to list: it asks for the list itself.
    HomeCatalog.seedListPage(list.path, isGuest ? .init(
      cards: cards,
      items: cards.reduce(into: [:]) { $0[$1.id] = items[$1.id] },
      nextPage: (cursors[list.id]?.loaded ?? 1) + 1,
      reachedEnd: list.coming || cursors[list.id]?.isWhole == true) : nil)
  }
}
