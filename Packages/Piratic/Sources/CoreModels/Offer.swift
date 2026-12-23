import Foundation

/// **Where and how a title can be watched**: one provider's answer for one title. The
/// JustWatch-shaped model of the product (Sasha, 2026-11-29: kino.pub is one playback
/// provider among many). «Где смотреть», the Play button and the player's «other sources»
/// all read offers; none of them reads a provider's payload.
public struct Offer: Hashable, Codable, Sendable, Identifiable {
  /// How the viewer gets in.
  public enum Access: String, Hashable, Codable, Sendable, CaseIterable {
    /// Plays in our player from a source the viewer has connected (Кинопаб, soap4.me…).
    case inApp
    /// A subscription service's app or site.
    case subscription
    case free
    case ads
    case rent
    case buy
    /// No known page: a search for the title on the service (VK Видео, Rutube), which
    /// often has it uploaded.
    case search
    /// The title's own site (a channel's, a studio's), not a service.
    case site

    /// Best first, the order «Где смотреть» lists a provider's ways in.
    public var rank: Int {
      switch self {
      case .inApp: 0
      case .subscription: 1
      case .free: 2
      case .ads: 3
      case .rent: 4
      case .buy: 5
      case .site: 6
      case .search: 7
      }
    }
  }

  /// Picture quality the offer is known to have. Empty when the provider doesn't say.
  public enum Quality: String, Hashable, Codable, Sendable, CaseIterable, Comparable {
    case sd, hd, fullHD, uhd

    public static func < (lhs: Quality, rhs: Quality) -> Bool {
      allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
  }

  public let provider: ProviderID
  /// The title's key **in the provider's own terms** (kino.pub item id, soap4.me slug,
  /// Filmix id). Opaque to everyone but that provider; the provider gets it back to play.
  public let key: String
  public var access: [Access]
  public var qualities: Set<Quality>
  /// ISO 639-1 codes of the audio tracks, when known.
  public var audioLanguages: [String]
  /// ISO 3166 codes where the offer holds; empty = everywhere the provider works.
  public var countries: [String]
  /// As the service writes it («299 ₽»): only for rent and buy.
  public var price: String?
  /// A page to open outside the app. `nil` for an in-app offer.
  public var url: URL?

  public var id: String { "\(provider.rawValue):\(key)" }

  public init(provider: ProviderID, key: String, access: [Access], qualities: Set<Quality> = [],
              audioLanguages: [String] = [], countries: [String] = [], price: String? = nil,
              url: URL? = nil) {
    self.provider = provider
    self.key = key
    self.access = access.sorted { $0.rank < $1.rank }
    self.qualities = qualities
    self.audioLanguages = audioLanguages
    self.countries = countries
    self.price = price
    self.url = url
  }

  /// Plays in our own player.
  public var playsInApp: Bool { access.contains(.inApp) }

  /// The best way in this offer has.
  public var bestAccess: Access? { access.first }

  /// Whether the offer holds in a country (empty `countries` holds everywhere).
  public func holds(in country: String?) -> Bool {
    guard let country, !countries.isEmpty else { return true }
    return countries.contains { $0.caseInsensitiveCompare(country) == .orderedSame }
  }
}
