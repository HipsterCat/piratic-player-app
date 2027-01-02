//
//  PageArtEditor.swift
//  Piratic
//
//  The admin's «Картинки» of a page that is not a title's: the logo and the wide picture of a
//  studio, a network, a collection (Sasha, 2027-01-02: «у компаний тоже надо… смены логотипа»).
//  Two places and what there is for each: TMDB's own, earlier uploads, a file, a link. As in the
//  title editor, a choice takes its place at once, on every device.
//

#if !os(tvOS)
import SwiftUI
import PiraticMetadata
import PiraticUI

/// The page whose pictures are being changed.
struct PageArtTarget: Identifiable, Hashable {
  let subject: PageArtSubject
  let title: String
  /// What the page shows with nothing chosen: nil where it would show none.
  var currentLogo: URL?
  var currentPicture: URL?
  /// The other numbers of the same company, changed together with `subject`.
  var also: [PageArtSubject] = []

  var id: String { subject.key }
  var subjects: [PageArtSubject] { [subject] + also }
}

extension View {
  func pageArtEditor(item: Binding<PageArtTarget?>) -> some View {
    sheet(item: item) { target in
      PageArtEditorSheet(model: PageArtEditorModel(target: target))
    }
  }
}

@Observable
@MainActor
final class PageArtEditorModel {
  enum Phase: Equatable {
    case loading, loaded
    case failed(String)
  }

  /// A file about to take its place.
  struct Pick: Identifiable {
    let file: PageArtFile
    let slot: PageArtSlot
    var id: String { file.url }
  }

  let target: PageArtTarget
  private(set) var phase = Phase.loading
  private(set) var isSaving = false
  var notice: HudToast?
  var pick: Pick?
  /// The place a picture's link is being typed for.
  var linking: PageArtSlot?

  private var catalog = PageArtCatalog(logo: [], picture: [])
  @ObservationIgnored private let client: WorkerImageAdminClient?
  @ObservationIgnored private let store: PageArtStore
  /// Preview / fixture: a choice is only shown, there is no worker behind it.
  @ObservationIgnored private let isRehearsal: Bool

  init(target: PageArtTarget) {
    self.target = target
    store = .shared
#if DEBUG
    isRehearsal = UserDefaults.standard.bool(forKey: "PIRATICPageArtFixture")
#else
    isRehearsal = false
#endif
    client = isRehearsal ? nil
      : WorkerImageAdminTokenStore.client(proxyBaseURL: AppContext.shared.metadataService.images.baseURL)
  }

  /// Tests: a catalog already in hand, and a store of their own.
  init(target: PageArtTarget, catalog: PageArtCatalog, store: PageArtStore) {
    self.target = target
    self.catalog = catalog
    self.store = store
    client = nil
    isRehearsal = true
    phase = .loaded
  }

  func load() async {
#if DEBUG
    if isRehearsal {
      if phase == .loading { catalog = Self.sample }
      phase = .loaded
      return
    }
#endif
    guard let client else {
      phase = .failed(String(localized: "Add the worker admin token in Settings › Advanced."))
      return
    }
    do {
      let fresh = try await client.pageArtCatalog(target.subject)
      withAnimation {
        catalog = fresh
        phase = .loaded
      }
    } catch {
      guard !Task.isCancelled, phase != .loaded else { return }
      phase = .failed(WorkerAdminErrorText.text(error))
    }
  }

  // MARK: The places

  /// Chosen here; nil while the page has its own.
  func chosen(_ slot: PageArtSlot) -> PageArtFile? { store.chosen(slot, for: target.subjects) }

  /// What there is for a place, the one in it first.
  func files(_ slot: PageArtSlot) -> [PageArtFile] {
    var files = catalog[slot]
    let current = currentKey(slot)
    if let current, let index = files.firstIndex(where: { $0.fileKey == current }) {
      files.insert(files.remove(at: index), at: 0)
    } else if let file = chosen(slot) ?? original(slot).map({ PageArtFile(url: $0.absoluteString) }) {
      files.insert(file, at: 0)
    }
    var seen = Set<String>()
    return files.filter { seen.insert($0.fileKey).inserted }
  }

  /// The source gave no answer: an empty list is then not «there are none».
  func isMissing(_ slot: PageArtSlot) -> Bool { catalog.failed?.contains(slot.rawValue) == true }

  func isCurrent(_ file: PageArtFile, _ slot: PageArtSlot) -> Bool { file.fileKey == currentKey(slot) }

  private func original(_ slot: PageArtSlot) -> URL? { slot == .logo ? target.currentLogo : target.currentPicture }

  private func currentKey(_ slot: PageArtSlot) -> String? {
    chosen(slot)?.fileKey ?? original(slot).map { PageArtFile.fileKey($0.absoluteString) }
  }

  // MARK: Changing them

  /// `file` nil: the page's own again.
  @discardableResult
  func choose(_ file: PageArtFile?, for slot: PageArtSlot) async -> Bool {
    await write(slot) { [target] client in
      try await client.pickPageArt(target.subject, slot: slot, file: file, also: target.also)
    } rehearsal: { file }
  }

