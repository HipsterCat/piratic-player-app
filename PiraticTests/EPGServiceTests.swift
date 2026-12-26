//
//  EPGServiceTests.swift
//  PiraticTests
//
//  The channel guide (one answer from the worker): what it decodes to, that it costs one
//  request, that a kept copy is shown without waiting, and that a failed fetch falls back to
//  it instead of emptying the grid's second lines.
//

import XCTest
import KinoPubBackend
@testable import Piratic

final class EPGServiceTests: XCTestCase {

  private static func answer(_ entries: [(String?, String)], channels: [String: String] = ["1": "g"]) -> Data {
    let list = entries.map { title, start -> [String: Any] in
      var entry: [String: Any] = ["start_date": start]
      if let title { entry["title"] = title }
      return entry
    }
    return try! JSONSerialization.data(withJSONObject: ["channels": channels, "guides": ["g": list]])
  }

  private static var onAir: Data {
    answer([("Live", ISO8601DateFormatter().string(from: Date().addingTimeInterval(-600)))])
  }

  private static func channel(_ id: Int) -> TVChannel { TVChannel(id: id, title: "\(id)", stream: "s") }

  /// A programme ends where the next begins; the answer's order is not trusted (and offsets
  /// are honoured — 13:30+03:00 is 10:30Z); an entry with no title is dropped but still ends
  /// the one before it; the last programme gets a length of its own.
  func testDecodeChainsStopsFromTheNextStart() throws {
    let data = Self.answer([("Second", "2026-10-17T11:00:00+00:00"),
                            ("First", "2026-10-17T10:00:00+00:00"),
                            (nil, "2026-10-17T12:00:00+00:00"),
                            ("Middle", "2026-10-17T13:30:00+03:00"),
                            ("Last", "2026-10-17T12:30:00+00:00")])
    let iso = ISO8601DateFormatter()
    let programs = try XCTUnwrap(EPGServiceImpl.decode(data)[1])
    XCTAssertEqual(programs.map(\.title), ["First", "Middle", "Second", "Last"])
    XCTAssertEqual(programs[0].stop, iso.date(from: "2026-10-17T10:30:00Z"))
    XCTAssertEqual(programs[2].stop, iso.date(from: "2026-10-17T12:00:00Z"), "ends at the untitled entry's start")
    XCTAssertGreaterThan(programs[3].stop, programs[3].start)
    XCTAssertEqual(programs.live(at: iso.date(from: "2026-10-17T10:29:00Z")!)?.title, "First")
    XCTAssertNil(programs.live(at: iso.date(from: "2026-10-17T12:10:00Z")!), "the untitled slot shows nothing")
  }

  private static func event(_ id: String, from: TimeInterval, to: TimeInterval, live: Bool = true, score: Int = 1,
                            channels: [String] = ["1"], image: String = "https://api.piratic.app/v1/epg/match/nba-1-2.png",
                            now: Date) -> [String: Any] {
    let iso = ISO8601DateFormatter()
    return ["id": id, "title": id, "title_en": "\(id)-en", "channels": channels, "live": live, "image": image, "score": score,
            "start_date": iso.string(from: now.addingTimeInterval(from)), "stop_date": iso.string(from: now.addingTimeInterval(to))]
  }

  /// The worker's pick: a picture from a stranger's host or a broken event costs that event alone.
  func testEventsDecode() throws {
    let now = Date()
    let events: [Any] = [
      Self.event("drawn", from: -60, to: 3600, now: now),
      Self.event("yandex", from: -60, to: 3600, image: "https://avatars.mds.yandex.net/get-tv-shows/1/2", now: now),
      Self.event("stranger", from: -60, to: 3600, image: "https://example.com/a.png", now: now), ["id": "broken"],
    ]
    let data = try JSONSerialization.data(withJSONObject: ["channels": [:], "guides": [:], "events": events])
    let decoded = EPGServiceImpl.decodeEvents(data)
    XCTAssertEqual(decoded.map(\.id), ["drawn", "yandex"])
    XCTAssertEqual(decoded.last?.program.image(alias: "960x540")?.lastPathComponent, "960x540")
    XCTAssertEqual(decoded.first?.program.image(alias: "960x540")?.pathExtension, "png")
  }

