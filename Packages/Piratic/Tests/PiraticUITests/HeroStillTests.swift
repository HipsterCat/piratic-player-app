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

  private func verdicts() -> HeroStillVerdicts { HeroStillVerdicts(file: nil) }

  func testCandidateIsMarkedUntilTheFileIsKnownToBeUnfit() throws {
    let verdicts = verdicts()
    let still = HeroStill(verdicts: verdicts)
    let candidate = try XCTUnwrap(still.candidate(wide))
    XCTAssertEqual(HeroStill.unmarked(candidate).url, wide)
    XCTAssertTrue(HeroStill.unmarked(candidate).isHero)

    verdicts.note(true, for: wide)
    XCTAssertNotNil(still.candidate(wide))
    verdicts.note(false, for: wide)
    XCTAssertTrue(still.isUnfit(wide))
    XCTAssertNil(still.candidate(wide))
    XCTAssertNotNil(still.candidate(URL(string: "https://m.staticpop.net/poster/item/wide/1.jpg")!))
  }

  func testVerdictExpires() {
    let verdicts = verdicts()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    verdicts.note(false, for: wide, now: now)
    XCTAssertEqual(verdicts.isFit(wide, now: now.addingTimeInterval(86_400)), false)
    XCTAssertNil(verdicts.isFit(wide, now: now.addingTimeInterval(Double(HeroStillVerdicts.days) * 86_400)))
  }

  func testVerdictRoundTrips() {
    for verdict in [HeroStillVerdicts.Verdict(isFit: true, day: 20_810), .init(isFit: false, day: 3)] {
      XCTAssertEqual(HeroStillVerdicts.Verdict(rawValue: verdict.rawValue), verdict)
    }
    XCTAssertNil(HeroStillVerdicts.Verdict(rawValue: "20810"))
  }

  func testOnlyBigReadableLinesAreLettering() {
    func line(_ text: String, _ width: CGFloat, _ height: CGFloat, confidence: Float = 1) -> HeroLettering.Line {
      .init(text: text, confidence: confidence, box: CGRect(x: 0.1, y: 0.1, width: width, height: height))
    }
    XCTAssertTrue(HeroLettering.isLettered([line("БЕДНЯКОВ", 0.4, 0.15)]))
    XCTAssertFalse(HeroLettering.isLettered([]))
    XCTAssertFalse(HeroLettering.isLettered([line("METROPOLE", 0.2, 0.03)]))
    XCTAssertFalse(HeroLettering.isLettered([line("MO", 0.2, 0.2)]))
    XCTAssertFalse(HeroLettering.isLettered([line("SWEAT", 0.2, 0.1, confidence: 0.1)]))
    // A singer's shirt (54703) and a small name over a busy photo (54799).
    XCTAssertFalse(HeroLettering.isLettered([line("Swl", 0.161, 0.142, confidence: 0.3)]))
    XCTAssertTrue(HeroLettering.isLettered([line("РОГОВ", 0.218, 0.103), line("В ГОРОДЕ", 0.217, 0.093, confidence: 0.3)]))
  }

  func testOtherSourcesAreLeftAlone() {
    let worker = URL(string: "https://w.test/img/backdrop/by/kinopub/50122?w=1920")!
    XCTAssertEqual(HeroStill(verdicts: verdicts()).candidate(worker), worker)
  }

  func testOnlyAHeroSizedRequestChecksTheFile() {
    let marked = HeroStill.marked(wide)
    func checks(_ request: ImageRequest) -> Bool {
      request.processors.contains { $0 is HeroStillProcessor }
    }
    let request = Artwork.request(marked, size: hero)
    XCTAssertTrue(request.processors.first is HeroStillProcessor)
    XCTAssertNil(request.url?.fragment)
    XCTAssertFalse(checks(Artwork.request(wide, size: hero)))
    XCTAssertFalse(checks(Artwork.request(marked, size: CGSize(width: 160, height: 90))))
  }

  func testThumbnailIsTurnedDownAndAFullStillIsNot() throws {
    let processor = HeroStillProcessor(wide: wide, verdicts: verdicts())
    XCTAssertNil(processor.process(try image(width: 620, height: 361)))
    // A big one is let through on its verdict. Reading it here would load Vision's model:
    // most of a minute on a busy machine.
    let known = verdicts()
    known.note(true, for: wide)
    XCTAssertNotNil(HeroStillProcessor(wide: wide, verdicts: known).process(try image(width: 1280, height: 720)))
  }

  func testLetteredStillIsTurnedDown() throws {
    let verdicts = verdicts()
    let processor = HeroStillProcessor(wide: wide, verdicts: verdicts, judge: { _ in false })
    XCTAssertNil(processor.process(try image(width: 1280, height: 720)))
    XCTAssertEqual(verdicts.isFit(wide), false)
  }

  func testSlowVerdictLetsThePictureThroughAndLeavesItUp() throws {
    let verdicts = verdicts()
    let judged = expectation(description: "judged")
    let release = DispatchSemaphore(value: 0)
    let processor = HeroStillProcessor(wide: wide, verdicts: verdicts, judge: { _ in
      release.wait()
      defer { judged.fulfill() }
      return false
    }, patience: .milliseconds(50))
    XCTAssertNotNil(processor.process(try image(width: 1280, height: 720)))
    release.signal()
    wait(for: [judged], timeout: 5)
    XCTAssertFalse(HeroStill(verdicts: verdicts).isUnfit(wide))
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
