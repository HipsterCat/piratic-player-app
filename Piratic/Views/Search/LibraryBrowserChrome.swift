//
//  LibraryBrowserChrome.swift
//  Piratic
//
//  Catalog / listing chrome: layout Menu (grid/list), Filters button, separate
//  Sort menu (arrows, trailing), and Notes-style count for `.navigationSubtitle`
//  under the title (Catalog and category screens — not the empty Search root).
//  Sort also lives in the Filter & Sort sheet (field + direction).
//

import SwiftUI
import PiraticUI
import KinoPubBackend

#if !os(tvOS)

/// Notes-style count under the page title («Всего 54 593», «Найдено 145 — 2 фильтра»).
enum LibraryBrowserSubtitle {
  static func text(resultCount: Int?,
                   isLoading: Bool,
                   isSearching: Bool,
                   activeFilterCount: Int) -> String {
    if isLoading {
      return String(localized: resultCount == nil ? "Loading" : "Updating")
    }
    guard let resultCount else { return "" }
    let formatted = resultCount.formatted(.number.grouping(.automatic))
    if isSearching {
      if activeFilterCount > 0 {
        return String(format: String(localized: "Catalog_FoundWithFilters"),
                      formatted, activeFilterCount)
      }
      return String(format: String(localized: "Catalog_Found"), formatted)
    }
    return String(format: String(localized: "Catalog_Total"), formatted)
  }

  @MainActor
  static func text(for catalog: LibraryCatalog) -> String {
    let count = text(resultCount: catalog.resultCount,
                     isLoading: catalog.isLoading,
                     isSearching: catalog.isSearching,
                     activeFilterCount: 0)
    // Podcasts: «0 Episodes (Filtered by: Unplayed)» — the filters by name, not a number
    // (Sasha, 2026-12-06: «надписи, пометка что отфильтровано»).
    let names = filterNames(catalog.filter, genres: catalog.genres, countries: catalog.countries)
    guard !names.isEmpty, !count.isEmpty else { return count }
    return count + " · " + String(format: String(localized: "Catalog_FilteredBy"),
                                  names.formatted(.list(type: .and, width: .narrow)))
  }

  /// A search's answer: the total its source gives, else what has come so far, «20+» while
  /// there is more. `shown`: what the page lists when another source's finds are mixed in,
  /// `addsMore`: with more to come. A number without a «+» is the one the end of the list says.
  @MainActor
  static func text(for search: TitleSearch, shown: Int? = nil, addsMore: Bool = false) -> String {
    guard search.answeredQuery == search.query else {
      return search.loadFailed ? "" : String(localized: "Loading")
    }
    return foundText(loaded: search.cards.count, total: search.foundTitles, shown: shown,
                     reachedEnd: search.reachedEnd, isCut: search.isCut, addsMore: addsMore)
  }

  /// A source's total is an estimate: TMDB's counts people on the pages to come. With every
  /// page in, the page itself is the count, the same as the line under its last card
  /// («Найдено 93» over «Загружено всё — 87», Sasha 2026-12-25).
  static func foundText(loaded: Int, total: Int?, shown: Int? = nil, reachedEnd: Bool,
                        isCut: Bool = false, addsMore: Bool = false) -> String {
    let shown = shown ?? loaded
    let count = reachedEnd ? shown : max(shown, total ?? 0)
    let isWhole = !addsMore && (reachedEnd ? !isCut : total != nil)
    guard count > 0 else { return "" }
    let formatted = count.formatted(.number.grouping(.automatic)) + (isWhole ? "" : "+")
    return String(format: String(localized: "Catalog_Found"), formatted)
  }

  /// What narrows the listing, in words, as its chips say it (`ActiveFilterChips`).
  static func filterNames(_ filter: LibraryFilter, genres: [MediaGenre], countries: [Country]) -> [String] {
    let named = filter.activeFilters(genres: genres, countries: countries)
    // A genre or country not in the loaded lists has no name: counted, so nothing narrows unsaid.
    let others = filter.activeFilterCount - Set(named.map(\.group)).count
    return named.map(\.title)
      + (others > 0 ? [String(format: String(localized: "Catalog_MoreFilters"), others)] : [])
  }
}

/// Trailing toolbar Menu: posters / list only. Sort is a separate control.
struct LibraryViewOptionsMenu: View {
  @AppStorage(MediaGridLayout.storageKey) private var layoutRaw = MediaGridLayout.posters.rawValue

