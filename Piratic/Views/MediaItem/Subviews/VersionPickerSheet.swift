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
  /// What it opens without a pick, for the line above Play, where `facts` say the best it has.
  var opening: TitlePlaybackFacts? = nil
  /// A typed line where there are no facts: the voice, the sources Lampac tries.
  var detail: String? = nil
  /// How many voices it has, for the order of the rows.
  var voices = 0
  /// Where the source's own search stands (Lampac's sources are asked as the sheet opens).
  var status: VersionSourceStatus = .ready
  /// «Сезоны 1–2» / «7 серий»: what the source has of the series, when it can differ.
  var extent: String? = nil
  /// A Plex or Jellyfin server's files when it has several: a row each.
  var files: [VersionSourceFile] = []
  /// Opens the service's own app or site, not our player.
  var opensOutside = false
  /// The service's logo from «Где смотреть» (else the bundled mark by `id`, else a letter).
  var logo: URL? = nil
  var viaLampac = false

  func watchProvider(named title: String? = nil) -> WatchProvider {
    WatchProvider(id: id, name: title ?? name, logo: logo, viaLampac: viaLampac)
  }
  /// The page's own way to open it.
  var play: @MainActor () -> Void = {}
  /// The same video for the player itself, in place (its failure alert's other sources).
  /// Nil for a service that opens elsewhere.
  var resolve: (@MainActor () async -> PlaybackAlternatives.Outcome)? = nil
  /// The same where no row shows that it is being asked: the page's toast says so.
  var resolveAloud: (@MainActor () async -> PlaybackAlternatives.Outcome)? = nil

  /// One row per service, the first of each: two rows with one id in the list (HDRezka, by
  /// two of its Lampac modules) left the last row at the bottom, «Проверяю…» for good.
  static func onePerService(_ sources: [VersionSource]) -> [VersionSource] {
    var seen = Set<String>()
    return sources.filter { seen.insert($0.id).inserted }
  }

  /// The row of the source remembered for the title: of two servers of one service, the one it
  /// was played from, else the first that has it.
  @MainActor
  static func remembered(_ id: String?, titleID: Int, in sources: [VersionSource]) -> VersionSource? {
    let own = sources.filter { $0.id == id || ServerSourceID.service(of: $0.id) == id }
    return own.first { ServerSourceID.isRemembered($0.id, as: id, titleID: titleID) && $0.status != .missing }
      ?? own.first { $0.status != .missing } ?? own.first
  }

  /// What a server's card says until its file is known: «Проверяю…», «Не отвечает».
  static func note(of id: String, in sources: [VersionSource]) -> String? {
    sources.first { $0.id == id && $0.status != .ready }?.detail
  }

  /// **«Где смотреть»'s sources that play here**, the page's cards and the popup's rows alike:
  /// each that has it, under its own name, besides the ones `listed` by a card or row of their
  /// own (VK Видео and Rutube always have one).
  @MainActor
  static func playingHere(_ sources: [VersionSource], besides listed: Set<String>) -> [VersionSource] {
    sources.filter {
      $0.status == .ready && $0.resolve != nil && !$0.opensOutside && !listed.contains($0.id)
        && !WhereToWatchPreferences.onlineProviders.contains($0.id)
    }
  }

  /// What a press opens in the source `id`, without the length: it is the same everywhere
  /// (Sasha, 2026-12-25: «время там не надо»).
  static func openingFacts(of id: String, in sources: [VersionSource]) -> TitlePlaybackFacts? {
    var facts = sources.first { $0.id == id && $0.status == .ready }.flatMap { $0.opening ?? $0.facts }
    facts?.runtime = nil
    return facts?.isEmpty == false ? facts : nil
  }
}

/// One file of a source that has several, told apart by its marks (4K, HDR10, CC).
struct VersionSourceFile: Identifiable {
  let id: String
  /// «Режиссёрская версия», the only words beside the service's name.
  let edition: String?
  let facts: TitlePlaybackFacts
  let resolve: @MainActor () async -> PlaybackAlternatives.Outcome

  func title(in source: VersionSource) -> String {
    [source.name, edition].compactMap { $0 }.joined(separator: " · ")
  }
}

enum VersionSourceStatus: Equatable {
  case checking, ready, missing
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

  /// The mark of a picture of so many lines, where the exact file is known: «720p» and
  /// «480p» by their number, not as «HD» and «SD».
  static func mark(lines: Int) -> String {
    switch lines {
    case 2160...: "4K"
    case 1080...: "HD"
    case 720...: TitlePlaybackItems.typedQuality
    default: "480p"
    }
  }
}

/// One row of the sheet: a kino.pub edition, kino.pub's own stream of a film with one
/// edition or of the episode Play opens, or another source.
enum VersionPickerEntry: Identifiable {
  case variant(VersionPickerRow)
  case kinoPub(any PlayableItem)
  case source(VersionSource)
  /// One of several files the source has, a row of its own.
  case file(VersionSource, VersionSourceFile)

  var id: String {
    switch self {
    case .variant(let row): "variant-\(row.id)"
    case .kinoPub: "kinopub"
    case .source(let source): "source-\(source.id)"
    case .file(let source, let file): "source-\(source.id)-\(file.id)"
    }
  }
}

/// A video whose stream is ready behind its row, for the player that takes it.
struct PreparedVideo {
  let item: any PlayableItem
  let mode: WatchMode
  /// The route's token; nil on the Mac, whose player window has no route.
  let token: UUID?
}

