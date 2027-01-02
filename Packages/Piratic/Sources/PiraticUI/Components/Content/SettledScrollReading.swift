import SwiftUI

public extension View {
  /// A scroll view's reading as each frame ends with it, once per change.
  ///
  /// A frame may lay a list out several times, first at a width it never shows: the value goes
  /// there and back, `onScrollGeometryChange` logs «tried to update multiple times per frame»
  /// and drops some of the changes. Here the passes are only noted, and `action` hears the last
  /// one when the main queue next has a turn. For readings that may come one turn late; what
  /// draws in the same frame goes through `onScrollReading`.
  func onSettledScroll<Value: Equatable>(
    for type: Value.Type,
    of transform: @escaping (ScrollGeometry) -> Value,
    action: @escaping (Value) -> Void
  ) -> some View {
    modifier(SettledScrollReading(transform: transform, action: action))
  }
}

private struct SettledScrollReading<Value: Equatable>: ViewModifier {
  let transform: (ScrollGeometry) -> Value
  let action: (Value) -> Void
  @State private var reading = SettledReading<Value>()

  func body(content: Content) -> some View {
    let reading = reading
    reading.action = action
    return content.onScrollGeometryChange(for: Int.self) { geometry in
      reading.note(transform(geometry))
      // The same every time: SwiftUI has no change to count.
      return 0
    } action: { _, _ in }
  }
}

/// Main thread only, where SwiftUI lays out: hence unchecked.
final class SettledReading<Value: Equatable>: @unchecked Sendable {
  var action: ((Value) -> Void)?
  private var latest: Value?
  private var told: Value?
  private var isWaiting = false

  func note(_ value: Value) {
    latest = value
    guard !isWaiting, value != told else { return }
    isWaiting = true
    DispatchQueue.main.async { [self] in settle() }
  }

  func settle() {
    isWaiting = false
    guard let latest, latest != told else { return }
    told = latest
    action?(latest)
  }
}
