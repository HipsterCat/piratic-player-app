//
//  LibraryFilterSheet.swift
//  Piratic
//
//  Filter & Sort sheet. Draft applies only on checkmark; X discards. Clear is
//  extra. Root = a system grouped list (quick glass tags scroll with it, Sort as its own
//  group, then the filters); short value sets are wrapping glass tags, selected
//  ones tinted and moved to the front; years are a From–To pair; countries are a
//  searchable list with flags (Sasha, 2026-12-17).
//

import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticMedia

#if !os(tvOS)
struct LibraryFilterSheet<Catalog: FilterBarDriver>: View {
  @ObservedObject var catalog: Catalog
  @Environment(\.dismiss) private var dismiss
  /// Edits while open; catalog.filter is untouched until ✓.
  @State private var draft: LibraryFilter
  @State private var path = NavigationPath()
  /// The filter as it was when «Новые комедии» was pressed, while that tag stays on.
  @State private var beforeNewComedies: LibraryFilter?
  /// Off where the listing is not in the catalog's order, which this would not change.
  private let offersSort: Bool
  private var title: LocalizedStringKey { offersSort ? "Filter_And_Sort" : "Filters" }
#if !os(macOS)
  @State private var tagsWidth: CGFloat = 0
  @State private var cardWidth: CGFloat = 0

  /// The list's own side margin, measured: it differs by screen (16 pt on a small iPhone,
  /// 20 on a Pro Max) and neither `scenePadding` nor the environment gives it.
  private var cardInset: CGFloat {
    cardWidth > 0 ? max(0, (tagsWidth - cardWidth) / 2) : 0
  }
#endif

  /// `openingPage`: a debug fixture opens straight on a page (`FilterSheetFixtureRoot`).
  init(catalog: Catalog, offersSort: Bool = true, openingPage: String? = nil) {
    self.catalog = catalog
    self.offersSort = offersSort
    _draft = State(initialValue: catalog.filter)
    var path = NavigationPath()
    if let route = openingPage.flatMap(FilterSheetRoute.init(rawValue:)) { path.append(route) }
    _path = State(initialValue: path)
  }

  private var currentYear: Int {
    Calendar.current.component(.year, from: Date())
  }

  var body: some View {
    NavigationStack(path: $path) {
      rootContent
        .navigationTitle(title)
#if os(iOS) || os(visionOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { rootToolbar }
#else
        .modifier(FilterSheetMacChrome(title: title,
                                       leading: .close { dismiss() },
                                       confirm: { applyAndDismiss() }))
#endif
        .onChange(of: draft) { _, new in
          // Put out by another choice: what was there before it no longer matters.
          if !presetTagModels(for: new).contains(where: { $0.id == "new-comedies" && $0.selected }) {
            beforeNewComedies = nil
          }
        }
        .safeAreaInset(edge: .bottom) {
          if draft.hasActiveFilters {
            clearBar
          }
        }
        .navigationDestination(for: FilterSheetRoute.self) { route in
          destination(route)
#if os(iOS) || os(visionOS)
            .toolbar { pageToolbar }
#else
            .modifier(FilterSheetMacChrome(title: route.title,
                                           leading: .back { path.removeLast() },
                                           confirm: { path.removeLast() }))
#endif
        }
    }
#if os(macOS)
    .frame(minWidth: 420, idealWidth: 460, minHeight: 560)
#endif
  }

  // MARK: - Root

  /// A real system grouped list (Sasha, 2026-12-17): rows press like Settings rows, the
  /// sort is its own group, glyphs are one colour. The quick tags stand above the groups
  /// on the sheet's own background, never inside a box, and scroll with them.
  private var rootContent: some View {
    Form {
      // The tags are a header in the list: part of the scroll, leaving with the rows.
      // Pinned above the list they lay over it once it moved (Sasha, 2026-12-23).
#if os(macOS)
      Section {
        if offersSort { sortLink }
      } header: {
        tagsHeader
      }
#else
      // A section of their own without side margins: inside the cards' width a swipe that
      // starts by the sheet's edge missed the tags.
      Section {
      } header: {
        tagsHeader
      }
      .listSectionMargins(.horizontal, 0)
      Section {
        if offersSort { sortLink }
      } header: {
        // Nothing to see: it is as wide as the cards, which is how the tags learn their edge.
        Color.clear
          .frame(height: 0)
          .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardWidth = $0 }
          .listRowInsets(EdgeInsets())
      }
#endif
      Section {
        // The words the filter chips and menus use, plural where several can be picked;
        // quality last (Sasha, 2026-12-17).
        categoryLink(.forms, "square.stack.3d.up", "Type", formsValue)
        categoryLink(.genres, "theatermasks", "Filter_Genres", genresValue)
        // A switch, not a page with two choices (Sasha, 2026-12-17).
        Toggle(isOn: $draft.finishedOnly) {
          FilterRowLabel(systemImage: "flag", title: "Status_Finished")
        }
        categoryLink(.year, "calendar", "Years", yearValue)
        if catalog.offersCountryFilter {
          categoryLink(.countries, "globe", "Filter_Countries", countriesValue)
        }
        categoryLink(.ratings, "star", "Filter_Rating", ratingsValue)
        if catalog.offersQualityFilter {
          categoryLink(.quality, "rectangle.badge.checkmark", "Quality", qualityValue)
        }
      }
    }
    .formStyle(.grouped)
#if !os(macOS)
    .modifier(CompactListTop())
    .listSectionSpacing(20)
#if !os(visionOS)
    // The tags fade out under the title bar; the automatic edge cut them with a line.
    // visionOS has no scroll edge effect.
    .scrollEdgeEffectStyle(.soft, for: .top)
#endif
#endif
  }

  /// On the cards' edge, without a header's own indent, small caps or grey.
  private var tagsHeader: some View {
    presetTags
      .textCase(nil)
      // The colour itself: `.primary` alone can mean the header's own grey.
      .foregroundStyle(Color.primary)
      .frame(maxWidth: .infinity, alignment: .leading)
#if os(macOS)
      .controlSize(.large)
      .padding(.horizontal, -FilterSheetMacMetrics.headerIndent)
      .padding(.bottom, 8)
#else
      // Inside the insets: a modifier after `listRowInsets` makes the header lose them.
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tagsWidth = $0 }
      .listRowInsets(EdgeInsets())
