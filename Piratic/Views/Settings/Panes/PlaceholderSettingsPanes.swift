//
//  PlaceholderSettingsPanes.swift
//  Piratic
//
//  Settings panes for iOS, iPadOS, visionOS and macOS: Downloads, Appearance, Sidebar,
//  Notifications, Details, Sync and Network. (The file's name is from when most of them
//  were demos; none is any more — every row here saves and does something.)
//

import SwiftUI
import UserNotifications
import PiraticMedia
import PiraticLogging
import PiraticMetadata
import PiraticUI
import KinoPubBackend

#if !os(tvOS)

/// **Settings › Downloads** — the Apple TV app's Download Options and Podcasts' download
/// settings, and more (Sasha 2026-12-14: «функционала у нас больше чем у эппла»): the
/// quality for Wi‑Fi and cellular or a question each time, the languages a download
/// takes, cellular, automatic downloads, when watched ones go, a limit on the space, and
/// what is downloaded now.
struct DownloadsSettingsPane: View {
  @ObservedObject private var center = AppContext.shared.downloadsCenter
  @AppStorage(DownloadQuality.wifiKey) private var wifiQuality = DownloadQuality.best.rawValue
  @AppStorage(DownloadQuality.cellularKey) private var cellularQuality = DownloadQuality.fast.rawValue
  @AppStorage(DownloadAsk.qualityKey) private var asksQuality = false
  @AppStorage(CellularDownloadPolicy.key) private var cellularPolicy = CellularDownloadPolicy.always.rawValue
  @AppStorage(AutoContinueDownloads.enabledKey) private var autoContinue = false
  @AppStorage(NewEpisodesKeep.key) private var keepNew = NewEpisodesKeep.all.rawValue
  @AppStorage(AutoDownloads.wifiOnlyKey) private var autoWifiOnly = true
  @AppStorage(DownloadWhenSaving.key) private var downloadsWhenSaving = false
  @AppStorage(WatchedRemoval.key) private var removal = WatchedRemoval.current.rawValue
  @AppStorage(DownloadStorageLimit.key) private var limitGB = 0
  @AppStorage(DownloadLanguages.onlyBestKey) private var onlyBestTrack = true
  @State private var confirmsDeleteAll = false
  @State private var freeBytes: Int64 = 0

