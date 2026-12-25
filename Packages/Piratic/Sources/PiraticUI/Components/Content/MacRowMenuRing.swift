//
//  MacRowMenuRing.swift
//  PiraticUI
//
//  The Mac's right-click ring along the row as it is drawn. `NSTableView` draws its own
//  round the whole table row (`menuForEvent:`), and nothing public tells it another shape:
//  a row that stands in from the table's sides, or has the gap between two blocks over it,
//  got a ring outside its plate.
//
//  The menu stays the row's SwiftUI `.contextMenu`: a clear view the size of the drawn row
//  opens it in the table's place, so the table's ring never starts. Around the plate is no
//  row at all: a right click there opens nothing.
//

#if os(macOS)
import AppKit
import SwiftUI

extension View {
  /// For a `List` row drawn smaller than its table row, inside the paddings that make it
  /// so. The row's `.contextMenu` goes anywhere in it.
  func macRowMenuRing<S: InsettableShape>(in shape: S) -> some View {
    modifier(MacRowMenuRing(shape: shape))
  }

  /// The same row with its paddings on: its gap and its sides take no menu click, which the
  /// table would answer with the row's menu and its own ring. Sets the row's background.
  func macRowMenuOnlyOnPlate() -> some View {
    background { RowMenuBlocker() }
      .listRowBackground(RowMenuBlocker())
  }
}

private struct MacRowMenuRing<S: InsettableShape>: ViewModifier {
  let shape: S
  @State private var isOpen = false

  func body(content: Content) -> some View {
    content
      .overlay {
        if isOpen {
          // The table's own ring: its colour, its width.
          shape.strokeBorder(Color(nsColor: .selectedContentBackgroundColor), lineWidth: 2)
            .allowsHitTesting(false)
        }
      }
      .overlay { RowMenuOpener(isOpen: $isOpen) }
  }
}

private struct RowMenuOpener: NSViewRepresentable {
  @Binding var isOpen: Bool

  func makeNSView(context: Context) -> RowMenuOpenerView { RowMenuOpenerView() }

  func updateNSView(_ view: RowMenuOpenerView, context: Context) {
    view.onChange = { isOpen = $0 }
  }
}

private struct RowMenuBlocker: NSViewRepresentable {
  func makeNSView(context: Context) -> RowMenuBlockerView { RowMenuBlockerView() }
  func updateNSView(_ view: RowMenuBlockerView, context: Context) {}
}

/// There for the click that opens a menu only: every other one is the row's.
private class MenuClickView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let event = NSApp.currentEvent else { return nil }
    let opensMenu = event.type == .rightMouseDown
      || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
    return opensMenu ? super.hitTest(point) : nil
  }

  /// A Control-click in a window that is not in front is taken too, as by any row.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class RowMenuBlockerView: MenuClickView {
  /// Not passed on: up the chain is the table.
  override func rightMouseDown(with event: NSEvent) {}
  /// A Control-click, the only left one that gets here.
  override func mouseDown(with event: NSEvent) {}
  override func menu(for event: NSEvent) -> NSMenu? { nil }
}

private final class RowMenuOpenerView: MenuClickView {
  var onChange: (Bool) -> Void = { _ in }

  /// SwiftUI leaves a row's menu on the cell that hosts it, for the table to find.
  override func menu(for event: NSEvent) -> NSMenu? {
    var view = superview
    while let current = view, !(current is NSTableView) {
      if let menu = current.menu { return menu }
      view = current.superview
    }
    return nil
  }

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)
    onChange(true)
  }

  override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
    super.didCloseMenu(menu, with: event)
    onChange(false)
  }
}
#endif