#endif
  }

  private var sortLink: some View {
    NavigationLink(value: FilterSheetRoute.sort) {
      FilterCategoryRow(systemImage: "arrow.up.arrow.down", title: "Sort_By", value: sortSummary)
    }
  }

  /// Two rows running off the trailing edge, scrolled sideways (Sasha, 2026-12-23).
  private var presetTags: some View {
    // The order is set by what was on when the sheet opened: a tag tapped far to the
    // right stays under the finger instead of jumping to a front that is out of view.
    let first = Set(presetTagModels(for: catalog.filter).filter(\.selected).map(\.id))
    let tags = presetTagModels(for: draft)
    return ScrollView(.horizontal) {
      FilterTagRows(rows: 2, spacing: 8) {
        ForEach(tags.filter { first.contains($0.id) } + tags.filter { !first.contains($0.id) }) { tag in
          FilterTagChip(
            title: tag.title,
            selected: tag.selected,
            action: { withAnimation(.easeOut(duration: 0.22)) { tag.toggle(&draft) } }
          )
        }
      }
#if !os(macOS)
      .padding(.horizontal, cardInset)
#endif
    }
    // Starts on the cards' edge, runs under the sheet's own.
    .scrollClipDisabled()
#if os(macOS)
    // `.hidden` still draws a scroller for a mouse or "Always show scroll bars", and it lay
    // across the second row (Sasha, 2026-12-25). The rails' hover arrows scroll it instead.
    .scrollIndicators(.never)
    .horizontalPagingArrows()
    // The margins of the page under the sheet are not the sheet's.
    .environment(\.pageMargins, nil)
#else
    .scrollIndicators(.hidden)
#endif
  }

  private func categoryLink(_ route: FilterSheetRoute,
                            _ icon: String,
                            _ title: LocalizedStringKey,
                            _ value: String) -> some View {
    NavigationLink(value: route) {
      FilterCategoryRow(systemImage: icon, title: title, value: value)
    }
  }

  private var clearBar: some View {
    Button {
      withAnimation(.easeOut(duration: 0.22)) {
        draft = LibraryFilter(sort: draft.sort, sortDescending: draft.sortDescending,
                              person: draft.person)
      }
    } label: {
      // A normal button's size, not a sheet-wide slab (Sasha, 2026-12-17: Mac, then
      // iPhone «жирнющая»).
      Text("Clear_Filters")
        .padding(.horizontal, 8)
    }
    .controlSize(.large)
    .buttonStyle(.glass)
    .tint(nil)
    .buttonBorderShape(.capsule)
    .padding(.horizontal, 24)
    .padding(.bottom, 12)
  }

  // MARK: - Toolbar

  /// Root: X + ✓. Clear is separate.
  @ToolbarContentBuilder
  private var rootToolbar: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button { dismiss() } label: { SheetCloseLabel("Close") }
    }
    ToolbarItem(placement: .confirmationAction) {
      Button { applyAndDismiss() } label: { SheetConfirmLabel("Done") }
    }
  }

  /// A pushed page: the system Back alone on the left — an ✕ beside it read as a second
  /// close (Sasha, 2026-12-17). The Mac adds nothing: its sheet keeps the root's
  /// Close / Done bar and the system Back in the title bar.
  @ToolbarContentBuilder
  private var pageToolbar: some ToolbarContent {
    ToolbarItem(placement: .confirmationAction) {
      Button { path.removeLast() } label: { SheetConfirmLabel("Done") }
    }
  }

  private func applyAndDismiss() {
    let applied = draft
    catalog.update { $0 = applied }
    dismiss()
  }

  // MARK: - Destinations

  @ViewBuilder
  private func destination(_ route: FilterSheetRoute) -> some View {
    switch route {
    case .sort:
      FilterSortTagsPage(draft: $draft, catalog: catalog)
        .navigationTitle("Sort_By")
    case .forms:
      FilterTypeListPage(draft: $draft, types: catalog.filterTypes)
        .navigationTitle("Type")
    case .genres:
      FilterGenreListPage(draft: $draft, genres: catalog.genres)
        .navigationTitle("Filter_Genres")
    case .year:
      FilterYearRangePage(draft: $draft)
        .navigationTitle("Years")
    case .quality:
      FilterQualityTagsPage(draft: $draft)
        .navigationTitle("Quality")
    case .countries:
      FilterCountryListPage(draft: $draft, countries: catalog.countries)
        .navigationTitle("Filter_Countries")
    case .ratings:
      FilterRatingRangePage(draft: $draft, scale: catalog.ratingFilter)
        .navigationTitle("Filter_Rating")
    }
  }

  // MARK: - Preset models

  private struct PresetTag: Identifiable {
    let id: String
    let title: String
    let selected: Bool
    let toggle: (inout LibraryFilter) -> Void
  }

  /// Ready combos like ivi's catalog shelves («Зарубежные», «Российские», «…с высоким
  /// рейтингом»), not single facets the rows below already hold (Sasha, 2026-12-17:
  /// «популярные фильтры типа Зарубежные… Новые комедии»). Each sets only its own
  /// fields and is on while they match; tapping again clears them, except what another
  /// lit tag stands for.
  private func presetTagModels(for filter: LibraryFilter) -> [PresetTag] {
    let lastYear = currentYear - 1
    let home = homeCountryIDs
    let foreign = Set(catalog.countries.map(\.id)).subtracting(home)
    let comedies = genreIDs(of: "comedy")

    func countries(_ f: LibraryFilter) -> Set<Int> { f.countryIDs.union(f.countryID.map { [$0] } ?? []) }
    func genres(_ f: LibraryFilter) -> Set<Int> { Set(f.genreIDs).union(f.genreID.map { [$0] } ?? []) }
    func setCountries(_ f: inout LibraryFilter, _ ids: Set<Int>) {
      f.countryID = nil
      f.countryIDs = ids
    }
    func setGenres(_ f: inout LibraryFilter, _ ids: Set<Int>) {
      f.genreID = nil
      f.genreIDs = ids.sorted()
    }
    func hasYears(_ f: LibraryFilter, _ from: Int, _ to: Int?) -> Bool {
      if let years = f.years, f.yearFrom == nil, f.yearTo == nil { return years.from == from && years.to == to }
      return f.yearFrom == from && f.yearTo == to
    }
    func setYears(_ f: inout LibraryFilter, _ from: Int?, _ to: Int?) {
      f.years = nil
      f.yearFrom = from
      f.yearTo = to
    }
    func yearsTag(_ id: String, _ title: String, from: Int, to: Int?) -> PresetTag {
      PresetTag(id: id, title: title, selected: hasYears(filter, from, to)) { f in
        let on = hasYears(f, from, to)
        setYears(&f, on ? nil : from, on ? nil : to)
      }
    }
    func decadeTag(_ decade: Int) -> PresetTag {
      yearsTag("decade-\(decade)", String(localized: "Filter_Preset_Decade \(String(decade))"),
               from: decade, to: decade + 9)
    }
    /// Genres add up (the server reads several as «any of»). Absent where the listing
    /// has no such genre.
    func genreTag(_ genre: String, _ title: String) -> PresetTag? {
      let ids = genreIDs(of: genre)
      guard !ids.isEmpty else { return nil }
      return PresetTag(id: genre, title: title, selected: ids.isSubset(of: genres(filter))) { f in
        let current = genres(f)
        setGenres(&f, ids.isSubset(of: current) ? current.subtracting(ids) : current.union(ids))
      }
    }
    /// Countries add up too, but take over from «Зарубежные», which holds them all.
    func countryTag(_ country: String, _ title: String) -> PresetTag? {
      guard let id = catalog.countries.first(where: { $0.sortTitle.lowercased() == country })?.id else { return nil }
      func isOn(_ f: LibraryFilter) -> Bool { countries(f) != foreign && countries(f).contains(id) }
      return PresetTag(id: "country-\(id)", title: title, selected: isOn(filter)) { f in
        let current = countries(f) == foreign ? [] : countries(f)
        setCountries(&f, isOn(f) ? current.subtracting([id]) : current.union([id]))
      }
    }
    func countrySetTag(_ id: String, _ title: String, _ ids: Set<Int>) -> PresetTag? {
      guard !home.isEmpty, !foreign.isEmpty else { return nil }
      return PresetTag(id: id, title: title, selected: countries(filter) == ids) { f in
        setCountries(&f, countries(f) == ids ? [] : ids)
      }
    }

    func newComediesTag() -> PresetTag? {
      guard !comedies.isEmpty else { return nil }
      func isOn(_ f: LibraryFilter) -> Bool { hasYears(f, lastYear, nil) && genres(f) == comedies }
      return PresetTag(id: "new-comedies", title: "Filter_Preset_NewComedies", selected: isOn(filter)) { f in
        guard !isOn(f) else {
          // Off gives back what was there before it. When that is not known, its years
          // stay: they are «Новинки» too, lit beside it (Sasha, 2026-12-25).
          if let before = beforeNewComedies {
            (f.years, f.yearFrom, f.yearTo) = (before.years, before.yearFrom, before.yearTo)
            (f.genreID, f.genreIDs) = (before.genreID, before.genreIDs)
          } else {
            setGenres(&f, [])
          }
          return
        }
        beforeNewComedies = f
        setYears(&f, lastYear, nil)
        setGenres(&f, comedies)
      }
    }
    let decade = currentYear / 10 * 10

    // Read column by column: every second one lands in the lower row, so neighbours differ.
    let tags: [PresetTag?] = [
      yearsTag("new", "Filter_Preset_New", from: lastYear, to: nil),
      countrySetTag("foreign", "Filter_Preset_Foreign", foreign),
      topRatedTag(filter),
      countrySetTag("home", "Filter_Preset_Russian", home),
      newComediesTag(),
      yearsTag("this-year", "\(currentYear)", from: currentYear, to: currentYear),
      !catalog.offersQualityFilter ? nil : PresetTag(id: "4k", title: "4K", selected: filter.want4K || filter.minimumQuality == .uhd4K) { f in
        let on = f.want4K || f.minimumQuality == .uhd4K
        f.want4K = !on
        f.minimumQuality = on ? nil : .uhd4K
      },
      genreTag("action", "Filter_Preset_Action"),
      decadeTag(decade),
      genreTag("thriller", "Filter_Preset_Thrillers"),
      countryTag("сша", "Filter_Preset_American"),
      genreTag("sci-fi", "Filter_Preset_SciFi"),
      decadeTag(decade - 10),
      genreTag("mystery", "Filter_Preset_Detective"),
      countryTag("великобритания", "Filter_Preset_British"),
      genreTag("horror", "Filter_Preset_Horror"),
      decadeTag(decade - 20),
      genreTag("family", "Filter_Preset_Family"),
      countryTag("корея южная", "Filter_Preset_Korean"),
      genreTag("anime", "Filter_Preset_Anime"),
      decadeTag(decade - 30),
      countryTag("турция", "Filter_Preset_Turkish"),
      countryTag("япония", "Filter_Preset_Japanese"),
    ]
    return tags.compactMap { $0 }
  }

  private func topRatedTag(_ filter: LibraryFilter) -> PresetTag {
    let isTMDB = catalog.ratingFilter == .tmdb
    let lowest = isTMDB ? \LibraryFilter.tmdbMin : \LibraryFilter.kinopoiskMin
    let highest = isTMDB ? \LibraryFilter.tmdbMax : \LibraryFilter.kinopoiskMax
    func isOn(_ f: LibraryFilter) -> Bool { f[keyPath: lowest] == 7.5 && f[keyPath: highest] == nil }
    return PresetTag(id: "top", title: "Filter_Preset_TopRated", selected: isOn(filter)) { f in
      f[keyPath: lowest] = isOn(f) ? nil : 7.5
      f[keyPath: highest] = nil
    }
  }

  /// Россия and СССР, kino.pub's «наше».
  private var homeCountryIDs: Set<Int> {
    Set(catalog.countries.filter { ["россия", "ссср"].contains($0.sortTitle.lowercased()) }.map(\.id))
  }

  /// kino.pub's ids of a genre of ours, those this listing offers.
  private func genreIDs(of genre: String) -> Set<Int> {
    Set(GenreVocabulary.kinopubIDs(ofGenre: genre)).intersection(catalog.genres.map(\.id))
  }

  // MARK: - Trailing summaries

  private var anyLabel: String { String(localized: "Any") }
  /// «Любые» beside a plural row name (Жанры, Годы, Страны).
  private var anyPlural: String { String(localized: "Any_Plural") }

  private var sortSummary: String {
    let field = String(localized: String.LocalizationValue(catalog.sortTitleKey(draft.sort)))
    guard catalog.sortHasDirection(draft.sort) else { return field }
    // «Дата добавления, сначала новые» — the same direction words as the Sort page
    // (Sasha 2026-12-17), not «убыв.».
    let key = draft.sortDescending ? draft.sort.descendingTitleKey : draft.sort.ascendingTitleKey
    let direction = String(localized: String.LocalizationValue(key))
    // Lower-case a word («сначала новые»), keep a letter pair as is («А → Я»).
    let isWord = direction.dropFirst().first?.isLowercase == true
    return "\(field), \(isWord ? direction.prefix(1).lowercased() + direction.dropFirst() : direction)"
  }

  private var formsValue: String {
    let types = draft.contentTypes.union(draft.contentType.map { [$0] } ?? [])
    if types.isEmpty { return anyLabel }
    return summary(types.map { String(localized: String.LocalizationValue($0.title)) })
  }

  private var genresValue: String {
    let ids = Set(draft.genreIDs).union(draft.genreID.map { [$0] } ?? [])
    guard !ids.isEmpty else { return anyPlural }
    return summary(catalog.genres.filter { ids.contains($0.id) }.map(\.title))
  }

  private var yearValue: String {
    if let from = draft.yearFrom, let to = draft.yearTo {
      return from == to ? "\(from)" : "\(from)–\(to)"
    }
    if let from = draft.yearFrom { return "\(from)+" }
    if let to = draft.yearTo { return "≤\(to)" }
    if let years = draft.years { return years.title }
    return anyPlural
  }

  private var qualityValue: String {
    if let quality = draft.minimumQuality { return quality.title }
    if draft.want4K { return "4K" }
    if draft.wantHD { return "HD" }
    return String(localized: "Any_Neuter")
  }

  private var countriesValue: String {
    let ids = draft.countryIDs.union(draft.countryID.map { [$0] } ?? [])
    guard !ids.isEmpty else { return anyPlural }
    return summary(catalog.countries.filter { ids.contains($0.id) }.map(\.title))
  }

  private var ratingsValue: String {
    var parts: [String] = []
    if draft.kinopoiskMin != nil || draft.kinopoiskMax != nil {
      parts.append("\(String(localized: "Filter_KP_Short")) \(Self.range(draft.kinopoiskMin, draft.kinopoiskMax))")
    }
    if draft.imdbMin != nil || draft.imdbMax != nil {
      parts.append("IMDb \(Self.range(draft.imdbMin, draft.imdbMax))")
    }
    if draft.tmdbMin != nil || draft.tmdbMax != nil {
      parts.append("TMDB \(Self.range(draft.tmdbMin, draft.tmdbMax))")
    }
    return parts.isEmpty ? anyLabel : parts.joined(separator: ", ")
  }

  /// «7+» up to the top of the scale, «7–9», «≤5» — as the Apple TV chip says it.
  private static func range(_ min: Double?, _ max: Double?) -> String {
    switch (min.map(Int.init), max.map(Int.init)) {
    case let (lo?, hi?): return lo == hi ? "\(lo)" : "\(lo)–\(hi)"
    case let (lo?, nil): return "\(lo)+"
    case let (nil, hi?): return "≤\(hi)"
    default: return ""
    }
  }

  private func summary(_ titles: [String]) -> String {
    switch titles.count {
    case 0: return anyLabel
    case 1: return titles[0]
    case 2: return titles.joined(separator: ", ")
    default: return "\(titles[0]) +\(titles.count - 1)"
    }
  }
}

