// post move x y | click x y | key code | type text : real events, as from the mouse and the keyboard.
import CoreGraphics
import Foundation
let a = CommandLine.arguments
func send(_ e: CGEvent?) { e?.post(tap: .cghidEventTap); usleep(15_000) }
func mouse(_ t: CGEventType, _ p: CGPoint) { send(CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)) }
func key(_ c: CGKeyCode, _ s: String? = nil) {
  for down in [true, false] {
    let e = CGEvent(keyboardEventSource: nil, virtualKey: c, keyDown: down)
    e?.flags = []
    if let s { let u = Array(s.utf16); e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
    send(e)
  }
}
func glide(_ p: CGPoint) {
  let from = CGEvent(source: nil)?.location ?? .zero
  for i in 1...8 { let k = Double(i) / 8; mouse(.mouseMoved, CGPoint(x: from.x + (p.x - from.x) * k, y: from.y + (p.y - from.y) * k)) }
}
switch a[1] {
case "move": glide(CGPoint(x: Double(a[2])!, y: Double(a[3])!))
case "click":
  let p = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
  glide(p); usleep(150_000); mouse(.leftMouseDown, p); usleep(120_000); mouse(.leftMouseUp, p)
case "press":  // press x y milliseconds
  let p = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
  glide(p); usleep(400_000); mouse(.leftMouseDown, p); usleep(UInt32(a[4])! * 1000); mouse(.leftMouseUp, p)
case "key": key(CGKeyCode(a[2])!)
case "type":
  let codes: [Character: CGKeyCode] = ["l": 37, "o": 31, "s": 1, "t": 17]
  for c in a[2] { key(codes[c]!, String(c)); usleep(60_000) }
case "back":  // Command-[
  for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: 33, keyDown: down); e?.flags = .maskCommand; send(e) }
case "check": print("post access:", CGPreflightPostEventAccess())
default: break
}
