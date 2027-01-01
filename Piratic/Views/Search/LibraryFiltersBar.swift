//
//  LibraryFiltersBar.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend

/// What `LibraryFiltersBar` drives: a filter, the picker contents, and the apply/clear
/// verbs. `LibraryCatalog` applies picks server-side (`/v1/items`). A collection does
/// not: `/v1/collections/view` takes no parameters, so that page only offers sort.
@MainActor
protocol FilterBarDriver: ObservableObject {
  var filter: LibraryFilter { get }
  var genres: [MediaGenre] { get }
  var countries: [Country] { get }
  /// Where a typed query looks. `nil` on a page that is not a text search.
  var searchField: SearchItemsRequest.Field? { get }
  func update(_ transform: (inout LibraryFilter) -> Void)
  func updateSearchField(_ field: SearchItemsRequest.Field?)
  func clearFilters()
  /// The orders the Sort menu offers. A listing filtered on the device offers only
  /// the ones it can sort by.
  var sortOrders: [MediaSortOrder] { get }
  /// An order's name in the Sort menu, and whether it can be turned round: a search's first
  /// order is its source's own relevance (`SearchResultsFilter`).
  func sortTitleKey(_ order: MediaSortOrder) -> String
  func sortHasDirection(_ order: MediaSortOrder) -> Bool
  /// The types the Type menu offers.
  var filterTypes: [MediaType] { get }
  /// The kinds the TV's Type menu offers.
  var filterKinds: [CatalogKind] { get }
  /// Whether the Country menu shows: a listing filtered on the device may not know them.
  var offersCountryFilter: Bool { get }
  /// Whether the listing can be narrowed by picture quality: only what kino.pub plays has one.
  var offersQualityFilter: Bool { get }
  /// Whether the listing can be narrowed by when a title was added: kino.pub's own alone.
  var offersAddedFilter: Bool { get }
  /// Whose scores the listing is narrowed by.
  var ratingFilter: LibraryRatingFilter { get }
}

enum LibraryRatingFilter {
  /// Kinopoisk and IMDb, kino.pub's own fields.
  case kinopub
  case tmdb
}

extension FilterBarDriver {
  var searchField: SearchItemsRequest.Field? { nil }
  func updateSearchField(_ field: SearchItemsRequest.Field?) {}
  var sortOrders: [MediaSortOrder] { MediaSortOrder.allCases }
  func sortTitleKey(_ order: MediaSortOrder) -> String { order.titleKey }
  func sortHasDirection(_ order: MediaSortOrder) -> Bool { true }
  var filterTypes: [MediaType] { MediaType.allCases }
  var filterKinds: [CatalogKind] { CatalogKind.allCases }
  var offersCountryFilter: Bool { true }
  var offersQualityFilter: Bool { true }
  var offersAddedFilter: Bool { false }
  var ratingFilter: LibraryRatingFilter { .kinopub }

  /// The order with its direction: «Дата добавления, сначала новые», not «убыв.» (Sasha,
  /// 2026-12-17).
  func sortLine(_ filter: LibraryFilter, separator: String) -> String {
    let field = sortTitleKey(filter.sort).localized
    guard sortHasDirection(filter.sort) else { return field }
    let direction = (filter.sortDescending ? filter.sort.descendingTitleKey : filter.sort.ascendingTitleKey).localized
    // Lower-case a word («сначала новые»), keep a letter pair as is («А → Я»).
    let isWord = direction.dropFirst().first?.isLowercase == true
    return field + separator + (isWord ? direction.prefix(1).lowercased() + direction.dropFirst() : direction)
  }
}

extension LibraryCatalog: FilterBarDriver {
  var offersAddedFilter: Bool { true }
}

/// How much of the filter bar a page shows. `.full` is search and the library —
/// those listings accept Type / Genre / Country / Years. `.sort` is a collection
/// or a person's credits: the person endpoint does not implement those chips
/// (Sasha, 2026-11-26), and a collection cannot filter either.
enum LibraryFiltersBarChrome {
  case full
  case sort
  /// The toolbar's grid / list switch alone — no Filters / Sort.
  case layoutOnly
}