// MARK: - Routes

private enum FilterSheetRoute: String, Hashable {
  case sort, forms, genres, year, quality, countries, ratings

  var title: LocalizedStringKey {
    switch self {
    case .sort: "Sort_By"
    case .forms: "Type"
    case .genres: "Filter_Genres"
    case .year: "Years"
    case .quality: "Quality"
    case .countries: "Filter_Countries"
    case .ratings: "Filter_Rating"
    }
  }
}

#if !os(macOS)
/// The grouped list's first section starts right under a bar above it, not ~35 pt
/// lower: that gap is the empty first header's minimum height.
private struct CompactListTop: ViewModifier {
  func body(content: Content) -> some View {
    content
      .environment(\.defaultMinListHeaderHeight, 0)
      .contentMargins(.top, 8, for: .scrollContent)
  }
}
#endif

#if os(macOS)
enum FilterSheetMacMetrics {
  /// How far a grouped Form indents a section header past its card's edge.
  static let headerIndent: CGFloat = 10
}

/// The Info sheet's header on every page of the Mac sheet (Sasha, 2026-12-17: «сверху
/// делать как инфо шит везде и на маке тоже галочка сверху»): glass ✕ (‹ on a pushed
/// page) leading, the title centred, a glass ✓ trailing; no system title bar with its
/// divider and no Close / Done bar at the bottom.
private struct FilterSheetMacChrome: ViewModifier {
  enum Leading {
    case close(() -> Void)
    case back(() -> Void)
  }

