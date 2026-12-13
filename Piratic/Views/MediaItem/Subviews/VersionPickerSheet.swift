//
//  VersionPickerSheet.swift
//  Piratic
//
//  Apple TV-style «Choose a Version» for a multi-version film (`subtype: multi`).
//  Concerts / parts keep hero version pills; this sheet is film editions only.
//

import SwiftUI
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// One row in the version chooser: thumb + title + distinguishing subtitle.
struct VersionPickerRow: Identifiable, Hashable {
  let variant: PlaybackVariant
  let subtitle: String?

  var id: Int { variant.id }
  var title: String { variant.title }
}

/// Diffs that separate one film edition from its siblings when the names alone
/// are not enough — runtime, quality / projector format, audio, subtitles.
enum VersionPickerDiff {
  static func rows(for variants: [PlaybackVariant]) -> [VersionPickerRow] {
    variants.map { VersionPickerRow(variant: $0, subtitle: subtitle(for: $0, among: variants)) }
  }

  static func subtitle(for variant: PlaybackVariant, among variants: [PlaybackVariant]) -> String? {
#if os(tvOS)
    // The TV app's row is the edition and one line, «Audio: English» — not a
    // joined list of runtime, quality, dub kind and subtitles.
    return audioLine(for: variant)
#else
    guard variants.count > 1 else { return nil }
    var parts: [String] = []

    if durationsDiffer(in: variants),
       let runtime = RuntimeText(seconds: variant.duration).formatted(.medium) {
      parts.append(runtime)
    }

    if qualitiesDiffer(in: variants), let quality = bestQuality(for: variant) {
      parts.append(quality)
    }

    if audioFingerprintsDiffer(in: variants) {
      let audio = audioSummary(for: variant)
      parts.append(String(format: String(localized: "VersionPicker_Audio"), audio))
    }

    if subtitleFingerprintsDiffer(in: variants) {
      let subs = subtitleSummary(for: variant)
      parts.append(String(format: String(localized: "VersionPicker_Subtitles"), subs))
    }

    guard !parts.isEmpty else { return nil }
    return parts.joined(separator: " · ")
#endif
  }

#if os(tvOS)
  /// «Звук: Русский», or «Звук: Русский + 2» when the edition has more than one language.
  private static func audioLine(for variant: PlaybackVariant) -> String? {
    let groups = AudioTracks.languageGroups(for: AudioTracks.catalog(variant.video.audios))
    guard let first = groups.first else { return nil }
    let name = groups.count == 1 ? first.name : "\(first.name) + \(groups.count - 1)"
    return String(format: String(localized: "VersionPicker_Audio"), name)
  }
#endif

#if !os(tvOS)
  // MARK: - Diff gates

  private static func durationsDiffer(in variants: [PlaybackVariant]) -> Bool {
    Set(variants.map(\.duration)).count > 1
  }

  private static func qualitiesDiffer(in variants: [PlaybackVariant]) -> Bool {
    Set(variants.map { bestQuality(for: $0) ?? "" }).count > 1
  }

  private static func audioFingerprintsDiffer(in variants: [PlaybackVariant]) -> Bool {
    Set(variants.map(audioFingerprint)).count > 1
  }

  private static func subtitleFingerprintsDiffer(in variants: [PlaybackVariant]) -> Bool {
    Set(variants.map(subtitleFingerprint)).count > 1
  }

  // MARK: - Per-version facts

  private static func bestQuality(for variant: PlaybackVariant) -> String? {
    let files = variant.files
    guard !files.isEmpty else { return nil }
    let best = files.max { lhs, rhs in
      if lhs.qualityID != rhs.qualityID { return lhs.qualityID < rhs.qualityID }
      return lhs.resolution < rhs.resolution
    }
    let quality = best?.quality.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return quality.isEmpty ? nil : quality
  }

  private static func audioFingerprint(_ variant: PlaybackVariant) -> String {
    AudioTracks.catalog(variant.video.audios)
      .map { "\($0.lang)|\($0.typeId ?? -1)|\($0.typeShortTitle ?? "")" }
      .sorted()
      .joined(separator: ";")
  }

  private static func subtitleFingerprint(_ variant: PlaybackVariant) -> String {
    SubtitleTracks.catalog(variant.subtitles)
      .map { SubtitleTracks.languageKey($0.lang) }
      .sorted()
      .joined(separator: ";")
  }

  private static func audioSummary(for variant: PlaybackVariant) -> String {
    let tracks = AudioTracks.catalog(variant.video.audios)
    let labels = AudioTracks.descriptions(for: tracks)
    if labels.isEmpty { return String(localized: "VersionPicker_None") }
    if labels.count == 1 { return labels[0] }
    return "\(labels[0]) + \(labels.count - 1)"
  }

