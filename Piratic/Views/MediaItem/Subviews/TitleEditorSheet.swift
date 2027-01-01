//
//  TitleEditorSheet.swift
//  Piratic
//
//  The admin's title editor: one window for a title's pictures, ids and texts, in place of the
//  separate «Change Images» and «Title IDs» sheets (Sasha 2026-12-27: «с сайдбаром слева и всеми
//  картинками справа… а в сайдбаре слева и картинки можно было бы менять и идентификаторы… и
//  описание/детали»). Sections on the left, the section's content on the right. It opens on
//  «Overview», every picture the title has now. Pictures change at once (`TitleImagePickerModel`);
//  Save is for ids and texts, and what is changed in one section stays while another is open. On
//  Apple TV it is a full-screen page built from «Моё»'s own parts (`TitleEditorTVPage`).
//

import SwiftUI
import PiraticMetadata
import PiraticUI

enum TitleEditorSection: Hashable, Identifiable {
  /// What the worker knows of the title, and its texts.
  case info
  case ids
  /// Every picture the title has now.
  case overview
  /// A kind's pictures. `.cover` holds the backdrop too (`sectionKinds`).
  case image(WorkerImageAdminKind)

  struct Group: Identifiable {
    let id: String
    let title: LocalizedStringKey
    let sections: [TitleEditorSection]
  }

  static var groups: [Group] {
    [Group(id: "data", title: "TitleEditor_Data", sections: [.info, .ids]),
     Group(id: "pictures", title: "Pictures", sections: [.overview, .image(.logo), .image(.poster), .image(.cover)])]
  }

  static var all: [TitleEditorSection] { groups.flatMap(\.sections) }

  /// A row of the title page's «…»: each opens the editor on its own section (Sasha 2027-01-01:
  /// «разнеси как несколько пунктов… чтобы сразу открывать нужный раздел»). The pictures are one
  /// row, on their overview.
  struct MenuRow: Identifiable {
    let section: TitleEditorSection
    let title: String
    let systemImage: String
    var id: String { section.id }
  }

  static var menuRows: [MenuRow] {
    [MenuRow(section: .info, title: TitleEditorSection.info.title, systemImage: TitleEditorSection.info.systemImage),
     MenuRow(section: .ids, title: TitleEditorSection.ids.title, systemImage: TitleEditorSection.ids.systemImage),
     MenuRow(section: .overview, title: "Pictures".localized, systemImage: "photo.on.rectangle")]
  }

  var id: String {
    switch self {
    case .info: "info"
    case .ids: "ids"
    case .overview: "overview"
    case .image(let kind): kind.sectionKinds[0].rawValue
    }
  }

  init?(id: String) {
    let id = id == WorkerImageAdminKind.backdrop.rawValue ? WorkerImageAdminKind.cover.rawValue : id
    guard let section = Self.all.first(where: { $0.id == id }) else { return nil }
    self = section
  }

  /// The section of a kind's pictures.
  static func pictures(_ kind: WorkerImageAdminKind) -> TitleEditorSection { .image(kind.sectionKinds[0]) }

  /// Pictures change at once; the other sections have a Save.
  var isPictures: Bool {
    switch self {
    case .overview, .image: true
    case .info, .ids: false
    }
  }

  var title: String {
    switch self {
    case .info: "TitleEditor_Information".localized
    case .ids: "Title IDs".localized
    case .overview: "TitleEditor_Overview_Pictures".localized
    case .image(.logo): "Logo".localized
    case .image(.poster): "Poster".localized
    case .image(.cover), .image(.backdrop): "TitleEditor_CoverAndBackdrop".localized
    }
  }

  var systemImage: String {
    switch self {
    case .info: "info.circle"
    case .ids: "number"
    case .overview: "square.grid.2x2"
    case .image(.logo): "textformat"
    case .image(.poster): "rectangle.portrait"
    case .image(.cover), .image(.backdrop): "photo"
    }
  }

  /// DEBUG `-PIRATICOpenImagePicker overview|logo|poster|cover|ids|info`: the title page opens
  /// the editor on that section once it has loaded.
  static var launch: TitleEditorSection? {
#if DEBUG
    UserDefaults.standard.string(forKey: "PIRATICOpenImagePicker").flatMap(TitleEditorSection.init(id:))
#else
    nil
#endif
  }
}

/// What the editor holds: every section's state and the one Save.
@Observable
@MainActor
final class TitleEditorModel {
  let target: TitleImagePickerTarget
  let images: TitleImageRoute
  let pictures: TitleImagePickerModel
  let ids: TitleIDsModel
  let details: TitleDetailsModel
  let report: TitleReportModel

