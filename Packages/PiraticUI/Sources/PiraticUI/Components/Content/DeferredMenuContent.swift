import SwiftUI

/// Menu items built only when the menu opens.
///
/// SwiftUI calls the `@ViewBuilder` closure of `.contextMenu { }`, `Menu { }` and a
/// `contextMenu` preview **eagerly, on every body pass of the view that declares it**, menu
/// closed or not. A child view's own `body` is not run until the menu is shown. So any work
/// inside those closures (entry lists, `canOpenURL` probes for «Открыть в», localized
/// strings, `primaryEpisode`) is paid for by every visible card on every update — 3–20% of
/// the main thread while scrolling a title page on an iPhone 17 Pro Max (Instruments,
/// 2026-11-30). Measured with a `swiftc` probe on the iOS 27.3 simulator: 10 cards × 6
/// updates ran an inline menu builder 60 times and this wrapper's body 0 times.
///
/// Wrap the menu's contents, not the menu: `.contextMenu { DeferredMenuContent { … } }`.
public struct DeferredMenuContent<Content: View>: View {
  private let content: () -> Content

  public init(@ViewBuilder _ content: @escaping () -> Content) {
    self.content = content
  }

  public var body: some View {
    content()
  }
}

/// A `Menu` whose items are built when it opens and left alone while it is open.
///
/// A toolbar `Menu` on iPhone and iPad closed by itself while a title page's details were
/// arriving (Sasha, 2026-12-13): every model update re-ran the page's body, which handed
/// the bar a new `Menu` (its content closure is a new value each pass), and the bar set a
/// new menu on its button, dismissing the open one. Here the page's passes stop at an
/// `EquatableView` that compares `key` only, so the bar's button is not touched; the items
/// are `DeferredMenuContent`, built from the state of the moment the menu opens.
///
/// `key` is what may change the menu's shape from outside (a size class): nothing else
/// reaches the menu while it is closed or open. The label is drawn once per `key`, so it
/// must not depend on changing state. The content closure reads the page's state when it
/// runs (a `@StateObject`'s object, `@State` storage), not a snapshot of the first pass.
public struct MenuBuiltOnOpen<Content: View, Label: View>: View {
  private let key: AnyHashable
  private let content: () -> Content
  private let label: () -> Label

  public init(key: AnyHashable = 0,
              @ViewBuilder content: @escaping () -> Content,
              @ViewBuilder label: @escaping () -> Label) {
    self.key = key
    self.content = content
    self.label = label
  }

  public var body: some View {
    Stable(key: key, content: content, label: label).equatable()
  }

  private struct Stable: View, Equatable {
    let key: AnyHashable
    let content: () -> Content
    let label: () -> Label

    static func == (lhs: Stable, rhs: Stable) -> Bool { lhs.key == rhs.key }

    var body: some View {
      Menu {
        DeferredMenuContent(content)
      } label: {
        label()
      }
    }
  }
}
