import CoreGraphics
import Nuke
import XCTest
@testable import PiraticUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
final class HeroStillTests: XCTestCase {
  private let wide = URL(string: "https://m.staticpop.net/poster/item/wide/50122.jpg")!
  private let hero = CGSize(width: 1194, height: 672)

  private func store() -> HeroStill {
    HeroStill(memo: ArtworkStampMemo(file: nil, queueLabel: "test", key: { $0.path }))
  }

  func testCandidateIsMarkedUntilTheFileIsKnownToBeSmall() throws {
    let still = store()
    let candidate = try XCTUnwrap(still.candidate(wide))
    XCTAssertNotEqual(candidate, wide)
    XCTAssertEqual(HeroStill.unmarked(candidate).url, wide)
    XCTAssertTrue(HeroStill.unmarked(candidate).isHero)

    still.noteTooSmall(wide)
    XCTAssertTrue(still.isTooSmall(wide))
    XCTAssertNil(still.candidate(wide))
    XCTAssertNotNil(still.candidate(URL(string: "https://m.staticpop.net/poster/item/wide/1.jpg")!))
  }

  func testVerdictExpires() {
    let still = store()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    still.noteTooSmall(wide, now: now)
    XCTAssertTrue(still.isTooSmall(wide, now: now.addingTimeInterval(86_400)))
    XCTAssertFalse(still.isTooSmall(wide, now: now.addingTimeInterval(Double(HeroStill.verdictDays) * 86_400)))
  }

  func testOtherSourcesAreLeftAlone() {
    let worker = URL(string: "https://w.test/img/backdrop/by/kinopub/50122?w=1920")!
    XCTAssertEqual(store().candidate(worker), worker)
  }

  func testOnlyAHeroSizedRequestChecksTheFile() {
    let marked = HeroStill.marked(wide)
    func checks(_ request: ImageRequest) -> Bool {
      request.processors.contains { $0 is HeroStillSizeProcessor }
    }
    let request = Artwork.request(marked, size: hero)
    XCTAssertTrue(request.processors.first is HeroStillSizeProcessor)
    XCTAssertNil(request.url?.fragment)
    XCTAssertFalse(checks(Artwork.request(wide, size: hero)))
    XCTAssertFalse(checks(Artwork.request(marked, size: CGSize(width: 160, height: 90))))
  }

  func testThumbnailIsTurnedDownAndAFullStillIsNot() throws {
    let processor = HeroStillSizeProcessor()
    XCTAssertNil(processor.process(try image(width: 620, height: 361)))
    XCTAssertNotNil(processor.process(try image(width: 1280, height: 720)))
  }

  private func image(width: Int, height: Int) throws -> PlatformImage {
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let bitmap = try XCTUnwrap(context.makeImage())
#if os(macOS)
    return NSImage(cgImage: bitmap, size: CGSize(width: width, height: height))
#else
    return UIImage(cgImage: bitmap)
#endif
  }
}
