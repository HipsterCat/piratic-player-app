//
//  WatchMarkOutboxTests.swift
//  PiraticTests
//
//  The marktime outbox keeps a position the server did not take and sends it later;
//  a newer position replaces an older one for the same item.
//

import XCTest
import KinoPubBackend
@testable import Piratic

final class WatchMarkOutboxTests: XCTestCase {
  private var fileURL: URL!

  override func setUp() {
    super.setUp()
    fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("watch-mark-outbox-\(UUID().uuidString).json")
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: fileURL)
    super.tearDown()
  }

  func testAFailedMarkIsKeptAndSentOnFlush() async {
    let service = RecordingActions()
    service.failing = true
    let outbox = WatchMarkOutbox(fileURL: fileURL)
    await outbox.send(id: 7, time: 120, video: 3, season: 1, using: service)
    let kept = await outbox.pendingMarks
    XCTAssertEqual(kept.map(\.time), [120])

    // A new outbox reads the file: the mark survives the app being killed.
    let relaunched = WatchMarkOutbox(fileURL: fileURL)
    service.failing = false
    // Past the first back-off (a minute).
    await relaunched.flush(using: service, now: Date().addingTimeInterval(120))
    let left = await relaunched.pendingMarks
    XCTAssertTrue(left.isEmpty)
    XCTAssertEqual(service.sent.last?.time, 120)
  }

  func testAFailedMarkBacksOffInsteadOfGoingOutAgainAtOnce() async {
    let service = RecordingActions()
    service.failing = true
    let start = Date()
    let outbox = WatchMarkOutbox(fileURL: fileURL, clock: { start })
    await outbox.send(id: 7, time: 120, video: 3, season: 1, using: service, now: start)
    // A newer position while backing off waits too, instead of starting over.
    await outbox.send(id: 7, time: 150, video: 3, season: 1, using: service, now: start.addingTimeInterval(5))
    XCTAssertEqual(service.sent.count, 1)
    await outbox.flush(using: service, now: start.addingTimeInterval(10))
    XCTAssertEqual(service.sent.count, 1, "within the back-off nothing is sent again")
    await outbox.flush(using: service, now: start.addingTimeInterval(61))
    XCTAssertEqual(service.sent.count, 2)
    XCTAssertEqual(WatchMarkOutbox.backoff(afterAttempts: 1), 60)
    XCTAssertEqual(WatchMarkOutbox.backoff(afterAttempts: 3), 240)
    XCTAssertEqual(WatchMarkOutbox.backoff(afterAttempts: 20), 6 * 3600)
  }

  func testANewerPositionReplacesTheOlderOne() async {
    let service = RecordingActions()
    service.failing = true
    let outbox = WatchMarkOutbox(fileURL: fileURL)
    await outbox.send(id: 7, time: 120, video: 3, season: 1, using: service)
    await outbox.send(id: 7, time: 150, video: 3, season: 1, using: service)
    await outbox.send(id: 7, time: 40, video: 4, season: 1, using: service)
    let kept = await outbox.pendingMarks
    XCTAssertEqual(Set(kept.map(\.time)), [150, 40])
  }

  func testAFinishedMarkReplacesPendingProgressAndIsRetried() async {
    let service = RecordingActions()
    service.failing = true
    let start = Date()
    let outbox = WatchMarkOutbox(fileURL: fileURL, clock: { start })
    await outbox.send(id: 7, time: 120, video: 3, season: 1, using: service, now: start)
    // End of play: full duration supersedes the 30 s tick for the same episode.
    await outbox.send(id: 7, time: 2400, video: 3, season: 1, using: service, now: start)
    let kept = await outbox.pendingMarks
    XCTAssertEqual(kept.map(\.time), [2400])
    XCTAssertEqual(kept.map(\.key), ["7:1:3"])

    service.failing = false
    await outbox.flush(using: service, now: start.addingTimeInterval(61))
    let left = await outbox.pendingMarks
    XCTAssertTrue(left.isEmpty)
    XCTAssertEqual(service.sent.filter { !$0.failed }.map(\.time), [2400])
  }

  func testANewerMarkDoesNotDropADifferentEpisode() async {
    let service = RecordingActions()
    service.failing = true
    let outbox = WatchMarkOutbox(fileURL: fileURL)
    await outbox.send(id: 7, time: 120, video: 3, season: 1, using: service)
    await outbox.send(id: 7, time: 2400, video: 4, season: 1, using: service)
    let kept = await outbox.pendingMarks
    XCTAssertEqual(Set(kept.map(\.time)), [120, 2400])
  }

  /// Back-off is for a dead path. When the path becomes `.satisfied` the queued
  /// mark goes out at once instead of waiting out the remaining minute.
  func testQueuedMarksFlushWhenThePathBecomesSatisfied() async {
    let service = RecordingActions()
    service.failing = true
    let start = Date()
    let outbox = WatchMarkOutbox(fileURL: fileURL, clock: { start })
    await outbox.send(id: 7, time: 120, video: 3, season: 1, using: service, now: start)
    XCTAssertEqual(service.sent.count, 1)
    await outbox.flush(using: service, now: start.addingTimeInterval(10))
    XCTAssertEqual(service.sent.count, 1, "within the back-off nothing is sent again")

    service.failing = false
    await outbox.handlePathBecameSatisfied(using: service, now: start.addingTimeInterval(10))
    let left = await outbox.pendingMarks
    XCTAssertTrue(left.isEmpty)
    XCTAssertEqual(service.sent.filter { !$0.failed }.map(\.time), [120])
  }

  func testPathRecoveryDoesNothingWhenTheOutboxIsEmpty() async {
    let service = RecordingActions()
    let outbox = WatchMarkOutbox(fileURL: fileURL)
    await outbox.handlePathBecameSatisfied(using: service)
    XCTAssertTrue(service.sent.isEmpty)
  }

  func testOldMarksAreDropped() async {
    let service = RecordingActions()
    service.failing = true
    let outbox = WatchMarkOutbox(fileURL: fileURL)
    let longAgo = Date().addingTimeInterval(-WatchMarkOutbox.maxAge - 60)
    await outbox.send(id: 7, time: 120, video: 3, season: 1, using: service, now: longAgo)
    service.failing = false
    await outbox.flush(using: service)
    let left = await outbox.pendingMarks
    XCTAssertTrue(left.isEmpty)
    XCTAssertFalse(service.sent.contains { $0.time == 120 && !$0.failed })
  }
}

