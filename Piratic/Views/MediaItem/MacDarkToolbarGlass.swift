//
//  MacDarkToolbarGlass.swift
//  Piratic
//

#if os(macOS)
import AppKit
import SwiftUI

/// **Dark glass under the toolbar's buttons while a page's hero picture is behind them**: a
/// title page's, and the banner of Home, Movies, Series and the other pages that have it.
///
/// The limitation (macOS 27.4, SDK 27.3, 2026-12-26). AppKit gives each capsule of toolbar
/// glass a light or dark appearance from the page under it only while the toolbar has its
/// background. Hidden, as the hero needs for a picture that runs to the top edge, the glass
/// falls back to the window's: white capsules over a black picture in Light, until the first
/// rows scrolled under them. Tried first: `toolbarBackgroundVisibility(.automatic)` from the
/// start (dark glass, but a band with a hairline across the picture, whatever
/// `scrollEdgeEffectHidden` says); that with `toolbarColorScheme(.dark)` (an opaque white
/// strip over the whole window); a clear `toolbarBackground` (light glass), and with
/// `toolbarColorScheme(.dark)` (light glass, white glyphs, no Back / Forward).
///
/// So the glass itself (`NSGlassEffectView`, public) of the items on the page's side gets the
/// appearance AppKit gives it once the rows are under it. Nothing above the glass is touched:
/// not the window, the title bar or the sidebar's own items. AppKit writes its choice one
/// view higher, so the two never overwrite each other and nothing jumps at the crossing.
/// The labels of the window's title get it too: the toolbar's background stays hidden once the
/// rows are under it (`MacToolbarBacking`), and on a title page dark over its blurred picture
/// the title was black on black in Light.
/// Where no item stands in such a view the toolbar stays as the system draws it, and
/// `onUnavailable` says so, for the glyphs to stay as they were too.
struct MacDarkToolbarGlass: NSViewRepresentable {
  let isOn: Bool
  var onUnavailable: () -> Void = {}

  func makeNSView(context: Context) -> Probe { Probe() }

  func updateNSView(_ view: Probe, context: Context) {
    view.onUnavailable = onUnavailable
    view.isOn = isOn
  }

  static func dismantleNSView(_ view: Probe, coordinator: ()) { view.isOn = false }

  /// Stands in the page only to know its window, and when the page leaves it: a page under
  /// a pushed one is out of the window.
  final class Probe: NSView {
    var onUnavailable: () -> Void = {}
    var isOn = false {
      didSet { if isOn != oldValue { report() } }
    }
    private weak var glass: MacToolbarGlass?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      report()
    }

    private func report() {
      let current = window.map(MacToolbarGlass.of)
      if glass !== current { glass?.set(false, for: self) }
      glass = current
      current?.set(isOn, for: self)
    }
  }
}

/// One window's toolbar glass, shared by the pages in it: on a push from Home to a title, or
/// from one title to another, the new page asks for dark before the old one lets go.
@MainActor
private final class MacToolbarGlass {
  private static let byWindow = NSMapTable<NSWindow, MacToolbarGlass>.weakToStrongObjects()

  static func of(_ window: NSWindow) -> MacToolbarGlass {
    if let known = byWindow.object(forKey: window) { return known }
    let made = MacToolbarGlass(window)
    byWindow.setObject(made, forKey: window)
    return made
  }

  private weak var window: NSWindow?
  private let pages = NSHashTable<MacDarkToolbarGlass.Probe>.weakObjects()
  private let darkened = NSHashTable<NSView>.weakObjects()
  private var placements: [ObjectIdentifier: NSKeyValueObservation] = [:]
  private var isPending = false
  private var titles: [NSKeyValueObservation] = []

  private init(_ window: NSWindow) {
    self.window = window
    // SwiftUI rebuilds the page's items as the page changes; new ones come in new glass.
    NotificationCenter.default.addObserver(self, selector: #selector(willAddItem),
                                           name: NSToolbar.willAddItemNotification, object: nil)
    // The title comes in as the hero goes under the toolbar, on a page that stays dark.
    let retitled: (NSWindow, Any) -> Void = { [weak self] _, _ in
      MainActor.assumeIsolated { self?.update(); self?.settle() }
    }
    titles = [window.observe(\.title) { window, _ in retitled(window, ()) },
              window.observe(\.subtitle) { window, _ in retitled(window, ()) }]
  }

  func set(_ isOn: Bool, for page: MacDarkToolbarGlass.Probe) {
    if isOn { pages.add(page) } else { pages.remove(page) }
    update()
    settle()
  }

  @objc private func willAddItem(_ note: Notification) {
    guard pages.anyObject != nil, (note.object as? NSToolbar) === window?.toolbar else { return }
    if let item = note.userInfo?[NSToolbarUserInfoKey.itemKey.rawValue] as? NSToolbarItem { follow(item) }
    settle()
  }

  /// `isVisible` changes as the toolbar puts the item into its glass, before that glass is
  /// drawn: no light frame on opening a page or coming back to it.
  private func follow(_ item: NSToolbarItem) {
    let id = ObjectIdentifier(item)
    guard placements[id] == nil else { return }
    placements[id] = item.observe(\.isVisible) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.update() }
    }
  }

  /// Once more when this pass is over: a group's items reach their shared glass one by one,
  /// and only then is it known that an item has none.
  private func settle() {
    guard !isPending, pages.anyObject != nil else { return }
    isPending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      isPending = false
      update()
      guard darkened.anyObject == nil, pageItems.contains(where: { $0.view?.window != nil }) else { return }
      for page in pages.allObjects { page.onUnavailable() }
    }
  }

  private func update() {
    let items = pages.anyObject == nil ? [] : pageItems
    let current = Set(items.map(ObjectIdentifier.init))
    placements = placements.filter { current.contains($0.key) }
    items.forEach(follow)
    let glass = items.compactMap { $0.view.flatMap(Self.glass(around:)) } + (items.isEmpty ? [] : titleLabels)
    for view in darkened.allObjects where !glass.contains(view) {
      view.appearance = nil
      darkened.remove(view)
    }
    for view in glass where !darkened.contains(view) {
      // The very appearance AppKit picks for its glass over the page's dark rows.
      view.appearance = NSAppearance(named: .vibrantDark)
      darkened.add(view)
    }
  }

  /// The labels the toolbar draws the window's title and subtitle in.
  private var titleLabels: [NSView] {
    guard let window, let titlebar = window.standardWindowButton(.closeButton)?.superview else { return [] }
    let names = [window.title, window.subtitle].filter { !$0.isEmpty }
    func labels(in view: NSView) -> [NSView] {
      if let label = view as? NSTextField { return names.contains(label.stringValue) ? [label] : [] }
      return view.subviews.flatMap(labels(in:))
    }
    return names.isEmpty ? [] : labels(in: titlebar)
  }

  /// The items on the page's side of the sidebar's separator.
  private var pageItems: [NSToolbarItem] {
    guard let items = window?.toolbar?.items else { return [] }
    guard let separator = items.lastIndex(where: { $0 is NSTrackingSeparatorToolbarItem }) else { return items }
    return Array(items[(separator + 1)...])
  }

  private static func glass(around view: NSView) -> NSView? {
    var ancestor = view.superview
    while let current = ancestor, !(current is NSGlassEffectView) { ancestor = current.superview }
    return ancestor
  }
}
#endif