  let title: LocalizedStringKey
  let leading: Leading
  let confirm: () -> Void

  func body(content: Content) -> some View {
    // The header stands above the page, as the Info sheet's does (InfoPopup, 31866ea1):
    // macOS draws no soft edge here, only a hairline or, with a plate, a darker band.
    // The page drops its own grouped background so the sheet is one colour throughout.
    VStack(spacing: 0) {
      header
      content
        .scrollContentBackground(.hidden)
        .clipped()
    }
    .toolbar(.hidden, for: .windowToolbar)
    .navigationBarBackButtonHidden(true)
  }

  private var header: some View {
    HStack {
      switch leading {
      case .close(let action):
        glassCircle(systemImage: "xmark", label: "Close", action: action)
          .keyboardShortcut(.cancelAction)
      case .back(let action):
        glassCircle(systemImage: "chevron.left", label: "Back", action: action)
          .keyboardShortcut(.cancelAction)
      }
      Spacer(minLength: 0)
      glassCircle(systemImage: "checkmark", label: "Done", action: confirm)
        .keyboardShortcut(.defaultAction)
    }
    .overlay {
      Text(title)
        .font(.headline)
        .lineLimit(1)
        .padding(.horizontal, 56)
    }
    .padding(.horizontal, SheetCloseButton.inset)
    .padding(.top, SheetCloseButton.inset)
    .padding(.bottom, 6)
  }

  /// Drawn as `SheetCloseButton` is: same glyph size, padding and interactive glass.
  private func glassCircle(systemImage: String, label: LocalizedStringKey,
                           action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Label(label, systemImage: systemImage)
        .labelStyle(.iconOnly)
        .font(.title3.weight(.medium))
        .foregroundStyle(.primary)
        // The Info sheet xmark's 34 pt circle, the same for ✕, ‹ and ✓.
        .frame(width: 34, height: 34)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .glassEffect(.regular.interactive(), in: Circle())
  }
}
#endif

// MARK: - Shared chrome

/// A Settings-style row: one-colour glyph, title, the current pick in grey. The
/// NavigationLink around it draws the chevron and the system press highlight.
/// The glyph + title of a root row, for rows that are not links (the Finished switch).
private struct FilterRowLabel: View {
  let systemImage: String
  let title: LocalizedStringKey

