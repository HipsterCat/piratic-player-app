import XCTest
@testable import PiraticMetadata

final class CrewTradeTests: XCTestCase {
  func testJobsFallIntoTrades() {
    let expected: [(String, CrewTrade)] = [
      ("Choreographer", .choreographer), ("Fight Choreographer", .fightDirector),
      ("Stunt Double", .stunts), ("Special Thanks", .thanks),
      ("First Assistant Director", .assistantDirector), ("Assistant Director of Photography", .assistantCamera),
      ("Assistant Art Director", .assistant), ("Supervising Art Director", .productionDesign),
      ("Second Assistant \"B\" Camera", .assistantCamera), ("Steadicam Operator", .cameraOperator),
      ("Second Unit Director", .director), ("Associate Producer", .producer),
      ("Visual Effects Producer", .producer), ("Visual Effects Editor", .visualEffects),
      ("Costume Design", .costumeDesign), ("Set Dresser", .setDecorator), ("Dresser", .costumer),
      ("Sound Re-Recording Mixer", .soundDesign), ("Music Supervisor", .musicEditor),
      ("Additional Editing", .editor), ("Casting Director", .casting), ("Receptionist", .crew)
    ]
    for (job, trade) in expected { XCTAssertEqual(CrewTrade(job: job), trade, job) }
  }
}