/// Sort and filter dropdowns — system `.glass` / `.glassProminent` capsules.
/// On macOS Search they sit centered in the toolbar accessory bar under the
/// trailing search field; on iOS/tvOS they scroll with the grid.
///
/// DESIGN: `CatalogPeriod` (`LibraryFilter.period`) is wired into `/v1/items` — add a
/// Period menu here when the filter chrome is designed (day/week/month/year).
struct LibraryFiltersBar<Catalog: FilterBarDriver>: View {

  @ObservedObject var catalog: Catalog
  var chrome: LibraryFiltersBarChrome = .full
  /// Mac: the menus as icons in the window toolbar (`LibraryFiltersToolbar`), where the
  /// toolbar draws their glass; the chips' own glass and titles are off.
  var iconOnly = false
  /// With `iconOnly`: the menu's name beside its glyph — the current sort, «Фильтры» —
  /// while the window has room for it (`toolbarShowsLabels`).
  var showsToolbarTitle = false
  /// Mac: the menus as submenus of one Filters menu, the system's look inside a menu.
  var asSubmenu = false
  /// Search on iPhone and iPad: a menu for where the query looks, before Sort.
  var showsSearchField = false
  /// The Sort menu's own driver where the listing is not in `catalog`'s order (Search across
  /// sources).
  var sourceSort: SearchResultsFilter?

  private var years: [YearRange] {
    YearRange.decades(upTo: Calendar.current.component(.year, from: Date()))
  }

  var body: some View {
#if os(macOS)
    // Centered glass chips under the trailing toolbar search (accessory bar).
    HStack(spacing: 0) {
      Spacer(minLength: 0)
      filterChips
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity)
    .accessibilityIdentifier("piratic.filter-bar")
#else
    ScrollView(.horizontal, showsIndicators: false) {
      filterChips
        .padding(.horizontal, LibraryFilterMetrics.horizontalInset)
        .padding(.vertical, LibraryFilterMetrics.verticalPadding)
    }
    .accessibilityIdentifier("piratic.filter-bar")
#endif
  }

  private var filterChips: some View {
    HStack(spacing: LibraryFilterMetrics.spacing) {
      menus
    }
    // Every chip as tall as the tallest (`filterMenu`'s label fills the row).
    .fixedSize(horizontal: false, vertical: true)
#if os(macOS)
    .padding(.horizontal, LibraryFilterMetrics.horizontalInset)
    .padding(.vertical, LibraryFilterMetrics.verticalPadding)
#endif
  }

  // MARK: - Menus

  /// The menus side by side, unwrapped: a toolbar group takes each as an item of its own.
  @ViewBuilder
  var menus: some View {
#if !os(tvOS)
    if showsSearchField { searchFieldMenu }
#endif
    if let sourceSort {
      FilterBarSortMenu(catalog: sourceSort)
    } else {
      sortMenu
    }
    filterMenus
  }

  /// Sort alone: the toolbar keeps it in one place, trailing, apart from the filters.
  /// Named in the Mac toolbar it is a pop-up button — the current order and the system's
  /// up/down chevrons, as the SF Symbols app's font and weight selects (Sasha,
  /// 2026-11-05); without room, the glyph menu.
  @ViewBuilder
  var sort: some View {
    if iconOnly && showsToolbarTitle {
      sortPicker
        .pickerStyle(.menu)
        .fixedSize()
        .help(Text("Sort"))
    } else {
      sortMenu
    }
  }

  private var sortPicker: some View {
    Picker("Sort", selection: Binding(
      get: { catalog.filter.sort },
      set: { order in catalog.update { $0.sort = order } }
    )) {
      ForEach(catalog.sortOrders) { order in
        Text(LocalizedStringKey(order.titleKey)).tag(order)
      }
    }
  }

  /// Whether a filter narrows the list now.
  var hasActiveFilters: Bool { catalog.filter.hasActiveFilters }