  var body: some View {
#if os(macOS)
    HStack(spacing: 10) {
      Image(systemName: systemImage)
        .foregroundStyle(.primary)
        .frame(width: 22)
      Text(title)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
    .padding(.vertical, 5)
#else
    Label {
      Text(title)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    } icon: {
      Image(systemName: systemImage)
        .foregroundStyle(.primary)
    }
#endif
  }
}

private struct FilterCategoryRow: View {
  let systemImage: String
  let title: LocalizedStringKey
  let value: String

  var body: some View {
#if os(macOS)
    // Plain HStack on the Mac: its grouped Form ignores the separator guide inside a
    // Label and starts separators under the glyphs.
    HStack(spacing: 10) {
      Image(systemName: systemImage)
        .foregroundStyle(.primary)
        .frame(width: 22)
      Text(title)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
      Spacer(minLength: 8)
      Text(value)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .padding(.vertical, 5)
#else
    LabeledContent {
      Text(value)
        .lineLimit(1)
    } label: {
      Label {
        Text(title)
          .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
      } icon: {
        Image(systemName: systemImage)
          .foregroundStyle(.primary)
      }
    }
#endif
  }
}

/// A quick-filter tag: system Liquid Glass capsule, tinted glass when on
/// (Sasha, 2026-12-17: «сделай кнопки эти стеклянными»). Regular text, medium only when
/// on: medium everywhere read heavy (Sasha, 2026-12-23).
private struct FilterTagChip: View {
  let title: String
  let selected: Bool
  let action: () -> Void

  var body: some View {
    if selected {
      button.piraticSelectedGlassButton()
    } else {
      // On the Mac `.glass` takes the app's black tint, and every tag looked picked.
      button.buttonStyle(.glass).tint(nil)
    }
  }

  private var button: some View {
    Button(action: action) {
      Text(LocalizedStringKey(title))
#if os(macOS)
        .font(.body.weight(selected ? .medium : .regular))
#else
        .font(.subheadline.weight(selected ? .medium : .regular))
#endif
        .lineLimit(1)
    }
    .buttonBorderShape(.capsule)
  }
}

/// Left-to-right wrap stack (~3 lines of tags), not a square adaptive grid.
private struct FilterTagWrap: Layout {
  var spacing: CGFloat = 8

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let maxWidth = proposal.width ?? .infinity
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    var height: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > 0, x + size.width > maxWidth {
        x = 0
        y += rowHeight + spacing
        rowHeight = 0
      }
      rowHeight = max(rowHeight, size.height)
      x += size.width + spacing
      height = y + rowHeight
    }
    return CGSize(width: maxWidth.isFinite ? maxWidth : x, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX
    var y = bounds.minY
    var rowHeight: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > bounds.minX, x + size.width > bounds.maxX {
        x = bounds.minX
        y += rowHeight + spacing
        rowHeight = 0
      }
      subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
      rowHeight = max(rowHeight, size.height)
      x += size.width + spacing
    }
  }
}

/// Rows of tags growing sideways: each tag goes to the row that is shorter so far, so the
/// rows end about level.
private struct FilterTagRows: Layout {
  var rows: Int
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (subview, frame) in zip(subviews, arrange(subviews).frames) {
      subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                    proposal: ProposedViewSize(frame.size))
    }
  }

  private func arrange(_ subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let rowHeight = sizes.map(\.height).max() ?? 0
    var ends = Array(repeating: CGFloat(0), count: rows)
    let frames = sizes.map { size in
      let row = ends.indices.min { ends[$0] < ends[$1] } ?? 0
      let x = ends[row] == 0 ? 0 : ends[row] + spacing
      ends[row] = x + size.width
      return CGRect(origin: CGPoint(x: x, y: CGFloat(row) * (rowHeight + spacing)), size: size)
    }
    let used = CGFloat(ends.filter { $0 > 0 }.count)
    return (CGSize(width: ends.max() ?? 0, height: max(0, used * (rowHeight + spacing) - spacing)), frames)
  }
}

private struct FilterTagPage<Content: View>: View {
  @ViewBuilder var content: () -> Content

  var body: some View {
    ScrollView {
      content()
        .padding(16)
    }
  }
}

// MARK: - Tag pages

private struct FilterSelectableTag: Identifiable, Equatable {
  let id: String
  let title: String
  let selected: Bool
}

private struct FilterTagWrapContent: View {
  let tags: [FilterSelectableTag]
  let onToggle: (String) -> Void

  var body: some View {
    let ordered = tags.filter(\.selected) + tags.filter { !$0.selected }
    FilterTagWrap(spacing: 8) {
      ForEach(ordered) { tag in
        FilterTagChip(title: tag.title, selected: tag.selected) {
          withAnimation(.easeOut(duration: 0.22)) { onToggle(tag.id) }
        }
      }
    }
    .animation(.easeOut(duration: 0.22), value: ordered.map(\.id))
  }
}

private struct FilterSortTagsPage<Catalog: FilterBarDriver>: View {
  @Binding var draft: LibraryFilter
  let catalog: Catalog

  var body: some View {
    FilterTagPage {
      VStack(alignment: .leading, spacing: 16) {
        Text("Sort_By").font(.subheadline).foregroundStyle(.secondary)
        FilterTagWrapContent(
          tags: catalog.sortOrders.map {
            FilterSelectableTag(id: $0.rawValue, title: catalog.sortTitleKey($0), selected: draft.sort == $0)
          }
        ) { id in
          guard let order = MediaSortOrder(rawValue: id) else { return }
          draft.sort = order
          draft.sortDescending = order.prefersDescending
        }
        if catalog.sortHasDirection(draft.sort) {
          Text("Sort_Order").font(.subheadline).foregroundStyle(.secondary)
          FilterTagWrapContent(
            tags: [
              FilterSelectableTag(id: "desc", title: draft.sort.descendingTitleKey,
                                  selected: draft.sortDescending),
              FilterSelectableTag(id: "asc", title: draft.sort.ascendingTitleKey,
                                  selected: !draft.sortDescending)
            ]
          ) { id in
            draft.sortDescending = (id == "desc")
          }
        }
      }
    }
  }
}

private struct FilterYearRangePage: View {
  @Binding var draft: LibraryFilter

  private var years: [Int] {
    let current = Calendar.current.component(.year, from: Date())
    return Array(stride(from: current, through: 1900, by: -1))
  }

  /// A decade chosen elsewhere (the Mac/tvOS Years menu) reads as its two ends.
  private var from: Int? { draft.yearFrom ?? (draft.yearTo == nil ? draft.years?.from : nil) }
  private var to: Int? { draft.yearTo ?? (draft.yearFrom == nil ? draft.years?.to : nil) }

