//
//  NetworkLogReaderTests.swift
//
//  What the Mac's network log page shows, read back from a real Pulse store.
//

import Pulse
import PiraticLogging
import XCTest
@testable import PiraticUI

final class NetworkLogReaderTests: XCTestCase {

  func testListFilterAndDetail() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "network-log-reader-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try LoggerStore(storeURL: folder.appending(path: "store", directoryHint: .isDirectory),
                                options: [.create])

    var fine = URLRequest(url: try XCTUnwrap(URL(string: "https://example.com/v1/items?q=hawk&token=abc")))
    fine.setValue("text/plain", forHTTPHeaderField: "Accept")
    store.storeRequest(fine, response: response(fine, 200), error: nil, data: Data(#"{"b":1,"a":"x/y"}"#.utf8))
    let broken = URLRequest(url: try XCTUnwrap(URL(string: "https://example.com/v1/broken")))
    store.storeRequest(broken, response: response(broken, 502), error: nil, data: Data("oops".utf8))
    let gone = URLRequest(url: try XCTUnwrap(URL(string: "https://example.com/v1/gone")))
    store.storeRequest(gone, response: nil, error: URLError(.cancelled), data: nil)

    let reader = NetworkLogReader(store: store)
    var all: [NetworkLogEntry] = []
    // Pulse saves on a timer.
    for _ in 0..<100 {
      all = await reader.entries(search: "", failuresOnly: false, limit: 10)
      if all.count == 3 { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTAssertEqual(all.count, 3)
    XCTAssertEqual(all.first { $0.path == "/v1/gone" }?.outcome, .cancelled)

    let failures = await reader.entries(search: "", failuresOnly: true, limit: 10)
    XCTAssertEqual(failures.map(\.outcome), [.status(502)])

    let found = await reader.entries(search: "HAWK", failuresOnly: false, limit: 10)
    XCTAssertEqual(found.count, 1)
    let entry = try XCTUnwrap(found.first)
    XCTAssertFalse(entry.url.contains("abc"))

    let loaded = await reader.detail(entry.id)
    let detail = try XCTUnwrap(loaded)
    XCTAssertEqual(detail.responseBody?.text, "{\n  \"b\": 1,\n  \"a\": \"x/y\"\n}")
    XCTAssertTrue(detail.requestHeaders.contains { $0.name == "Accept" && $0.value == "text/plain" })
    XCTAssertTrue(detail.curl.hasPrefix("curl -X GET 'https://example.com/v1/items"))
    // A list scrolled away from its top asks for nothing newer than its first row.
    let oldest = try XCTUnwrap(all.map(\.date).min())
    let kept = await reader.entries(search: "", failuresOnly: false, limit: 10, upTo: oldest)
    XCTAssertTrue(kept.allSatisfy { $0.date <= oldest })
    XCTAssertFalse(kept.isEmpty)
    let missing = await reader.detail(UUID())
    XCTAssertNil(missing)

    try store.close()
  }

  /// Numbers keep the server's digits, keys their order; Cyrillic escapes become letters.
  func testJSONKeepsTheServersValues() {
    let json = #"{"rating":7.3,"url":"https:\/\/a.b","name":"\u042f\u0441 \ud83d\ude00","quote":"a\"b\u0022, {c}","none":{ },"list":[1.10,[]]}"#
    XCTAssertEqual(NetworkLogReader.body(Data(json.utf8))?.text, #"""
      {
        "rating": 7.3,
        "url": "https://a.b",
        "name": "Яс 😀",
        "quote": "a\"b\u0022, {c}",
        "none": {},
        "list": [
          1.10,
          []
        ]
      }
      """#)
  }

  /// Pulse rewrites answers while redacting tokens and leaves doubles with 17 digits.
  func testLongDoubleTailsAreShortened() {
    let json = "[7.2999999999999998,-1.8999999999999999,3.14,20,1234567890123456789]"
    XCTAssertEqual(NetworkLogReader.body(Data(json.utf8))?.text,
                   "[\n  7.3,\n  -1.9,\n  3.14,\n  20,\n  1234567890123456789\n]")
  }

  func testBinaryBodyHasNoText() {
    XCTAssertNil(NetworkLogReader.body(Data([0xff, 0xfe, 0x00]))?.text)
    XCTAssertNil(NetworkLogReader.body(Data()))
  }

  private func response(_ request: URLRequest, _ status: Int) -> HTTPURLResponse? {
    request.url.flatMap { HTTPURLResponse(url: $0, statusCode: status, httpVersion: nil,
                                          headerFields: ["Content-Type": "application/json"]) }
  }

  /// The store's archive is shared as it is, so the viewer's own mirror never gets into it.
  func testAHiddenHostIsNotStored() throws {
    let host = "own-mirror.example.org"
    LogRedaction.hide(host: host)
    let request = NetworkLogger.Request(URLRequest(url: URL(string: "https://\(host)/v1/user?page=2")!))
    let error = NetworkLogger.ResponseError(NSError(domain: NSURLErrorDomain, code: -1003, userInfo: [
      NSURLErrorFailingURLStringErrorKey: "https://\(host)/v1/user"]))
    let body = Data(#"{"verification_uri":"https:\/\/\#(host)\/device"}"#.utf8)
    let task = LoggerStore.Event.NetworkTaskCompleted(
      taskId: UUID(), taskType: .dataTask, createdAt: Date(), originalRequest: request, currentRequest: request,
      response: nil, error: error, requestBody: nil, responseBody: body, metrics: nil, label: nil, taskDescription: nil)
    guard case .networkTaskCompleted(let stored) = NetworkDiagnostics.hidingHosts(in: .networkTaskCompleted(task)) else {
      return XCTFail("another event")
    }
    XCTAssertEqual(stored.originalRequest.url?.absoluteString, "https://personal-mirror/v1/user?page=2")
    XCTAssertEqual(stored.error?.code, -1003)
    XCTAssertEqual(stored.responseBody, Data(#"{"verification_uri":"https:\/\/personal-mirror\/device"}"#.utf8))
    XCTAssertEqual(stored.taskId, task.taskId)
    let text = String(decoding: try JSONEncoder().encode(stored), as: UTF8.self)
    XCTAssertFalse(text.contains(host), text)
  }
}