  @ViewBuilder
  var filterMenus: some View {
    if chrome == .full {
      typeMenu
      genreMenu
      if catalog.offersCountryFilter {
        countryMenu
      }
      yearMenu
      if catalog.offersAddedFilter {
        addedMenu
      }

      if catalog.filter.hasActiveFilters {
        if iconOnly {
          Button {
            catalog.clearFilters()
          } label: {
            Label("Clear", systemImage: "xmark")
              .labelStyle(.iconOnly)
          }
          .help(Text("Clear"))
        } else {
          Button {
            catalog.clearFilters()
          } label: {
            Label("Clear", systemImage: "xmark")
#if os(iOS) || os(visionOS)
              .lineLimit(1)
              .frame(maxHeight: .infinity)
#endif
          }
#if os(iOS) || os(visionOS)
          // A capsule as its neighbours': bare text is lost on the posters that scroll under it.
          .modifier(LibraryFilterGlassStyle(isProminent: false))
#endif
        }
      }
    }
  }

#if !os(tvOS)
  /// Everywhere / Titles / People.
  private var searchFieldMenu: some View {
    let scope = LibrarySearchScope.from(catalog.searchField)
    return glassMenu(label: LocalizedStringKey(scope.titleKey), icon: "text.magnifyingglass",
                     isActive: scope != .everywhere) {
      Picker("Search", selection: Binding(get: { scope },
                                          set: { catalog.updateSearchField($0.field) })) {
        ForEach(LibrarySearchScope.allCases) { item in
          Text(LocalizedStringKey(item.titleKey)).tag(item)
        }
      }
      .pickerStyle(.inline)
      .labelsHidden()
    }
  }
#endif

  fileprivate var sortMenu: some View {
    glassMenu(
      label: LocalizedStringKey(catalog.sortTitleKey(catalog.filter.sort)),
      icon: "arrow.up.arrow.down",
      isActive: false
    ) {
      // The system draws the check (Sasha, 2026-10-30), not a glyph pasted into one
      // button's label; the checked field says its direction (Podcasts, 2026-12-06).
      SortMenuSections(fields: catalog.sortOrders,
                       field: Binding(
                         get: { catalog.filter.sort },
                         set: { order in
                           catalog.update {
                             $0.sort = order
                             $0.sortDescending = order.prefersDescending
                           }
                         }),
                       descending: Binding(
                         get: { catalog.filter.sortDescending },
                         set: { descending in catalog.update { $0.sortDescending = descending } }),
                       titleKey: { catalog.sortTitleKey($0) },
                       descendingTitleKey: \.descendingTitleKey,
                       ascendingTitleKey: \.ascendingTitleKey,
                       hasDirection: { catalog.sortHasDirection($0) })
    }
  }

  private var typeMenu: some View {
    let selected = catalog.filter.contentTypes.union(catalog.filter.contentType.map { [$0] } ?? [])
    return glassMenu(
      label: typeLabel(selected),
      icon: "square.grid.2x2",
      isActive: !selected.isEmpty
    ) {
      Toggle("Any", isOn: Binding(
        get: { selected.isEmpty },
        set: { isOn in
          guard isOn else { return }
          catalog.update {
            $0.contentType = nil
            $0.contentTypes = []
          }
        }
      ))
      ForEach(catalog.filterTypes) { type in
        Toggle(isOn: Binding(
          get: { selected.contains(type) },
          set: { isOn in
            catalog.update { filter in
              var types = filter.contentTypes
              if let one = filter.contentType { types.insert(one) }
              filter.contentType = nil
              if isOn { types.insert(type) } else { types.remove(type) }
              filter.contentTypes = types
            }
          }
        )) {
          Text(LocalizedStringKey(type.title))
        }
      }
    }
  }

  private func typeLabel(_ selected: Set<MediaType>) -> LocalizedStringKey {
    if selected.count == 1, let only = selected.first {
      return LocalizedStringKey(only.title)
    }
    return "Type"
  }

