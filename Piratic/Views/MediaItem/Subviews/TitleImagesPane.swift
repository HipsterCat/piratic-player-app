//
//  TitleImagesPane.swift
//  Piratic
//
//  The pictures of the title editor (`TitleEditorSheet`) on iPhone, iPad and Mac over
//  `TitleImagePickerModel`: the overview of what is on the title, and a section per kind with
//  everything the sources have. Chips filter a section by source, the way Silo's Edit
//  Metadata › Images does. The tile is AniShelf's poster picker's
//  (`PosterSelectionView` / `PosterGridView`, github.com/samuelhe52/AniShelf).
//

import KinoPubBackend
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
#if !os(tvOS)
import PhotosUI
#endif
import PiraticUI
import PiraticMetadata

/// The title a picker is opened for. A card knows no IMDb id; the worker then finds the
/// title from what it stored when the title was first opened.
struct TitleImagePickerTarget: Identifiable, Hashable {
  let kinopubID: Int
  let imdb: Int?
  let title: String
  /// The section the editor opens on: every picture the title has now, from any menu (Sasha,
  /// 2026-12-27). Nil: the list of sections on an iPhone, the overview elsewhere.
  var section: TitleEditorSection? = .overview
  /// The card's Kinopoisk id: its picture address carries it, and «На карточках» must ask
  /// the card's own address to show the picture cards hold.
  var kinopoisk: Int? = nil
  /// Кинопаб's own description, which its title's page shows: the editor's source text.
  var overview: String? = nil

  var id: Int { kinopubID }
}

/// One section of the title's pictures: the ones on the title first, then everything the sources
/// have for them in one grid, language after language. A press makes a picture the main one, a
/// long press changes its language or its file. Nothing waits for Save.
#if !os(tvOS)
struct TitleImagesPane: View {
  let model: TitleImagePickerModel
  let kind: WorkerImageAdminKind

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: TitleImagePickerMetrics.sectionSpacing) {
        HStack(spacing: 12) {
          filters
          Spacer(minLength: 0)
#if os(macOS)
          // On iPhone and iPad it is in the sheet's bar.
          TitleImageSelectButton(model: model, kind: kind)
            .fixedSize()
#endif
          TitleImageAddMenu(model: model, slots: TitleImageSlot.slots(of: kind)) {
            Label("Add Image", systemImage: "photo.badge.plus")
          }
          .fixedSize()
          .disabled(model.isSaving || model.isSelecting)
        }
#if os(iOS) || os(visionOS)
        // Beside the chips on a phone the button keeps only its symbol.
        .labelStyle(TitleImagePickerToolbarLabelStyle())
#endif

        content
          .frame(maxWidth: .infinity)
      }
      .padding(.horizontal, TitleImagePickerMetrics.horizontalPadding)
      .padding(.bottom, TitleImagePickerMetrics.horizontalPadding)
#if os(macOS)
      .padding(.top, 8)
#endif
    }
    .animation(.default, value: model.sectionPhase(kind))
    .task { model.want(kind.sectionKinds) }
  }

  /// Over the grid: the language first, then All and each source with its count. Source keys
  /// are the worker's secrets (FANART_API_KEY, TVDB_API_KEY), not the app's.
  @ViewBuilder
  private var filters: some View {
    let chips = model.sourceChips(for: kind)
    let languages = model.languageChoices(for: kind)
    if chips.count > 1 || languages.count > 1 {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          if languages.count > 1 { languageFilter(languages) }
          if chips.count > 1 {
            chip(title: "TitleEditor_Everywhere".localized, count: chips.reduce(0) { $0 + $1.count },
                 selected: model.sourceFilter(for: kind) == nil) {
              model.setSourceFilter(nil, for: kind)
            }
            ForEach(chips) { item in
              chip(title: TitleImageSource.name(item.source), count: item.count,
                   selected: model.sourceFilter(for: kind) == item.source) {
                model.setSourceFilter(item.source, for: kind)
              }
            }
          }
        }
      }
    }
  }

  private func languageFilter(_ languages: [TitleImageLanguageChoice]) -> some View {
    let picked = model.languageFilter(for: kind)
    return Menu {
      Picker("Language", selection: Binding(get: { picked }, set: { model.setLanguageFilter($0, for: kind) })) {
        Text("TitleEditor_AllLanguages").tag(String?.none)
        ForEach(languages) { language in
          Text(verbatim: "\(language.name) (\(language.count))").tag(Optional(language.code))
        }
      }
      .pickerStyle(.inline)
      .labelsHidden()
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: languages.first { $0.code == picked }?.name ?? "TitleEditor_AllLanguages".localized)
        Image(systemName: "chevron.down")
          .imageScale(.small)
          .foregroundStyle(.secondary)
      }
      .font(.subheadline)
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.bordered)
    .buttonBorderShape(.capsule)
    .tint(picked == nil ? nil : .accentColor)
    .fixedSize()
    .accessibilityIdentifier("piratic.title-editor.language-filter")
  }

  private func chip(title: String, count: Int, selected: Bool,
                    action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Text(verbatim: title)
        Text(verbatim: "\(count)")
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }
      .font(.subheadline)
    }
    .buttonStyle(.bordered)
    .buttonBorderShape(.capsule)
    .tint(selected ? .accentColor : nil)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  @ViewBuilder
  private var content: some View {
    switch model.sectionPhase(kind) {
    case .loading:
      ProgressView()
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    case .failed(let message):
      ContentUnavailableView {
        Label("Couldn't Load Images", systemImage: "exclamationmark.triangle")
      } description: {
        Text(verbatim: message)
      } actions: {
        Button("Try Again") { model.want(kind.sectionKinds, again: true) }
      }
    case .loaded:
      VStack(alignment: .leading, spacing: TitleImagePickerMetrics.sectionSpacing) {
        // Every place has a heading; the words under a picture may take two lines.
        TitleImageFlow(kind: kind, alignment: .top) {
          ForEach(TitleImageSlot.slots(of: kind)) { slot in
            TitleImageSlotTile(model: model, slot: slot) { model.askLink(for: slot) }
          }
        }
        // Only what the sources have is marked.
        .disabled(model.isSelecting)
        .opacity(model.isSelecting ? 0.4 : 1)
        let stacks = model.stacks(for: kind)
        if stacks.isEmpty {
          ContentUnavailableView(
            "No Images",
            systemImage: "photo.on.rectangle",
            description: Text("No source has images of this kind for this title.")
          )
        } else {
          TitleImageFlow(kind: kind) {
            ForEach(stacks) { stack in
              // The Russian ones come first and need no heading (Sasha 2026-12-27).
              let isNamed = stack.id != stacks.first?.id || stack.language != "ru"
              ForEach(stack.files) { file in
                fileTile(file, in: stack, heading: isNamed && file.id == stack.files.first?.id ? stack.title : nil)
              }
            }
          }
          .animation(.smooth, value: stacks.flatMap(\.files).map(\.id))
        }
      }
    }
  }

  private func fileTile(_ file: WorkerImageAdminCandidate, in stack: TitleImageStack, heading: String?) -> some View {
    // While pictures are marked the ring means «marked», not «the title's own».
    let isSelecting = model.isSelecting
    let isChosen = isSelecting ? model.isSelected(file) : model.isChosen(file, kind: kind)
    return Button {
      if isSelecting { model.toggle(file) } else { model.ask(file, in: stack) }
    } label: {
      TitleImageTile(kind: stack.kind, previewURL: file.previewURL(kind: stack.kind),
                     isSelected: isChosen,
                     heading: heading,
                     badge: TitleImageSource.badge(file.source ?? "tmdb"),
                     originalURL: URL(string: file.url),
                     languageMark: isSelecting ? nil : model.languageMark(for: file, kind: kind, language: stack.language),
                     mark: isSelecting ? isChosen : nil) {
        TitleImageFileCaption(file: file)
      }
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isChosen ? .isSelected : [])
  }
}

