//
//  TitleListsView.swift
//  Piratic
//
//  The lists a title is in (Trakt, TMDB, Иви, Кинопаб): the page the title page's counter
//  opens, and what a list says of itself there — who made it, its likes, its last change.
//  docs/product/detail-sections.md «Lists».
//

import SwiftUI
import PiraticUI
import PiraticMetadata
import KinoPubBackend

/// The lists of one title, as its page already loaded them.
struct TitleLists: Hashable {
  let tmdbID: Int
  let isSeries: Bool
  let title: String
  let lists: [CatalogTitlesClient.ListEntry]

  /// One title is one destination, however many lists had come by the push.
  static func == (lhs: TitleLists, rhs: TitleLists) -> Bool {
    lhs.tmdbID == rhs.tmdbID && lhs.isSeries == rhs.isSeries
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(tmdbID)
    hasher.combine(isSeries)
  }
}

extension CatalogTitlesClient.ListEntry {
  /// The service a list comes from, by its name on screen.
  var sourceName: String? {
    switch source {
    case "trakt": return "Trakt"
    case "tmdb": return "TMDB"
    case "ivi": return "Иви"
    case "kinopub": return "Collection_SourceName".localized
    default: return nil
    }
  }

  var byline: CollectionByline? {
    guard subtitle != nil || sourceName != nil else { return nil }
    // A service's own list is by the service: its name once.
    return CollectionByline(name: subtitle, source: sourceName == subtitle ? nil : sourceName)
  }

  /// «3 месяца назад»: when the list last changed.
  var changed: String? {
    updatedAt.map { Self.changed($0) }
  }

  static func changed(_ date: Date, now: Date = Date(), locale: Locale = AppLanguage.lookupLocale) -> String {
    // A clock a little ahead of ours must not say «через 2 минуты».
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = locale
    formatter.dateTimeStyle = .named
    formatter.unitsStyle = .full
    formatter.formattingContext = .standalone
    return formatter.localizedString(for: min(date, now), relativeTo: now)
  }
}

/// How the page orders the lists. Popularity is the worker's own order: ours first, then the
/// official ones, then the most liked.
enum TitleListsSort: String, CaseIterable, Hashable {
  case popularity
  case updated
  case count
  case title

  static let storageKey = "titleLists.sort"
  static let descendingKey = "titleLists.sortDescending"

  var titleKey: String {
    switch self {
    case .popularity: return "Sort_Popularity"
    case .updated: return "Sort_RecentlyUpdated"
    case .count: return "Sort_ItemCount"
    case .title: return "Sort_Title"
    }
  }

  var descendingTitleKey: String {
    switch self {
    case .popularity, .count: return "Sort_HighToLow"
    case .updated: return "Sort_LatestFirst"
    case .title: return "Sort_ZtoA"
    }
  }

  var ascendingTitleKey: String {
    switch self {
    case .popularity, .count: return "Sort_LowToHigh"
    case .updated: return "Sort_EarliestFirst"
    case .title: return "Sort_AtoZ"
    }
  }

  var prefersDescending: Bool { self != .title }

  /// Lists that do not say the value sorted by stay last either way.
  func sorted(_ lists: [CatalogTitlesClient.ListEntry], descending: Bool) -> [CatalogTitlesClient.ListEntry] {
    switch self {
    case .popularity:
      return descending ? lists : lists.reversed()
    case .updated:
      return Self.ordered(lists, by: \.updatedAt, descending: descending)
    case .count:
      return Self.ordered(lists, by: \.count, descending: descending)
    case .title:
      let ordered = lists.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
      return descending ? ordered.reversed() : ordered
    }
  }

  private static func ordered<Value: Comparable>(_ lists: [CatalogTitlesClient.ListEntry],
                                                 by value: (CatalogTitlesClient.ListEntry) -> Value?,
                                                 descending: Bool) -> [CatalogTitlesClient.ListEntry] {
    let known = lists.compactMap { list in value(list).map { (list, $0) } }
      .sorted { descending ? $0.1 > $1.1 : $0.1 < $1.1 }
      .map(\.0)
    return known + lists.filter { value($0) == nil }
  }
}

#if !os(tvOS)
/// «Обложки в списке» in the View menu of «Подборки», under the list look.
struct CollectionsListCoversToggle: View {
  @AppStorage(CollectionsLayout.listCoversKey) private var showsCovers = false

  var body: some View {
    Toggle(isOn: $showsCovers) { Text("Collections_ListCovers") }
  }
}

/// A list as a row with the fan of its first covers, asked for when the row comes into view.
struct GuestListCoverRow: View {
  let list: CatalogTitlesClient.ListEntry
  @State private var posters: [MediaCard] = []
  @State private var loaded: GuestListFirstPage.Loaded?

  var body: some View {
    NavigationLink(value: list.route) {
      CollectionRow(title: list.title,
                    total: (list.count ?? loaded?.total).flatMap { $0 > 0 ? CollectionCounts.titles($0) : nil },
                    stats: CollectionCounts.stats(watchers: loaded?.watchers ?? list.watchers,
                                                  views: loaded?.views ?? list.views, likes: list.likes),
                    posters: posters,
                    byline: list.byline,
                    footnote: list.changed)
    }
    .buttonStyle(CardPressStyle())
    .modifier(GuestListMenu(list: list))
    .task(id: list.id) {
      guard posters.isEmpty, let page = await GuestListFirstPage.load(list) else { return }
      posters = Array(page.cards.prefix(4))
      loaded = page
    }
  }
}