/// The pressed row of «Выберите версию» loads its video with the list still up (Sasha,
/// 2026-12-23: «попап сразу закрывается, я думаю что это баг… надо подгружать на ячейке»):
/// a spinner on the row, the list closes when the stream is ready, and a source that gives
/// nothing says so on its row. A second press or closing the list drops the wait.
@MainActor
final class VersionRowLoader: ObservableObject {
  @Published private(set) var loadingID: String?
  @Published private(set) var failure: (id: String, text: String)?
  /// The server's file for another player, asked over the list.
  @Published var serverFailure: ServerPlayFailure?

  /// This list, for the resume question asked over it.
  let listID = UUID()
  private var attempt: UUID?
  private var task: Task<Void, Never>?

  func failure(of id: String) -> String? { failure?.id == id ? failure?.text : nil }

  func press(_ id: String, navigation: NavigationState?,
             resolve: @escaping @MainActor () async -> PlaybackAlternatives.Outcome,
             present: @escaping @MainActor (PreparedVideo) -> Void) {
    let isSecondPress = loadingID == id
    cancel()
    guard !isSecondPress else { return }
    failure = nil
    loadingID = id
    let attempt = UUID()
    self.attempt = attempt
    task = Task { [weak self, weak navigation] in
      let outcome = await resolve()
      guard let self, self.attempt == attempt else { return }
      switch outcome {
      case .failed(let text):
        self.fail(id, text, attempt: attempt)
      case .serverFailed(let failure):
        self.fail(id, failure.text, attempt: attempt)
        if !failure.players.isEmpty { self.serverFailure = failure }
      case .play(let item, let mode):
#if os(macOS)
        let token: UUID? = nil
#else
        let token: UUID? = UUID()
#endif
        let wait = PlaybackLauncher.ListWait(
          id: self.listID,
          dropped: { [weak self] in self?.end(attempt) },
          failed: { [weak self] text, file in
            self?.fail(id, text, attempt: nil)
            if let file, !file.players.isEmpty { self?.serverFailure = file }
          })
        PlaybackLauncher.shared.launch(item: item, mode: mode, token: token, list: wait,
                                       navigation: navigation) { [weak self] in
          guard let self, self.attempt == attempt else { return }
          // The spinner stays while the list closes; the stream is the player's now.
          self.attempt = nil
          present(PreparedVideo(item: item, mode: mode, token: token))
        }
      }
    }
  }

  /// Drops the wait, with the stream loading behind it.
  func cancel() {
    task?.cancel()
    task = nil
    guard attempt != nil else { return }
    attempt = nil
    loadingID = nil
    PlaybackLauncher.shared.cancel()
  }

  private func end(_ attempt: UUID) {
    guard self.attempt == attempt else { return }
    self.attempt = nil
    loadingID = nil
  }

  /// `attempt` nil: the launcher has already ended it (`dropped`).
  private func fail(_ id: String, _ text: String, attempt: UUID?) {
    if let attempt { end(attempt) }
    failure = (id, text)
  }
}

/// The spinner at the end of the row that is loading.
private struct VersionRowSpinner: View {
  let isLoading: Bool

  var body: some View {
    if isLoading {
      ProgressView()
#if !os(tvOS)
        .controlSize(.small)
#endif
        .transition(.opacity)
    }
  }
}

/// «Choose a Version» — first row focused by default; Select plays that edition, kino.pub's
/// stream or another source's.
struct VersionPickerSheet: View {
  let variants: [PlaybackVariant]
  let fallbackStillURL: String?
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
  /// More sources may still turn up (Lampac's check of its sources runs ~10 s).
  var searching = false
#if os(tvOS)
  /// «Где смотреть» for one episode is the same list under its own name.
  var heading = Text("Choose a Version")
#endif

  /// The list of sources (Sasha 2026-12-14, kept after the trial: «да оставь»): mark, name,
  /// a loader with its status where its facts will be, rows flying in one by one as they are
  /// found, kino.pub's editions under Кинопаб. The earlier rows of stills stay behind
  /// `defaults write com.soda.kinopub versionPickerSourceList -bool NO`.
  @AppStorage("versionPickerSourceList") private var sourceListLayout = true
  /// The list's live sources, when the page keeps them (`MediaItemHeroView`); else the
  /// sheet's own copy of `sources`.
#if !os(tvOS)
  var feed: VersionPickerFeed? = nil
  @StateObject private var ownFeed = VersionPickerFeed()
#endif

  @Environment(\.dismiss) private var dismiss
  @Environment(NavigationState.self) private var navigationState: NavigationState?
  @StateObject private var loader = VersionRowLoader()
#if os(tvOS)
  @FocusState private var focusedID: String?
  @State private var rowsHeight: CGFloat?
#endif
  /// The source last played, as the sheet opened: a pick must not move the rows while it closes.
  @State private var lastAtOpen: String??
#if !os(macOS)
  /// The video a row prepared, played once the sheet is gone: a player put up while the
  /// sheet is still on screen is presented over it and leaves with it (iPhone 17 sim, 27.3,
  /// 2026-12-15); on tvOS one pushed while the cover closes gets `onDisappear`, which ends
  /// its stream.
  @State private var prepared: PreparedVideo?
#endif

