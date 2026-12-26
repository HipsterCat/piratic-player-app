//
//  NetworkLogPane.swift
//  Piratic
//
//  Settings › Advanced › Network log on the Mac: the requests, newest first, and a page
//  for each. The other platforms show Pulse's own console (`NetworkConsoleView`).
//

#if os(macOS)
import AppKit
import Combine
import PiraticMedia
import PiraticUI
import SwiftUI
import UniformTypeIdentifiers

struct NetworkLogPane: View {
  @State private var entries: [NetworkLogEntry]?
  @State private var search = ""
  @State private var failuresOnly = false
  @State private var limit = Self.pageSize
  @State private var revision = 0
  /// At the top new requests come in; scrolled down, the rows on screen stay put.
  @State private var isAtTop = true
  @State private var isExporting = false
  @State private var exportFailure: String?

  private static let pageSize = 300
  private static let reader = NetworkLogReader()
  /// One subscription for the page, not one per redraw.
  @State private var changes = Self.reader.changes

  private struct Query: Hashable {
    var search: String
    var failuresOnly: Bool
    var limit: Int
    var revision: Int
  }

  var body: some View {
    VStack(spacing: 0) {
      controls
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      SettingsGroupFooter {
        if let exportFailure {
          Text(exportFailure)
            .foregroundStyle(.red)
        }
      } buttons: {
        exportButtons
          .disabled(isExporting)
      }
      .padding(20)
    }
    .task(id: Query(search: search, failuresOnly: failuresOnly, limit: limit, revision: revision)) {
      // Typing: only the last letter's query runs.
      if entries != nil { try? await Task.sleep(for: .milliseconds(150)) }
      guard !Task.isCancelled else { return }
      let loaded = await Self.reader.entries(search: search, failuresOnly: failuresOnly, limit: limit,
                                                     upTo: isAtTop ? nil : entries?.first?.date)
      guard !Task.isCancelled else { return }
      entries = loaded
    }
    .onChange(of: search) { startOver() }
    .onChange(of: failuresOnly) { startOver() }
    .onReceive(changes) { revision += 1 }
  }

  private func startOver() {
    limit = Self.pageSize
    isAtTop = true
  }