  private var currentLayout: MediaGridLayout { MediaGridLayout.resolved(from: layoutRaw) }

  var body: some View {
    Menu {
      Picker(selection: layoutBinding) {
        ForEach(MediaGridLayout.allCases) { layout in
          Label(LocalizedStringKey(layout.titleKey), systemImage: layout.systemImage)
            .tag(layout.rawValue)
        }
      } label: {
        Text("View Options")
      }
      .pickerStyle(.inline)
    } label: {
      Label(LocalizedStringKey(currentLayout.titleKey), systemImage: currentLayout.systemImage)
        .labelStyle(.iconOnly)
    }
    .help(Text(LocalizedStringKey(currentLayout.titleKey)))
    .accessibilityLabel(Text("View Options"))
  }

  private var layoutBinding: Binding<String> {
    Binding(
      get: { MediaGridLayout.resolved(from: layoutRaw).rawValue },
      set: { layoutRaw = $0 }
    )
  }
}

/// The filters over a page's own titles, a person's, a studio's or a tag's, in a row that scrolls
/// (Sasha, 2026-12-26). Posters / list is the second button on a phone, and a switch at the end
/// of the row where there is room; never in the window's bar (Sasha, 2027-01-02).
struct TitlesFilterRow<Filters: View, Chips: View>: View {
  /// The page's.
  let width: CGFloat
  let inset: CGFloat
  let accessibilityID: String
  @ViewBuilder let filters: Filters
  @ViewBuilder let chips: Chips
  @AppStorage(MediaGridLayout.storageKey) private var layoutRaw = MediaGridLayout.posters.rawValue

  /// A phone's width.
  private var isCompact: Bool { width < 520 }

