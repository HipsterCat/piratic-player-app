//
//  TitleImagePickerModel.swift
//  Piratic
//
//  The pictures of the title editor, as every platform shows them. A title has seven places a
//  picture hangs in (`TitleImageSlot`): a logo, a poster and a cover in Russian and in English,
//  and one backdrop. «Overview» shows the places, a kind's section also everything the sources
//  have for them (`TitleImageStack`, a language each). A change goes to the worker at once
//  (Sasha 2026-12-27: «сменит реал тайм… менять как правило не нужно уже»): there is no Save
//  for pictures. The files come from the worker's sources (workers/tmdb-proxy/src/sources.js).
//

import SwiftUI
import PiraticUI
import PiraticMetadata

extension WorkerImageAdminKind {
  /// Logos, covers and posters are pinned one per language; a backdrop is one per title.
  var picksPerLanguage: Bool { self != .backdrop }

  /// Cards draw the poster and the cover; the logo and backdrop are on the title page.
  var isOnCards: Bool { self == .poster || self == .cover }

  /// The kinds of its section: a cover and a backdrop are one wide picture with and without its
  /// title, and files move between them, so they share one (Sasha 2026-12-27).
  var sectionKinds: [WorkerImageAdminKind] {
    self == .cover || self == .backdrop ? [.cover, .backdrop] : [self]
  }
}

/// A place one of the title's pictures hangs in.
struct TitleImageSlot: Hashable, Identifiable {
  let kind: WorkerImageAdminKind
  /// `.und` for the backdrop, which has no language.
  let language: WorkerArtworkLanguageTag

  var id: String { "\(kind.rawValue)-\(language.rawValue)" }

  static let backdrop = TitleImageSlot(kind: .backdrop, language: .und)

  /// The Russian one, then the English one, whatever the app's language.
  static func pair(_ kind: WorkerImageAdminKind) -> [TitleImageSlot] {
    [TitleImageSlot(kind: kind, language: .ru), TitleImageSlot(kind: kind, language: .en)]
  }

  /// The places of a kind's section.
  static func slots(of kind: WorkerImageAdminKind) -> [TitleImageSlot] {
    kind.sectionKinds.flatMap { $0 == .backdrop ? [backdrop] : pair($0) }
  }

  /// Over the picture, among others of its kind: «Русский».
  var heading: String { kind == .backdrop ? "Backdrop".localized : language.pickerTitle }

  /// On its own: «Русский постер».
  var name: String {
    switch (kind, language) {
    case (.logo, .en): "TitleEditor_Slot_logo_en".localized
    case (.logo, _): "TitleEditor_Slot_logo_ru".localized
    case (.poster, .en): "TitleEditor_Slot_poster_en".localized
    case (.poster, _): "TitleEditor_Slot_poster_ru".localized
    case (.cover, .en): "TitleEditor_Slot_cover_en".localized
    case (.cover, _): "TitleEditor_Slot_cover_ru".localized
    case (.backdrop, _): "Backdrop".localized
    }
  }
}

/// What a place holds now.
enum TitleImageSlotState: Equatable {
  case loading
  case failed
  /// `standIn`: the language of the picture shown in its place, when there is one.
  case empty(standIn: String?)
  /// `isUntagged`: no source says what language it is in.
  case picture(WorkerImageAdminCandidate, isPinned: Bool, isUntagged: Bool)

  var file: WorkerImageAdminCandidate? {
    if case .picture(let file, _, _) = self { return file }
    return nil
  }
}

extension TitleImageSlotState {
  /// What stands under the place: whose picture it is, or that there is none.
  var title: String {
    switch self {
    case .loading: "Loading".localized
    case .failed: "Couldn't Load".localized
    case .empty: "TitleEditor_NoPicture".localized
    case .picture(let file, _, _): file.sourceName
    }
  }

  /// And its size, or what is shown instead of it.
  var detail: String? {
    switch self {
    case .loading, .failed: nil
    case .empty(let standIn): standIn.map { String(localized: "TitleEditor_ShownInstead \($0)") }
    case .picture(let file, _, let isUntagged):
      ([file.width == nil ? nil : file.sizeLabel, isUntagged ? WorkerArtworkLanguageTag.und.pickerTitle : nil]
        .compactMap { $0 }).joined(separator: " · ")
    }
  }