  func chooseLink(_ raw: String, for slot: PageArtSlot) async {
    guard let link = TitleImagePickerModel.normalizedLink(raw) else {
      fail(String(localized: "Paste an https link to an image."))
      return
    }
    await choose(PageArtFile(url: link), for: slot)
  }

  func upload(_ image: TitleImageUpload, for slot: PageArtSlot) async {
    await write(slot) { [target] client in
      try await client.uploadPageArt(target.subject, slot: slot, data: image.data, contentType: image.contentType,
                                     width: image.width, height: image.height, also: target.also)
    } rehearsal: { nil }
  }

  func fail(_ message: String) {
    notice = HudToast(systemImage: "exclamationmark.triangle", title: message)
  }

  @discardableResult
  private func write(_ slot: PageArtSlot, _ work: (WorkerImageAdminClient) async throws -> PageArtFile?,
                     rehearsal: () -> PageArtFile?) async -> Bool {
    guard !isSaving else { return false }
    isSaving = true
    defer { isSaving = false }
    do {
      let file = if let client { try await work(client) } else { rehearsal() }
      guard client != nil || isRehearsal else { return false }
      withAnimation { store.set(file, slot: slot, for: target.subjects) }
      notice = HudToast(systemImage: "checkmark", title: "TitleEditor_Saved".localized)
    } catch {
      fail(WorkerAdminErrorText.text(error))
      return false
    }
    // An upload or a copied link joins the list.
    await load()
    return true
  }
}

extension PageArtSlot {
  var title: String { self == .logo ? "Logo".localized : "PageArt_Picture".localized }
}

// MARK: - The sheet

struct PageArtEditorSheet: View {
  @State private var model: PageArtEditorModel
  @State private var linkText = ""
  @Environment(\.dismiss) private var dismiss

  init(model: PageArtEditorModel) {
    _model = State(initialValue: model)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        content
          .padding(20)
      }
      .navigationTitle("Pictures")
      .sheetInlineNavigationTitle()
#if os(iOS) || os(visionOS)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { closeButton }
      }
#else
      .sheetCloseAndSave(close: { closeButton }, save: { EmptyView() })
#endif
    }
    .tint(.primary)
    .task { await model.load() }
    .interactiveDismissDisabled(model.isSaving)
    .choiceAlert("TitleEditor_MakeMainAsk".localized, isPresented: isPresented(\.pick), presenting: model.pick) { pick in
      [ChoiceAlertAction("TitleEditor_MakeMain".localized) { Task { await model.choose(pick.file, for: pick.slot) } },
       ChoiceAlertAction("Cancel".localized, role: .cancel)]
    } message: { pick in
      [pick.slot.title, pick.file.caption].compactMap { $0 }.joined(separator: ". ")
    }
    // Apart from the question above: two alerts on one view, and only the last one shows.
    .background {
      Color.clear
        .choiceAlert(model.linking?.title ?? "", isPresented: isPresented(\.linking), presenting: model.linking,
                     urlField: ChoiceAlertURLField(prompt: "https://", text: $linkText)) { slot in
          [ChoiceAlertAction("TitleEditor_MakeMain".localized) {
            let link = linkText
            Task { await model.chooseLink(link, for: slot) }
          },
           ChoiceAlertAction("Cancel".localized, role: .cancel)]
        } message: { _ in "TitleEditor_LinkMessage".localized }
    }
    .onChange(of: model.linking) { _, slot in if slot != nil { linkText = "" } }
    .hudToast($model.notice)
    .presentationSizing(.page)
    .macSheetFrame(width: 760, height: 640)
  }

  private var closeButton: some View {
    Button { dismiss() } label: { SheetCloseLabel() }
  }

  @ViewBuilder
  private var content: some View {
    switch model.phase {
    case .loading:
      ProgressView()
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    case .failed(let message):
      ContentUnavailableView {
        Label("Couldn't Load Images", systemImage: "exclamationmark.triangle")
      } description: {
        Text(verbatim: message)
      } actions: {
        Button("Try Again") { Task { await model.load() } }
      }
    case .loaded:
      VStack(alignment: .leading, spacing: 32) {
#if os(macOS)
        // A Mac sheet has no title bar.
        Text(verbatim: model.target.title)
          .font(.title2.weight(.semibold))
          .accessibilityAddTraits(.isHeader)
#endif
        ForEach(PageArtSlot.allCases, id: \.self) { section($0) }
      }
    }
  }

  private func section(_ slot: PageArtSlot) -> some View {
    let files = model.files(slot)
    return VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        Text(verbatim: slot.title)
          .font(.headline)
          .accessibilityAddTraits(.isHeader)
        if model.isSaving { ProgressView().controlSize(.small) }
        Spacer(minLength: 0)
        if model.chosen(slot) != nil {
          Button(slot == .logo ? "TitleEditor_Restore" : "PageArt_RemovePicture") {
            Task { await model.choose(nil, for: slot) }
          }
          .accessibilityIdentifier("piratic.page-art.restore.\(slot.rawValue)")
        }
        PictureSourceMenu { image in
          await model.upload(image, for: slot)
        } onFailure: { model.fail($0) } links: {
          Button { model.linking = slot } label: { Label("Image Link", systemImage: "link") }
        } title: {
          Label("Add Image", systemImage: "photo.badge.plus")
            .labelStyle(.iconOnly)
        }
        .fixedSize()
        .accessibilityIdentifier("piratic.page-art.add.\(slot.rawValue)")
      }
      .buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .disabled(model.isSaving)
      if files.isEmpty {
        Text(model.isMissing(slot) ? "Couldn't Load" : "TitleEditor_NoPicture")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      } else {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 14, alignment: .top)],
                  alignment: .leading, spacing: 14) {
          ForEach(files) { file in
            Button {
              if !model.isCurrent(file, slot) { model.pick = .init(file: file, slot: slot) }
            } label: {
              PageArtTile(file: file, slot: slot, name: model.target.title, isCurrent: model.isCurrent(file, slot))
            }
            .buttonStyle(CardPressStyle())
            .disabled(model.isSaving)
          }
        }
      }
    }
  }

  private func isPresented<Value>(_ path: ReferenceWritableKeyPath<PageArtEditorModel, Value?>) -> Binding<Bool> {
    Binding(get: { model[keyPath: path] != nil }, set: { if !$0 { model[keyPath: path] = nil } })
  }
}

