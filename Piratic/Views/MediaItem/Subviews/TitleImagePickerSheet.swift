//
//  TitleImagePickerSheet.swift
//  Piratic
//
//  "Change Images": which logo, poster, cover and backdrop the worker serves for a
//  title. Cover is a wide picture with lettering; backdrop stays textless. Files come
//  from TMDB, fanart.tv, TheTVDB, TVmaze, ThePosterDB, tvoe, Kinopoisk, Wikidata and the admin's own
//  uploads (workers/tmdb-proxy/src/sources.js); chips filter the grid by source, the
//  way Silo's Edit Metadata › Images does.
//  The sheet, grid and toolbar policy are AniShelf's poster picker
//  (`PosterSelectionView` / `PosterGridView`, github.com/samuelhe52/AniShelf); the
//  per-language selection and the worker writes are ours.
//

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
  /// The segment the sheet opens on: a poster card's menu opens Poster (Sasha, 2026-11-26).
  var initialKind: WorkerImageAdminKind = .logo
  /// The card's Kinopoisk id: its picture address carries it, and «На карточках» must ask
  /// the card's own address to show the picture cards hold.
  var kinopoisk: Int? = nil

  var id: Int { kinopubID }
}

extension WorkerImageAdminKind {
  /// Logos, covers and posters are pinned one per language; a backdrop is one per title.
  var picksPerLanguage: Bool { self != .backdrop }

  /// Cards draw the poster and the cover; the logo and backdrop are on the title page.
  var isOnCards: Bool { self == .poster || self == .cover }
}

/// Opens on a Logo / Cover / Backdrop segment. Logos and covers take one pick per
/// language (ru, en, and und for logos), the way the worker stores them; a backdrop is
/// one picture per title in the worker, so its grid takes one pick across all languages.
/// Cover lists language-tagged TMDB backdrops only. With no pick stored, each language
/// starts on its most-voted file. Save drops what the worker had for that kind and pins
/// exactly what is selected, so no automatic choice is left behind next to a pick.
struct TitleImagePickerSheet: View {
  let target: TitleImagePickerTarget
  let images: TitleImageRoute
  /// After a save: drop the device's copies of this title's pictures.
  let onSaved: () async -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var model: TitleImagePickerModel
  @State private var kind: WorkerImageAdminKind = .logo
  @State private var showsLinkEntry = false
  @State private var linkText = ""
#if !os(tvOS)
  @State private var photoItem: PhotosPickerItem?
  @State private var showsPhotoPicker = false
  @State private var showsFileImporter = false
  /// A picture read and ready to upload, waiting for its language.
  @State private var pendingUpload: TitleImageUpload?
#endif

  init(target: TitleImagePickerTarget,
       images: TitleImageRoute,
       onSaved: @escaping () async -> Void,
       initialKind: WorkerImageAdminKind = .logo,
       model: TitleImagePickerModel? = nil) {
    self.target = target
    self.images = images
    self.onSaved = onSaved
    _kind = State(initialValue: initialKind)
    _model = State(initialValue: model ?? TitleImagePickerModel(
      target: target,
      client: WorkerImageAdminTokenStore.client(proxyBaseURL: images.baseURL),
      userLanguage: images.language == "en" ? .en : .ru
    ))
  }

  var body: some View {
    NavigationStack {
      ScrollViewReader { scroller in
        ScrollView {
          VStack(alignment: .leading, spacing: TitleImagePickerMetrics.sectionSpacing) {
#if os(tvOS)
            tvHeader
#endif
            HStack(spacing: 12) {
              Picker("Image Kind", selection: $kind) {
                Text("Logo").tag(WorkerImageAdminKind.logo)
                Text("Poster").tag(WorkerImageAdminKind.poster)
                Text("Cover").tag(WorkerImageAdminKind.cover)
                Text("Backdrop").tag(WorkerImageAdminKind.backdrop)
              }
#if os(tvOS)
              // No switches over a window on Apple TV (Sasha, 2026-12-27).
              .pickerStyle(.menu)
#else
              .pickerStyle(.segmented)
              .labelsHidden()
              .fixedSize()
#endif
              Spacer(minLength: 0)
#if os(tvOS)
              Button {
                linkText = ""
                showsLinkEntry = true
              } label: {
                Label("Image Link", systemImage: "link")
              }
              .disabled(model.isSaving)
#else
              addImageMenu
#endif
            }
#if os(iOS) || os(visionOS)
            // Four segments and a button: on a phone the button keeps only its symbol.
            .labelStyle(TitleImagePickerToolbarLabelStyle())
#endif

            sourceChips

            content
              .frame(maxWidth: .infinity)
          }
          .padding(.horizontal, TitleImagePickerMetrics.horizontalPadding)
#if os(macOS)
          // iOS gets this gap from the navigation bar; the Mac sheet ends flush with it.
          .padding(.vertical, 16)
#endif
          .frame(maxWidth: TitleImagePickerMetrics.maxContentWidth)
          .frame(maxWidth: .infinity)
        }
        .onChange(of: model.servedChangedByLanguage) { _, changed in
          guard changed == kind else { return }
          withAnimation { scroller.scrollTo(Self.currentSectionID, anchor: .top) }
        }
      }
      .animation(.default, value: model.phase(for: kind))
      .navigationTitle(target.title)
      .sheetInlineNavigationTitle()
#if !os(tvOS)
      .sheetCloseAndSave(close: { closeButton }, save: { saveButton })
#endif
    }
    .task(id: kind) { await model.load(kind) }
    // The tiles ask for TMDB files through this sheet's own route, wherever it opens from.
    .environment(\.titleImageRoute, images)
#if !os(tvOS)
#if os(iOS) || os(visionOS)
    // Presented from the sheet, not from inside the Menu: a PhotosPicker row in a Menu
    // lost its presentation when the menu closed (Sasha 2026-12-13, «кнопка не рабочая»).
    .photosPicker(isPresented: $showsPhotoPicker, selection: $photoItem, matching: .images)
#endif
    .onChange(of: photoItem) { _, item in
      guard let item else { return }
      photoItem = nil
      Task { await readUpload { try await item.loadTransferable(type: Data.self) } }
    }
    .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.image]) { result in
      guard case .success(let url) = result else { return }
      Task {
        await readUpload {
          let scoped = url.startAccessingSecurityScopedResource()
          defer { if scoped { url.stopAccessingSecurityScopedResource() } }
          return try Data(contentsOf: url)
        }
      }
    }
#endif
    .choiceAlert(linkAlertTitle, isPresented: $showsLinkEntry, presenting: kind,
                 urlField: ChoiceAlertURLField(prompt: "https://image.tmdb.org/t/p/original/…", text: $linkText)) { kind in
      let pins = kind.picksPerLanguage
        ? model.languageOrder(for: kind).map { language in
            ChoiceAlertAction(language.pickerTitle) { pinLink(language: language) }
          }
        : [ChoiceAlertAction("Pin".localized) { pinLink(language: .und) }]
      return pins + [ChoiceAlertAction("Cancel".localized, role: .cancel)]
    } message: { _ in linkAlertMessage }