  private static func subtitleSummary(for variant: PlaybackVariant) -> String {
    let groups = SubtitleTracks.languageGroups(for: SubtitleTracks.catalog(variant.subtitles))
    if groups.isEmpty { return String(localized: "VersionPicker_None") }
    let names = groups.map(\.name)
    if names.count == 1 { return names[0] }
    return "\(names[0]) + \(names.count - 1)"
  }
#endif
}

/// Another source's copy of what Play opens — soap4.me, Filmix, Lampac — as a row of
/// «Выберите версию», beside kino.pub's (Sasha, 2026-12-13: «в версиях было бы замечательно
/// предлагать по клику на смотреть варианты… филмикс лампак соап»). The page resolves the
/// stream when the row is picked; the player treats it as the title itself.
struct VersionSource: Identifiable {
  /// The provider's id, as «Где смотреть» knows it («soap4me», «filmix», «lampac»).
  let id: String
  let name: String
  /// Quality and subtitles where the source says them before playing.
  var facts: TitlePlaybackFacts? = nil
  /// A typed line where there are no facts: the voice, the sources Lampac tries.
  var detail: String? = nil
  let play: @MainActor () -> Void
}

extension TitlePlaybackFacts {
  /// A source's line from what it lists before playing: its best quality mark («4K», «HD»,
  /// «SD») and whether it brings subtitles.
  init(sourceQuality: String?, captions: Bool) {
    runtime = nil
    quality = sourceQuality.map { [$0] } ?? []
    languages = []
    voicing = nil
    self.captions = captions
    ratings = []
  }
}

/// Which row of «Выберите версию» was last picked for a film or series, so «Продолжить»
/// goes on in that source without asking again (Sasha 2026-12-14: «понятно что хочу
/// досмотреть»).
enum VersionSourceMemory {
  static let kinoPub = "kinopub"
  private static let key = "versionSourceLast.v1"
  private static let limit = 200

  static func last(for titleID: Int) -> String? {
    (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[String(titleID)]
  }

  static func record(_ sourceID: String, for titleID: Int) {
    var stored = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
    stored[String(titleID)] = sourceID
    if stored.count > limit { stored.removeValue(forKey: stored.keys.first { $0 != String(titleID) } ?? "") }
    UserDefaults.standard.set(stored, forKey: key)
  }
}

/// One row of the sheet: a kino.pub edition, kino.pub's own stream of a film with one
/// edition or of the episode Play opens, or another source.
enum VersionPickerEntry: Identifiable {
  case variant(VersionPickerRow)
  case kinoPub(any PlayableItem)
  case source(VersionSource)

  var id: String {
    switch self {
    case .variant(let row): "variant-\(row.id)"
    case .kinoPub: "kinopub"
    case .source(let source): "source-\(source.id)"
    }
  }
}

/// «Choose a Version» — first row focused by default; Select plays that edition, kino.pub's
/// stream or another source's.
struct VersionPickerSheet: View {
  let variants: [PlaybackVariant]
  let fallbackStillURL: String?
  let linkProvider: NavigationLinkProvider
  /// A version's playback line in the hero's format; nil keeps the typed diff subtitle.
  var facts: (@MainActor (PlaybackVariant) -> TitlePlaybackFacts)? = nil
  /// What Play opens on kino.pub when the film has one edition (or it is an episode):
  /// the sheet's first row, «Кинопаб». Nil with `variants`.
  var kinoPubTarget: (any PlayableItem)? = nil
  /// kino.pub's row line in the hero's format.
  var kinoPubFacts: TitlePlaybackFacts? = nil
  /// The still of what plays: the episode's, else the film's.
  var stillURL: URL? = nil
  var sources: [VersionSource] = []
  /// The page's kino.pub id: the row picked is remembered for its «Продолжить».
  var titleID: Int? = nil
  /// Kino.pub's copy of what Play opens is on the device.
  var kinoPubDownloaded = false

  @Environment(\.dismiss) private var dismiss
  @Environment(\.mediaNavigation) private var mediaNavigation
#if os(macOS)
  @Environment(NavigationState.self) private var navigationState
#endif
#if os(tvOS)
  @FocusState private var focusedID: String?
#endif

  private var entries: [VersionPickerEntry] {
    let kino: [VersionPickerEntry] = variants.count > 1
      ? VersionPickerDiff.rows(for: variants).map(VersionPickerEntry.variant)
      : (kinoPubTarget ?? variants.first).map { [.kinoPub($0)] } ?? []
    return kino + sources.map(VersionPickerEntry.source)
  }

