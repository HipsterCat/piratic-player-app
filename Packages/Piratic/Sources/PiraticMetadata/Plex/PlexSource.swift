import Foundation
import PiraticMedia
import Synchronization

/// The viewer's Plex sign-in: the account token and the app's own client id. Nil token
/// while nobody is signed in.
public protocol PlexAccessProviding: Sendable {
  func plexToken() -> String?
  var plexClientIdentifier: String { get }
}

/// Plex's cloud catalogue (Discover) as a metadata source, with the viewer's Plex account:
/// artwork, title facts, credits, reviews, relayed ratings and Common Sense Media.
///
/// Every call needs an account token (anonymous calls answer 401, measured 2026-11-09).
/// Three calls on a miss, kept for a day: `matches` by IMDb or TMDB guid on
/// metadata.provider.plex.tv gives the Plex id (24 hex characters); the item on
/// discover.provider.plex.tv (Plozz: metadata.provider's item reads moved there); and
/// Common Sense's full entry, which stayed on metadata.provider. The endpoints are the
/// ones Rivulet and Plozz use; Plex does not document them (Sasha, 2026-11-09).
public final class PlexSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .plex

  public var isConfigured: Bool { access.plexToken() != nil }

  public static let metadataHost = URL(string: "https://metadata.provider.plex.tv")!
  public static let discoverHost = URL(string: "https://discover.provider.plex.tv")!

  private let access: PlexAccessProviding
  private let session: URLSession
  private let cache: MetadataCache

  /// The token Plex refused Common Sense Media with (a Plex Pass feature). Not asked again
  /// with it this launch: the 401 took 0.4–2.5 s on every title page (2026-12-25).
  private let commonSenseRefused = Mutex<String?>(nil)

  private static let ttl: TimeInterval = 60 * 60 * 24

  public init(access: PlexAccessProviding,
              session: URLSession = .shared,
              cache: MetadataCache = MetadataCache()) {
    self.access = access
    self.session = session
    self.cache = cache
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard let token = access.plexToken() else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    meta.attribution.insert(.plex)
    guard let guid = Self.matchGUID(for: identity) else {
      meta.debugLog = [SourceDebugEntry(source: .plex, endpoint: "matches", url: "(no IMDb or TMDB id on this title)",
                                        proxied: false, succeeded: false,
                                        responseBody: "Skipped — no IMDb or TMDB id.")]
      return meta
    }
    let type = identity.isSeries ? "2" : "1"
    var matches = URLComponents(url: Self.metadataHost.appending(path: "library/metadata/matches"),
                                resolvingAgainstBaseURL: false)!
    matches.queryItems = [URLQueryItem(name: "type", value: type),
                          URLQueryItem(name: "guid", value: guid)]
    guard let match = await get(matches.url!, key: "plex/match/\(type)/\(guid)", token: token,
                                endpoint: "matches", into: &meta),
          let item = try? JSONDecoder().decode(PlexContainerDTO.self, from: match).mediaContainer?.metadata?.first,
          let ratingKey = item.ratingKey, !ratingKey.isEmpty else {
      return meta
    }

    var detail = URLComponents(url: Self.discoverHost.appending(path: "library/metadata/\(ratingKey)"),
                               resolvingAgainstBaseURL: false)!
    detail.queryItems = [URLQueryItem(name: "includeGuids", value: "1"),
                         URLQueryItem(name: "includeReviews", value: "1")]
    let full = await get(detail.url!, key: "plex/item/\(ratingKey)", token: token, endpoint: "metadata", into: &meta)
      .flatMap { try? JSONDecoder().decode(PlexContainerDTO.self, from: $0).mediaContainer?.metadata?.first }
    Self.apply(full ?? item, to: &meta, isSeries: identity.isSeries)
    if full != nil {
      var matchMetadata = TitleMetadata()
      Self.apply(item, to: &matchMetadata, isSeries: identity.isSeries)
      let advisory = meta.commonSense?.richer(than: matchMetadata.commonSense) ?? matchMetadata.commonSense
      meta.merge(matchMetadata)
      meta.commonSense = advisory
    }
    meta.plexID = ratingKey
    meta.fragments = [Self.fragment(meta, full: full, match: item, isSeries: identity.isSeries)]

    guard commonSenseRefused.withLock({ $0 }) != token else { return meta }
    let csmURL = Self.metadataHost.appending(path: "library/metadata/\(ratingKey)/commonsensemedia")
    if let data = await get(csmURL, key: "plex/csm/\(ratingKey)", token: token, endpoint: "commonsensemedia",
                            into: &meta, onStatus: { [self] code in
                              if code == 401 || code == 403 { commonSenseRefused.withLock { $0 = token } }
                            }),
       let container = try? JSONDecoder().decode(PlexContainerDTO.self, from: data).mediaContainer,
       let csm = container.commonSenseMedia?.first ?? container.metadata?.first?.commonSenseMedia?.first {
      if let full = Self.commonSense(csm) { meta.commonSense = full.richer(than: meta.commonSense) }
    }
    return meta
  }

  // MARK: - Mapping

  static func matchGUID(for identity: MediaIdentity) -> String? {
    if let imdb = identity.imdb, imdb.hasPrefix("tt"), (Int(imdb.dropFirst(2)) ?? 0) > 0 {
      return "imdb://\(imdb)"
    }
    let prefix = identity.isSeries ? "tv/" : "movie/"
    guard let key = identity.linkedTMDB, key.hasPrefix(prefix),
          let id = Int(key.dropFirst(prefix.count)), id > 0 else { return nil }
    return "tmdb://\(id)"
  }

  static func apply(_ item: PlexMetadataDTO, to meta: inout TitleMetadata, isSeries: Bool = false) {
    let images = item.images + item.originalImages
    func artwork(_ type: String, fallback: String?) -> URL? {
      images.lazy.filter { $0.type == type }.compactMap { publicURL($0.url) }.first ?? publicURL(fallback)
    }

    meta.artwork = Artwork(titleLogo: artwork("clearLogo", fallback: item.clearLogo),
                           poster: artwork("coverPoster", fallback: item.thumb),
                           backdrop: artwork("background", fallback: item.art))
    let defaultPicture = publicURL(item.art ?? item.thumb)
    if let defaultPicture, let palette = item.colors {
      meta.artworkColors[defaultPicture] = palette.rawValue
    }
    for image in images {
      if let url = publicURL(image.url), let palette = image.colors,
         meta.artworkColors[url] == nil {
        meta.artworkColors[url] = palette.rawValue
      }
    }
    for credit in item.roles + item.directors + item.writers + item.producers {
      if let photo = publicURL(credit.thumb), let palette = credit.colors,
         meta.artworkColors[photo] == nil {
        meta.artworkColors[photo] = palette.rawValue
      }
    }
    meta.localizedName = text(item.title)
    meta.originalName = text(item.originalTitle)
    meta.overview = text(item.summary)
    meta.tagline = text(item.tagline)
    if let duration = item.duration, duration >= 60_000 { meta.runtime = duration / 60_000 }
    let premiere = item.originallyAvailableAt.flatMap {
      try? Date($0, strategy: Date.ISO8601FormatStyle().year().month().day().dateSeparator(.dash))
    }
    if isSeries { meta.firstAirDate = premiere }
    else { meta.releaseDate = premiere }

    var genreIDs = Set<String>()
    meta.genres = item.genres.compactMap { text($0.tag) }
      .map { GenreVocabulary.named($0, source: .plex, domain: .video) }
      .filter { genreIDs.insert($0.id).inserted }
    var countryCodes = Set<String>()
    meta.productionCountries = item.countries.compactMap { text($0.tag).flatMap(CountryName.isoCode) }
      .filter { countryCodes.insert($0).inserted }
    let studios = companies(item.studios.map(\.tag) + [item.studio])
    if isSeries {
      meta.productionCompanies = companies(item.networks.map(\.tag))
      meta.studios = studios
    } else {
      meta.productionCompanies = studios
    }
    meta.cast = credits(item.roles, department: "Acting")
    meta.crew = credits(item.directors, department: "Directing", defaultRole: "Director")
      + credits(item.writers, department: "Writing", defaultRole: "Writer")
      + credits(item.producers, department: "Production", defaultRole: "Producer")
    meta.reviews = item.reviews.compactMap { review in
      guard let author = text(review.tag), let body = text(review.text) else { return nil }
      let image = review.image ?? ""
      let sentiment = image.hasSuffix(".fresh") ? "POSITIVE" : image.hasSuffix(".rotten") ? "NEGATIVE" : nil
      return Review(author: author, title: "", body: body, sentiment: sentiment, source: .plex,
                    pageURL: publicURL(review.link), publication: text(review.source))
    }

    meta.plexID = item.ratingKey
    if let rating = text(item.contentRating) { meta.ageRating = rating }
    var external: [ExternalRating] = []
    let ratings = item.ratings + [
      .init(image: item.ratingImage, type: "critic", value: item.rating),
      .init(image: item.audienceRatingImage, type: "audience", value: item.audienceRating)
    ]
    for rating in ratings {
      guard let value = rating.value, value > 0, value <= 10 else { continue }
      let image = rating.image ?? ""
      if image.hasPrefix("imdb://"), meta.relayedIMDbRating == nil, let votes = item.imdbRatingCount, votes > 0 {
        meta.relayedIMDbRating = value
        meta.relayedIMDbVotes = votes
      } else if image.hasPrefix("themoviedb://"), meta.tmdbRating == nil {
        meta.tmdbRating = value
      } else if image.hasPrefix("rottentomatoes://") {
        // Plex keeps Rotten Tomatoes on 0…10; the app's Tomatometer is a percentage.
        let kind: ExternalRating.Kind = rating.type == "audience" ? .rottenTomatoesAudience : .rottenTomatoes
        if !external.contains(where: { $0.kind == kind }) {
          external.append(ExternalRating(kind: kind, value: (value * 10).rounded()))
        }
      }
    }
    meta.externalRatings = external
    if let csm = item.commonSenseMedia?.first, let summary = commonSense(csm) {
      meta.commonSense = summary
    }
    if let page = publicURL(item.publicPagesURL) {
      meta.externalLinks = [ExternalLink(site: .plex, url: page)]
    }
  }

  private static func publicURL(_ raw: String?) -> URL? {
    guard let raw = text(raw), let url = URLComponents(string: raw),
          url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
          url.user == nil, url.password == nil,
          url.queryItems?.contains(where: { $0.name.lowercased() == "x-plex-token" }) != true else { return nil }
    return url.url
  }

  private static func companies(_ names: [String?]) -> [ProductionCompany] {
    var seen = Set<String>()
    return names.compactMap(text).filter { seen.insert($0).inserted }.map { ProductionCompany(name: $0) }
  }

  private static func credits(_ people: [PlexMetadataDTO.Tag], department: String,
                              defaultRole: String? = nil) -> [CastMember] {
    var seen = Set<String>()
    return people.compactMap { person in
      guard let name = text(person.tag), seen.insert(name).inserted else { return nil }
      return CastMember(name: name, character: text(person.role) ?? defaultRole,
                        photo: publicURL(person.thumb), department: department, order: person.order)
    }
  }

  private static func fragment(_ meta: TitleMetadata, full: PlexMetadataDTO?, match: PlexMetadataDTO,
                               isSeries: Bool) -> MediaFragment {
    MediaFragment(.plex, isSeries ? .show : .movie) { entity in
      var namespaces = Set<ExternalID.Namespace>()
      entity.ids = ((full?.guids ?? []) + match.guids).compactMap { guid in
        guard let parts = guid.id?.split(separator: ":", maxSplits: 1), parts.count == 2,
              let namespace = ExternalID.Namespace(rawValue: String(parts[0])),
              [.imdb, .tmdb, .tvdb].contains(namespace), parts[1].hasPrefix("//"),
              parts[1].count > 2, namespaces.insert(namespace).inserted else { return nil }
        return ExternalID(namespace, String(parts[1].dropFirst(2)))
      }
      entity.title = meta.localizedName
      entity.originalTitle = meta.originalName
      entity.synopsis = Synopsis(full: meta.overview, tagline: meta.tagline)
      entity.genres = meta.genres
      entity.countries = meta.productionCountries
      let premiere = isSeries ? meta.firstAirDate : meta.releaseDate
      entity.release = premiere.map(ReleaseDate.init(date:))
        ?? (full?.year ?? match.year).flatMap(ReleaseDate.init(year:))
      entity.runtime = (full?.duration ?? match.duration).flatMap { $0 > 0 ? Double($0) / 1000 : nil }
      entity.contentRating = ContentRating(meta.ageRating)
      entity.artwork = ArtworkSet(poster: meta.artwork.poster, backdrop: meta.artwork.backdrop,
                                  logo: meta.artwork.titleLogo)
    }
  }

  static func commonSense(_ dto: PlexCommonSenseDTO) -> CommonSenseMedia? {
    let official = dto.ageRatings?.first { $0.type == "official" } ?? dto.ageRatings?.first
    let topics = (dto.topics ?? []).compactMap { topic -> CommonSenseMedia.Topic? in
      guard let label = text(topic.label) else { return nil }
      return CommonSenseMedia.Topic(label: label, rating: topic.rating ?? 0,
                                    isPositive: topic.positive ?? false, text: text(topic.tag))
    }
    let result = CommonSenseMedia(
      age: official?.age,
      stars: official?.rating,
      parentsAge: dto.ageRatings?.first { $0.type == "adult" }?.age,
      kidsAge: dto.ageRatings?.first { $0.type == "child" }?.age,
      oneLiner: text(dto.oneLiner),
      parentsNeedToKnow: text(dto.parentsNeedToKnow),
      anyGood: text(dto.anyGood),
      topics: topics,
      talkingPoints: (dto.talkingPoints ?? []).compactMap { text($0.tag) })
    return result.isEmpty ? nil : result
  }

  static func text(_ raw: String?) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    return raw
  }

  // MARK: - HTTP

  /// The body of a 200, cached a day; nil on anything else, with the reason in the log.
  /// A 404 is kept as a miss; a refused token or a network error is not kept.
  private func get(_ url: URL, key: String, token: String, endpoint: String,
                   into meta: inout TitleMetadata, onStatus: ((Int) -> Void)? = nil) async -> Data? {
    let start = ContinuousClock().now
    let status = StatusBox()
    let entry = await cache.deduped(key: key, ttl: Self.ttl) { [session, access] in
      var request = URLRequest(url: url, timeoutInterval: 12)
      request.setValue("application/json", forHTTPHeaderField: "Accept")
      request.setValue("KinoPub", forHTTPHeaderField: "X-Plex-Product")
      request.setValue(access.plexClientIdentifier, forHTTPHeaderField: "X-Plex-Client-Identifier")
      request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
      guard let (data, response) = try? await session.data(for: request) else { return nil }
      let code = (response as? HTTPURLResponse)?.statusCode ?? 0
      status.code = code
      if code == 200 { return MetadataCache.Entry(payload: data) }
      if code == 404 { return MetadataCache.Entry(payload: Data(), isNegative: true) }
      return nil
    }
    if let code = status.code { onStatus?(code) }
    let elapsed = MetadataTiming.milliseconds(since: start)
    let ok = entry.map { !$0.isNegative } ?? false
    let body: String
    if let entry, !entry.isNegative {
      body = String(data: entry.payload.prefix(32 * 1024), encoding: .utf8) ?? ""
    } else if entry != nil {
      body = "Plex does not know this title (404)."
    } else if let code = status.code {
      body = code == 401 || code == 403
        ? "HTTP \(code) — the Plex sign-in was refused (sign in again), or this needs Plex Pass."
        : "HTTP \(code)."
    } else {
      body = "No response — network error."
    }
    meta.debugLog.append(SourceDebugEntry(source: .plex, endpoint: endpoint, url: url.absoluteString,
                                          proxied: false, succeeded: ok, responseBody: body,
                                          elapsedMilliseconds: elapsed))
    return ok ? entry?.payload : nil
  }

  /// The HTTP status, out of the shared in-flight request.
  private final class StatusBox: Sendable {
    private let value = Mutex<Int?>(nil)

    var code: Int? {
      get { value.withLock { $0 } }
      set { value.withLock { $0 = newValue } }
    }
  }
}

