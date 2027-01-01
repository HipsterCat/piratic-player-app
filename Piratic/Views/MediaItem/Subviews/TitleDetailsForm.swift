//
//  TitleDetailsForm.swift
//  Piratic
//
//  The title editor's «Information»: what the worker knows of the title (`TitleReportSections`),
//  then what can be corrected by hand: its name, tagline and description, in Russian and in English. What the sources say is never touched: the worker keeps the
//  hand-written text beside it (D1 `title_edit`), and taking that away brings the source's back.
//

import SwiftUI
import PiraticMedia
import PiraticMetadata
import PiraticUI

@Observable
@MainActor
final class TitleDetailsModel {
  enum Phase: Equatable { case loading, loaded, failed(String) }

  enum Field: String, CaseIterable, Identifiable {
    case title, tagline, overview

    var id: String { rawValue }

    /// The worker takes no more.
    var limit: Int {
      switch self {
      case .title: 200
      case .tagline: 300
      case .overview: 5000
      }
    }

    var name: LocalizedStringKey {
      switch self {
      case .title: "TitleEditor_Name"
      case .tagline: "TitleEditor_Tagline"
      case .overview: "TitleEditor_Overview"
      }
    }

    fileprivate var path: WritableKeyPath<CatalogTitle.Texts, String?> {
      switch self {
      case .title: \.title
      case .tagline: \.tagline
      case .overview: \.overview
      }
    }
  }

  /// The language on screen.
  var language = MediaLanguage.current
  private(set) var phase: Phase = .loading
  @ObservationIgnored private var loading: Task<Void, Never>?
  private(set) var isSaving = false
  var error: String?

  private let target: TitleImagePickerTarget
  private let client: WorkerImageAdminClient?
  private var sources: [MediaLanguage: CatalogTitle.Texts] = [:]
  private var edits: [MediaLanguage: CatalogTitle.Texts] = [:]
  private var drafts: [MediaLanguage: CatalogTitle.Texts] = [:]

  /// `client`: a stand-in for tests.
  init(target: TitleImagePickerTarget, images: TitleImageRoute, client: WorkerImageAdminClient? = nil) {
    self.target = target
    self.client = client ?? WorkerImageAdminTokenStore.client(proxyBaseURL: images.baseURL)
  }

  /// Preview / fixture / tests: the texts already in hand.
  init(target: TitleImagePickerTarget, details: WorkerTitleDetails, client: WorkerImageAdminClient? = nil) {
    self.target = target
    self.client = client
    take(details)
  }

  /// The ask belongs to the editor, not to the section on screen (`TitleIDsModel.load`).
  func load() async {
    guard phase != .loaded else { return }
    let task = loading ?? Task {
      await ask()
      loading = nil
    }
    loading = task
    await task.value
  }

  private func ask() async {
    guard let client else {
      phase = .failed(String(localized: "Add the worker admin token in Settings › Advanced."))
      return
    }
    phase = .loading
    do {
      take(try await client.titleDetails(kinopubID: target.kinopubID))
    } catch {
      phase = .failed(WorkerAdminErrorText.text(error))
    }
  }

  private func take(_ details: WorkerTitleDetails) {
    for language in MediaLanguage.allCases {
      var source = details.sources[language.rawValue] ?? CatalogTitle.Texts()
      // Кинопаб's page shows Кинопаб's own description, in Russian.
      if language == .ru, let own = target.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty {
        source.overview = own
      }
      sources[language] = source
      edits[language] = details.edits[language.rawValue] ?? CatalogTitle.Texts()
      var draft = CatalogTitle.Texts()
      for field in Field.allCases { draft[keyPath: field.path] = edit(field, language) ?? sourceText(field, language) }
      drafts[language] = draft
    }
    phase = .loaded
  }

  private func edit(_ field: Field, _ language: MediaLanguage) -> String? { edits[language]?[keyPath: field.path] }

  private func sourceText(_ field: Field, _ language: MediaLanguage) -> String? {
    sources[language]?[keyPath: field.path].flatMap { $0.isEmpty ? nil : $0 }
  }

  /// What the source says in the language on screen; nil when it says nothing.
  func source(_ field: Field) -> String? { sourceText(field, language) }

  func text(_ field: Field) -> String { drafts[language]?[keyPath: field.path] ?? "" }

  func setText(_ text: String, for field: Field) {
    drafts[language, default: CatalogTitle.Texts()][keyPath: field.path] = String(text.prefix(field.limit))
  }

