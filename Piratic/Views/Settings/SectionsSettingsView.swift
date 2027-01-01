//
//  SectionsSettingsView.swift
//  Piratic
//

import SwiftUI
import KinoPubBackend

#if !os(tvOS)

/// Toggle and reorder screen for `SectionVisibilityStore`. Persists immediately and updates
/// `TabsNavigationView` and `HomeCatalog` live.
struct SectionsSettingsView: View {
  var body: some View {
    Form {
      SectionsSettingsSections(showsTabs: true)
    }
    .formStyle(.grouped)
    .platformNavigationTitle(SettingsCategory.sidebarTitleKey)
  }
}

/// The sections of Settings › Sidebar (Mac, iPad) / Tabs (iPhone) under the places: the
/// tabs' order where there is no sidebar, Home's filters, Continue Watching, and the
/// sections of every page (`SectionList`).
struct SectionsSettingsSections: View {
  /// iPhone and visionOS: the tab bar's order. Where there is a sidebar its ticks are the
  /// places above, so the tabs' list would say the same twice.
  var showsTabs = true
  @ObservedObject private var store = SectionVisibilityStore.shared
  @ObservedObject private var lists = ServiceListStore.shared
  @EnvironmentObject private var authState: AuthState
#if os(macOS)
  /// The page whose sections the table shows.
  @State private var shownList = SectionList.movies
#endif
  @AppStorage(ContinueWatchingPreferences.weeksKey)
  private var continueWatchingWeeks = ContinueWatchingOrder.Rules.defaultWeeks
  @AppStorage(ContinueWatchingPreferences.includesBookmarksKey)
  private var continueWatchingBookmarks = true
  @AppStorage(FeatureFlag.homeBanner.defaultsKey)
  private var homeBanner = true
  @AppStorage(AnimeVisibility.key)
  private var hidesAnime = false
#if os(iOS) || os(visionOS)
  @AppStorage(PhoneSection.remembersKey)
  private var phoneSectionRemembers = false
#endif

  private var isGuest: Bool { authState.phase != .signedIn }

  var body: some View {
    Group {
#if !os(macOS)
      if showsTabs {
        Section {
          listLink(.tabs)
        } footer: {
          Text("Settings_Sections_TabsFooter")
        }
      }
#endif

      Section("Settings_Sections_HomeFilters") {
        Toggle("Settings_Sections_NoConcerts", isOn: $store.excludeConcertsOnHome)
        Toggle("Settings_Sections_HomeBanner", isOn: $homeBanner)
      }

      Section {
        Toggle("Settings_Sections_HideAnime", isOn: Binding(get: { hidesAnime }, set: { AnimeVisibility.set($0) }))
      } footer: {
        Text("Settings_Sections_HideAnimeFooter")
      }

#if os(iOS) || os(visionOS)
      if UIDevice.current.userInterfaceIdiom == .phone, FeatureFlags.phoneSectionMenuEnabled {
        Section {
          Toggle("Settings_Sections_RememberSection", isOn: $phoneSectionRemembers)
        } footer: {
          Text("Settings_Sections_RememberSectionFooter")
        }
      }
#endif

      Section {
        Picker("Settings_Sections_CWWeeks", selection: $continueWatchingWeeks) {
          ForEach(ContinueWatchingOrder.Rules.weekOptions, id: \.self) { weeks in
            Text(verbatim: "\(weeks)").tag(weeks)
          }
        }
        Toggle("Settings_Sections_CWBookmarks", isOn: $continueWatchingBookmarks)
      } header: {
        Text("Settings_Sections_CWHeader")
      } footer: {
        Text("Settings_Sections_CWFooter")
      }
      .onChange(of: continueWatchingWeeks) { _, weeks in ContinueWatchingPreferences.setWeeks(weeks) }
      .onChange(of: continueWatchingBookmarks) { _, isOn in ContinueWatchingPreferences.setIncludesBookmarks(isOn) }

      if !isGuest {
        Section {
          Picker("Service_Source", selection: $lists.replacesKinopub) {
            Text("Service_SourceKinopub").tag(false)
            Text("Service_SourceOthers").tag(true)
          }
        } footer: {
          Text("Service_SourceFooter")
        }
      }

      if isGuest {
        Section {
          Toggle("Service_DigitalOnly", isOn: $lists.digitalOnly)
        } footer: {
          Text("Service_DigitalOnlyFooter")
        }
      }

      pageListsSection

#if !os(macOS)
      Section {
        Button("Settings_Sections_Reset", role: .destructive, action: reset)
      }
#endif
    }
  }

#if os(macOS)
  /// One page's sections at a time, in the table System Settings has for such lists.
  @ViewBuilder
  private var pageListsSection: some View {
    let pages = SectionList.pages(isGuest: isGuest)
    let page = pages.contains(shownList) ? shownList : pages.first { $0.title == shownList.title } ?? pages[0]
    Section("Settings_List_Pages") {
      Picker("Settings_List_Page", selection: Binding(get: { page }, set: { shownList = $0 })) {
        ForEach(pages, id: \.self) { Text(verbatim: $0.title).tag($0) }
      }
    }
    Section {
      SectionListTable(list: page)
        .listRowInsets(EdgeInsets())
    } footer: {
      // System Settings: the pane's button under its last group, not a row of its own.
      SettingsGroupFooter {
        Text("Settings_List_Footer")
      } buttons: {
        Button("Settings_Sections_Reset", action: reset)
      }
    }
  }
#else
  /// A row per page; its sections are edited on their own page (`SectionListEditor`).
  private var pageListsSection: some View {
    Section("Settings_List_Pages") {
      ForEach(SectionList.pages(isGuest: isGuest), id: \.self) { listLink($0) }
    }
  }

  private func listLink(_ list: SectionList) -> some View {
    NavigationLink(value: SettingsDetailRoute.sectionList(list)) {
      LabeledContent {
        Text("Settings_List_Count \(list.shown.count) \(list.items.count)")
      } label: {
        Text(verbatim: list.title)
      }
    }
  }
#endif

  private func reset() {
    store.resetToDefaults()
    lists.resetToDefaults()
  }
}

#Preview {
  NavigationStack {
    SectionsSettingsView()
  }
}

#endif