  private var entries: [VersionPickerEntry] {
    let kino: [VersionPickerEntry] = variants.count > 1
      ? VersionPickerDiff.rows(for: variants).map(VersionPickerEntry.variant)
      : (kinoPubTarget ?? variants.first).map { [.kinoPub($0)] } ?? []
    let others = sources.flatMap { source -> [VersionPickerEntry] in
      source.files.isEmpty ? [.source(source)] : source.files.map { .file(source, $0) }
    }
    return SourceOrder.sorted(kino + others, last: lastSource, quality: quality) { entry in
      // One without the video, or that opens elsewhere, takes no place of its own.
      if case .source(let source) = entry, source.status == .missing || source.opensOutside { return nil }
      return sourceID(of: entry)
    }
  }

  private var lastSource: String? {
    if let lastAtOpen { return lastAtOpen }
    return titleID.flatMap(VersionSourceMemory.last)
  }

  /// Not `rowFacts`: a failure takes those away, and the row would move.
  private func quality(_ entry: VersionPickerEntry) -> Int {
    switch entry {
    case .variant, .kinoPub: SourceOrder.quality(kinoPubFacts?.quality.first)
    // A server's files stand together, by its best.
    case .source(let source), .file(let source, _): SourceOrder.quality(source.facts?.quality.first)
    }
  }

  private func sourceID(of entry: VersionPickerEntry) -> String {
    switch entry {
    case .variant, .kinoPub: VersionSourceMemory.kinoPub
    case .source(let source), .file(let source, _): source.id
    }
  }

  var body: some View {
    content
      .onAppear { if lastAtOpen == nil { lastAtOpen = .some(titleID.flatMap(VersionSourceMemory.last)) } }
      .resumeQuestionDialog(list: loader.listID)
      .serverFailureAlert($loader.serverFailure)
      .onDisappear {
        loader.cancel()
#if !os(macOS)
        guard let prepared else { return }
        self.prepared = nil
        navigationState?.openPrepared(prepared)
#endif
      }
  }

  /// A row's video is ready: the sheet closes and its player goes up.
  private func present(_ video: PreparedVideo) {
#if os(macOS)
    dismiss()
    navigationState?.openPrepared(video)
#else
    prepared = video
    dismiss()
#endif
  }

  @ViewBuilder
  private var content: some View {
#if !os(tvOS)
    if sourceListLayout && !sources.isEmpty {
#if os(iOS) || os(visionOS)
      // The title and the xmark are a navigation bar's: without a stack the sheet had no
      // header at all (Sasha 2026-12-22, a series on iPad: «меню без шапки»).
      NavigationStack { sourceList }
#else
      sourceList
#endif
    } else {
      versionsBody
    }
#else
    versionsBody
#endif
  }