#if os(iOS) || os(visionOS)
    .presentationDragIndicator(.visible)
#endif
    .presentationSizing(.page)
    .macSheetFrame(width: 900, height: 680)
  }

  /// DEBUG `-PIRATICOpenImagePicker logo|cover|backdrop`: the title page opens this sheet on load.
  static var launchKind: WorkerImageAdminKind? {
#if DEBUG
    UserDefaults.standard.string(forKey: "PIRATICOpenImagePicker").flatMap(WorkerImageAdminKind.init(rawValue:))
#else
    nil
#endif
  }

  private var linkAlertTitle: String {
    switch kind {
    case .logo: "Logo by Link".localized
    case .cover: "Cover by Link".localized
    case .poster: "Poster by Link".localized
    case .backdrop: "Backdrop by Link".localized
    }
  }

  private var linkAlertMessage: String {
    switch kind {
    case .logo: "Replaces the logo of the language you choose.".localized
    case .cover: "Replaces the cover of the language you choose.".localized
    case .poster: "Replaces the poster of the language you choose.".localized
    case .backdrop: "Replaces the title's backdrop.".localized
    }
  }

  private func pinLink(language: WorkerArtworkLanguageTag) {
    let link = linkText
    let kind = kind
    Task {
      if await model.pinLink(link, kind: kind, language: language) {
        await onSaved()
      }
    }
  }

  /// Source chips over the grid: All, then each source with its count. Source keys
  /// are the worker's secrets (FANART_API_KEY, TVDB_API_KEY), not the app's.
  @ViewBuilder
  private var sourceChips: some View {
    let chips = model.sourceChips(for: kind)
    if chips.count > 1 {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          chip(title: String(localized: "All"), count: chips.reduce(0) { $0 + $1.count },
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
#if os(tvOS)
        .padding(.vertical, 20)
#endif
      }
#if !os(tvOS)
      .scrollClipDisabled()
#endif
    }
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
#if !os(tvOS)
      .font(.subheadline)
#endif
    }
#if os(tvOS)
    .buttonStyle(.bordered)
#else
    .buttonStyle(.bordered)
    .buttonBorderShape(.capsule)
    .tint(selected ? .accentColor : nil)
#endif
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

#if !os(tvOS)
  /// One «Add» menu (Sasha 2026-12-13): Photos first on iPhone and iPad, then a file, then a
  /// link. The Mac has no Photos row (its Photo Library picker was of no use there).
  private var addImageMenu: some View {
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
      Button {
        linkText = ""
        showsLinkEntry = true
      } label: {
        Label("Image Link", systemImage: "link")
      }
    } label: {
      Label("Add Image", systemImage: "photo.badge.plus")
    }
    .fixedSize()
    .disabled(model.isSaving)
    // On the button: the iPad popover points at «Добавить», not at the sheet's edge.
    .choiceAlert("Upload For".localized, style: .confirmationDialog,
                 isPresented: uploadLanguageBinding, presenting: kind) { kind in
      model.languageOrder(for: kind).map { language in
        ChoiceAlertAction(language.pickerTitle) { upload(language: language) }
      } + [ChoiceAlertAction("Cancel".localized, role: .cancel) { pendingUpload = nil }]
    }
  }

  private var uploadLanguageBinding: Binding<Bool> {
    Binding(get: { pendingUpload != nil && kind.picksPerLanguage },
            set: { if !$0 { pendingUpload = nil } })
  }

  /// Reads the picture, then asks for its language (a backdrop has none) and uploads.
  private func readUpload(_ read: @escaping () async throws -> Data?) async {
    do {
      guard let data = try await read(), let prepared = TitleImageUpload(data: data) else {
        model.reportUploadError(String(localized: "This file is not a picture."))
        return
      }
      pendingUpload = prepared
      // A backdrop has no language: no question, straight up.
      if !kind.picksPerLanguage { upload(language: .und) }
    } catch {
      model.reportUploadError(WorkerAdminErrorText.text(error))
    }
  }

  private func upload(language: WorkerArtworkLanguageTag) {
    guard let prepared = pendingUpload else { return }
    pendingUpload = nil
    let kind = kind
    Task {
      if await model.upload(prepared, kind: kind, language: language) {
        await onSaved()
      }
    }
  }
#endif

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
        // Only refreshing cards: the edit token reloads them; the page's full reset
        // (metadata, ids) is for pins.
        let pins = model.hasChanges
        if await model.save() {
          if pins { await onSaved() }
          dismiss()
        }
      }
    } label: {
      SheetConfirmLabel("Save Images")
    }
    .disabled(!model.canSave || model.isSaving)
  }

#if os(tvOS)
  /// tvOS sheets have no toolbar; Menu closes, and Save sits above the grid.
  private var tvHeader: some View {
    HStack(spacing: 24) {
      Text(target.title)
        .font(.title2)
        .lineLimit(1)
      Spacer()
      saveButton
        .buttonStyle(.bordered)
    }
  }
