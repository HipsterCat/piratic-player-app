//
//  ReleaseDates.swift
//  Piratic
//
//  A film's release dates by country (Sasha, 2027-01-01: «по странам хочется да»), opened from
//  «Релиз» in «Подробности»: the viewer's own country first, then every date, by kind of release
//  or by country. One list of sections on every platform: the iPhone's sheet draws it as a
//  `Form`, like the age rating's; the others as `FormSection`s in the info popup.
//

import SwiftUI
import PiraticUI
import PiraticMetadata
import PiraticMedia

/// The dates cut into sections.
struct ReleaseDates {
  enum Grouping: String, CaseIterable {
    case kind, country

    var title: LocalizedStringKey {
      switch self {
      case .kind: "ReleaseDates_ByKind"
      case .country: "ReleaseDates_ByCountry"
      }
    }
  }

  struct Row: Identifiable {
    let id: Int
    let date: String
    let title: String
    let note: String?
  }

  struct Group: Identifiable {
    let id: String
    let title: String
    let rows: [Row]
  }

  let releases: [TitleRelease]

  var isEmpty: Bool { releases.isEmpty }

  /// The country of «Где смотреть»; for «Все страны» the device's.
  static func country(stored: String) -> String {
    guard stored == WhereToWatchPreferences.allCountries else { return stored }
    return WhereToWatchPreferences.near(for: stored) ?? WhereToWatchPreferences.defaultCountry
  }

  static var country: String { country(stored: WhereToWatchPreferences.country) }

  static func name(_ country: String) -> String {
    "\(WhereToWatchPreferences.flag(country)) \(WhereToWatchPreferences.countryName(country))"
  }

  /// One country's dates, each named by its kind.
  func rows(in country: String) -> [Row] {
    rows(releases.filter { $0.country == country }) { $0.kind.title }
  }

  func groups(by grouping: Grouping) -> [Group] {
    switch grouping {
    case .kind:
      let byKind = Dictionary(grouping: releases, by: \.kind)
      return TitleRelease.Kind.allCases.compactMap { kind in
        byKind[kind].map { Group(id: "kind-\(kind.rawValue)", title: kind.title, rows: rows($0) { Self.name($0.country) }) }
      }
    case .country:
      return Dictionary(grouping: releases, by: \.country)
        .map { (code: $0.key, name: WhereToWatchPreferences.countryName($0.key), releases: $0.value) }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        .map { Group(id: $0.code, title: Self.name($0.code), rows: rows($0.releases) { $0.kind.title }) }
    }
  }

#if DEBUG
  /// `-PIRATICOpenReleaseDates YES` (with `-PIRATICOpenTMDB movie/<id>:<year>:<name>`): the
  /// dates open by themselves, for screenshots.
  static func opensForScreenshot() async -> Bool {
    guard UserDefaults.standard.bool(forKey: "PIRATICOpenReleaseDates") else { return false }
    try? await Task.sleep(for: .seconds(2))
    return !Task.isCancelled
  }
#endif

  private func rows(_ releases: [TitleRelease], title: (TitleRelease) -> String) -> [Row] {
    releases.enumerated().map { index, release in
      Row(id: index, date: Self.day(release.date), title: title(release), note: release.note)
    }
  }

  /// «12 сент. 2026»: a column of dates, so the short month.
  private static func day(_ date: Date) -> String {
    date.formattedForDisplay(.dateTime.day().month(.abbreviated).year().locale(AppLanguage.lookupLocale))
  }
}

private extension TitleRelease.Kind {
  var title: String {
    switch self {
    case .premiere: "ReleaseKind_Premiere".localized
    case .limited: "ReleaseKind_Limited".localized
    case .theatrical: "ReleaseKind_Theatrical".localized
    case .digital: "ReleaseKind_Digital".localized
    case .physical: "ReleaseKind_Physical".localized
    case .tv: "ReleaseKind_TV".localized
    }
  }
}

// MARK: - Pieces

private struct ReleaseDateRow: View {
  let row: ReleaseDates.Row
  @Environment(\.dynamicTypeSize) private var typeSize
#if os(tvOS)
  @ScaledMetric(relativeTo: .caption) private var dateWidth: CGFloat = 260
#elseif os(macOS)
  @ScaledMetric(relativeTo: .body) private var dateWidth: CGFloat = 110
#else
  @ScaledMetric(relativeTo: .body) private var dateWidth: CGFloat = 122
#endif

  var body: some View {
    let isStacked = typeSize.isAccessibilitySize
    let layout = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                           : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
    layout {
      Text(verbatim: row.date)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .frame(width: isStacked ? nil : dateWidth, alignment: .leading)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: row.title)
          .foregroundStyle(.primary)
        if let note = row.note {
          Text(verbatim: note)
            .font(InfoPopupMetrics.captionFont)
            .foregroundStyle(.secondary)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .combine)
  }
}

