//
//  ZoomTransition.swift
//  PiraticUI
//

import SwiftUI

private struct ZoomTransitionNamespaceKey: EnvironmentKey {
  static let defaultValue: Namespace.ID? = nil
}

public extension EnvironmentValues {
  var zoomTransitionNamespace: Namespace.ID? {
    get { self[ZoomTransitionNamespaceKey.self] }
    set { self[ZoomTransitionNamespaceKey.self] = newValue }
  }
}

public struct MediaZoomSourceModifier: ViewModifier {
  let id: String
  @Environment(\.zoomTransitionNamespace) private var namespace
  /// This card's own source id: the same title often stands on two shelves at once (a
  /// trending row and a genre row, «Похожие» on a page over Home), and with one id for
  /// both the system picks either — the page grew out of, and shrank into, the other
  /// shelf's card or one off screen. The pressed card's id wins (`ZoomSourceRegistry`).
  @State private var scope = UUID()
  private let sourceScope: UUID?

  public init(id: String) {
    self.id = id
    sourceScope = nil
  }

  fileprivate init(id: String, scope: UUID) {
    self.id = id
    sourceScope = scope
  }

  public func body(content: Content) -> some View {
    // tvOS: `matchedTransitionSource` masks the lockup and clips the system
    // focus lift / specular — Home shelves looked cropped while the same
    // `MediaPosterShelf` on detail (no zoom namespace) did not. Zoom morph
    // stays iPhone/iPad only.
#if os(iOS) || os(visionOS)
    if let namespace {
      let scoped = ZoomSourceRegistry.scopedID(id, sourceScope ?? scope)
      content
        .environment(\.zoomSourcePressed, ZoomSourcePress(scoped: scoped, base: id))
        .matchedTransitionSource(id: scoped, in: namespace)
        .onAppear { ZoomSourceRegistry.appeared(scoped, base: id) }
        .onDisappear {
          ZoomSourceRegistry.disappeared(scoped, base: id)
          ZoomSourceRegistry.onVisibleChange?(id, scoped, false)
        }
        // On screen, not in a lazy stack's near cache: the title page prefetch
        // (`TitlePagePrefetch`). Settled: Library's first layout crossed 0.6 both
        // ways in one frame (`onScrollVisibility`, iPhone 2027-01-02).
        .onSettledCardVisibility(threshold: 0.6) { visible in
          ZoomSourceRegistry.onVisibleChange?(id, scoped, visible)
        }
    } else {
      content
    }
#else
    content
#endif
  }
}

/// A navigation value that can carry the exact source view through a typed stack.
public protocol MediaZoomDestination: Hashable {
  func withMediaZoomSource(_ sourceID: String) -> Self
}

/// Keeps the source with the navigation value, including when a title appears more
/// than once or an imported bookmark opens a title under a different ID.
public struct MediaZoomLink<Label: View>: View {
  let value: any Hashable
  let itemID: Int
  @ViewBuilder let label: () -> Label

#if os(iOS) || os(visionOS)
  @Environment(\.zoomTransitionNamespace) private var namespace
  @State private var scope = UUID()
#endif

  public init(value: any Hashable, itemID: Int, @ViewBuilder label: @escaping () -> Label) {
    self.value = value
    self.itemID = itemID
    self.label = label
  }

  public var body: some View {
#if os(iOS) || os(visionOS)
    if namespace != nil, let destination = value as? any MediaZoomDestination {
      let base = "media-\(itemID)"
      let sourceID = ZoomSourceRegistry.scopedID(base, scope)
      NavigationLink(value: destination.withMediaZoomSource(sourceID), label: label)
        .modifier(MediaZoomSourceModifier(id: base, scope: scope))
    } else {
      NavigationLink(value: value, label: label)
    }
#else
    NavigationLink(value: value, label: label)
#endif
  }
}

/// Set by `mediaZoomSource` for the card's button style: the finger came down on this
/// card (`ZoomSourcePressReporter`). A value, not a closure: the environment compares it,
/// so a card's body re-run with the same ids doesn't invalidate every reader below it.
struct ZoomSourcePress: Equatable, Sendable {
  let scoped: String
  let base: String

  @MainActor func callAsFunction() { ZoomSourceRegistry.pressed(scoped, base: base) }
}

extension EnvironmentValues {
  @Entry var zoomSourcePressed: ZoomSourcePress? = nil
}

/// In a card's button style: tells the card's zoom source it was pressed, so the page
/// grows from this card even when the title is on another shelf too.
public struct ZoomSourcePressReporter: ViewModifier {
  let isPressed: Bool
  @Environment(\.zoomSourcePressed) private var pressed

  public init(isPressed: Bool) { self.isPressed = isPressed }

  public func body(content: Content) -> some View {
#if os(iOS) || os(visionOS)
    if let pressed {
      content.onChange(of: isPressed) { _, down in if down { pressed() } }
    } else {
      content
    }
#else
    content
#endif
  }
}

public extension View {
  /// Marks artwork as the zoom transition source when the enclosing stack published
  /// a namespace via `\.zoomTransitionNamespace`. No-op on tvOS / macOS.
  func mediaZoomSource(id: String) -> some View {
    modifier(MediaZoomSourceModifier(id: id))
  }
}

/// Which zoom sources are on screen now (`mediaZoomSource`), so a page pushed with no card
/// of its own in sight — from the player, Spotlight, a notification, a «Перейти в…» —
/// slides in as a plain push instead. The system zoom with nothing to match grows a
/// see-through page out of the middle of the screen and shrinks it back there (Sasha's
/// recording, 2026-12-14).
@MainActor
public enum ZoomSourceRegistry {
  /// On-screen sources by title id (`media-…`): each card's own scoped id, newest last.
  private static var shown: [String: [String]] = [:]
  private static var lastPressed: (base: String, scoped: String)?

  static func scopedID(_ id: String, _ scope: UUID) -> String { "\(id)#\(scope.uuidString)" }

  /// Told as a card comes into a scroll view's view and leaves it, by title and by the
  /// card's own id (a title on Home and in a grid over it is two cards, one hidden). For
  /// the title page prefetch: `TitlePagePrefetch`. No per-frame work: the system reports
  /// a card only as it crosses the threshold.
  public static var onVisibleChange: (@MainActor (_ id: String, _ card: String, _ isVisible: Bool) -> Void)?

  static func appeared(_ scoped: String, base: String) {
    var list = shown[base, default: []]
    list.removeAll { $0 == scoped }
    list.append(scoped)
    shown[base] = list
  }

  static func disappeared(_ scoped: String, base: String) {
    guard var list = shown[base] else { return }
    list.removeAll { $0 == scoped }
    shown[base] = list.isEmpty ? nil : list
  }

  static func pressed(_ scoped: String, base: String) { lastPressed = (base, scoped) }

  /// A source with this id is in a view on screen (or in a lazy stack's near cache).
  public static func isShown(_ id: String) -> Bool { shown[id] != nil }

  /// The card a page with this id grows from: the one pressed, else the one that came on
  /// screen last. Nil with none on screen — then a plain push.
  public static func source(for id: String) -> String? {
    guard let list = shown[id] else { return nil }
    if let lastPressed, lastPressed.base == id, list.contains(lastPressed.scoped) {
      return lastPressed.scoped
    }
    return list.last
  }
}