#endif

  @ViewBuilder
  private var content: some View {
    switch model.phase(for: kind) {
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
        Button("Try Again") { Task { await model.load(kind, force: true) } }
          // A reload mid-Save would replace the selections Save is still writing.
          .disabled(model.isSaving)
      }
    case .loaded:
      let sections = model.sections(for: kind)
      if sections.isEmpty {
        // What cards get stays visible even when a source filter empties the grid.
        let current = model.currentImages(for: kind)
        if !current.isEmpty {
          currentSection(current)
        }
        ContentUnavailableView(
          "No Images",
          systemImage: "photo.on.rectangle",
          description: Text("No source has images of this kind for this title.")
        )
        if let message = model.saveError {
          Text(verbatim: message)
            .font(.footnote)
            .foregroundStyle(.red)
        }
      } else {
        VStack(alignment: .leading, spacing: TitleImagePickerMetrics.sectionSpacing) {
          if let message = model.saveError {
            Text(verbatim: message)
              .font(.footnote)
              .foregroundStyle(.red)
          }
          let current = model.currentImages(for: kind)
          if !current.isEmpty {
            currentSection(current)
          }
          ForEach(sections) { section in
            languageSection(section)
          }
        }
      }
    }
  }

  private static let currentSectionID = "title-image-picker-current"

  /// What the worker has for this title now: a pin, or its own automatic choice.
  private func currentSection(_ images: [TitleImagePickerCurrent]) -> some View {
    VStack(alignment: .leading, spacing: TitleImagePickerMetrics.headerSpacing) {
      Text("On the Title Now")
        .font(.headline)
        .id(Self.currentSectionID)
      LazyVGrid(
        columns: [GridItem(
          .adaptive(minimum: TitleImagePickerMetrics.minTileWidth(kind),
                    maximum: TitleImagePickerMetrics.maxTileWidth(kind)),
          spacing: TitleImagePickerMetrics.gridSpacing
        )],
        alignment: .leading,
        spacing: TitleImagePickerMetrics.gridSpacing
      ) {
        // Cards fetched before the last change: their own picture, as they draw it, in
        // place of the file the worker would send now (checked in the grid below).
        let cardURL = model.cardsBehind.contains(kind) ? model.cardImageURL(for: kind) : nil
        if let cardURL {
          TitleImageTile(kind: kind, previewURL: cardURL, isSelected: false) {
            Text("On Cards")
          }
        }
        ForEach(cardURL != nil && model.leadsWithServed(kind) ? Array(images.dropFirst()) : images) { image in
          TitleImageTile(kind: image.kind, previewURL: image.previewURL, isSelected: false,
                         badge: image.source.map(TitleImageSource.badge),
                         originalURL: URL(string: image.url)) {
            HStack(spacing: 6) {
              Text(verbatim: image.title)
              Text(verbatim: "·")
              if image.isPinned {
                Label("Pinned", systemImage: "pin.fill")
                  .labelStyle(TitleImageCaptionLabelStyle())
              } else {
                Text("Automatic")
              }
            }
          }
        }
      }
      if model.cardsBehind.contains(kind) {
        Text("Cards still show the earlier picture. Save to show the one checked below.")
          .font(.footnote)
          .foregroundStyle(.secondary)
      } else if model.servedChangedByLanguage == kind {
        Text("With the new language, cards show this picture.")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
  }

  private func languageSection(_ section: TitleImagePickerSection) -> some View {
    VStack(alignment: .leading, spacing: TitleImagePickerMetrics.headerSpacing) {
      HStack(alignment: .firstTextBaseline) {
        Text(verbatim: section.title)
          .font(.headline)
        Text(verbatim: "\(section.files.count)")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      TitleImageGrid(
        kind: section.kind,
        files: section.files,
        selectedURL: model.selectedURL(kind: section.kind, language: section.language),
        onSelect: { model.select($0, language: section.language, kind: section.kind) },
        languageMark: languageMark(for: section.kind)
      )
    }
  }

  /// Every tab: a backdrop filed under a language moves to Cover, a cover filed as
  /// textless to Backdrop (Sasha 2026-12-09, «Уэнтуорт»).
  private func languageMark(for kind: WorkerImageAdminKind)
    -> ((WorkerImageAdminCandidate) -> TitleImageLanguageMark)? {
    return { [model] file in
      TitleImageLanguageMark(
        current: file.lang.flatMap { $0 == "und" ? nil : $0 },
        isCorrected: model.isLanguageCorrected(file, kind: kind),
        original: model.originalLanguage(kind: kind),
        set: { correction in
          Task { await model.setLanguage(file, correction: correction, kind: kind) }
        }
      )
    }
  }
}

// MARK: - Grid

/// AniShelf's `PosterGridView`: an adaptive grid of the files at their own aspect ratio,
/// a ring and a checkmark outside the clip for the selection, and here the votes and the
/// size underneath.
private struct TitleImageGrid: View {
  let kind: WorkerImageAdminKind
  let files: [WorkerImageAdminCandidate]
  let selectedURL: String?
  let onSelect: (WorkerImageAdminCandidate) -> Void
  /// The tile's «Image Language» menu.
  var languageMark: ((WorkerImageAdminCandidate) -> TitleImageLanguageMark)? = nil

  var body: some View {
    LazyVGrid(
      columns: [GridItem(
        .adaptive(minimum: TitleImagePickerMetrics.minTileWidth(kind),
                  maximum: TitleImagePickerMetrics.maxTileWidth(kind)),
        spacing: TitleImagePickerMetrics.gridSpacing
      )],
      alignment: .leading,
      spacing: TitleImagePickerMetrics.gridSpacing
    ) {
      ForEach(files) { file in
        Button {
          onSelect(file)
        } label: {
          TitleImageTile(kind: kind, previewURL: file.previewURL(kind: kind),
                         isSelected: file.url == selectedURL,
                         badge: TitleImageSource.badge(file.source ?? "tmdb"),
                         originalURL: URL(string: file.url),
                         languageMark: languageMark?(file)) {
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
#if os(tvOS)
        .buttonStyle(.card)
#else
        .buttonStyle(.plain)
#endif
        .accessibilityAddTraits(file.url == selectedURL ? .isSelected : [])
      }
    }
  }
}

private struct TitleImageTile<Caption: View>: View {
  let kind: WorkerImageAdminKind
  let previewURL: URL?
  let isSelected: Bool
  /// The box the picture fills or fits; posters (title and season) are 2:3.
  var boxAspectRatio: CGFloat? = nil
  /// Where the file comes from, on the picture's corner (TMDB, FANART, TVDB, …).
  var badge: String? = nil
  /// The full-size file at its source; the badge (Mac) and the context menu open it.
  var originalURL: URL? = nil
  /// «Image Language» in the context menu: what the picture's lettering really is.
  var languageMark: TitleImageLanguageMark? = nil
  @ViewBuilder let caption: () -> Caption
  @Environment(\.openURL) private var openURL
  @Environment(\.titleImageRoute) private var images

  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: TitleImagePickerMetrics.cornerRadius, style: .continuous)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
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
        .overlay(alignment: .topTrailing) {
          ZStack {
            if isSelected {
              Image(systemName: "checkmark.circle.fill")
                .font(.title3.weight(.semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.accentColor)
                .background(Circle().fill(.background).padding(-1.5))
                .transition(.scale(scale: 0.4).combined(with: .opacity))
                .accessibilityHidden(true)
            }
          }
          .offset(x: TitleImagePickerMetrics.badgeOffset, y: -TitleImagePickerMetrics.badgeOffset)
        }
        .animation(.snappy(duration: 0.2), value: isSelected)

      caption()
      .font(.caption)
      .monospacedDigit()
      .foregroundStyle(.secondary)
      .lineLimit(1)
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
#if !os(tvOS)
    .contextMenu {
      if let originalURL {
        Button("Open Original", systemImage: "arrow.up.forward.square") { openURL(originalURL) }
      }
      if let languageMark {
        languageMenu(languageMark)
      }
    }
#endif
  }

  /// Files the picture under the language its lettering is really in (Sasha 2026-12-09:
  /// Kinopoisk's English one-sheet listed under Russian kept the Russian slot from TMDB's
  /// English poster). The worker's ladders read the correction; the grid moves the tile.
  private func languageMenu(_ mark: TitleImageLanguageMark) -> some View {
    Menu("Image Language", systemImage: "character.bubble") {
      Picker("Image Language", selection: Binding(
        get: { mark.current ?? TitleImageLanguageMark.textless },
        set: { code in
          mark.set(code == TitleImageLanguageMark.textless ? .textless : .language(code))
        }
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
    if let previewURL = TMDBImageURL.proxied(previewURL?.absoluteString, proxyBase: images.baseURL) {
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

  static func name(_ code: String) -> String {
    if code == textless { return String(localized: "No Text") }
    return TitleImagePickerSection.languageName(code)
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
#if os(tvOS)
  static let horizontalPadding: CGFloat = 80
  static let maxContentWidth: CGFloat = .infinity
  static let sectionSpacing: CGFloat = 40
  static let headerSpacing: CGFloat = 20
  static let gridSpacing: CGFloat = 40
  static let cornerRadius: CGFloat = 12
  static let logoInset: CGFloat = 24
  static func minTileWidth(_ kind: WorkerImageAdminKind) -> CGFloat { kind == .poster ? 220 : 360 }
  static func maxTileWidth(_ kind: WorkerImageAdminKind) -> CGFloat { kind == .poster ? 300 : 460 }
#else
  static let horizontalPadding: CGFloat = 16
  static let maxContentWidth: CGFloat = 1_100
  static let sectionSpacing: CGFloat = 24
  static let headerSpacing: CGFloat = 10
  static let gridSpacing: CGFloat = 14
  static let cornerRadius: CGFloat = 10
  static let logoInset: CGFloat = 14
  static func minTileWidth(_ kind: WorkerImageAdminKind) -> CGFloat { kind == .logo || kind == .poster ? 150 : 200 }
  static func maxTileWidth(_ kind: WorkerImageAdminKind) -> CGFloat { kind == .logo || kind == .poster ? 220 : 320 }
#endif
  /// A season poster's tile in `SeasonImageBrowserSheet`.
  static let minPosterWidth: CGFloat = 120
  static let maxPosterWidth: CGFloat = 180
  static let selectionRingGap: CGFloat = 3.5
  static let selectionRingWidth: CGFloat = 3
  static let badgeOffset: CGFloat = 6
#if os(tvOS)
  static let sourceBadgeInset: CGFloat = 12
#else
  static let sourceBadgeInset: CGFloat = 6
#endif
}

// MARK: - Season posters

#if !os(tvOS)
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

// MARK: - Model

/// A file the worker stores for the title and serves for one language.
struct TitleImagePickerCurrent: Identifiable {
  let kind: WorkerImageAdminKind
  let language: WorkerArtworkLanguageTag
  let url: String
  let isPinned: Bool
  /// The source of the matching file in the lists, when it is one of them.
  var source: String? = nil
  /// A language other than ru / en / none (`uk`, `ja`, …): the worker's automatic logo
  /// when the title has no Russian or English one.
  var otherLanguage: String? = nil

  var id: String { "\(kind.rawValue)-\(otherLanguage ?? language.rawValue)-\(url)" }

  var title: String { otherLanguage.map(TitleImagePickerSection.languageName) ?? language.pickerTitle }

  var previewURL: URL? {
    let width = kind == .logo ? "w500" : "w780"
    return URL(string: url.replacingOccurrences(of: "/t/p/original/", with: "/t/p/\(width)/"))
  }
}

struct TitleImagePickerSection: Identifiable {
  let kind: WorkerImageAdminKind
  /// The language a pick here is pinned for. A section of another language picks for
  /// the app's language: a Ukrainian or original-language logo stands in for the Russian.
  let language: WorkerArtworkLanguageTag
  let files: [WorkerImageAdminCandidate]
  /// The files' own language when it is not ru / en / none (`uk`, `ja`, …).
  var otherLanguage: String? = nil

  var id: String { "\(kind.rawValue)-\(otherLanguage ?? language.rawValue)" }

  var title: String { otherLanguage.map(Self.languageName) ?? language.pickerTitle }

  /// The language's name in the app's language; TMDB's `cn` is Cantonese.
  static func languageName(_ code: String) -> String {
    if code == WorkerArtworkLanguageTag.und.rawValue { return WorkerArtworkLanguageTag.und.pickerTitle }
    // The worker files Indonesian under `ind`: `id` is the answer's own field.
    let lookup = code == "cn" ? "yue" : code == "ind" ? "id" : code
    guard let name = Locale.current.localizedString(forLanguageCode: lookup) else { return code.uppercased() }
    return name.prefix(1).uppercased() + name.dropFirst()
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

  private let target: TitleImagePickerTarget
  private let client: WorkerImageAdminClient?
  private let userLanguage: WorkerArtworkLanguageTag

  private var phases: [WorkerImageAdminKind: Phase] = [:]
  private var catalogs: [WorkerImageAdminKind: WorkerImageAdminCatalog] = [:]
  /// What is selected now, per kind and language.
  private var selection: [WorkerImageAdminKind: [WorkerArtworkLanguageTag: String]] = [:]
  /// What the worker has pinned, as the catalog reported it.
  private var pinned: [WorkerImageAdminKind: [WorkerArtworkLanguageTag: String]] = [:]
  /// Languages the admin picked a file in since the list loaded. Only those are pinned
  /// on Save: the sheet opens each language on its most-voted file, and pinning that
  /// untouched default (kino.pub's poster on the Russian slot) beat the English file
  /// actually picked (Sasha 2026-12-10, «Тёмная машина»).
  private var touched: [WorkerImageAdminKind: Set<WorkerArtworkLanguageTag>] = [:]
  /// What the worker serves now, per language: a pin, else its stored automatic file.
  private var current: [WorkerImageAdminKind: [TitleImagePickerCurrent]] = [:]

  /// The source chip picked per kind; none = All.
  private var sourceFilters: [WorkerImageAdminKind: String] = [:]

  private(set) var isSaving = false
  private(set) var saveError: String?
  /// The kinds this device's cards were fetched for before the worker last changed them
  /// (Sasha 2026-12-14, «Курс на Ирландию»: the sheet showed film.ru's Russian poster as
  /// current while cards kept TMDB's English one). ✓ then refreshes them. Never a logo or a
  /// backdrop: cards draw neither, the page asks for those again by itself (Sasha
  /// 2026-12-25, «Брачный токсин»).
  private(set) var cardsBehind: Set<WorkerImageAdminKind> = []
  /// The kind whose «Сейчас на странице» changed after «Язык картинки ›» (Sasha 2026-12-14,
  /// «Самый плохой спичрайтер»: the sheet gave no sign what cards would get now). The view
  /// scrolls up to it and says so.
  private(set) var servedChangedByLanguage: WorkerImageAdminKind?

  init(target: TitleImagePickerTarget,
       client: WorkerImageAdminClient?,
       userLanguage: WorkerArtworkLanguageTag) {
    self.target = target
    self.client = client
    self.userLanguage = userLanguage
  }

  /// Preview / fixture: a catalog already in hand.
  init(target: TitleImagePickerTarget,
       userLanguage: WorkerArtworkLanguageTag,
       catalogs: [WorkerImageAdminKind: WorkerImageAdminCatalog]) {
    self.target = target
    self.client = nil
    self.userLanguage = userLanguage
    for (kind, catalog) in catalogs { apply(catalog, kind: kind) }
  }

  func phase(for kind: WorkerImageAdminKind) -> Phase {
    phases[kind] ?? .loading
  }

  /// Backdrops: no language first, then English, then Russian — text-free art leads.
  /// Logos and covers: the app's language first. Cover has no textless bucket.
  func languageOrder(for kind: WorkerImageAdminKind) -> [WorkerArtworkLanguageTag] {
    switch kind {
    case .logo: userLanguage == .en ? [.en, .ru, .und] : [.ru, .en, .und]
    case .cover, .poster: userLanguage == .en ? [.en, .ru] : [.ru, .en]
    case .backdrop: [.und, .en, .ru]
    }
  }

  /// Files listed after the app's languages, a pick there filling the app language's slot:
  /// TMDB's other languages, and for a poster also the ones with no language at all. TMDB
  /// often has a lettered poster untagged — «Пираты XXI века» has only that one (Sasha
  /// 2026-12-17: the sheet showed no TMDB poster and no way to pick it).
  func otherLanguageFiles(_ catalog: WorkerImageAdminCatalog,
                          kind: WorkerImageAdminKind) -> [(code: String, files: [WorkerImageAdminCandidate])] {
    let untagged = catalog.bucket(.und)
    guard kind == .poster, !untagged.isEmpty else { return catalog.extraLanguageSections }
    return [(code: WorkerArtworkLanguageTag.und.rawValue, files: untagged)] + catalog.extraLanguageSections
  }

  func currentImages(for kind: WorkerImageAdminKind) -> [TitleImagePickerCurrent] {
    current[kind] ?? []
  }

  /// «Сейчас на странице» starts with the worker's `served` file.
  func leadsWithServed(_ kind: WorkerImageAdminKind) -> Bool {
    kind.picksPerLanguage && catalogs[kind]?.served != nil
  }

  /// The address this device's cards draw the title's poster / wide cover from, so the
  /// sheet shows their own (cached) picture rather than what the worker would send now.
  func cardImageURL(for kind: WorkerImageAdminKind) -> URL? {
    let raw: String? = switch kind {
    case .poster: CoverArtwork.workerPosterURL(kinopubID: target.kinopubID, imdb: target.imdb,
                                               kinopoisk: target.kinopoisk)
    case .cover: CoverArtwork.workerWideURL(kinopubID: target.kinopubID, imdb: target.imdb,
                                            kinopoisk: target.kinopoisk)
    case .logo, .backdrop: nil
    }
    return raw.flatMap(URL.init(string:))
  }

  func sections(for kind: WorkerImageAdminKind) -> [TitleImagePickerSection] {
    guard let catalog = catalogs[kind] else { return [] }
    let filter = sourceFilter(for: kind)
    let order = languageOrder(for: kind)
    let own = order.compactMap { language -> TitleImagePickerSection? in
      let files = Self.ranked(catalog.bucket(language))
        .filter { filter == nil || ($0.source ?? "tmdb") == filter }
      return files.isEmpty ? nil : TitleImagePickerSection(kind: kind, language: language, files: files)
    }
    // Every other language after them (Sasha 2026-12-01): a pick there is the app
    // language's file. A backdrop is one per title and only ever textless.
    guard kind.picksPerLanguage, let slot = order.first else { return own }
    let others = otherLanguageFiles(catalog, kind: kind).compactMap { extra -> TitleImagePickerSection? in
      let shown = Self.ranked(extra.files).filter { filter == nil || ($0.source ?? "tmdb") == filter }
      return shown.isEmpty ? nil
        : TitleImagePickerSection(kind: kind, language: slot, files: shown, otherLanguage: extra.code)
    }
    .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    return own + others
  }

  func sourceFilter(for kind: WorkerImageAdminKind) -> String? {
    sourceFilters[kind]
  }

  func setSourceFilter(_ source: String?, for kind: WorkerImageAdminKind) {
    sourceFilters[kind] = source
  }

  /// The sources with files in this kind's lists, in the worker's order, with counts.
  func sourceChips(for kind: WorkerImageAdminKind) -> [TitleImageSourceChip] {
    guard let catalog = catalogs[kind] else { return [] }
    var counts: [String: Int] = [:]
    for language in languageOrder(for: kind) {
      for file in catalog.bucket(language) { counts[file.source ?? "tmdb", default: 0] += 1 }
    }
    if kind.picksPerLanguage {
      for (_, files) in otherLanguageFiles(catalog, kind: kind) {
        for file in files { counts[file.source ?? "tmdb", default: 0] += 1 }
      }
    }
    let order = catalog.sources.map(\.id)
    let ranked = counts.keys.sorted { lhs, rhs in
      let l = order.firstIndex(of: lhs) ?? .max, r = order.firstIndex(of: rhs) ?? .max
      return l != r ? l < r : lhs < rhs
    }
    return ranked.map { TitleImageSourceChip(source: $0, count: counts[$0] ?? 0) }
  }

  func reportUploadError(_ message: String) {
    saveError = message
  }

  /// Uploads the picture to the worker and pins it for `language`, like a link.
  func upload(_ image: TitleImageUpload,
              kind: WorkerImageAdminKind,
              language: WorkerArtworkLanguageTag) async -> Bool {
    guard let client else { return false }
    // One worker write at a time: a reload in the middle of Save would drop its plan.
    guard !isSaving else {
      saveError = String(localized: "Wait for the save to finish, then try again.")
      return false
    }
    isSaving = true
    saveError = nil
    defer { isSaving = false }
    do {
      let pinLanguage: WorkerArtworkLanguageTag? = kind.picksPerLanguage ? language : nil
      _ = try await client.upload(kinopubID: target.kinopubID, kind: kind, data: image.data,
                                  contentType: image.contentType, language: pinLanguage,
                                  width: image.width, height: image.height)
      CoverArtwork.refreshTitle(target.kinopubID)
      await load(kind, force: true)
      return true
    } catch {
      saveError = WorkerAdminErrorText.text(error)
      return false
    }
  }

  /// The title's original language, as the worker names it.
  func originalLanguage(kind: WorkerImageAdminKind) -> String? {
    catalogs[kind]?.originalLanguage
  }

  func isLanguageCorrected(_ file: WorkerImageAdminCandidate, kind: WorkerImageAdminKind) -> Bool {
    catalogs[kind]?.overridden.contains(file.url) == true
  }

  /// Files `file` under another language in the worker and lists the kind again, so the
  /// tile moves to its section and the title's pictures follow on every device.
  func setLanguage(_ file: WorkerImageAdminCandidate,
                   correction: WorkerImageAdminClient.LanguageCorrection,
                   kind: WorkerImageAdminKind) async {
    guard let client, !isSaving else { return }
    isSaving = true
    saveError = nil
    defer { isSaving = false }
    do {
      let before = currentImages(for: kind).map(\.url)
      servedChangedByLanguage = nil
      _ = try await client.setLanguage(kinopubID: target.kinopubID, url: file.url, correction: correction)
      CoverArtwork.refreshTitle(target.kinopubID)
      // Quietly: the grid stays where the admin is and the current section updates in place.
      await load(kind, force: true, quiet: true)
      if kind.picksPerLanguage, currentImages(for: kind).map(\.url) != before {
        servedChangedByLanguage = kind
      }
      // A wide picture moves between Cover and Backdrop with its language.
      let sibling: WorkerImageAdminKind? = kind == .cover ? .backdrop : kind == .backdrop ? .cover : nil
      if let sibling, catalogs[sibling] != nil { await load(sibling, force: true) }
    } catch {
      saveError = WorkerAdminErrorText.text(error)
    }
  }

  func selectedURL(kind: WorkerImageAdminKind, language: WorkerArtworkLanguageTag) -> String? {
    selection[kind]?[language]
  }

  /// ✓: a pick to pin, or cards to bring up to what the worker serves.
  var canSave: Bool { hasChanges || !cardsBehind.isEmpty }

  var hasChanges: Bool {
    catalogs.keys.contains { kind in
      let selected = selection[kind] ?? [:]
      // A backdrop opens on the worker's automatic file: only a tap makes it a pick.
      guard kind.picksPerLanguage else {
        return !(touched[kind] ?? []).isEmpty && !selected.isEmpty && selected != (pinned[kind] ?? [:])
      }
      return (touched[kind] ?? []).contains { selected[$0] != nil && selected[$0] != pinned[kind]?[$0] }
    }
  }

  func select(_ file: WorkerImageAdminCandidate,
              language: WorkerArtworkLanguageTag,
              kind: WorkerImageAdminKind) {
    // A pick made while Save runs would be acknowledged by that save without being sent.
    guard !isSaving else { return }
    saveError = nil
    if kind.picksPerLanguage {
      selection[kind, default: [:]][language] = file.url
      touched[kind, default: []].insert(language)
    } else {
      // One backdrop per title in the worker: a pick anywhere replaces the last one.
      selection[kind] = [language: file.url]
      touched[kind] = [language]
    }
  }

  func load(_ kind: WorkerImageAdminKind, force: Bool = false, quiet: Bool = false) async {
    if !force, catalogs[kind] != nil { return }
    guard let client else {
      phases[kind] = .failed(String(localized: "Add the worker admin token in Settings › Advanced."))
      return
    }
    if !(quiet && catalogs[kind] != nil) { phases[kind] = .loading }
    do {
      let imdb = target.imdb.map { TMDBIDFormatter.imdbString(from: $0) }
      let catalog = try await client.catalog(kinopubID: target.kinopubID, kind: kind, imdb: imdb,
                                             sources: true, language: languageOrder(for: kind).first)
      apply(catalog, kind: kind)
      // The page behind the sheet draws the logo and backdrop: it catches up without a ✓.
      if !kind.isOnCards, isBehind(catalog) {
        await CoverArtwork.syncWorkerEdits()
        cardsBehind = cardsBehind.filter { catalogs[$0].map(isBehind) ?? false }
      }
    } catch is CancellationError {
      return
    } catch {
      phases[kind] = .failed(WorkerAdminErrorText.text(error))
    }
  }

  /// Pins the selection. Each pick replaces every file of its language in the worker
  /// (a backdrop pick all backdrops), so nothing automatic stays beside a pin.
  func save() async -> Bool {
    guard let client else {
      // Bringing cards up to date needs no admin token.
      guard !cardsBehind.isEmpty, !hasChanges else { return false }
      CoverArtwork.refreshTitle(target.kinopubID)
      cardsBehind = []
      return true
    }
    isSaving = true
    saveError = nil
    var changed = false
    // What Save writes is fixed when it starts: a reload meanwhile resets `touched`.
    let touchedAtStart = touched
    let selectionAtStart = selection
    let pinnedAtStart = pinned
    let refreshesCards = !cardsBehind.isEmpty
    defer {
      isSaving = false
      if changed || refreshesCards {
        CoverArtwork.refreshTitle(target.kinopubID)
        cardsBehind = []
      }
    }
    do {
      for kind in [WorkerImageAdminKind.logo, .poster, .cover, .backdrop] {
        let selected = selectionAtStart[kind] ?? [:]
        guard !selected.isEmpty, selected != (pinnedAtStart[kind] ?? [:]) else { continue }
        // Untouched backdrop: the automatic file it opened on is not a pick (a cards-only ✓
        // would otherwise pin it).
        if !kind.picksPerLanguage, (touchedAtStart[kind] ?? []).isEmpty { continue }
        for language in languageOrder(for: kind) {
          guard let url = selected[language], url != pinnedAtStart[kind]?[language] else { continue }
          if kind.picksPerLanguage, !(touchedAtStart[kind] ?? []).contains(language) { continue }
          let file = catalogs[kind].flatMap { catalog in
            languageOrder(for: kind).lazy.flatMap { catalog.bucket($0) }.first { $0.url == url }
              ?? otherLanguageFiles(catalog, kind: kind).lazy.flatMap { $0.files }.first { $0.url == url }
          }
          let pinLanguage: WorkerArtworkLanguageTag? = (kind.picksPerLanguage) ? language : nil
          _ = try await client.pick(kinopubID: target.kinopubID, kind: kind, url: url,
                                    language: pinLanguage,
                                    width: file?.width, height: file?.height)
          changed = true
        }
        if kind.picksPerLanguage {
          for language in touchedAtStart[kind] ?? [] { pinned[kind, default: [:]][language] = selected[language] }
        } else {
          pinned[kind] = selected
        }
        touched[kind] = []
      }
      return true
    } catch {
      saveError = WorkerAdminErrorText.text(error)
      return false
    }
  }

  /// Pins a file by its address, for when TMDB's list has nothing usable. An
  /// image.tmdb.org address is stored at its original size whatever size it names.
  func pinLink(_ raw: String, kind: WorkerImageAdminKind, language: WorkerArtworkLanguageTag) async -> Bool {
    guard let client else { return false }
    guard !isSaving else {
      saveError = String(localized: "Wait for the save to finish, then try again.")
      return false
    }
    guard let url = Self.normalizedLink(raw) else {
      saveError = String(localized: "Paste an https link to an image.")
      return false
    }
    isSaving = true
    saveError = nil
    defer { isSaving = false }
    do {
      let pinLanguage: WorkerArtworkLanguageTag? = (kind.picksPerLanguage) ? language : nil
      _ = try await client.pick(kinopubID: target.kinopubID, kind: kind, url: url,
                                language: pinLanguage)
      CoverArtwork.refreshTitle(target.kinopubID)
      await load(kind, force: true)
      return true
    } catch {
      saveError = WorkerAdminErrorText.text(error)
      return false
    }
  }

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

  /// The worker changed this picture after this device last asked for it.
  private func isBehind(_ catalog: WorkerImageAdminCatalog) -> Bool {
    catalog.editedAt.map { CoverArtwork.cardsPredate(edit: $0, titleID: target.kinopubID) } ?? false
  }

  private func apply(_ catalog: WorkerImageAdminCatalog, kind: WorkerImageAdminKind) {
    catalogs[kind] = catalog
    if kind.isOnCards, isBehind(catalog) {
      cardsBehind.insert(kind)
    } else {
      cardsBehind.remove(kind)
    }
    let order = languageOrder(for: kind)
    // TMDB files by file name: the worker may hold a file as .png that TMDB lists as .svg.
    var fileFor: [String: (language: WorkerArtworkLanguageTag, url: String, source: String)] = [:]
    for language in order {
      for file in catalog.bucket(language) {
        fileFor[Self.fileKey(file.url)] = (language, file.url, file.source ?? "tmdb")
      }
    }
    // Other languages' files pick for the app's language (see `sections`).
    if kind.picksPerLanguage, let slot = order.first {
      for (_, files) in otherLanguageFiles(catalog, kind: kind) {
        for file in files where fileFor[Self.fileKey(file.url)] == nil {
          fileFor[Self.fileKey(file.url)] = (slot, file.url, file.source ?? "tmdb")
        }
      }
    }
    // kino.pub's own file is listed only when an admin pinned it.
    let stored = (catalog.stored ?? []).filter { $0.pinned == true || !Self.isKinopubArt($0.url) }
    func tag(_ lang: String?) -> WorkerArtworkLanguageTag? {
      guard let lang else { return .und }
      return WorkerArtworkLanguageTag(rawValue: lang)
    }

    // What the worker serves: per language a pin, else the first stored file — its list
    // keeps pins first, then its own ranking. Backdrops: the one pin, else a textless one.
    // Covers: per-language pins in artwork.cover; automatic files still come from the
    // catalog buckets (lang-tagged TMDB backdrops).
    var now: [TitleImagePickerCurrent] = []
    if kind.picksPerLanguage {
      for language in order {
        let mine = stored.filter { tag($0.lang) == language }
        if let asset = mine.first(where: { $0.pinned == true }) ?? mine.first {
          now.append(TitleImagePickerCurrent(kind: kind, language: language, url: asset.url,
                                             isPinned: asset.pinned == true))
        }
      }
      // The worker's automatic file in another language (a logo past ru / en / none). The
      // original-language logo is the worker's pick only when there is no English one
      // (Sasha 2026-12-20, «Дар» / Gift: English and Korean were both listed here); a list
      // stored before that rule still carries it.
      let hasEnglishLogo = kind == .logo && stored.contains { tag($0.lang) == .en }
      for asset in stored where tag(asset.lang) == nil && asset.pinned != true {
        guard !hasEnglishLogo, let code = asset.lang, let slot = order.first else { continue }
        now.append(TitleImagePickerCurrent(kind: kind, language: slot, url: asset.url,
                                           isPinned: false, otherLanguage: code))
      }
    } else if let asset = stored.first(where: { $0.pinned == true })
                ?? stored.first(where: { $0.lang == nil }) {
      now.append(TitleImagePickerCurrent(kind: kind, language: tag(asset.lang) ?? .und,
                                         url: asset.url, isPinned: asset.pinned == true))
    }
    // The worker says what a card in the app's language is sent (Sasha 2026-12-10, «Тёмная
    // машина»: the sheet showed the English pin as current while cards got kino.pub's
    // poster). That file leads; other languages' pins follow, for cards in those languages.
    if let served = catalog.served, kind.picksPerLanguage, let slot = order.first {
      let language = served.lang.map { tag($0) ?? slot } ?? .und
      let lead = TitleImagePickerCurrent(kind: kind, language: language, url: served.url,
                                         isPinned: served.pinned == true, source: served.source,
                                         otherLanguage: tag(served.lang) == nil ? served.lang : nil)
      // What cards in the other of ru / en get (Sasha 2026-12-14: «а чего нет английского
      // постера, что там запомнено»), when it is another file.
      let others: [TitleImagePickerCurrent] = order.dropFirst().compactMap { other in
        guard other != .und, let file = catalog.servedByLanguage[other.rawValue],
              Self.fileKey(file.url) != Self.fileKey(served.url) else { return nil }
        return TitleImagePickerCurrent(kind: kind, language: file.lang.map { tag($0) ?? other } ?? .und,
                                       url: file.url, isPinned: file.pinned == true, source: file.source,
                                       otherLanguage: tag(file.lang) == nil ? file.lang : nil)
      }
      let shown = Set(([lead] + others).map { Self.fileKey($0.url) })
      let otherPins = now.filter { $0.isPinned && !shown.contains(Self.fileKey($0.url)) }
      now = [lead] + others + otherPins
    }
    now = now.map { item in
      var item = item
      item.source = fileFor[Self.fileKey(item.url)]?.source ?? item.source
      return item
    }
    current[kind] = now

    // Pins and the served files, as TMDB files in the grid.
    var pins: [WorkerArtworkLanguageTag: String] = [:]
    var served: [WorkerArtworkLanguageTag: String] = [:]
    for item in now where item.otherLanguage == nil {
      guard let match = fileFor[Self.fileKey(item.url)] else { continue }
      let language = (kind.picksPerLanguage) ? item.language : match.language
      if item.isPinned { pins[language] = match.url }
      served[language] = match.url
    }
    pinned[kind] = pins

    // Start on what is on the title now; a language with nothing stored starts on its
    // most-voted file.
    var chosen = served
    if kind.picksPerLanguage {
      for language in order where chosen[language] == nil {
        chosen[language] = Self.ranked(catalog.bucket(language)).first?.url
      }
    } else if chosen.isEmpty,
              let language = order.first(where: { !catalog.bucket($0).isEmpty }) {
      chosen[language] = Self.ranked(catalog.bucket(language)).first?.url
    }
    selection[kind] = chosen
    touched[kind] = []
    phases[kind] = .loaded
  }

  /// `…/t/p/original/abc.svg` and `…/abc.png` are one TMDB file. Other sources keep
  /// the whole address: Kinopoisk's files all end in `/orig`.
  static func fileKey(_ url: String) -> String {
    guard let parsed = URL(string: url), parsed.host?.lowercased() == "image.tmdb.org" else { return url }
    return (parsed.lastPathComponent as NSString).deletingPathExtension
  }

  private static func isKinopubArt(_ url: String) -> Bool {
    guard let host = URL(string: url)?.host?.lowercased() else { return false }
    return host.contains("kinopub") || host.contains("kino.pub") || host.contains("staticpop") || host.contains("kino.watch") || host.contains("pushbr") || host.contains("boramoraboom")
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

// MARK: - Presentation helpers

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
  /// Other sources send their own small copy.
  func previewURL(kind: WorkerImageAdminKind) -> URL? {
    if let preview, let url = URL(string: preview) { return url }
    let width = kind == .logo ? "w500" : "w780"
    return URL(string: url.replacingOccurrences(of: "/t/p/original/", with: "/t/p/\(width)/"))
  }

  var voteLabel: String {
    (vote ?? 0).formatted(.number.precision(.fractionLength(1)))
  }

  var isVector: Bool { from?.lowercased() == "svg" }
}

struct TitleImageSourceChip: Identifiable {
  let source: String
  let count: Int

  var id: String { source }
}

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

/// What the title page's More menus offer an admin: Change Images, and the worker's
/// rarely used maintenance actions one level down, in More.
@MainActor
struct TitleImageAdminActions {
  let target: TitleImagePickerTarget
  let kinopoisk: Int?
  let images: TitleImageRoute
  let onChangeImages: () -> Void
  /// The Title IDs form.
  let onEditIDs: () -> Void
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
                   onChangeImages: @escaping () -> Void,
                   onEditIDs: @escaping () -> Void,
                   onArtworkChanged: @escaping () async -> Void,
                   report: @escaping (HudToast) -> Void,
                   trailers: TrailerOptions? = nil,
                   onTrailerChanged: (() async -> Void)? = nil) -> TitleImageAdminActions? {
    guard WorkerImageAdminTokenStore.isConfigured, images.isConfigured else { return nil }
    return TitleImageAdminActions(target: target, kinopoisk: kinopoisk, images: images,
                                  onChangeImages: onChangeImages, onEditIDs: onEditIDs,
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

/// Change Images, then More › the maintenance actions. One list for the toolbar's More
/// (iOS, macOS) and the hero's More (tvOS, iOS).
struct TitleImageAdminMenuItems: View {
  let actions: TitleImageAdminActions

  var body: some View {
    Button(action: actions.onChangeImages) {
      Label("Change Images", systemImage: "photo.on.rectangle")
    }
    Button(action: actions.onEditIDs) {
      Label("Title IDs", systemImage: "number")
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
    var rows: [UIMenuElement] = [
      Menus.row("Change Images".localized, symbol: "photo.on.rectangle", onChangeImages),
      Menus.row("Title IDs".localized, symbol: "number", onEditIDs)
    ]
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
  static let target = TitleImagePickerTarget(kinopubID: 1, imdb: nil, title: "Дюна")

  static func candidate(_ path: String, lang: String, w: Int, h: Int, vote: Double) -> WorkerImageAdminCandidate {
    let json = """
    {"url":"https://image.tmdb.org/t/p/original\(path)","lang":"\(lang)","from":"png",\
    "width":\(w),"height":\(h),"vote":\(vote)}
    """
    // swiftlint:disable:next force_try
    return try! JSONDecoder().decode(WorkerImageAdminCandidate.self, from: Data(json.utf8))
  }

  static var model: TitleImagePickerModel {
    let logos = WorkerImageAdminCatalog(
      ok: true, id: "1", kind: "logo", tmdb: "movie/438631",
      ru: [candidate("/zEqyD0SBt6HL7W9JQoWwtd5Do1T.png", lang: "ru", w: 1200, h: 400, vote: 5.3)],
      en: [candidate("/zEqyD0SBt6HL7W9JQoWwtd5Do1T.png", lang: "en", w: 1500, h: 500, vote: 5.6),
           candidate("/kZvNqMS6xRDN2c4WbbspXyb1SXW.png", lang: "en", w: 800, h: 200, vote: 5.1)],
      und: [],
      stored: nil
    )
    let backdrops = WorkerImageAdminCatalog(
      ok: true, id: "1", kind: "backdrop", tmdb: "movie/438631",
      ru: [],
      en: [candidate("/jYEW5xZkZk2WTrdbMGAPFuBqbDc.jpg", lang: "en", w: 3840, h: 2160, vote: 5.4)],
      und: [candidate("/iopYFB1b6Bh7FWZh3onQhph1sih.jpg", lang: "und", w: 3840, h: 2160, vote: 5.7),
            candidate("/lzWHmYdfeFiMIY4JaMmtR7GEli3.jpg", lang: "und", w: 1920, h: 1080, vote: 5.2)],
      stored: nil
    )
    let covers = WorkerImageAdminCatalog(
      ok: true, id: "1", kind: "cover", tmdb: "movie/438631",
      ru: [candidate("/ru-cover.jpg", lang: "ru", w: 1920, h: 1080, vote: 4.8)],
      en: [candidate("/jYEW5xZkZk2WTrdbMGAPFuBqbDc.jpg", lang: "en", w: 3840, h: 2160, vote: 5.4)],
      und: [],
      stored: nil
    )
    return TitleImagePickerModel(target: target, userLanguage: .ru,
                                 catalogs: [.logo: logos, .cover: covers, .backdrop: backdrops])
  }

  static let irelandTarget = TitleImagePickerTarget(kinopubID: 130027, imdb: 46269844,
                                                    title: "Курс на Ирландию", initialKind: .poster)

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
    let posters = WorkerImageAdminCatalog(
      ok: true, id: "130027", kind: "poster", tmdb: nil,
      ru: [file(filmRu, lang: "ru", source: "filmru", w: 1000, h: 1500),
           file("https://www.film.ru/sites/default/files/movies/posters/51456552-12051561.jpg",
                lang: "ru", source: "filmru", w: 1000, h: 1500)],
      en: [file(tmdbEn, lang: "en", source: "tmdb", w: 2000, h: 3000)],
      und: [],
      // swiftlint:disable:next force_try
      stored: [try! JSONDecoder().decode(WorkerImageAdminStoredAsset.self, from: Data(
        #"{"url":"\#(tmdbEn)","lang":"en","pinned":false,"width":2000,"height":3000}"#.utf8))],
      served: WorkerImageAdminServedAsset(url: filmRu, source: "filmru", lang: "ru", pinned: false),
      editedAt: Int64(Date().timeIntervalSince1970 * 1000),
      servedByLanguage: [
        "ru": WorkerImageAdminServedAsset(url: filmRu, source: "filmru", lang: "ru", pinned: false),
        "en": WorkerImageAdminServedAsset(url: tmdbEn, source: "tmdb", lang: "en", pinned: false),
      ]
    )
    return TitleImagePickerModel(target: irelandTarget, userLanguage: .ru, catalogs: [.poster: posters])
  }
}

/// `-PIRATICImagePickerFixture YES`: the sheet over a stand-in poster list of «Курс на
/// Ирландию» (kino.pub 130027) whose pictures changed after this device's cards were
/// fetched: film.ru's Russian poster served, cards still on TMDB's English one (2026-12-14).
/// The «На карточках» tile is the card's own address, so it shows what cards draw.
struct TitleImagePickerFixtureHost: ViewModifier {
  @State private var target: TitleImagePickerTarget? =
    UserDefaults.standard.bool(forKey: "PIRATICImagePickerFixture") ? TitleImagePickerPreviewData.irelandTarget : nil

  func body(content: Content) -> some View {
    content.sheet(item: $target) { target in
      TitleImagePickerSheet(target: target,
                            images: AppContext.shared.metadataService.images,
                            onSaved: {},
                            initialKind: .poster,
                            model: TitleImagePickerPreviewData.irelandModel)
    }
  }
}

#Preview("Change Images") {
  Color.clear
    .sheet(isPresented: .constant(true)) {
      TitleImagePickerSheet(target: TitleImagePickerPreviewData.target,
                            images: TitleImageRoute(baseURL: nil),
                            onSaved: {},
                            model: TitleImagePickerPreviewData.model)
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
    return error.localizedDescription
  }
}
