import Nuke
import XCTest
@testable import PiraticUI

/// A picture that is not there (404 / 410) against one that failed only for now: the title
/// page gives up the picture's place for the first alone.
@MainActor
final class FallbackImageMissTests: XCTestCase {

  /// The pipeline's own error for what the stubbed host answers at `path`.
  private func failure(_ path: String) async throws -> (url: URL, error: any Error) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FailingArtworkStub.self]
    let pipeline = ImagePipeline {
      $0.dataLoader = ArtworkDataLoader(DataLoader(configuration: configuration))
    }
    let url = try XCTUnwrap(URL(string: "https://stub.test/\(UUID().uuidString)/\(path)"))
    do {
      _ = try await pipeline.image(for: url)
    } catch {
      return (url, error)
    }
    XCTFail("\(path) loaded")
    throw URLError(.unknown)
  }

  /// What the view does with an error.
  private func note(_ failure: (url: URL, error: any Error)) {
    if Artwork.isDefinitiveMiss(failure.error) { FallbackRemoteImage.noteMiss(failure.url) }
  }

  func testNotFoundIsMissing() async throws {
    for code in ["404", "410"] {
      let gone = try await failure(code)
      note(gone)
      XCTAssertTrue(FallbackRemoteImage.allMissing([gone.url]), code)
    }
    XCTAssertTrue(FallbackRemoteImage.allMissing([]))
  }

  func testTemporaryFailureIsNotMissing() async throws {
    for path in ["timeout", "offline", "500", "503", "429"] {
      let failed = try await failure(path)
      note(failed)
      XCTAssertFalse(FallbackRemoteImage.allMissing([failed.url]), path)
    }
  }

  func testOneTemporaryFailureKeepsTheLadderOpenUntilItIsFoundMissing() async throws {
    let gone = try await failure("404")
    let slow = try await failure("timeout")
    note(gone)
    note(slow)
    XCTAssertFalse(FallbackRemoteImage.allMissing([gone.url, slow.url]))
    // A later ask finds out the other is not there either.
    FallbackRemoteImage.noteMiss(slow.url)
    XCTAssertTrue(FallbackRemoteImage.allMissing([gone.url, slow.url]))
  }

  func testATimeoutOfARequestJoinedLateIsAskedAgainAtOnce() async throws {
    let slow = try await failure("timeout")
    XCTAssertTrue(FallbackRemoteImage.isJoinedTimeout(slow.error, url: slow.url, waited: .seconds(4)))
    // Its own full wait.
    XCTAssertFalse(FallbackRemoteImage.isJoinedTimeout(
      slow.error, url: slow.url, waited: .seconds(Artwork.requestTimeout)))
    let offline = try await failure("offline")
    XCTAssertFalse(FallbackRemoteImage.isJoinedTimeout(offline.error, url: offline.url, waited: .zero))
    // kino.pub's mirrors give up sooner by themselves.
    let mirrored = try XCTUnwrap(URL(string: "https://m.pushbr.com/poster/item/wide/1.jpg"))
    XCTAssertFalse(FallbackRemoteImage.isJoinedTimeout(slow.error, url: mirrored, waited: .seconds(4)))
  }
}

/// The image host stalls on some networks; the worker itself is asked then.
final class ImageHostFallbackTests: XCTestCase {

  private static let picture = Data([1, 2, 3])