  var body: some View {
#if os(tvOS)
    tvSheet
#elseif os(macOS)
    // Nothing is pushed; the sheet's own header carries the title (`pickerSheetPage`).
    // Not a `List`: it has no height of its own, so the sheet opened at the header alone
    // and stayed there — a measured ideal height came too late to resize it (Sasha's Mac,
    // 2026-12-09). The rows' own stack is the sheet's height; a window too short for it
    // gets the same rows in a scroll view.
    ViewThatFits(in: .vertical) {
      macRows
      ScrollView(.vertical) { macRows }
    }
    .pickerSheetPage(String(localized: "Choose a Version"), close: { dismiss() })
    .frame(minWidth: 460, idealWidth: 520)
#else
    NavigationStack {
      list
        .pickerSheetPage(String(localized: "Choose a Version"), close: { dismiss() })
    }
#endif
  }

  // MARK: What a row says

  private func title(of entry: VersionPickerEntry) -> String {
    switch entry {
    case .variant(let row): row.title
    case .kinoPub: String(localized: "VersionPicker_KinoPub")
    case .source(let source): source.name
    }
  }

  private func subtitle(of entry: VersionPickerEntry) -> String? {
    switch entry {
    case .variant(let row): row.subtitle
    case .kinoPub: nil
    case .source(let source): source.detail
    }
  }

  private func rowFacts(of entry: VersionPickerEntry) -> TitlePlaybackFacts? {
    switch entry {
    case .variant(let row): facts?(row.variant)
    case .kinoPub: kinoPubFacts
    case .source(let source): source.facts
    }
  }

  private func thumbURL(of entry: VersionPickerEntry) -> URL? {
    switch entry {
    case .variant(let row): thumbURL(for: row.variant)
    case .kinoPub, .source: stillURL ?? URL(string: fallbackStillURL ?? "")
    }
  }

  /// Whose stream it is, at the row's trailing end, never on the still (Sasha 2026-12-14:
  /// «не на серии... справа в ячейке») — only once there is more than kino.pub.
  @ViewBuilder
  private func mark(of entry: VersionPickerEntry, size: CGFloat) -> some View {
    switch entry {
    case .variant, .kinoPub:
      KinoPubAppIcon(size: size)
    case .source(let source):
      WatchProviderLogo(provider: WatchProvider(id: source.id, name: source.name), size: size)
    }
  }

  private func isDownloaded(_ entry: VersionPickerEntry) -> Bool {
    if case .kinoPub = entry { return kinoPubDownloaded }
    return false
  }

  private func badge(of entry: VersionPickerEntry) -> AnyView? {
    guard !sources.isEmpty else { return nil }
    return AnyView(mark(of: entry, size: 32))
  }

#if os(tvOS)
  /// Compact rows over the hero: a centred title, then poster + name + one audio line.
  /// No navigation bar — that bar was the green truncated header.
  private var tvSheet: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Choose a Version")
        .font(.title3)
        .foregroundStyle(Color.Piratic.text)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
      VStack(spacing: 12) {
        ForEach(entries) { entry in
          Button {
            play(entry)
          } label: {
            rowLabel(entry)
          }
          .buttonStyle(.card)
          // The card style paints the focused row white and recolors the label.
          // A vertical `fixedSize` keeps that row at the poster's height: without
          // it the button accepts the card's spare height and the sheet grows a
          // blank band under the last edition.
          .fixedSize(horizontal: false, vertical: true)
          .focused($focusedID, equals: entry.id)
          .accessibilityIdentifier("piratic.versionPicker.\(entry.id)")
        }
      }
    }
    .padding(40)
    .tvHeroSheet()
    .defaultFocus($focusedID, entries.first?.id, priority: .userInitiated)
    .onAppear { focusedID = entries.first?.id }
    .onExitCommand { dismiss() }
  }
#endif