  private var genreMenu: some View {
    let selected = Set(catalog.filter.genreIDs).union(catalog.filter.genreID.map { [$0] } ?? [])
    let single = selected.count == 1
      ? catalog.genres.first { $0.id == selected.first }
      : nil
    return glassMenu(
      label: single.map { LocalizedStringKey($0.title) } ?? "Genre",
      // The filter sheet's genre glyph. The stacked squares stood taller than the other
      // chips' glyphs and made this one capsule bigger (Sasha, 2026-12-01).
      icon: "theatermasks",
      isActive: !selected.isEmpty
    ) {
      Toggle("Any", isOn: Binding(
        get: { selected.isEmpty },
        set: { isOn in
          guard isOn else { return }
          catalog.update {
            $0.genreID = nil
            $0.genreIDs = []
          }
        }
      ))
      ForEach(catalog.genres) { genre in
        Toggle(isOn: Binding(
          get: { selected.contains(genre.id) },
          set: { isOn in
            catalog.update { filter in
              var ids = Set(filter.genreIDs)
              if let one = filter.genreID { ids.insert(one) }
              filter.genreID = nil
              if isOn { ids.insert(genre.id) } else { ids.remove(genre.id) }
              filter.genreIDs = ids.sorted()
            }
          }
        )) {
          Text(LocalizedStringKey(genre.title))
        }
      }
    }
  }

  private var countryMenu: some View {
    let selected = catalog.filter.countryIDs.union(catalog.filter.countryID.map { [$0] } ?? [])
    let single = selected.count == 1
      ? catalog.countries.first { $0.id == selected.first }
      : nil
    return glassMenu(
      label: single.map { LocalizedStringKey($0.title) } ?? "Country",
      icon: "globe",
      isActive: !selected.isEmpty
    ) {
      Toggle("Any", isOn: Binding(
        get: { selected.isEmpty },
        set: { isOn in
          guard isOn else { return }
          catalog.update {
            $0.countryID = nil
            $0.countryIDs = []
          }
        }
      ))
      ForEach(catalog.countries, id: \.id) { country in
        Toggle(isOn: Binding(
          get: { selected.contains(country.id) },
          set: { isOn in
            catalog.update { filter in
              var ids = filter.countryIDs
              if let one = filter.countryID { ids.insert(one) }
              filter.countryID = nil
              if isOn { ids.insert(country.id) } else { ids.remove(country.id) }
              filter.countryIDs = ids
            }
          }
        )) {
          Text(LocalizedStringKey(country.title))
        }
      }
    }
  }

  private var yearMenu: some View {
    glassMenu(
      label: catalog.filter.years.map { LocalizedStringKey($0.title) } ?? "Years",
      icon: "calendar",
      isActive: catalog.filter.years != nil
    ) {
      Picker("Years", selection: Binding(
        get: { catalog.filter.years },
        set: { range in catalog.update { $0.years = range } }
      )) {
        Text("Any").tag(YearRange?.none)
        ForEach(years) { range in
          Text(LocalizedStringKey(range.title)).tag(Optional(range))
        }
      }
      .pickerStyle(.inline)
    }
  }

  private var addedMenu: some View {
    let picked = catalog.filter.createdWithinDays
    return glassMenu(
      label: picked.map { LocalizedStringKey(LibraryFilter.addedTitle(days: $0)) } ?? "Filter_Added",
      icon: "calendar.badge.plus",
      isActive: picked != nil
    ) {
      Picker("Filter_Added", selection: Binding(
        get: { picked },
        set: { days in catalog.update { $0.createdWithinDays = days } }
      )) {
        AddedPeriodOptions(picked: picked)
      }
      .pickerStyle(.inline)
    }
  }

  // MARK: - Building blocks