  /// The field holds a text of a person's, saved or not.
  func isHandWritten(_ field: Field) -> Bool { written(field, language) != nil }

  func restore(_ field: Field) { setText(source(field) ?? "", for: field) }

  /// The hand-written text the draft amounts to: none when it is empty or the source's own.
  private func written(_ field: Field, _ language: MediaLanguage) -> String? {
    let text = (drafts[language]?[keyPath: field.path] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty || text == sourceText(field, language)?.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : text
  }

  /// Only the fields that changed, nil for a text taken away.
  var changes: [String: [String: String?]] {
    guard phase == .loaded else { return [:] }
    var out: [String: [String: String?]] = [:]
    for language in MediaLanguage.allCases {
      for field in Field.allCases {
        let text = written(field, language)
        guard text != edit(field, language) else { continue }
        out[language.rawValue, default: [:]].updateValue(text, forKey: field.rawValue)
      }
    }
    return out
  }

  var hasChanges: Bool { !changes.isEmpty }

  func save() async -> Bool {
    let changes = changes
    guard !changes.isEmpty else { return true }
    guard let client else { return false }
    isSaving = true
    error = nil
    defer { isSaving = false }
    do {
      take(try await client.saveTitleDetails(kinopubID: target.kinopubID, edits: changes))
      if let names = changes[MediaLanguage.ru.rawValue], let name = names[Field.title.rawValue] {
        WorkerTitles.renamed(target.kinopubID, russian: name)
      }
      return true
    } catch {
      self.error = WorkerAdminErrorText.text(error)
      return false
    }
  }
}

struct TitleDetailsForm: View {
  @Bindable var model: TitleDetailsModel
  let report: TitleReportModel

  var body: some View {
    Form {
      TitleReportSections(model: report)
      switch model.phase {
      case .loading:
        ProgressView()
          .frame(maxWidth: .infinity)
      case .failed(let message):
        Section {
          Text(verbatim: message)
            .foregroundStyle(.secondary)
          Button("Try Again") { Task { await model.load() } }
        }
      case .loaded:
        Section {
          Picker("Language", selection: $model.language) {
            ForEach([MediaLanguage.ru, .en], id: \.self) { language in
              Text(verbatim: TitleImageStack.languageName(language.rawValue)).tag(language)
            }
          }
          .titleEditorChoice("Language")
        } header: {
          Text("TitleEditor_Texts")
        }
        ForEach(TitleDetailsModel.Field.allCases) { field in
          section(field)
        }
      }
    }
    .formStyle(.grouped)
    .task { await model.load() }
  }

  private func section(_ field: TitleDetailsModel.Field) -> some View {
    Section {
      TextField(text: Binding(get: { model.text(field) }, set: { model.setText($0, for: field) }),
                axis: field == .title ? .horizontal : .vertical) {
        Text(field.name)
      }
      // The section's header says it already.
      .labelsHidden()
      .lineLimit(field == .overview ? 5...20 : 1...3)
      .tvFieldRow()
#if os(tvOS)
      // A field on Apple TV is one line: the whole description stands under it.
      if field == .overview, !model.text(field).isEmpty {
        Text(verbatim: model.text(field))
          .foregroundStyle(.secondary)
          .tvFieldRow()
      }
#endif
    } header: {
      HStack(spacing: 8) {
        Text(field.name)
          .tvFieldName()
#if !os(tvOS)
        RowInfoButton {
          Text("TitleEditor_SourceSays")
            .font(.headline)
          if let source = model.source(field) {
            Text(verbatim: source)
          } else {
            Text("TitleEditor_SourceSilent")
          }
          Text("TitleEditor_SourceKept")
            .foregroundStyle(.secondary)
        }
#endif
        Spacer(minLength: 0)
        if model.isHandWritten(field) {
          Button("TitleEditor_Restore") { withAnimation { model.restore(field) } }
#if !os(tvOS)
            .buttonStyle(.borderless)
            .font(.subheadline)
#endif
        }
      }
      .textCase(nil)
#if os(tvOS)
      // The whole header's to set, not the name's inside it.
      .listRowInsets(EdgeInsets())
#endif
    }
  }
}

#if DEBUG
#Preview("Description and Details") {
  TitleDetailsForm(model: TitleImagePickerPreviewData.details, report: TitleImagePickerPreviewData.report)
}
#endif