// MARK: - DTO (Plex Discover / metadata provider, JSON with Accept: application/json)

struct PlexContainerDTO: Decodable {
  struct Container: Decodable {
    let metadata: [PlexMetadataDTO]?
    let commonSenseMedia: [PlexCommonSenseDTO]?

    enum CodingKeys: String, CodingKey {
      case metadata = "Metadata"
      case commonSenseMedia = "CommonSenseMedia"
    }
  }

  let mediaContainer: Container?

  enum CodingKeys: String, CodingKey {
    case mediaContainer = "MediaContainer"
  }
}

struct PlexMetadataDTO: Decodable {
  struct Rating: Decodable {
    let image: String?
    let type: String?
    let value: Double?

    enum CodingKeys: String, CodingKey { case image, type, value }

    init(image: String?, type: String?, value: Double?) {
      self.image = image
      self.type = type
      self.value = value
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      image = try? container.decode(String.self, forKey: .image)
      type = try? container.decode(String.self, forKey: .type)
      // A number on some titles, a string on others (Plozz).
      if let number = try? container.decode(Double.self, forKey: .value) {
        value = number
      } else {
        value = (try? container.decode(String.self, forKey: .value)).flatMap(Double.init)
      }
    }
  }

  struct Image: Decodable {
    let type: String?
    let url: String?
    let colors: PlexPalette?

