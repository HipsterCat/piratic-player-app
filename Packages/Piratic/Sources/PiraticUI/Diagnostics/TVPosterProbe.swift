#if os(tvOS) && DEBUG
//
//  TVPosterProbe.swift
//  PiraticUI
//
//  What a poster really draws, for the search fixture's tests: XCUITest sees the cell's frame,
//  and a cover too large inside it looks no different there. Read-only.
//

import TVUIKit
import UIKit

@MainActor
public enum TVPosterProbe {
  /// `id art lockup focused` of every poster on screen in `window`, a line each: the widths of the
  /// drawn art and of the lockup, which at rest leaves room around the art.
  public static func report(in window: UIWindow) -> String {
    var lines: [String] = []
    func walk(_ view: UIView) {
      guard let poster = view as? TVPosterView else { return view.subviews.forEach(walk) }
      guard poster.convert(poster.bounds, to: window).intersects(window.bounds) else { return }
      let (art, lockup) = (poster.imageView.bounds.width, poster.bounds.width)
      let cell = sequence(first: view, next: \.superview).lazy.compactMap { $0 as? UICollectionViewCell }.first
      lines.append("\(poster.accessibilityIdentifier ?? "?") \(Int(art.rounded())) \(Int(lockup.rounded())) "
        + (cell?.isFocused == true ? "1" : "0"))
    }
    walk(window)
    return lines.joined(separator: "\n")
  }
}
#endif
