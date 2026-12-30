//
//  TitleReportSections.swift
//  Piratic
//
//  The top of the title editor's «Information»: what the worker's own table knows of the title,
//  read only (Sasha 2026-12-27: «как отчёт по бд для админа, показ всего что нам известно, плюс
//  редактирование по мелочи»). The texts under it are `TitleDetailsForm`'s.
//

import SwiftUI
import PiraticMedia
import PiraticMetadata
import PiraticUI

@Observable
@MainActor
final class TitleReportModel {
  private(set) var report: WorkerTitleReport?
  private(set) var isLoading = false
  private let target: TitleImagePickerTarget
  private let client: WorkerImageAdminClient?

  init(target: TitleImagePickerTarget, images: TitleImageRoute) {
    self.target = target
    client = WorkerImageAdminTokenStore.client(proxyBaseURL: images.baseURL)
  }

  /// Preview / fixture / tests: the answer already in hand.
  init(target: TitleImagePickerTarget, report: WorkerTitleReport) {
    self.target = target
    self.report = report
    client = nil
  }

  func load(again: Bool = false) async {
    guard let client, !isLoading, again || report == nil else { return }
    isLoading = true
    defer { isLoading = false }
    if let found = await client.titleReport(kinopubID: target.kinopubID) { report = found }
  }

  /// The scores the worker holds, by source.
  var scores: [String: WorkerTitleReport.Rating] { report?.ratings ?? [:] }

  struct Row: Identifiable {
    let name: LocalizedStringKey
    let value: String
    let id: String
  }

  /// What is known, in rows; what is not known has none.
  var facts: [Row] {
    guard let report else { return [] }
    let kind: String? = switch report.kind {
    case "movie": String(localized: "Movie Kind")
    case "show": String(localized: "Series Kind")
    default: report.kind
    }
    let rows: [(String, LocalizedStringKey, String?)] = [
      ("name", "TitleEditor_Name", report.russianName),
      ("original", "TitleEditor_OriginalName", report.originalName),
      ("kind", "Type", kind),
      ("year", "Year", report.year.map(String.init)),
      ("genres", "TitleEditor_Genres", Self.list(report.genres.map(Self.genreName))),
      ("countries", "TitleEditor_Countries", Self.list(report.countries.map(Self.countryName))),
      ("ids", "TitleEditor_IDCount", Self.idSummary(report)),
      ("kinopub", "Collection_SourceName", target.kinopubID > 0 ? String(target.kinopubID) : nil),
      ("record", "TitleEditor_Record", report.titleID.map(String.init)),
    ]
    return rows.compactMap { id, name, value in value.map { Row(name: name, value: $0, id: id) } }
  }

  private static func list(_ names: [String]) -> String? {
    names.isEmpty ? nil : names.joined(separator: ", ")
  }

  private static func genreName(_ id: String) -> String {
    GenreVocabulary.definitions.first { $0.genre.id == id }?.genre.name.value(languageCode: MediaLanguage.current.rawValue) ?? id
  }

  private static func countryName(_ raw: String) -> String {
    raw.count == 2 ? CountryName.name(forCode: raw.uppercased()) : CountryName.localized(raw)
  }

  /// «23, by hand 2, to check 1».
  private static func idSummary(_ report: WorkerTitleReport) -> String? {
    guard report.idCount > 0 else { return nil }
    return [
      String(report.idCount),
      report.manualIDCount > 0 ? String(localized: "TitleEditor_IDsByHand \(report.manualIDCount)") : nil,
      report.doubtfulIDCount > 0 ? String(localized: "TitleEditor_IDsToCheck \(report.doubtfulIDCount)") : nil,
    ]
    .compactMap { $0 }.joined(separator: ", ")
  }
}

/// The report as sections of a form.
struct TitleReportSections: View {
  let model: TitleReportModel

  var body: some View {
    Section {
      if model.facts.isEmpty {
        if model.isLoading {
          ProgressView()
            .frame(maxWidth: .infinity)
        } else {
          Text("TitleEditor_NoReport")
            .foregroundStyle(.secondary)
        }
      } else {
        ForEach(model.facts) { row in
#if os(tvOS)
          // As in the system's own «About»: a row takes focus, with the system's look of it, so
          // that the list can be scrolled. It does nothing.
          Button {} label: { content(row) }
#else
          content(row)
#endif
        }
      }
    } header: {
      Text("TitleEditor_Known")
    }
    .task { await model.load() }
  }

  private func content(_ row: TitleReportModel.Row) -> some View {
    LabeledContent {
      Text(verbatim: row.value)
        .multilineTextAlignment(.trailing)
#if !os(tvOS)
        .textSelection(.enabled)
#endif
    } label: {
      Text(row.name)
    }
  }
}

/// A source's score beside its id: «7.8». The number alone (Sasha 2026-12-30: «кринж со
/// звездочкой и пробелом там еще убери»).
struct TitleScoreValue: View {
  let rating: WorkerTitleReport.Rating

  var body: some View {
    Text(rating.value.formatted(.number.precision(.fractionLength(0...1))))
      .monospacedDigit()
      .font(.callout)
      .foregroundStyle(.secondary)
      .accessibilityLabel(Text("Rating"))
      .accessibilityValue(Text(rating.value.formatted(.number.precision(.fractionLength(0...1)))))
  }
}

extension View {
  /// A picker's row in the editor's forms. On Apple TV the form's own style opens a page, which
  /// the editor's cover has nowhere to open, and the menu style leaves the row's name out.
  @ViewBuilder
  func titleEditorChoice(_ name: LocalizedStringKey) -> some View {
#if os(tvOS)
    LabeledContent {
      labelsHidden()
        .pickerStyle(.menu)
    } label: {
      Text(name)
    }
    .tvFieldRow()
#else
    self
#endif
  }
}
