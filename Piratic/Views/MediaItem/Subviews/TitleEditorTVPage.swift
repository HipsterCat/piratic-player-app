//
//  TitleEditorTVPage.swift
//  Piratic
//
//  The title editor on Apple TV: a full-screen page, not a sheet, from «Моё»'s own parts, so
//  focus and scrolling are the ones there (Sasha 2026-12-27: «на твос это полноэкранная страница
//  как у подписок должна быть… буквально можно брать компоненты наших "мои"»). The list on the
//  left is `LibrarySidebar`, the pictures are a `TVPage`: the overview's places are its tiles,
//  as focusable as any poster, with a long press for what can be done to them.
//

#if os(tvOS)
import SwiftUI
import PiraticMetadata
import PiraticUI

struct TitleEditorTVPage: View {
  @State private var model: TitleEditorModel
  @State private var sidebarLayout = LibrarySidebarLayout()
  @FocusState private var sidebarFocused: Bool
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
    .titleImageQuestions(model.pictures)
    .alert("TitleEditor_SaveChanges", isPresented: $asksToSave) {
      Button("Save Images") { save(closes: true) }
      Button("TitleEditor_DontSave", role: .destructive) { dismiss() }
      Button("Cancel", role: .cancel) {}
    }
    // The counts in the list are filled while the overview is looked at.
    .task { model.pictures.want(TitleImagePickerModel.allKinds) }
    // The scores beside the ids are the report's.
    .task { await model.report.load() }
    .onDisappear { model.finish() }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      LibrarySidebar(
        rows: TitleEditorSection.all.map {
          LibrarySidebarRow(id: $0.id, title: $0.title, count: model.count(for: $0).map(String.init),
                            systemImage: $0.systemImage)
        },
        selection: model.section.id,
        // The size «Моё» has under the sidebar: «Обложка и фон» fits whole.
        style: .compact,
        layout: $sidebarLayout,
        onSelect: { id in
          guard id != model.section.id, let section = TitleEditorSection(id: id) else { return }
          model.selection = section
        }
      )
      .focused($sidebarFocused)
      .defaultFocus($sidebarFocused, true, priority: .userInitiated)
      // Ids and texts wait for it, pictures do not (Sasha 2026-12-27: «сохранить кнопку хорошо
      // бы видеть внизу под табами»).
      if model.hasChanges {
        Button("Save Images") { save(closes: false) }
          .tvMainButtonStyle()
          .disabled(!model.canSave)
          .padding(.leading, TVHIGGrid.sideInset)
          .padding(.vertical, 24)
          .accessibilityIdentifier("piratic.title-editor.save")
          .transition(.opacity)
      }
    }
    .animation(.default, value: model.hasChanges)
    .frame(width: sidebarLayout.width)
    .frame(maxHeight: .infinity)
    .focusSection()
    .onExitCommand {
      if model.hasChanges { asksToSave = true } else { dismiss() }
    }
  }

  @ViewBuilder
  private var detail: some View {
    switch model.section {
    case .overview:
      page(id: "overview", sections: overviewSections, status: overviewStatus,
           retry: { model.pictures.want(TitleImagePickerModel.allKinds, again: true) })
    case .image(let kind):
      page(id: kind.rawValue, sections: sections(kind), status: status(kind),
           retry: { model.pictures.want(kind.sectionKinds, again: true) })
        .task(id: kind) { model.pictures.want(kind.sectionKinds) }
    case .ids:
      form { TitleIDsForm(model: model.ids, scores: model.report.scores) }
    case .info:
      form { TitleDetailsForm(model: model.details, report: model.report) }
    }
  }

  private func save(closes: Bool) {
    Task {
      guard await model.save() else { return }
      if closes {
        dismiss()
      } else {
        // The button leaves with the last change, and focus would leave the list with it.
        sidebarFocused = true
        model.pictures.notice = HudToast(systemImage: "checkmark", title: "TitleEditor_Saved".localized)
      }
    }
  }

  // MARK: - Ids and texts

  private func form(@ViewBuilder _ content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 20) {
      Text(verbatim: model.section.title)
        .font(.title3.weight(.semibold))
      content()
        .scrollClipDisabled()
    }
    .padding(.horizontal, TVHIGGrid.sideInset)
  }

  // MARK: - Pictures

  private func page(id: String, sections: [TVPageSection], status: TVPageStatus,
                    retry: @escaping () -> Void) -> some View {
    TVPage(
      sections: sections,
      status: status,
      sideInset: 0,
      accessibilityID: "piratic.page.title-editor",
      onSelect: { _, item in
        guard case .tile(let tile) = item else { return }
        select(tile.id)
      },
      onChipOption: { chip, option in
        guard chip == Chip.source, case .image(let kind) = model.section else { return }
        model.pictures.setSourceFilter(option == Chip.allSources ? nil : option, for: kind)
      },
      tileMenuProvider: { menu(for: $0) },
      onRetry: retry,
      prefersFirstPosterFocus: true,
      returnsToTopOnMenu: true,
      onMenuAtTop: { sidebarFocused = true },
      contentID: id
    )
    .ignoresSafeArea(.container, edges: [.bottom, .trailing])
  }

  private enum Chip {
    static let source = "title-editor.source"
    static let allSources = "all"
    static let gave = "title-editor.gave."
  }

  private func status(_ kind: WorkerImageAdminKind) -> TVPageStatus {
    if case .failed(let message) = model.pictures.sectionPhase(kind) {
      return .failed(message: message, retryTitle: "Try Again".localized)
    }
    return .content
  }

  private var overviewStatus: TVPageStatus {
    model.pictures.overviewFailure.map { .failed(message: $0, retryTitle: "Try Again".localized) } ?? .content
  }

  /// The backdrop over half the page, so that the logos show with it (Sasha 2026-12-27: across
  /// the whole of it «чересчур гигантский»), two logos under it, then two posters and two covers.
  private var overviewSections: [TVPageSection] {
    [
      TVPageSection.tiles(id: "title-editor.backdrop", title: nil, columns: 3, flow: .grid, tiles: [backdropTile]),
      TVPageSection.tiles(id: "title-editor.logos", title: TitleEditorSection.image(.logo).title, columns: 4, flow: .grid,
                          tiles: TitleImageSlot.pair(.logo).map(slotTile)),
      TVPageSection.strip(id: "title-editor.cards", groups: [
        TVPageGroup(id: "title-editor.posters", title: TitleEditorSection.image(.poster).title, columns: 6, cell: .poster,
                    items: TitleImageSlot.pair(.poster).map { .tile(slotTile($0)) }),
        TVPageGroup(id: "title-editor.covers", title: "Cover".localized, columns: 5,
                    items: TitleImageSlot.pair(.cover).map { .tile(slotTile($0)) }),
      ]),
    ]
  }

  /// The filter with the sources beside it, the title's own pictures, then everything found in
  /// one grid, language after language.
  private func sections(_ kind: WorkerImageAdminKind) -> [TVPageSection] {
    guard model.pictures.sectionPhase(kind) == .loaded else {
      return [TVPageSection.placeholder(id: "title-editor.loading", title: nil,
                                        kind: kind == .poster ? .poster : .still, columns: kind == .poster ? 6 : 4,
                                        flow: .grid, count: 12)]
    }
    let slots = TitleImageSlot.slots(of: kind).map(slotTile)
    let stacks = model.pictures.stacks(for: kind)
    let tiles = stacks.enumerated().flatMap { index, stack in
      stack.files.enumerated().map { place, file in
        // The Russian ones come first and need no heading (Sasha 2026-12-27).
        tile(file, in: stack, heading: place == 0 && !(index == 0 && stack.language == "ru") ? stack.title : nil)
      }
    }
    let chips = sourceRow(kind)
    return [
      chips.isEmpty ? nil : TVPageSection.chips(id: "title-editor.sources", title: nil, chips: chips),
      grid(kind, id: "title-editor.own", tiles: slots),
      tiles.isEmpty ? TVPageSection.tiles(id: "title-editor.empty", title: "No Images".localized, flow: .grid, tiles: [])
        : grid(kind, id: "title-editor.found", tiles: tiles),
    ].compactMap { $0 }
  }

  private func grid(_ kind: WorkerImageAdminKind, id: String, tiles: [TVPageTile]) -> TVPageSection {
    kind == .poster ? TVPageSection.posterTiles(id: id, title: nil, flow: .grid, tiles: tiles)
      : TVPageSection.tiles(id: id, title: nil, flow: .grid, tiles: tiles)
  }

  /// «Everywhere (23)» and, with nothing to press, who gave how many.
  private func sourceRow(_ kind: WorkerImageAdminKind) -> [TVPageChip] {
    let sources = model.pictures.sourceChips(for: kind)
    guard !sources.isEmpty else { return [] }
    let picked = model.pictures.sourceFilter(for: kind)
    let everywhere = "\("TitleEditor_Everywhere".localized) (\(sources.reduce(0) { $0 + $1.count }))"
    func title(_ chip: TitleImageSourceChip) -> String { "\(TitleImageSource.name(chip.source)) (\(chip.count))" }
    let options = [TVPageChip.Option(id: Chip.allSources, title: everywhere)]
      + sources.map { TVPageChip.Option(id: $0.source, title: title($0)) }
    let filter = TVPageChip(id: Chip.source, title: sources.first { $0.source == picked }.map(title) ?? everywhere,
                            menu: .init(options: options, selectedID: picked ?? Chip.allSources),
                            isActive: picked != nil)
    // As many as the row holds: focus does not reach them, so it would not scroll to the rest.
    let shown = sources.prefix(7).map { source in
      let name = TitleImageSource.name(source.source)
      let mark = ServiceIDIcon.assetName(key: source.source, name: name)
      return TVPageChip(id: Chip.gave + source.source, title: mark == nil ? "\(name) \(source.count)" : "\(source.count)",
                        picture: mark, isLabel: true)
    }
    return [filter] + shown
  }

  // MARK: Tiles

  private static let slotPrefix = "slot."
  private static let separator = "|"

  /// A place on the title. One without a picture is an empty box that says so.
  private func slotTile(_ slot: TitleImageSlot) -> TVPageTile {
    let state = model.pictures.state(of: slot)
    let picture = state.file.flatMap { proxied($0.previewURL(kind: slot.kind, large: slot == .backdrop)) }
    let symbol: String? = switch state {
    case .loading, .picture: nil
    case .failed: "exclamationmark.triangle"
    case .empty: "photo.badge.plus"
    }
    var tile = self.tile(id: Self.slotPrefix + slot.id, title: state.title, detail: state.detail, kind: slot.kind,
                         picture: picture, symbol: symbol)
    tile.heading = slot.heading
    return tile
  }

  /// The overview's backdrop is alone in its row: its name, source and size are one line.
  private var backdropTile: TVPageTile {
    let place = slotTile(.backdrop)
    var tile = self.tile(id: place.id, title: [TitleImageSlot.backdrop.heading, place.title, place.subtitle]
                           .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                         detail: nil, kind: .backdrop, picture: place.picture, symbol: place.symbol)
    tile.hasTwoLines = false
    return tile
  }

  private func tile(_ file: WorkerImageAdminCandidate, in stack: TitleImageStack, heading: String?) -> TVPageTile {
    let title = [file.sourceName, file.vote.map { _ in file.voteLabel }].compactMap { $0 }.joined(separator: " · ")
    var tile = self.tile(id: stack.id + Self.separator + file.url, title: title, detail: file.sizeLabel, kind: stack.kind,
                         picture: proxied(file.previewURL(kind: stack.kind)), symbol: nil)
    tile.isMarked = model.pictures.isChosen(file, kind: stack.kind)
    tile.badge = tile.isMarked ? "TitleEditor_Chosen".localized : nil
    tile.heading = heading
    return tile
  }

  private func tile(id: String, title: String, detail: String?, kind: WorkerImageAdminKind, picture: URL?,
                    symbol: String?) -> TVPageTile {
    // A logo stands whole on its plate; everything else fills its tile.
    var tile = TVPageTile(id: id, title: title, symbol: symbol,
                          tint: UIColor(white: 0.16, alpha: 1), style: .flat,
                          logo: kind == .logo ? picture.map { .remote($0) } : nil,
                          subtitle: detail)
    if kind != .logo { tile.picture = picture }
    tile.hasTwoLines = kind != .poster
    return tile
  }

  private func proxied(_ url: URL?) -> URL? {
    TMDBImageURL.proxied(url?.absoluteString, proxyBase: model.images.baseURL)
  }

  private func slot(_ tileID: String) -> TitleImageSlot? {
    guard tileID.hasPrefix(Self.slotPrefix) else { return nil }
    let id = tileID.dropFirst(Self.slotPrefix.count)
    return ([.backdrop] + [WorkerImageAdminKind.logo, .poster, .cover].flatMap(TitleImageSlot.pair)).first { $0.id == id }
  }

  private func listed(_ tileID: String) -> (file: WorkerImageAdminCandidate, stack: TitleImageStack)? {
    guard case .image(let kind) = model.section else { return nil }
    for stack in model.pictures.stacks(for: kind) {
      let prefix = stack.id + Self.separator
      if tileID.hasPrefix(prefix), let file = stack.files.first(where: { prefix + $0.url == tileID }) { return (file, stack) }
    }
    return nil
  }

  // MARK: Press and long press

  private func select(_ tileID: String) {
    if let slot = slot(tileID) {
      switch model.pictures.state(of: slot) {
      // From the overview into the section, to fix what is seen there.
      case .picture where model.section == .overview: model.selection = .pictures(slot.kind)
      case .picture, .empty: model.pictures.askLink(for: slot)
      case .loading, .failed: break
      }
    } else if let (file, stack) = listed(tileID) {
      model.pictures.ask(file, in: stack)
    }
  }

  private func menu(for tileID: String) -> [MediaCardContextEntry] {
    let pictures = model.pictures
    if let slot = slot(tileID) {
      var entries: [MediaCardContextEntry] = []
      if let file = pictures.state(of: slot).file {
        entries.append(languageMenu(pictures.languageMark(for: file, kind: slot.kind, language: slot.language.rawValue)))
      }
      entries.append(.action(.init(id: "link", title: "TitleEditor_ReplaceByLink".localized, systemImage: "link") {
        pictures.askLink(for: slot)
      }))
      if model.section == .overview {
        entries.append(.action(.init(id: "all", title: "TitleEditor_AllVariants".localized, systemImage: "square.grid.2x2") {
          model.selection = .pictures(slot.kind)
        }))
      }
      return entries
    }
    guard let (file, stack) = listed(tileID) else { return [] }
    return [
      .action(.init(id: "main", title: "TitleEditor_MakeMain".localized, systemImage: "checkmark.circle") {
        pictures.ask(file, in: stack)
      }),
      languageMenu(pictures.languageMark(for: file, kind: stack.kind, language: stack.language)),
    ]
  }

  private func languageMenu(_ mark: TitleImageLanguageMark) -> MediaCardContextEntry {
    let current = mark.current ?? TitleImageLanguageMark.textless
    return .submenu(
      id: "language", title: "Image Language".localized, systemImage: "character.bubble",
      children: mark.choices.map { code in
        MediaCardContextAction(id: code, title: TitleImageLanguageMark.name(code), systemImage: nil,
                               isSelection: true, isOn: code == current) { mark.choose(code) }
      } + (mark.isCorrected
        ? [MediaCardContextAction(id: "source", title: "Use Source's Language".localized,
                                  systemImage: "arrow.uturn.backward") { mark.set(.source) }]
        : []),
      footer: [])
  }
}
#endif