  var caption: String { [title, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
}

/// The files of one language in a kind's section, the one on the title first.
struct TitleImageStack: Identifiable {
  let kind: WorkerImageAdminKind
  /// `ru`, `en`, `und`, or a source's own code (`uk`, `ja`, …).
  let language: String
  /// Where a pick of this language goes. Nil: it can stand in for either language.
  let slot: TitleImageSlot?
  let files: [WorkerImageAdminCandidate]

  var id: String { "\(kind.rawValue)-\(language)" }

  var title: String {
    language == WorkerArtworkLanguageTag.und.rawValue && kind == .cover
      ? TitleImageLanguageMark.name(TitleImageLanguageMark.textless) : Self.languageName(language)
  }

  /// The places a pick can go to.
  var slots: [TitleImageSlot] { slot.map { [$0] } ?? TitleImageSlot.pair(kind) }

  /// The language's name in the app's language; TMDB's `cn` is Cantonese.
  static func languageName(_ code: String) -> String {
    if code == WorkerArtworkLanguageTag.und.rawValue { return WorkerArtworkLanguageTag.und.pickerTitle }
    // The worker files Indonesian under `ind`: `id` is the answer's own field.
    let lookup = code == "cn" ? "yue" : code == "ind" ? "id" : code
    guard let name = Locale.current.localizedString(forLanguageCode: lookup) else { return code.uppercased() }
    return name.prefix(1).uppercased() + name.dropFirst()
  }
}

/// A picture about to become the title's own, with the places it can go to.
struct TitleImagePick: Identifiable {
  let file: WorkerImageAdminCandidate
  let slots: [TitleImageSlot]

  var id: String { file.url }

  /// «Film.ru, 1000×1500».
  var message: String {
    [TitleImageSource.name(file.source ?? "tmdb"), file.sizeLabel].joined(separator: ", ")
  }
}

@Observable
@MainActor
final class TitleImagePickerModel {
  enum Phase: Equatable {
    case loading
    case loaded
    case failed(String)
  }

  /// Every kind, in the order the overview shows them.
  static let allKinds: [WorkerImageAdminKind] = [.backdrop, .logo, .poster, .cover]

  private let target: TitleImagePickerTarget
  private let client: WorkerImageAdminClient?
  private let userLanguage: WorkerArtworkLanguageTag
  /// Preview / fixture: a write is only shown, there is no worker behind it.
  private let isRehearsal: Bool

  private var phases: [WorkerImageAdminKind: Phase] = [:]
  private var catalogs: [WorkerImageAdminKind: WorkerImageAdminCatalog] = [:] { didSet { listedStacks = [:] } }
  /// Each section's lists before the filters: sorted once, not by every chip and tile that asks.
  @ObservationIgnored private var listedStacks: [WorkerImageAdminKind: [TitleImageStack]] = [:]
  /// The source picked per section; none = everywhere.
  private var sourceFilters: [WorkerImageAdminKind: String] = [:]
  /// The language picked per section; none = all of them.
  private var languageFilters: [WorkerImageAdminKind: String] = [:]
  /// «Select» is on: a press marks a picture instead of asking to make it the main one, and the
  /// marked ones get their language together (Sasha 2027-01-01).
  private(set) var isSelecting = false
  /// The marked files, in the order they were marked.
  private(set) var selected: [WorkerImageAdminCandidate] = [] {
    didSet { selectedKeys = Set(selected.map { Self.fileKey($0.url) }) }
  }
  private var selectedKeys = Set<String>()
  /// Picked here and on its way to the worker: shown in its place at once.
  private var sent: [TitleImageSlot: WorkerImageAdminCandidate] = [:] { didSet { listedStacks = [:] } }

  /// A write is running. One at a time: each rewrites the title's document in the worker.
  private(set) var isSaving = false
  private(set) var saveError: String?
  /// What became of the last change.
  var notice: HudToast?
  /// «Make it the main one?»
  var pick: TitleImagePick?
  /// The place a picture's link is being typed for.
  var linking: TitleImageSlot?

  /// The worker changed: the title's page is behind.
  @ObservationIgnored var onChanged: () -> Void = {}

  @ObservationIgnored private var queue: [WorkerImageAdminKind] = []
  @ObservationIgnored private var loader: Task<Void, Never>?
  @ObservationIgnored private var isClosed = false

  init(target: TitleImagePickerTarget,
       client: WorkerImageAdminClient?,
       userLanguage: WorkerArtworkLanguageTag) {
    self.target = target
    self.client = client
    self.userLanguage = userLanguage
    isRehearsal = false
  }

  /// Preview / fixture / tests: catalogs already in hand.
  init(target: TitleImagePickerTarget,
       userLanguage: WorkerArtworkLanguageTag,
       catalogs: [WorkerImageAdminKind: WorkerImageAdminCatalog]) {
    self.target = target
    self.client = nil
    self.userLanguage = userLanguage
    self.catalogs = catalogs
    phases = catalogs.mapValues { _ in .loaded }
    isRehearsal = true
  }

  // MARK: - Loading

  /// Asks the worker for these kinds next, one after another: an answer may write what it found
  /// into the title's document, and two at once would lose one's. Kinds already here stay.
  func want(_ kinds: [WorkerImageAdminKind], again: Bool = false) {
    guard !isRehearsal, !isClosed else { return }
    guard client != nil else {
      for kind in kinds {
        phases[kind] = .failed(String(localized: "Add the worker admin token in Settings › Advanced."))
      }
      return
    }
    let missing = kinds.filter { again || catalogs[$0] == nil }
    for kind in missing where catalogs[kind] == nil { phases[kind] = .loading }
    queue = missing + queue.filter { !missing.contains($0) }
    // A write takes the queue up again when it is done.
    guard loader == nil, !isSaving, !queue.isEmpty else { return }
    loader = Task {
      while !queue.isEmpty, !isSaving, !Task.isCancelled { await load(queue.removeFirst()) }
      loader = nil
    }
  }

  /// The editor is gone: nothing more to look for.
  func close() {
    isClosed = true
    queue = []
    loader?.cancel()
  }

  /// False: the list this device has is the one from before.
  @discardableResult
  private func load(_ kind: WorkerImageAdminKind) async -> Bool {
    guard let client else { return false }
    do {
      let imdb = target.imdb.map { TMDBIDFormatter.imdbString(from: $0) }
      let catalog = try await client.catalog(kinopubID: target.kinopubID, kind: kind, imdb: imdb,
                                             sources: true, language: kind.picksPerLanguage ? userLanguage : nil)
      withAnimation {
        catalogs[kind] = catalog
        phases[kind] = .loaded
      }
      // This device's cards and page were fetched before the worker last changed the pictures
      // («Курс на Ирландию», 2026-12-14): they ask again, without a button for it.
      if let edited = catalog.editedAt, CoverArtwork.cardsPredate(edit: edited, titleID: target.kinopubID) {
        if kind.isOnCards { CoverArtwork.refreshTitle(target.kinopubID) } else { await CoverArtwork.syncWorkerEdits() }
      }
      return true
    } catch {
      guard !Task.isCancelled else { return false }
      if catalogs[kind] == nil { phases[kind] = .failed(WorkerAdminErrorText.text(error)) }
      return false
    }
  }

  func phase(for kind: WorkerImageAdminKind) -> Phase { phases[kind] ?? .loading }

  /// A section's: loaded as soon as one of its kinds is, failed when none came.
  func sectionPhase(_ kind: WorkerImageAdminKind) -> Phase {
    let all = kind.sectionKinds.map(phase(for:))
    if all.contains(.loaded) { return .loaded }
    if all.contains(.loading) { return .loading }
    return all[0]
  }

  /// The reason, when not one kind could be asked for.
  var overviewFailure: String? {
    var reason: String?
    for kind in Self.allKinds {
      guard case .failed(let message) = phase(for: kind) else { return nil }
      reason = reason ?? message
    }
    return reason
  }

  // MARK: - Places

  func state(of slot: TitleImageSlot) -> TitleImageSlotState {
    if let file = sent[slot] { return .picture(file, isPinned: true, isUntagged: false) }
    guard let catalog = catalogs[slot.kind] else {
      return phase(for: slot.kind) == .loading ? .loading : .failed
    }
    let stored = catalog.stored ?? []
    guard slot.kind.picksPerLanguage else {
      guard let asset = stored.first(where: { $0.pinned == true }) ?? stored.first(where: { Self.code($0.lang) == nil }) else {
        return .empty(standIn: nil)
      }
      return .picture(file(asset.url, kind: slot.kind, width: asset.width, height: asset.height, source: nil),
                      isPinned: asset.pinned == true, isUntagged: false)
    }
    // What a card in that language is sent: a pin, or the worker's own choice.
    let language = slot.language.rawValue
    let served = catalog.servedByLanguage[language] ?? (Self.code(catalog.served?.lang) == language ? catalog.served : nil)
    guard let served else {
      // An older worker says only what it stores.
      guard let asset = stored.first(where: { $0.lang == language && $0.pinned == true })
              ?? stored.first(where: { $0.lang == language }) else { return .empty(standIn: nil) }
      return .picture(file(asset.url, kind: slot.kind, width: asset.width, height: asset.height, source: nil),
                      isPinned: asset.pinned == true, isUntagged: false)
    }
    let code = Self.code(served.lang)
    // A picture nobody tagged hangs in the Russian place: that is where it is seen.
    guard code == language || (code == nil && slot.language == .ru) else {
      return .empty(standIn: Self.languageName(code))
    }
    let asset = stored.first { Self.fileKey($0.url) == Self.fileKey(served.url) }
    return .picture(file(served.url, kind: slot.kind, width: asset?.width, height: asset?.height, source: served.source),
                    isPinned: served.pinned == true, isUntagged: code == nil)
  }

  private static func languageName(_ code: String?) -> String {
    code.map(TitleImageStack.languageName) ?? WorkerArtworkLanguageTag.und.pickerTitle
  }

  /// A language tag, nil for none.
  private static func code(_ lang: String?) -> String? {
    lang.flatMap { $0.isEmpty || $0 == WorkerArtworkLanguageTag.und.rawValue ? nil : $0 }
  }

  /// The file as the lists have it, with its source, size and small copy; else what is known.
  private func file(_ url: String, kind: WorkerImageAdminKind, width: Int?, height: Int?,
                    source: String?) -> WorkerImageAdminCandidate {
    let key = Self.fileKey(url)
    for kind in kind.sectionKinds {
      if let listed = catalogs[kind].map(Self.files(of:))?.first(where: { Self.fileKey($0.url) == key }) { return listed }
    }
    return WorkerImageAdminCandidate(url: url, lang: nil, from: nil, width: width, height: height, vote: nil, pick: nil,
                                     source: source ?? (url.contains("image.tmdb.org") ? "tmdb" : ""))
  }

  // MARK: - A section's files

  private static func files(of catalog: WorkerImageAdminCatalog) -> [WorkerImageAdminCandidate] {
    catalog.ru + catalog.en + catalog.und + catalog.extraLanguageSections.flatMap(\.files)
  }

  /// Everything the sources have for a section, by language: Russian, English, without a
  /// language, then the rest by name. A file is listed once. Only what the filters let through.
  func stacks(for kind: WorkerImageAdminKind) -> [TitleImageStack] {
    let source = sourceFilter(for: kind), language = languageFilter(for: kind)
    return allStacks(for: kind).compactMap { stack in
      guard language == nil || stack.language == language else { return nil }
      guard let source else { return stack }
      let files = stack.files.filter { Self.source(of: $0) == source }
      return files.isEmpty ? nil : TitleImageStack(kind: stack.kind, language: stack.language, slot: stack.slot, files: files)
    }
  }

  private func allStacks(for kind: WorkerImageAdminKind) -> [TitleImageStack] {
    // Read before the kept lists, so that a view that got those is still told of a change.
    _ = (catalogs.count, sent.count)
    let section = kind.sectionKinds[0]
    if let listed = listedStacks[section] { return listed }
    let stacks = sortedStacks(for: section)
    listedStacks[section] = stacks
    return stacks
  }

  private func sortedStacks(for kind: WorkerImageAdminKind) -> [TitleImageStack] {
    let catalogs = kind.sectionKinds.compactMap { self.catalogs[$0] }
    guard !catalogs.isEmpty else { return [] }
    let section = kind.sectionKinds[0]
    let chosen = Set(TitleImageSlot.slots(of: kind).compactMap { state(of: $0).file.map { Self.fileKey($0.url) } })
    var listed = Set<String>()
    func stack(_ language: String, slot: TitleImageSlot?,
               _ files: (WorkerImageAdminCatalog) -> [WorkerImageAdminCandidate]) -> TitleImageStack? {
      let own = Self.ranked(catalogs.flatMap(files)).filter { listed.insert(Self.fileKey($0.url)).inserted }
      guard !own.isEmpty else { return nil }
      return TitleImageStack(kind: section, language: language, slot: slot,
                             files: own.filter { chosen.contains(Self.fileKey($0.url)) }
                               + own.filter { !chosen.contains(Self.fileKey($0.url)) })
    }
    let own = [
      stack("ru", slot: TitleImageSlot(kind: section, language: .ru), \.ru),
      stack("en", slot: TitleImageSlot(kind: section, language: .en), \.en),
      stack("und", slot: section == .cover ? .backdrop : nil, \.und),
    ]
    let codes = Set(catalogs.flatMap(\.extra.keys))
      .sorted { TitleImageStack.languageName($0).localizedStandardCompare(TitleImageStack.languageName($1)) == .orderedAscending }
    return (own + codes.map { code in stack(code, slot: nil) { $0.extra[code] ?? [] } }).compactMap { $0 }
  }

  private static func source(of file: WorkerImageAdminCandidate) -> String { file.source ?? "tmdb" }

  /// The picture is one of the title's own now.
  func isChosen(_ file: WorkerImageAdminCandidate, kind: WorkerImageAdminKind) -> Bool {
    TitleImageSlot.slots(of: kind).contains { slot in
      state(of: slot).file.map { Self.fileKey($0.url) == Self.fileKey(file.url) } ?? false
    }
  }

  /// The source the section is narrowed to. Nil also when none of its files are in the chosen
  /// language: two filters never leave an empty grid.
  func sourceFilter(for kind: WorkerImageAdminKind) -> String? {
    guard let source = sourceFilters[kind.sectionKinds[0]],
          sourceChips(for: kind).contains(where: { $0.source == source }) else { return nil }
    return source
  }

  func setSourceFilter(_ source: String?, for kind: WorkerImageAdminKind) {
    sourceFilters[kind.sectionKinds[0]] = source
  }

  /// The language the section is narrowed to, by its list's code. Nil also once the last picture
  /// of that language was filed under another.
  func languageFilter(for kind: WorkerImageAdminKind) -> String? {
    guard let language = languageFilters[kind.sectionKinds[0]],
          allStacks(for: kind).contains(where: { $0.language == language }) else { return nil }
    return language
  }

  func setLanguageFilter(_ language: String?, for kind: WorkerImageAdminKind) {
    languageFilters[kind.sectionKinds[0]] = language
  }

  /// The languages a section has pictures in, as the grid orders them, with how many.
  func languageChoices(for kind: WorkerImageAdminKind) -> [TitleImageLanguageChoice] {
    allStacks(for: kind).map { TitleImageLanguageChoice(code: $0.language, name: $0.title, count: $0.files.count) }
  }

  /// The sources with files in a section, in the worker's order, with how many each gave in the
  /// chosen language.
  func sourceChips(for kind: WorkerImageAdminKind) -> [TitleImageSourceChip] {
    let language = languageFilter(for: kind)
    var counts: [String: Int] = [:]
    for file in allStacks(for: kind).filter({ language == nil || $0.language == language }).flatMap(\.files) {
      counts[Self.source(of: file), default: 0] += 1
    }
    let order = kind.sectionKinds.compactMap { self.catalogs[$0] }.flatMap(\.sources).map(\.id)
    return counts.keys.sorted { lhs, rhs in
      let l = order.firstIndex(of: lhs) ?? .max, r = order.firstIndex(of: rhs) ?? .max
      return l != r ? l < r : lhs < rhs
    }
    .map { TitleImageSourceChip(source: $0, count: counts[$0] ?? 0) }
  }

  /// How many pictures a section has, whatever the filters. Nil until all of it has come.
  func count(for kind: WorkerImageAdminKind) -> Int? {
    guard kind.sectionKinds.allSatisfy({ catalogs[$0] != nil }) else { return nil }
    return allStacks(for: kind).reduce(0) { $0 + $1.files.count }
  }

  /// The title's original language, as the worker names it.
  func originalLanguage(kind: WorkerImageAdminKind) -> String? {
    kind.sectionKinds.lazy.compactMap { self.catalogs[$0]?.originalLanguage }.first
  }

  func isLanguageCorrected(_ file: WorkerImageAdminCandidate, kind: WorkerImageAdminKind) -> Bool {
    kind.sectionKinds.contains { catalogs[$0]?.overridden.contains(file.url) == true }
  }

  // MARK: - Selection

  /// «Chosen: 3».
  var selectionTitle: String { "\("TitleEditor_Chosen".localized): \(selected.count)" }

  func startSelecting() {
    guard !refusesWhileSaving() else { return }
    selected = []
    isSelecting = true
  }

  func endSelecting() {
    isSelecting = false
    selected = []
  }

  func isSelected(_ file: WorkerImageAdminCandidate) -> Bool {
    selectedKeys.contains(Self.fileKey(file.url))
  }

  func toggle(_ file: WorkerImageAdminCandidate) {
    guard isSelecting, !refusesWhileSaving() else { return }
    if isSelected(file) {
      selected.removeAll { Self.fileKey($0.url) == Self.fileKey(file.url) }
    } else {
      selected.append(file)
    }
  }

  /// Everything the filters show. What was marked under another filter stays marked.
  func selectAll(of kind: WorkerImageAdminKind) {
    guard !refusesWhileSaving() else { return }
    let more = stacks(for: kind).flatMap(\.files).filter { !isSelected($0) }
    selected.append(contentsOf: more)
  }

  func isAllSelected(of kind: WorkerImageAdminKind) -> Bool {
    stacks(for: kind).allSatisfy { $0.files.allSatisfy(isSelected) }
  }

  /// «Image Language» for the marked pictures: one save for all of them.
  func selectionMark(kind: WorkerImageAdminKind) -> TitleImageLanguageMark {
    TitleImageLanguageMark(
      current: nil,
      isCorrected: selected.contains { isLanguageCorrected($0, kind: kind) },
      original: originalLanguage(kind: kind),
      set: { [weak self] correction in
        Task { await self?.setLanguage(self?.selected ?? [], correction: correction, kind: kind) }
      }
    )
  }

  /// A save went through: the marked pictures are done with, but for those it left out.
  private func finishSelection(without failed: [String]) {
    guard isSelecting else { return }
    let kept = Set(failed.map(Self.fileKey))
    selected = selected.filter { kept.contains(Self.fileKey($0.url)) }
    if selected.isEmpty { endSelecting() }
  }

  // MARK: - Changes

  /// A press on a listed picture: asks whether to make it the main one.
  func ask(_ file: WorkerImageAdminCandidate, in stack: TitleImageStack) {
    guard !refusesWhileSaving() else { return }
    let slots = stack.slots
    if slots.count == 1, case .picture(let current, true, _) = state(of: slots[0]),
       Self.fileKey(current.url) == Self.fileKey(file.url) {
      notice = HudToast(systemImage: "checkmark", title: "TitleEditor_AlreadyMain".localized)
      return
    }
    pick = TitleImagePick(file: file, slots: slots)
  }

  /// Opens the link entry of a place.
  func askLink(for slot: TitleImageSlot) {
    guard !refusesWhileSaving() else { return }
    linking = slot
  }

  private func refusesWhileSaving() -> Bool {
    guard isSaving else { return false }
    notice = HudToast(systemImage: "hourglass", title: String(localized: "Wait for the save to finish, then try again."))
    return true
  }

  /// Pins the file in its place: it replaces every file of its language in the worker (a
  /// backdrop, all backdrops).
  @discardableResult
  func makeMain(_ file: WorkerImageAdminCandidate, in slot: TitleImageSlot) async -> Bool {
    guard !refusesWhileSaving() else { return false }
    withAnimation { sent[slot] = file }
    return await write([slot.kind], in: slot) { [target] client in
      _ = try await client.pick(kinopubID: target.kinopubID, kind: slot.kind, url: file.url,
                                language: slot.kind.picksPerLanguage ? slot.language : nil,
                                width: file.width, height: file.height)
      return nil
    }
  }

  /// Pins a file by its address, for when the lists have nothing usable. An image.tmdb.org
  /// address is stored at its original size whatever size it names.
  @discardableResult
  func pinLink(_ raw: String, in slot: TitleImageSlot) async -> Bool {
    guard let url = Self.normalizedLink(raw) else {
      fail(String(localized: "Paste an https link to an image."))
      return false
    }
    return await makeMain(WorkerImageAdminCandidate(url: url, lang: nil, from: nil, width: nil, height: nil, vote: nil,
                                                    pick: nil, source: "admin"), in: slot)
  }

  /// Uploads the picture to the worker and pins it in its place, like a link.
  @discardableResult
  func upload(_ image: TitleImageUpload, in slot: TitleImageSlot) async -> Bool {
    guard !refusesWhileSaving() else { return false }
    return await write([slot.kind], in: slot) { [target] client in
      _ = try await client.upload(kinopubID: target.kinopubID, kind: slot.kind, data: image.data,
                                  contentType: image.contentType,
                                  language: slot.kind.picksPerLanguage ? slot.language : nil,
                                  width: image.width, height: image.height)
      return nil
    }
  }

  /// Files the pictures under another language in the worker, all in one save: they leave their
  /// places, and the title's pictures follow on every device. A wide picture moves between cover
  /// and backdrop with it.
  @discardableResult
  func setLanguage(_ files: [WorkerImageAdminCandidate],
                   correction: WorkerImageAdminClient.LanguageCorrection,
                   kind: WorkerImageAdminKind) async -> Bool {
    guard !files.isEmpty, !refusesWhileSaving() else { return false }
    let done = files.count == 1 ? "TitleEditor_LanguageSaved".localized
      : String.localizedStringWithFormat("TitleEditor_LanguageSavedCount".localized, files.count)
    let saved = await write(kind.sectionKinds, in: nil, done: done) { [target] client in
      let answer = try await client.setLanguage(kinopubID: target.kinopubID, urls: files.map(\.url), correction: correction)
      let failed = answer.failed ?? []
      self.finishSelection(without: failed)
      guard !failed.isEmpty else { return nil }
      return HudToast(systemImage: "exclamationmark.triangle",
                      title: String.localizedStringWithFormat("TitleEditor_LanguageFailedCount".localized, failed.count))
    }
    if saved, isRehearsal { finishSelection(without: []) }
    return saved
  }

  /// One write to the worker, then the lists it changed again. The kinds still on their way
  /// wait: an answer in the middle could put the document from before the write back.
  /// `work` may say something else than `done`.
  private func write(_ kinds: [WorkerImageAdminKind], in slot: TitleImageSlot?, done: String? = nil,
                     _ work: @MainActor (WorkerImageAdminClient) async throws -> HudToast?) async -> Bool {
    isSaving = true
    saveError = nil
    defer {
      isSaving = false
      want(queue)
    }
    var done = HudToast(systemImage: "checkmark", title: done
                        ?? slot.map { String(localized: "TitleEditor_SlotSaved \($0.name)") } ?? "")
    if isRehearsal {
      try? await Task.sleep(for: .seconds(1))
      notice = done
      return true
    }
    await loader?.value
    guard let client else { return false }
    do {
      if let said = try await work(client) { done = said }
    } catch {
      if let slot { withAnimation { sent[slot] = nil } }
      fail(WorkerAdminErrorText.text(error))
      return false
    }
    CoverArtwork.refreshTitle(target.kinopubID)
    onChanged()
    notice = done
    var isFresh = true
    for kind in kinds where !isClosed { isFresh = await load(kind) && isFresh }
    // Without the new list the place keeps what was sent: that is what the worker has.
    if isFresh, let slot { withAnimation { sent[slot] = nil } }
    return true
  }

  /// Work on the title's document elsewhere in the editor (ids that resolve it again), with no
  /// list being read or picture being written meanwhile. The lists are read again after it.
  func exclusively(_ work: @MainActor () async -> Void) async {
    while isSaving { try? await Task.sleep(for: .milliseconds(200)) }
    isSaving = true
    await loader?.value
    await work()
    isSaving = false
    want(Self.allKinds, again: true)
  }

  func fail(_ message: String) {
    saveError = message
    notice = HudToast(systemImage: "exclamationmark.triangle", title: message)
  }

  // MARK: - Files

  static func normalizedLink(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var components = URLComponents(string: trimmed),
          components.scheme?.lowercased() == "https",
          let host = components.host, !host.isEmpty else { return nil }
    if host.lowercased() == "image.tmdb.org" {
      // /t/p/w500/abc.png → /t/p/original/abc.png
      var parts = components.path.split(separator: "/", omittingEmptySubsequences: false)
      if parts.count >= 5, parts[1] == "t", parts[2] == "p" {
        parts[3] = "original"
        components.path = parts.joined(separator: "/")
      }
    }
    return components.url?.absoluteString
  }

  /// `…/t/p/original/abc.svg` and `…/abc.png` are one TMDB file. Other sources keep
  /// the whole address: Kinopoisk's files all end in `/orig`.
  static func fileKey(_ url: String) -> String {
    guard let parsed = URL(string: url), parsed.host?.lowercased() == "image.tmdb.org" else { return url }
    return (parsed.lastPathComponent as NSString).deletingPathExtension
  }

  /// Most votes first (usually the right one), then likes, then the larger file.
  static func ranked(_ files: [WorkerImageAdminCandidate]) -> [WorkerImageAdminCandidate] {
    files.sorted { lhs, rhs in
      let lv = lhs.vote ?? 0, rv = rhs.vote ?? 0
      if lv != rv { return lv > rv }
      let lc = lhs.votes ?? 0, rc = rhs.votes ?? 0
      if lc != rc { return lc > rc }
      return (lhs.width ?? 0) > (rhs.width ?? 0)
    }
  }
}

// MARK: - Questions

extension View {
  /// What a press or a menu on the title's pictures asks, on every platform: «Make it the main
  /// one?», a picture's link, and then the spinner and the word of success.
  func titleImageQuestions(_ model: TitleImagePickerModel) -> some View {
    modifier(TitleImageQuestions(model: model))
  }
}

private struct TitleImageQuestions: ViewModifier {
  @Bindable var model: TitleImagePickerModel
  @State private var linkText = ""

  func body(content: Content) -> some View {
    content
      .choiceAlert("TitleEditor_MakeMainAsk".localized, isPresented: isPresented(\.pick), presenting: model.pick) { pick in
        let single = pick.slots.count == 1
        return pick.slots.map { slot in
          ChoiceAlertAction(single ? "TitleEditor_MakeMain".localized : slot.name) {
            Task { await model.makeMain(pick.file, in: slot) }
          }
        } + [ChoiceAlertAction("Cancel".localized, role: .cancel)]
      } message: { pick in
        pick.slots.count == 1 ? "\(pick.slots[0].name). \(pick.message)" : pick.message
      }
      // Apart from the question above: two alerts on one view, and only the last one shows.
      .background {
        Color.clear
          .choiceAlert(model.linking?.name ?? "", isPresented: isPresented(\.linking), presenting: model.linking,
                       urlField: ChoiceAlertURLField(prompt: "https://image.tmdb.org/t/p/original/…", text: $linkText)) { slot in
            [ChoiceAlertAction("TitleEditor_MakeMain".localized) {
              let link = linkText
              Task { await model.pinLink(link, in: slot) }
            },
             ChoiceAlertAction("Cancel".localized, role: .cancel)]
          } message: { _ in "TitleEditor_LinkMessage".localized }
      }
      .onChange(of: model.linking) { _, slot in if slot != nil { linkText = "" } }
      .overlay(alignment: .topTrailing) {
        ZStack {
          if model.isSaving {
            HStack(spacing: 12) {
              ProgressView()
              Text("TitleEditor_Saving")
            }
            .font(.callout)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: Capsule())
            .padding(savingInset)
#if os(iOS) || os(visionOS)
            // Under the sheet's bar: its trailing button is «Select» or «Cancel».
            .padding(.top, 52)
#endif
            .transition(.opacity)
          }
        }
        .animation(.default, value: model.isSaving)
        .allowsHitTesting(false)
      }
      .hudToast($model.notice)
  }

#if os(tvOS)
  private let savingInset: CGFloat = 40
#else
  private let savingInset: CGFloat = 12
#endif

  private func isPresented<Value>(_ path: ReferenceWritableKeyPath<TitleImagePickerModel, Value?>) -> Binding<Bool> {
    Binding(get: { model[keyPath: path] != nil }, set: { if !$0 { model[keyPath: path] = nil } })
  }
}

// MARK: - Presentation helpers

/// What a tile's «Image Language» menu shows and does.
struct TitleImageLanguageMark {
  /// The language the picker lists the file under; nil = no lettering.
  let current: String?
  /// An admin already filed it there (the menu then offers the source's own tag back).
  let isCorrected: Bool
  /// The title's original language (Sasha 2026-12-13: a Polish one-sheet the source called
  /// Russian goes there and leaves the ru / en ladder).
  var original: String? = nil
  let set: (WorkerImageAdminClient.LanguageCorrection) -> Void