// MARK: - Selection

/// Turns on the marking of pictures.
struct TitleImageSelectButton: View {
  let model: TitleImagePickerModel
  let kind: WorkerImageAdminKind

  var body: some View {
    Button("Select") { model.startSelecting() }
      .disabled(model.isSelecting || model.isSaving || model.stacks(for: kind).isEmpty)
      .accessibilityIdentifier("piratic.title-editor.select")
  }
}

/// What can be done to the marked pictures: a sheet's bottom bar on iPhone and iPad, the
/// leading side of its buttons on the Mac.
struct TitleImageSelectionBar: View {
  let model: TitleImagePickerModel
  let kind: WorkerImageAdminKind

  var body: some View {
    Button("Select All") { model.selectAll(of: kind) }
      .disabled(model.isSaving || model.isAllSelected(of: kind))
#if os(macOS)
    Text(verbatim: model.selectionTitle)
      .monospacedDigit()
      .contentTransition(.numericText())
      .animation(.default, value: model.selected.count)
      .fixedSize()
#else
    // How many is the sheet's title: a word between the two buttons took the presses of the
    // open language menu's row over it (iPhone, 2027-01-01).
    Spacer()
#endif
    Menu {
      TitleImageLanguageItems(mark: model.selectionMark(kind: kind))
    } label: {
      Text("Language")
    }
    .fixedSize()
    .disabled(model.isSaving || model.selected.isEmpty)
    .accessibilityIdentifier("piratic.title-editor.selection-language")
  }
}

/// The languages the marked pictures can be filed under; they have no common one to check.
private struct TitleImageLanguageItems: View {
  let mark: TitleImageLanguageMark

  var body: some View {
    ForEach(mark.choices, id: \.self) { code in
      Button { mark.choose(code) } label: {
        Text(verbatim: TitleImageLanguageMark.name(code))
        // The original language says so under its name, as a menu subtitle.
        if code == mark.original { Text("Original Language") }
      }
    }
    if mark.isCorrected {
      Divider()
      Button("Use Source's Language", systemImage: "arrow.uturn.backward") { mark.set(.source) }
    }
  }
}

// MARK: - Overview

/// «Overview»: every picture the title has now, in its place. The backdrop across the content,
/// two logos under it, then two posters and two covers (Sasha 2026-12-27).
struct TitleImageOverview: View {
  let model: TitleImagePickerModel
  let onOpen: (WorkerImageAdminKind) -> Void
#if os(iOS) || os(visionOS)
  @Environment(\.horizontalSizeClass) private var sizeClass
#endif

  private var isCompact: Bool {
#if os(iOS) || os(visionOS)
    sizeClass == .compact
#else
    false
#endif
  }

  var body: some View {
    ScrollView {
      if let message = model.overviewFailure {
        ContentUnavailableView {
          Label("Couldn't Load Images", systemImage: "exclamationmark.triangle")
        } description: {
          Text(verbatim: message)
        } actions: {
          Button("Try Again") { model.want(TitleImagePickerModel.allKinds, again: true) }
        }
      } else {
        VStack(alignment: .leading, spacing: TitleImagePickerMetrics.sectionSpacing) {
          tile(.backdrop)
          row(TitleImageSlot.pair(.logo))
          if isCompact {
            row(TitleImageSlot.pair(.poster))
            row(TitleImageSlot.pair(.cover))
          } else {
            row(TitleImageSlot.pair(.poster) + TitleImageSlot.pair(.cover))
          }
        }
        .padding(.horizontal, TitleImagePickerMetrics.horizontalPadding)
        .padding(.bottom, TitleImagePickerMetrics.horizontalPadding)
#if os(macOS)
        .padding(.top, 8)
#endif
      }
    }
    .task { model.want(TitleImagePickerModel.allKinds) }
  }

  private func row(_ slots: [TitleImageSlot]) -> some View {
    HStack(alignment: .top, spacing: TitleImagePickerMetrics.gridSpacing) {
      ForEach(slots) { tile($0) }
    }
  }

  private func tile(_ slot: TitleImageSlot) -> some View {
    TitleImageSlotTile(model: model, slot: slot, isInOverview: true) { onOpen(slot.kind) }
  }
}

/// A place on the title with what hangs in it, or an empty box. `action`: a press on a picture;
/// a press on an empty box opens the «Add» menu for this very place (Sasha 2026-12-30).
private struct TitleImageSlotTile: View {
  let model: TitleImagePickerModel
  let slot: TitleImageSlot
  /// Among other kinds: it says what it is, and the backdrop is as wide as the content.
  var isInOverview = false
  let action: () -> Void

  var body: some View {
    let state = model.state(of: slot)
    Group {
      if case .empty = state {
        TitleImageAddMenu(model: model, slots: [slot]) { tile(state) }
          .menuStyle(.button)
          .menuIndicator(.hidden)
      } else {
        Button {
          if state.file != nil { action() }
        } label: {
          tile(state)
        }
      }
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("piratic.title-editor.slot.\(slot.id)")
    .accessibilityLabel(Text(verbatim: "\(slot.name), \(state.caption)"))
  }

  private func tile(_ state: TitleImageSlotState) -> some View {
    TitleImageTile(kind: slot.kind, previewURL: state.file?.previewURL(kind: slot.kind, large: isInOverview && slot == .backdrop),
                   isSelected: false,
                   heading: isInOverview ? slot.name : slot.heading,
                   originalURL: state.file.flatMap { URL(string: $0.url) },
                   languageMark: state.file.map {
                     model.languageMark(for: $0, kind: slot.kind, language: slot.language.rawValue)
                   },
                   placeholder: placeholder(state),
                   // An empty place has it in the menu of a press.
                   // Not `self`: it holds the model and, through `action`, the editor (`languageMark`).
                   onLink: state.file == nil ? nil : { [weak model, slot] in model?.askLink(for: slot) }) {
      Text(verbatim: state.caption)
    }
  }

  private func placeholder(_ state: TitleImageSlotState) -> TitleImageTilePlaceholder? {
    switch state {
    case .loading: .loading
    case .failed: .failed
    case .empty: .empty
    case .picture: nil
    }
  }
}

/// Pictures of one kind side by side, as many as fit. A tile that starts a language carries its
/// heading, and the tiles of its row stand on one line under it.
private struct TitleImageFlow<Tiles: View>: View {
  let kind: WorkerImageAdminKind
  var alignment: Alignment = .bottom
  @ViewBuilder let tiles: () -> Tiles