    enum CodingKeys: String, CodingKey {
      case type, url
      case colors = "UltraBlurColors"
    }

    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      type = try? values.decode(String.self, forKey: .type)
      url = try? values.decode(String.self, forKey: .url)
      colors = PlexPalette.decode(from: values, key: .colors)
    }
  }

  struct Tag: Decodable {
    let tag: String?
    let role: String?
    let thumb: String?
    let order: Int?
    let colors: PlexPalette?

    enum CodingKeys: String, CodingKey {
      case tag, role, thumb, order
      case colors = "UltraBlurColors"
    }

    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      tag = try? values.decode(String.self, forKey: .tag)
      role = try? values.decode(String.self, forKey: .role)
      thumb = try? values.decode(String.self, forKey: .thumb)
      order = try? values.decode(Int.self, forKey: .order)
      colors = PlexPalette.decode(from: values, key: .colors)
    }
  }

  struct GUID: Decodable {
    let id: String?
  }

  struct ReviewDTO: Decodable {
    let tag: String?
    let text: String?
    let source: String?
    let link: String?
    let image: String?
  }

  let ratingKey: String?
  let contentRating: String?
  let publicPagesURL: String?
  let title: String?
  let originalTitle: String?
  let summary: String?
  let tagline: String?
  let originallyAvailableAt: String?
  let studio: String?
  let clearLogo: String?
  let thumb: String?
  let art: String?
  let ratingImage: String?
  let audienceRatingImage: String?
  let imdbRatingCount: Int?
  let year: Int?
  let duration: Int?
  let rating: Double?
  let audienceRating: Double?
  let ratings: [Rating]
  let colors: PlexPalette?
  let images: [Image]
  let originalImages: [Image]
  let genres: [Tag]
  let countries: [Tag]
  let roles: [Tag]
  let directors: [Tag]
  let writers: [Tag]
  let producers: [Tag]
  let studios: [Tag]
  let networks: [Tag]
  let guids: [GUID]
  let reviews: [ReviewDTO]
  let commonSenseMedia: [PlexCommonSenseDTO]?

  enum CodingKeys: String, CodingKey {
    case ratingKey, contentRating, publicPagesURL, title, originalTitle
    case summary, tagline, originallyAvailableAt, studio, clearLogo
    case thumb, art, ratingImage, audienceRatingImage, imdbRatingCount
    case year, duration, rating, audienceRating
    case ratings = "Rating"
    case colors = "UltraBlurColors"
    case images = "Image"
    case originalImages = "OriginalImage"
    case genres = "Genre"
    case countries = "Country"
    case roles = "Role"
    case directors = "Director"
    case writers = "Writer"
    case producers = "Producer"
    case studios = "Studio"
    case networks = "Network"
    case guids = "Guid"
    case reviews = "Review"
    case commonSenseMedia = "CommonSenseMedia"
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    func decode<T: Decodable>(_ key: CodingKeys) -> T? {
      try? container.decode(T.self, forKey: key)
    }
    ratingKey = decode(.ratingKey)
    contentRating = decode(.contentRating)
    publicPagesURL = decode(.publicPagesURL)
    title = decode(.title)
    originalTitle = decode(.originalTitle)
    summary = decode(.summary)
    tagline = decode(.tagline)
    originallyAvailableAt = decode(.originallyAvailableAt)
    studio = decode(.studio)
    clearLogo = decode(.clearLogo)
    thumb = decode(.thumb)
    art = decode(.art)
    ratingImage = decode(.ratingImage)
    audienceRatingImage = decode(.audienceRatingImage)
    imdbRatingCount = decode(.imdbRatingCount)
    year = decode(.year)
    duration = decode(.duration)
    rating = decode(.rating)
    audienceRating = decode(.audienceRating)
    ratings = decode(.ratings) ?? []
    colors = PlexPalette.decode(from: container, key: .colors)
    images = decode(.images) ?? []
    originalImages = decode(.originalImages) ?? []
    genres = decode(.genres) ?? []
    countries = decode(.countries) ?? []
    roles = decode(.roles) ?? []
    directors = decode(.directors) ?? []
    writers = decode(.writers) ?? []
    producers = decode(.producers) ?? []
    studios = decode(.studios) ?? []
    networks = decode(.networks) ?? []
    guids = decode(.guids) ?? []
    reviews = decode(.reviews) ?? []
    commonSenseMedia = decode(.commonSenseMedia)
  }
}

