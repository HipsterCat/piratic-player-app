//
//  LibraryFilterSheet.swift
//  Piratic
//
//  Filter & Sort sheet. Draft applies only on checkmark; X discards. Clear is
//  extra. Root = a system grouped list (quick glass tags above it, Sort as its own
//  group, then the filters); short value sets are wrapping glass tags, selected
//  ones tinted and moved to the front; years are a From–To pair; countries are a
//  searchable list with flags (Sasha, 2026-12-17).
//

import SwiftUI
import PiraticUI
import KinoPubBackend

#if !os(tvOS)
struct LibraryFilterSheet<Catalog: FilterBarDriver>: View {
  @ObservedObject var catalog: Catalog
  @Environment(\.dismiss) private var dismiss
  /// Edits while open; catalog.filter is untouched until ✓.
  @State private var draft: LibraryFilter
  @State private var path = NavigationPath()

  /// `openingPage`: a debug fixture opens straight on a page (`FilterSheetFixtureRoot`).
  init(catalog: Catalog, openingPage: String? = nil) {
    self.catalog = catalog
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
        .navigationTitle("Filter_And_Sort")
#if os(iOS) || os(visionOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { rootToolbar }
#else
        .modifier(FilterSheetMacChrome(title: "Filter_And_Sort",
                                       leading: .close { dismiss() },
                                       confirm: { applyAndDismiss() }))
#endif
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
  /// sort is its own group, glyphs are one colour. The quick tags float above the groups
  /// on the sheet's own background, never inside a box.
  private var rootContent: some View {
    Form {
#if os(macOS)
      // A Mac grouped Form boxes every row, a clear background included: the tags go in
      // the Sort group's header, on the sheet's own background.
      Section {
        sortLink
      } header: {
        presetTags
          .padding(.bottom, 8)
      }
#else
      Section {
        sortLink
      }
#endif
      Section {
        // The words the filter chips and menus use, plural where several can be picked;
        // quality last (Sasha, 2026-12-17).
        categoryLink(.forms, "square.stack.3d.up", "Type", formsValue)
        categoryLink(.genres, "theatermasks", "Filter_Genres", genresValue)
        categoryLink(.status, "flag", "Filter_Status", statusValue)
        categoryLink(.year, "calendar", "Years", yearValue)
        categoryLink(.countries, "globe", "Filter_Countries", countriesValue)
        categoryLink(.ratings, "star", "Filter_Rating", ratingsValue)
        categoryLink(.quality, "rectangle.badge.checkmark", "Quality", qualityValue)
      }
    }
    .formStyle(.grouped)
#if !os(macOS)
    .modifier(CompactListTop())
    // Tags right under the title bar, the list scrolling beneath them: as the first row
    // of the grouped list they sat under its ~35 pt top inset, which contentMargins
    // does not reach (Sasha, 2026-12-17: «че отступ такой до пилюль сверху»).
    .safeAreaBar(edge: .top) {
      presetTags
        // The edge the ✕, the search field and the cards start at.
        .padding(.horizontal, 16)
        .padding(.top, 10)
        // With the list's 8 pt top margin: 20 pt to the Sort card, the gap between
        // the cards too (Sasha, 2026-12-17: one even rhythm, not 16 then 48).
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .listSectionSpacing(20)
#endif
  }

  private var sortLink: some View {
    NavigationLink(value: FilterSheetRoute.sort) {
      FilterCategoryRow(systemImage: "arrow.up.arrow.down", title: "Sort_By", value: sortSummary)
    }
  }

  private var presetTags: some View {
    let tags = presetTagModels
    return FilterTagWrap(spacing: 8) {
      ForEach(ordered(tags)) { tag in
        FilterTagChip(
          title: tag.title,
          selected: tag.selected,
          action: { withAnimation(.easeOut(duration: 0.22)) { tag.toggle(&draft) } }
        )
      }
    }
    .animation(.easeOut(duration: 0.22), value: draft)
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
      FilterSortTagsPage(draft: $draft)
        .navigationTitle("Sort_By")
    case .forms:
      FilterFormsTagsPage(draft: $draft)
        .navigationTitle("Type")
    case .genres:
      FilterGenreTagsPage(draft: $draft, genres: catalog.genres)
        .navigationTitle("Filter_Genres")
    case .status:
      FilterStatusTagsPage(draft: $draft)
        .navigationTitle("Filter_Status")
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
      FilterRatingTagsPage(draft: $draft)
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

  /// 4K, HD, finished, this year. No decades (Sasha, 2026-12-17: «Десятилетия не нужны»).
  private var presetTagModels: [PresetTag] {
    let year = currentYear
    let thisYear = YearRange(from: year, to: year)
    return [
      PresetTag(id: "4k", title: "4K",
                selected: draft.want4K || draft.minimumQuality == .uhd4K) { filter in
        let on = filter.want4K || filter.minimumQuality == .uhd4K
        filter.want4K = !on
        filter.minimumQuality = on ? nil : .uhd4K
      },
      PresetTag(id: "hd", title: "HD", selected: draft.wantHD) { $0.wantHD.toggle() },
      PresetTag(id: "finished", title: "Status_Finished", selected: draft.finishedOnly) {
        $0.finishedOnly.toggle()
      },
      PresetTag(id: "year-\(year)", title: "\(year)",
                selected: draft.years == thisYear
                  || (draft.yearFrom == year && draft.yearTo == year)) { filter in
        let on = filter.years == thisYear || (filter.yearFrom == year && filter.yearTo == year)
        filter.years = nil
        filter.yearFrom = on ? nil : year
        filter.yearTo = on ? nil : year
      }
    ]
  }

  private func ordered(_ tags: [PresetTag]) -> [PresetTag] {
    tags.filter(\.selected) + tags.filter { !$0.selected }
  }

  // MARK: - Trailing summaries

  private var anyLabel: String { String(localized: "Any") }
  /// «Любые» beside a plural row name (Жанры, Годы, Страны).
  private var anyPlural: String { String(localized: "Any_Plural") }

  private var sortSummary: String {
    let field = String(localized: String.LocalizationValue(draft.sort.titleKey))
    let direction = draft.sortDescending
      ? String(localized: "Sort_Desc_Short")
      : String(localized: "Sort_Asc_Short")
    return "\(field), \(direction)"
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

  private var statusValue: String {
    draft.finishedOnly ? String(localized: "Status_Finished") : anyLabel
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
    if let min = draft.kinopoiskMin { parts.append("KP \(Int(min))+") }
    if let min = draft.imdbMin { parts.append("IMDb \(Int(min))+") }
    return parts.isEmpty ? anyLabel : parts.joined(separator: ", ")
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
  case sort, forms, genres, status, year, quality, countries, ratings

  var title: LocalizedStringKey {
    switch self {
    case .sort: "Sort_By"
    case .forms: "Type"
    case .genres: "Filter_Genres"
    case .status: "Filter_Status"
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
/// (Sasha, 2026-12-17: «сделай кнопки эти стеклянными»).
private struct FilterTagChip: View {
  let title: String
  let selected: Bool
  let action: () -> Void

  var body: some View {
    if selected {
      button.buttonStyle(.glassProminent)
    } else {
      button.buttonStyle(.glass)
    }
  }

  private var button: some View {
    Button(action: action) {
      Text(LocalizedStringKey(title))
        .font(.subheadline.weight(.medium))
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

private struct FilterSortTagsPage: View {
  @Binding var draft: LibraryFilter

  var body: some View {
    FilterTagPage {
      VStack(alignment: .leading, spacing: 16) {
        Text("Sort_By").font(.subheadline).foregroundStyle(.secondary)
        FilterTagWrapContent(
          tags: MediaSortOrder.allCases.map {
            FilterSelectableTag(id: $0.rawValue, title: $0.titleKey, selected: draft.sort == $0)
          }
        ) { id in
          guard let order = MediaSortOrder(rawValue: id) else { return }
          draft.sort = order
          draft.sortDescending = order.prefersDescending
        }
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

private struct FilterFormsTagsPage: View {
  @Binding var draft: LibraryFilter

  private var selected: Set<MediaType> {
    draft.contentTypes.union(draft.contentType.map { [$0] } ?? [])
  }

  var body: some View {
    FilterTagPage {
      FilterTagWrapContent(
        tags: [FilterSelectableTag(id: "any", title: "Any", selected: selected.isEmpty)]
          + MediaType.allCases.map {
            FilterSelectableTag(id: $0.rawValue, title: $0.title, selected: selected.contains($0))
          }
      ) { id in
        if id == "any" {
          draft.contentType = nil
          draft.contentTypes = []
          draft.kinds = []
          return
        }
        guard let type = MediaType(rawValue: id) else { return }
        var types = draft.contentTypes
        if let one = draft.contentType { types.insert(one) }
        draft.contentType = nil
        draft.kinds = []
        if types.contains(type) { types.remove(type) } else { types.insert(type) }
        draft.contentTypes = types
      }
    }
  }
}

private struct FilterGenreTagsPage: View {
  @Binding var draft: LibraryFilter
  let genres: [MediaGenre]

  private var selected: Set<Int> {
    Set(draft.genreIDs).union(draft.genreID.map { [$0] } ?? [])
  }

  var body: some View {
    FilterTagPage {
      FilterTagWrapContent(
        tags: [FilterSelectableTag(id: "any", title: "Any_Plural", selected: selected.isEmpty)]
          + genres.map {
            FilterSelectableTag(id: "\($0.id)", title: $0.title, selected: selected.contains($0.id))
          }
      ) { id in
        if id == "any" {
          draft.genreID = nil
          draft.genreIDs = []
          return
        }
        guard let genreID = Int(id) else { return }
        var ids = Set(draft.genreIDs)
        if let one = draft.genreID { ids.insert(one) }
        draft.genreID = nil
        if ids.contains(genreID) { ids.remove(genreID) } else { ids.insert(genreID) }
        draft.genreIDs = ids.sorted()
      }
    }
  }
}

private struct FilterStatusTagsPage: View {
  @Binding var draft: LibraryFilter

  var body: some View {
    FilterTagPage {
      FilterTagWrapContent(
        tags: [
          FilterSelectableTag(id: "any", title: "Any", selected: !draft.finishedOnly),
          FilterSelectableTag(id: "finished", title: "Status_Finished", selected: draft.finishedOnly)
        ]
      ) { id in
        draft.finishedOnly = (id == "finished")
      }
    }
  }
}

/// Release years as a range, «От» and «До» (Sasha, 2026-12-17: «в годах надо от до
/// указывать»). Either end may stay «Любой»; picking past the other end moves it along.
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

/// Countries as a searchable list with flags, ticked like Settings › Language
/// (Sasha, 2026-12-17: «страны должны быть списком с флагами и поиском»).
private struct FilterCountryListPage: View {
  @Binding var draft: LibraryFilter
  let countries: [Country]
  @State private var query = ""

  private var selected: Set<Int> {
    draft.countryIDs.union(draft.countryID.map { [$0] } ?? [])
  }

  private var shown: [Country] {
    let needle = query.trimmingCharacters(in: .whitespaces)
    guard !needle.isEmpty else { return countries }
    return countries.filter {
      $0.title.localizedStandardContains(needle) || $0.sortTitle.localizedStandardContains(needle)
    }
  }

  var body: some View {
#if os(macOS)
    // A plain inset list: in a grouped Form the Mac starts separators under the flags.
    List { rows }
      .listStyle(.inset)
      .safeAreaInset(edge: .top, spacing: 0) {
        TextField("Search", text: $query, prompt: Text("Search"))
          .textFieldStyle(.roundedBorder)
          .padding(.horizontal, 20)
          .padding(.top, 6)
          .padding(.bottom, 8)
      }
#else
    List { rows }
      .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
      .modifier(CompactListTop())
#endif
  }

  @ViewBuilder
  private var rows: some View {
      if query.isEmpty {
        row(flag: nil, showsGlobe: true, title: String(localized: "Any_Plural"), isOn: selected.isEmpty) {
          draft.countryID = nil
          draft.countryIDs = []
        }
      }
      ForEach(shown, id: \.id) { country in
        row(flag: CountryFlag.emoji(forName: country.title) ?? CountryFlag.emoji(forName: country.sortTitle),
            title: country.title,
            isOn: selected.contains(country.id)) {
          toggle(country.id)
        }
      }
  }

  private func toggle(_ id: Int) {
    var ids = draft.countryIDs
    if let one = draft.countryID { ids.insert(one) }
    draft.countryID = nil
    if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
    draft.countryIDs = ids
  }

  private func row(flag: String?, showsGlobe: Bool = false, title: String, isOn: Bool,
                   action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        // One column for flag or glyph, so every title and separator lines up.
        Group {
          if let flag {
            Text(verbatim: flag)
          } else if showsGlobe {
            Image(systemName: "globe")
              .foregroundStyle(.secondary)
          } else {
            // СССР, Югославия: no flag, the column stays.
            Color.clear
          }
        }
        .frame(width: 28)
        Text(verbatim: title)
          .foregroundStyle(.primary)
          // Separators start under the names, whatever sits in the flag column.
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

/// kino.pub names countries in Russian with no ISO code; the flag comes from matching
/// the name against the system's region names, plus the short forms kino.pub uses.
/// Countries that no longer exist (СССР, Югославия) get none.
enum CountryFlag {
  static func emoji(forName name: String) -> String? {
    codes[normalized(name)].map(WhereToWatchPreferences.flag)
  }

  private static func normalized(_ name: String) -> String {
    var text = name.lowercased().replacingOccurrences(of: "ё", with: "е")
    if let paren = text.firstIndex(of: "(") { text = String(text[..<paren]) }
    return text.trimmingCharacters(in: .whitespaces)
  }

  private static let aliases: [String: String] = [
    "китай": "CN", "кнр": "CN", "сша": "US", "великобритания": "GB", "англия": "GB", "оаэ": "AE",
    "южная корея": "KR", "корея южная": "KR", "корея": "KR",
    "северная корея": "KP", "корея северная": "KP",
    "чехия": "CZ", "белоруссия": "BY", "беларусь": "BY", "киргизия": "KG",
    "молдавия": "MD", "молдова": "MD", "македония": "MK", "северная македония": "MK",
    "гонконг": "HK", "макао": "MO", "тайвань": "TW", "иран": "IR", "сирия": "SY",
    "босния и герцеговина": "BA", "босния-герцеговина": "BA", "ватикан": "VA",
    "палестина": "PS", "лаос": "LA", "фрг": "DE", "западная германия": "DE",
    "кот-д'ивуар": "CI", "кот д'ивуар": "CI", "доминикана": "DO",
    "дрк": "CD", "бирма": "MM", "мьянма": "MM",
  ]

  private static let codes: [String: String] = {
    var map: [String: String] = [:]
    for identifier in ["ru", "en"] {
      let locale = Locale(identifier: identifier)
      for region in Locale.Region.isoRegions {
        let code = region.identifier
        guard code.count == 2, code.allSatisfy(\.isLetter),
              let name = locale.localizedString(forRegionCode: code) else { continue }
        let key = normalized(name)
        if map[key] == nil { map[key] = code }
      }
    }
    for (name, code) in aliases { map[normalized(name)] = code }
    return map
  }()
}

private struct FilterRatingTagsPage: View {
  @Binding var draft: LibraryFilter
  private let floors: [Double] = [6, 7, 8, 9]

  var body: some View {
    FilterTagPage {
      VStack(alignment: .leading, spacing: 16) {
        Text("Filter_Kinopoisk").font(.subheadline).foregroundStyle(.secondary)
        FilterTagWrapContent(
          tags: [FilterSelectableTag(id: "kp-any", title: "Any", selected: draft.kinopoiskMin == nil)]
            + floors.map {
              FilterSelectableTag(id: "kp-\(Int($0))", title: "KP \(Int($0))+",
                                  selected: draft.kinopoiskMin == $0)
            }
        ) { id in
          if id == "kp-any" {
            draft.kinopoiskMin = nil
            return
          }
          guard let value = Double(id.replacingOccurrences(of: "kp-", with: "")) else { return }
          draft.kinopoiskMin = draft.kinopoiskMin == value ? nil : value
        }
        Text("IMDb").font(.subheadline).foregroundStyle(.secondary)
        FilterTagWrapContent(
          tags: [FilterSelectableTag(id: "imdb-any", title: "Any", selected: draft.imdbMin == nil)]
            + floors.map {
              FilterSelectableTag(id: "imdb-\(Int($0))", title: "IMDb \(Int($0))+",
                                  selected: draft.imdbMin == $0)
            }
        ) { id in
          if id == "imdb-any" {
            draft.imdbMin = nil
            return
          }
          guard let value = Double(id.replacingOccurrences(of: "imdb-", with: "")) else { return }
          draft.imdbMin = draft.imdbMin == value ? nil : value
        }
      }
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
    MediaGenre(id: 1, title: "Драма"), MediaGenre(id: 2, title: "Комедия"),
    MediaGenre(id: 3, title: "Триллер"), MediaGenre(id: 4, title: "Фантастика"),
  ]
  let countries: [Country] = [
    "США", "Россия", "Великобритания", "Франция", "Корея Южная", "Германия", "Япония",
    "Канада", "СССР", "Индия", "Испания", "Италия", "Турция", "Китай", "Австралия",
    "Бразилия", "Швеция", "Дания", "Норвегия", "Мексика", "Аргентина", "Гонконг",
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