  var body: some View {
    LazyVGrid(
      columns: [GridItem(
        .adaptive(minimum: TitleImagePickerMetrics.minTileWidth(kind),
                  maximum: TitleImagePickerMetrics.maxTileWidth(kind)),
        spacing: TitleImagePickerMetrics.gridSpacing,
        alignment: alignment
      )],
      alignment: .leading,
      spacing: TitleImagePickerMetrics.gridSpacing,
      content: tiles
    )
  }
}

// MARK: - Add

/// One «Add» menu for a title's picture. Which place it goes to is asked after it is read, unless
/// the menu is one place's own.
private struct TitleImageAddMenu<Title: View>: View {
  let model: TitleImagePickerModel
  let slots: [TitleImageSlot]
  @ViewBuilder let title: () -> Title

  /// A picture read and ready to upload, waiting for its place.
  @State private var pendingUpload: TitleImageUpload?

  var body: some View {
    PictureSourceMenu { image in
      if slots.count == 1 {
        await model.upload(image, in: slots[0])
      } else {
        pendingUpload = image
      }
    } onFailure: { message in
      model.fail(message)
    } links: {
      if slots.count == 1 {
        Button { model.askLink(for: slots[0]) } label: {
          Label("Image Link", systemImage: "link")
        }
      } else {
        Menu {
          ForEach(slots) { slot in
            Button { model.askLink(for: slot) } label: { Text(verbatim: slot.name) }
          }
        } label: {
          Label("Image Link", systemImage: "link")
        }
      }
    } title: {
      title()
    }
    // On the button: the iPad popover points at «Добавить», not at the sheet's edge.
    .choiceAlert("Upload For".localized, style: .confirmationDialog,
                 isPresented: Binding(get: { pendingUpload != nil }, set: { if !$0 { pendingUpload = nil } }),
                 presenting: pendingUpload) { image in
      slots.map { slot in
        ChoiceAlertAction(slot.name) { Task { await model.upload(image, in: slot) } }
      } + [ChoiceAlertAction("Cancel".localized, role: .cancel)]
    }
  }
}

/// Where a picture of one's own comes from (Sasha 2026-12-13): Photos first on iPhone and iPad,
/// then a file, then a link. The Mac has no Photos row (its Photo Library picker was of no use
/// there). The title editor's and the company pages' (`PageArtEditorSheet`).
struct PictureSourceMenu<Links: View, Title: View>: View {
  /// A picture read and ready to upload.
  let onPicture: (TitleImageUpload) async -> Void
  let onFailure: (String) -> Void
  @ViewBuilder let links: () -> Links
  @ViewBuilder let title: () -> Title

  @State private var photoItem: PhotosPickerItem?
  @State private var showsPhotoPicker = false
  @State private var showsFileImporter = false

  var body: some View {
    Menu {
#if os(iOS) || os(visionOS)
      Button {
        showsPhotoPicker = true
      } label: {
        Label("Photo Library", systemImage: "photo.on.rectangle")
      }
#endif
      Button {
        showsFileImporter = true
      } label: {
        Label("Choose File…", systemImage: "folder")
      }
      links()
    } label: {
      title()
    }
#if os(iOS) || os(visionOS)
    // Presented from the pane, not from inside the Menu: a PhotosPicker row in a Menu
    // lost its presentation when the menu closed (Sasha 2026-12-13, «кнопка не рабочая»).
    .photosPicker(isPresented: $showsPhotoPicker, selection: $photoItem, matching: .images)
#endif
    .onChange(of: photoItem) { _, item in
      guard let item else { return }
      photoItem = nil
      Task { await read { try await item.loadTransferable(type: Data.self) } }
    }
    .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.image]) { result in
      guard case .success(let url) = result else { return }
      Task {
        await read {
          let scoped = url.startAccessingSecurityScopedResource()
          defer { if scoped { url.stopAccessingSecurityScopedResource() } }
          return try Data(contentsOf: url)
        }
      }
    }
  }

  private func read(_ load: @escaping () async throws -> Data?) async {
    do {
      guard let data = try await load(), let prepared = TitleImageUpload(data: data) else {
        onFailure(String(localized: "This file is not a picture."))
        return
      }
      await onPicture(prepared)
    } catch {
      onFailure(WorkerAdminErrorText.text(error))
    }
  }
}

// MARK: - Tile

/// What is said under a listed file: its votes and size.
private struct TitleImageFileCaption: View {
  let file: WorkerImageAdminCandidate

  var body: some View {
    HStack(spacing: 8) {
      if let vote = file.vote {
        Label {
          Text(vote.formatted(.number.precision(.fractionLength(1))))
        } icon: {
          Image(systemName: "star.fill")
        }
        .labelStyle(TitleImageCaptionLabelStyle())
      } else if let votes = file.votes, votes > 0 {
        Label {
          Text(Int(votes).formatted())
        } icon: {
          Image(systemName: "hand.thumbsup.fill")
        }
        .labelStyle(TitleImageCaptionLabelStyle())
      }
      Text(verbatim: file.sizeLabel)
      if file.isVector {
        Text(verbatim: "SVG")
      }
    }
  }
}

/// Why a tile has no picture.
private enum TitleImageTilePlaceholder {
  case loading, failed, empty
}

