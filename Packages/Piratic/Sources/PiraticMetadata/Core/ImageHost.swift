import Foundation

/// Where pictures are fetched from (Sasha 2026-12-03). The worker answers on api.piratic.app,
/// but from Dubai (du) Cloudflare serves that zone out of London, ~160 ms a round trip, while
/// CloudFront answers from Dubai. `ImageBaseURL` in Info.plist (`https://img.piratic.app`, a
/// CloudFront distribution whose origin is the same worker) replaces the worker host in picture
/// URLs only: `/img/…` routes and the `/t/p/…` TMDB forwarder. API calls, admin writes and
/// everything else stay on the worker host. No key → pictures come from the worker as before.
///
/// Some networks let that distribution's short answers through and stall its pictures (a
/// tester's Apple TV in Russia, 2026-12-26): `direct` is the way around it, the worker itself.
public enum ImageHost {
  public static let base = configured("ImageBaseURL")
  private static let worker = configured("TMDBProxyBaseURL")

  private static func configured(_ key: String) -> URL? {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String,
          !raw.isEmpty, let url = URL(string: raw), url.host != nil else { return nil }
    return url
  }

  /// The same picture from the worker itself, for a `url` on the image host. Nil for any
  /// other address, or with no image host configured.
  public static func direct(_ url: URL) -> URL? { direct(url, base: base, worker: worker) }

  static func direct(_ url: URL, base: URL?, worker: URL?) -> URL? {
    guard let base, let worker, let host = url.host, host == base.host, host != worker.host,
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    components.scheme = worker.scheme
    components.host = worker.host
    components.port = worker.port
    return components.url
  }

  /// TMDB's own picture address as ours: `image.tmdb.org/t/p/…` through the worker's `/t/p/…`
  /// forwarder on the image host. Nil for any other address, or with no worker configured.
  /// The loader's net for an address that came in a server's answer and was not rebuilt on
  /// the way (`TMDBImageURL.proxied`): that host is blocked on some networks.
  public static func ours(_ url: URL) -> URL? { ours(url, base: base, worker: worker) }

  static func ours(_ url: URL, base: URL?, worker: URL?) -> URL? {
    guard let host = base ?? worker, url.host?.lowercased() == "image.tmdb.org", url.path.hasPrefix("/t/p/"),
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    components.scheme = host.scheme
    components.host = host.host
    components.port = host.port
    return components.url
  }

  public static let youTubeStillHost = "i.ytimg.com"

  /// YouTube's still through us: `i.ytimg.com/vi/{id}/{file}.jpg` as the worker's
  /// `/img/youtube/{id}/{file}.jpg` on the image host. Asked only when YouTube's own host goes
  /// silent (Sasha's Mac, 2027-01-01). Nil for any other address, or with no worker configured.
  public static func youTubeStill(_ url: URL) -> URL? { youTubeStill(url, base: base, worker: worker) }

  static func youTubeStill(_ url: URL, base: URL?, worker: URL?) -> URL? {
    guard let host = base ?? worker, url.host?.lowercased() == youTubeStillHost, url.path.hasPrefix("/vi/"),
          var components = URLComponents(url: host, resolvingAgainstBaseURL: false) else { return nil }
    components.path = "/img/youtube/" + url.path.dropFirst("/vi/".count)
    return components.url
  }

  /// `proxyBase` (the worker) for a picture URL, or the image host when one is configured.
  public static func pictures(from proxyBase: URL?) -> URL? {
    guard proxyBase != nil else { return nil }
    return base ?? proxyBase
  }
}
