import XCTest
@testable import PiraticKit

final class DownloadConcurrencyGateTests: XCTestCase {
  func testStartsAtMaximum() {
    XCTAssertEqual(DownloadConcurrencyGate().limit, 2)
    XCTAssertEqual(DownloadConcurrencyGate(maximum: 0).limit, 1)
  }

  /// Each 429 halves the limit, rounding up, and never goes below one.
  func testPenaltyHalvesDownToOne() {
    var gate = DownloadConcurrencyGate(maximum: 4)
    gate.penalize()
    XCTAssertEqual(gate.limit, 2)
    gate.penalize()
    XCTAssertEqual(gate.limit, 1)
    gate.penalize()
    XCTAssertEqual(gate.limit, 1)
  }

  /// Back one step per quiet window, up to the maximum and no further.
  func testRecoversOneStepPerQuietWindow() {
    let start = Date(timeIntervalSince1970: 1_000)
    var gate = DownloadConcurrencyGate(maximum: 3, recoverAfter: 120)
    gate.penalize(now: start)
    gate.penalize(now: start)
    XCTAssertEqual(gate.limit, 1)
    XCTAssertFalse(gate.recover(now: start.addingTimeInterval(60)))
    XCTAssertTrue(gate.recover(now: start.addingTimeInterval(120)))
    XCTAssertEqual(gate.limit, 2)
    XCTAssertFalse(gate.recover(now: start.addingTimeInterval(200)))
    XCTAssertTrue(gate.recover(now: start.addingTimeInterval(240)))
    XCTAssertEqual(gate.limit, 3)
    XCTAssertFalse(gate.recover(now: start.addingTimeInterval(10_000)))
    XCTAssertEqual(gate.limit, 3)
  }

  /// A new 429 restarts the quiet window.
  func testPenaltyRestartsTheWindow() {
    let start = Date(timeIntervalSince1970: 1_000)
    var gate = DownloadConcurrencyGate(maximum: 2, recoverAfter: 120)
    gate.penalize(now: start)
    gate.penalize(now: start.addingTimeInterval(100))
    XCTAssertFalse(gate.recover(now: start.addingTimeInterval(150)))
    XCTAssertTrue(gate.recover(now: start.addingTimeInterval(220)))
  }
}
