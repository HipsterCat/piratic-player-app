//
//  NetworkConsoleView.swift
//  PiraticUI
//
//  The on-device reader for `NetworkDiagnostics` — request list, filters, and a full
//  inspector with headers, bodies and cURL.
//
//  **Adapter — third-party API limitation.** `PulseUI.ConsoleView` does not exist on
//  macOS in Pulse 5.2.3: the module ships `ConsoleView-ios`, `-tvos` and `-watchos`
//  only, and its public initialiser is fenced `#if !os(macOS)`. Capture still runs on
//  the Mac, so the Mac path is export — the `.pulse` file opens in the standalone Pulse
//  app, which is the reader Pulse intends there. Re-probe on the next Pulse major.
//  visionOS takes the same path: PulseUI does not compile there (it calls
//  `glassEffect`, which visionOS lacks), so the package leaves it unlinked.
//

import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#elseif !os(visionOS)
import PulseUI
#endif

public struct NetworkConsoleView: View {
  public init() {}

  public var body: some View {
#if os(macOS) || os(visionOS)
    NetworkConsoleExportView()
#else
    // Our store, not `LoggerStore.shared` — that is the one with the size caps.
    ConsoleView(store: NetworkDiagnostics.store)
#endif
  }
}

#if os(macOS) || os(visionOS)
/// Not a dead end: the log leaves for its reader in one press. The Mac opens it in Pulse
/// when that is installed and shows the file in Finder either way; the path itself, inside
/// the app's container, is never something to copy by hand (Sasha, 2026-12-27).
private struct NetworkConsoleExportView: View {
  @State private var isPreparing = false
  @State private var failure: String?
#if os(macOS)
  @State private var pulseApp: URL?
#else
  @State private var exported: URL?
#endif

  var body: some View {
    ContentUnavailableView {
      Label("Network log", systemImage: "doc.text.magnifyingglass")
    } description: {
#if os(macOS)
      Text(pulseApp == nil
           ? "Requests are read in the Pulse app. It is not on this Mac yet."
           : "Requests are read in the Pulse app.")
#else
      Text("Requests are read in the Pulse app on a Mac.")
#endif
      if let failure {
        Text(failure)
          .foregroundStyle(.red)
      }
    } actions: {
      actions
        .disabled(isPreparing)
    }
    // Outside the row of buttons: a hidden spinner there pushed them off centre.
    .overlay(alignment: .bottom) {
      if isPreparing {
        ProgressView()
          .controlSize(.small)
          .padding()
      }
    }
#if os(macOS)
    .onAppear(perform: findPulse)
    // Back from installing it.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      findPulse()
    }
#endif
  }

#if os(macOS)
  @ViewBuilder
  private var actions: some View {
    if let pulseApp {
      Button("Open in Pulse") {
        export { file in
          try await NSWorkspace.shared.open([file], withApplicationAt: pulseApp,
                                            configuration: NSWorkspace.OpenConfiguration())
        }
      }
      .buttonStyle(.borderedProminent)
      showInFinder
    } else {
      showInFinder
        .buttonStyle(.borderedProminent)
      if let site = URL(string: "https://pulselogger.com") {
        Link("Download Pulse", destination: site)
      }
    }
  }

  private var showInFinder: some View {
    Button("Show in Finder") {
      export { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    }
  }

  private func findPulse() {
    pulseApp = UTType(filenameExtension: "pulse").flatMap {
      NSWorkspace.shared.urlForApplication(toOpen: $0)
    }
  }
#else
  @ViewBuilder
  private var actions: some View {
    if let exported {
      ShareLink(item: exported)
    } else {
      Button("Prepare log") { export { exported = $0 } }
    }
  }
#endif

  private func export(then deliver: @escaping @MainActor (URL) async throws -> Void) {
    isPreparing = true
    failure = nil
    Task { @MainActor in
      defer { isPreparing = false }
      do {
        try await deliver(NetworkDiagnostics.exportStore())
      } catch {
        failure = error.localizedDescription
      }
    }
  }
}
#endif