  /// Same path as UI Lab `UILabGlassChipStyle` — glass on the Menu itself, not bordered.
  @ViewBuilder
  private func glassMenu<Content: View>(
    label: LocalizedStringKey,
    icon: String,
    isActive: Bool,
    @ViewBuilder content: () -> Content
  ) -> some View {
    if asSubmenu {
      // Inside the toolbar's Filters menu: a submenu named for what it narrows, the pick
      // checked inside (`LibraryFiltersToolbar`).
      Menu {
        content()
      } label: {
        Label(label, systemImage: icon)
      }
    } else if iconOnly {
      // The Mac toolbar's: an icon, the pick named in the tooltip; a filled glyph
      // while it narrows the list.
      Menu {
        content()
      } label: {
        Label(label, systemImage: icon)
#if os(tvOS)
          // `toolbarLabelStyle` is iOS / macOS only (below); tvOS has no listing toolbar.
          .labelStyle(.iconOnly)
#else
          .toolbarLabelStyle(showsTitle: showsToolbarTitle)
#endif
          .symbolVariant(isActive ? .fill : .none)
      }
      .menuIndicator(.hidden)
      .help(Text(label))
    } else {
      Menu {
        content()
      } label: {
        Label(label, systemImage: icon)
          .labelStyle(.titleAndIcon)
          .lineLimit(1)
          // Fills the row's height, as `filterMenu`'s label: one height for every chip.
          .frame(maxHeight: .infinity)
      }
      .modifier(LibraryFilterGlassStyle(isProminent: isActive, useSolid: false))
    }
  }

  /// Shared Menu chrome for person credits / call sites that still use the static API.
  @ViewBuilder
  static func filterMenu<Content: View>(
    label: LocalizedStringKey,
    icon: String,
    isActive: Bool,
    reduceTransparency: Bool = false,
    highContrast: Bool = false,
    @ViewBuilder content: () -> Content
  ) -> some View {
    Menu {
      content()
    } label: {
      Label(label, systemImage: icon)
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        // Fills the height a row of chips settles on (`fixedSize` vertically there), so a
        // taller glyph does not leave one capsule bigger than the rest. Every row of chips
        // must be fixed vertically, or the label takes all the height it is offered.
        .frame(maxHeight: .infinity)
    }
    .modifier(LibraryFilterGlassStyle(
      isProminent: isActive,
      useSolid: false
    ))
  }

  @ViewBuilder
  static func menu<Content: View>(label: LocalizedStringKey,
                                  icon: String,
                                  isActive: Bool,
                                  @ViewBuilder content: () -> Content) -> some View {
    filterMenu(label: label, icon: icon, isActive: isActive, content: content)
  }


}

#if os(iOS) || os(visionOS)
/// The bar's menus alone, for a row that has more in it (`SearchPillsBar`).
struct FilterBarMenus<Catalog: FilterBarDriver>: View {
  @ObservedObject var catalog: Catalog
  var showsSearchField = false
  var sourceSort: SearchResultsFilter?

  var body: some View {
    LibraryFiltersBar(catalog: catalog, showsSearchField: showsSearchField, sourceSort: sourceSort).menus
  }
}
#endif

/// The bar's Sort alone, following a driver of its own.
private struct FilterBarSortMenu<Catalog: FilterBarDriver>: View {
  @ObservedObject var catalog: Catalog

  var body: some View { LibraryFiltersBar(catalog: catalog).sortMenu }
}

/// The filter capsules' metrics — a generic `LibraryFiltersBar` cannot hold static
/// stored properties, so they live here.
enum LibraryFilterMetrics {
#if os(tvOS)
  static let spacing: CGFloat = 16
  static let horizontalInset: CGFloat = 80
  static let verticalPadding: CGFloat = 16
  static let controlSize: ControlSize = .large
  static let font: Font = TypeScale.filterControl
#elseif os(macOS)
  static let spacing: CGFloat = 8
  static let horizontalInset: CGFloat = 12
  static let verticalPadding: CGFloat = 4
  static let controlSize: ControlSize = .regular
  static let font: Font = TypeScale.filterControl
  /// Around a chip's label inside its glass capsule — the toolbar items' proportions.
  static let chipHorizontalPadding: CGFloat = 12
  static let chipVerticalPadding: CGFloat = 10
#else
  static let spacing: CGFloat = 10
  static let horizontalInset: CGFloat = 16
  static let verticalPadding: CGFloat = 8
  static let controlSize: ControlSize = .regular
  static let font: Font = TypeScale.filterControl
#endif
}

/// The ⌄ after a chip's words that says it opens a menu (Sasha, 2026-12-26). The Mac's chip
/// style draws its own.
struct PageMenuChevron: ViewModifier {
  var isShown = true

