// TEMP probe, never merged: the sidebar field `.searchable` makes, with a magnifier menu set late.
import AppKit
import SwiftUI

final class Model: ObservableObject {
  @Published var text = ""
  @Published var tick = 0
}
let model = Model()

struct Root: View {
  @ObservedObject var m = model
  @FocusState var focused: Bool
  var body: some View {
    NavigationSplitView {
      List { Text("Главная \(m.tick)"); Text("Подписки") }
    } detail: { Text("tick \(m.tick)") }
      .searchable(text: $m.text, placement: .sidebar, prompt: "Поиск")
      .searchFocused($focused)
      .onChange(of: m.tick) { _, t in if t == 1000 { focused = false } }
  }
}

final class LabelWatch: NSObject {
  weak var field: NSSearchField?
  var fixes = 0
  func watch(_ f: NSSearchField) {
    field = f
    for v in f.subviews.dropFirst() {
      v.postsFrameChangedNotifications = true
      NotificationCenter.default.addObserver(self, selector: #selector(moved(_:)), name: NSView.frameDidChangeNotification, object: v)
    }
  }
  @objc func moved(_ n: Notification) {
    guard let f = field, let c = f.cell as? NSSearchFieldCell, let v = n.object as? NSView else { return }
    if v.frame.minX < c.searchTextRect(forBounds: f.bounds).minX - 0.5 { fixes += 1; f.needsLayout = true }
  }
}
let labelWatch = LabelWatch()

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
  case "tick":
    f.needsLayout = true; f.layoutSubtreeIfNeeded(); f.needsLayout = true; f.layoutSubtreeIfNeeded()
    after(0.5) { model.tick += 1 }; after(0.8) { model.tick += 1 }
  case "settext":
    f.needsLayout = true; f.layoutSubtreeIfNeeded(); f.needsLayout = true; f.layoutSubtreeIfNeeded()
    after(0.5) { model.text = "abc" }; after(0.8) { model.text = "" }; after(1.0) { window.makeFirstResponder(nil) }
  case "settextwatch":
    f.needsLayout = true; f.layoutSubtreeIfNeeded(); f.needsLayout = true; f.layoutSubtreeIfNeeded(); labelWatch.watch(f)
    after(0.5) { model.text = "abc" }; after(0.8) { model.text = "" }; after(1.0) { window.makeFirstResponder(nil) }
    after(1.8) { print(variant, "watch fixes", labelWatch.fixes) }
  case "unfocus":
    f.needsLayout = true; f.layoutSubtreeIfNeeded(); f.needsLayout = true; f.layoutSubtreeIfNeeded()
    after(0.5) { model.tick = 1000 }
  case "sidebar":
    f.needsLayout = true; f.layoutSubtreeIfNeeded(); f.needsLayout = true; f.layoutSubtreeIfNeeded()
    after(0.4) { NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil) }
    after(1.2) { NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil) }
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