private struct TitleImageTile<Caption: View>: View {
  let kind: WorkerImageAdminKind
  let previewURL: URL?
  /// One of the title's own: a ring round it, outside the picture.
  let isSelected: Bool
  /// Over the picture: the place it hangs in, or the language that starts here.
  var heading: String? = nil
  /// The box the picture fills or fits; posters (title and season) are 2:3.
  var boxAspectRatio: CGFloat? = nil
  /// Where the file comes from, on the picture's corner (TMDB, FANART, TVDB, …).
  var badge: String? = nil
  /// The full-size file at its source; the badge (Mac) and the context menu open it.
  var originalURL: URL? = nil
  /// «Image Language» in the context menu: what the picture's lettering really is.
  var languageMark: TitleImageLanguageMark? = nil
  /// While pictures are marked: whether this one is. Nil otherwise.
  var mark: Bool? = nil
  /// In place of the picture when there is none.
  var placeholder: TitleImageTilePlaceholder? = nil
  /// «Image Link» in the context menu: another file for this place.
  var onLink: (() -> Void)? = nil
  @ViewBuilder let caption: () -> Caption
  @Environment(\.openURL) private var openURL
  @Environment(\.titleImageRoute) private var images

  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: TitleImagePickerMetrics.cornerRadius, style: .continuous)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let heading {
        Text(verbatim: heading)
          .font(.subheadline.weight(.semibold))
          .lineLimit(1)
          .padding(.bottom, 2)
      }
      Color.clear
        .aspectRatio(boxAspectRatio ?? (kind == .poster ? CardAspect.poster.ratio : 16 / 9),
                     contentMode: .fit)
        // A background is cropped from the top, as the title page's hero draws it
        // (`Artwork.ResizeMode.fillTop`): a tall Kinopoisk file cut around its centre
        // promised another picture (Sasha 2026-12-23).
        .overlay(alignment: kind == .backdrop ? .top : .center) {
          if kind == .logo {
            // Logos are drawn over the hero's forced-dark picture, so they are judged
            // on dark here as well.
            Color(white: 0.16)
              .overlay {
                picture(contentMode: .fit)
                  .padding(TitleImagePickerMetrics.logoInset)
                  // «Couldn't Load» was dark on the dark plate in light mode.
                  .environment(\.colorScheme, .dark)
              }
          } else {
            picture(contentMode: .fill)
          }
        }
        .overlay { shape.stroke(.white.opacity(0.18), lineWidth: 1) }
        .overlay(alignment: .bottomTrailing) {
          if let badge {
            sourceBadge(badge)
          }
        }
        // Opposite the source's name.
        .overlay(alignment: .topTrailing) {
          if let mark {
            Image(systemName: mark ? "checkmark.circle.fill" : "circle")
              .font(.title2)
              .symbolRenderingMode(.palette)
              .foregroundStyle(.white, mark ? AnyShapeStyle(.blue) : AnyShapeStyle(.white))
              .background(.black.opacity(mark ? 0 : 0.25), in: Circle())
              .shadow(color: .black.opacity(0.4), radius: 2)
              .padding(TitleImagePickerMetrics.sourceBadgeInset)
              .accessibilityHidden(true)
          }
        }
        .clipShape(shape)
        // Outside the clip, so the marks leave the picture uncovered; the inset ring
        // stays concentric with the corners.
        .overlay {
          ZStack {
            if isSelected {
              shape
                .inset(by: -TitleImagePickerMetrics.selectionRingGap)
                .stroke(Color.accentColor, lineWidth: TitleImagePickerMetrics.selectionRingWidth)
                .transition(.asymmetric(
                  insertion: .opacity.combined(with: .scale(scale: 1.04)),
                  removal: .opacity
                ))
            }
          }
        }
        .animation(.snappy(duration: 0.2), value: isSelected)

      caption()
      .font(.caption)
      .monospacedDigit()
      .foregroundStyle(.secondary)
      .lineLimit(placeholder == .empty ? 2 : 1)
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .contextMenu {
      if let originalURL {
        Button("Open Original", systemImage: "arrow.up.forward.square") { openURL(originalURL) }
      }
      if let languageMark {
        languageMenu(languageMark)
      }
      if let onLink {
        Button("TitleEditor_ReplaceByLink", systemImage: "link", action: onLink)
      }
    }
  }

  /// Files the picture under the language its lettering is really in (Sasha 2026-12-09:
  /// Kinopoisk's English one-sheet listed under Russian kept the Russian slot from TMDB's
  /// English poster). The worker's ladders read the correction; the grid moves the tile.
  private func languageMenu(_ mark: TitleImageLanguageMark) -> some View {
    Menu("Image Language", systemImage: "character.bubble") {
      Picker("Image Language", selection: Binding(
        get: { mark.current ?? TitleImageLanguageMark.textless },
        set: { mark.choose($0) }
      )) {
        ForEach(mark.choices, id: \.self) { code in
          // The original language says so under its name, as a menu subtitle.
          if code == mark.original {
            VStack {
              Text(verbatim: TitleImageLanguageMark.name(code))
              Text("Original Language")
            }
            .tag(code)
          } else {
            Text(verbatim: TitleImageLanguageMark.name(code)).tag(code)
          }
        }
      }
      .pickerStyle(.inline)
      .labelsHidden()
      if mark.isCorrected {
        Divider()
        Button("Use Source's Language", systemImage: "arrow.uturn.backward") { mark.set(.source) }
      }
    }
  }

  /// Three states a person can tell apart (Sasha 2026-12-09: «непонятно он грузит и там есть
  /// урл или нет ничего»): a spinner while the file loads, «Couldn't Load» when it failed,
  /// «No Link» when the source gave no address at all. A TMDB file is drawn through our
  /// worker when one is configured, like every other TMDB picture: `image.tmdb.org` is
  /// blocked on some networks. Picks and «Open Original» keep the file's own address.
  @ViewBuilder
  private func picture(contentMode: ContentMode) -> some View {
    if let placeholder {
      TitleImageTileState(kind: kind) {
        switch placeholder {
        case .loading: ProgressView().controlSize(.small)
        case .failed: Label("Couldn't Load", systemImage: "exclamationmark.triangle")
        case .empty: Label("TitleEditor_NoPicture", systemImage: "photo.badge.plus")
        }
      }
    } else if let previewURL = TMDBImageURL.proxied(previewURL?.absoluteString, proxyBase: images.baseURL) {
      CachedRemoteImage(url: previewURL, contentMode: contentMode) {
        TitleImageTileState(kind: kind) { ProgressView().controlSize(.small) }
      } failure: {
        TitleImageTileState(kind: kind) {
          Label("Couldn't Load", systemImage: "exclamationmark.triangle")
        }
      }
    } else {
      TitleImageTileState(kind: kind) {
        Label("No Link", systemImage: "link")
      }
    }
  }

  /// The source's name on the picture's corner. On the Mac a click on it opens the
  /// original file in the browser (Sasha 2026-12-09); the rest of the tile still selects.
  @ViewBuilder
  private func sourceBadge(_ badge: String) -> some View {
    let capsule = Text(verbatim: badge)
      .font(.caption2.weight(.semibold))
      .foregroundStyle(.white)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(.black.opacity(0.55), in: Capsule())
#if os(macOS)
    if let originalURL {
      capsule
        .contentShape(Capsule())
        .highPriorityGesture(TapGesture().onEnded { openURL(originalURL) })
        .pointerStyle(.link)
        .help(Text("Open Original"))
        .padding(TitleImagePickerMetrics.sourceBadgeInset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: badge))
        .accessibilityAddTraits(.isLink)
        .accessibilityAction { openURL(originalURL) }
    } else {
      capsule
        .padding(TitleImagePickerMetrics.sourceBadgeInset)
        .accessibilityLabel(Text(verbatim: badge))
    }
#else
    capsule
      .padding(TitleImagePickerMetrics.sourceBadgeInset)
      .accessibilityLabel(Text(verbatim: badge))
#endif
  }
}

/// The plate behind a tile that has no picture yet (loading) or will not get one.
private struct TitleImageTileState<Content: View>: View {
  let kind: WorkerImageAdminKind
  @ViewBuilder let content: () -> Content

  var body: some View {
    ZStack {
      if kind != .logo {
        Color.secondary.opacity(0.15)
      }
      content()
        .labelStyle(TitleImageStateLabelStyle())
        .foregroundStyle(.secondary)
        .padding(8)
    }
  }
}

/// Symbol over a short caption, centred, for the tile states.
private struct TitleImageStateLabelStyle: LabelStyle {
  func makeBody(configuration: LabelStyleConfiguration) -> some View {
    VStack(spacing: 6) {
      configuration.icon
        .font(.title3)
      configuration.title
        .font(.caption)
        .multilineTextAlignment(.center)
        .lineLimit(2)
    }
  }
}

#if os(iOS) || os(visionOS)
/// Symbol only in a compact width, title and symbol otherwise.
private struct TitleImagePickerToolbarLabelStyle: LabelStyle {
  @Environment(\.horizontalSizeClass) private var sizeClass

  @ViewBuilder
  func makeBody(configuration: LabelStyleConfiguration) -> some View {
    if sizeClass == .compact {
      Label(configuration).labelStyle(.iconOnly)
    } else {
      Label(configuration)
    }
  }
}
#endif

