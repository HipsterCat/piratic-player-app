import CoreMediaServers
import CoreModels
import Foundation

public enum AddonError: Error, Equatable {
  /// Not a link to a `manifest.json`.
  case badAddress
  /// Plain HTTP outside the viewer's own network.
  case insecureAddress
  /// Something answers there, but not a plugin.
  case notAddon
  /// It has to be set up on its own page first, which gives the link to paste.
  case needsSetup
  /// It has nothing the app can use: no streams for films or series, and it tracks nothing.
  case nothingToUse
  case http(Int)
  case noStream
}

/// **A plugin added by its link**: a server that answers by the Stremio add-on protocol
/// (docs/providers/addons.md). Data only, no code is loaded. It can be a source of playback
/// (`AddonProvider`), a tracker (`AddonTracker`) or both, as its manifest says.
public struct Addon: Sendable {
  public typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)

  public let address: AddonAddress
  public let manifest: AddonManifest
  let send: Send

  /// Its own namespace: a plugin that calls itself `kinopub` stays a plugin.
  public var id: ProviderID { ProviderID("addon:\(manifest.id)") }

  public init(address: AddonAddress, manifest: AddonManifest, send: @escaping Send = Self.network) {
    self.address = address
    self.manifest = manifest
    self.send = send
  }

  /// Asks the link what it is. Throws when there is nothing to add.
  public static func connect(to link: String, send: @escaping Send = Self.network) async throws -> Addon {
    let address = try AddonAddress(link)
    let data = try await answer(address.manifestURL, send: send)
    guard let manifest = try? JSONDecoder().decode(AddonManifest.self, from: data) else { throw AddonError.notAddon }
    let addon = Addon(address: address, manifest: manifest, send: send)
    if manifest.needsSetup { throw AddonError.needsSetup }
    guard addon.provider != nil || addon.tracker != nil else { throw AddonError.nothingToUse }
    return addon
  }

  /// Nil when the plugin plays nothing.
  public var provider: AddonProvider? { manifest.offers(.stream) ? AddonProvider(self) : nil }
  /// Nil when the plugin is not told what is watched.
  public var tracker: AddonTracker? {
    manifest.offers(.player) || manifest.offers(.library) ? AddonTracker(self) : nil
  }

  // MARK: - Network

  static func request(_ url: URL) -> URLRequest {
    var request = URLRequest(url: url)
    request.timeoutInterval = 8
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Piratic", forHTTPHeaderField: "User-Agent")
    return request
  }

  static func answer(_ url: URL, send: Send) async throws -> Data {
    let (data, status) = try await send(request(url))
    guard (200..<300).contains(status) else { throw AddonError.http(status) }
    return data
  }

  /// No cookies and nothing on disk: the address may hold a key.
  private static let session = URLSession(configuration: .ephemeral, delegate: NoDowngradeRedirects.shared,
                                          delegateQueue: nil)

  public static let network: Send = { request in
    let (data, response) = try await session.data(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }

  // MARK: - Ids

  /// `tt0133093`, however the id was kept. Nil when it is not IMDb's: such a title is not
  /// asked about.
  static func imdb(_ value: String?) -> String? {
    guard let value else { return nil }
    let digits = value.hasPrefix("tt") ? value.dropFirst(2) : value[...]
    guard let number = Int(digits), number > 0 else { return nil }
    let text = String(number)
    return "tt" + String(repeating: "0", count: max(0, 7 - text.count)) + text
  }

  static func video(_ title: String, season: Int, episode: Int) -> String { "\(title):\(season):\(episode)" }
}
