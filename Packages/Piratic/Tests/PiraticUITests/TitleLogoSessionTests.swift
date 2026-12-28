//
//  TitleLogoSessionTests.swift
//
//  Shared title-logo state: empty while metadata is pending, logo when the image
//  is ready, text only after a confirmed miss — never text then logo.
//

import Combine
import XCTest
import PiraticMetadata
@testable import PiraticUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
final class TitleLogoSessionTests: XCTestCase {

  private let url = URL(string: "https://example.com/logo.png")!

  func testPendingStaysEmptyThroughTimeout() {
    let session = TitleLogoSession(images: MockTitleLogoImages(hang: true))
    session.setResolution(.pending)
    XCTAssertEqual(session.mark, .empty)
    session.handleTimeout()
    XCTAssertEqual(session.mark, .empty,
                   "a pending lookup must not flash the lettered title")
  }

  func testWhenReadyStartsWithTheNameBeforeTheFirstAppearance() {
    let session = TitleLogoSession(policy: .whenReady, start: .url(url),
                                   images: MockTitleLogoImages(hang: true))
    XCTAssertEqual(session.mark, .text)
    session.setResolution(.url(url))
    session.handleLoaded(TitleLogoImageLoad(image: MockTitleLogoImages.pixel, deliveredLanguage: nil), elapsed: 1)
    XCTAssertEqual(session.mark, .logo)
  }

  /// The title page on a slow line: the name after a moment, the logo once it is in.
  func testANameThatIsDueStandsUntilTheLogoComes() {
    let session = TitleLogoSession(images: MockTitleLogoImages(hang: true))
    session.setResolution(.pending)
    session.handleNameDue()
    XCTAssertEqual(session.mark, .text)
    session.setResolution(.url(url))
    XCTAssertEqual(session.mark, .text, "the name does not leave while the logo loads")
    session.handleLoaded(TitleLogoImageLoad(image: MockTitleLogoImages.pixel, deliveredLanguage: nil), elapsed: 3)
    XCTAssertEqual(session.mark, .logo)
  }

  func testPendingThenURLThenLogoNeverShowsText() {
    let images = MockTitleLogoImages(hang: true)
    let session = TitleLogoSession(images: images)
    session.setResolution(.pending)
    XCTAssertEqual(session.mark, .empty)
    session.setResolution(.url(url))
    XCTAssertEqual(session.mark, .empty,
                   "URL arrived; the image is still in flight")
    session.handleLoaded(
      TitleLogoImageLoad(image: MockTitleLogoImages.pixel, deliveredLanguage: nil),
      elapsed: 0.4
    )
    XCTAssertEqual(session.mark, .logo)
  }

  func testMissingIsTextImmediately() {
    let session = TitleLogoSession(images: MockTitleLogoImages(hang: true))
    session.setResolution(.pending)
    session.setResolution(.missing)
    XCTAssertEqual(session.mark, .text)
  }

  func testCachedURLIsLogoOnTheSameCall() {
    let images = MockTitleLogoImages(hang: true)
    images.cached = MockTitleLogoImages.pixel
    let session = TitleLogoSession(images: images)
    session.setResolution(.url(url))
    XCTAssertEqual(session.mark, .logo)
  }

  /// Each announcement updates the whole page on the spot.
  func testACachedLogoIsAnnouncedOnce() {
    let images = MockTitleLogoImages(hang: true)
    images.cached = MockTitleLogoImages.pixel
    let session = TitleLogoSession(images: images)
    var announced = 0
    let watch = session.objectWillChange.sink { announced += 1 }
    session.setResolution(.url(url))
    session.setResolution(.url(url))
    XCTAssertEqual(session.mark, .logo)
    XCTAssertNotNil(session.image)
    XCTAssertEqual(announced, 1)
    watch.cancel()
  }

  /// A slot built anew over a logo already decoded (an iPhone turned on a title page).
  func testASlotThatOpensOnADecodedLogoAnnouncesNothing() {
    let images = MockTitleLogoImages(hang: true)
    images.cached = MockTitleLogoImages.pixel
    let session = TitleLogoSession(start: .url(url), images: images)
    XCTAssertEqual(session.mark, .logo)
    XCTAssertNotNil(session.image)
    var announced = 0
    let watch = session.objectWillChange.sink { announced += 1 }
    session.setResolution(.url(url))
    XCTAssertEqual(announced, 0)
    watch.cancel()
  }