  /// The section on screen.
  private(set) var section: TitleEditorSection
  /// The list's row. Nil on an iPhone that is back at the list, so any row opens again.
  var selection: TitleEditorSection? {
    didSet {
      // Marked pictures belong to the section they were marked in.
      if selection != oldValue { pictures.endSelecting() }
      if let selection { section = selection }
    }
  }
  private(set) var isSaving = false

  /// After the worker changed: drop the device's copies of the title and reload its page.
  @ObservationIgnored private let onSaved: () async -> Void
  /// The page is behind what was saved here.
  @ObservationIgnored private var pageIsBehind = false
  /// The title is being resolved again from its new IMDb or TMDB id.
  @ObservationIgnored private var resolving: Task<Void, Never>?

  init(target: TitleImagePickerTarget, images: TitleImageRoute, ids: TitleIDsModel,
       pictures: TitleImagePickerModel? = nil, details: TitleDetailsModel? = nil, report: TitleReportModel? = nil,
       onSaved: @escaping () async -> Void = {}) {
    self.target = target
    self.images = images
    self.ids = ids
    self.pictures = pictures ?? TitleImagePickerModel(
      target: target,
      client: WorkerImageAdminTokenStore.client(proxyBaseURL: images.baseURL),
      userLanguage: images.language == "en" ? .en : .ru)
    self.details = details ?? TitleDetailsModel(target: target, images: images)
    self.report = report ?? TitleReportModel(target: target, images: images)
    self.onSaved = onSaved
    section = target.section ?? .overview
    // Without one the list shows on an iPhone; beside the content the sheet marks the row.
    selection = target.section
    self.pictures.onChanged = { [weak self] in self?.pageIsBehind = true }
    // Ids found while the sheet was open bring scores and rows of «Где смотреть» without a Save
    // (Sasha 2026-12-30: «сам нашел в момент как я зашел на идентификаторы но не обновил оценку»).
    ids.onFiled = { [weak self] in self?.pageIsBehind = true }
  }

  /// Ids or texts that wait for Save.
  var hasChanges: Bool { ids.hasChanges || details.hasChanges }

  var canSave: Bool { !isBusy && (ids.canSave || details.hasChanges) }

  var isBusy: Bool { isSaving || ids.isSaving || details.isSaving }

  /// How many pictures the sources gave a section, once they have answered.
  func count(for section: TitleEditorSection) -> Int? {
    if case .image(let kind) = section { pictures.count(for: kind) } else { nil }
  }

  /// Saves the ids and the texts that changed. False: one of them failed, and the editor is on it.
  func save() async -> Bool {
    guard !isBusy else { return false }
    isSaving = true
    defer { isSaving = false }
    if details.hasChanges {
      guard await details.save() else { return stop(at: .info) }
      pageIsBehind = true
    }
    if ids.canSave {
      guard let saved = await ids.save() else { return stop(at: .ids) }
      pageIsBehind = true
      if saved.resolvesAgain { resolveAgain(saved) }
    }
    Task { await report.load(again: true) }
    return true
  }

  private func stop(at section: TitleEditorSection) -> Bool {
    selection = section
    return false
  }

  /// The editor is gone: the slow part of a save runs behind it, and the page catches up.
  func finish() {
    pictures.close()
    guard pageIsBehind || pictures.isSaving || resolving != nil else { return }
    Task {
      await resolving?.value
      // A picture sent just before the editor closed is still on its way.
      while pictures.isSaving { try? await Task.sleep(for: .milliseconds(200)) }
      guard pageIsBehind else { return }
      pageIsBehind = false
      // The worker's card answers with max-age=60; without this the reload below reads
      // the card from before the save, and the scores stay as they were.
      URLCache.shared.removeAllCachedResponses()
      RatingsBundleClient.noteIDsChanged()
      await AppContext.shared.metadataService.catalogTitles?.forgetNames()
      await onSaved()
    }
  }

  /// The admin's own picks stay; the pictures are listed again from the new ids.
  private func resolveAgain(_ saved: TitleIDsModel.Saved) {
    resolving = Task {
      await pictures.exclusively { [target, images] in
        _ = try? await WorkerImageAdminTokenStore.client(proxyBaseURL: images.baseURL)?
          .refresh(kinopubID: target.kinopubID, kind: .logo, imdb: saved.imdb, kinopoisk: saved.kinopoisk)
      }
      // This title's cards ask for the new pictures; every other title keeps its own.
      CoverArtwork.refreshTitle(target.kinopubID)
    }
  }
}

extension TitleImagePickerTarget {
  /// The ids a card carries, for the Title IDs section.
  var knownIDs: [String: String] {
    var ids: [String: String] = [:]
    if let imdb, imdb > 0 { ids["imdb"] = TMDBIDFormatter.imdbString(from: imdb) }
    if let kinopoisk, kinopoisk > 0 { ids["kinopoisk"] = String(kinopoisk) }
    return ids
  }
}