  private func load(_ url: URL, with loader: ArtworkDataLoader) async throws -> Data {
    let received = ReceivedData()
    return try await withCheckedThrowingContinuation { continuation in
      _ = loader.loadData(with: URLRequest(url: url),
                          didReceiveData: { data, _ in received.append(data) },
                          completion: { error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: received.data) }
      })
    }
  }

  private func makeLoader() -> ArtworkDataLoader {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ImageHostStub.self]
    return ArtworkDataLoader(DataLoader(configuration: configuration)) { url in
      url.host == "worker.test" ? nil : URL(string: "https://worker.test\(url.path)")
    }
  }

  func testAStalledPictureComesFromTheWorker() async throws {
    ImageHostStub.reset()
    let data = try await load(XCTUnwrap(URL(string: "https://stalled.test/img/a.jpg")), with: makeLoader())
    XCTAssertEqual(data, Self.picture)
    XCTAssertEqual(ImageHostStub.askedHosts, ["stalled.test", "worker.test"])
  }

  func testAPictureThatAnswersIsAskedOnce() async throws {
    ImageHostStub.reset()
    _ = try await load(XCTUnwrap(URL(string: "https://fine.test/img/a.jpg")), with: makeLoader())
    XCTAssertEqual(ImageHostStub.askedHosts, ["fine.test"])
  }

  func testAfterTwoStallsTheWorkerIsAskedFirst() async throws {
    ImageHostStub.reset()
    let loader = makeLoader()
    for name in ["a", "b", "c"] {
      _ = try await load(XCTUnwrap(URL(string: "https://stalled.test/img/\(name).jpg")), with: loader)
    }
    XCTAssertEqual(ImageHostStub.askedHosts,
                   ["stalled.test", "worker.test", "stalled.test", "worker.test", "worker.test"])
  }

  private func makeSingleAddressLoader() -> ArtworkDataLoader {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ImageHostStub.self]
    return ArtworkDataLoader(DataLoader(configuration: configuration), direct: { _ in nil })
  }

  func testYouTubesSilenceIsNotHeldAgainstOurImageHost() async throws {
    ImageHostStub.reset()
    let loader = makeLoader()
    for name in ["a", "b", "c"] {
      _ = try await load(XCTUnwrap(URL(string: "https://i.ytimg.com/vi/\(name)/hqdefault.jpg")), with: loader)
    }
    _ = try await load(XCTUnwrap(URL(string: "https://fine.test/img/a.jpg")), with: loader)
    XCTAssertEqual(ImageHostStub.askedHosts,
                   ["i.ytimg.com", "worker.test", "i.ytimg.com", "worker.test", "worker.test", "fine.test"])
  }

  func testASilentHostWithOneAddressIsAskedOnceMore() async throws {
    ImageHostStub.reset()
    let data = try await load(XCTUnwrap(URL(string: "https://once.test/a.jpg")), with: makeSingleAddressLoader())
    XCTAssertEqual(data, Self.picture)
    XCTAssertEqual(ImageHostStub.askedHosts, ["once.test", "once.test"])
  }

  func testARefusalWithOneAddressIsNotAskedAgain() async throws {
    ImageHostStub.reset()
    do {
      _ = try await load(XCTUnwrap(URL(string: "https://missing.test/a.jpg")), with: makeSingleAddressLoader())
      XCTFail("loaded")
    } catch {}
    XCTAssertEqual(ImageHostStub.askedHosts, ["missing.test"])
  }

  func testSilenceGivesOnlyThatHostANewConnectionAndOnlyOnce() {
    let shared = URLSession(configuration: .ephemeral)
    let connections = ArtworkConnections(shared)
    connections.replace(shared, for: "silent.test")
    let fresh = connections.session(for: "silent.test")
    XCTAssertFalse(fresh === shared)
    XCTAssertTrue(connections.session(for: "fine.test") === shared)
    // The others that waited on the old one fail a moment later.
    connections.replace(shared, for: "silent.test")
    XCTAssertTrue(connections.session(for: "silent.test") === fresh)
  }

  func testACardScrolledPastInACrowdIsNeverAskedFor() async throws {
    ImageHostStub.reset()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ImageHostStub.self]
    let connections = ArtworkConnections(URLSession(configuration: configuration))
    let url = try XCTUnwrap(URL(string: "https://hanging.test/a.jpg"))
    let count = ArtworkConnections.crowd + 5
    let tasks = (0..<count).map { _ in Task { try await connections.data(for: URLRequest(url: url)) } }
    try await Task.sleep(for: ArtworkConnections.crowdPause / 2)
    tasks.forEach { $0.cancel() }
    for task in tasks { _ = await task.result }
    XCTAssertLessThanOrEqual(ImageHostStub.askedHosts.count, ArtworkConnections.crowd)
  }

  func testHealthForgetsAfterAWhileAndOnAnAnswer() {
    let health = ImageHostHealth()
    let now = Date(timeIntervalSince1970: 0)
    health.noteWorkedAround(now: now)
    XCTAssertFalse(health.isStalled(now: now))
    health.noteAnswer()
    health.noteWorkedAround(now: now)
    XCTAssertFalse(health.isStalled(now: now), "an answer between them clears the first")
    health.noteWorkedAround(now: now)
    XCTAssertTrue(health.isStalled(now: now))
    XCTAssertFalse(health.isStalled(now: now.addingTimeInterval(ImageHostHealth.stalledFor)))
  }

  func testBothAddressesSilentMeansASlowNetwork() async throws {
    ImageHostStub.reset()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ImageHostStub.self]
    let health = ImageHostHealth()
    let loader = ArtworkDataLoader(DataLoader(configuration: configuration), direct: { url in
      url.host == "stalled.test" ? URL(string: "https://stalled.test/direct\(url.path)") : nil
    }, health: health)
    XCTAssertFalse(health.isSlow())
    do {
      _ = try await load(XCTUnwrap(URL(string: "https://stalled.test/img/a.jpg")), with: loader)
      XCTFail("loaded")
    } catch {}
    XCTAssertTrue(health.isSlow())
    XCTAssertFalse(health.isStalled(), "nothing says the image host is the one at fault")
  }

  func testASlowNetworkWaitsLongerAndOutlivesOneAnswer() {
    let health = ImageHostHealth()
    let now = Date(timeIntervalSince1970: 0)
    XCTAssertEqual(ImageHostHealth.timeout(isLast: false, isSlow: false), ImageHostHealth.attemptTimeout)
    XCTAssertEqual(ImageHostHealth.timeout(isLast: true, isSlow: false), Artwork.requestTimeout)
    XCTAssertGreaterThan(ImageHostHealth.timeout(isLast: false, isSlow: true), Artwork.requestTimeout)
    XCTAssertGreaterThan(ImageHostHealth.timeout(isLast: true, isSlow: true),
                         ImageHostHealth.timeout(isLast: false, isSlow: true))
    health.noteBothSilent(now: now)
    health.noteAnswer()
    XCTAssertTrue(health.isSlow(now: now))
    XCTAssertFalse(health.isSlow(now: now.addingTimeInterval(ImageHostHealth.slowFor)))
  }

  func testOnlySilenceCountsAsSlow() {
    XCTAssertTrue(ImageHostHealth.isSilence(URLError(.timedOut)))
    XCTAssertTrue(ImageHostHealth.isSilence(URLError(.networkConnectionLost)))
    XCTAssertFalse(ImageHostHealth.isSilence(URLError(.notConnectedToInternet)))
    XCTAssertFalse(ImageHostHealth.isSilence(URLError(.badServerResponse)))
  }
}

private final class ReceivedData: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = Data()
  var data: Data { lock.withLock { stored } }
  func append(_ data: Data) { lock.withLock { stored.append(data) } }
}

private final class ImageHostStub: URLProtocol, @unchecked Sendable {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var hosts: [String] = []
  static var askedHosts: [String] { lock.withLock { hosts } }
  static func reset() { lock.withLock { hosts = [] } }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host else { return }
    Self.lock.withLock { Self.hosts.append(host) }
    if host == "stalled.test" || host == "i.ytimg.com" {
      client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
      return
    }
    if host == "once.test", Self.askedHosts.count == 1 {
      client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
      return
    }
    if host == "hanging.test" { return }
    let response = HTTPURLResponse(url: url, statusCode: host == "missing.test" ? 404 : 200,
                                   httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data([1, 2, 3]))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private final class FailingArtworkStub: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else { return }
    switch url.lastPathComponent {
    case "timeout":
      client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
    case "offline":
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    default:
      let response = HTTPURLResponse(url: url, statusCode: Int(url.lastPathComponent) ?? 500,
                                     httpVersion: nil, headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}