  private var controls: some View {
    HStack(spacing: 12) {
      TextField("Search requests", text: $search)
        .textFieldStyle(.roundedBorder)
      Picker("Show", selection: $failuresOnly) {
        Text("All").tag(false)
        Text("Network_Log_Failures").tag(true)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
    }
  }

  @ViewBuilder
  private var content: some View {
    if let entries {
      if entries.isEmpty {
        if search.isEmpty {
          ContentUnavailableView(failuresOnly ? LocalizedStringKey("No failed requests") : "No requests yet",
                                 systemImage: "network")
        } else {
          ContentUnavailableView("No Results", systemImage: "magnifyingglass")
        }
      } else {
        list(entries)
      }
    } else {
      ProgressView()
    }
  }

  private func list(_ entries: [NetworkLogEntry]) -> some View {
    List {
      ForEach(Self.days(entries), id: \.date) { day in
        Section {
          ForEach(day.entries) { entry in
            NavigationLink(value: SettingsDetailRoute.networkRequest(entry.id)) {
              NetworkLogRow(entry: entry)
            }
          }
        } header: {
          Text(verbatim: day.date.formattedForDisplay(
            .init(date: .long, time: .omitted, locale: AppLanguage.lookupLocale)))
        }
      }
      if entries.count >= limit {
        ProgressView()
          .controlSize(.small)
          .frame(maxWidth: .infinity)
          .onAppear { limit = entries.count + Self.pageSize }
          .id(limit)
      }
    }
    .listStyle(.inset)
    // Another filter or search is another list: it starts at its top.
    .id("\(failuresOnly) \(search)")
    .onScrollGeometryChange(for: Bool.self) { geometry in
      geometry.contentOffset.y + geometry.contentInsets.top <= 8
    } action: { _, atTop in
      isAtTop = atTop
      // What came in meanwhile.
      if atTop { revision += 1 }
    }
  }

  private struct Day {
    var date: Date
    var entries: [NetworkLogEntry]
  }

  /// `entries` are in order already, so a day is a run of neighbours.
  private static func days(_ entries: [NetworkLogEntry]) -> [Day] {
    var days: [Day] = []
    for entry in entries {
      let date = Calendar.current.startOfDay(for: entry.date)
      if days.last?.date == date {
        days[days.count - 1].entries.append(entry)
      } else {
        days.append(Day(date: date, entries: [entry]))
      }
    }
    return days
  }

  // MARK: - The file

  @ViewBuilder
  private var exportButtons: some View {
    if let pulse = UTType(filenameExtension: "pulse").flatMap({ NSWorkspace.shared.urlForApplication(toOpen: $0) }) {
      Button("Open in Pulse") {
        export { file in
          _ = try await NSWorkspace.shared.open([file], withApplicationAt: pulse,
                                                configuration: NSWorkspace.OpenConfiguration())
        }
      }
    }
    Button("Show in Finder") {
      export { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    }
  }

  private func export(then deliver: @escaping @MainActor (URL) async throws -> Void) {
    isExporting = true
    exportFailure = nil
    Task { @MainActor in
      defer { isExporting = false }
      do {
        try await deliver(NetworkDiagnostics.exportStore())
      } catch {
        exportFailure = error.localizedDescription
      }
    }
  }
}

private struct NetworkLogRow: View {
  let entry: NetworkLogEntry

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) {
        NetworkLogOutcomeText(outcome: entry.outcome)
          .fontWeight(.semibold)
        Text(verbatim: entry.method)
        Text(verbatim: entry.host)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 8)
        Text(verbatim: details)
          .monospacedDigit()
          .fixedSize()
      }
      .font(.subheadline)
      .foregroundStyle(.secondary)
      Text(verbatim: entry.path)
        .lineLimit(2)
        .truncationMode(.middle)
    }
    .padding(.vertical, 4)
  }

  private var details: String {
    var parts: [String] = []
    if entry.duration > 0 { parts.append(NetworkLogFormat.duration(entry.duration)) }
    parts.append(NetworkLogFormat.time(entry.date))
    return parts.joined(separator: " · ")
  }
}

/// «200», «502», «Отменён»: red when it went wrong.
private struct NetworkLogOutcomeText: View {
  let outcome: NetworkLogEntry.Outcome

  var body: some View {
    switch outcome {
    case .pending:
      Text("Network_Outcome_Pending").foregroundStyle(.secondary)
    case .cancelled:
      Text("Network_Outcome_Cancelled").foregroundStyle(.secondary)
    case .failed(let code):
      Text("Network_Outcome_Failed \(String(code))").foregroundStyle(.red)
    case .status(let code):
      Text(verbatim: "\(code)").foregroundStyle(code >= 400 ? Color.red : .green)
    }
  }
}

private enum NetworkLogFormat {
  static func duration(_ seconds: TimeInterval) -> String {
    let style = Measurement<UnitDuration>.FormatStyle(
      width: .abbreviated, locale: AppLanguage.lookupLocale, usage: .asProvided,
      numberFormatStyle: .number.precision(.fractionLength(seconds < 1 ? 0 : 1)))
    return seconds < 1
      ? Measurement(value: seconds * 1000, unit: UnitDuration.milliseconds).formatted(style)
      : Measurement(value: seconds, unit: UnitDuration.seconds).formatted(style)
  }

  static func time(_ date: Date) -> String {
    date.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: AppLanguage.lookupLocale.systemClock))
  }
}

/// One request: what was asked, what came back and how long each step took.
struct NetworkRequestPane: View {
  let id: UUID
  @State private var detail: NetworkLogDetail?
  @State private var isMissing = false

  /// What SwiftUI lays out; Copy takes the whole text.
  private static let previewLimit = 32 * 1024