  /// On air: live first; coming: live ones of the day, by their start. A channel without a
  /// stream passes the event on to the next one.
  func testBroadcastsByTheClock() throws {
    let now = Date()
    let hour: TimeInterval = 3600
    let events: [Any] = [
      Self.event("replay", from: -hour, to: hour, live: false, score: 30, now: now),
      Self.event("live", from: -hour, to: hour, score: 70, channels: ["9", "2"], now: now),
      Self.event("ending", from: -hour, to: 60, score: 90, now: now),
      Self.event("late", from: 5 * hour, to: 6 * hour, score: 80, now: now),
      Self.event("soon", from: hour, to: 2 * hour, score: 50, now: now),
      Self.event("soon-replay", from: hour, to: 2 * hour, live: false, now: now),
      Self.event("far", from: 30 * hour, to: 31 * hour, now: now),
      Self.event("nowhere", from: -hour, to: hour, channels: ["9"], now: now),
    ]
    let data = try JSONSerialization.data(withJSONObject: ["events": events])
    let silent = TVChannel(id: 9, title: "9", stream: "")
    let all = TVBroadcasts.resolve(EPGServiceImpl.decodeEvents(data), channels: [Self.channel(1), Self.channel(2), silent],
                                   isRussian: false)
    XCTAssertEqual(TVBroadcasts.at(.onAir, of: all, now: now).map(\.id), ["live", "replay"])
    XCTAssertEqual(TVBroadcasts.at(.comingUp, of: all, now: now).map(\.id), ["soon", "late"])
    XCTAssertEqual(all.first { $0.id == "live" }?.channel.id, 2)
    XCTAssertEqual(all.first?.title, "replay-en")
  }

  /// Home's row: one broadcast of a name and two of a tournament; the row's page has them all.
  func testHomeRowDoesNotRepeatItself() {
    let now = Date()
    let all = [("ski", "Cup", 1.0), ("ski", "Cup", 3), ("a", "KHL Cup", 2), ("b", "Ice · KHL Cup", 4), ("c", "KHL Cup", 5)].map { title, tournament, hour in
      let start = now.addingTimeInterval(hour * 3600)
      return TVBroadcast(id: "\(title)-\(hour)", title: title, subtitle: tournament, score: 1, channel: Self.channel(1),
                         program: EPGProgram(title: title, start: start, stop: start.addingTimeInterval(3600), live: true))
    }
    XCTAssertEqual(TVBroadcasts.at(.comingUp, of: all, now: now, varied: true).map(\.id), ["ski-1.0", "a-2.0", "b-4.0"])
    XCTAssertEqual(TVBroadcasts.at(.comingUp, of: all, now: now).count, 5)
  }