/// Icon and text a hair apart, the way a caption reads.
private struct TitleImageCaptionLabelStyle: LabelStyle {
  func makeBody(configuration: LabelStyleConfiguration) -> some View {
    HStack(spacing: 3) {
      configuration.icon.imageScale(.small)
      configuration.title
    }
  }
}

private enum TitleImagePickerMetrics {
  static let horizontalPadding: CGFloat = 16
  static let maxContentWidth: CGFloat = 1_100
  static let sectionSpacing: CGFloat = 24
  static let gridSpacing: CGFloat = 14
  static let cornerRadius: CGFloat = 10
  static let logoInset: CGFloat = 14
  static func minTileWidth(_ kind: WorkerImageAdminKind) -> CGFloat { kind == .logo || kind == .poster ? 150 : 200 }
  static func maxTileWidth(_ kind: WorkerImageAdminKind) -> CGFloat { kind == .logo || kind == .poster ? 220 : 320 }
  /// A season poster's tile in `SeasonImageBrowserSheet`.
  static let minPosterWidth: CGFloat = 120
  static let maxPosterWidth: CGFloat = 180
  static let selectionRingGap: CGFloat = 3.5
  static let selectionRingWidth: CGFloat = 3
  static let sourceBadgeInset: CGFloat = 6
}

// MARK: - Season posters

/// «Изменить изображение» on a season card: every TMDB poster of the season in the picker's
/// grid, to look through and pick from. Nothing is saved yet — the worker keeps no season
/// pick (Sasha, 2026-11-09: «пока что без сохранить»).
struct SeasonImageBrowserSheet: View {
  let title: String
  let load: () async -> [URL]

  @Environment(\.dismiss) private var dismiss
  @State private var posters: [URL]?
  @State private var selected: URL?

  var body: some View {
    NavigationStack {
      ScrollView {
        content
          .frame(maxWidth: .infinity)
          .padding(.horizontal, TitleImagePickerMetrics.horizontalPadding)
#if os(macOS)
          .padding(.vertical, 16)
#endif
          .frame(maxWidth: TitleImagePickerMetrics.maxContentWidth)
          .frame(maxWidth: .infinity)
      }
      .navigationTitle(Text("Season Images"))
      .navigationSubtitleIfAvailable(title)
      .sheetInlineNavigationTitle()
      .sheetCloseAndSave(close: {
        Button { dismiss() } label: { SheetCloseLabel() }
      }, save: { EmptyView() })
    }
    .task {
      let found = await load()
      posters = found
      if selected == nil { selected = found.first }
    }
#if os(iOS) || os(visionOS)
    .presentationDragIndicator(.visible)
#endif
    .presentationSizing(.page)
    .macSheetFrame(width: 900, height: 680)
  }

  @ViewBuilder
  private var content: some View {
    if let posters {
      if posters.isEmpty {
        ContentUnavailableView("No Images",
                               systemImage: "photo.on.rectangle",
                               description: Text("TMDB has no posters for this season."))
      } else {
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: TitleImagePickerMetrics.minPosterWidth,
                                       maximum: TitleImagePickerMetrics.maxPosterWidth),
                             spacing: TitleImagePickerMetrics.gridSpacing)],
          alignment: .leading,
          spacing: TitleImagePickerMetrics.gridSpacing
        ) {
          ForEach(posters, id: \.self) { url in
            Button {
              selected = url
            } label: {
              TitleImageTile(kind: .backdrop, previewURL: url, isSelected: url == selected,
                             boxAspectRatio: CardAspect.poster.ratio, originalURL: url) {
                EmptyView()
              }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(url == selected ? .isSelected : [])
          }
        }
      }
    } else {
      ProgressView()
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
  }
}

private extension View {
  /// The season's name under «Изображения сезона» on a Mac; iOS keeps the bar's one line.
  @ViewBuilder
  func navigationSubtitleIfAvailable(_ subtitle: String) -> some View {
#if os(macOS)
    navigationSubtitle(subtitle)
#else
    self
#endif
  }
}
#endif

// MARK: - Presentation helpers

/// What the picker calls each worker source.
enum TitleImageSource {
  static func name(_ source: String) -> String {
    switch source {
    case "tmdb": "TMDB"
    case "fanart": "fanart.tv"
    case "tvmaze": "TVmaze"
    case "imdb": "IMDb"
    case "apple": "Apple TV"
    case "tvdb": "TheTVDB"
    case "kinopub": "Collection_SourceName".localized
    case "tvoe": "TVOE"
    case "kinopoisk": String(localized: "Kinopoisk")
    case "filmru": "Film.ru"
    case "filmix": "Filmix"
    case "start": "START"
    case "ivi": "Иви"
    case "smotrim": "Смотрим"
    case "smotreshka": "Смотрёшка"
    case "deep": "Deep"
    case "kinoflex": "Flex"
    case "kinomail": "Кино Mail"
    case "kion": "KION"
    case "wink": "Wink"
    case "okko": "Okko"
    case "amediateka": "Амедиатека"
    case "anilibria": "AniLibria"
    case "shikimori": "Shikimori"
    case "mal": "MyAnimeList"
    case "anilist": "AniList"
    case "kitsu": "Kitsu"
    case "simkl": "Simkl"
    case "myshows": "MyShows"
    case "wikidata": "Wikidata"
    case "wikipedia": "TitleIDs_Wikipedia".localized
    case "rutube": "Rutube"
    case "vkvideo": "VK Видео"
    case "tpdb": "ThePosterDB"
    case "upload": String(localized: "Uploaded")
    case "admin": String(localized: "By Link")
    default: source
    }
  }

  /// The short mark on a tile's corner.
  static func badge(_ source: String) -> String {
    switch source {
    case "fanart": "FANART"
    case "tvdb": "TVDB"
    case "tpdb": "TPDB"
    case "mal": "MAL"
    default: name(source).uppercased()
    }
  }
}

/// A picture read for upload: PNG, JPEG and WebP go as they are, anything else
/// (HEIC from Photos, TIFF, …) is re-encoded as JPEG, the formats the worker takes.
struct TitleImageUpload {
  let data: Data
  let contentType: String
  let width: Int?
  let height: Int?

  init?(data: Data) {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          CGImageSourceGetCount(source) > 0 else { return nil }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    width = properties?[kCGImagePropertyPixelWidth] as? Int
    height = properties?[kCGImagePropertyPixelHeight] as? Int
    let type = (CGImageSourceGetType(source) as String?).flatMap(UTType.init)
    if let type, let mime = type.preferredMIMEType,
       [UTType.png, .jpeg, .webP].contains(type) {
      self.data = data
      self.contentType = mime
      return
    }
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    self.data = output as Data
    self.contentType = "image/jpeg"
  }
}

// MARK: - Menu items

