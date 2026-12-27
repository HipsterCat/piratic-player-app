#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import PiraticUI

/// Draws every composed preview in a window nobody sees and checks that something came out.
/// With `PIRATIC_PREVIEW_SHOTS=<folder>` it also keeps the pictures, light and dark:
///
///     PIRATIC_PREVIEW_SHOTS=/tmp/shots swift test --package-path Packages/Piratic --filter PreviewCatalogTests
@MainActor
final class PreviewCatalogTests: XCTestCase {
  func testEveryPreviewDraws() async throws {
    let folder = ProcessInfo.processInfo.environment["PIRATIC_PREVIEW_SHOTS"].map { URL(filePath: $0) }
    if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    for entry in PreviewCatalog.entries {
      for look in [NSAppearance.Name.aqua, .darkAqua] {
        let name = "\(entry.name)-\(look == .aqua ? "light" : "dark")"
        let bitmap = try await draw(entry, look: look)
        XCTAssertGreaterThan(distinctColors(in: bitmap), 8, "\(name) came out blank")
        if let folder {
          try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name).png"))
        }
      }
    }
  }

  func testNamesAreUnique() {
    let names = PreviewCatalog.entries.map(\.name)
    XCTAssertEqual(Set(names).count, names.count)
    let ids = PreviewSample.titles.map(\.id)
    XCTAssertEqual(Set(ids).count, ids.count)
  }

  /// The sample must not go to the network: a preview then depends on a server.
  func testSamplePicturesAreFilesThatExist() throws {
    let cards = PreviewSample.posters + PreviewSample.continueWatching + PreviewSample.episodes
    for card in cards {
      let ladder = card.artworkLadder
      XCTAssertFalse(ladder.isEmpty, card.title)
      for url in ladder {
        XCTAssertTrue(url.isFileURL, "\(card.title): \(url)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "\(card.title): \(url)")
      }
    }
  }

  private func draw(_ entry: PreviewCatalog.Entry, look: NSAppearance.Name) async throws -> NSBitmapImageRep {
    let frame = NSRect(origin: .zero, size: entry.size)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: look)
    let host = NSHostingView(rootView: entry.view
      .frame(width: entry.size.width, height: entry.size.height, alignment: .top)
      .background(Color.Piratic.background))
    host.sizingOptions = []
    host.frame = frame
    window.contentView = host
    defer { window.contentView = nil; window.close() }
    host.layoutSubtreeIfNeeded()
    // The pictures load off the main thread and fade in over a quarter of a second.
    try await Task.sleep(for: .seconds(1))
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    return bitmap
  }

  private func distinctColors(in bitmap: NSBitmapImageRep) -> Int {
    var seen = Set<[Int]>()
    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 5) {
      for x in stride(from: 0, to: bitmap.pixelsWide, by: 5) {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        seen.insert([color.redComponent, color.greenComponent, color.blueComponent].map { Int($0 * 32) })
        if seen.count > 8 { return seen.count }
      }
    }
    return seen.count
  }
}
#endif