  func body(content: Content) -> some View {
#if os(macOS)
    content
#else
    if isShown {
      HStack(spacing: 5) {
        content
        Image(systemName: "chevron.down")
          .font(.caption.bold())
          .imageScale(.small)
          .accessibilityHidden(true)
      }
    } else {
      content
    }
#endif
  }
}

/// Glass chip styling — mirrors UI Lab. Solid bordered fallback only for Reduce
/// Transparency / increased contrast.
struct LibraryFilterGlassStyle: ViewModifier {
  var isProminent: Bool
  var useSolid: Bool = false
  var controlSize: ControlSize = LibraryFilterMetrics.controlSize

  func body(content: Content) -> some View {
    Group {
      if useSolid {
        if isProminent {
          content.piraticSelectedGlassButton()
        } else {
          content
//              /* */ .buttonStyle(.glass)
            .buttonStyle(.bordered)
        }
      } else {
#if os(macOS)
        // On the Mac `.buttonStyle(.glass)` over a page draws a solid light-grey slab, not
        // the dark rimmed glass the toolbar gives its Sort beside it (Sasha, 2026-12-02):
        // the glass surface itself. One style picked or not: the system's prominent button
        // was a third lower, so a chip shrank when picked (Sasha, 2026-12-25).
        content
          .buttonStyle(MacFilterChipStyle(isProminent: isProminent))
#else
        if isProminent {
          content.piraticSelectedGlassButton()
        } else {
          content
            // System glass — required for accessory-bar filter chips (UI Lab path).
            .buttonStyle(.glass)
        }
#endif
      }
    }
    .buttonBorderShape(.capsule)
    .controlSize(controlSize)
#if os(macOS)
    .menuStyle(MacFilterChipMenuStyle(isProminent: isProminent, isSolid: useSolid))
#endif
  }
}

#if os(macOS)
/// A chip's glass capsule on the Mac, the same size picked and not. The padding is inside
/// the button, so the whole capsule takes the click.
private struct MacFilterChipStyle: ButtonStyle {
  let isProminent: Bool
  /// A `Menu` drops its own ⌄ under a custom button style, so the chip draws it.
  var showsMenuIndicator = false

  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    Chip(configuration: configuration, isProminent: isProminent,
         showsMenuIndicator: showsMenuIndicator)
  }

  private struct Chip: View {
    let configuration: ButtonStyleConfiguration
    let isProminent: Bool
    let showsMenuIndicator: Bool
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
      let solid = reduceTransparency || contrast == .increased
      // Glass drops its tint in an inactive window: the label goes back to the page's ink.
      let onTint = isProminent && (appearsActive || solid)
      let ink: Color = onTint ? (colorScheme == .dark ? .black : .white) : .primary
      HStack(spacing: 4) {
        configuration.label
        if showsMenuIndicator {
          Image(systemName: "chevron.down")
            .font(.caption.bold())
            .imageScale(.small)
            .accessibilityHidden(true)
        }
      }
      .foregroundStyle(ink)
      .padding(.horizontal, LibraryFilterMetrics.chipHorizontalPadding)
      .padding(.vertical, LibraryFilterMetrics.chipVerticalPadding)
      .contentShape(.capsule)
      .piraticGlass(in: .capsule,
                    tint: isProminent ? Color.primary.opacity(solid ? 1 : 0.9) : nil,
                    interactive: true)
      .opacity(isEnabled ? 1 : 0.5)
    }
  }
}

/// A Mac `Menu` is its own bordered pop-up until it is told to be a button.
private struct MacFilterChipMenuStyle: MenuStyle {
  let isProminent: Bool
  let isSolid: Bool

  @ViewBuilder
  func makeBody(configuration: MenuStyleConfiguration) -> some View {
    if isSolid {
      Menu(configuration).menuStyle(.button)
    } else {
      Menu(configuration)
        .menuStyle(.button)
        .buttonStyle(MacFilterChipStyle(isProminent: isProminent, showsMenuIndicator: true))
    }
  }
}
#endif

