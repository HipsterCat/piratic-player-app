import XCTest
@testable import PiraticUI

/// The notifications alert waits for the toast the same press put up (Sasha, 2026-12-25).
@MainActor
final class ToastPresenceTests: XCTestCase {
  private var cleared = false

  private func startWaiting(on presence: ToastPresence) -> Task<Void, Never> {
    Task {
      await presence.waitUntilClear(settle: .milliseconds(50))
      cleared = true
    }
  }

  func testReturnsWhenNothingIsUp() async {
    await startWaiting(on: ToastPresence()).value
    XCTAssertTrue(cleared)
  }

  func testWaitsForAToastShownRightAfterTheAsk() async throws {
    let presence = ToastPresence()
    let host = UUID()
    let waiting = startWaiting(on: presence)
    presence.show(host)
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertFalse(cleared)
    presence.hide(host)
    await waiting.value
    XCTAssertTrue(cleared)
  }

  func testWaitsForEveryHost() async throws {
    let presence = ToastPresence()
    let first = UUID(), second = UUID()
    presence.show(first)
    presence.show(second)
    let waiting = startWaiting(on: presence)
    try await Task.sleep(for: .milliseconds(150))
    presence.hide(first)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertFalse(cleared)
    presence.hide(second)
    await waiting.value
    XCTAssertTrue(cleared)
  }
}