  /// Every channel's schedule costs one request, also when two screens ask at once; a 4K copy
  /// gets its HD channel's; a channel the guide does not carry is left out.
  func testAllChannelsCostOneRequest() async {
    let now = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-600))
    StubProtocol.reset(answer: Self.answer([("Live", now)], channels: ["20": "g", "166": "g"]))
    let service = EPGServiceImpl(session: StubProtocol.session, cacheDirectory: nil)
    async let grid = service.schedules(for: [Self.channel(20), Self.channel(166), Self.channel(999)])
    async let player = service.schedules(for: [Self.channel(20)])
    let (schedules, playing) = await (grid, player)
    XCTAssertEqual(StubProtocol.requests, ["https://api.piratic.app/v1/epg/kinopub"])
    XCTAssertEqual(schedules[20]?.first?.title, "Live")
    XCTAssertEqual(playing[20], schedules[20])
    XCTAssertEqual(schedules[166], schedules[20])
    XCTAssertNil(schedules[999])
  }

  /// The viewer's own channels (negative ids) never ask for kino.pub's guide.
  func testOwnChannelsAskNothing() async {
    StubProtocol.reset(answer: Self.onAir)
    let service = EPGServiceImpl(session: StubProtocol.session, cacheDirectory: nil)
    _ = await service.schedules(for: [Self.channel(-5)])
    XCTAssertEqual(StubProtocol.requests, [])
  }

  /// A kept copy past `usable` is refetched, and still answers when the server does not.
  func testStaleCopyAnswersWhenTheServerDoesNot() async throws {
    let disk = try await keptCopy(aged: EPGServiceImpl.usable + 60)
    StubProtocol.reset(answer: nil)
    let reader = EPGServiceImpl(session: StubProtocol.session, cacheDirectory: disk)
    let schedules = await reader.schedules(for: [Self.channel(1)])
    XCTAssertEqual(StubProtocol.requests.count, 1, "an old guide was not refetched")
    XCTAssertEqual(schedules[1]?.first?.title, "Live", "a failed fetch emptied the schedule")
  }

  /// A copy a few hours old is shown at once, though the server has a newer; that one is
  /// fetched behind it and answers next.
  func testRecentCopyIsShownWithoutWaiting() async throws {
    let disk = try await keptCopy(aged: EPGServiceImpl.freshness + 60)
    let now = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-600))
    StubProtocol.reset(answer: Self.answer([("Newer", now)]))
    let reader = EPGServiceImpl(session: StubProtocol.session, cacheDirectory: disk)
    let schedules = await reader.schedules(for: [Self.channel(1)])
    XCTAssertEqual(schedules[1]?.first?.title, "Live")
    var title: String?
    for _ in 0..<100 where title != "Newer" {
      try await Task.sleep(for: .milliseconds(20))
      title = await reader.schedules(for: [Self.channel(1)])[1]?.first?.title
    }
    XCTAssertEqual(title, "Newer")
  }

  /// A guide on disk whose fetch was `age` seconds ago.
  private func keptCopy(aged age: TimeInterval) async throws -> URL {
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("EPGServiceTests-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: disk) }
    StubProtocol.reset(answer: Self.onAir)
    let writer = EPGServiceImpl(session: StubProtocol.session, cacheDirectory: disk)
    _ = await writer.schedules(for: [Self.channel(1)])
    _ = await writer.schedules(for: [Self.channel(1)])
    XCTAssertEqual(StubProtocol.requests.count, 1, "a fresh guide was fetched again")
    let file = disk.appendingPathComponent("kinopub-guide.json")
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    json["fetchedAt"] = try XCTUnwrap(json["fetchedAt"] as? Double) - age
    try JSONSerialization.data(withJSONObject: json).write(to: file)
    return disk
  }

  func testLiveMarkBecomesBadge() {
    let now = Date()
    func program(_ title: String) -> EPGProgram { EPGProgram(title: title, start: now, stop: now) }
    XCTAssertTrue(program("Live: SportsCenter").isLiveBroadcast)
    XCTAssertEqual(program("Live: SportsCenter").displayTitle, "SportsCenter")
    XCTAssertEqual(program("LIVE - NHL Hockey").displayTitle, "NHL Hockey")
    XCTAssertEqual(program("Прямой эфир. Футбол").displayTitle, "Футбол")
    XCTAssertFalse(program("Live and Let Die").isLiveBroadcast)
    XCTAssertEqual(program("Live and Let Die").displayTitle, "Live and Let Die")
    XCTAssertFalse(program("Snooker").isLiveBroadcast)
  }
}

/// Answers every request with `answer` (or a network failure when nil) and records the URLs.
final class StubProtocol: URLProtocol {
  nonisolated(unsafe) static var answer: Data?
  nonisolated(unsafe) static var requests: [String] = []
  private static let lock = NSLock()

  static func reset(answer: Data?) {
    lock.withLock {
      self.answer = answer
      requests = []
    }
  }

  static var session: URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return URLSession(configuration: configuration)
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let answer = Self.lock.withLock { () -> Data? in
      Self.requests.append(request.url?.absoluteString ?? "")
      return Self.answer
    }
    guard let answer, let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                        cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: answer)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
