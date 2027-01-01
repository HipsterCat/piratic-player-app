import Foundation
import PiraticLogging

/// Minimal HTTP client that surfaces status codes (unlike KinoPubBackend.APIClient).
public actor MetadataHTTPClient {
  private let session: URLSession
  private let decoder: JSONDecoder

  public init(session: URLSession = .shared) {
    self.session = session
    // Explicit CodingKeys on DTOs — do not use convertFromSnakeCase.
    self.decoder = JSONDecoder()
  }

  /// `cachePolicy`: a source that keeps its own cache (MustSource) passes
  /// `.reloadIgnoringLocalCacheData`, so URLSession's copy cannot hand back a stale answer.
  ///
  /// `timeout`: how long the answer may stay silent, in place of the session's 60 s.
  public func getData(url: URL, headers: [String: String] = [:],
                      cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
                      timeout: TimeInterval? = nil, on other: URLSession? = nil) async throws -> Data {
    let session = other ?? session
    var request = URLRequest(url: url, cachePolicy: cachePolicy)
    if let timeout { request.timeoutInterval = timeout }
    request.httpMethod = "GET"
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    for (key, value) in headers {
      request.setValue(value, forHTTPHeaderField: key)
    }

    let activity = NetworkActivity.begin(request)
    defer { NetworkActivity.end(activity) }
    let (data, response) = try await session.resolvedData(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw MetadataError.httpStatus(-1)
    }
    guard (200..<300).contains(http.statusCode) else {
      throw MetadataError.httpStatus(http.statusCode)
    }
    return data
  }

  /// How long a page somebody is looking at a spinner for waits on a silent connection.
  public static let watchedWait: TimeInterval = 10

  /// For a page the viewer is waiting on. A connection that went silent (a phone that changed
  /// networks, a VPN that reconnected) holds every request on it for the session's 60 s,
  /// while the server answers a new connection at once (Sasha's studio page over LTE,
  /// 2026-12-30). So: a short wait, then once more on a connection of its own.
  public func getDataWatched(url: URL, headers: [String: String] = [:],
                             cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
                             wait: TimeInterval = MetadataHTTPClient.watchedWait) async throws -> Data {
    do {
      return try await getData(url: url, headers: headers, cachePolicy: cachePolicy, timeout: wait)
    } catch let error as URLError where Self.isSilentConnection(error) {
      let fresh = URLSession(configuration: .ephemeral)
      defer { fresh.finishTasksAndInvalidate() }
      return try await getData(url: url, headers: headers, cachePolicy: cachePolicy, timeout: wait * 2, on: fresh)
    }
  }

  /// The connection gave nothing; the server did not refuse.
  nonisolated static func isSilentConnection(_ error: URLError) -> Bool {
    [.timedOut, .networkConnectionLost].contains(error.code)
  }

  public func get<T: Decodable>(_ type: T.Type, url: URL, headers: [String: String] = [:]) async throws -> T {
    let data = try await getData(url: url, headers: headers)
    return try decode(T.self, from: data)
  }

  /// Decode from raw data — used by tests with fixtures and by the disk cache.
  public nonisolated func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    do {
      return try JSONDecoder().decode(T.self, from: data)
    } catch {
      throw MetadataError.decodingFailed
    }
  }
}

public enum MetadataTiming {
  public static func milliseconds(since start: ContinuousClock.Instant) -> Int {
    let parts = start.duration(to: ContinuousClock().now).components
    let ms = parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
    return Int(ms)
  }
}