#if DEBUG
#Preview("Library filters") {
  LibraryFiltersBar(
    catalog: LibraryCatalog(
      itemsService: VideoContentServiceMock(),
      authState: AuthState(
        authService: AuthorizationServiceMock(),
        accessTokenService: AccessTokenServiceMock()
      ),
      errorHandler: ErrorHandler()
    )
  )
  .background(Color.Piratic.background)
  // .preferredColorScheme(.dark)
}
#endif

#if !os(tvOS)
/// The listing pages' toolbar: layout Menu, Filters, then Sort (arrows) farthest
/// trailing — Mac-style. Attach before `.catalogGridChrome()`.
struct LibraryFiltersToolbar<Catalog: FilterBarDriver>: ToolbarContent {
  @ObservedObject var catalog: Catalog
  var chrome: LibraryFiltersBarChrome = .full
  @Binding var showingFilters: Bool
  /// Off while another source's search is up: the filters are kino.pub's. The button keeps
  /// its place.
  var filtersEnabled = true
  /// Sorts in `catalog`'s place where the listing is not in its order: Search across sources is
  /// by relevance, and «Дата добавления» over it was not true (2026-12-25).
  var sourceSort: SearchResultsFilter?
  @Environment(\.toolbarShowsLabels) private var showsLabels

  var body: some ToolbarContent {
    ToolbarItem(placement: .primaryAction) {
      LibraryViewOptionsMenu()
    }
    if chrome == .full {
#if !os(visionOS)
      ToolbarSpacer(.fixed, placement: .primaryAction)
#endif
      ToolbarItem(placement: .primaryAction) {
        LibraryFiltersButton(
          activeCount: catalog.filter.activeFilterCount,
          action: { showingFilters = true },
          showsTitle: showsLabels
        )
        .disabled(!filtersEnabled)
      }
    }
    if chrome != .layoutOnly {
#if !os(visionOS)
      ToolbarSpacer(.fixed, placement: .primaryAction)
#endif
      ToolbarItem(placement: .primaryAction) {
        if let sourceSort {
          LibrarySortMenu(catalog: sourceSort, showsTitle: showsLabels)
        } else {
          LibrarySortMenu(catalog: catalog, showsTitle: showsLabels)
        }
      }
    }
  }
}

extension EnvironmentValues {
  /// Whether the listing toolbar's menus name themselves beside their glyphs. Set by
  /// `catalogGridChrome()` from the page's width.
  @Entry var toolbarShowsLabels = false
}

extension View {
  /// A toolbar menu's label: glyph and name with room, glyph alone without.
  @ViewBuilder
  func toolbarLabelStyle(showsTitle: Bool) -> some View {
    if showsTitle {
      labelStyle(.titleAndIcon)
    } else {
      labelStyle(.iconOnly)
    }
  }

  /// What a listing page with `LibraryFiltersToolbar` needs around its grid: the chosen
  /// posters / list layout, and whether its toolbar has room for names.
  func catalogGridChrome() -> some View {
    modifier(CatalogGridChrome())
  }
}

private struct CatalogGridChrome: ViewModifier {
  @AppStorage(MediaGridLayout.storageKey) private var layoutRaw = MediaGridLayout.posters.rawValue
  @State private var showsLabels = false

  /// The page's width past which the toolbar shows «Фильтры» beside its glyph;
  /// below it, the glyph alone. Unused on macOS — the window's toolbar is fixed
  /// to glyphs only (`windowToolbarLabelStyle(fixed: .iconOnly)`).
  nonisolated private static let labelledToolbarWidth: CGFloat = 760

  func body(content: Content) -> some View {
    content
      .environment(\.mediaGridLayout, MediaGridLayout.resolved(from: layoutRaw))
#if os(macOS)
      // Always put a title on the Label: the icon-only window toolbar hides it, but
      // tooltips, VoiceOver and the overflow «»» menu still read it.
      .environment(\.toolbarShowsLabels, true)
#else
      .onGeometryChange(for: Bool.self) { proxy in
        proxy.size.width >= Self.labelledToolbarWidth
      } action: { fits in
        showsLabels = fits
      }
      .environment(\.toolbarShowsLabels, showsLabels)
#endif
  }
}
#endif