  @ViewBuilder
  private var versionsBody: some View {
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
    case .file(let source, let file): file.title(in: source)
    }
  }

  private func subtitle(of entry: VersionPickerEntry) -> String? {
    if let failure = loader.failure(of: entry.id) { return failure }
    return switch entry {
    case .variant(let row): row.subtitle
    case .kinoPub: nil
    case .source(let source): source.detail
    case .file: nil
    }
  }

  private func rowFacts(of entry: VersionPickerEntry) -> TitlePlaybackFacts? {
    // The failure takes the line.
    if loader.failure(of: entry.id) != nil { return nil }
    return switch entry {
    case .variant(let row): facts?(row.variant)
    case .kinoPub: kinoPubFacts
    case .source(let source): source.facts
    case .file(_, let file): file.facts
    }
  }

  private func thumbURL(of entry: VersionPickerEntry) -> URL? {
    switch entry {
    case .variant(let row): thumbURL(for: row.variant)
    case .kinoPub, .source, .file: stillURL ?? URL(string: fallbackStillURL ?? "")
    }
  }

  /// Whose stream it is, at the row's trailing end, never on the still (Sasha 2026-12-14:
  /// «не на серии... справа в ячейке») — only once there is more than kino.pub.
  @ViewBuilder
  private func mark(of entry: VersionPickerEntry, size: CGFloat) -> some View {
    switch entry {
    case .variant, .kinoPub:
      KinoPubAppIcon(size: size)
    case .source(let source), .file(let source, _):
      WatchProviderLogo(provider: source.watchProvider(), size: size)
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
  /// The tvOS menu's look over the hero (Sasha, 2026-12-23: «эти кнопки же даже совсем не
  /// кнопки»): a centred title, then the system's own rows, bare until focused and white
  /// in focus. No navigation bar — that bar was the green truncated header.
  private var tvSheet: some View {
    TVMenuSheet(title: heading, rowCount: focusableIDs.count) {
      if entries.isEmpty { emptyRows } else { rowButtons }
    }
    .defaultFocus($focusedID, TVListFocus.anchored(focusedID, in: focusableIDs))
    .onAppear { if focusedID == nil { focusedID = focusableIDs.first } }
    .onChange(of: focusableIDs) { _, ids in
      focusedID = TVListFocus.anchored(focusedID, in: ids)
    }
    .onExitCommand { dismiss() }
  }

  private static let closeID = "close"

  /// With nothing listed, Close: focus has to stand somewhere in the sheet.
  private var focusableIDs: [String] {
    entries.isEmpty ? [Self.closeID] : entries.map(\.id)
  }

  /// No source has it, or none has answered yet.
  @ViewBuilder
  private var emptyRows: some View {
    Group {
      if searching {
        HStack(spacing: 16) {
          ProgressView()
          Text("MediaItem_WhereToWatchLooking")
        }
      } else {
        Text(verbatim: String(format: "MediaItem_WhereToWatchNone".localized,
                              WhereToWatchPreferences.countryName(WhereToWatchPreferences.country)))
          .multilineTextAlignment(.center)
      }
    }
    .font(TVMenuMetrics.lineFont)
    .foregroundStyle(.secondary)
    .frame(maxWidth: .infinity, minHeight: TVMenuRowMark.side)
    Button {
      dismiss()
    } label: {
      Text("Close")
        .font(TVMenuMetrics.nameFont)
        .frame(maxWidth: .infinity)
    }
    .focused($focusedID, equals: Self.closeID)
  }

  private var rowButtons: some View {
    ForEach(entries) { entry in
      Button {
        play(entry)
      } label: {
        rowLabel(entry)
      }
      .focused($focusedID, equals: entry.id)
      .accessibilityIdentifier("piratic.versionPicker.\(entry.id)")
    }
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
          .overlay(alignment: .trailing) { VersionRowSpinner(isLoading: loader.loadingID == entry.id) }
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
    case .source, .file: PickerSheetPlayback(durationSeconds: 0, progress: nil, isWatched: false)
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
            .overlay(alignment: .trailing) { VersionRowSpinner(isLoading: loader.loadingID == entry.id) }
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
    HStack(alignment: .center, spacing: 20) {
      if !sources.isEmpty {
        mark(of: entry, size: TVMenuRowMark.side)
          .modifier(TVMenuRowMark())
      }
      VersionRowText(title: title(of: entry), subtitle: tvSubtitle(of: entry), facts: tvFacts(of: entry),
                     subtitleLines: loader.failure(of: entry.id) == nil ? 1 : 2)
      Spacer(minLength: 0)
      if case .source(let source) = entry, source.opensOutside {
        Image(systemName: "arrow.up.right")
          .font(.subheadline.weight(.semibold))
          .accessibilityLabel(Text("VersionPicker_OpensOutside"))
      }
      if isDownloaded(entry) { MediaCardDownloadGlyph(.downloaded) }
      VersionRowSpinner(isLoading: loader.loadingID == entry.id)
    }
    .animation(.easeInOut(duration: 0.2), value: loader.loadingID)
    .accessibilityValue(loader.loadingID == entry.id ? Text("Loading…") : Text(""))
  }

  /// The TV's one line in words: an edition's audio, a source's own words, why it failed.
  private func tvSubtitle(of entry: VersionPickerEntry) -> String? {
    if let failure = loader.failure(of: entry.id) { return failure }
    return switch entry {
    case .variant(let row): row.subtitle
    case .source(let source): source.detail
    case .kinoPub, .file: nil
    }
  }

  /// The same line in the hero's marks (Sasha 2026-12-23: «бейджами бы наверное поприятнее»).
  private func tvFacts(of entry: VersionPickerEntry) -> TitlePlaybackFacts? {
    if case .variant = entry { return nil }
    guard let facts = rowFacts(of: entry)?.trimmed(voicing: true, runtime: true), !facts.isEmpty else { return nil }
    return facts
  }

  /// The words take the button's own ink, which the system turns dark on the focused row.
  private struct VersionRowText: View {
    let title: String
    let subtitle: String?
    let facts: TitlePlaybackFacts?
    let subtitleLines: Int

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
          .font(TVMenuMetrics.nameFont)
          .multilineTextAlignment(.leading)
          .lineLimit(2)
        if let subtitle {
          Text(subtitle)
            .font(TVMenuMetrics.lineFont)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .lineLimit(subtitleLines)
        } else if let facts {
          ViewThatFits(in: .horizontal) {
            line(facts)
            line(facts.trimmed(studio: true))
          }
          .font(TVMenuMetrics.lineFont)
          .foregroundStyle(.secondary)
        }
      }
    }

    private func line(_ facts: TitlePlaybackFacts) -> some View {
      HStack(spacing: MediaItemHeroView.metaSpacing) {
        TitlePlaybackItems(facts: facts)
      }
      .lineLimit(1)
      .fixedSize()
    }
  }

#endif

#if !os(tvOS)
  // MARK: Trial: a list of sources

  private var sourceList: some View {
    let listFeed = feed ?? ownFeed
    return ScrollView(.vertical) {
      VersionSourceList(feed: listFeed, variants: variants, facts: facts, kinoPubTarget: kinoPubTarget,
                        kinoPubFacts: kinoPubFacts, titleID: titleID, kinoPubDownloaded: kinoPubDownloaded,
                        navigation: navigationState, close: { dismiss() }, present: present)
    }
    .onScrollPhaseChange { _, phase in
      if phase == .interacting { listFeed.freeze() }
    }
    .task(id: VersionSource.key(sources) + "\(searching)") {
      guard feed == nil else { return }
      ownFeed.sources = sources
      ownFeed.searching = searching
    }
#if os(macOS)
    .pickerSheetPage(String(localized: "Choose a Version"), close: { dismiss() })
    .frame(width: 560, height: 620)
#else
    .pickerSheetPage(String(localized: "Choose a Version"), close: { dismiss() })
#endif
  }
#endif

  private func play(_ entry: VersionPickerEntry) {
    let sourceID: String
    let resolve: @MainActor () async -> PlaybackAlternatives.Outcome
    switch entry {
    case .variant(let row):
      sourceID = VersionSourceMemory.kinoPub
      resolve = { .play(row.variant, .media) }
    case .kinoPub(let item):
      sourceID = VersionSourceMemory.kinoPub
      resolve = { .play(item, .media) }
    case .source(let source):
      guard let own = source.resolve else {
        dismiss()
        source.play()
        return
      }
      sourceID = source.id
      resolve = own
    case .file(let source, let file):
      sourceID = source.id
      resolve = file.resolve
    }
    loader.press(entry.id, navigation: navigationState, resolve: resolve) { [titleID] video in
      if let titleID { VersionSourceMemory.record(sourceID, for: titleID) }
      present(video)
    }
  }
}

