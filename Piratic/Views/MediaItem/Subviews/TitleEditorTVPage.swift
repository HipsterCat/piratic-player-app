//
//  TitleEditorTVPage.swift
//  Piratic
//
//  The title editor on Apple TV: a full-screen page, not a sheet, from «Моё»'s own parts, so
//  focus and scrolling are the ones there (Sasha 2026-12-27: «на твос это полноэкранная страница
//  как у подписок должна быть… буквально можно брать компоненты наших "мои"»). The list on the
//  left is `LibrarySidebar`, the pictures are a `TVPage` grid with its buttons in the header.
//

#if os(tvOS)
import SwiftUI
import PiraticMetadata
import PiraticUI

struct TitleEditorTVPage: View {
  @State private var model: TitleEditorModel
  @State private var sidebarLayout = LibrarySidebarLayout()
  @FocusState private var sidebarFocused: Bool
  @State private var showsLinkEntry = false
  /// Menu was pressed over changes that are not saved.
  @State private var asksToSave = false
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme

  init(model: TitleEditorModel) {
    _model = State(initialValue: model)
  }

  var body: some View {
    // As `LibraryShellView.libraryColumns`: the columns overlap by the room a focused row grows into.
    HStack(alignment: .top, spacing: -sidebarLayout.focusRoom) {
      sidebar
      detail
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusSection()
        .onExitCommand { sidebarFocused = true }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .ignoresSafeArea(.container, edges: [.horizontal])
    // A cover lets the page under it through, and tvOS has no background colour of its own:
    // the greys its pages stand on. On pure white the white Save button was plain text.
    .background {
      Color(white: colorScheme == .dark ? 0.12 : 0.82).ignoresSafeArea()
    }
    .titleEditorErrors(model)
    .alert("TitleEditor_SaveChanges", isPresented: $asksToSave) {
      Button("Save Images") { save() }
      Button("TitleEditor_DontSave", role: .destructive) { dismiss() }
      Button("Cancel", role: .cancel) {}
    }
    .onDisappear { model.finish() }
  }

  private var sidebar: some View {
    LibrarySidebar(
      rows: TitleEditorSection.all.map {
        LibrarySidebarRow(id: $0.id, title: $0.title, systemImage: $0.systemImage)
      },
      selection: model.section.id,
      // The size «Моё» has under the sidebar: «Описание и детали» fits whole.
      style: .compact,
      layout: $sidebarLayout,
      onSelect: { id in
        guard id != model.section.id, let section = TitleEditorSection(id: id) else { return }
        model.selection = section
      }
    )
    .frame(width: sidebarLayout.width)
    .frame(maxHeight: .infinity)
    .focusSection()
    .focused($sidebarFocused)
    .defaultFocus($sidebarFocused, true, priority: .userInitiated)
    .onExitCommand {
      if model.hasChanges { asksToSave = true } else { dismiss() }
    }
  }

  @ViewBuilder
  private var detail: some View {
    switch model.section {
    case .image(let kind):
      pictures(kind)
    case .ids:
      form { TitleIDsForm(model: model.ids) }
    case .details:
      form { TitleDetailsForm(model: model.details) }
    }
  }

  private func save() {
    Task {
      if await model.save() { dismiss() }
    }
  }

  // MARK: - Ids and texts

  private func form(@ViewBuilder _ content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack(spacing: 24) {
        Text(verbatim: model.section.title)
          .font(.title3.weight(.semibold))
        Spacer(minLength: 0)
        Button("Save Images") { save() }
          .tvMainButtonStyle()
          .disabled(!model.canSave)
      }
      content()
        .scrollClipDisabled()
    }
    .padding(.horizontal, TVHIGGrid.sideInset)
  }

  // MARK: - Pictures

  private func pictures(_ kind: WorkerImageAdminKind) -> some View {
    TVPage(
      sections: sections(kind),
      status: status(kind),
      sideInset: 0,
      accessibilityID: "piratic.page.title-editor",
      onSelect: { _, item in
        guard case .tile(let tile) = item else { return }
        select(tile.id, kind: kind)
      },
      onChipOption: { chip, option in
        switch chip {
        case Chip.source: model.pictures.setSourceFilter(option == Chip.allSources ? nil : option, for: kind)
        case Chip.link: showsLinkEntry = true
        case Chip.save: save()
        default: break
        }
      },
      onRetry: { Task { await model.pictures.load(kind, force: true) } },
      prefersFirstPosterFocus: true,
      returnsToTopOnMenu: true,
      onMenuAtTop: { sidebarFocused = true },
      contentID: kind.rawValue
    )
    .ignoresSafeArea(.container, edges: [.bottom, .trailing])
    .task(id: kind) { await model.pictures.load(kind) }
    .titleImageLinkEntry(isPresented: $showsLinkEntry, kind: kind, model: model.pictures,
                         onPinned: { model.picturePinned() })
  }