/// What the title page's More menus offer an admin: the title editor, and the worker's
/// rarely used maintenance actions one level down, in More.
@MainActor
struct TitleImageAdminActions {
  let target: TitleImagePickerTarget
  let kinopoisk: Int?
  let images: TitleImageRoute
  /// The title editor, opened on a section.
  let onEdit: (TitleEditorSection) -> Void
  /// After the worker changed what it serves: drop the device's copies and reload.
  let onArtworkChanged: () async -> Void
  let report: (HudToast) -> Void
  /// The title's trailers and the one chosen by hand, for «Trailer ›»; nil until loaded.
  var trailers: TrailerOptions? = nil
  /// After a trailer was chosen: the page forgets its copy and starts the hero again.
  var onTrailerChanged: (() async -> Void)? = nil

  /// `nil` without an admin token or a worker — the menus then show nothing.
  static func make(target: TitleImagePickerTarget,
                   kinopoisk: Int?,
                   images: TitleImageRoute,
                   onEdit: @escaping (TitleEditorSection) -> Void,
                   onArtworkChanged: @escaping () async -> Void,
                   report: @escaping (HudToast) -> Void,
                   trailers: TrailerOptions? = nil,
                   onTrailerChanged: (() async -> Void)? = nil) -> TitleImageAdminActions? {
    guard WorkerImageAdminTokenStore.isConfigured, images.isConfigured else { return nil }
    return TitleImageAdminActions(target: target, kinopoisk: kinopoisk, images: images,
                                  onEdit: onEdit,
                                  onArtworkChanged: onArtworkChanged, report: report,
                                  trailers: trailers, onTrailerChanged: onTrailerChanged)
  }

  private var client: WorkerImageAdminClient? {
    WorkerImageAdminTokenStore.client(proxyBaseURL: images.baseURL)
  }

  func refresh(_ kind: WorkerImageAdminKind) {
    perform(done: "Asked TMDB again") { client in
      let imdb = target.imdb.map { TMDBIDFormatter.imdbString(from: $0) }
      _ = try await client.refresh(kinopubID: target.kinopubID, kind: kind,
                                   imdb: imdb, kinopoisk: kinopoisk)
    }
  }

  func forget(_ kind: WorkerImageAdminKind) {
    perform(done: "Forgotten") { client in
      _ = try await client.forget(kinopubID: target.kinopubID, kind: kind)
    }
  }

  /// Which trailer the heroes play, on every device (Sasha 2026-12-20: Flex's «Скоро на FLEX»
  /// card played on «Король Фриско», «как поменять трейлер»).
  func chooseTrailer(_ choice: TrailerChoice) {
    Task {
      guard let client else { return }
      do {
        try await client.setTrailer(kinopubID: target.kinopubID, choice: choice)
        await onTrailerChanged?()
        report(HudToast(systemImage: "checkmark", title: String(localized: "Trailer Changed")))
      } catch {
        report(HudToast(systemImage: "exclamationmark.triangle", title: WorkerAdminErrorText.text(error)))
      }
    }
  }

  func resetLocalCache() {
    Task {
      await onArtworkChanged()
      report(HudToast(systemImage: "checkmark", title: String(localized: "Local cache cleared")))
    }
  }

  func showStats() {
    Task {
      guard let client else { return }
      do {
        let stats = try await client.imageStats()
        let line = stats.keys.sorted().map { "\($0) \(stats[$0] ?? 0)" }.joined(separator: " · ")
        report(HudToast(systemImage: "chart.bar", title: line.isEmpty ? "—" : line))
      } catch {
        report(HudToast(systemImage: "exclamationmark.triangle", title: WorkerAdminErrorText.text(error)))
      }
    }
  }

  private func perform(done: String.LocalizationValue,
                       _ work: @escaping (WorkerImageAdminClient) async throws -> Void) {
    Task {
      guard let client else { return }
      do {
        try await work(client)
        CoverArtwork.refreshTitle(target.kinopubID)
        await onArtworkChanged()
        report(HudToast(systemImage: "checkmark", title: String(localized: done)))
      } catch {
        report(HudToast(systemImage: "exclamationmark.triangle", title: WorkerAdminErrorText.text(error)))
      }
    }
  }
}

/// The title editor's sections, then More › the maintenance actions. One list for the toolbar's More
/// (iOS, macOS) and the hero's More (tvOS, iOS).
struct TitleImageAdminMenuItems: View {
  let actions: TitleImageAdminActions

  var body: some View {
    ForEach(TitleEditorSection.menuRows) { row in
      Button { actions.onEdit(row.section) } label: {
        Label(row.title, systemImage: row.systemImage)
      }
    }
    TitleTrailerMenu(actions: actions)
    Menu {
      Button { actions.refresh(.logo) } label: {
        Label("Refresh Logo", systemImage: "arrow.clockwise")
      }
      Button { actions.refresh(.poster) } label: {
        Label("Refresh Poster", systemImage: "arrow.clockwise")
      }
      Button { actions.refresh(.cover) } label: {
        Label("Refresh Cover", systemImage: "arrow.clockwise")
      }
      Button { actions.refresh(.backdrop) } label: {
        Label("Refresh Backdrop", systemImage: "arrow.clockwise")
      }
      Divider()
      Button(role: .destructive) { actions.forget(.logo) } label: {
        Label("Forget Logo", systemImage: "trash")
      }
      .systemDestructiveTint()
      Button(role: .destructive) { actions.forget(.poster) } label: {
        Label("Forget Poster", systemImage: "trash")
      }
      .systemDestructiveTint()
      Button(role: .destructive) { actions.forget(.cover) } label: {
        Label("Forget Cover", systemImage: "trash")
      }
      .systemDestructiveTint()
      Button(role: .destructive) { actions.forget(.backdrop) } label: {
        Label("Forget Backdrop", systemImage: "trash")
      }
      .systemDestructiveTint()
      Divider()
      Button { actions.resetLocalCache() } label: {
        Label("Reset Local Cache", systemImage: "externaldrive.badge.xmark")
      }
      Button { actions.showStats() } label: {
        Label("Worker Stats", systemImage: "chart.bar")
      }
    } label: {
      Label("More Image Actions", systemImage: "ellipsis.circle")
    }
  }
}

/// «Trailer ›»: the worker's order, one of the title's trailers by source, or none.
private struct TitleTrailerMenu: View {
  let actions: TitleImageAdminActions

  var body: some View {
    if let options = actions.trailers, !options.all.isEmpty || options.choice != .automatic {
      Menu {
        Picker(selection: Binding(get: { Self.tag(options.choice, in: options.all) },
                                  set: { actions.chooseTrailer(Self.choice(for: $0, in: options.all)) })) {
          Text("Automatic").tag("auto")
          ForEach(Self.labelled(options.all), id: \.trailer.url) { row in
            Text(row.label).tag(row.trailer.url.absoluteString)
          }
          Text("No Trailer").tag("off")
        } label: {
          Text("Trailer")
        }
        .pickerStyle(.inline)
      } label: {
        Label("Trailer", systemImage: "film")
      }
    }
  }

  /// «Flex · Frisco King Season 1», «Apple TV · Official Teaser».
  /// A file number is no name («Film.ru · 19487757109862»), a cut without sound says so, and
  /// rows still alike are counted (Sasha, 2026-12-26).
  static func labelled(_ all: [HeroTrailerRef]) -> [(trailer: HeroTrailerRef, label: String)] {
    var seen: [String: Int] = [:]
    return all.map { trailer in
      let name = trailer.name?.trimmingCharacters(in: .whitespaces)
      let parts = [TitleImageSource.name(trailer.source),
                   name.flatMap { $0.contains(where: \.isLetter) ? $0 : nil },
                   trailer.hasSound ? nil : "Trailer_NoSound".localized]
      let label = parts.compactMap { $0 }.joined(separator: " · ")
      let count = seen[label, default: 0] + 1
      seen[label] = count
      return (trailer, count > 1 ? "\(label) · \(count)" : label)
    }
  }