  var body: some View {
    Form {
      qualitySection
      tracksSection
#if os(iOS) || os(visionOS)
      cellularSection
#endif
      Section {
        Toggle("Simultaneous Downloads", isOn: $center.simultaneous)
      } footer: {
        Text("Off: one download at a time, the rest wait their turn.")
      }
      automaticSection
      storageSection
#if !os(macOS)
      Section {
        Button("DownloadsSettings_DeleteAll", role: .destructive) { confirmsDeleteAll = true }
          .disabled(center.downloaded.isEmpty && center.activities.isEmpty)
      }
#endif
    }
    .formStyle(.grouped)
    .task { freeBytes = DownloadSpace.availableBytes() }
    .confirmationDialog("DownloadsSettings_DeleteAllTitle", isPresented: $confirmsDeleteAll,
                        titleVisibility: .visible) {
      Button("DownloadsSettings_DeleteConfirm", role: .destructive) {
        center.deleteAll()
        freeBytes = DownloadSpace.availableBytes()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(deleteAllMessage)
    }
  }

  // MARK: Quality

  private var qualitySection: some View {
    Section {
#if os(iOS) || os(visionOS)
      qualityPicker("Wi‑Fi", selection: $wifiQuality)
      qualityPicker("DownloadsSettings_CellularQuality", selection: $cellularQuality)
#else
      qualityPicker("DownloadsSettings_Quality", selection: $wifiQuality)
#endif
      Toggle("DownloadsSettings_AskQuality", isOn: $asksQuality)
    } header: {
      Text("DownloadsSettings_QualityHeader")
    } footer: {
      Text("DownloadsSettings_QualityFooter")
    }
  }

  /// One dub, or all of them in the chosen languages.
  private var tracksSection: some View {
    Section {
      Picker("DownloadsSettings_Tracks", selection: $onlyBestTrack) {
        Text("DownloadsSettings_TracksBest").tag(true)
        Text("DownloadsSettings_TracksAll").tag(false)
      }
      .pickerStyle(.menu)
      if !onlyBestTrack {
        NavigationLink(value: SettingsDetailRoute.downloadLanguages) {
          LabeledContent("DownloadsSettings_Languages", value: languagesSummary)
        }
      }
    } footer: {
      Text(LocalizedStringKey(onlyBestTrack ? "DownloadsSettings_TracksBestFooter" : "DownloadsSettings_TracksAllFooter"))
    }
  }

  private func qualityPicker(_ title: LocalizedStringKey, selection: Binding<String>) -> some View {
    Picker(title, selection: selection) {
      ForEach(DownloadQuality.allCases) { quality in
#if os(macOS)
        Text(quality.title).tag(quality.rawValue)
#else
        VStack(alignment: .leading, spacing: 2) {
          Text(quality.title)
          Text(quality.detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .tag(quality.rawValue)
#endif
      }
    }
#if os(macOS)
    .pickerStyle(.menu)
#else
    .pickerStyle(.navigationLink)
#endif
  }

  /// «Русский, English» — the dubs a download takes; «+ все субтитры» is the default.
  private var languagesSummary: String {
    let names = DownloadLanguages.audio.prefix(3).map { LanguageNames.name(for: $0) }
    return names.isEmpty ? "—" : names.joined(separator: ", ")
  }

  // MARK: Cellular

#if os(iOS) || os(visionOS)
  private var cellularSection: some View {
    Section {
      Picker("DownloadsSettings_CellularDownloads", selection: $cellularPolicy) {
        ForEach(CellularDownloadPolicy.allCases) { policy in
          Text(policy.title).tag(policy.rawValue)
        }
      }
      .pickerStyle(.navigationLink)
    } footer: {
      Text("DownloadsSettings_CellularFooter")
    }
  }
#endif

  // MARK: Automatic

  private var automaticSection: some View {
    Section {
      Toggle("DownloadsSettings_AutoContinue", isOn: $autoContinue)
        .onChange(of: autoContinue) { _, on in
          AutomaticDownloadsTip.isOff = !on
          if on { AutoContinueDownloads.run(force: true) }
        }
      Picker("DownloadsSettings_KeepNew", selection: $keepNew) {
        ForEach(NewEpisodesKeep.allCases) { rule in
          Text(rule.title).tag(rule.rawValue)
        }
      }
#if os(macOS)
      .pickerStyle(.menu)
#else
      .pickerStyle(.navigationLink)
#endif
      .onChange(of: keepNew) { _, _ in DownloadsCleanup.trimNewEpisodes() }
      Toggle("DownloadsSettings_WhenSaving", isOn: $downloadsWhenSaving)
      Toggle("DownloadsSettings_AutoWifiOnly", isOn: $autoWifiOnly)
    } header: {
      Text("Downloads_AutoTipTitle")
    } footer: {
      Text("DownloadsSettings_AutoFooter")
    }
  }

  // MARK: Storage

  private var storageSection: some View {
    Section {
      Picker("DownloadsSettings_RemoveWatched", selection: $removal) {
        ForEach(WatchedRemoval.allCases) { option in
          Text(option.title).tag(option.rawValue)
        }
      }
      .pickerStyle(.menu)
      .onChange(of: removal) { _, raw in
        // The old switch follows, for anything still reading it.
        UserDefaults.standard.set(raw != WatchedRemoval.never.rawValue, forKey: DownloadsCleanup.enabledKey)
        RemoveWatchedDownloadsTip.isOff = raw == WatchedRemoval.never.rawValue
        DownloadsCleanup.sweep()
      }
      Picker("DownloadsSettings_Limit", selection: $limitGB) {
        ForEach(DownloadStorageLimit.choices, id: \.self) { gigabytes in
          if gigabytes == 0 {
            Text("DownloadsSettings_NoLimit").tag(0)
          } else {
            Text(ByteCountFormatter.string(fromByteCount: Int64(gigabytes) * 1_000_000_000, countStyle: .file))
              .tag(gigabytes)
          }
        }
      }
      .pickerStyle(.menu)
      LabeledContent("DownloadsSettings_Used", value: usedSummary)
      LabeledContent("DownloadsSettings_Free", value: StorageByteFormat.string(max(0, freeBytes)))
    } header: {
      Text("DownloadsSettings_StorageHeader")
    } footer: {
#if os(macOS)
      SettingsGroupFooter {
        Text("DownloadsSettings_StorageFooter")
      } buttons: {
        Button("DownloadsSettings_DeleteAll", role: .destructive) { confirmsDeleteAll = true }
          .disabled(center.downloaded.isEmpty && center.activities.isEmpty)
      }
#else
      Text("DownloadsSettings_StorageFooter")
#endif
    }
  }

  /// «12 · 8,4 ГБ».
  private var usedSummary: String {
    "\(center.downloaded.count) · \(StorageByteFormat.string(center.downloadedBytes))"
  }

  private var deleteAllMessage: String {
    String(format: "DownloadsSettings_DeleteAllMessage".localized,
           center.downloaded.count, StorageByteFormat.string(center.downloadedBytes))
  }
}

/// **Settings › Downloads › Languages** — the Apple TV app's: the dubs a download takes
/// (each one adds to its size; playback's languages until changed), and subtitles —
/// every language, or the chosen ones beside the dubs' own.
struct DownloadLanguagesView: View {
  @AppStorage(DownloadLanguages.allSubtitlesKey) private var allSubtitles = true
  @State private var audio: [String] = []
  @State private var subtitles: [String] = []
  @State private var audioIsCustom = false
  @State private var subtitlesAreCustom = false

  var body: some View {
    Form {
      Section {
        rows(audio, kind: .downloadAudio)
#if !os(macOS)
        addMenu(.downloadAudio)
        if audioIsCustom { resetButton(.downloadAudio) }
#endif
      } header: {
        Text("DownloadLanguages_Audio")
      } footer: {
#if os(macOS)
        SettingsGroupFooter {
          Text(LocalizedStringKey(audioIsCustom ? "DownloadLanguages_AudioFooterCustom" : "DownloadLanguages_AudioFooter"))
        } buttons: {
          if audioIsCustom { resetButton(.downloadAudio) }
          addMenu(.downloadAudio)
        }
#else
        Text(LocalizedStringKey(audioIsCustom ? "DownloadLanguages_AudioFooterCustom" : "DownloadLanguages_AudioFooter"))
#endif
      }
      Section {
        Toggle("DownloadLanguages_AllSubtitles", isOn: $allSubtitles)
      } header: {
        Text("DownloadLanguages_Subtitles")
      } footer: {
        Text(LocalizedStringKey(allSubtitles ? "DownloadLanguages_AllSubtitlesFooter" : "DownloadLanguages_SomeSubtitlesFooter"))
      }
      if !allSubtitles {
        Section {
          rows(subtitles, kind: .downloadSubtitles)
#if !os(macOS)
          addMenu(.downloadSubtitles)
#endif
        } footer: {
#if os(macOS)
          SettingsGroupFooter {
            EmptyView()
          } buttons: {
            if subtitlesAreCustom { resetButton(.downloadSubtitles) }
            addMenu(.downloadSubtitles)
          }
#else
          if subtitlesAreCustom { resetButton(.downloadSubtitles) }
#endif
        }
      }
    }
    .formStyle(.grouped)
#if os(iOS) || os(visionOS)
    .toolbar { EditButton() }
#endif
    .onAppear(perform: reload)
  }

  private func rows(_ codes: [String], kind: PlaybackLanguageList.Kind) -> some View {
    ForEach(codes, id: \.self) { code in
      Text(LanguageNames.name(for: code))
        .contextMenu {
          Button("Move Up") { PlaybackLanguageList.move(code, in: kind, by: -1); reload() }
            .disabled(code == codes.first)
          Button("Move Down") { PlaybackLanguageList.move(code, in: kind, by: 1); reload() }
            .disabled(code == codes.last)
          Button("Remove", role: .destructive) { PlaybackLanguageList.remove(code, from: kind); reload() }
            .disabled(codes.count == 1)
        }
    }
    .onMove { from, to in
      var list = codes
      list.move(fromOffsets: from, toOffset: to)
      PlaybackLanguageList.set(kind, list)
      reload()
    }
    .onDelete { offsets in
      let kept = codes.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
      guard !kept.isEmpty else { return }
      PlaybackLanguageList.set(kind, kept)
      reload()
    }
  }

  private func addMenu(_ kind: PlaybackLanguageList.Kind) -> some View {
    Menu("Add Language…") {
      ForEach(PlaybackLanguageList.addable(to: kind), id: \.self) { code in
        Button(LanguageNames.name(for: code)) { PlaybackLanguageList.add(code, to: kind); reload() }
      }
    }
  }

  private func resetButton(_ kind: PlaybackLanguageList.Kind) -> some View {
    Button("DownloadLanguages_Reset") { PlaybackLanguageList.reset(kind); reload() }
  }

  private func reload() {
    audio = PlaybackLanguageList.languages(.downloadAudio)
    subtitles = PlaybackLanguageList.languages(.downloadSubtitles)
    audioIsCustom = PlaybackLanguageList.isCustom(.downloadAudio)
    subtitlesAreCustom = PlaybackLanguageList.isCustom(.downloadSubtitles)
  }
}

struct AppearanceSettingsPane: View {
  @AppStorage(AppearancePreference.storageKey)
  private var appearanceRaw = AppearancePreference.system.rawValue
  @AppStorage(TitlePageBackdropPreference.storageKey)
  private var blurredTitleBackdrop = TitlePageBackdropPreference.isBlurred
  @AppStorage(ArtworkColorBackdropPreference.storageKey)
  private var colorBackdrop = ArtworkColorBackdropPreference.isOn
  @AppStorage(MediaCardDisplayPreferences.capabilityPlacementKey)
  private var capabilityPlacement = MediaCardDisplayPreferences.defaultCapabilityPlacement.rawValue
  @AppStorage(MediaCardDisplayPreferences.show4KKey)
  private var show4K = MediaCardDisplayPreferences.defaultShow4K
  @AppStorage(MediaCardDisplayPreferences.showHDRKey)
  private var showHDR = MediaCardDisplayPreferences.defaultShowHDR
  @AppStorage(MediaCardDisplayPreferences.showHDKey)
  private var showHD = MediaCardDisplayPreferences.defaultShowHD
  @AppStorage(MediaCardDisplayPreferences.show3DKey)
  private var show3D = MediaCardDisplayPreferences.defaultShow3D
  @AppStorage(MediaCardDisplayPreferences.showCCKey)
  private var showCC = MediaCardDisplayPreferences.defaultShowCC
  @AppStorage(MediaCardDisplayPreferences.editorialPlacementKey)
  private var editorialPlacement = MediaCardDisplayPreferences.defaultEditorialPlacement.rawValue
  @AppStorage(MediaCardDisplayPreferences.showTitleKey)
  private var showTitle = MediaCardDisplayPreferences.defaultShowTitle
  @AppStorage(MediaCardDisplayPreferences.showOriginalTitleKey)
  private var showOriginalTitle = MediaCardDisplayPreferences.defaultShowOriginalTitle
  @AppStorage(MediaCardDisplayPreferences.railStyleKey)
  private var railStyle = MediaCardDisplayPreferences.defaultRailStyle.rawValue
  @AppStorage(MediaCardDisplayPreferences.episodeStyleKey)
  private var episodeStyle = MediaCardDisplayPreferences.defaultEpisodeStyle.rawValue
  @AppStorage(MediaCardDisplayPreferences.showYearKey)
  private var showYear = MediaCardDisplayPreferences.defaultShowYear
  @AppStorage(MediaCardDisplayPreferences.showDurationKey)
  private var showDuration = MediaCardDisplayPreferences.defaultShowDuration
  @AppStorage(MediaCardDisplayPreferences.showGenreKey)
  private var showGenre = MediaCardDisplayPreferences.defaultShowGenre
  @AppStorage(MediaCardDisplayPreferences.showCountryKey)
  private var showCountry = MediaCardDisplayPreferences.defaultShowCountry
  @AppStorage(MediaCardDisplayPreferences.showBookmarkSymbolKey)
  private var showBookmarkSymbol = MediaCardDisplayPreferences.defaultShowBookmarkSymbol
  @AppStorage(MediaCardDisplayPreferences.progressVisibilityKey)
  private var progressVisibility = MediaCardDisplayPreferences.defaultProgressVisibility.rawValue
  @AppStorage(MediaCardDisplayPreferences.watchedStyleKey)
  private var watchedStyle = MediaCardDisplayPreferences.defaultWatchedStyle.rawValue
  /// Read so the picker refreshes when the key is written. The selection itself
  /// goes through `coverLanguage`, which keeps an unset value following the app language.
  @AppStorage(CoverArtworkPreferences.languageKey) private var coverLanguageToken = ""

  private var coverLanguage: Binding<String> {
    Binding(
      get: { CoverArtworkPreferences.language.rawValue },
      set: { raw in
        guard let language = CoverArtworkLanguage(rawValue: raw) else { return }
        CoverArtworkPreferences.set(language)
      }
    )
  }

#if !os(tvOS)
  private var appearance: Binding<AppearancePreference> {
    Binding(
      get: { AppearancePreference(rawValue: appearanceRaw) ?? .system },
      set: { appearanceRaw = $0.rawValue }
    )
  }
#endif

  private var titlePageBackground: Binding<TitlePageBackgroundStyle> {
    Binding(
      get: { TitlePageBackgroundStyle(blurred: blurredTitleBackdrop, colors: colorBackdrop) },
      set: { style in
        blurredTitleBackdrop = style != .none
        colorBackdrop = style == .colors
      }
    )
  }

  var body: some View {
    let _ = coverLanguageToken
    Form {
      Section {
#if os(tvOS)
        Picker("Theme", selection: $appearanceRaw) {
          ForEach(AppearancePreference.allCases) { preference in
            Text(preference.titleKey).tag(preference.rawValue)
          }
        }
        .pickerStyle(.menu)
#else
        ThumbnailPicker("Theme", options: AppearancePreference.allCases, selection: appearance) {
          Text($0.titleKey)
        } thumbnail: {
          AppearanceThumbnail($0.preferredColorScheme.map { [$0] } ?? [.light, .dark])
        }
#endif
      }

#if !os(tvOS)
      // One choice, two stored switches: the colour mesh replaces the blur, so it only
      // means something with the blur on (Sasha, 2026-12-04: «выглядели как одно»).
      Section {
        Picker("Title page background", selection: titlePageBackground) {
          ForEach(TitlePageBackgroundStyle.allCases) { style in
            Text(style.titleKey).tag(style)
          }
        }
        .pickerStyle(.menu)
      } footer: {
        Text("Settings_Tip_TitlePageBackground")
      }
#endif

      Section {
        Picker("Covers and images", selection: coverLanguage) {
          ForEach(CoverArtworkLanguage.allCases) { language in
            Text(LocalizedStringKey(language.titleKey)).tag(language.rawValue)
          }
        }
      } footer: {
        Text("Settings_Tip_Covers")
      }

      // Its own page, with a live sample: the title page's scores and the covers' together.
      Section {
        NavigationLink("Ratings", value: SettingsDetailRoute.detailsItem(.ratings))
      }

      Section {
        Picker("Quality badges", selection: $capabilityPlacement) {
          // Never beside the title (Sasha, 2026-12-07).
          ForEach([MediaCardChromePlacement.onArtwork, .hidden]) { placement in
            Text(LocalizedStringKey(placement.titleKey)).tag(placement.rawValue)
          }
        }
        Toggle("4K", isOn: $show4K)
        Toggle("HDR", isOn: $showHDR)
        Toggle("HD", isOn: $showHD)
        Toggle("3D", isOn: $show3D)
        Toggle("CC", isOn: $showCC)
        Picker("Unwatched episode count", selection: $editorialPlacement) {
          ForEach(MediaCardChromePlacement.allCases) { placement in
            Text(LocalizedStringKey(placement.titleKey)).tag(placement.rawValue)
          }
        }
        Toggle("Bookmark on artwork", isOn: $showBookmarkSymbol)
      } header: {
        Text("Badges")
      } footer: {
        Text("Unwatched episode count is for subscribed series only — on the poster or under the title like on Apple TV. Bookmark sits top-trailing, right of the quality chips.")
      }

      Section {
        MediaCardStylePreview(style: MediaCardRailStyle(rawValue: railStyle) ?? .posters)
        Picker("Rails", selection: $railStyle.animation(.smooth)) {
          ForEach(MediaCardRailStyle.allCases) { style in
            Text(LocalizedStringKey(style.titleKey)).tag(style.rawValue)
          }
        }
        .pickerStyle(.segmented)
        Toggle("Card title", isOn: $showTitle)
        Toggle("Original title", isOn: $showOriginalTitle)
        Toggle("Year", isOn: $showYear)
        Toggle("Genre", isOn: $showGenre)
        Toggle("Country", isOn: $showCountry)
      } header: {
        Text("Posters and cards")
      } footer: {
        Text("Horizontal rails show each title’s wide cover in the cover language. Continue Watching is always horizontal and never shows the original title.")
      }

#if !os(tvOS)
      Section {
        EpisodeCardStylePreview(style: EpisodeCardStyle(rawValue: episodeStyle) ?? .regular)
        Picker("EpisodeCardStyle", selection: $episodeStyle.animation(.smooth)) {
          ForEach(EpisodeCardStyle.allCases) { style in
            Text(LocalizedStringKey(style.titleKey)).tag(style.rawValue)
          }
        }
        .pickerStyle(.segmented)
      } header: {
        Text("EpisodeCardStyle.header")
      } footer: {
        Text("EpisodeCardStyle.footer")
      }
#endif

      Section {
        Toggle("Duration chip", isOn: $showDuration)
        Picker("Progress bar", selection: $progressVisibility) {
          ForEach(MediaCardProgressVisibility.allCases) { visibility in
            Text(LocalizedStringKey(visibility.titleKey)).tag(visibility.rawValue)
          }
        }
        Picker("Watched", selection: $watchedStyle) {
          ForEach(MediaCardWatchedStyle.allCases) { style in
            Text(LocalizedStringKey(style.titleKey)).tag(style.rawValue)
          }
        }
      } header: {
        Text("Landscape cards")
      } footer: {
        Text("Duration chip pins bottom-leading. New-episode counts (+N) render as a caption label, not a title chip. Watched dim/checkmark is for vertical posters.")
      }

    }
    .formStyle(.grouped)
  }
}

/// The Appearance › cards preview, as Apple's settings show what a switch changes: real
/// titles already on Home, drawn by the rails' own `MediaCardView`, in the chosen rail
/// view. The card reads the same settings snapshot, so every switch shows here at once.
struct MediaCardStylePreview: View {
  let style: MediaCardRailStyle
  @State private var samples: [MediaCard] = []
  @State private var width: CGFloat = 0

  /// Cards across: a rail's proportions, not a fixed size — three posters or two covers.
  private var columns: Int { style == .wide ? 2 : 3 }
  private let spacing: CGFloat = 12

  private var cardWidth: CGFloat {
    guard width > 0 else { return 0 }
    return (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
  }

  var body: some View {
    HStack(alignment: .top, spacing: spacing) {
      ForEach(samples.prefix(columns)) { card in
        MediaCardView(card: style == .wide ? card.asWideTitleCard() : card)
          .frame(width: cardWidth > 0 ? cardWidth : nil)
      }
    }
    .frame(maxWidth: .infinity, alignment: .center)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .padding(.vertical, 8)
    .allowsHitTesting(false)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("Preview"))
    .onAppear { if samples.isEmpty { samples = Self.pickSamples() } }
  }

  /// Titles from the rails in memory with something to show in every caption line —
  /// an original title, a year, a genre, a score — newest first so the shot is familiar.
  @MainActor
  static func pickSamples() -> [MediaCard] {
    var seen = Set<Int>()
    let candidates = AppContext.shared.contentStore.allCards.filter { card in
      !card.isLandscape && !card.opensCollection && card.itemID > 0
        && card.posterURL.contains("/item/") && card.year != nil && !card.genres.isEmpty
        && seen.insert(card.itemID).inserted
    }
    func richness(_ card: MediaCard) -> Int {
      var score = 0
      if let subtitle = card.subtitle, !subtitle.isEmpty, subtitle != card.title { score += 2 }
      if card.rating != nil { score += 1 }
      return score
    }
    let picked = candidates.sorted {
      (richness($0), $0.year ?? 0, $0.itemID) > (richness($1), $1.year ?? 0, $1.itemID)
    }
    if picked.count >= 3 { return Array(picked.prefix(3)) }
    let fallback = (0..<3).map { index in
      MediaCard(id: -100 - index, posterURL: "", title: String(localized: "Card title"),
                subtitle: "Original Title", year: 2026)
    }
    return Array((picked + fallback).prefix(3))
  }
}

#if !os(tvOS)
/// The Appearance › Episode cards preview: the start of a season's rail in the chosen
/// view, on the rail's own proportions, with pictures of series already on Home.
struct EpisodeCardStylePreview: View {
  let style: EpisodeCardStyle
  @State private var pictures: [String] = []
  @State private var width: CGFloat = 0

  static let cardCount = 4

  /// Short of the row, so the next card is cut at its edge in either view.
  private var gridWidth: CGFloat { max(width - 48, 1) }

  private var metrics: ShelfMetrics {
    let base = ShelfMetrics(inset: 0, gutter: 12, columns: width < 480 ? 2 : 3)
    return style == .large ? base.enlarged(in: gridWidth) : base
  }

  var body: some View {
    // One stack, so a grouped form makes one row of it.
    VStack(spacing: 0) {
      // The row's own width, whatever the cards ask for: the last one is cut like a rail's.
      Color.clear
        .frame(maxWidth: .infinity)
        .frame(height: 0)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
      if width > 0 {
        HStack(alignment: .top, spacing: metrics.gutter) {
          ForEach(0..<Self.cardCount, id: \.self) { index in
            MediaCardView(card: card(index))
              .frame(width: metrics.cardWidth(in: gridWidth))
          }
        }
        .frame(width: width, alignment: .leading)
        .clipped()
        .padding(.vertical, 8)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Preview"))
        .onAppear { if pictures.isEmpty { pictures = Self.pickPictures() } }
      }
    }
  }

  private func card(_ index: Int) -> MediaCard {
    let name = String(localized: "EpisodeCardStyle.sampleName")
    let picture = pictures.indices.contains(index) ? pictures[index] : ""
    let date = SeasonsRailView.absoluteAirDate(Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 604_800))
    var card = MediaCard(id: -200 - index, posterURL: picture,
                         title: EpisodeText(season: nil, number: index + 1, name: name).listItem(),
                         landscapeImageURL: picture, overlayLabel: date, isSeries: true)
    if style == .large {
      card.episodeCaption = EpisodeCardCaption(
        number: index + 1, name: name,
        summary: .text(String(localized: "EpisodeCardStyle.sampleSummary")),
        score: [8.4, 7.9, 8.8, 8.1][index], durationSeconds: 45 * 60, date: date)
    }
    return card
  }

  @MainActor
  static func pickPictures() -> [String] {
    pictures(from: AppContext.shared.contentStore.allCards)
  }

  /// The first series with a wide picture, each once. A loop, not a lazy chain: a
  /// lazy filter runs its closure again on every pass, and one that remembers what it has
  /// seen then loses its own finds and traps.
  static func pictures(from cards: some Sequence<MediaCard>) -> [String] {
    var seen = Set<Int>()
    var pictures: [String] = []
    for card in cards where card.isSeries && !card.opensCollection {
      guard let url = card.backdropURL ?? card.landscapeImageURL, !url.isEmpty,
            seen.insert(card.itemID).inserted else { continue }
      pictures.append(url)
      if pictures.count == cardCount { break }
    }
    return pictures
  }
}
#endif

/// Finder's Settings › Sidebar: a tick per place, the same value the sidebar's own Edit
/// writes (`SectionVisibilityStore`). On the Mac what
/// cannot be hidden is listed with a dimmed tick (Sasha, 2026-12-26). On iPhone, which has no sidebar, the tabs. Then the
/// Home, Movies and Series sections, which are what those places open on.
struct SidebarSettingsPane: View {
  @ObservedObject private var store = SectionVisibilityStore.shared
  @EnvironmentObject private var authState: AuthState
#if os(iOS) || os(visionOS)
  /// An iPad at compact width (Split View, Slide Over) has the phone's tab bar.
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

  /// The tab bar's order, wherever the tab bar is the shell.
  private var showsTabs: Bool {
#if os(iOS) || os(visionOS)
    !SettingsCategory.hasSidebar || horizontalSizeClass == .compact
#else
    false
#endif
  }

  var body: some View {
    Form {
      if SettingsCategory.hasSidebar {
#if os(macOS)
        // In the sidebar's own order.
        Section { alwaysShownRow("Home".localized, systemImage: HomeGlyph.outline) }
        placesSection(.library, header: "Library")
        placesSection(.browse, header: "Catalog")
        placesSection(.services, header: "SidebarServices")
#else
        placesSection(.services, header: "SidebarServices")
        placesSection(.browse, header: "Catalog")
        placesSection(.library, header: "Library")
#endif
      } else {
        // iPhone has no sidebar to edit: the services its «Главная ⌄» menu lists.
        placesSection(.services, header: "SidebarServices")
      }
      SectionsSettingsSections(showsTabs: showsTabs)
    }
    .formStyle(.grouped)
  }

  /// Where there is a sidebar the services are dragged in it.
  private func movesServices(_ group: SidebarPlace.Group) -> Bool {
    group == .services && !SettingsCategory.hasSidebar
  }

  private func moveServices(from source: IndexSet, to destination: Int) {
    var ids = store.orderedServices.map(\.rawValue)
    ids.move(fromOffsets: source, toOffset: destination)
    store.setServiceOrder(shown: ids)
  }

  @ViewBuilder
  private func placeIcon(_ place: SidebarPlace) -> some View {
    if let service = place.service {
      service.mark
    } else {
      Image(glyph: place.systemImage).foregroundStyle(.tint)
    }
  }

#if os(macOS)
  /// A row the sidebar always has: its tick is on and dimmed.
  private func alwaysShownRow(_ title: String, systemImage: String) -> some View {
    Toggle(isOn: .constant(true)) {
      Label {
        Text(verbatim: title)
      } icon: {
        // Grey with its name and tick, not the tint of a row that can be switched.
        Image(glyph: systemImage).foregroundStyle(.primary)
          .frame(width: SettingsLeadingIcon.width, alignment: .center)
      }
    }
    .toggleStyle(.checkbox)
    .disabled(true)
  }
#endif

  private func placesSection(_ group: SidebarPlace.Group, header: LocalizedStringKey) -> some View {
    let move: ((IndexSet, Int) -> Void)? = movesServices(group) ? { moveServices(from: $0, to: $1) } : nil
    return Section {
      ForEach(store.orderedPlaces(in: group)) { place in
        Toggle(isOn: Binding(
          get: { store.isSidebarPlaceVisible(place, withoutSource: authState.phase != .signedIn) },
          set: { store.setSidebarPlaceVisible($0, place) }
        )) {
          Label {
            Text(verbatim: place.title)
          } icon: {
            // One column for every glyph, so the names line up.
            placeIcon(place)
            .frame(width: SettingsLeadingIcon.width, alignment: .center)
          }
        }
#if os(macOS)
        .toggleStyle(.checkbox)
#endif
#if os(macOS)
        // The bookmark folders come after «Недосмотрено» in the sidebar; one row for them all.
        if place == .unfinished {
          alwaysShownRow("Bookmarks".localized, systemImage: "bookmark")
        }
#endif
      }
      .onMove(perform: move)
    } header: {
      Text(header)
    }
  }
}

struct NotificationsSettingsPane: View {
  @Environment(\.appContext) private var appContext
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase
  @State private var soap4me = Soap4meAccount.shared
  @State private var permission = NotificationPermission.shared
  /// The system's settings read can go unanswered (fresh simulator); after a moment the
  /// section shows the not-asked state, whose button works without that read.
  @State private var permissionReadTimedOut = false
  @AppStorage(AppIconBadgePreferences.enabledKey)
  private var badgeEnabled = AppIconBadgePreferences.enabledByDefault
  @AppStorage(AppIconBadgePreferences.modeKey)
  private var badgeMode = AppIconBadgePreferences.Mode.unwatchedEpisodes.rawValue
  @AppStorage(NewEpisodesNotifier.enabledKey) private var newEpisodes = true

  var body: some View {
    Form {
      permissionSection
#if !os(tvOS)
      Section {
        Toggle("New Episodes and Seasons", isOn: $newEpisodes)
          .onChange(of: newEpisodes) { _, isOn in
            guard isOn else { return }
            Task { await permission.request() }
          }
      } footer: {
        Text("NewEpisodes_SettingsFooter")
      }
#endif
      if soap4me.isSignedIn {
        Section {
          Toggle("Source_Soap4me_FollowToggle", isOn: Binding(
            get: { soap4me.session?.syncFollows == true },
            set: { soap4me.setFollowSync($0) }
          ))
        } footer: {
          Text("Source_Soap4me_FollowMessage")
        }
      }
      Section {
        Toggle("App Icon Badge", isOn: $badgeEnabled)
          .onChange(of: badgeEnabled) { _, isOn in
            Task {
              if isOn { await permission.request() }
              await refreshAppIconBadge()
            }
          }
        Picker("Display the number of", selection: $badgeMode) {
          ForEach(AppIconBadgePreferences.Mode.allCases) { mode in
            Text(LocalizedStringKey(mode.titleKey)).tag(mode.rawValue)
          }
        }
        .disabled(!badgeEnabled)
        .onChange(of: badgeMode) { _, _ in
          Task { await refreshAppIconBadge() }
        }
      } footer: {
#if os(macOS)
        Text("AppIconBadge_FooterMac")
#else
        Text("Home Screen icon only. The Watchlist tab keeps its own count.")
#endif
      }
    }
    .formStyle(.grouped)
    // Read on open and again on return from system Settings, where it may have changed.
    .task(id: scenePhase) {
      guard scenePhase == .active else { return }
      await permission.refresh()
    }
    .task {
      try? await Task.sleep(for: .seconds(1.5))
      permissionReadTimedOut = true
    }
  }

  /// What the system allows: ask here when never asked, else a way to system Settings
  /// (HIG: the app cannot ask twice; a denied person changes it there).
  @ViewBuilder
  private var permissionSection: some View {
    if let status = permission.status ?? (permissionReadTimedOut ? .notDetermined : nil) {
      Section {
        LabeledContent("Notifications_Permission") {
          Text(LocalizedStringKey(Self.statusKey(status)))
            .contentTransition(.opacity)
        }
#if !os(macOS)
        permissionButton(status)
#endif
      } footer: {
#if os(macOS)
        // A Mac button stands under the group, trailing, never inside a row's box (Sasha 2026-12-05).
        SettingsGroupFooter {
          permissionFooterText(status)
        } buttons: {
          permissionButton(status)
        }
#else
        permissionFooterText(status)
#endif
      }
      .animation(.default, value: status)
    }
  }

  @ViewBuilder
  private func permissionButton(_ status: UNAuthorizationStatus) -> some View {
    if status == .notDetermined {
      Button("Notifications_Allow") {
        Task { await permission.request() }
      }
    } else if let url = NotificationPermission.systemSettingsURL {
      Button(status == .denied ? "Notifications_TurnOnInSettings" : "Notifications_OpenSettings") {
        openURL(url)
      }
    }
  }

  @ViewBuilder
  private func permissionFooterText(_ status: UNAuthorizationStatus) -> some View {
    if status == .denied {
      Text("Notifications_DeniedFooter")
    } else if status == .notDetermined {
#if os(tvOS)
      Text("Notifications_NotAskedFooterTV")
#else
      Text("Notifications_NotAskedFooter")
#endif
    }
  }

  private static func statusKey(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized: return "Notifications_StatusAllowed"
    case .provisional: return "Notifications_StatusQuiet"
    case .denied: return "Notifications_StatusOff"
    default: return "Notifications_StatusNotAsked"
    }
  }

  private func refreshAppIconBadge() async {
    // At once from the list already here; without one, after it is fetched.
    AppIconBadgeController.refresh()
    guard badgeEnabled else { return }
    _ = try? await WatchingListCache.shared.serials(subscribedOnly: true, using: appContext.contentService)
    AppIconBadgeController.refresh()
  }
}

struct DetailsSettingsPane: View {
  @AppStorage(DetailsEnrichmentPreferences.metadataFetchingKey)
  private var metadataFetching = true
  @AppStorage(DetailsEnrichmentPreferences.paneKey)
  private var paneRaw = DetailsEnrichmentPreferences.Pane.items.rawValue
  @AppStorage(MediaItemDisplayPreferences.showAgeRatingBadgeKey)
  private var showAgeRatingBadge = true
  @AppStorage(DetailsEnrichmentPreferences.hideDescriptionsKey)
  private var hideDescriptions = false
  @AppStorage(DetailsEnrichmentPreferences.hideTitlesKey)
  private var hideTitles = false
  @AppStorage(DetailsEnrichmentPreferences.blurPreviewsKey)
  private var blurPreviews = false