#if os(tvOS)
/// The tvOS menu over a hero, one for «Выберите версию» and «Где смотреть» (Sasha 2026-12-25:
/// the two had come apart): a centred title, then plain rows, bare until focused and white in
/// focus.
struct TVMenuSheet<Rows: View>: View {
  let title: Text
  /// For the first frame's height, before the rows are measured.
  let rowCount: Int
  @ViewBuilder let rows: Rows

  /// The rows' and the title's, with the margins.
  @State private var contentHeight: CGFloat?

  /// What the screen holds: a longer list scrolls.
  private static var maxHeight: CGFloat { 896 }

  private var scrolls: Bool { (contentHeight ?? 0) > Self.maxHeight }

  var body: some View {
    ScrollView(.vertical) {
      // Not a `List`: on tvOS it reports no content size, so the sheet can't fit it. The
      // plain button draws the same row: bare, and the system's white platter in focus
      // (Sasha 2026-12-23 picked it over a glass button per row).
      VStack(spacing: 40) {
        // The title scrolls away with the rows: pinned, it cut them by a line inside the
        // sheet. Not in the top margin: with one that tall, Up from the fifth row jumped
        // straight to the top.
        title
          .font(TVMenuMetrics.titleFont)
          .foregroundStyle(Color.Piratic.text)
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.bottom, -4)
        rows
          .buttonStyle(.plain)
      }
    }
    // The scroll view is the whole sheet, so a long list goes under the sheet's own edge at
    // both ends (Sasha 2026-12-25). The margins hold the focused platter, which grows past
    // its row (a plain button's lies outside its label).
    .contentMargins(.top, 36, for: .scrollContent)
    .contentMargins(.bottom, 54, for: .scrollContent)
    .contentMargins(.horizontal, 72, for: .scrollContent)
    // A scroll view has no height of its own: its content's and margins', up to what the
    // screen holds.
    .onScrollReading(for: CGFloat.self) {
      $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom
    } action: { _, height in
      contentHeight = height
    }
    .frame(height: min(contentHeight ?? CGFloat(rowCount) * 100 + 82, Self.maxHeight))
    // A short list lets the focused row's shadow out; a list that scrolls keeps its clip.
    .scrollClipDisabled(!scrolls)
    .tvHeroSheet(clips: scrolls)
  }
}

/// The sizes of a `TVMenuSheet`: its lines are the size of the synopsis behind it (Sasha
/// 2026-12-25: «чрезмерно большие лейблы»), the names a step larger.
enum TVMenuMetrics {
  static let titleFont = Font.headline
  static let nameFont = Font.body
  static let lineFont = Font.caption2
}

/// A service's mark on a `TVMenuSheet` row. The focused row is white in a dark sheet: a mark
/// with a dark and a light form (Кинопаб's disc) takes the one for a light page there.
struct TVMenuRowMark: ViewModifier {
  static let side: CGFloat = 44

  @Environment(\.isFocused) private var isFocused
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    content.environment(\.colorScheme, isFocused ? .light : colorScheme)
  }
}

/// A `TVMenuSheet` row that opens nothing here: faded, but readable on the white focused row.
struct TVMenuRowDimming: ViewModifier {
  let isDimmed: Bool
  @Environment(\.isFocused) private var isFocused

  func body(content: Content) -> some View {
    content.opacity(isDimmed && !isFocused ? 0.55 : 1)
  }
}
#endif

#if !os(tvOS)
/// What «Выберите версию» lists, kept by the page while the list is up: the sources as they
/// come in, and which rows have flown in and settled. The Mac's page-hosted panel holds a
/// copy of its view; this object is what keeps it live (and the reveal from starting over).
@MainActor
final class VersionPickerFeed: ObservableObject {
  @Published var sources: [VersionSource] = []
  @Published var searching = false
  /// Rows shown so far, in the order they flew in; the ones whose answer is shown.
  @Published var shown: [String] = []
  @Published var settled: Set<String> = []
  var shownAt: [String: Date] = [:]
  /// The page's title, where the popup that shows the list does not know it.
  var titleID: Int?
  /// The order when the list was first scrolled.
  @Published var frozen: [String]?

  /// Asks the list to hold its current order (it knows the sorted one).
  @Published var freezeRequested = false

  func freeze() {
    guard frozen == nil, !freezeRequested else { return }
    freezeRequested = true
  }

  /// The order of a list already scrolled: rows keep the places they had, later ones go
  /// after them, and the ones without the video still sink under everything else, so a row
  /// being checked is never below them (Sasha 2026-12-25: «проверяемые надо над ненайденными»).
  nonisolated static func held(_ sorted: [String], frozen: [String], missing: Set<String>) -> [String] {
    let rows = frozen.filter(sorted.contains) + sorted.filter { !frozen.contains($0) }
    return rows.filter { !missing.contains($0) } + rows.filter(missing.contains)
  }

  /// The list closed: it flies in again next time.
  func reset() {
    shown = []
    settled = []
    shownAt = [:]
    frozen = nil
    freezeRequested = false
  }
}