private final class RecordingActions: UserActionsService, @unchecked Sendable {
  struct Sent { let id: Int; let time: Int; let failed: Bool }
  var failing = false
  var sent: [Sent] = []

  func markWatch(id: Int, time: Int, video: Int?, season: Int?) async throws {
    sent.append(Sent(id: id, time: time, failed: failing))
    if failing { throw URLError(.notConnectedToInternet) }
  }
  func toggleWatching(id: Int, video: Int?, season: Int?) async throws -> Int? { nil }
  func toggleWatchlist(id: Int) async throws {}
  func createBookmarkFolder(title: String) async throws -> Int { 0 }
  func renameBookmarkFolder(id: Int, title: String) async throws {}
  func removeBookmarkFolder(id: Int) async throws {}
  func fetchWatchMark(id: Int, video: Int?, season: Int?) async throws -> WatchData {
    throw URLError(.unsupportedURL)
  }
  func clearHistoryForItem(id: Int) async throws {}
  func clearHistoryForMedia(id: Int) async throws {}
  func clearHistoryForSeason(id: Int) async throws {}
  func vote(id: Int, like: Int) async throws -> VoteData { throw URLError(.unsupportedURL) }
}

/// Кинопаб's `toggle` with `status`, in both readings of it.
private actor WatchedStatusServer {
  let honoursStatus: Bool
  private(set) var status: Int
  private(set) var time = 2400
  private(set) var sent = 0

  init(honoursStatus: Bool, status: Int) {
    self.honoursStatus = honoursStatus
    self.status = status
  }

  func toggle(to wanted: Int?) -> Int {
    sent += 1
    status = honoursStatus && wanted != nil ? wanted! : 1 - status
    return status
  }

  func setTime(_ time: Int) { self.time = time }

  /// As JSON: `WatchData` is not Sendable, so it is decoded outside the actor.
  func marks() -> Data {
    let json = #"{"item":{"seasons":[{"id":1,"number":2,"status":0,"episodes":[{"id":5,"number":3,"title":"","time":\#(time),"status":\#(status)}]}]}}"#
    return Data(json.utf8)
  }
}

private struct WatchedStatusService: UserActionsService {
  let server: WatchedStatusServer
  private let rest = UserActionsServiceMock()

  init(server: WatchedStatusServer) { self.server = server }

  func markWatch(id: Int, time: Int, video: Int?, season: Int?) async throws { await server.setTime(time) }
  func toggleWatching(id: Int, video: Int?, season: Int?) async throws -> Int? { await server.toggle(to: nil) }
  func sendWatchedStatus(_ status: Int, id: Int, video: Int?, season: Int?) async throws -> Int? {
    await server.toggle(to: status)
  }
  func fetchWatchMark(id: Int, video: Int?, season: Int?) async throws -> WatchData {
    try JSONDecoder().decode(WatchData.self, from: await server.marks())
  }
  func toggleWatchlist(id: Int) async throws {}
  func createBookmarkFolder(title: String) async throws -> Int { 0 }
  func renameBookmarkFolder(id: Int, title: String) async throws {}
  func removeBookmarkFolder(id: Int) async throws {}
  func clearHistoryForItem(id: Int) async throws {}
  func clearHistoryForMedia(id: Int) async throws {}
  func clearHistoryForSeason(id: Int) async throws {}
  func vote(id: Int, like: Int) async throws -> VoteData { try await rest.vote(id: id, like: like) }
}

final class WatchedStatusCheckTests: XCTestCase {
  func testTellsSettingFromFlippingAndLeavesTheEpisodeAsItWas() async throws {
    for honours in [true, false] {
      let server = WatchedStatusServer(honoursStatus: honours, status: 1)
      let ran = try await WatchedStatusCheck(service: WatchedStatusService(server: server)).run(id: 1, season: 2, video: 3)
      let result = try XCTUnwrap(ran)
      XCTAssertEqual(result.setsMark, honours)
      XCTAssertTrue(result.isAsBefore)
      let status = await server.status
      XCTAssertEqual(status, 1)
    }
  }

  func testAnUnwatchedEpisodeIsNotTouched() async throws {
    let server = WatchedStatusServer(honoursStatus: true, status: 0)
    let result = try await WatchedStatusCheck(service: WatchedStatusService(server: server)).run(id: 1, season: 2, video: 3)
    XCTAssertNil(result)
    let sent = await server.sent
    XCTAssertEqual(sent, 0)
  }
}