  private var pane: Binding<DetailsEnrichmentPreferences.Pane> {
    Binding(
      get: { DetailsEnrichmentPreferences.Pane(rawValue: paneRaw) ?? .items },
      set: { paneRaw = $0.rawValue }
    )
  }

  var body: some View {
    // One Form = one scroll view. The segmented control is a clear row inside it
    // (Trackpad-style, full width between sections). Two Forms in a VStack split the
    // page into two scroll areas; sizing them to fit grew the content-sized Settings
    // window past the screen (c155187e, reverted).
    Form {
      Section {
        Toggle("Metadata Fetching", isOn: $metadataFetching)
      } footer: {
        Text("Off stops outside metadata on title pages. kino.pub data still loads.")
      }

      Section {
        Picker("Details", selection: pane) {
          ForEach(DetailsEnrichmentPreferences.Pane.allCases) { value in
            Text(LocalizedStringKey(value.titleKey)).tag(value)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(!metadataFetching)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
      }

      if pane.wrappedValue == .items {
        Section {
          ForEach(DetailsEnrichmentItem.imageItems) { item in
            DetailsEnrichmentItemRow(item: item, masterEnabled: metadataFetching)
          }
        } header: {
          Text("Images")
        }

        Section {
          ForEach(DetailsEnrichmentItem.infoItems) { item in
            DetailsEnrichmentItemRow(item: item, masterEnabled: metadataFetching)
          }

          NavigationLink(value: SettingsDetailRoute.titleInfoStrip) {
            HStack(spacing: 10) {
              SettingsLeadingIcon(systemImage: "checkmark.seal.fill")
              Text("Age rating badge")
              Spacer(minLength: 8)
              Text(showAgeRatingBadge ? "On" : "Off")
                .foregroundStyle(.secondary)
            }
          }
          .disabled(!metadataFetching)
        } header: {
          Text("Info")
        }
      } else {
        Section {
          ForEach(DetailsEnrichmentSource.rows) { integration in
            NavigationLink(value: SettingsDetailRoute.integration(integration)) {
              HStack(spacing: 10) {
                IntegrationIconView(integration: integration)
                  .frame(width: SettingsLeadingIcon.width, alignment: .center)
                Text(verbatim: integration.name)
                Spacer(minLength: 8)
              }
            }
            .disabled(!metadataFetching)
          }
        } footer: {
          Text("Opens the same pages as Integrations — keys, proxy, data and playback.")
        }
      }

      Section {
        Toggle("Hide descriptions", isOn: $hideDescriptions)
        Toggle("Hide titles", isOn: $hideTitles)
        Toggle("Blur previews", isOn: $blurPreviews)
      } header: {
        Text("Spoilers")
      } footer: {
        Text("Facts, stills and titles that can spoil — including when rewatching.")
      }
    }
    .formStyle(.grouped)
  }
}

/// What follows the viewer to their other devices through iCloud: one switch, as System
/// Settings' Apple Account › iCloud › an app. Was a demo «Backups» pane, with the real
/// switch on the account's page.
struct SyncSettingsPane: View {
  @State private var sync = SettingsCloudSync.shared

  var body: some View {
    Form {
      Section {
        Toggle("Settings_ICloudSync", isOn: Binding(get: { sync.isEnabled },
                                                    set: { sync.setEnabled($0) }))
      } footer: {
        Text(verbatim: sync.statusText)
      }

      if sync.isEnabled {
        Section {
          LabeledContent("Settings_Sync_SettingsCount") {
            Text(sync.syncedCount, format: .number)
              .contentTransition(.numericText())
          }
          LabeledContent("Settings_Sync_Tracks", value: String(localized: "On"))
          LabeledContent("Settings_Sync_WatchTime", value: String(localized: "On"))
        } header: {
          Text("Settings_Sync_WhatHeader")
        } footer: {
          Text("Settings_Sync_PerDeviceFooter")
        }
      }
    }
    .formStyle(.grouped)
  }
}

/// Кинопаб's «keep after sign-out» switches (`KinoPubKeptLibrary`): what stays on the
/// device for the guest lists when the account signs out or is banned. Shown signed out
/// too: what was kept is drawn there, and switching one off forgets it.
struct KeepAfterSignOutSection: View {
  @State private var isOn: [KeepAfterSignOut: Bool] =
    Dictionary(uniqueKeysWithValues: KeepAfterSignOut.allCases.map { ($0, $0.isOn()) })

  var body: some View {
    Section {
      ForEach(KeepAfterSignOut.settingsOrder, id: \.self) { kind in
        Toggle(LocalizedStringKey(kind.titleKey), isOn: Binding(
          get: { isOn[kind] ?? true },
          set: { value in
            isOn[kind] = value
            kind.set(value)
          }))
      }
    } header: {
      Text("Settings_KeepAfterSignOut_Header")
    } footer: {
      Text("Settings_KeepAfterSignOut_Footer")
    }
  }
}

/// Settings › Network: whether the app may leave a DNS that hides Кинопаб's servers
/// (`EncryptedDNS`), and through whom it goes while it does.
struct EncryptedDNSSection: View {
  @AppStorage(EncryptedDNS.storageKey) private var isOn = true
  @State private var active = EncryptedDNS.shared.active

  var body: some View {
    Section {
      Toggle("EncryptedDNS_Title", isOn: Binding(get: { isOn }, set: { value in
        isOn = value
        Task { await EncryptedDNS.shared.setOn(value) }
      }))
    } footer: {
      Text(verbatim: EncryptedDNSText.footer(active))
        .contentTransition(.opacity)
        .animation(.default, value: active)
    }
    .onReceive(NotificationCenter.default.publisher(for: EncryptedDNS.didChangeNotification)) { _ in
      active = EncryptedDNS.shared.active
    }
  }
}

/// Where the app reaches Kinopub: the video server and stream type the account gives this
/// device, and the API hosts with how each answers. «Проверить» times every host once.
struct NetworkSettingsPane: View {
  @Environment(\.appContext) private var appContext
  @Environment(ErrorHandler.self) private var errorHandler
  @EnvironmentObject private var authState: AuthState
  @StateObject private var device = DeviceSettingsPaneModel()
  @State private var hosts = AppContext.apiHosts.snapshot()
  @State private var probe = APIHostProbe()
  @State private var serviceStatus = KinopubStatusMonitor.shared.current
  @State private var serverAuto = ServerLocationAuto.isOn

  var body: some View {
    Form {
      ConnectionTestSection(isSignedIn: authState.phase == .signedIn, content: appContext.contentService,
                            settings: authState.phase == .signedIn && device.isReady ? device.settings : nil) {
        serverChoice.wrappedValue = $0
      }
      videoServerSection
      KeepAfterSignOutSection()
      apiHostsSection
#if !os(macOS)
      Section {
        checkButton
      }
#endif
      PersonalMirrorSection(personal: hosts.personal)
      EncryptedDNSSection()
    }
    .formStyle(.grouped)
    .task(id: authState.phase == .signedIn) {
      guard authState.phase == .signedIn else { return }
      IPCountryStore.shared.ensure()
      await device.load(deviceService: appContext.deviceService, errorHandler: errorHandler)
    }
    .onReceive(NotificationCenter.default.publisher(for: APIHostPool.didChangeNotification)) { _ in
      hosts = AppContext.apiHosts.snapshot()
    }
  }

  @ViewBuilder
  private var videoServerSection: some View {
    Section {
      if authState.phase != .signedIn {
        Text("Settings_Network_NeedsKinopub")
          .foregroundStyle(.secondary)
      } else if !device.isReady {
        if device.loadFailed && !device.isLoading {
          // A trailing button in its row, as System Settings' «Details…».
          LabeledContent {
            Button("Retry") {
              Task { await device.load(deviceService: appContext.deviceService, errorHandler: errorHandler) }
            }
          } label: {
            Text("Settings_Devices_LoadFailed")
          }
        } else {
          HStack {
            Spacer()
            ProgressView()
            Spacer()
          }
        }
      } else {
        LabeledContent("Settings_Network_IPCountry") {
          ipCountryValue
        }
        Picker("Server location", selection: serverChoice) {
          Text(autoServerLabel).tag(Self.autoServerTag)
          ForEach(device.settings.serverLocationOptions) { option in
            Text(verbatim: option.label).tag(option.id)
          }
        }
        Picker("Stream type", selection: device.binding(\.streamingType,
                                                        deviceService: appContext.deviceService,
                                                        errorHandler: errorHandler)) {
          ForEach(device.settings.streamingTypeOptions) { option in
            Text(verbatim: option.label).tag(option.id)
          }
        }
      }
    } header: {
      Text("Settings_Network_VideoHeader")
    } footer: {
      Text(device.didSave ? "Settings_Network_Saved" : "Settings_Network_VideoFooter")
        .contentTransition(.opacity)
        .animation(.default, value: device.didSave)
    }
  }

  /// «Автоматически» in the server picker (`ServerLocationAuto`).
  private static let autoServerTag = -1

  private var ipCountry: String? { IPCountryStore.shared.lookup.country }

  @ViewBuilder
  private var ipCountryValue: some View {
    let lookup = IPCountryStore.shared.lookup
    if let code = lookup.country {
      Text(verbatim: WhereToWatchPreferences.countryName(code))
    } else if lookup.phase == .failed {
      Text("Settings_Network_IPCountryUnknown").foregroundStyle(.secondary)
    } else {
      ProgressView().controlSize(.small)
    }
  }

  /// «Автоматически (Нидерланды)»: what the IP country picks, once it is known.
  private var autoServerLabel: String {
    let picked = ipCountry.flatMap {
      ServerLocationAuto.preferred(for: $0, in: device.settings.serverLocationOptions)?.label
    }
    let auto = String(localized: "Settings_Network_ServerAuto")
    return picked.map { "\(auto) (\($0))" } ?? auto
  }

  private var serverChoice: Binding<Int> {
    let manual = device.binding(\.serverLocation, deviceService: appContext.deviceService,
                                errorHandler: errorHandler)
    return Binding(
      get: { serverAuto ? Self.autoServerTag : manual.wrappedValue },
      set: { value in
        if value == Self.autoServerTag {
          serverAuto = true
          ServerLocationAuto.isOn = true
          Task {
            if let saved = await ServerLocationAuto.reapply(country: ipCountry, devices: appContext.deviceService) {
              device.adopt(saved)
            }
          }
        } else {
          serverAuto = false
          manual.wrappedValue = value   // turns `ServerLocationAuto` off
        }
      })
  }

  /// Кинопаб's own status page (kinopub.online): when every server below says 502, this
  /// row says why.
  private var statusRow: some View {
    Link(destination: KinopubStatusMonitor.pageURL) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Kinopub status")
            .foregroundStyle(.primary)
          Text(KinopubOutageText.summary(serviceStatus))
            .font(.caption)
            .foregroundStyle(serviceStatus?.operational == false ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .contentTransition(.opacity)
          if let last = KinopubOutageText.lastOutage(serviceStatus) {
            Text(last)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        Spacer()
        Image(systemName: "arrow.up.forward")
          .font(.caption)
          .foregroundStyle(.tertiary)
      }
      .contentShape(Rectangle())
      .animation(.easeOut(duration: 0.2), value: serviceStatus)
    }
    .buttonStyle(.plain)
    .task { serviceStatus = await KinopubStatusMonitor.shared.refresh() }
  }

  private var apiHostsSection: some View {
    Section {
      statusRow
      ForEach(Array(hosts.hosts.enumerated()), id: \.element.id) { index, host in
        Button {
          AppContext.apiHosts.select(host)
          hosts = AppContext.apiHosts.snapshot()
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(verbatim: host.label)
                .foregroundStyle(.primary)
              Text(APIHostStatusText.outcome(hosts.outcomes[host.id]))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if let result = probe.results[host.id] {
              Text(result.text)
                .font(.callout.monospacedDigit())
                .foregroundStyle(result.isReachable ? Color.secondary : Color.red)
                .contentTransition(.numericText())
            } else if probe.isRunning {
              ProgressView()
                .controlSize(.small)
            }
            Image(systemName: "checkmark")
              .foregroundStyle(.tint)
              .opacity(index == hosts.currentIndex ? 1 : 0)
              .accessibilityHidden(index != hosts.currentIndex)
              .accessibilityLabel(Text("In use"))
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    } header: {
      Text("API server")
    } footer: {
#if os(macOS)
      // System Settings: a pane's buttons stand under its group, trailing, not in a row.
      SettingsGroupFooter {
        Text(APIHostStatusText.footer(hosts))
      } buttons: {
        checkButton
      }
#else
      Text(APIHostStatusText.footer(hosts))
#endif
    }
  }

  private var checkButton: some View {
    Button("Settings_Network_Check") {
      Task { await probe.run(hosts.hosts) }
    }
    .disabled(probe.isRunning)
  }
}

#endif
