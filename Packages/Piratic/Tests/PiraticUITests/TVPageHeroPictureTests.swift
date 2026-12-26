#if os(tvOS)
import UIKit
import XCTest
@testable import PiraticUI

/// The banner's picture on a page whose titles are known before its view is there: what
/// switching between the tab bar and the sidebar builds.
@MainActor
final class TVPageHeroPictureTests: XCTestCase {
  private var window: UIWindow!
  private var file: URL!

  override func setUp() async throws {
    file = FileManager.default.temporaryDirectory.appendingPathComponent("hero-\(UUID().uuidString).png")
    let picture = UIGraphicsImageRenderer(size: CGSize(width: 192, height: 108)).image { context in
      UIColor.systemRed.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 192, height: 108))
    }
    try XCTUnwrap(picture.pngData()).write(to: file)
  }

  override func tearDown() async throws {
    window = nil
    try? FileManager.default.removeItem(at: file)
  }

  private func find<View: UIView>(_ type: View.Type, in view: UIView) -> View? {
    if let match = view as? View { return match }
    return view.subviews.lazy.compactMap { self.find(type, in: $0) }.first
  }

  func testTheFirstTitleHasItsPictureWhenTheTitlesCameBeforeTheView() throws {
    let labels = TVPageHero.Labels(play: "Play", details: "Info", bookmark: "Bookmarks", next: "Next")
    let hero = TVPageHero(features: [
      TVPageFeature(card: MediaCard(id: 1, posterURL: "", title: "One"), backdrop: file),
      TVPageFeature(card: MediaCard(id: 2, posterURL: "", title: "Two"), backdrop: file)
    ], labels: labels)
    let page = TVPageCollectionViewController()
    page.apply(sections: [.hero(id: "hero", hero)], status: .content, animated: false)
    XCTAssertFalse(page.isViewLoaded, "the titles have to come first for this test to mean anything")

    window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    // On a light page only a picture (or a trailer) is dark behind the words.
    window.overrideUserInterfaceStyle = .light
    window.rootViewController = page
    window.isHidden = false
    window.layoutIfNeeded()

    let deadline = Date(timeIntervalSinceNow: 5)
    var backdrop: TVPageHeroBackdropView?
    repeat {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
      backdrop = find(TVPageHeroBackdropView.self, in: page.view)
    } while backdrop?.isDarkBehindWords != true && Date() < deadline
    XCTAssertFalse(try XCTUnwrap(backdrop).pageIsDark)
    XCTAssertTrue(try XCTUnwrap(backdrop).isDarkBehindWords, "the first title's picture never came")
  }
}
#endif
