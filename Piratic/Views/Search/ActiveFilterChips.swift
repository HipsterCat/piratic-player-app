//
//  ActiveFilterChips.swift
//  Piratic
//
//  What narrows a listing, a chip for each, and a × that takes off that one alone. On Apple TV
//  every filter is a button of its own with «Любой» in its menu (`TVSearchFilters`).
//

import SwiftUI
import KinoPubBackend
import PiraticMedia
import PiraticUI

/// One pick of a `LibraryFilter`, in words.
struct ActiveFilter: Identifiable {
  /// What `LibraryFilter.activeFilterCount` counts as one.
  enum Group { case type, genre, country, years, period, finished, added, rating, quality }

  let id: String
  let group: Group
  let title: String
  /// A menu of the filter bar already says it and takes it off (`LibraryFiltersBar`).
  var hasMenu = false
  let remove: (inout LibraryFilter) -> Void
}

extension LibraryFilter {
  /// More of a kind than this are one chip: «Зарубежные» is a hundred countries.
  private static let separateLimit = 3

  /// One pick is kept in the singular field, several in the plural one.
  var pickedTypes: Set<MediaType> { contentTypes.isEmpty ? Set(contentType.map { [$0] } ?? []) : contentTypes }
  private var pickedGenres: Set<Int> { Set(genreIDs).union(genreID.map { [$0] } ?? []) }
  private var pickedCountries: Set<Int> { countryIDs.union(countryID.map { [$0] } ?? []) }

  /// A genre or country not in the lists yet is left out: it has no name to show.
  func activeFilters(genres: [MediaGenre], countries: [Country]) -> [ActiveFilter] {
    var active: [ActiveFilter] = []

    active += CatalogKind.allCases.filter(kinds.contains).map { kind in
      ActiveFilter(id: "kind.\(kind.rawValue)", group: .type, title: kind.titleKey.localized) { $0.kinds.remove(kind) }
    }
    if kinds.isEmpty {
      active += MediaType.allCases.filter(pickedTypes.contains).map { type in
        ActiveFilter(id: "type.\(type.rawValue)", group: .type, title: type.title.localized, hasMenu: true) {
          let left = $0.pickedTypes.subtracting([type])
          $0.contentType = nil
          $0.contentTypes = left
        }
      }
    }

    active += Self.chips(.genre, genres.filter { pickedGenres.contains($0.id) }.map { ($0.id, $0.title) }) { filter, ids in
      let left = filter.pickedGenres.subtracting(ids)
      filter.genreID = nil
      filter.genreIDs = left.sorted()
    }
    active += Self.chips(.country, countries.filter { pickedCountries.contains($0.id) }.map { ($0.id, $0.title) }) { filter, ids in
      let left = filter.pickedCountries.subtracting(ids)
      filter.countryID = nil
      filter.countryIDs = left
    }

    let yearsTitle: String? = switch (yearFrom, yearTo) {
    case let (from?, to?): YearRange(from: from, to: to).title
    case let (from?, nil): String(format: "from %lld".localized, from)
    case let (nil, to?): String(format: "to %lld".localized, to)
    default: years?.title
    }
    if let yearsTitle {
      active.append(ActiveFilter(id: "years", group: .years, title: yearsTitle,
                                 hasMenu: yearFrom == nil && yearTo == nil) {
        $0.years = nil
        $0.yearFrom = nil
        $0.yearTo = nil
      })
    }
    if let days = createdWithinDays {
      active.append(ActiveFilter(id: "added", group: .added, title: Self.addedTitle(days: days), hasMenu: true) {
        $0.createdWithinDays = nil
      })
    }
    if let period {
      active.append(ActiveFilter(id: "period", group: .period, title: period.titleKey.localized) { $0.period = nil })
    }
    if finishedOnly {
      active.append(ActiveFilter(id: "finished", group: .finished, title: "Status_Finished".localized) {
        $0.finishedOnly = false
      })
    }
    for (name, lowest, highest) in [
      ("Filter_KP_Short".localized, \LibraryFilter.kinopoiskMin, \LibraryFilter.kinopoiskMax),
      ("IMDb", \.imdbMin, \.imdbMax), ("TMDB", \.tmdbMin, \.tmdbMax)
    ] {
      guard let range = Self.ratingTitle(self[keyPath: lowest], self[keyPath: highest]) else { continue }
      active.append(ActiveFilter(id: "rating.\(name)", group: .rating, title: "\(name) \(range)") {
        $0[keyPath: lowest] = nil
        $0[keyPath: highest] = nil
      })
    }
    if let quality = minimumQuality?.title ?? (want4K ? "4K" : wantHD ? "HD" : nil) {
      active.append(ActiveFilter(id: "quality", group: .quality, title: quality) {
        $0.minimumQuality = nil
        $0.want4K = false
        $0.wantHD = false
      })
    }
    return active
  }