  var body: some View {
    if isCompact {
      ScrollView(.horizontal, showsIndicators: false) {
        row.cardGridMargins(inset)
      }
      .accessibilityIdentifier(accessibilityID)
    } else {
      HStack(spacing: LibraryFilterMetrics.spacing) {
        ScrollView(.horizontal, showsIndicators: false) { row }
          .scrollClipDisabled()
          // Out to the page's leading edge, but gone before the switch in a narrow window.
          .mask {
            HStack(spacing: 0) {
              Rectangle()
              LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: LibraryFilterMetrics.spacing)
            }
            .padding(.leading, -inset)
            // In the gap before the switch, so a chip that fits is whole.
            .padding(.trailing, -LibraryFilterMetrics.spacing)
            .padding(.vertical, -LibraryFilterMetrics.verticalPadding)
          }
          .accessibilityIdentifier(accessibilityID)
        layoutPicker
      }
      .cardGridMargins(inset)
    }
  }

  private var row: some View {
    HStack(spacing: LibraryFilterMetrics.spacing) {
      filters
      if isCompact { layoutButton }
      chips
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.vertical, LibraryFilterMetrics.verticalPadding)
  }

  /// One button to the other layout, by its picture.
  private var layoutButton: some View {
    let other: MediaGridLayout = MediaGridLayout.resolved(from: layoutRaw) == .list ? .posters : .list
    return Button { layoutRaw = other.rawValue } label: {
      Label(LocalizedStringKey(other.titleKey), systemImage: other.systemImage)
        .labelStyle(.iconOnly)
        .modifier(FilterChipHeight())
    }
    .fixedSize()
    .modifier(LibraryFilterGlassStyle(isProminent: false))
  }

  private var layoutPicker: some View {
    Picker("Layout", selection: $layoutRaw) {
      ForEach(MediaGridLayout.allCases) { layout in
        Label(LocalizedStringKey(layout.titleKey), systemImage: layout.systemImage)
          .labelStyle(.iconOnly)
          .tag(layout.rawValue)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
  }
}

/// One height for the chips of `TitlesFilterRow`: a symbol and a word are not equally tall, and
/// each made its own.
struct FilterChipHeight: ViewModifier {
#if os(macOS)
  private let height: CGFloat = 16
#else
  @ScaledMetric(relativeTo: .body) private var height: CGFloat = 22
#endif

  func body(content: Content) -> some View {
    content.frame(height: height)
  }
}

/// The one Sort menu: the catalog's toolbar and a person's filmography draw this same
/// control, with the same items in the same order (Sasha, 2026-12-02).
///
/// The fields as Apple Podcasts lists them (`SortMenuSections`): the checked one says its
/// direction, and picking it again turns it round.
/// In the toolbar the glass is the toolbar's; `inPage` gives it the same glass capsule
/// over a page.
struct LibrarySortMenu<Catalog: FilterBarDriver>: View {
  @ObservedObject var catalog: Catalog
  var showsTitle = true
  /// Over a page rather than in the window toolbar: a glass capsule of its own.
  var inPage = false

  var body: some View {
    if inPage {
      menu
        .fixedSize()
        .modifier(LibraryFilterGlassStyle(isProminent: false))
    } else {
      menu
    }
  }

  private var menu: some View {
    Menu {
      SortMenuSections(fields: catalog.sortOrders,
                       field: sortBinding,
                       descending: descendingBinding,
                       titleKey: { catalog.sortTitleKey($0) },
                       descendingTitleKey: \.descendingTitleKey,
                       ascendingTitleKey: \.ascendingTitleKey,
                       hasDirection: { catalog.sortHasDirection($0) })
    } label: {
      if inPage {
        label.modifier(FilterChipHeight())
      } else {
        label
      }
    }
    .help(Text("Sort_By"))
  }

  @ViewBuilder
  private var label: some View {
    if showsTitle {
      Label(LocalizedStringKey(catalog.sortTitleKey(catalog.filter.sort)),
            systemImage: "arrow.up.arrow.down")
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .modifier(PageMenuChevron(isShown: inPage))
    } else {
      Label("Sort_By", systemImage: "arrow.up.arrow.down")
        .labelStyle(.iconOnly)
    }
  }

  private var descendingBinding: Binding<Bool> {
    Binding(
      get: { catalog.filter.sortDescending },
      set: { descending in catalog.update { $0.sortDescending = descending } }
    )
  }

  private var sortBinding: Binding<MediaSortOrder> {
    Binding(
      get: { catalog.filter.sort },
      set: { order in
        catalog.update {
          $0.sort = order
          $0.sortDescending = order.prefersDescending
        }
      }
    )
  }
}

/// Where the query looks, in the pills under the Search field: Everywhere / Titles / People.
/// Maps onto `LibraryCatalog.searchField` (`nil` / `.title` / `.cast`).
enum LibrarySearchScope: String, CaseIterable, Identifiable, Hashable {
  case everywhere
  case titles
  case people

  var id: String { rawValue }

  /// Short labels (not the long tvOS chip menu copy).
  var titleKey: String {
    switch self {
    case .everywhere: return "Scope_Bar_Everywhere"
    case .titles: return "Scope_Bar_Titles"
    case .people: return "Scope_Bar_People"
    }
  }

  var field: SearchItemsRequest.Field? {
    switch self {
    case .everywhere: return nil
    case .titles: return .title
    case .people: return .cast
    }
  }

  static func from(_ field: SearchItemsRequest.Field?) -> LibrarySearchScope {
    switch field {
    case .title: return .titles
    case .cast, .director: return .people
    case nil: return .everywhere
    }
  }
}

/// Native toolbar Filters control.
/// Idle: plain three-line glyph. Active: filled circle + system badge.
/// No nested capsule, no `.glass` / `.bordered`.
struct LibraryFiltersButton: View {
  let activeCount: Int
  let action: () -> Void
  var showsTitle = true

  private var symbol: String {
    activeCount > 0
      ? "line.3.horizontal.decrease.circle.fill"
      : "line.3.horizontal.decrease"
  }

  var body: some View {
    Button(action: action) {
      if showsTitle {
        Label("Filters", systemImage: symbol)
          .labelStyle(.titleAndIcon)
          .lineLimit(1)
          // A Mac toolbar draws a Button's title semibold but a Menu's regular;
          // keep «Фильтры» the same weight as the Sort menu beside it.
          .fontWeight(.regular)
      } else {
        Label("Filters", systemImage: symbol)
          .labelStyle(.iconOnly)
      }
    }
    .badge(activeCount > 0 ? activeCount : 0)
    .help(Text("Filters"))
    .accessibilityValue(activeCount > 0
                        ? Text("\(activeCount)")
                        : Text("None"))
  }
}

#endif

/// What the viewer's own lists say under the page's title, as «Подписки» says «445 серий»:
/// «12 фильмов и сериалов» (Sasha, 2027-01-01). Only a whole list's number, never that of the
/// pages loaded so far. An empty list says nothing.
enum TitleCountText {
  /// `kind`: the list holds nothing else. `onlyIsSeries`: what a list of one title holds.
  static func titles(_ count: Int, kind: MediaKindFilter = .all, onlyIsSeries: Bool? = nil) -> String {
    guard count > 0 else { return "" }
    var kind = kind
    // Russian's «one» is 21 and 61 too («61 фильм и сериал»), so a lone title is named by what
    // it is, and «Всего 1» until that is known.
    if count == 1, kind == .all {
      guard let onlyIsSeries else { return String(format: "Catalog_Total".localized, "1") }
      kind = onlyIsSeries ? .series : .movies
    }
    let key = switch kind {
    case .all: "Collection.TitleCount %lld"
    case .series: "SeriesCount"
    case .movies: "FilmsCount"
    }
    return String.localizedStringWithFormat(key.localized, count)
  }

  /// «12 серий · 3 фильма»: together the number the menu has beside «Загружено».
  static func downloads(episodes: Int, films: Int) -> String {
    [episodes > 0 ? episodeCount(episodes, .episode) : nil, films > 0 ? titles(films, kind: .movies) : nil]
      .compactMap { $0 }.joined(separator: " · ")
  }
}

extension View {
  /// The count under the page's title, where the system has a line for it. nil while it is not
  /// known: the Mac centres a title that stands alone, so the line is held empty and the title
  /// does not move when the number comes.
  @ViewBuilder
  func titleCount(_ text: String?) -> some View {
#if os(macOS)
    navigationSubtitle(text ?? "\u{00A0}")
#elseif os(iOS)
    navigationSubtitle(text ?? "")
#else
    self
#endif
  }
}

/// The icon left of a sort field, one for every Sort menu off the TV, by the field's title key.
enum SortMenuIcon {
  static func symbol(for titleKey: String) -> String {
    switch titleKey {
    case "Sort_Popularity": "flame"
    case "Sort_RecentlyUpdated": "clock.arrow.circlepath"
    case "Sort_RecentlyAdded": "calendar.badge.plus"
    case "Sort_ItemCount": "number"
    case "Sort_Title": "textformat"
    case "Sort_Year", "Downloads_SortReleaseDate": "calendar"
    case "Sort_Views": "eye"
    case "Sort_Watchers": "person.2"
    case "Sort_Rating", "Sort_KinopoiskRating", "Sort_ImdbRating", "Sort_TMDBRating", "Sort_TmdbRating": "star"
    case "Sort_ListOrder": "list.number"
    case "Downloads_SortDownloadDate": "arrow.down.circle"
    case "Relevance": "sparkle.magnifyingglass"
    default: "arrow.up.arrow.down"
    }
  }
}

/// A Sort menu's items, for any list that sorts — as Apple Podcasts' Library sorts its
/// shows (Sasha, 2026-12-06): one flat list of fields whose names never change; the
/// current one is checked and says its direction underneath («Сначала новые», «А → Я»),
/// and picking it again turns the direction round. Another field starts in its own
/// direction (the caller's `field` binding resets it). A `Toggle` per field, so the
/// system draws the check and reports a press on the checked item too — an inline
/// `Picker` stays silent when its current pick is picked again. The label's second
/// `Text` is the menu item's subtitle (`NSMenuItem.subtitle` on the Mac, `UIMenuElement`
/// subtitle on iOS). The catalog's Sort (`LibrarySortMenu`), Downloads, «Подборки» and
/// the lists put these same items in their menus.
struct SortMenuSections<Field: Hashable>: View {
  let fields: [Field]
  @Binding var field: Field
  @Binding var descending: Bool
  let titleKey: (Field) -> String
  let descendingTitleKey: (Field) -> String
  let ascendingTitleKey: (Field) -> String
  /// Off for an order that has no direction — a list's own order, as Podcasts' «Manual»:
  /// no second line, and picking it again changes nothing.
  var hasDirection: (Field) -> Bool = { _ in true }

  var body: some View {
    ForEach(fields, id: \.self) { option in
      Toggle(isOn: Binding(
        get: { option == field },
        set: { _ in
          if option == field {
            if hasDirection(option) { descending.toggle() }
          } else {
            field = option
          }
        }
      )) {
#if os(tvOS)
        Text(LocalizedStringKey(titleKey(option)))
#else
        Label(LocalizedStringKey(titleKey(option)), systemImage: SortMenuIcon.symbol(for: titleKey(option)))
#endif
        if option == field && hasDirection(option) {
          Text(LocalizedStringKey(descending ? descendingTitleKey(option) : ascendingTitleKey(option)))
        }
      }
    }
  }
}
