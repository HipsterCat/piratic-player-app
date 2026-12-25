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
