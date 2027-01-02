#if DEBUG
import XCTest
@testable import PiraticUI

final class FaultWitnessTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_000)

  private func fault(_ text: String, at seconds: TimeInterval) -> FaultWitness.Fault {
    FaultWitness.Fault(date: start.addingTimeInterval(seconds), text: text)
  }

  func testLinesOfOneMomentAreOneBurst() {
    let bursts = FaultWitness.bursts([
      fault("glassEffect() tried", at: 0),
      fault("Invalid rect {{0, 0}}", at: 0.01),
      fault("glassEffect() tried", at: 0.02),
      fault("Invalid rect {{0, 62}}", at: 0.03),
      fault("glassEffect() tried", at: 2),
    ])
    XCTAssertEqual(bursts.map(\.count), [2, 2, 1])
  }

  func testReportNamesThePagesBeforeAndTheReadingsBeside() {
    let report = FaultWitness.report(
      [fault("onScrollVisibility action tried", at: 10)],
      places: [.init(date: start, text: "tab home"),
               .init(date: start.addingTimeInterval(9.9), text: "left Route.item"),
               .init(date: start.addingTimeInterval(12), text: "later")],
      readings: [.init(date: start.addingTimeInterval(5), text: "old"),
                 .init(date: start.addingTimeInterval(10.01), text: "Card.swift:1 left the view")])
    XCTAssertEqual(report, """
    1 × onScrollVisibility action tried at \(FaultWitness.clock(start.addingTimeInterval(10)))
      0.10 s before: left Route.item
      10.00 s before: tab home
      same moment: Card.swift:1 left the view
    """)
  }
}
#endif
