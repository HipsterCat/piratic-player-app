//
//  TVCoverStaysTests.swift
//  PiraticTests
//
//  A cover on show stays until the same title's next one is decoded. The Library's first grid is
//  laid out on an estimate; the measurement that follows asked for every cover at another size,
//  and the plate came up over covers already there (Sasha, 2026-12-26).
//

#if os(tvOS)
import PiraticMedia
import TVUIKit
import UIKit
import XCTest
@testable import PiraticUI

@MainActor
final class TVCoverStaysTests: XCTestCase {

  private var window: UIWindow!
  private var folder: URL!

  override func setUp() async throws {
    try await super.setUp()
    window = try XCTUnwrap(TestWindow.make())
    window.isHidden = false
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    TVPageCellMetrics.cancelPendingMeasurement()
    window.isHidden = true
    window = nil
    try FileManager.default.removeItem(at: folder)
    try await super.tearDown()
  }

  // MARK: The page's cover

  func testTheCoverStaysWhenTheCellGetsAnotherSize() async throws {
    let cell = try await posterWithCover(.red, estimate(256))
    let shown = record(cell)
    let wider = estimate(400)
    let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
    attributes.size = wider.itemSize
    cell.apply(attributes)
    try await settle()
    XCTAssertFalse(shown.pictures.isEmpty, "the lockup takes its focus envelope from the image")
    XCTAssertEqual(shown.plates, 0)
    XCTAssertEqual(cell.posterView.contentSize, wider.posterContentSize)
    XCTAssertGreaterThan(cell.posterView.imageView.focusedFrameGuide.layoutFrame.width,
                         cell.posterView.contentView.frame.width, "the cover still has room to grow")
  }

  func testTheCoverStaysWhenItsCardIsConfiguredAgain() async throws {
    let recipe = estimate(256)
    let cell = try await posterWithCover(.red, recipe)
    let shown = record(cell)
    let url = try XCTUnwrap(lastCover)
    // Memory lets go of it, as it does between two visits.
    Artwork.pipeline.cache.removeAll(caches: [.memory])
    cell.configure(card: MediaCard(id: 1, posterURL: url, title: "A", unwatchedEpisodes: 3), recipe: recipe, caption: .always)
    try await settle()
    XCTAssertEqual(shown.plates, 0)
    XCTAssertEqual(shown.pictures.count, 0, "nothing about the cover changed: nothing to load")
  }

  func testTheCoverStaysUntilTheNewAddressAnswers() async throws {
    let recipe = estimate(256)
    let cell = try await posterWithCover(.red, recipe)
    let shown = record(cell)
    cell.configure(card: MediaCard(id: 1, posterURL: try cover(.blue), title: "A"), recipe: recipe, caption: .always)
    try await until { colour(cell.posterView.image) == .blue }
    XCTAssertEqual(shown.plates, 0)
  }

  func testTheCoverStaysWhenTheNewOneFails() async throws {
    let recipe = estimate(256)
    let cell = try await posterWithCover(.red, recipe)
    let shown = record(cell)
    let missing = folder.appendingPathComponent("missing.png").absoluteString
    cell.configure(card: MediaCard(id: 1, posterURL: missing, title: "A"), recipe: recipe, caption: .always)
    try await settle()
    XCTAssertEqual(shown.plates, 0)
    XCTAssertEqual(colour(cell.posterView.image), .red)
  }

  /// A cell that goes to another title shows that title's plate, through the reuse pool or not.
  func testAnotherTitleNeverShowsThePreviousCover() async throws {
    let recipe = estimate(256)
    for reuses in [true, false] {
      let cell = try await posterWithCover(.red, recipe)
      if reuses { cell.prepareForReuse() }
      let missing = folder.appendingPathComponent("missing.png").absoluteString
      cell.configure(card: MediaCard(id: 2, posterURL: missing, title: "B"), recipe: recipe, caption: .always)
      try await settle()
      XCTAssertNotNil(cell.posterView.image)
      XCTAssertNil(colour(cell.posterView.image), "reuses=\(reuses)")
      cell.removeFromSuperview()
    }
  }

  /// The worker has a new picture under the same address: it is loaded, over the old one.
  func testAPictureChangedBehindItsAddressIsLoadedAgain() async throws {
    let recipe = estimate(256)
    let cell = try await posterWithCover(.red, recipe)
    let shown = record(cell)
    cell.coverMayHaveChanged()
    cell.configure(card: MediaCard(id: 1, posterURL: try XCTUnwrap(lastCover), title: "A"), recipe: recipe, caption: .always)
    try await until { !shown.pictures.isEmpty }
    XCTAssertEqual(shown.plates, 0)
  }

  /// The shelves' cover, outside the pages.
  func testAShelfsCoverStaysWhenTheNewOneFails() async throws {
    let cell = TVUIKitPosterCell(frame: CGRect(x: 100, y: 100, width: 260, height: 420))
    window.addSubview(cell)
    let size = CGSize(width: 260, height: 390)
    let lockup = try XCTUnwrap(cell.contentView.subviews.compactMap { $0 as? TVPosterView }.first)
    cell.configure(card: MediaCard(id: 1, posterURL: try cover(.red), title: "A"), size: size)
    try await until { colour(lockup.image) == .red }
    let missing = folder.appendingPathComponent("missing.png").absoluteString
    cell.configure(card: MediaCard(id: 1, posterURL: missing, title: "A"), size: size)
    XCTAssertEqual(colour(lockup.image), .red)
    try await settle()
    XCTAssertEqual(colour(lockup.image), .red)
    cell.configure(card: MediaCard(id: 2, posterURL: missing, title: "B"), size: size)
    XCTAssertNil(lockup.image, "another title's plate")
  }