extension VersionSource {
  /// What a row draws, to notice a change (the play closure aside).
  static func key(_ sources: [VersionSource]) -> String {
    sources.map { source in
      let facts = source.facts.map { "\($0)" } ?? ""
      return "\(source.id)|\(source.name)|\(source.status)|\(source.detail ?? "")|\(source.extent ?? "")|\(facts)|\(source.files.map(\.id))|\(source.viaLampac)"
    }.joined(separator: ";")
  }
}

/// The list of sources, each with its mark and a loader in place of its facts until it answers:
/// in `SourceOrder`, the last one played checked; Кинопаб with its editions under it.
struct VersionSourceList: View {
  @ObservedObject var feed: VersionPickerFeed
  let variants: [PlaybackVariant]
  var facts: (@MainActor (PlaybackVariant) -> TitlePlaybackFacts)? = nil
  var kinoPubTarget: (any PlayableItem)? = nil
  var kinoPubFacts: TitlePlaybackFacts? = nil
  var titleID: Int? = nil
  var kinoPubDownloaded = false
  /// In the Mac page panel, which pads its body itself (its scroll view reaches 12 pt into
  /// the panel's margin, so rows' text lines up with the title and the hover highlight sits
  /// in the margin) (Sasha 2026-12-14: «дополнительные
  /// отступы»). The sheet keeps its own margins.
  var inPanel = false
  var navigation: NavigationState? = nil
  /// Closes the list with nothing to play here: a service that opens elsewhere.
  let close: @MainActor () -> Void
  /// A row's video is ready: close the list and put its player up.
  let present: @MainActor (PreparedVideo) -> Void
  @StateObject private var loader = VersionRowLoader()
  /// The source last played, as the list opened: a pick must not move the rows while it closes.
  @State private var lastAtOpen: String??

  private var lastSource: String? {
    if let lastAtOpen { return lastAtOpen }
    return titleID.flatMap(VersionSourceMemory.last)
  }

  /// Loads the row's video on the row; `sourceID` is remembered once it plays.
  private func press(_ id: String, sourceID: String,
                     resolve: @escaping @MainActor () async -> PlaybackAlternatives.Outcome) {
    loader.press(id, navigation: navigation, resolve: resolve) { [titleID, present] video in
      if let titleID { VersionSourceMemory.record(sourceID, for: titleID) }
      present(video)
    }
  }

  /// A row's status as shown: «checking» until it has been on screen a moment, so an answer
  /// that came at once still reads as found, not as a jump.
  private func shownStatus(_ source: VersionSource) -> VersionSourceStatus {
    source.opensOutside || feed.settled.contains(source.id) ? source.status : .checking
  }

  /// The other sources above Кинопаб's own row and under it.
  private func split(_ ordered: [VersionSource]) -> (above: [VersionSource], below: [VersionSource]) {
    let last = lastSource
    let kinoPub = SourceOrder.tier(VersionSourceMemory.kinoPub, last: last)
    let own = (variants.isEmpty ? [kinoPubFacts] : variants.map { facts?($0) })
      .map { SourceOrder.quality($0?.quality.first) }.max() ?? 0
    let above = ordered.prefix {
      guard !$0.opensOutside, shownStatus($0) != .missing else { return false }
      let tier = SourceOrder.tier($0.id, last: last)
      return tier < kinoPub || (tier == kinoPub && quality($0) > own)
    }
    return (Array(above), Array(ordered.dropFirst(above.count)))
  }

  private func quality(_ source: VersionSource) -> Int {
    shownStatus(source) == .ready ? SourceOrder.quality(source.facts?.quality.first) : 0
  }