  var body: some View {
    Form {
      Section {
        Picker("Filter_Year_From", selection: Binding<Int?>(
          get: { from },
          set: { value in
            let other = to
            draft.years = nil
            draft.yearFrom = value
            draft.yearTo = other
            if let value, let other, other < value { draft.yearTo = value }
          }
        )) {
          Text("Any").tag(Int?.none)
          ForEach(years, id: \.self) { Text(verbatim: String($0)).tag(Int?.some($0)) }
        }
        Picker("Filter_Year_To", selection: Binding<Int?>(
          get: { to },
          set: { value in
            let other = from
            draft.years = nil
            draft.yearTo = value
            draft.yearFrom = other
            if let value, let other, other > value { draft.yearFrom = value }
          }
        )) {
          Text("Any").tag(Int?.none)
          ForEach(years, id: \.self) { Text(verbatim: String($0)).tag(Int?.some($0)) }
        }
      }
    }
    .formStyle(.grouped)
  }
}

private struct FilterQualityTagsPage: View {
  @Binding var draft: LibraryFilter

  var body: some View {
    FilterTagPage {
      FilterTagWrapContent(
        tags: [FilterSelectableTag(
          id: "any",
          title: "Any_Neuter",
          selected: draft.minimumQuality == nil && !draft.want4K && !draft.wantHD
        )]
          + VideoQuality.allCases.map {
            FilterSelectableTag(id: "\($0.rawValue)", title: $0.title,
                                selected: draft.minimumQuality == $0)
          }
      ) { id in
        if id == "any" {
          draft.minimumQuality = nil
          draft.want4K = false
          draft.wantHD = false
          return
        }
        guard let raw = Int(id), let quality = VideoQuality(rawValue: raw) else { return }
        if draft.minimumQuality == quality {
          draft.minimumQuality = nil
          draft.want4K = false
          draft.wantHD = false
        } else {
          draft.minimumQuality = quality
          draft.want4K = quality == .uhd4K
          draft.wantHD = quality.rawValue >= VideoQuality.hd720.rawValue
        }
      }
    }
  }
}

/// One row of a ticked list: what sits in the leading column, the name, a tick.
private struct FilterCheckItem: Identifiable {
  enum Leading {
    case none
    case emoji(String)
    case symbol(String)
    /// The column kept empty (СССР: no flag), so names line up.
    case blank
  }

  let id: String
  let title: String
  var searchTitles: [String] = []
  var leading: Leading = .none
}

/// One section of a ticked list: «Популярные», a letter of the alphabet, a region.
private struct FilterCheckGroup: Identifiable {
  let id: String
  var title: String?
  /// The letter in the side index (iOS), like Settings › Apps.
  var indexLabel: String?
  /// A «Выбрать все» in the header: a whole region in one tap (Sasha, 2026-12-17).
  var selectsAll = false
  let items: [FilterCheckItem]
}

/// Countries, genres and types as ticked lists, like Settings › Language (Sasha,
/// 2026-12-17: «страны должны быть списком с флагами и поиском», then genres and types
/// «как со странами»). «Любые» first; on iPhone the search field sits at the bottom as
/// in Settings › Apps. Optional segmented modes on top regroup the list (countries:
/// alphabet with «Популярные» first, or regions).
private struct FilterCheckListPage: View {
  let anyTitle: String
  let anyLeading: FilterCheckItem.Leading
  let items: [FilterCheckItem]
  let selected: Set<String>
  let searchable: Bool
  var modes: [String] = []
  var groups: ((Int) -> [FilterCheckGroup])? = nil
  let onAny: () -> Void
  let onToggle: (String) -> Void
  var onSet: ([String], Bool) -> Void = { _, _ in }
  @State private var query = ""
#if DEBUG
  /// `-PIRATICFilterSheetListMode 1`: the fixture opens on the second tab (regions).
  @State private var mode = UserDefaults.standard.integer(forKey: "PIRATICFilterSheetListMode")
#else
  @State private var mode = 0
#endif

  private var hasColumn: Bool {
    items.contains { if case .none = $0.leading { return false } else { return true } }
  }

  private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

  private var shown: [FilterCheckItem] {
    let needle = query.trimmingCharacters(in: .whitespaces)
    guard !needle.isEmpty else { return items }
    return items.filter { item in
      ([item.title] + item.searchTitles).contains { $0.localizedStandardContains(needle) }
    }
  }

  private var sections: [FilterCheckGroup] {
    guard !isSearching, let groups else { return [] }
    return groups(mode)
  }

  @ViewBuilder
  private var modePicker: some View {
    if modes.count > 1 {
      Picker("", selection: $mode) {
        ForEach(modes.indices, id: \.self) { Text(modes[$0]).tag($0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
    }
  }

  var body: some View {
#if os(macOS)
    // A plain inset list: in a grouped Form the Mac starts separators under the glyphs.
    List { rows }
      .listStyle(.inset)
      .safeAreaInset(edge: .top, spacing: 0) {
        VStack(spacing: 8) {
          modePicker
          if searchable {
            TextField("Search", text: $query, prompt: Text("Search"))
              .textFieldStyle(.roundedBorder)
          }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 8)
      }
#else
    let list = List { rows }
      .listSectionIndexVisibility(groups == nil ? .hidden : .automatic)
      .modifier(CompactListTop())
      .safeAreaBar(edge: .top) {
        if modes.count > 1 {
          modePicker
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
      }
    if searchable {
      // Bottom search like Settings › Apps (Sasha, 2026-12-17: «поиск снизу нативно»).
      list
        .searchable(text: $query)
        .toolbar { DefaultToolbarItem(kind: .search, placement: .bottomBar) }
    } else {
      list
    }
#endif
  }

  @ViewBuilder
  private var rows: some View {
    if isSearching || groups == nil {
      Section {
        if !isSearching {
          row(leading: anyLeading, title: anyTitle, isOn: selected.isEmpty, action: onAny)
        }
        ForEach(shown) { item in itemRow(item) }
      }
    } else {
      Section {
        row(leading: anyLeading, title: anyTitle, isOn: selected.isEmpty, action: onAny)
      }
      ForEach(sections) { group in
        Section {
          ForEach(group.items) { item in itemRow(item) }
        } header: {
          if let title = group.title { header(title, group: group) }
        }
#if os(iOS)
        .sectionIndexLabel(group.indexLabel.map { Text(verbatim: $0) })
#endif
      }
    }
  }

  private func header(_ title: String, group: FilterCheckGroup) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(verbatim: title)
      Spacer(minLength: 8)
      if group.selectsAll {
        let ids = group.items.map(\.id)
        let allOn = ids.allSatisfy(selected.contains)
        Button(allOn ? LocalizedStringKey("Settings_WhereToWatch_DeselectAll") : LocalizedStringKey("Select All")) {
          onSet(ids, !allOn)
        }
        .font(.subheadline)
        .buttonStyle(.borderless)
      }
    }
    .textCase(nil)
  }

  private func itemRow(_ item: FilterCheckItem) -> some View {
    row(leading: item.leading, title: item.title, isOn: selected.contains(item.id)) {
      onToggle(item.id)
    }
  }

  private func row(leading: FilterCheckItem.Leading, title: String, isOn: Bool,
                   action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        if hasColumn {
          // One column for flag or glyph, so every title and separator lines up.
          Group {
            switch leading {
            case .emoji(let emoji): Text(verbatim: emoji)
            case .symbol(let name): Image(systemName: name).foregroundStyle(.primary)
            case .none, .blank: Color.clear
            }
          }
          .frame(width: 28)
        }
        Text(verbatim: title)
          .foregroundStyle(.primary)
          // Separators start under the names, whatever sits in the leading column.
          .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        Spacer(minLength: 8)
        if isOn {
          Image(systemName: "checkmark")
            .fontWeight(.semibold)
            .foregroundStyle(.tint)
        }
      }
#if os(macOS)
      .padding(.vertical, 8)
#endif
      .contentShape(Rectangle())
    }
#if os(macOS)
    .buttonStyle(.plain)
#endif
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }
}