  /// A chosen link is matched by its file: signed links change only their query.
  static func tag(_ choice: TrailerChoice, in all: [HeroTrailerRef]) -> String {
    switch choice {
    case .automatic: return "auto"
    case .off: return "off"
    case .trailer(let url, _):
      return all.first { $0.url.host() == url.host() && $0.url.path() == url.path() }?.url.absoluteString
        ?? url.absoluteString
    }
  }

  static func choice(for tag: String, in all: [HeroTrailerRef]) -> TrailerChoice {
    switch tag {
    case "auto": return .automatic
    case "off": return .off
    default:
      guard let trailer = all.first(where: { $0.url.absoluteString == tag }) else { return .automatic }
      return .trailer(trailer.url, source: trailer.source)
    }
  }
}

#if os(tvOS)
extension TitleImageAdminActions {
  /// `TitleImageAdminMenuItems` for the title hero's «…», whose menu is UIKit's there.
  @MainActor
  func tvMenuRows() -> [UIMenuElement] {
    typealias Menus = MediaItemTVHeroMenus
    let refreshSymbol = "arrow.clockwise"
    var rows: [UIMenuElement] = TitleEditorSection.menuRows.map { row in
      Menus.row(row.title, symbol: row.systemImage) { onEdit(row.section) }
    }
    if let options = trailers, !options.all.isEmpty || options.choice != .automatic {
      let chosen = TitleTrailerMenu.tag(options.choice, in: options.all)
      let choices = [("auto", "Automatic".localized)]
        + TitleTrailerMenu.labelled(options.all).map { ($0.trailer.url.absoluteString, $0.label) }
        + [("off", "No Trailer".localized)]
      rows.append(UIMenu(title: "Trailer".localized, image: UIImage(systemName: "film"),
                         options: .singleSelection, children: choices.map { tag, title in
        UIAction(title: title, state: tag == chosen ? .on : .off) { _ in
          chooseTrailer(TitleTrailerMenu.choice(for: tag, in: options.all))
        }
      }))
    }
    rows.append(UIMenu(title: "More Image Actions".localized, image: UIImage(systemName: "ellipsis.circle"), children: [
      Menus.group("", [
        Menus.row("Refresh Logo".localized, symbol: refreshSymbol) { refresh(.logo) },
        Menus.row("Refresh Poster".localized, symbol: refreshSymbol) { refresh(.poster) },
        Menus.row("Refresh Cover".localized, symbol: refreshSymbol) { refresh(.cover) },
        Menus.row("Refresh Backdrop".localized, symbol: refreshSymbol) { refresh(.backdrop) }
      ]),
      Menus.group("", [
        Menus.row("Forget Logo".localized, symbol: "trash", destructive: true) { forget(.logo) },
        Menus.row("Forget Poster".localized, symbol: "trash", destructive: true) { forget(.poster) },
        Menus.row("Forget Cover".localized, symbol: "trash", destructive: true) { forget(.cover) },
        Menus.row("Forget Backdrop".localized, symbol: "trash", destructive: true) { forget(.backdrop) }
      ]),
      Menus.group("", [
        Menus.row("Reset Local Cache".localized, symbol: "externaldrive.badge.xmark") { resetLocalCache() },
        Menus.row("Worker Stats".localized, symbol: "chart.bar") { showStats() }
      ])
    ]))
    return rows
  }
}
#endif

// MARK: - Preview

#if DEBUG
@MainActor
enum TitleImagePickerPreviewData {
  static func candidate(_ path: String, lang: String, w: Int, h: Int, vote: Double) -> WorkerImageAdminCandidate {
    let json = """
    {"url":"https://image.tmdb.org/t/p/original\(path)","lang":"\(lang)","from":"png",\
    "width":\(w),"height":\(h),"vote":\(vote)}
    """
    // swiftlint:disable:next force_try
    return try! JSONDecoder().decode(WorkerImageAdminCandidate.self, from: Data(json.utf8))
  }

  private static func served(_ file: WorkerImageAdminCandidate, pinned: Bool = false) -> WorkerImageAdminServedAsset {
    WorkerImageAdminServedAsset(url: file.url, source: file.source ?? "tmdb", lang: file.lang, pinned: pinned)
  }

