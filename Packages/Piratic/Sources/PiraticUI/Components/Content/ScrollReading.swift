import SwiftUI
#if DEBUG
import os
#endif

public extension View {
  /// `onScrollGeometryChange` that says in Debug which one it was.
  ///
  /// SwiftUI's «OnScrollGeometryChange tried to update multiple times per frame» names no view
  /// and its stack holds only SwiftUI's own frames. This one logs the file, the line and every
  /// value of that frame (category `ScrollReading`), and calls
  /// `piraticScrollReadingRepeated`, where the project's shared breakpoint prints the stack.
  /// Release builds get the system's modifier and nothing else.
  func onScrollReading<Value: Equatable>(
    for type: Value.Type,
    file: StaticString = #fileID,
    line: UInt = #line,
    of transform: @escaping (ScrollGeometry) -> Value,
    action: @escaping (_ oldValue: Value, _ newValue: Value) -> Void
  ) -> some View {
#if DEBUG
    modifier(TracedScrollReading(place: "\(file):\(line)", transform: transform, action: action))
#else
    onScrollGeometryChange(for: type, of: transform, action: action)
#endif
  }
}

#if DEBUG
private struct TracedScrollReading<Value: Equatable>: ViewModifier {
  let place: String
  let transform: (ScrollGeometry) -> Value
  let action: (Value, Value) -> Void
  @State private var trace = ScrollReadingTrace()

  func body(content: Content) -> some View {
    let trace = trace
    content.onScrollGeometryChange(for: Value.self) { geometry in
      let value = transform(geometry)
      trace.note(value, at: place)
      return value
    } action: { old, new in
      action(old, new)
    }
  }
}

/// The values one observer went through since the main queue last had a turn. The layout passes
/// of one frame run one after another without giving it one. Main thread only, where SwiftUI
/// lays out: hence unchecked.
final class ScrollReadingTrace: @unchecked Sendable {
  private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Piratic", category: "ScrollReading")

  private var last: Any?
  private(set) var values: [String] = []
  private var place = ""

  /// How many times the value changed in this frame.
  var changes: Int { max(0, values.count - 1) }

  func note<Value: Equatable>(_ value: Value, at place: String) {
    guard let old = last as? Value else {
      last = value
      return
    }
    guard old != value else { return }
    last = value
    self.place = place
    if values.isEmpty {
      values = [String(describing: old)]
      DispatchQueue.main.async { [self] in endFrame() }
    }
    values.append(String(describing: value))
    if changes > 1 { piraticScrollReadingRepeated() }
  }

  func endFrame() {
    if changes > 1 {
      let steps = values.joined(separator: "\n  → ")
      Self.log.error("Scroll reading changed \(self.changes) times in one frame · \(self.place, privacy: .public)\n  \(steps, privacy: .public)")
    }
    values = []
  }
}

/// Nothing to do here: a name for the shared breakpoint «piraticScrollReadingRepeated».
@_cdecl("piraticScrollReadingRepeated")
@inline(never)
public func piraticScrollReadingRepeated() {}
#endif