private struct FilterCountryListPage: View {
  @Binding var draft: LibraryFilter
  /// In kino.pub's popularity order (CountryPopularity).
  let countries: [Country]

  private static let popularCount = 12

  private var items: [FilterCheckItem] {
    countries.map { country in
      FilterCheckItem(id: "\(country.id)", title: country.title,
                      searchTitles: [country.sortTitle],
                      leading: CountryFlag.emoji(forCountry: country).map(FilterCheckItem.Leading.emoji) ?? .blank)
    }
  }

  private var selected: Set<Int> { draft.countryIDs.union(draft.countryID.map { [$0] } ?? []) }

  var body: some View {
    let items = items
    FilterCheckListPage(
      anyTitle: String(localized: "Any_Plural"),
      anyLeading: .symbol("globe"),
      items: items,
      selected: Set(selected.map(String.init)),
      searchable: true,
      modes: [String(localized: "Filter_Countries_ByName"), String(localized: "Filter_Countries_ByRegion")],
      groups: { mode in mode == 0 ? Self.alphabet(items) : Self.regions(items, countries: countries) },
      onAny: {
        draft.countryID = nil
        draft.countryIDs = []
      },
      onToggle: { raw in
        guard let id = Int(raw) else { return }
        var ids = selected
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        draft.countryID = nil
        draft.countryIDs = ids
      },
      onSet: { raws, on in
        var ids = selected
        for id in raws.compactMap(Int.init) {
          if on { ids.insert(id) } else { ids.remove(id) }
        }
        draft.countryID = nil
        draft.countryIDs = ids
      }
    )
  }

  /// «Популярные» (kino.pub's top), then a section per first letter, as Settings › Apps.
  private static func alphabet(_ items: [FilterCheckItem]) -> [FilterCheckGroup] {
    var groups = [FilterCheckGroup(id: "popular", title: String(localized: "Popular"),
                                   indexLabel: "★", items: Array(items.prefix(popularCount)))]
    let sorted = items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    var letters: [String] = []
    var byLetter: [String: [FilterCheckItem]] = [:]
    for item in sorted {
      var letter = item.title.prefix(1).uppercased().replacingOccurrences(of: "Ё", with: "Е")
      if !(letter.first?.isLetter ?? false) { letter = "#" }
      if byLetter[letter] == nil { letters.append(letter) }
      byLetter[letter, default: []].append(item)
    }
    for letter in letters {
      groups.append(FilterCheckGroup(id: "letter-\(letter)", title: letter, indexLabel: letter,
                                     items: byLetter[letter] ?? []))
    }
    return groups
  }

  /// СНГ, Европа, Америка, Азия, Африка, Океания: a whole region in one tap.
  private static func regions(_ items: [FilterCheckItem], countries: [Country]) -> [FilterCheckGroup] {
    let regionByID = Dictionary(uniqueKeysWithValues: countries.map {
      ("\($0.id)", CountryRegion.of($0))
    })
    var groups: [FilterCheckGroup] = []
    for region in CountryRegion.allCases {
      let members = items
        .filter { regionByID[$0.id] == region }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
      guard !members.isEmpty else { continue }
      groups.append(FilterCheckGroup(id: "region-\(region.rawValue)", title: region.title,
                                     selectsAll: true, items: members))
    }
    return groups
  }
}

/// Region groups for the country list. Continents come from the system (UN M.49
/// containment), names too; СНГ is ours, with СССР in it.
enum CountryRegion: String, CaseIterable {
  case cis, europe, americas, asia, africa, oceania, other

  private static let cisCodes: Set<String> = [
    "RU", "BY", "UA", "KZ", "UZ", "KG", "TJ", "AM", "AZ", "GE", "MD", "TM",
  ]

  static func of(_ country: Country) -> CountryRegion {
    guard let code = CountryFlag.code(forCountry: country) else {
      let name = country.sortTitle.lowercased()
      return name.contains("ссср") ? .cis : .other
    }
    if cisCodes.contains(code) { return .cis }
    switch Locale.Region(code).continent?.identifier {
    case "150": return .europe
    case "019": return .americas
    case "142": return .asia
    case "002": return .africa
    case "009": return .oceania
    default: return .other
    }
  }

  var title: String {
    switch self {
    case .cis: return String(localized: "Region_CIS")
    case .other: return String(localized: "Region_Other")
    case .europe: return Self.systemName("150")
    case .americas: return Self.systemName("019")
    case .asia: return Self.systemName("142")
    case .africa: return Self.systemName("002")
    case .oceania: return Self.systemName("009")
    }
  }

  private static func systemName(_ code: String) -> String {
    Locale.current.localizedString(forRegionCode: code) ?? code
  }
}

private struct FilterGenreListPage: View {
  @Binding var draft: LibraryFilter
  let genres: [MediaGenre]

