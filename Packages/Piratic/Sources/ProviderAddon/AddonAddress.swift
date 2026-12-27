import Foundation

/// **Where a plugin answers**: the link the viewer pasted, checked and without its
/// `manifest.json`. A key is often part of it, so it is never printed: what goes to a log or
/// a screen is the `host`.
public struct AddonAddress: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  /// The link in its full form, as it is kept (in the keychain).
  public let manifestURL: URL
  /// A server in the viewer's own network, the one place plain HTTP is taken from.
  public let isLocal: Bool

  private let base: URLComponents

  /// - Parameter link: `https://…/manifest.json`, or `stremio://…`, which the add-ons' own
  ///   «Install» buttons open.
  public init(_ link: String) throws(AddonError) {
    let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var parts = URLComponents(string: link), let scheme = parts.scheme?.lowercased(),
          let host = parts.host?.lowercased(), !host.isEmpty else { throw .badAddress }
    let isLocal = Self.isLocal(host: host)
    switch scheme {
    case "https", "stremio": parts.scheme = "https"
    case "http":
      guard isLocal else { throw .insecureAddress }
      parts.scheme = "http"
    default: throw .badAddress
    }
    parts.fragment = nil
    let file = "/manifest.json"
    guard parts.percentEncodedPath.hasSuffix(file), let manifestURL = parts.url else { throw .badAddress }
    parts.percentEncodedPath.removeLast(file.count)
    self.manifestURL = manifestURL
    self.isLocal = isLocal
    base = parts
  }

  public var host: String { base.host ?? "" }
  /// What everything asked of this plugin starts with. It may hold a key, like the link: it is
  /// for keeping those requests out of a log, never for showing.
  public var requestPrefix: String {
    var parts = base
    parts.percentEncodedQuery = nil
    return (parts.string ?? "") + "/"
  }

  public var description: String { host }
  public var debugDescription: String { host }

  /// `/{resource}/{type}/{id}[/{extra}].json`. Values are escaped, `:` and `,` included, so
  /// nothing in an id can change the path.
  func url(_ resource: String, type: String, id: String, extra: [(name: String, value: String)] = []) -> URL? {
    var segments = [resource, type, id].map(Self.escaped)
    if !extra.isEmpty {
      segments.append(extra.map { "\(Self.escaped($0.name))=\(Self.escaped($0.value))" }.joined(separator: "&"))
    }
    var parts = base
    parts.percentEncodedPath += "/" + segments.joined(separator: "/") + ".json"
    return parts.url
  }

  /// Whether a link from this plugin's answers may be opened: HTTPS, or plain HTTP inside the
  /// viewer's network from a plugin that is there itself.
  func allows(_ url: URL) -> Bool {
    guard let host = url.host()?.lowercased(), !host.isEmpty else { return false }
    switch url.scheme?.lowercased() {
    case "https": return true
    case "http": return isLocal && Self.isLocal(host: host)
    default: return false
    }
  }

  private static func escaped(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
  }

  private static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")

  /// This machine, a `.local` name or a private IPv4 address.
  static func isLocal(host: String) -> Bool {
    if host == "localhost" || host.hasSuffix(".local") { return true }
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    let numbers = parts.compactMap { UInt8($0) }
    guard parts.count == 4, numbers.count == 4 else { return false }
    switch (numbers[0], numbers[1]) {
    case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31): return true
    default: return false
    }
  }
}