struct PlexPalette: Decodable {
  let rawValue: String

  enum CodingKeys: String, CodingKey { case topLeft, topRight, bottomLeft, bottomRight }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let keys: [CodingKeys] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
    let corners = try keys.map { key in
      let hex = try values.decode(String.self, forKey: key).lowercased()
      let rgb = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
      guard rgb.utf8.count == 6, rgb.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
      else {
        throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "Expected six hex digits.")
      }
      return rgb
    }
    rawValue = corners.joined(separator: ",")
  }

  static func decode<Key: CodingKey>(from values: KeyedDecodingContainer<Key>, key: Key) -> Self? {
    (try? values.decode(Self.self, forKey: key)) ?? (try? values.decode([Self].self, forKey: key))?.first
  }
}

struct PlexCommonSenseDTO: Decodable {
  struct AgeRating: Decodable {
    let age: Int?
    let rating: Double?
    let type: String?

    enum CodingKeys: String, CodingKey { case age, rating, type }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      age = (try? container.decode(Int.self, forKey: .age))
        ?? (try? container.decode(String.self, forKey: .age)).flatMap { Int($0.filter(\.isNumber)) }
      rating = try? container.decode(Double.self, forKey: .rating)
      type = try? container.decode(String.self, forKey: .type)
    }
  }

  struct Topic: Decodable {
    let label: String?
    let positive: Bool?
    let rating: Double?
    let tag: String?
  }

  struct Tag: Decodable {
    let tag: String?
  }

  let oneLiner: String?
  let parentsNeedToKnow: String?
  let anyGood: String?
  let ageRatings: [AgeRating]?
  let topics: [Topic]?
  let talkingPoints: [Tag]?

  enum CodingKeys: String, CodingKey {
    case oneLiner, parentsNeedToKnow, anyGood
    case ageRatings = "AgeRating"
    case topics = "ParentalAdvisoryTopic"
    case talkingPoints = "TalkingPoint"
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    oneLiner = try? container.decode(String.self, forKey: .oneLiner)
    parentsNeedToKnow = try? container.decode(String.self, forKey: .parentsNeedToKnow)
    anyGood = try? container.decode(String.self, forKey: .anyGood)
    ageRatings = try? container.decode([AgeRating].self, forKey: .ageRatings)
    topics = try? container.decode([Topic].self, forKey: .topics)
    talkingPoints = try? container.decode([Tag].self, forKey: .talkingPoints)
  }
}