  /// Logos that TMDB still has, «Дюна»'s covers and backdrops. No Russian logo: its place is
  /// empty, with the English one shown instead.
  private static var catalogs: [WorkerImageAdminKind: WorkerImageAdminCatalog] {
    let logo = candidate("/66NvmhvjxA7aWQ1TxTV5qBpOZ0k.png", lang: "en", w: 1500, h: 500, vote: 5.6)
    let logos = WorkerImageAdminCatalog(
      ok: true, id: "1", kind: "logo", tmdb: "movie/438631",
      ru: [],
      en: [candidate("/5Maob4o5w8oZnNeYpCDyVFD3M7X.png", lang: "en", w: 800, h: 200, vote: 5.8), logo],
      und: [],
      stored: nil,
      served: served(logo),
      servedByLanguage: ["ru": served(logo), "en": served(logo)]
    )
    let lettered = candidate("/jYEW5xZkZk2WTrdbMGAPFuBqbDc.jpg", lang: "en", w: 3840, h: 2160, vote: 5.4)
    let frame = "/iopYFB1b6Bh7FWZh3onQhph1sih.jpg"
    let backdrops = WorkerImageAdminCatalog(
      ok: true, id: "1", kind: "backdrop", tmdb: "movie/438631",
      ru: [],
      en: [lettered],
      und: [candidate(frame, lang: "und", w: 3840, h: 2160, vote: 5.7),
            candidate("/lzWHmYdfeFiMIY4JaMmtR7GEli3.jpg", lang: "und", w: 1920, h: 1080, vote: 5.2)],
      // swiftlint:disable:next force_try
      stored: [try! JSONDecoder().decode(WorkerImageAdminStoredAsset.self, from: Data(
        #"{"url":"https://image.tmdb.org/t/p/original\#(frame)","pinned":true,"width":3840,"height":2160}"#.utf8))]
    )
    let covers = WorkerImageAdminCatalog(
      ok: true, id: "1", kind: "cover", tmdb: "movie/438631",
      ru: [],
      en: [lettered],
      und: [],
      stored: nil,
      served: served(lettered),
      servedByLanguage: ["ru": served(lettered), "en": served(lettered)]
    )
    return [.logo: logos, .cover: covers, .backdrop: backdrops]
  }

  static var report: TitleReportModel {
    TitleReportModel(target: irelandTarget, report: WorkerTitleReport(
      titleID: 48211, kind: "movie", type: "movie", russianName: "Курс на Ирландию", originalName: "Irish Wish",
      year: 2024, genres: ["romance", "comedy"], countries: ["США", "Ирландия"],
      ratings: ["imdb": .init(value: 5.2, votes: 41_230), "kinopoisk": .init(value: 5.9, votes: 12_804)],
      idCount: 9, manualIDCount: 2, doubtfulIDCount: 1))
  }

  static var details: TitleDetailsModel {
    TitleDetailsModel(target: irelandTarget, details: WorkerTitleDetails(
      sources: ["ru": .init(title: "Курс на Ирландию", overview: "Молодая актриса едет в Ирландию на съёмки и остаётся там дольше, чем собиралась."),
                "en": .init(title: "Irish Course", tagline: "Stay a little longer.", overview: "An actress comes to Ireland for a shoot and stays.")],
      edits: ["ru": .init(tagline: "Остаться чуть дольше")]))
  }

  static var ids: TitleIDsModel {
    TitleIDsModel(target: irelandTarget, ids: WorkerTitleIDs(ids: [
      "imdb": .init(value: "tt46269844", method: "manual"), "tmdb": .init(value: "movie/1514962", method: "imdb"),
      "kinopoisk": .init(value: "7340125", method: "title", confidence: 0.8),
      "wikidata": .init(value: "Q118897254", method: "fribb"), "watchmode": .init(value: "1893412", method: "tmdb"),
      "rottentomatoes": .init(value: "m/irish_wish", method: "wikidata"), "letterboxd": .init(value: "irish-wish", method: "tmdb"),
      "netflix": .init(value: "81458424", method: "justwatch"),
    ], kind: "movie"), candidates: finds + [
      .init(source: "okko", value: "movie/irish-wish", origin: .watch, via: "Okko",
            url: URL(string: "https://okko.tv/movie/irish-wish")!),
    ])
  }

  /// Finds by name, as the worker tells of them: a page that fits, and a playlist of an older
  /// series of the same name (what VK answered for the 2027 «Спасатели Малибу»).
  static var finds: [TitleIDCandidate] {
    var page = TitleIDFacts()
    page.query = "Курс на Ирландию"
    page.name = "Курс на Ирландию"
    page.original = "Irish Wish"
    page.about = "мелодрама, комедия, США"
    page.year = 2024
    page.picture = URL(string: "https://www.film.ru/sites/default/files/movies/posters/51456552-12051657.jpg")
    page.supports = [.originalName, .name, .year]
    var list = TitleIDFacts()
    list.query = "Спасатели Малибу"
    list.name = "Спасатели Малибу/Сезон 5"
    list.owner = "2025_PAMELA ANDERSON_LEGEND_ILovePammy"
    list.picture = URL(string: "https://image.tmdb.org/t/p/w780/fqry4uxJuyFcSR3locllFwxES3K.jpg")
    list.videos = 22
    list.uploaded = Date(timeIntervalSince1970: 1_495_200_000)...Date(timeIntervalSince1970: 1_495_301_191)
    list.updated = Date(timeIntervalSince1970: 1_495_301_191)
    list.titleYear = 2027
    list.premiere = Date(timeIntervalSince1970: 1_798_934_400)
    list.supports = [.name]
    list.doubts = [.unreleased, .beforePremiere, .unknownYear, .nameOnly]
    return [
      .init(source: "filmru", value: "movies/kurs-na-irlandiyu", origin: .search, via: "Film.ru",
            url: URL(string: "https://www.film.ru/movies/kurs-na-irlandiyu")!, facts: page),
      .init(source: "vkvideo_page", value: "playlist/-102814524_5", origin: .search, via: "VK Видео",
            url: URL(string: "https://vkvideo.ru/playlist/-102814524_5")!, facts: list),
    ]
  }

  static let irelandTarget = TitleImagePickerTarget(kinopubID: 130027, imdb: 46269844,
                                                    title: "Курс на Ирландию")

  static func file(_ url: String, lang: String, source: String, w: Int, h: Int) -> WorkerImageAdminCandidate {
    let json = """
    {"url":"\(url)","lang":"\(lang)","source":"\(source)","width":\(w),"height":\(h)}
    """
    // swiftlint:disable:next force_try
    return try! JSONDecoder().decode(WorkerImageAdminCandidate.self, from: Data(json.utf8))
  }

  static var irelandModel: TitleImagePickerModel {
    let filmRu = "https://www.film.ru/sites/default/files/movies/posters/51456552-12051657.jpg"
    let tmdbEn = "https://image.tmdb.org/t/p/original/fqry4uxJuyFcSR3locllFwxES3K.jpg"
    /// A long list: the same few pictures again under other addresses.
    func more(_ count: Int, lang: String, source: String) -> [WorkerImageAdminCandidate] {
      (1...count).map { index in
        file("https://www.film.ru/sites/default/files/movies/posters/51456552-1205\(index.isMultiple(of: 2) ? 1657 : 1561).jpg?\(lang)\(index)", lang: lang, source: source,
             w: 1000 + index * 40, h: 1500 + index * 60)
      }
    }
    let posters = WorkerImageAdminCatalog(
      ok: true, id: "130027", kind: "poster", tmdb: nil,
      ru: [file(filmRu, lang: "ru", source: "filmru", w: 1000, h: 1500),
           file("https://www.film.ru/sites/default/files/movies/posters/51456552-12051561.jpg",
                lang: "ru", source: "filmru", w: 1200, h: 1800)],
      en: more(3, lang: "en", source: "fanart") + [file(tmdbEn, lang: "en", source: "tmdb", w: 2000, h: 3000)],
      und: more(2, lang: "und", source: "tvdb"),
      // swiftlint:disable:next force_try
      stored: [try! JSONDecoder().decode(WorkerImageAdminStoredAsset.self, from: Data(
        #"{"url":"\#(tmdbEn)","lang":"en","pinned":false,"width":2000,"height":3000}"#.utf8))],
      extra: ["zh": more(2, lang: "zh", source: "tmdb"), "vi": more(1, lang: "vi", source: "tmdb"),
              "de": more(4, lang: "de", source: "fanart")],
      served: WorkerImageAdminServedAsset(url: filmRu, source: "filmru", lang: "ru", pinned: false),
      editedAt: Int64(Date().timeIntervalSince1970 * 1000),
      servedByLanguage: [
        "ru": WorkerImageAdminServedAsset(url: filmRu, source: "filmru", lang: "ru", pinned: false),
        "en": WorkerImageAdminServedAsset(url: tmdbEn, source: "tmdb", lang: "en", pinned: false),
      ]
    )
    return TitleImagePickerModel(target: irelandTarget, userLanguage: .ru,
                                 catalogs: catalogs.merging([.poster: posters]) { _, new in new })
  }
}
#endif

/// What the picker says when a worker call fails. A network that won't let us reach any
/// name of the worker (public Wi‑Fi filters cut the TLS handshake, Sasha 2026-12-14) gets
/// a plain sentence instead of the system's «ошибка TLS».
enum WorkerAdminErrorText {
  static func text(_ error: Error) -> String {
    if WorkerImageAdminClient.isHostUnreachable(error) {
      return String(localized: "This network won’t let the app reach the Piratic server. Try another network or a VPN.")
    }
    // A dropped request is nobody's answer: never the system's «cancelled».
    if error.isCancellation { return "Check your connection and try again.".localized }
    return error.localizedDescription
  }
}