  private enum Chip {
    static let source = "title-editor.source"
    static let allSources = "all"
    static let link = "title-editor.link"
    static let save = "title-editor.save"
  }

  private func headerActions(_ kind: WorkerImageAdminKind) -> [TVPageChip] {
    var actions: [TVPageChip] = []
    let sources = model.pictures.sourceChips(for: kind)
    if sources.count > 1 {
      let picked = model.pictures.sourceFilter(for: kind)
      let options = [TVPageChip.Option(id: Chip.allSources, title: "All".localized)]
        + sources.map { TVPageChip.Option(id: $0.source, title: "\(TitleImageSource.name($0.source)) · \($0.count)") }
      actions.append(TVPageChip(id: Chip.source, title: picked.map(TitleImageSource.name) ?? "Source".localized,
                                systemImage: "line.3.horizontal.decrease",
                                menu: .init(options: options, selectedID: picked ?? Chip.allSources),
                                isActive: picked != nil))
    }
    actions.append(TVPageChip(id: Chip.link, title: "Image Link".localized, systemImage: "link",
                              isEnabled: !model.isBusy))
    actions.append(TVPageChip(id: Chip.save, title: "Save Images".localized, systemImage: "checkmark",
                              isActive: model.canSave, isEnabled: model.canSave))
    return actions
  }

  private func status(_ kind: WorkerImageAdminKind) -> TVPageStatus {
    if case .failed(let message) = model.pictures.phase(for: kind) {
      return .failed(message: message, retryTitle: "Try Again".localized)
    }
    return .content
  }

  private func sections(_ kind: WorkerImageAdminKind) -> [TVPageSection] {
    let actions = headerActions(kind)
    guard model.pictures.phase(for: kind) == .loaded else {
      return [TVPageSection.placeholder(id: "title-editor.loading", title: TitleEditorSection.image(kind).title,
                                        kind: kind == .poster ? .poster : .still, columns: kind == .poster ? 6 : 4,
                                        flow: .grid, count: 12)]
    }
    let sections = model.pictures.sections(for: kind)
    guard !sections.isEmpty else {
      return [TVPageSection.tiles(id: "title-editor.empty", title: "No Images".localized, flow: .grid, tiles: [])
        .withHeaderActions(actions)]
    }
    return sections.enumerated().map { index, section in
      let tiles = section.files.map { tile($0, in: section) }
      // The name of a failure stands over the grid, as in the window on the other devices.
      let title = index == 0 ? model.pictures.saveError ?? section.title : section.title
      let grid = kind == .poster
        ? TVPageSection.posterTiles(id: section.id, title: title, flow: .grid, tiles: tiles)
        : TVPageSection.tiles(id: section.id, title: title, flow: .grid, caption: .always, tiles: tiles)
      return index == 0 ? grid.withHeaderActions(actions) : grid
    }
  }

  private static let separator = "|"

  private func tile(_ file: WorkerImageAdminCandidate, in section: TitleImagePickerSection) -> TVPageTile {
    let picture = TMDBImageURL.proxied(file.previewURL(kind: section.kind)?.absoluteString, proxyBase: model.images.baseURL)
    let isChosen = file.url == model.pictures.selectedURL(kind: section.kind, language: section.language)
    // Under a narrow poster the size is a line of its own: in one line it was cut.
    let isPoster = section.kind == .poster
    let facts = [TitleImageSource.name(file.source ?? "tmdb"), file.vote.map { _ in file.voteLabel },
                 isPoster ? nil : file.sizeLabel]
      .compactMap { $0 }.filter { !$0.isEmpty }
    // A logo stands whole on its plate; everything else fills its tile.
    var tile = TVPageTile(id: section.id + Self.separator + file.url, title: facts.joined(separator: " · "),
                          tint: section.kind == .logo ? UIColor(white: 0.16, alpha: 1) : .darkGray, style: .flat,
                          logo: section.kind == .logo ? picture.map { .remote($0) } : nil,
                          subtitle: isPoster ? file.sizeLabel : nil)
    if section.kind != .logo { tile.picture = picture }
    tile.isMarked = isChosen
    tile.badge = isChosen ? "TitleEditor_Chosen".localized : nil
    return tile
  }

  private func select(_ tileID: String, kind: WorkerImageAdminKind) {
    for section in model.pictures.sections(for: kind) {
      let prefix = section.id + Self.separator
      guard tileID.hasPrefix(prefix),
            let file = section.files.first(where: { prefix + $0.url == tileID }) else { continue }
      model.pictures.select(file, language: section.language, kind: kind)
      return
    }
  }
}
#endif
