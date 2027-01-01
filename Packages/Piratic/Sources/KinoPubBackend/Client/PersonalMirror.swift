//
//  PersonalMirror.swift
//  KinoPubBackend
//
//  Кинопаб gives a viewer a mirror of their own. This finds the API behind the address
//  they typed, **without a token**: the sign-in goes to that address only once it has
//  answered like the API and, for a domain we do not know, once the viewer has confirmed
//  it (`isKnown`). Anyone can imitate the refusal, so the check finds typos, not fakes.
//

import Foundation
import PiraticLogging

public enum PersonalMirror {

  /// Where the API may be for what the viewer typed, best first. Empty: not an address.
  /// The website's mirror serves it under `/api` (`kino.watch/api`), an API host at the
  /// root, and a shared mirror on `api.` of its own.
  public static func candidates(for text: String) -> [URL] {
    var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    // http is not offered: the token would travel in the clear.
    if text.lowercased().hasPrefix("http://") { text = String(text.dropFirst("http://".count)) }
    if !text.contains("://") { text = "https://" + text }
    guard let typed = URLComponents(string: text), typed.scheme?.lowercased() == "https",
          typed.user == nil, typed.password == nil, typed.port == nil,
          let host = typed.host?.lowercased(), host.contains("."), !host.contains(":"),
          !host.hasPrefix("."), !host.hasSuffix("."), host.contains(where: \.isLetter) else { return [] }
    func url(_ host: String, _ path: String) -> URL? {
      var components = URLComponents()
      components.scheme = "https"
      components.host = host
      components.path = path
      return components.url
    }
    var found = [url(host, "/api"), url(host, "")]
    if !host.hasPrefix("api.") { found.append(url("api." + host, "")) }
    return found.compactMap { $0 }
  }

  /// Whether `url` is on a domain of the service's own API hosts.
  public static func isKnown(_ url: URL) -> Bool {
    guard let host = url.host?.lowercased() else { return false }
    return APIHostPool.defaultHostURLs.compactMap(\.host).contains { own in
      let domain = own.split(separator: ".").suffix(2).joined(separator: ".")
      return host == domain || host.hasSuffix("." + domain)
    }
  }

  /// One of the hosts everybody uses, or the domain it is on: no secret, and the log has to
  /// go on naming it.
  private static func isShared(_ host: String) -> Bool {
    APIHostPool.defaultHostURLs.compactMap(\.host).contains { $0 == host || $0.hasSuffix("." + host) }
  }

  /// The first candidate the API answers at, asked all at once and with no token.
  public static func find(_ text: String, session: URLSessionProtocol = PersonalMirror.session) async -> URL? {
    let candidates = candidates(for: text)
    // Before the first request: the check itself is in the network log too.
    candidates.compactMap(\.host).filter { !isShared($0) }.forEach { LogRedaction.hide(host: $0) }
    return await withTaskGroup(of: (Int, Bool).self) { group in
      for (index, url) in candidates.enumerated() {
        group.addTask { (index, await isAPI(at: url, session: session)) }
      }
      var found: [Int] = []
      for await (index, isAPI) in group where isAPI { found.append(index) }
      return found.min().map { candidates[$0] }
    }
  }

  private static func isAPI(at base: URL, session: URLSessionProtocol) async -> Bool {
    var request = URLRequest(url: base.appendingPathComponent("v1/types"))
    request.timeoutInterval = 10
    guard let (data, response) = try? await session.resolvedData(for: request),
          let http = response as? HTTPURLResponse,
          // Sent on to another host: that one answered, not the address typed.
          http.url?.scheme == "https", http.url?.host?.lowercased() == base.host else { return false }
    return isRefusal(status: http.statusCode, data: data)
  }

  /// How the API refuses a request with no token: `401 {"status":401,"error":"unauthorized"}`.
  static func isRefusal(status: Int, data: Data) -> Bool {
    guard status == 401,
          let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
    return body["status"] as? Int == 401 && body["error"] as? String == "unauthorized"
  }

  /// No cookies and no cache: nothing of the viewer's goes along.
  public static let session: URLSessionProtocol = URLSessionImpl(session: URLSession(configuration: .ephemeral))
}