  var body: some View {
    Group {
      if let detail {
        form(detail)
      } else if isMissing {
        ContentUnavailableView("This request is no longer in the log", systemImage: "network")
      } else {
        ProgressView()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task(id: id) {
      detail = await NetworkLogReader().detail(id)
      isMissing = detail == nil
    }
  }

  private func form(_ detail: NetworkLogDetail) -> some View {
    Form {
      summary(detail)
      if !detail.phases.isEmpty {
        Section("Network_Timing") {
          ForEach(detail.phases) { phase in
            LabeledContent(title(phase.kind)) {
              Text(verbatim: NetworkLogFormat.duration(phase.duration)).monospacedDigit()
            }
          }
        }
      }
      bodySection("Network_Response_Body", detail.responseBody)
      headersSection("Network_Response_Headers", detail.responseHeaders)
      bodySection("Network_Request_Body", detail.requestBody)
      headersSection("Network_Request_Headers", detail.requestHeaders)
    }
    .formStyle(.grouped)
  }

  private func summary(_ detail: NetworkLogDetail) -> some View {
    Section {
      Text(verbatim: detail.entry.url)
        .textSelection(.enabled)
      LabeledContent("Status") { NetworkLogOutcomeText(outcome: detail.entry.outcome) }
      if let error = detail.errorText {
        Text(verbatim: error)
          .foregroundStyle(.red)
          .textSelection(.enabled)
      }
      LabeledContent("Network_Method", value: detail.entry.method)
      LabeledContent("Network_Sent", value: detail.entry.date.formattedForDisplay(
        .init(date: .abbreviated, time: .standard, locale: AppLanguage.lookupLocale.systemClock)))
      if detail.entry.duration > 0 {
        LabeledContent("Duration", value: NetworkLogFormat.duration(detail.entry.duration))
      }
      LabeledContent("Network_Response_Size", value: StorageByteFormat.string(detail.entry.responseBytes))
      if detail.isFromCache {
        LabeledContent("Network_Source") { Text("Network_Source_Cache") }
      }
      if let value = detail.networkProtocol { LabeledContent("Network_Protocol", value: value) }
      if let value = detail.remoteAddress { LabeledContent("Network_Server_Address", value: value) }
    } footer: {
      SettingsGroupFooter {
        EmptyView()
      } buttons: {
        Button("Copy link") { copy(detail.entry.url) }
        Button("Copy as cURL") { copy(detail.curl) }
      }
    }
  }

  @ViewBuilder
  private func headersSection(_ title: LocalizedStringKey, _ headers: [NetworkLogDetail.Header]) -> some View {
    if !headers.isEmpty {
      Section(title) {
        ForEach(headers) { header in
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: header.name)
              .font(.subheadline)
              .foregroundStyle(.secondary)
            Text(verbatim: header.value)
              .textSelection(.enabled)
          }
        }
      }
    }
  }

  @ViewBuilder
  private func bodySection(_ title: LocalizedStringKey, _ body: NetworkLogDetail.Body?) -> some View {
    if let body {
      Section {
        if let text = body.text {
          Text(verbatim: String(text.prefix(Self.previewLimit)))
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          Text("Network_Body_Binary \(StorageByteFormat.string(Int64(body.bytes)))")
            .foregroundStyle(.secondary)
        }
      } header: {
        Text(title)
      } footer: {
        if let text = body.text {
          SettingsGroupFooter {
            if text.count > Self.previewLimit {
              Text("Only the beginning is shown. Copying takes all of it.")
            }
          } buttons: {
            Button("Network_Copy_Body") { copy(text) }
          }
        }
      }
    }
  }

  private func title(_ kind: NetworkLogDetail.Phase.Kind) -> LocalizedStringKey {
    switch kind {
    case .dns: "Network_Phase_DNS"
    case .connection: "Network_Phase_Connection"
    case .tls: "Network_Phase_TLS"
    case .waiting: "Network_Phase_Waiting"
    case .download: "Network_Phase_Download"
    }
  }

  private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}
#endif