  var body: some View {
    FilterCheckListPage(
      anyTitle: String(localized: "Any_Plural"),
      anyLeading: .symbol("theatermasks"),
      // The sidebar's genre glyphs (MacGenreSymbol), so the two lists draw a genre alike.
      items: genres.map {
        FilterCheckItem(id: "\($0.id)", title: $0.title, leading: .symbol(MacGenreSymbol.name(for: $0)))
      },
      selected: Set(Set(draft.genreIDs).union(draft.genreID.map { [$0] } ?? []).map(String.init)),
      searchable: true,
      onAny: {
        draft.genreID = nil
        draft.genreIDs = []
      },
      onToggle: { raw in
        guard let id = Int(raw) else { return }
        var ids = Set(draft.genreIDs)
        if let one = draft.genreID { ids.insert(one) }
        draft.genreID = nil
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        draft.genreIDs = ids.sorted()
      }
    )
  }
}

private struct FilterTypeListPage: View {
  @Binding var draft: LibraryFilter
  let types: [MediaType]

  var body: some View {
    FilterCheckListPage(
      anyTitle: String(localized: "Any"),
      anyLeading: .none,
      items: types.map {
        FilterCheckItem(id: $0.rawValue, title: String(localized: String.LocalizationValue($0.title)))
      },
      selected: Set(draft.contentTypes.union(draft.contentType.map { [$0] } ?? []).map(\.rawValue)),
      searchable: false,
      onAny: {
        draft.contentType = nil
        draft.contentTypes = []
        draft.kinds = []
      },
      onToggle: { raw in
        guard let type = MediaType(rawValue: raw) else { return }
        var types = draft.contentTypes
        if let one = draft.contentType { types.insert(one) }
        draft.contentType = nil
        draft.kinds = []
        if types.contains(type) { types.remove(type) } else { types.insert(type) }
        draft.contentTypes = types
      }
    )
  }
}

/// kino.pub names countries in Russian with no ISO code; the flag comes from matching
/// the name against the system's region names, plus the short forms kino.pub uses.
/// Countries that no longer exist (СССР, Югославия) get none.
enum CountryFlag {
  static func emoji(forName name: String) -> String? {
    CountryName.isoCode(name).map(WhereToWatchPreferences.flag)
  }

  /// ISO code by kino.pub's display or sort name (`CountryName.isoCode`).
  static func code(forCountry country: Country) -> String? {
    CountryName.isoCode(country.title) ?? CountryName.isoCode(country.sortTitle)
  }

  static func emoji(forCountry country: Country) -> String? {
    code(forCountry: country).map(WhereToWatchPreferences.flag)
  }
}

/// Kinopoisk and IMDb scores as «От» / «До», as on Apple TV (Sasha, 2026-12-17).
/// Either end may stay «Любой»; picking past the other end moves it along.
private struct FilterRatingRangePage: View {
  @Binding var draft: LibraryFilter
  let scale: LibraryRatingFilter

  var body: some View {
    Form {
      switch scale {
      case .kinopub:
        Section("Filter_Kinopoisk") {
          RatingRangeRows(min: $draft.kinopoiskMin, max: $draft.kinopoiskMax)
        }
        Section {
          RatingRangeRows(min: $draft.imdbMin, max: $draft.imdbMax)
        } header: {
          Text(verbatim: "IMDb")
        }
      case .tmdb:
        Section {
          RatingRangeRows(min: $draft.tmdbMin, max: $draft.tmdbMax)
        } header: {
          Text(verbatim: "TMDB")
        }
      }
    }
    .formStyle(.grouped)
  }
}

private struct RatingRangeRows: View {
  @Binding var min: Double?
  @Binding var max: Double?

  private static let scores = Array(1...10)

  var body: some View {
    Picker("Filter_Year_From", selection: Binding<Int?>(
      get: { min.map(Int.init) },
      set: { value in
        min = value.map(Double.init)
        if let value, let hi = max, hi < Double(value) { max = Double(value) }
      }
    )) {
      Text("Any").tag(Int?.none)
      ForEach(Self.scores.dropLast(), id: \.self) { Text(verbatim: "\($0)").tag(Int?.some($0)) }
    }
    Picker("Filter_Year_To", selection: Binding<Int?>(
      get: { max.map(Int.init) },
      set: { value in
        max = value.map(Double.init)
        if let value, let lo = min, lo > Double(value) { min = Double(value) }
      }
    )) {
      Text("Any").tag(Int?.none)
      ForEach(Self.scores.dropFirst(), id: \.self) { Text(verbatim: "\($0)").tag(Int?.some($0)) }
    }
  }
}

#if DEBUG
/// `-PIRATICFilterSheetFixture root|sort|year|countries|forms|ratings`: the Filter & Sort
/// sheet over an empty window with stand-in genres/countries, opened on that page
/// (simulator and Mac screenshots without an account).
enum FilterSheetFixture {
  static var page: String? { UserDefaults.standard.string(forKey: "PIRATICFilterSheetFixture") }
}

@MainActor
final class FilterSheetFixtureDriver: FilterBarDriver {
  @Published private(set) var filter = LibraryFilter()
  let genres: [MediaGenre] = [
    // kino.pub's own ids: the quick tags find genres by them.
    MediaGenre(id: 9, title: "Драма"), MediaGenre(id: 1, title: "Комедия"),
    MediaGenre(id: 7, title: "Триллер"), MediaGenre(id: 4, title: "Фантастика"),
    MediaGenre(id: 2, title: "Боевик"), MediaGenre(id: 13, title: "Детектив"),
    MediaGenre(id: 12, title: "Ужасы"), MediaGenre(id: 6, title: "Семейный"),
    MediaGenre(id: 25, title: "Аниме"),
  ]
  let countries: [Country] = [
    "США", "Россия", "Великобритания", "Франция", "Корея Южная", "Германия", "Япония",
    "Канада", "СССР", "Индия", "Испания", "Италия", "Турция", "Китай", "Австралия",
    "Бразилия", "Швеция", "Дания", "Норвегия", "Мексика", "Аргентина", "Гонконг",
    "Украина", "Казахстан", "Беларусь", "ЮАР", "Египет", "Новая Зеландия",
  ].enumerated().map { Country(id: $0.offset + 1, title: $0.element) }

  init() {
    filter.countryIDs = [1, 5]
    filter.yearFrom = 2010
    filter.yearTo = 2019
  }

  func update(_ transform: (inout LibraryFilter) -> Void) { transform(&filter) }
  func clearFilters() { filter = LibraryFilter() }
}

struct FilterSheetFixtureRoot: View {
  @StateObject private var driver = FilterSheetFixtureDriver()
  @State private var presented = true

  var body: some View {
    Color.clear
      .sheet(isPresented: $presented) {
        LibraryFilterSheet(catalog: driver,
                           openingPage: FilterSheetFixture.page == "root" ? nil : FilterSheetFixture.page)
      }
  }
}
#endif
#endif
