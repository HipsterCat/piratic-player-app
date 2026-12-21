import Foundation

/// **A source of playback**: Кинопаб, soap4.me, Filmix, Lampac — anything our player can
/// play from. Each lives in its own `Provider…` target and conforms here; features see only
/// this protocol, so a new source never touches a feature (plan, step 2).
public protocol PlaybackProvider: Sendable {
  var id: ProviderID { get }
  /// The name the viewer sees («Кинопаб», «soap4.me»).
  var displayName: String { get }

  /// What this provider has for the title. Empty when it has nothing; throws only when it
  /// could not be asked (offline, signed out, the service is down).
  func offers(for title: TitleQuery) async throws -> [Offer]

  /// What the player opens for one of this provider's own offers.
  func playback(of offer: Offer, target: PlayTarget) async throws -> PlaybackRequest
}

/// **What the player opens**: one stream and what it needs to play it.
public struct PlaybackRequest: Hashable, Sendable {
  public struct Subtitle: Hashable, Sendable {
    public let url: URL
    /// ISO 639-1.
    public let language: String?
    public let label: String?

    public init(url: URL, language: String? = nil, label: String? = nil) {
      self.url = url
      self.language = language
      self.label = label
    }
  }

  public let offer: Offer
  public let target: PlayTarget
  public let url: URL
  /// The same video by other ways, tried in order when `url` does not start (kino.pub's
  /// CDN links behind its own manifest host).
  public var alternates: [URL]
  /// HTTP headers the stream needs (a referer, a token).
  public var headers: [String: String]
  /// Subtitles outside the stream; the ones inside an HLS manifest are the player's.
  public var subtitles: [Subtitle]

  public init(offer: Offer, target: PlayTarget, url: URL, alternates: [URL] = [],
              headers: [String: String] = [:], subtitles: [Subtitle] = []) {
    self.offer = offer
    self.target = target
    self.url = url
    self.alternates = alternates
    self.headers = headers
    self.subtitles = subtitles
  }
}

/// **A tracker** of what the viewer watched: Trakt, MyShows, Simkl. Marks go out to every
/// tracker the viewer connected; the app's own store stays the truth on the device.
public protocol Tracker: Sendable {
  var id: ProviderID { get }
  var displayName: String { get }

  func markWatched(_ title: TitleQuery, target: PlayTarget, at date: Date) async throws
  func markUnwatched(_ title: TitleQuery, target: PlayTarget) async throws
}