/// Every list a title is in: two pills, the order and the look, over a grid of fanned cards or
/// a list of rows (Sasha, 2026-12-23, another app's page).
struct TitleListsView: View {
  let payload: TitleLists

  @AppStorage("titleLists.layout") private var layout = CollectionsLayout.cards
  @AppStorage(TitleListsSort.storageKey) private var sort = TitleListsSort.popularity
  @AppStorage(TitleListsSort.descendingKey) private var descending = true

  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var width: CGFloat = 0

#if os(macOS)
  private static let minimum: CGFloat = 240
  private static let spacing: CGFloat = 20
  private static let rowSpacing: CGFloat = 28
#else
  private static let minimum: CGFloat = 160
  private static let spacing: CGFloat = 14
  private static let rowSpacing: CGFloat = 24
#endif

  /// The page margin every grid and shelf takes, as in «Подборки».
  private var inset: CGFloat {
    ShelfMetrics.posters(width: max(width, 1), typeSize: typeSize).inset
  }

  var body: some View {
    let lists = sort.sorted(payload.lists, descending: descending)
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        pills
        if layout == .list {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(lists) { list in GuestListCoverRow(list: list) }
          }
        } else {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.minimum), spacing: Self.spacing, alignment: .top)],
                    alignment: .leading, spacing: Self.rowSpacing) {
            ForEach(lists) { list in GuestListCard(list: list, showsAuthor: true) }
          }
        }
      }
      .padding(.horizontal, inset)
      .padding(.vertical, 12)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .navigationTitle(Text("Lists"))
#if os(macOS)
    .macToolbarBacking()
#endif
#if os(iOS) || os(macOS)
    .navigationSubtitle(payload.title)
#endif
#if os(iOS) || os(visionOS)
    .navigationBarTitleDisplayMode(.inline)
#endif
  }

  private var pills: some View {
    HStack(spacing: 10) {
      Menu {
        SortMenuSections(fields: TitleListsSort.allCases,
                         field: Binding(get: { sort }, set: { sort = $0; descending = $0.prefersDescending }),
                         descending: $descending,
                         titleKey: \.titleKey,
                         descendingTitleKey: \.descendingTitleKey,
                         ascendingTitleKey: \.ascendingTitleKey)
      } label: {
        pill(LocalizedStringKey(sort.titleKey), icon: SortMenuIcon.symbol(for: sort.titleKey),
             chevron: "chevron.down")
      }
      .accessibilityLabel(Text("Sort_By"))
      .accessibilityValue(Text(LocalizedStringKey(sort.titleKey)))
      Menu {
        Picker(selection: $layout) {
          ForEach([CollectionsLayout.cards, .list]) { layout in
            Label(layout.titleKey, systemImage: layout.systemImage).tag(layout)
          }
        } label: {
          Text("View Options")
        }
        .pickerStyle(.inline)
      } label: {
        pill(layout.titleKey, icon: layout.systemImage, chevron: "chevron.up.chevron.down")
      }
      .accessibilityLabel(Text("View Options"))
      .accessibilityValue(Text(layout.titleKey))
    }
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
  }

  private func pill(_ title: LocalizedStringKey, icon: String, chevron: String) -> some View {
    HStack(spacing: 6) {
      Image(systemName: icon)
      Text(title)
      Image(systemName: chevron)
        .imageScale(.small)
        .foregroundStyle(.secondary)
    }
    .font(.subheadline.weight(.medium))
    .foregroundStyle(Color.Piratic.text)
    .lineLimit(1)
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .contentShape(Capsule())
    .piraticGlass(in: Capsule(), interactive: true)
  }
}
#else
/// Every list a title is in, on Apple TV: «Списки с этим фильмом» with their number as the
/// heading, the title's name small over it, then the fanned cards of «Подборки» (Sasha, 2026-12-26).
struct TitleListsTVPage: View {
  let payload: TitleLists
  @Environment(\.mediaNavigation) private var mediaNavigation

  var body: some View {
    TVPage(
      sections: [
        .masthead(id: "titleLists.header",
                  TVPageMasthead(style: .collection, eyebrow: payload.title,
                                 title: (payload.isSeries ? "Lists_WithSeries" : "Lists_WithMovie").localized,
                                 count: payload.lists.count.formatted())),
        .tiles(id: "titleLists", title: nil, columns: 4, flow: .grid, tiles: payload.lists.map(Self.tile))
      ],
      accessibilityID: "piratic.page.titleLists",
      onSelect: { _, item in
        guard case .tile(let tile) = item,
              let list = payload.lists.first(where: { $0.id == tile.id }) else { return }
        mediaNavigation?(list.route)
      },
      prefersFirstPosterFocus: true
    )
    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
  }

  static func tile(_ list: CatalogTitlesClient.ListEntry) -> TVPageTile {
    TVPageTile(id: list.id, title: list.title, symbol: "rectangle.stack",
               fanID: GuestCollectionsTVPage.fanID(list), facts: CollectionCounts.facts(list))
  }
}

/// The covers of the title pages' lists, by the fan's id: a title page can lie over
/// «Подборки», whose own provider knows only its lists.
@MainActor
enum TitleListFans {
  private static var known: [Int: CatalogTitlesClient.ListEntry] = [:]

  static func register(_ lists: [CatalogTitlesClient.ListEntry]) {
    for list in lists {
      if let id = GuestCollectionsTVPage.fanID(list) { known[id] = list }
    }
    TVUIKitCollectionFan.fallbackProvider = { id in
      guard let list = known[id], let page = await GuestListFirstPage.load(list), !page.cards.isEmpty else { return nil }
      return .covers(page.cards.prefix(3).map(\.coverLadder))
    }
  }
}
#endif
