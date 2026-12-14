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

  public init(id: String) {
    self.id = id
  }

  public func body(content: Content) -> some View {
    // tvOS: `matchedTransitionSource` masks the lockup and clips the system
    // focus lift / specular — Home shelves looked cropped while the same
    // `MediaPosterShelf` on detail (no zoom namespace) did not. Zoom morph
    // stays iPhone/iPad only.
#if os(iOS) || os(visionOS)
    if let namespace {
      content.matchedTransitionSource(id: id, in: namespace)
        .onAppear { ZoomSourceRegistry.appeared(id) }
        .onDisappear { ZoomSourceRegistry.disappeared(id) }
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
  private static var counts: [String: Int] = [:]

  static func appeared(_ id: String) { counts[id, default: 0] += 1 }

  static func disappeared(_ id: String) {
    guard let count = counts[id] else { return }
    counts[id] = count > 1 ? count - 1 : nil
  }

  /// A source with this id is in a view on screen (or in a lazy stack's near cache).
  public static func isShown(_ id: String) -> Bool { counts[id] != nil }
}
