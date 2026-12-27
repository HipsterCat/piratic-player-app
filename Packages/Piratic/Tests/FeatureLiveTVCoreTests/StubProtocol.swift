//
//  StubProtocol.swift
//  FeatureLiveTVCoreTests
//

import Foundation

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