extension PageArtFile {
  /// Whose picture it is, else its size.
  var caption: String? {
    title ?? (width.flatMap { width in height.map { "\(width)×\($0)" } })
  }
}

/// One file, drawn as the page will: a logo in the page's ink, a picture filling its frame.
private struct PageArtTile: View {
  let file: PageArtFile
  let slot: PageArtSlot
  let name: String
  let isCurrent: Bool

  private let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Color.clear
        .aspectRatio(slot == .logo ? 16 / 10 : 16 / 9, contentMode: .fit)
        .overlay {
          if slot == .logo {
            CompanyLogo(company: ProductionCompany(name: name, logoURL: PageArtStore.url(file, slot: .logo)))
              .padding(18)
          } else {
            ArtworkImage(url: previewURL, size: CGSize(width: 240, height: 135),
                         transaction: Transaction(animation: .easeInOut(duration: 0.2))) { phase in
              if let image = phase.image {
                image.resizable().scaledToFill()
              } else {
                Color.clear
              }
            }
          }
        }
        .background { CardSurface(shape) }
        .clipShape(shape)
        .overlay {
          if isCurrent {
            // Outside the picture, as in the title editor.
            shape.inset(by: -3.5).stroke(Color.accentColor, lineWidth: 3)
          }
        }
      if let caption = file.caption {
        Text(verbatim: caption)
          .font(.caption)
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: [slot.title, file.caption].compactMap { $0 }.joined(separator: ", ")))
    .accessibilityAddTraits(isCurrent ? [.isSelected, .isImage] : .isImage)
  }

  /// A small copy: TMDB has one of any file.
  private var previewURL: URL? {
    TMDBImageURL.proxied(file.url.replacingOccurrences(of: "/t/p/original/", with: "/t/p/w780/"),
                         proxyBase: AppContext.shared.metadataService.images.baseURL)
  }
}

#if DEBUG
extension PageArtEditorModel {
  /// `-PIRATICPageArtFixture YES`: the editor on any company's page without the admin token. The
  /// files are TMDB's (Lucasfilm's and Disney's logos, «Star Wars» stills); nothing is saved.
  static let sample = PageArtCatalog(
    logo: [
      PageArtFile(url: "https://image.tmdb.org/t/p/original/tlVSws0RvvtPBwViUyOFAO0vcQS.png", source: "tmdb"),
      PageArtFile(url: "https://image.tmdb.org/t/p/original/wdrCwmRnLFJhEoH8GSfymY85KHT.png", source: "tmdb"),
    ],
    picture: [
      PageArtFile(url: "https://image.tmdb.org/t/p/original/8BTsTfln4jlQrLXUBquXJ0ASQy9.jpg", source: "tmdb",
                  title: "Star Wars: The Force Awakens"),
      PageArtFile(url: "https://image.tmdb.org/t/p/original/zqkmTXzjkAgXmEWLRsY4UpTWCeo.jpg", source: "tmdb",
                  title: "Star Wars"),
    ])
}

#Preview("Page Art") {
  Color.clear.sheet(isPresented: .constant(true)) {
    PageArtEditorSheet(model: PageArtEditorModel(
      target: PageArtTarget(subject: PageArtSubject(kind: .company, id: "1"), title: "Lucasfilm Ltd."),
      catalog: PageArtEditorModel.sample, store: PageArtStore(defaults: UserDefaults(suiteName: "preview.page-art") ?? .standard)))
  }
}
#endif
#endif
