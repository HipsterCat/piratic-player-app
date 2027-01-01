import XCTest
@testable import PiraticKit

final class DownloadTimeEstimateTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_000_000)

  private func run(_ estimate: inout DownloadTimeEstimate, from: Int, to: Int, _ done: (Double) -> Double) {
    for second in from...to { estimate.update(done: done(Double(second)), at: start.addingTimeInterval(Double(second))) }
  }

  func testSaysNothingUntilThereIsSomethingToGoBy() {
    var estimate = DownloadTimeEstimate()
    run(&estimate, from: 0, to: 7) { $0 / 100 }
    XCTAssertNil(estimate.remaining)
    run(&estimate, from: 8, to: 10) { $0 / 100 }
    XCTAssertEqual(try XCTUnwrap(estimate.remaining), 90, accuracy: 1)
  }

  /// Ten seconds of next to nothing, then a percent a second: not hours half a minute later.
  func testASlowStartDoesNotLinger() throws {
    var estimate = DownloadTimeEstimate()
    let done = { (t: Double) in t < 10 ? t * 0.00001 : (t - 10) / 100 }
    run(&estimate, from: 0, to: 60, done)
    XCTAssertEqual(try XCTUnwrap(estimate.remaining), 50, accuracy: 2)
  }

  func testStandingStillAndStartingOverForgetTheSpeed() {
    var estimate = DownloadTimeEstimate()
    run(&estimate, from: 0, to: 20) { $0 / 100 }
    XCTAssertNotNil(estimate.remaining)
    run(&estimate, from: 21, to: 65) { _ in 0.2 }
    XCTAssertNil(estimate.remaining)
    run(&estimate, from: 66, to: 80) { 0.2 + ($0 - 65) / 100 }
    XCTAssertNotNil(estimate.remaining)
    estimate.update(done: 0, at: start.addingTimeInterval(81))
    XCTAssertNil(estimate.remaining)
  }
}
