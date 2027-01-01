// win <pid>: "x y w h" of that process's largest on-screen window.
import CoreGraphics
import Foundation
let pid = Int(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
var best = CGRect.zero
for w in list where (w[kCGWindowOwnerPID as String] as? Int) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
  if let b = w[kCGWindowBounds as String] as? [String: CGFloat] {
    let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
    if r.width * r.height > best.width * best.height { best = r }
  }
}
print(Int(best.minX), Int(best.minY), Int(best.width), Int(best.height))
