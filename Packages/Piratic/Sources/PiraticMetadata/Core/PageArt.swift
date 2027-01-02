import Foundation
import PiraticLogging

/// A page that is not a title's and can have a logo and a wide picture of its own, chosen by the
/// admin (workers/tmdb-proxy/src/pageart.js).
public struct PageArtSubject: Hashable, Sendable {
  public enum Kind: String, Sendable {
    case company, network, list
    case kinopubCollection = "kinopub-collection"
    case tmdbCollection = "tmdb-collection"
  }

  public let kind: Kind
  /// A-Z a-z 0-9 _ . : - only, 120 characters at most.
  public let id: String

  public init(kind: Kind, id: String) {
    self.kind = kind
    self.id = id
  }

  /// `company/2`, as the worker names it.
  public var key: String { "\(kind.rawValue)/\(id)" }
}

public enum PageArtSlot: String, CaseIterable, Sendable {
  case logo, picture
}

/// A picture chosen for a page, or one to choose.
public struct PageArtFile: Codable, Hashable, Sendable, Identifiable {
  public let url: String
  public let width: Int?
  public let height: Int?
  /// `tmdb` or `upload`; only among those to choose from.
  public let source: String?
  /// Whose picture it is: a film of the studio.
  public let title: String?

  public var id: String { url }

  public init(url: String, width: Int? = nil, height: Int? = nil, source: String? = nil, title: String? = nil) {
    self.url = url
    self.width = width
    self.height = height
    self.source = source
    self.title = title
  }

  /// One file under any of TMDB's widths and hosts; another source's is its whole address.
  public var fileKey: String { Self.fileKey(url) }

  public static func fileKey(_ url: String) -> String {
    guard let parsed = URL(string: url), parsed.path.hasPrefix("/t/p/") else { return url }
    return (parsed.lastPathComponent as NSString).deletingPathExtension
  }
}

/// What was chosen for one page. A place nobody touched is nil.
public struct PageArt: Codable, Equatable, Sendable {
  public var logo: PageArtFile?
  public var picture: PageArtFile?

  public init(logo: PageArtFile? = nil, picture: PageArtFile? = nil) {
    self.logo = logo
    self.picture = picture
  }

  public subscript(slot: PageArtSlot) -> PageArtFile? {
    get { slot == .logo ? logo : picture }
    set { if slot == .logo { logo = newValue } else { picture = newValue } }
  }

  public var isEmpty: Bool { logo == nil && picture == nil }

  /// Every page's, by `PageArtSubject.key`. Nil when the worker did not answer.
  public static func all(worker: URL, session: URLSession = .shared) async -> [String: PageArt]? {
    var request = URLRequest(url: worker.appending(path: "v1/page-art"))
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.timeoutInterval = 15
    guard let (data, response) = try? await session.resolvedData(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return decoded(data)
  }

  static func decoded(_ data: Data) -> [String: PageArt]? {
    struct Body: Decodable { let art: [String: PageArt] }
    return (try? JSONDecoder().decode(Body.self, from: data))?.art
  }
}

/// What there is to choose from for a page.
public struct PageArtCatalog: Decodable, Sendable {
  public let logo: [PageArtFile]
  public let picture: [PageArtFile]
  /// The places whose source did not answer: an empty list is then not «there are none».
  public let failed: [String]?

  public init(logo: [PageArtFile], picture: [PageArtFile], failed: [String]? = nil) {
    self.logo = logo
    self.picture = picture
    self.failed = failed
  }

  public subscript(slot: PageArtSlot) -> [PageArtFile] { slot == .logo ? logo : picture }
}