extension View {
  /// Presents the title editor: a sheet, on Apple TV a full-screen page.
  func titleEditor(item: Binding<TitleImagePickerTarget?>,
                   model: @escaping (TitleImagePickerTarget) -> TitleEditorModel) -> some View {
#if os(tvOS)
    fullScreenCover(item: item) { target in
      TitleEditorTVPage(model: model(target))
    }
#else
    sheet(item: item) { target in
      TitleEditorSheet(model: model(target))
        // On the dark title page (its rows' cards) the sheet would inherit forced dark.
        .unforcingColorScheme()
    }
#endif
  }
}

#if !os(tvOS)
struct TitleEditorSheet: View {
  @State private var model: TitleEditorModel
  /// The column an iPhone shows: the list, unless the editor was opened on a section.
  @State private var compactColumn: NavigationSplitViewColumn
  @State private var columns = NavigationSplitViewVisibility.all
  @Environment(\.dismiss) private var dismiss
#if os(iOS) || os(visionOS)
  @Environment(\.horizontalSizeClass) private var sizeClass
#endif

  init(model: TitleEditorModel) {
    _model = State(initialValue: model)
    _compactColumn = State(initialValue: model.target.section == nil ? .sidebar : .detail)
  }

  private var isCompact: Bool {
#if os(iOS) || os(visionOS)
    sizeClass == .compact
#else
    false
#endif
  }

  var body: some View {
    NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $compactColumn) {
      sidebar
        .toolbar(removing: .sidebarToggle)
        .navigationSplitViewColumnWidth(Self.sidebarWidth)
    } detail: {
      NavigationStack {
        detail
      }
    }
    .navigationSplitViewStyle(.balanced)
    // Beside the content the open section's row is marked, also after an iPhone's list or a
    // narrow Split View has let it go.
    .onChange(of: isCompact, initial: true) {
      if !isCompact, model.selection == nil { model.selection = model.section }
    }
    // Not the white the tabs take over a title's picture: ⓘ and the close mark vanished on the
    // light sheet (iPhone).
    .tint(.primary)
    // The tiles ask for TMDB files through this title's own route, wherever the editor opens from.
    .environment(\.titleImageRoute, model.images)
    .titleEditorErrors(model)
    .titleImageQuestions(model.pictures)
    // From any section: the counts beside the list are filled while the overview is looked at.
    .task { model.pictures.want(TitleImagePickerModel.allKinds) }
    // The scores beside the ids are the report's.
    .task { await model.report.load() }
    .interactiveDismissDisabled(model.hasChanges || model.isBusy)
    .onDisappear { model.finish() }
#if os(iOS) || os(visionOS)
    .presentationDragIndicator(.visible)
#endif
    .presentationSizing(.page)
    .macSheetFrame(width: 1_040, height: 700)
  }

#if os(macOS)
  private static let sidebarWidth: CGFloat = 210
#else
  private static let sidebarWidth: CGFloat = 260
#endif

  // MARK: - Sections

  private var sidebar: some View {
    List(selection: listSelection) {
      ForEach(TitleEditorSection.groups) { group in
        Section(group.title) {
          ForEach(group.sections) { section in
            Label(section.title, systemImage: section.systemImage)
              .badge(model.count(for: section).map { Text(verbatim: "\($0)").monospacedDigit() })
              .tag(section)
              .accessibilityIdentifier("piratic.title-editor.section.\(section.id)")
          }
        }
      }
    }
    .navigationTitle(model.target.title)
    .sheetInlineNavigationTitle()
#if os(iOS) || os(visionOS)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) { closeButton }
      // Beside the list on an iPad the button is over the section's content.
      if isCompact, model.hasChanges || model.isSaving {
        ToolbarItem(placement: .sheetTrailing) { saveButton.buttonStyle(.glassProminent) }
      }
    }
