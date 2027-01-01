import SwiftUI
#if DEBUG
import os
#endif

public extension View {
  /// In Debug, says in the console when the glass here turns light, dark or another tint.
  ///
  /// SwiftUI's «glassEffect() tried to update multiple times per frame» names no view. It is
  /// about the glass's material, never its size or place. The line «Glass changed» beside it
  /// (category `Glass`) lists every surface that changed in the same turn, with file and line.
  /// A view that reads `colorScheme` itself passes what it shows as `material`.
  /// Release builds get the view alone.
  func tracesGlass(_ material: String = "", file: StaticString = #fileID, line: UInt = #line) -> some View {
#if DEBUG
    modifier(TracedGlass(material: material, place: "\(file):\(line)"))
#else
    self
#endif
  }
}

#if DEBUG
private struct TracedGlass: ViewModifier {
  let material: String
  let place: String
  @Environment(\.colorScheme) private var colorScheme
  @State private var surface = GlassSurfaceTrace()

  func body(content: Content) -> some View {
    let scheme = colorScheme == .dark ? "dark" : "light"
    let shown = material.isEmpty ? scheme : "\(scheme) \(material)"
    // Not noted from the body: with the bare `content` returned the line never came in the
    // app, though the tests that call `note` passed (2027-01-02).
    content.onChange(of: shown, initial: true) { surface.note(shown, at: place) }
  }
}

/// What one glass surface was last seen as.
@MainActor
final class GlassSurfaceTrace {
  private let log: GlassTraceLog
  private var last: String?

  init(log: GlassTraceLog? = nil) {
    self.log = log ?? .shared
  }

  func note(_ material: String, at place: String) {
    defer { last = material }
    guard let last, last != material else { return }
    log.add("\(place) \(last) → \(material)")
  }
}

/// The changes of every surface since the main queue last had a turn, written as one entry.
@MainActor
final class GlassTraceLog {
  static let shared = GlassTraceLog()
  private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Piratic", category: "Glass")

  private(set) var changes: [String] = []

  func add(_ change: String) {
    if changes.isEmpty { DispatchQueue.main.async { self.flush() } }
    changes.append(change)
  }

  func flush() {
    guard !changes.isEmpty else { return }
    let list = changes.joined(separator: "\n  ")
    Self.logger.notice("Glass changed \(self.changes.count) times in one turn\n  \(list, privacy: .public)")
    changes = []
  }
}
#endif