  /// The picker's tag for «no text».
  static let textless = "none"

  /// Russian, English, the title's original language, the file's own other language when it
  /// has one, and no text.
  var choices: [String] {
    var codes = ["ru", "en"]
    if let original, !codes.contains(original) { codes.append(original) }
    if let current, !codes.contains(current) { codes.append(current) }
    return codes + [Self.textless]
  }

  func choose(_ code: String) {
    set(code == Self.textless ? .textless : .language(code))
  }

  static func name(_ code: String) -> String {
    if code == textless { return String(localized: "No Text") }
    return TitleImageStack.languageName(code)
  }
}

extension TitleImagePickerModel {
  /// The «Image Language» menu of a picture. `language`: the list or the place it is in, when
  /// the file itself does not say.
  func languageMark(for file: WorkerImageAdminCandidate, kind: WorkerImageAdminKind,
                    language: String? = nil) -> TitleImageLanguageMark {
    let known = file.lang ?? language
    return TitleImageLanguageMark(
      current: known.flatMap { $0 == WorkerArtworkLanguageTag.und.rawValue ? nil : $0 },
      isCorrected: isLanguageCorrected(file, kind: kind),
      original: originalLanguage(kind: kind),
      // Weak: on macOS 27 SwiftUI keeps a context menu that was opened, with what its actions hold.
      set: { [weak self] correction in Task { await self?.setLanguage([file], correction: correction, kind: kind) } }
    )
  }
}

extension WorkerArtworkLanguageTag {
  /// "Russian" / "English" in the app's language; "No Language" for textless files.
  var pickerTitle: String {
    switch self {
    case .und:
      return String(localized: "No Language")
    case .ru, .en:
      let name = Locale.current.localizedString(forLanguageCode: rawValue) ?? rawValue
      return name.prefix(1).uppercased() + name.dropFirst()
    }
  }
}

extension WorkerImageAdminCandidate {
  /// TMDB serves every width for every kind; the grid asks for a small one, not `original`.
  /// Other sources send their own small copy. `large`: the overview's backdrop, as wide as the page.
  func previewURL(kind: WorkerImageAdminKind, large: Bool = false) -> URL? {
    if !large, let preview, let url = URL(string: preview) { return url }
    let width = large ? "w1280" : kind == .logo ? "w500" : "w780"
    return URL(string: url.replacingOccurrences(of: "/t/p/original/", with: "/t/p/\(width)/"))
  }

  var voteLabel: String {
    (vote ?? 0).formatted(.number.precision(.fractionLength(1)))
  }

  var isVector: Bool { from?.lowercased() == "svg" }

  var sourceName: String { TitleImageSource.name(source ?? "tmdb") }
}

struct TitleImageSourceChip: Identifiable {
  let source: String
  let count: Int

  var id: String { source }
}

/// A language of a section's filter.
struct TitleImageLanguageChoice: Identifiable {
  /// `TitleImageStack.language`.
  let code: String
  let name: String
  let count: Int

  var id: String { code }
}