#endif
  }

  private var listSelection: Binding<TitleEditorSection?> {
    Binding(get: { model.selection }, set: { section in
#if os(macOS)
      // A click under the rows leaves the section open.
      guard section != nil else { return }
#endif
      model.selection = section
    })
  }

  // MARK: - Content

  private var detail: some View {
    VStack(alignment: .leading, spacing: 0) {
#if os(macOS)
      // A Mac sheet has no title bar.
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: model.section.title)
          .font(.title2.weight(.semibold))
        Text(verbatim: model.target.title)
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .padding(.horizontal, 20)
      .padding(.top, 20)
      .padding(.bottom, 8)
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
#endif
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
#if os(iOS) || os(visionOS)
    .navigationTitle(pictureKind != nil && model.pictures.isSelecting ? model.pictures.selectionTitle : model.section.title)
    .sheetInlineNavigationTitle()
    .toolbar {
      if let pictureKind {
        ToolbarItem(placement: .sheetTrailing) {
          if model.pictures.isSelecting {
            Button("Cancel") { model.pictures.endSelecting() }
          } else {
            TitleImageSelectButton(model: model.pictures, kind: pictureKind)
          }
        }
        if model.pictures.isSelecting {
          ToolbarItemGroup(placement: .bottomBar) {
            TitleImageSelectionBar(model: model.pictures, kind: pictureKind)
          }
        }
      }
      if showsSave {
        ToolbarItem(placement: .sheetTrailing) { saveButton.buttonStyle(.glassProminent) }
      }
    }
#else
    .sheetCloseAndSave(leading: {
      if let pictureKind, model.pictures.isSelecting {
        TitleImageSelectionBar(model: model.pictures, kind: pictureKind)
      }
    }, close: {
      // Esc leaves the selection first, then the editor.
      if model.pictures.isSelecting {
        Button("Cancel") { model.pictures.endSelecting() }
      } else {
        closeButton
      }
    }, save: { if showsSave { saveButton } })
#endif
  }

  /// The open section's kind, when it is a grid of pictures.
  private var pictureKind: WorkerImageAdminKind? {
    if case .image(let kind) = model.section { kind } else { nil }
  }

  /// Pictures have nothing to save; ids and texts changed elsewhere still do.
  private var showsSave: Bool { !model.section.isPictures || model.hasChanges || model.isSaving }

  @ViewBuilder
  private var content: some View {
    switch model.section {
    case .info:
      TitleDetailsForm(model: model.details, report: model.report)
    case .ids:
      TitleIDsForm(model: model.ids)
    case .overview:
      TitleImageOverview(model: model.pictures) { model.selection = .pictures($0) }
    case .image(let kind):
      TitleImagesPane(model: model.pictures, kind: kind)
        .id(kind)
    }
  }

  private var closeButton: some View {
    Button {
      dismiss()
    } label: {
      SheetCloseLabel()
    }
  }

  private var saveButton: some View {
    Button {
      Task {
        if await model.save() {
          dismiss()
        } else {
          // On an iPhone the failure may be in a section that is not open.
          compactColumn = .detail
        }
      }
    } label: {
      if model.isBusy {
        ProgressView()
          .controlSize(.small)
      } else {
        SheetConfirmLabel("Save Images")
      }
    }
    .tint(.accentColor)
    .disabled(!model.canSave)
    .accessibilityIdentifier("piratic.title-editor.save")
  }
}
#endif

extension View {
  /// A failed save shows over the section: at a form's end nobody saw it. The pictures say it
  /// themselves (`titleImageQuestions`).
  func titleEditorErrors(_ model: TitleEditorModel) -> some View {
    alert("TitleIDs_SaveFailed", isPresented: Binding(
      get: { model.ids.error != nil || model.details.error != nil },
      set: { if !$0 { model.ids.error = nil; model.details.error = nil } }
    )) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(verbatim: model.ids.error ?? model.details.error ?? "")
    }
  }
}

// MARK: - Preview

#if DEBUG
extension TitleImagePickerPreviewData {
  static func editor(_ section: TitleEditorSection?) -> TitleEditorModel {
    var target = irelandTarget
    target.section = section
    return TitleEditorModel(target: target, images: AppContext.shared.metadataService.images,
                            ids: ids, pictures: irelandModel, details: details, report: report)
  }
}

/// `-PIRATICImagePickerFixture YES` (`-PIRATICImagePickerSection overview|poster|logo|cover|ids|info|list`): the
/// editor over stand-in answers for «Курс на Ирландию» (kino.pub 130027), without a token. Its
/// posters changed after this device's cards were fetched: film.ru's Russian one served, cards
/// still on TMDB's English one (2026-12-14).
struct TitleImagePickerFixtureHost: ViewModifier {
  @State private var target: TitleImagePickerTarget? =
    UserDefaults.standard.bool(forKey: "PIRATICImagePickerFixture") ? TitleImagePickerPreviewData.irelandTarget : nil

  func body(content: Content) -> some View {
    content.titleEditor(item: $target) { _ in
      let asked = UserDefaults.standard.string(forKey: "PIRATICImagePickerSection") ?? "overview"
      return TitleImagePickerPreviewData.editor(TitleEditorSection(id: asked))
    }
  }
}

#if !os(tvOS)
#Preview("Title Editor") {
  Color.clear
    .sheet(isPresented: .constant(true)) {
      TitleEditorSheet(model: TitleImagePickerPreviewData.editor(.overview))
    }
}
#endif
#endif
