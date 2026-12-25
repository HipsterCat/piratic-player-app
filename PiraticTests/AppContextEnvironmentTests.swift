import SwiftUI
import XCTest
@testable import Piratic

final class AppContextEnvironmentTests: XCTestCase {

  /// SwiftUI's async renderer reads and writes the environment on its own thread. The
  /// default used to insist on the main one and stopped the app (Apple TV, 2026-12-25).
  func testAppContextIsReadAndWrittenOffTheMainThread() {
    let done = expectation(description: "read off the main thread")
    Thread.detachNewThread {
      XCTAssertFalse(Thread.isMainThread)
      var values = EnvironmentValues()
      let context = values.appContext
      values[keyPath: \.appContext] = context
      _ = values[keyPath: \.appContext]
      done.fulfill()
    }
    wait(for: [done], timeout: 5)
  }
}