  // MARK: The recipe

  /// A cell still as wide as the estimate asks for the recipe after the measurement: it gets the
  /// measured one, not one for an art as wide as its whole envelope.
  func testAnEstimatesWidthFindsTheMeasuredRecipe() async throws {
    let width: CGFloat = 371
    let estimate = estimate(width)
    // One width waits to be measured at a time, and the app under the tests asks for its own:
    // ask again, no oftener than the wait itself.
    for _ in 0..<10 where !TVPageCellMetrics.isMeasured(kind: .poster, artWidth: width, caption: .always) {
      _ = self.estimate(width)
      try await Task.sleep(for: .milliseconds(600))
    }
    XCTAssertTrue(TVPageCellMetrics.isMeasured(kind: .poster, artWidth: width, caption: .always))
    let found = TVPageCellMetrics.recipe(kind: .poster, itemWidth: estimate.itemSize.width, caption: .always)
    XCTAssertEqual(found.artSize.width, width, accuracy: 2.5)
  }

  // MARK: The still

  /// A still standing on its fallback, configured again by a fresh answer.
  func testAStillOnItsFallbackStaysWhenConfiguredAgain() async throws {
    let missing = folder.appendingPathComponent("missing.png")
    let fallback = URL(string: try cover(.red))
    func item(detail: String) -> TVUIKitMediaItem {
      TVUIKitMediaItem(id: 1, imageURL: missing, caption: "A", detail: detail, fallbackImageURL: fallback)
    }
    let cell = TVUIKitMediaItemCell(frame: CGRect(x: 40, y: 40, width: 400, height: 225))
    window.addSubview(cell)
    cell.configure(item(detail: "S1 E1"))
    func picture() -> UIImage? { (cell.contentConfiguration as? TVMediaItemContentConfiguration)?.image }
    try await until { colour(picture()) == .red }
    cell.configure(item(detail: "S1 E2"))
    cell.updateConfiguration(using: cell.configurationState)
    XCTAssertEqual(colour(picture()), .red)
  }

  /// An announced episode has no still: the series' picture stands in, whether the tile is
  /// built with it or hears of it later, and stays when the tile is configured again.
  func testAnEpisodeWithoutAStillShowsTheSeriesPicture() async throws {
    let series = URL(string: try cover(.red))
    func item(_ backdrop: URL?, caption: String = "3 серия") -> TVUIKitMediaItem {
      .episodeRail(id: 1, uniqueStill: nil, kinopubStill: nil, backdrop: backdrop, caption: caption,
                   status: .upcoming("Позже"), timeLabel: nil, focusGlyph: .follow)
    }
    for hearsLater in [false, true] {
      let cell = TVUIKitMediaItemCell(frame: CGRect(x: 40, y: 40, width: 400, height: 225))
      window.addSubview(cell)
      func picture() -> UIImage? { (cell.contentConfiguration as? TVMediaItemContentConfiguration)?.image }
      if hearsLater { cell.configure(item(nil)) }
      cell.configure(item(series))
      try await until { colour(picture()) == .red }
      cell.configure(item(series, caption: "3. Название"))
      cell.updateConfiguration(using: cell.configurationState)
      XCTAssertEqual(colour(picture()), .red, "hearsLater=\(hearsLater)")
      cell.removeFromSuperview()
    }
  }

  // MARK: Helpers

  private var lastCover: String?

  private func estimate(_ artWidth: CGFloat) -> TVPageCellRecipe {
    TVPageCellMetrics.recipe(kind: .poster, artWidth: artWidth, caption: .always)
  }

  private func posterWithCover(_ colour: UIColor, _ recipe: TVPageCellRecipe) async throws -> TVPageLockupPosterCell {
    let cell = TVPageLockupPosterCell(frame: CGRect(origin: CGPoint(x: 100, y: 100), size: recipe.itemSize))
    window.addSubview(cell)
    cell.configure(card: MediaCard(id: 1, posterURL: try cover(colour), title: "A"), recipe: recipe, caption: .always)
    try await until { self.colour(cell.posterView.image) == colour }
    return cell
  }

  private func cover(_ colour: UIColor) throws -> String {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let data = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 1500), format: format).pngData {
      colour.setFill()
      $0.fill(CGRect(x: 0, y: 0, width: 1000, height: 1500))
    }
    let file = folder.appendingPathComponent("\(UUID().uuidString).png")
    try data.write(to: file)
    lastCover = file.absoluteString
    return file.absoluteString
  }

  private final class Shown { var pictures: [UIImage?] = []; var plates = 0 }

  /// Everything the lockup is given from here on.
  private func record(_ cell: TVPageLockupPosterCell) -> Shown {
    let shown = Shown()
    let before = cell.posterView.didShow
    cell.posterView.didShow = { [weak self] image in
      before?(image)
      shown.pictures.append(image)
      if self?.colour(image) == nil { shown.plates += 1 }
    }
    return shown
  }

  /// Red or blue for a cover of these tests, nil for a plate and for nothing.
  private func colour(_ image: UIImage?) -> UIColor? {
    guard let cgImage = image?.cgImage else { return nil }
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    context?.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    if pixel[0] > 180, pixel[2] < 90 { return .red }
    if pixel[2] > 180, pixel[0] < 90 { return .blue }
    return nil
  }

  private func settle() async throws { try await Task.sleep(for: .milliseconds(700)) }

  private func until(_ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(5)
    while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertTrue(condition())
  }
}
#endif
