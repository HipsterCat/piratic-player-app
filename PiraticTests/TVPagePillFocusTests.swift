#if os(tvOS)
import UIKit
import XCTest
@testable import PiraticUI

/// A filter picked from a header's pill can leave the list under it empty. Focus stays on
/// that pill, not on the first one (History, «Вид» for «Тип»).
@MainActor
final class TVPagePillFocusTests: XCTestCase {
  private var window: UIWindow!
  private var host: FocusHost!
  private var page: TVPageCollectionViewController!

  /// Puts focus where the test wants it, then leaves it to the page.
  private final class FocusHost: UIViewController {
    var target: UIFocusEnvironment?
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
      target.map { [$0] } ?? children
    }
  }

  override func setUp() async throws {
    page = TVPageCollectionViewController(prefersFirstPosterFocus: true)
    page.apply(sections: [section(cards: 12)], status: .content, animated: false)
    host = FocusHost()
    host.addChild(page)
    host.view.addSubview(page.view)
    page.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    page.didMove(toParent: host)
    // Only a window in a scene gets focus.
    let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first
    window = UIWindow(windowScene: try XCTUnwrap(scene))
    window.rootViewController = host
    window.makeKeyAndVisible()
    try await wait(until: { self.focused is UICollectionViewCell })
    XCTAssertTrue(focused is UICollectionViewCell, "the page never took focus: \(String(describing: focused))")

    host.target = try XCTUnwrap(pill("type", in: page.view))
    host.setNeedsFocusUpdate()
    host.updateFocusIfNeeded()
    host.target = nil
    try await wait(until: { self.focusedPill == "type" })
    XCTAssertEqual(focusedPill, "type")
  }

  override func tearDown() async throws {
    window.isHidden = true
    window = nil
    host = nil
    page = nil
  }

  func testFocusStaysOnThePillWhenTheListTurnsOutEmpty() async throws {
    page.apply(sections: [section(cards: 0)], status: .message("Nothing"), animated: false)
    page.apply(sections: [section(cards: 0)],
               status: .unavailable(title: "Nothing", systemImage: "clock", message: "Nothing"), animated: false)
    try await settle()
    XCTAssertEqual(focusedPill, "type")
  }

  private func section(cards: Int) -> TVPageSection {
    .posters(id: "list", title: "List", flow: .grid, headerActions: [
      TVPageChip(id: "view", title: "View"), TVPageChip(id: "type", title: "Type")
    ], cards: (0..<cards).map { MediaCard(id: $0 + 1, posterURL: "", title: "Card \($0)") })
  }

  private var focused: UIView? { UIFocusSystem.focusSystem(for: window)?.focusedItem as? UIView }
  private var focusedPill: String? {
    focused?.accessibilityIdentifier.map { $0.replacingOccurrences(of: "piratic.chip.", with: "") }
  }

  private func pill(_ id: String, in view: UIView) -> UIView? {
    if view.accessibilityIdentifier == "piratic.chip.\(id)" { return view }
    return view.subviews.lazy.compactMap { self.pill(id, in: $0) }.first
  }

  /// Suspends, never spins the run loop: a nested run loop holds the main queue, and in a fresh
  /// process the first focus update waits there.
  private func wait(until done: () -> Bool) async throws {
    let deadline = Date(timeIntervalSinceNow: 5)
    while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
  }

  /// Focus updates asked for under a layout pass come a turn later.
  private func settle() async throws { try await Task.sleep(for: .milliseconds(500)) }
}
#endif
