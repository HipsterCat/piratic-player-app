import Foundation

/// Refuses a redirect from HTTPS to plain HTTP (Jellyfin and Plex requests), so the password and token never leave a
/// secure address unencrypted behind the viewer's back (a 307/308 resends the body). The
/// 3xx then surfaces as an HTTP error. A plain-HTTP server the viewer typed is warned about
/// in the form instead.
public final class NoDowngradeRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  public static let shared = NoDowngradeRedirects()

  public func urlSession(_ session: URLSession, task: URLSessionTask,
                         willPerformHTTPRedirection response: HTTPURLResponse,
                         newRequest request: URLRequest) async -> URLRequest? {
    let from = response.url?.scheme?.lowercased()
    let to = request.url?.scheme?.lowercased()
    return from == "https" && to != "https" ? nil : request
  }
}
