import CoreMediaServers
import Foundation
import PiraticLogging

public protocol URLSessionProtocol: Sendable {
  func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

public final class URLSessionImpl: URLSessionProtocol {
  let session: URLSession

  public init(session: URLSession) {
    self.session = session
  }

  /// Every kino.pub request passes through here, so the catalog never has to remember
  /// to report. The other stacks register themselves: metadata (TMDB proxy, Kinopoisk
  /// direct, kpapp), worker image routes, autocomplete, the guide, config.
  public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let activity = NetworkActivity.begin(request)
    defer { NetworkActivity.end(activity) }
    do {
      // A mirror must not send the token or the sign-in on over plain HTTP.
      return try await session.data(for: request, delegate: NoDowngradeRedirects.shared)
    } catch {
      throw APIClientError.networkError(error)
    }
  }
}
