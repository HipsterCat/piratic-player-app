// TEMP probe, never merged: the sidebar field `.searchable` makes, with a magnifier menu set late.
import AppKit
import SwiftUI

struct Root: View {
  @State var text = ""
  var body: some View {
    NavigationSplitView {
      List { Text("Главная"); Text("Подписки") }
    } detail: { Color.clear }
      .searchable(text: $text, placement: .sidebar, prompt: "Поиск")
  }
}

func find(_ v: NSView) -> NSSearchField? {
  if let f = v as? NSSearchField { return f }
  for s in v.subviews { if let f = find(s) { return f } }
  return nil
}

let variant = CommandLine.arguments[1], out = CommandLine.arguments[2]
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 100, y: 300, width: 700, height: 300),
                      styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
window.contentView = NSHostingView(rootView: Root())
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

func menu() -> NSMenu {
  let m = NSMenu(); m.addItem(NSMenuItem(title: "Везде", action: nil, keyEquivalent: "")); return m
}
func report(_ tag: String, _ f: NSSearchField) {
  guard let c = f.cell as? NSSearchFieldCell else { return }
  print(variant, tag, "bounds", f.bounds, "button", c.searchButtonRect(forBounds: f.bounds),
        "text", c.searchTextRect(forBounds: f.bounds), "subviews", f.subviews.map { "\(type(of: $0)) \($0.frame)" })
}
func shot(_ name: String) {
  let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
  p.arguments = ["-x", "-l", "\(window.windowNumber)", "\(out)/\(variant)-\(name).png"]
  try? p.run(); p.waitUntilExit()
}
func after(_ s: Double, _ work: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: work) }

let delay: Double = variant == "early" ? 0.0 : 1.5
after(delay) {
  guard let f = window.contentView.flatMap(find) ?? window.toolbar?.items.compactMap({ ($0 as? NSSearchToolbarItem)?.searchField }).first else {
    print(variant, "NO FIELD"); exit(2)
  }
  window.makeFirstResponder(nil)
  report("before", f)
  if variant != "none" { f.searchMenuTemplate = menu() }
  switch variant {
  case "layout": f.needsLayout = true; f.needsDisplay = true; f.layoutSubtreeIfNeeded()
  case "size":
    let s = f.frame.size; f.setFrameSize(NSSize(width: s.width - 1, height: s.height)); f.setFrameSize(s)
  case "prompt":
    let p = f.placeholderString; f.placeholderString = nil; f.placeholderString = p
    if let a = f.placeholderAttributedString { f.placeholderAttributedString = nil; f.placeholderAttributedString = a }
  case "updatecell": if let c = f.cell { f.updateCell(c) }
  case "intrinsic": f.invalidateIntrinsicContentSize(); f.superview?.needsLayout = true
  case "controlsize": let c = f.controlSize; f.controlSize = .small; f.controlSize = c
  case "resetbutton":
    (f.cell as? NSSearchFieldCell)?.resetSearchButtonCell(); f.searchMenuTemplate = menu()
  case "layout2":
    f.needsLayout = true; f.layoutSubtreeIfNeeded(); f.needsLayout = true; f.layoutSubtreeIfNeeded()
  case "layoutlater": after(0.5) { f.needsLayout = true; f.needsDisplay = true }
  case "layoutcall": after(0.5) { f.layout() }
  case "resize": after(0.5) { f.resizeSubviews(withOldSize: f.frame.size) }
  case "sizelater":
    after(0.5) { let s = f.frame.size; f.setFrameSize(NSSize(width: s.width - 1, height: s.height)); f.layoutSubtreeIfNeeded(); f.setFrameSize(s) }
  case "string": after(0.5) { f.stringValue = " "; f.stringValue = "" }
  case "stringnow": f.stringValue = " "; f.stringValue = ""
  case "promptlater": after(0.5) { let p = f.placeholderString; f.placeholderString = ""; f.placeholderString = p }
  case "label":
    after(0.5) {
      guard let c = f.cell as? NSSearchFieldCell else { return }
      let r = c.searchTextRect(forBounds: f.bounds)
      for v in f.subviews where v.className == "NSSimpleLabel" { v.frame = r }
    }
  case "window": after(0.5) { var r = window.frame; r.size.width += 40; window.setFrame(r, display: true) }
  case "app": f.needsLayout = true; f.layoutSubtreeIfNeeded(); f.needsLayout = true
  case "layout3":
    for _ in 0..<3 { f.needsLayout = true; f.layoutSubtreeIfNeeded() }
  case "applater": f.needsLayout = true; f.layoutSubtreeIfNeeded(); after(0.5) { f.needsLayout = true }
  case "active":
    f.needsLayout = true; f.layoutSubtreeIfNeeded()
    after(0.5) { NSApp.deactivate(); NSApp.hide(nil); after(0.5) { NSApp.unhide(nil); NSApp.activate(ignoringOtherApps: true) } }
  case "resizewin":
    f.needsLayout = true; f.layoutSubtreeIfNeeded()
    after(0.5) { var r = window.frame; r.size.width += 60; window.setFrame(r, display: true) }
  case "text":
    f.needsLayout = true; f.layoutSubtreeIfNeeded()
    after(0.5) { f.stringValue = "abc"; after(0.3) { f.stringValue = "" } }
  case "twice": after(0.5) { f.searchMenuTemplate = menu() }
  default: break
  }
  report("set", f)
  after(2) {
    report("settled", f); shot("idle")
    window.makeFirstResponder(f)
    after(1.5) {
      report("focused", f); shot("focused")
      window.makeFirstResponder(nil)
      after(1.5) { report("blurred", f); shot("blurred"); exit(0) }
    }
  }
}
app.run()
