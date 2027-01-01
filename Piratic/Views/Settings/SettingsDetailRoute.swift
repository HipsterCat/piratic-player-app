//
//  SettingsDetailRoute.swift
//  Piratic
//

import CoreModels
import Foundation
import Integrations

#if !os(tvOS)
/// Nested Settings destinations pushed inside a category’s detail stack.
enum SettingsDetailRoute: Hashable {
  case devicesList
  case storage
  case sections
  /// Sidebar / Tabs › one page's sections: which show and in what order.
  case sectionList(SectionList)
  /// Not DEBUG-only on purpose: the launches worth reading a log for happen on a real
  /// Apple TV running a TestFlight build, with no Xcode attached.
  case networkLog
#if os(macOS)
  /// One request of the log, by Pulse's task id.
  case networkRequest(UUID)
#endif
  case diagnosticReports
  case diagnosticReport(URL)
  /// Every `FeatureFlag`, switchable — in TestFlight builds too, which is where a flag
  /// gets judged on a real screen.
  case featureFlags
  /// Settings › Integrations › one source.
  case integration(Integration)
  /// Settings › Integrations › one plugin added by its link.
  case addon(ProviderID)
  /// Settings › Integrations › Watch Tracking.
  case watchTracking
  /// Settings › Details › Items › one enrichment surface.
  case detailsItem(DetailsEnrichmentItem)
  /// Settings › Details › Info › Age rating badge (upper info strip prefs).
  case titleInfoStrip
  /// Playback › the ordered audio or subtitle languages.
  case languageList(PlaybackLanguageList.Kind)
  /// Downloads › the dubs and subtitles a download takes along.
  case downloadLanguages
  /// About › where the metadata comes from.
  case dataSources
#if !os(macOS)
  /// About › its texts; the Mac shows them in the info popup.
  case whatsNew
  case licenses
#endif
#if DEBUG
  case streamSurvey
  /// Opens the in-process UI lab (iOS). macOS uses `openWindow` instead.
  case uiLab(UILabChrome)
  case typeStyles
  case libraryLab
  case playerCases
#endif
}
#endif
