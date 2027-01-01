import Foundation

/// **A source of playback**: Кинопаб, soap4.me, Filmix, Lampac — anything our player can
/// play from. Each lives in its own `Provider…` target and conforms here; features see only
/// this protocol, so a new source never touches a feature (plan, step 2).
///
/// Asked in three steps: has it got the film or the episode (`offers`), in which voices and
/// qualities (`streams`), and the address of the one picked (`playback`).
public protocol PlaybackProvider: Sendable {
  var id: ProviderID { get }
  /// The name the viewer sees («Кинопаб», «soap4.me»).
  var displayName: String { get }

  /// What this provider has for the film or the episode; `.title` of a series asks for the
  /// series. Empty when it has nothing; throws only when it could not be asked (offline,
  /// signed out, the service is down).
  func offers(for title: TitleQuery, target: PlayTarget) async throws -> [Offer]

  /// The files or voices it has for a film or an episode, in its own order; `.title` of a
  /// series is its first episode. Empty when it has nothing.
  func streams(for title: TitleQuery, target: PlayTarget) async throws -> [PlaybackStream]

  /// What the player opens for one of this provider's own streams.
  func playback(of stream: PlaybackStream) async throws -> PlaybackRequest
}

/// **One way a provider has to play a film or an episode**: a quality in a voice. Whatever a
/// provider does not say is nil, and nobody guesses it.
public struct PlaybackStream: Hashable, Sendable {
  public struct Voice: Hashable, Sendable {
    /// The provider's own, the same in every episode it has in this voice.
    public let id: String
    public let name: String?
    /// ISO 639-1.
    public let language: String?

    public init(id: String, name: String? = nil, language: String? = nil) {
      self.id = id
      self.name = name
      self.language = language
    }
  }

  public let provider: ProviderID
  /// The file **in the provider's own terms**; it gets it back to play.
  public let key: String
  public let target: PlayTarget
  /// Known before the viewer picks; nil when the provider is asked for it at play.
  public var url: URL?
  /// HTTP headers the video needs.
  public var headers: [String: String]
  public var quality: Offer.Quality?
  public var voice: Voice?
  public var subtitles: [PlaybackRequest.Subtitle]
  /// Bytes.
  public var size: Int64?
  /// The provider's own words, short and long, when they are all it says.
  public var name: String?
  public var details: String?
  /// The same in two episodes' streams: the next episode goes on with this one's kind.
  public var group: String?

  public init(provider: ProviderID, key: String, target: PlayTarget, url: URL? = nil,
              headers: [String: String] = [:], quality: Offer.Quality? = nil, voice: Voice? = nil,
              subtitles: [PlaybackRequest.Subtitle] = [], size: Int64? = nil, name: String? = nil,
              details: String? = nil, group: String? = nil) {
    self.provider = provider
    self.key = key
    self.target = target
    self.url = url
    self.headers = headers
    self.quality = quality
    self.voice = voice
    self.subtitles = subtitles
    self.size = size
    self.name = name
    self.details = details
    self.group = group
  }
}

/// **What the player opens**: one stream and what it needs to play it.
public struct PlaybackRequest: Hashable, Sendable {
  public struct Subtitle: Hashable, Sendable {
    public let url: URL
    /// ISO 639-1.
    public let language: String?
    public let label: String?
    /// Made by speech recognition, not by a person.
    public let isAutomatic: Bool

    public init(url: URL, language: String? = nil, label: String? = nil, isAutomatic: Bool = false) {
      self.url = url
      self.language = language
      self.label = label
      self.isAutomatic = isAutomatic
    }
  }

  /// What plays: the stream asked for, or the one the provider chose for it.
  public let stream: PlaybackStream
  public let url: URL
  /// The same video by other ways, tried in order when `url` does not start (kino.pub's
  /// CDN links behind its own manifest host).
  public var alternates: [URL]
  /// Whether `url` is an HLS playlist; nil when only the link tells.
  public var isHLS: Bool?
  /// HTTP headers the stream needs (a referer, a token).
  public var headers: [String: String]
  /// Subtitles outside the stream; the ones inside an HLS manifest are the player's.
  public var subtitles: [Subtitle]
  /// Where the provider says the viewer stopped, seconds.
  public var resumeAt: TimeInterval?
  /// The provider's name of the film or the episode.
  public var title: String?

  public init(stream: PlaybackStream, url: URL, alternates: [URL] = [], isHLS: Bool? = nil,
              headers: [String: String] = [:], subtitles: [Subtitle] = [], resumeAt: TimeInterval? = nil, title: String? = nil) {
    self.stream = stream
    self.url = url
    self.alternates = alternates
    self.isHLS = isHLS
    self.headers = headers
    self.subtitles = subtitles
    self.resumeAt = resumeAt
    self.title = title
  }
}