  private static func chips(_ group: ActiveFilter.Group, _ picks: [(id: Int, title: String)],
                            remove: @escaping (inout LibraryFilter, Set<Int>) -> Void) -> [ActiveFilter] {
    guard let first = picks.first else { return [] }
    guard picks.count <= separateLimit else {
      let ids = Set(picks.map(\.id))
      return [ActiveFilter(id: "\(group)", group: group, title: "\(first.title) +\(picks.count - 1)", hasMenu: true) {
        remove(&$0, ids)
      }]
    }
    return picks.map { pick in
      ActiveFilter(id: "\(group).\(pick.id)", group: group, title: pick.title, hasMenu: true) { remove(&$0, [pick.id]) }
    }
  }

  /// «7,5+», «7–9», «≤5».
  private static func ratingTitle(_ min: Double?, _ max: Double?) -> String? {
    switch (min?.formatted(), max?.formatted()) {
    case let (lo?, hi?): lo == hi ? lo : "\(lo)–\(hi)"
    case let (lo?, nil): "\(lo)+"
    case let (nil, hi?): "≤\(hi)"
    default: nil
    }
  }

  // MARK: Added

  /// «За неделю», in a menu that is already called «Добавлено».
  static func addedPeriodTitle(days: Int) -> String {
    AddedPeriod(rawValue: days)?.titleKey.localized ?? String(format: "Added_Days %lld".localized, days)
  }

  /// «Добавлено за неделю», where it stands alone.
  static func addedTitle(days: Int) -> String {
    let period = addedPeriodTitle(days: days)
    return "\("Filter_Added".localized) \(period.prefix(1).lowercased())\(period.dropFirst())"
  }

  /// The windows on offer, with the one a shelf opened its listing with (`HomeCatalog`).
  static func addedChoices(picked: Int?) -> [Int] {
    Set(AddedPeriod.allCases.map(\.days) + (picked.map { [$0] } ?? [])).sorted()
  }
}

/// The choices of an «Добавлено» picker, tagged with days.
struct AddedPeriodOptions: View {
  let picked: Int?

  var body: some View {
    Text("Added_Any").tag(Int?.none)
    ForEach(LibraryFilter.addedChoices(picked: picked), id: \.self) { days in
      Text(verbatim: LibraryFilter.addedPeriodTitle(days: days)).tag(Int?.some(days))
    }
  }
}

extension FilterBarDriver {
  var activeFilters: [ActiveFilter] { filter.activeFilters(genres: genres, countries: countries) }
  func remove(_ active: ActiveFilter) { update(active.remove) }
}

#if !os(tvOS)
/// The chips alone, for a row that has more in it.
struct ActiveFilterChips: View {
  let filters: [ActiveFilter]
  let onRemove: (ActiveFilter) -> Void

  var body: some View {
    ForEach(filters) { filter in
      Button { onRemove(filter) } label: {
        HStack(spacing: 6) {
          Text(verbatim: filter.title)
          Image(systemName: "xmark")
            .font(.caption.bold())
            .imageScale(.small)
        }
        .lineLimit(1)
        // As tall as the menus beside it (`LibraryFiltersBar`).
        .frame(maxHeight: .infinity)
      }
      .modifier(LibraryFilterGlassStyle(isProminent: false))
      .accessibilityLabel(Text(verbatim: String(format: "Filter_Remove %@".localized, filter.title)))
      .accessibilityIdentifier("piratic.active-filter.\(filter.id)")
    }
  }
}

extension View {
  /// The chips in a row of their own under the bar, while something narrows the listing.
  func activeFiltersBar<Catalog: FilterBarDriver>(_ catalog: Catalog, isShown: Bool = true) -> some View {
    modifier(ActiveFiltersBar(catalog: catalog, isShown: isShown))
  }
}

private struct ActiveFiltersBar<Catalog: FilterBarDriver>: ViewModifier {
  @ObservedObject var catalog: Catalog
  let isShown: Bool
#if !os(macOS)
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var width: CGFloat = 390
#endif

  func body(content: Content) -> some View {
    let filters = isShown ? catalog.activeFilters : []
    content
#if os(macOS)
      // As under the sources' tabs (`searchTabsBar`).
      .contentMargins(.top, filters.isEmpty ? 0 : LibraryFilterMetrics.spacing, for: .scrollContent)
#endif
      .safeAreaBar(edge: .top) {
        if !filters.isEmpty { row(filters) }
      }
#if os(iOS)
      .scrollEdgeEffectStyle(.soft, for: .top)
#endif
#if !os(macOS)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
#endif
  }

  private func row(_ filters: [ActiveFilter]) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: LibraryFilterMetrics.spacing) {
        ActiveFilterChips(filters: filters, onRemove: catalog.remove)
      }
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, LibraryFilterMetrics.verticalPadding)
#if os(macOS)
      .scenePadding(.horizontal)
#endif
    }
    // From the posters' own edge.
#if os(macOS)
    .scrollClipDisabled()
    .background(Color.Piratic.background)
#else
    .contentMargins(.horizontal, ShelfMetrics.posters(width: width, typeSize: typeSize).inset, for: .scrollContent)
#endif
    .accessibilityIdentifier("piratic.active-filters")
  }
}
#endif
