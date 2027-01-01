#if os(tvOS)
import UIKit
import XCTest
@testable import PiraticUI

/// A filter picked from a header's pill changes the cards under it, often more than once as
/// pages come in. Focus stays on that pill, not on the first one (History, «Вид» for «Тип»).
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
    wait(until: { self.focused is UICollectionViewCell })
    XCTAssertTrue(focused is UICollectionViewCell, "the page never took focus: \(String(describing: focused))")

    host.target = try XCTUnwrap(pill("type", in: page.view))
    host.setNeedsFocusUpdate()
    host.updateFocusIfNeeded()
    host.target = nil
    wait(until: { self.focusedPill == "type" })
    XCTAssertEqual(focusedPill, "type")
  }

  override func tearDown() async throws {
    window.isHidden = true
    window = nil
    host = nil
    page = nil
  }

  func testFocusStaysOnThePillWhenCardsLeaveTheList() {
    page.apply(sections: [section(cards: 3)], status: .content, animated: false)
    settle()
    XCTAssertEqual(focusedPill, "type")
  }

  func testFocusStaysOnThePillWhenTheListTurnsOutEmpty() {
    page.apply(sections: [section(cards: 0)], status: .message("Nothing"), animated: false)
    page.apply(sections: [section(cards: 0)],
               status: .unavailable(title: "Nothing", systemImage: "clock", message: "Nothing"), animated: false)
    settle()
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

  private func wait(until done: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: 5)
    while !done(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
  }

  /// Focus updates asked for under a layout pass come a turn later.
  private func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5)) }
}
#endif