#if os(macOS)
  private var macRows: some View {
    PickerSheetRowStack(items: entries) { entry, onHighlight in
      Button {
        play(entry)
      } label: {
        PickerSheetRow(thumbURL: thumbURL(of: entry), thumb: .playableStill,
                       title: title(of: entry), subtitle: subtitle(of: entry), facts: rowFacts(of: entry),
                       playback: playback(of: entry), badge: badge(of: entry), isDownloaded: isDownloaded(entry))
          .pickerSheetStackRow(onHighlight: onHighlight)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("piratic.versionPicker.\(entry.id)")
  }
    .padding(.bottom, 12)
  }

  private func playback(of entry: VersionPickerEntry) -> PickerSheetPlayback? {
    switch entry {
    case .variant(let row): PickerSheetPlayback(row.variant)
    case .kinoPub(let item): (item as? PlaybackVariant).map(PickerSheetPlayback.init)
      ?? PickerSheetPlayback(durationSeconds: 0, progress: nil, isWatched: false)
    case .source: PickerSheetPlayback(durationSeconds: 0, progress: nil, isWatched: false)
    }
  }
#endif

#if os(iOS) || os(visionOS)
  @ViewBuilder
  private var list: some View {
    List {
      ForEach(entries) { entry in
        Button {
          play(entry)
        } label: {
          PickerSheetRow(thumbURL: thumbURL(of: entry), title: title(of: entry),
                         subtitle: subtitle(of: entry), facts: rowFacts(of: entry), badge: badge(of: entry),
                         isDownloaded: isDownloaded(entry))
            .pickerSheetRowHighlight()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("piratic.versionPicker.\(entry.id)")
      }
    }
  }
#endif

  private func thumbURL(for variant: PlaybackVariant) -> URL? {
    URL(string: variant.thumbnail.isEmpty ? (fallbackStillURL ?? "") : variant.thumbnail)
  }

#if os(tvOS)
  private func rowLabel(_ entry: VersionPickerEntry) -> some View {
    HStack(alignment: .center, spacing: 16) {
      thumb(for: entry)
        .frame(width: thumbSize.width, height: thumbSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
          if isDownloaded(entry) { MediaCardDownloadGlyph(.downloaded).padding(8) }
        }
      VersionRowText(title: title(of: entry), subtitle: tvSubtitle(of: entry))
      Spacer(minLength: 0)
      if !sources.isEmpty { mark(of: entry, size: 40) }
    }
    .padding(.vertical, 6)
    .contentShape(Rectangle())
  }

  /// The TV's one line: an edition's audio, a source's own words.
  private func tvSubtitle(of entry: VersionPickerEntry) -> String? {
    switch entry {
    case .variant(let row): row.subtitle
    case .kinoPub(let item): (item as? PlaybackVariant).flatMap { VersionPickerDiff.subtitle(for: $0, among: [$0]) }
    case .source(let source):
      source.detail ?? source.facts.map { facts in
        (facts.quality + facts.languages + (facts.captions ? ["CC"] : [])).joined(separator: " · ")
      }.flatMap { $0.isEmpty ? nil : $0 }
    }
  }

  @ViewBuilder
  private func thumb(for entry: VersionPickerEntry) -> some View {
    CachedRemoteImage(
      url: thumbURL(of: entry),
      size: thumbSize,
      contentMode: .fill,
      placeholder: { Color.clear },
      failure: { Color.clear }
    )
  }

  private var thumbSize: CGSize {
    CGSize(width: 136, height: 76)
  }

  /// `.buttonStyle(.card)` paints the focused row white and does not recolor a
  /// custom label, so the title would be white on white. The style still owns
  /// the platter, the lift and the parallax.
  private struct VersionRowText: View {
    let title: String
    let subtitle: String?
    @Environment(\.isFocused) private var isFocused

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
          .font(.headline)
          .foregroundStyle(isFocused ? Color.black : Color.primary)
          .multilineTextAlignment(.leading)
          .lineLimit(2)
        if let subtitle {
          Text(subtitle)
            .font(.subheadline)
            .foregroundStyle(isFocused ? Color.black.opacity(0.6) : Color.secondary)
            .multilineTextAlignment(.leading)
            .lineLimit(1)
        }
      }
    }
  }

#endif

  private func play(_ entry: VersionPickerEntry) {
    dismiss()
    if let titleID {
      switch entry {
      case .variant, .kinoPub: VersionSourceMemory.record(VersionSourceMemory.kinoPub, for: titleID)
      case .source(let source): VersionSourceMemory.record(source.id, for: titleID)
      }
    }
    switch entry {
    case .variant(let row): play(row.variant)
    case .kinoPub(let item): play(item)
    case .source(let source): source.play()
    }
  }

  private func play(_ item: any PlayableItem) {
#if os(macOS)
    PlaybackWindowState.shared.show(item: item, mode: .media, from: navigationState)
#else
    mediaNavigation?(linkProvider.player(for: item))
#endif
  }
}

#if DEBUG
#Preview("Choose a Version") {
  VersionPickerSheet(
    variants: [
      PlaybackVariant(
        video: PreviewVideo.make(id: 1, title: "Театральная версия", duration: 9_600),
        mediaId: 1,
        movieTitle: "Amadeus"
      ),
      PlaybackVariant(
        video: PreviewVideo.make(id: 2, title: "Режиссерская Версия", duration: 10_800),
        mediaId: 1,
        movieTitle: "Amadeus"
      )
    ],
    fallbackStillURL: nil,
    linkProvider: AppRoutesLinkProvider()
  )
}

private enum PreviewVideo {
  static func make(id: Int, title: String, duration: Int) -> Video {
    let json = """
    {"id":\(id),"title":"\(title)","thumbnail":"","duration":\(duration),"tracks":1,"number":\(id),\
    "ac3":0,"audios":[],"watched":0,"watching":{"status":-1,"time":0},"subtitles":[],"files":[]}
    """
    return try! JSONDecoder().decode(Video.self, from: Data(json.utf8))
  }
}
#endif