private struct NoReleaseDate: View {
  var body: some View {
    Text("ReleaseDates_None")
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

#if !os(tvOS)
/// The viewer's country as the section's heading, switched here: the country of «Где смотреть»,
/// so the two never disagree.
private struct ReleaseCountryMenu: View {
  @Binding var stored: String

  var body: some View {
    let country = ReleaseDates.country(stored: stored)
    Menu {
      Picker(selection: Binding(get: { country }, set: { stored = $0 })) {
        ForEach(WhereToWatchPreferences.menuCountries(current: country, ip: IPCountryStore.shared.lookup.country)
          .filter { $0 != WhereToWatchPreferences.allCountries }, id: \.self) { code in
          Text(verbatim: ReleaseDates.name(code)).tag(code)
        }
      } label: {
        EmptyView()
      }
      .pickerStyle(.inline)
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: ReleaseDates.name(country))
        Image(systemName: "chevron.up.chevron.down")
          .imageScale(.small)
          .foregroundStyle(.secondary)
      }
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
  }
}

private struct ReleaseGroupingPicker: View {
  @Binding var grouping: ReleaseDates.Grouping

  var body: some View {
    Picker(selection: $grouping) {
      ForEach(ReleaseDates.Grouping.allCases, id: \.self) { Text($0.title).tag($0) }
    } label: {
      Text("MediaItem_ReleaseDates")
    }
    .pickerStyle(.segmented)
    .labelsHidden()
  }
}
#endif

// MARK: - Popup (iPad, Mac, Apple TV)

/// Apple TV has no switches in a popup: its dates stand by kind, each with its country, and
/// the country on top is the one from Settings.
struct ReleaseDatesPopupContent: View {
  let dates: ReleaseDates
  @AppStorage(WhereToWatchPreferences.countryKey) private var stored = WhereToWatchPreferences.defaultCountry
  @AppStorage("mediaItem.releaseDates.grouping") private var grouping = ReleaseDates.Grouping.kind

  var body: some View {
    let country = ReleaseDates.country(stored: stored)
    LazyVStack(alignment: .leading, spacing: FormSectionMetrics.sectionSpacing) {
      FormSection {
        let own = dates.rows(in: country)
        if own.isEmpty {
          NoReleaseDate().padding(.vertical, FormSectionMetrics.rowPadding)
        } else {
          rows(own)
        }
      } header: {
#if os(tvOS)
        Text(verbatim: ReleaseDates.name(country))
#else
        ReleaseCountryMenu(stored: $stored)
#endif
      }
#if !os(tvOS)
      ReleaseGroupingPicker(grouping: $grouping)
#endif
      ForEach(dates.groups(by: shownGrouping)) { group in
        FormSection {
          rows(group.rows)
        } header: {
          Text(verbatim: group.title)
        }
      }
    }
    .font(InfoPopupMetrics.rowFont)
  }

  private var shownGrouping: ReleaseDates.Grouping {
#if os(tvOS)
    .kind
#else
    grouping
#endif
  }

  private func rows(_ rows: [ReleaseDates.Row]) -> some View {
    ForEach(rows) { row in
      if row.id > 0 { FormSectionDivider() }
      ReleaseDateRow(row: row)
        .padding(.vertical, FormSectionMetrics.rowPadding)
    }
  }
}

// MARK: - Sheet (iPhone)

#if os(iOS)
struct ReleaseDatesSheet: View {
  let title: String
  let dates: ReleaseDates
  @AppStorage(WhereToWatchPreferences.countryKey) private var stored = WhereToWatchPreferences.defaultCountry
  @AppStorage("mediaItem.releaseDates.grouping") private var grouping = ReleaseDates.Grouping.kind
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        Section {
          let own = dates.rows(in: ReleaseDates.country(stored: stored))
          if own.isEmpty { NoReleaseDate() }
          ForEach(own) { ReleaseDateRow(row: $0) }
        } header: {
          ReleaseCountryMenu(stored: $stored)
        }
        Section {
          ReleaseGroupingPicker(grouping: $grouping)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        ForEach(dates.groups(by: grouping)) { group in
          Section {
            ForEach(group.rows) { ReleaseDateRow(row: $0) }
          } header: {
            Text(verbatim: group.title)
          }
        }
      }
      .formStyle(.grouped)
      .navigationTitle(Text(verbatim: title))
      .navigationSubtitle(Text("MediaItem_ReleaseDates"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
        }
      }
    }
    .presentationDetents([.medium, .large])
    // Half open, the light sheet's own glass turned grey over the dark page, and the grey text
    // on it was hard to read.
    .presentationBackground(Color(uiColor: .systemGroupedBackground))
  }
}
#endif

#if DEBUG
#Preview("Release dates") {
  func day(_ text: String) -> Date { (try? Date(text + "T12:00:00Z", strategy: .iso8601)) ?? Date() }
  return ScrollView {
    ReleaseDatesPopupContent(dates: ReleaseDates(releases: [
      TitleRelease(country: "CA", kind: .premiere, date: day("2026-09-12"), note: "Toronto International Film Festival"),
      TitleRelease(country: "FR", kind: .theatrical, date: day("2027-03-31")),
      TitleRelease(country: "TH", kind: .theatrical, date: day("2027-04-01")),
      TitleRelease(country: "US", kind: .theatrical, date: day("2027-04-02")),
    ]))
    .padding()
  }
  .formGroupedBackground()
}
#endif
