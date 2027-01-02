import SwiftUI

public extension View {
  /// Whether this view is at least `threshold` on screen, told once a frame has settled.
  ///
  /// `onScrollVisibilityChange` on every zoom-source card logged «tried to update multiple
  /// times per frame» as Library's first layout crossed 0.6 both ways (iPhone, 2027-01-02,
  /// `ZoomTransition.swift`). The passes are noted; `action` hears the last one on the next
  /// turn, as `onSettledScroll` does.
  func onSettledCardVisibility(
    threshold: Double,
    action: @escaping (Bool) -> Void
  ) -> some View {
    modifier(SettledCardVisibility(threshold: threshold, action: action))
  }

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

private struct SettledCardVisibility: ViewModifier {
  let threshold: Double
  let action: (Bool) -> Void
  @State private var reading = SettledReading<Bool>()

  func body(content: Content) -> some View {
    let reading = reading
    reading.action = action
    return content.onGeometryChange(for: Int.self) { [threshold] proxy in
      reading.note(cardVisibility(proxy, threshold: threshold))
      // The same every time: SwiftUI has no change to count.
      return 0
    } action: { _, _ in }
  }
}

/// On screen in every enclosing scroll view: a card off to the side of a rail is not
/// on screen even when the rail itself is. A free function so the geometry closure,
/// which is not on the main actor, can call it.
private func cardVisibility(_ proxy: GeometryProxy, threshold: Double) -> Bool {
  var fraction = 1.0
  var found = false
  for axis in [Axis.horizontal, Axis.vertical] {
    guard let viewport = proxy.bounds(of: .scrollView(axis: axis)) else { continue }
    found = true
    let frame = proxy.frame(in: .scrollView(axis: axis))
    let area = frame.width * frame.height
    guard area > 0 else { return false }
    let shown = viewport.intersection(frame)
    fraction = min(fraction, (shown.width * shown.height) / area)
  }
  // Not in a scroll view: `onScrollVisibilityChange` treated the view as on screen.
  return found ? fraction >= threshold : true
}