  /// With nothing decoded the slot starts empty, and `setResolution` loads as before.
  func testASlotThatOpensWithoutTheLogoStillLoadsIt() async throws {
    let images = MockTitleLogoImages(hang: false)
    let session = TitleLogoSession(start: .url(url), images: images)
    XCTAssertEqual(session.mark, .empty)
    session.setResolution(.url(url))
    for _ in 0..<500 where session.mark != .logo { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(session.mark, .logo)
  }

  func testImageTimeoutShowsTextThenWhenResolvedStillAdoptsLateLogo() {
    let session = TitleLogoSession(images: MockTitleLogoImages(hang: true))
    session.setResolution(.url(url))
    XCTAssertEqual(session.mark, .empty)
    session.handleTimeout()
    XCTAssertEqual(session.mark, .text)
    session.handleLoaded(
      TitleLogoImageLoad(image: MockTitleLogoImages.pixel, deliveredLanguage: nil),
      elapsed: TitleLogoPresentationPolicy.missTimeout + 0.2
    )
    XCTAssertEqual(session.mark, .logo,
                   "whenResolved: worker answer after the miss timer still paints")
  }

  func testFailedImageIsText() {
    let session = TitleLogoSession(images: MockTitleLogoImages(hang: true))
    session.setResolution(.url(url))
    session.handleFailed()
    XCTAssertEqual(session.mark, .text)
  }

  /// A slow line: the download times out, the name stands in, and the logo is asked for again.
  func testABrokenOffLogoIsAskedForAgain() async throws {
    let images = MockTitleLogoImages(hang: false)
    images.failures = [URLError(.timedOut), URLError(.networkConnectionLost)]
    let session = TitleLogoSession(images: images, retryDelays: [0.01, 0.01, 0.01])
    var marks: [TitleLogoMark] = []
    session.onChange = { [unowned session] in marks.append(session.mark) }
    session.setResolution(.url(url))
    for _ in 0..<500 where session.mark != .logo { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(session.mark, .logo)
    XCTAssertTrue(marks.contains(.text), "the name while the logo is not here")
    XCTAssertEqual(images.asked, 3)
  }

  func testAMissingLogoIsNotAskedForAgain() async throws {
    let images = MockTitleLogoImages(hang: false)
    images.failures = [URLError(.fileDoesNotExist)]
    let session = TitleLogoSession(images: images, retryDelays: [0.01])
    session.setResolution(.url(url))
    for _ in 0..<500 where session.mark != .text { try await Task.sleep(for: .milliseconds(10)) }
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(session.mark, .text)
    XCTAssertEqual(images.asked, 1)
  }

  func testANewTitleIsNotAContinuation() {
    XCTAssertTrue(TitleLogoSession.isContinuation(from: .pending, to: .url(url)))
    XCTAssertTrue(TitleLogoSession.isContinuation(from: .pending, to: .missing))
    XCTAssertFalse(TitleLogoSession.isContinuation(from: .url(url), to: .pending),
                   "a reused cell with a new title must reset")
    let other = URL(string: "https://example.com/other.png")!
    XCTAssertFalse(TitleLogoSession.isContinuation(from: .url(url), to: .url(other)))
  }

  func testResetReturnsToEmptyPending() {
    let session = TitleLogoSession(images: MockTitleLogoImages(hang: true))
    session.setResolution(.missing)
    XCTAssertEqual(session.mark, .text)
    session.reset()
    XCTAssertEqual(session.mark, .empty)
  }
}

final class MockTitleLogoImages: TitleLogoImageLoading, @unchecked Sendable {
  var cached: TitleLogoImage?
  var hang: Bool
  /// What the first asks end in, one each.
  var failures: [URLError] = []
  private(set) var asked = 0

  init(hang: Bool) {
    self.hang = hang
  }

  func cachedImage(for url: URL) -> TitleLogoImage? { cached }

  func deliveredLanguage(for url: URL) -> WorkerArtworkLanguageTag? {
    WorkerArtworkLanguageTag.parseStampedURL(url)
  }

  func load(for url: URL) async throws -> TitleLogoImageLoad {
    if hang {
      try await Task.sleep(nanoseconds: 60_000_000_000)
    }
    asked += 1
    if !failures.isEmpty { throw failures.removeFirst() }
    return TitleLogoImageLoad(image: Self.pixel, deliveredLanguage: deliveredLanguage(for: url))
  }

  static var pixel: TitleLogoImage {
#if os(macOS)
    NSImage(size: NSSize(width: 2, height: 2))
#else
    UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { ctx in
      UIColor.white.setFill()
      ctx.fill(CGRect(origin: .zero, size: CGSize(width: 2, height: 2)))
    }
#endif
  }
}