  /// Rows on screen: the groups of `SourceOrder`, checked or not yet, then the rest found, best
  /// quality first (Sasha 2026-12-14: «хочу их сортировать по качеству»), then more voices;
  /// then the ones still searching, then the ones without it. A row moves as soon as its
  /// answer shows.
  private var orderedSources: [VersionSource] {
    let last = lastSource
    func tier(_ source: VersionSource) -> Int { SourceOrder.tier(source.id, last: last) }
    func rank(_ source: VersionSource) -> Int {
      // Services that open elsewhere go after every source that plays here, above the
      // ones that have nothing.
      if source.opensOutside { return 2 }
      switch shownStatus(source) {
      case .ready: return 0
      case .checking: return tier(source) < SourceOrder.rest ? 0 : 1
      case .missing: return 3
      }
    }
    func voices(_ source: VersionSource) -> Int {
      shownStatus(source) == .ready ? source.voices : 0
    }
    let byID = Dictionary(feed.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let sorted = feed.shown.compactMap { byID[$0] }.enumerated()
      .sorted { lhs, rhs in
        let left = (rank(lhs.element), tier(lhs.element), -quality(lhs.element), -voices(lhs.element), lhs.offset)
        let right = (rank(rhs.element), tier(rhs.element), -quality(rhs.element), -voices(rhs.element), rhs.offset)
        return left < right
      }
      .map(\.element)
    // Once the list is scrolled, rows stay put. (Not on hover: the sheet opens under the
    // pointer that pressed Play.)
    guard let frozen = feed.frozen else { return sorted }
    let missing = Set(sorted.filter { rank($0) == 3 }.map(\.id))
    return VersionPickerFeed.held(sorted.map(\.id), frozen: frozen, missing: missing).compactMap { byID[$0] }
  }

  /// New sources fly in one at a time, 0.15 s apart, however fast Lampac answered.
  private func revealSources() async {
    // Every source known when the list opens is there at once (Sasha 2026-12-14: «по
    // умолчанию не показываешь все их… попап постоянно растет»); only late arrivals fly in.
    if feed.shown.isEmpty {
      let now = Date()
      feed.shown = feed.sources.map(\.id)
      for source in feed.sources { feed.shownAt[source.id] = now }
      return
    }
    for source in feed.sources where !feed.shown.contains(source.id) {
      guard !Task.isCancelled else { return }
      withAnimation(.spring(duration: 0.5, bounce: 0.2)) {
        feed.shown.append(source.id)
      }
      feed.shownAt[source.id] = Date()
      try? await Task.sleep(for: .milliseconds(150))
    }
  }

  /// A row's answer shows no sooner than 0.8 s after it flew in; then it moves to its place.
  private func settleSources() async {
    while !Task.isCancelled {
      let now = Date()
      let due = feed.sources.filter { source in
        source.status != .checking && !feed.settled.contains(source.id)
          && feed.shownAt[source.id].map { now.timeIntervalSince($0) >= 0.8 } == true
      }
      if let next = due.first {
        withAnimation(.spring(duration: 0.55, bounce: 0.15)) {
          _ = feed.settled.insert(next.id)
        }
        try? await Task.sleep(for: .milliseconds(180))
        continue
      }
      let waiting = feed.sources.contains { $0.status == .checking || !feed.settled.contains($0.id) }
      guard waiting else { return }
      try? await Task.sleep(for: .milliseconds(150))
    }
  }

  var body: some View {
    let rows = split(orderedSources)
    VStack(alignment: .leading, spacing: 2) {
      ForEach(rows.above) { sourceRow($0) }
      kinoPubSourceRow
      ForEach(rows.below) { sourceRow($0) }
      if feed.searching || feed.shown.count < feed.sources.count {
        HStack(spacing: 12) {
          ProgressView().controlSize(.small)
            .frame(width: SourceListRow.markSize)
          Text("VersionPicker_SearchingSources")
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .transition(.opacity)
      }
    }
    .padding(.horizontal, inPanel ? 0 : 12)
    .padding(.bottom, inPanel ? 0 : 16)
    .animation(.easeOut(duration: 0.25), value: feed.searching)
    .animation(.easeInOut(duration: 0.2), value: loader.loadingID)
    .resumeQuestionDialog(list: loader.listID)
    .serverFailureAlert($loader.serverFailure)
    .onAppear { if lastAtOpen == nil { lastAtOpen = .some(titleID.flatMap(VersionSourceMemory.last)) } }
    .onDisappear { loader.cancel() }
    .onChange(of: feed.freezeRequested) { _, requested in
      if requested, feed.frozen == nil { feed.frozen = orderedSources.map(\.id) }
    }
    .task(id: feed.sources.map(\.id)) { await revealSources() }
    .task(id: feed.sources.map { "\($0.id)\($0.status)" }) { await settleSources() }
  }

  @ViewBuilder
  private func sourceRow(_ source: VersionSource) -> some View {
    let status = shownStatus(source)
    if status == .ready, !source.files.isEmpty {
      filesRows(source)
        .transition(.opacity)
    } else {
      Button {
        if let resolve = source.resolve {
          press(source.id, sourceID: source.id, resolve: resolve)
        } else {
          close()
          source.play()
        }
      } label: {
        SourceListRow(mark: mark(of: source),
                      name: source.name, extent: source.extent, facts: source.facts,
                      detail: source.detail, status: status, isLast: ServerSourceID.isRemembered(source.id, as: lastSource, titleID: titleID) && status != .missing,
                      opensOutside: source.opensOutside,
                      isLoading: loader.loadingID == source.id, failure: loader.failure(of: source.id))
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("piratic.source.\(source.id)")
      .disabled(status == .missing)
      .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 24)).combined(with: .scale(scale: 0.96)),
                              removal: .opacity))
    }
  }

  private func mark(of source: VersionSource) -> AnyView {
    source.id == VersionSourceMemory.kinoPub
      ? AnyView(KinoPubRoundMark(size: SourceListRow.markSize))
      : AnyView(WatchProviderLogo(provider: source.watchProvider(),
                                  size: SourceListRow.markSize))
  }

  /// A server with several files: a row each, all under the service's name.
  private func filesRows(_ source: VersionSource) -> some View {
    // The file picked before, else the one the server opens by itself is not known here.
    let picked = titleID.flatMap { MediaServerPicks.shared.file(for: $0)?.id }
    return VStack(alignment: .leading, spacing: 2) {
      ForEach(source.files) { file in
        let rowID = "\(source.id).\(file.id)"
        Button {
          press(rowID, sourceID: source.id, resolve: file.resolve)
        } label: {
          SourceListRow(mark: AnyView(WatchProviderLogo(provider: source.watchProvider(),
                                                        size: SourceListRow.markSize)),
                        name: file.title(in: source), extent: source.extent, facts: file.facts, detail: nil, status: .ready,
                        isLast: ServerSourceID.isRemembered(source.id, as: lastSource, titleID: titleID) && file.id == picked,
                        isLoading: loader.loadingID == rowID, failure: loader.failure(of: rowID))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("piratic.source.\(source.id).\(file.id)")
      }
    }
  }

  /// Кинопаб's own row, and its editions (2D / 3D, director's cut) under it.
  @ViewBuilder
  private var kinoPubSourceRow: some View {
    let kinoMark = AnyView(KinoPubRoundMark(size: SourceListRow.markSize))
    if variants.count > 1 {
      SourceListRow(mark: kinoMark, name: String(localized: "VersionPicker_KinoPub"),
                    extent: nil, facts: nil, detail: nil, status: .ready,
                    isLast: lastSource == VersionSourceMemory.kinoPub, isDownloaded: kinoPubDownloaded)
      ForEach(VersionPickerDiff.rows(for: variants)) { row in
        let rowID = "kinopub.\(row.id)"
        Button {
          press(rowID, sourceID: VersionSourceMemory.kinoPub) { .play(row.variant, .media) }
        } label: {
          SourceListRow(mark: nil, name: row.title, extent: nil, facts: facts?(row.variant),
                        detail: row.subtitle, status: .ready,
                        isLoading: loader.loadingID == rowID, failure: loader.failure(of: rowID))
            .padding(.leading, SourceListRow.markSize + 12)
        }
        .buttonStyle(.plain)
      }
    } else if let target = kinoPubTarget ?? variants.first {
      let rowID = VersionSourceMemory.kinoPub
      Button {
        press(rowID, sourceID: VersionSourceMemory.kinoPub) { .play(target, .media) }
      } label: {
        SourceListRow(mark: kinoMark, name: String(localized: "VersionPicker_KinoPub"), extent: nil,
                      facts: kinoPubFacts, detail: nil, status: .ready,
                      isLast: lastSource == VersionSourceMemory.kinoPub, isDownloaded: kinoPubDownloaded,
                      isLoading: loader.loadingID == rowID, failure: loader.failure(of: rowID))
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("piratic.source.kinopub")
    }
  }
}
#endif

#if !os(tvOS)
/// One source in the trial list: its mark on the left, the name with what it has under
/// it, and on the right its search spinner or why it has nothing.
private struct SourceListRow: View {
  static let markSize: CGFloat = 36

  let mark: AnyView?
  let name: String
  let extent: String?
  let facts: TitlePlaybackFacts?
  let detail: String?
  let status: VersionSourceStatus
  /// The title was last played from it.
  var isLast = false
  var isDownloaded = false
  var opensOutside = false
  var isLoading = false
  /// Why this row's video did not start, in place of its facts.
  var failure: String? = nil
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: 12) {
      if let mark {
        mark.frame(width: Self.markSize, height: Self.markSize)
      }
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(name).font(.body).lineLimit(1)
          if isDownloaded {
            MediaCardDownloadGlyph(.downloaded)
          }
        }
        Group {
          switch status {
          case .ready where failure != nil:
            Text(failure ?? "").lineLimit(3)
              .transition(.opacity)
          case .checking:
            // The loader where the facts will be, with what is going on.
            HStack(spacing: 6) {
              ProgressView().controlSize(.mini)
              Text("VersionPicker_Checking")
            }
            .transition(.opacity)
          case .missing:
            Text(detail ?? "").foregroundStyle(.tertiary).lineLimit(1)
              .transition(.opacity)
          case .ready:
            // What does not fit gives way: the voicing, the runtime, the studio, then the extent.
            ViewThatFits(in: .horizontal) {
              factsLine(facts?.namingVoice(), extent: extent)
              factsLine(facts?.trimmed(voicing: true).namingVoice(), extent: extent)
              factsLine(facts?.trimmed(voicing: true, runtime: true).namingVoice(), extent: extent)
              factsLine(facts?.trimmed(voicing: true, studio: true, runtime: true), extent: extent)
              factsLine(facts?.trimmed(voicing: true, studio: true, runtime: true), extent: nil)
            }
            .transition(.opacity.combined(with: .offset(x: 8)))
          }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      VersionRowSpinner(isLoading: isLoading)
      if isLast, !isLoading {
        Image(systemName: "checkmark")
          .font(.body.weight(.semibold))
          .accessibilityHidden(true)
      }
      if opensOutside {
        Image(systemName: "arrow.up.right")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.secondary)
          .accessibilityLabel(Text("VersionPicker_OpensOutside"))
      }
    }
    .opacity(status == .missing ? 0.55 : 1)
    .padding(.vertical, 8)
    .padding(.horizontal, 12)
    .background(.primary.opacity(isHovered && status != .missing ? 0.08 : 0),
                in: .rect(cornerRadius: 10, style: .continuous))
    .contentShape(.rect(cornerRadius: 10, style: .continuous))
    .accessibilityValue(isLoading ? Text("Loading…") : Text(""))
    .accessibilityAddTraits(isLast ? .isSelected : [])
#if os(macOS)
    .onHover { isHovered = $0 }
#endif
  }

  private func factsLine(_ facts: TitlePlaybackFacts?, extent: String?) -> some View {
    HStack(spacing: 8) {
      if let extent {
        Text(extent)
      }
      if let facts, !facts.isEmpty {
        TitlePlaybackItems(facts: facts).lineLimit(1).fixedSize()
      } else if let detail {
        Text(detail).lineLimit(1)
      }
    }
  }
}
#endif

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
    fallbackStillURL: nil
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


/// Кинопаб's own round mark (Sasha 2026-12-14: «для кинопаба же отдельно была круглая белая
/// иконка и тёмная»): the white disc in dark, the dark disc in light.
struct KinoPubRoundMark: View {
  let size: CGFloat
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    ProviderMark.image(named: colorScheme == .dark ? "kinopub_big_white" : "kinopub_big_color")?
      .resizable()
      .aspectRatio(contentMode: .fit)
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}
