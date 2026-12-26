//
//  NetworkConsoleView.swift
//  PiraticUI
//
//  The on-device reader for `NetworkDiagnostics` on iOS, iPadOS and tvOS: Pulse's console.
//
//  **Adapter — third-party API limitation.** `PulseUI.ConsoleView` does not exist on
//  macOS in Pulse 5.2.3: the module ships `ConsoleView-ios`, `-tvos` and `-watchos`
//  only, and its public initialiser is fenced `#if !os(macOS)`. The Mac has a reader of
//  our own, `NetworkLogPane` over `NetworkLogReader`. Re-probe on the next Pulse major.
//  visionOS exports the file: PulseUI does not compile there (it calls `glassEffect`,
//  which visionOS lacks), so the package leaves it unlinked.
//

#if !os(macOS)
import SwiftUI
#if !os(visionOS)
import PulseUI
#endif

public struct NetworkConsoleView: View {
  public init() {}

  public var body: some View {
#if os(visionOS)
    NetworkConsoleExportView()
#else
    // Our store, not `LoggerStore.shared` — that is the one with the size caps.
    ConsoleView(store: NetworkDiagnostics.store)
#endif
  }
}

#if os(visionOS)
private struct NetworkConsoleExportView: View {
  @State private var exported: URL?
  @State private var isPreparing = false
  @State private var failure: String?

  var body: some View {
    ContentUnavailableView {
      Label("Network log", systemImage: "doc.text.magnifyingglass")
    } description: {
      Text("Requests are read in the Pulse app on a Mac.")
      if let failure {
        Text(failure)
          .foregroundStyle(.red)
      }
    } actions: {
      if let exported {
        ShareLink(item: exported)
      } else {
        Button("Prepare log", action: export)
          .disabled(isPreparing)
      }
    }
  }

  private func export() {
    isPreparing = true
    failure = nil
    Task { @MainActor in
      defer { isPreparing = false }
      do {
        exported = try await NetworkDiagnostics.exportStore()
      } catch {
        failure = error.localizedDescription
      }
    }
  }
}
#endif
#endif
