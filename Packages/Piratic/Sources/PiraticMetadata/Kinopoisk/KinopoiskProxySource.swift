import Foundation

/// Keyless Kinopoisk extras via the public `kpapp.link` proxy — the same path the
/// dungeon-master-xx community fork uses. Always configured: no user API key, no
/// Settings UI. Fills facts / stills / cast character names / reviews when the
/// keyed `KinopoiskSource` isn't set up (or as a gap-filler if it fails).
///
/// Endpoints (verified live, no auth):
///   `https://kpapp.link/kpapi/films/<kinopoiskId>/{facts,reviews,staff,images}`
///
/// Every field the four return, what we take and what we leave:
/// `docs/providers/kinopoisk-proxy.md`.
public final class KinopoiskProxySource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .kinopoiskProxy

  public var isConfigured: Bool { true }

  private let client: MetadataHTTPClient
  private let cache: MetadataCache
  private let baseURL: String
  /// The full staff list. Off on the `/v2/title` path: the card already names who to draw,
  /// and this call is the heavy one. The current TMDB path still asks for it.
  private let includeStaff: Bool
  /// Our worker, asked first for the first page of reviews: it reads them from Kinopoisk
  /// itself, where kpapp.link's API lags by days (0 for a film whose page showed 2, Sasha
  /// 2026-12-30). For later pages it stands behind kpapp.link. nil leaves kpapp.link alone.
  private let reviewsWorker: URL?

  private static let ttl: TimeInterval = 60 * 60 * 24 * 30
  /// Reviews keep coming, on a new film by the hour.
  private static let reviewsTTL: TimeInterval = 60 * 60 * 6
  /// "None" is asked again on the next look, not on every step inside one page.
  private static let noReviewsTTL: TimeInterval = 60 * 15
  private static let reviewsPageSize = 20

  public init(
    client: MetadataHTTPClient = MetadataHTTPClient(),
    cache: MetadataCache = MetadataCache(),
    baseURL: String = "https://kpapp.link/kpapi/films",
    includeStaff: Bool = false,
    reviewsWorker: URL? = nil
  ) {
    self.client = client
    self.cache = cache
    self.baseURL = baseURL
    self.includeStaff = includeStaff
    self.reviewsWorker = reviewsWorker
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    try await titleMetadata(for: identity, includeStaff: includeStaff)
  }

  /// `includeStaff` overrides the instance default for one call. The v2 comparison
  /// uses the same source the page already has, with staff left off.
  public func titleMetadata(for identity: MediaIdentity, includeStaff: Bool) async throws -> TitleMetadata? {
    guard let filmId = identity.kinopoisk, filmId > 0 else { return nil }

    async let factsPart = fetchFacts(filmId: filmId)
    async let imagesPart = fetchImages(filmId: filmId)
    async let reviewsPart = fetchReviews(filmId: filmId)

    var meta = TitleMetadata()
    meta.attribution.insert(.kinopoiskProxy)
    meta.merge(await factsPart)
    meta.merge(await imagesPart)
    meta.merge(await reviewsPart)
    if includeStaff {
      meta.merge(await fetchStaff(filmId: filmId))
    }
    return meta
  }

  // MARK: - Endpoints

  private func fetchFacts(filmId: Int) async -> TitleMetadata {
    var part = TitleMetadata()
    let (items, debug) = await fetch([ProxyFact].self, filmId: filmId, resource: "facts")
    part.debugLog = [debug]
    part.facts = Fact.unique((items ?? []).compactMap { item in
      let text = KinopoiskSource.stripHTML(item.text)
      guard !text.isEmpty else { return nil }
      return Fact(text: text, isSpoiler: item.spoiler ?? false)
    })
    return part
  }

  private func fetchImages(filmId: Int) async -> TitleMetadata {
    var part = TitleMetadata()
    let (items, debug) = await fetch([ProxyImage].self, filmId: filmId, resource: "images")
    part.debugLog = [debug]
    part.stills = (items ?? []).compactMap { item in
      guard let urlString = item.imageUrl, let url = URL(string: urlString) else { return nil }
      return StillImage(url: url, previewURL: item.previewUrl.flatMap(URL.init(string:)), source: "Кинопоиск")
    }
    return part
  }

  private func fetchStaff(filmId: Int) async -> TitleMetadata {
    var part = TitleMetadata()
    let (items, debug) = await fetchStaffMembers(filmId: filmId)
    part.debugLog = [debug]
    let members = items ?? []
    part.cast = members.compactMap { member in
      guard (member.professionKey ?? "").uppercased() == "ACTOR" else { return nil }
      let name = member.displayName
      guard !name.isEmpty else { return nil }
      return CastMember(
        name: name,
        localizedName: member.nameRu,
        character: member.description,
        photo: member.posterUrl.flatMap(\.nonPlaceholderImageURL),
        department: "Acting"
      )
    }
    return part
  }

  /// Kinopoisk's first page of reviews with its counts, alone: for the ratings page of a title
  /// whose page did not load them.
  public func reviewsPart(filmId: Int) async -> TitleMetadata {
    await fetchReviews(filmId: filmId)
  }

  private func fetchReviews(filmId: Int) async -> TitleMetadata {
    var part = TitleMetadata()
    let (page, debug) = await fetchReviewsPage(filmId: filmId)
    part.debugLog = [debug]
    part.reviews = Self.reviews(from: page?.items ?? [])
    if let page {
      let summary = ReviewsSummary(
        total: max(0, page.total ?? 0),
        positive: max(0, page.totalPositiveReviews ?? 0),
        negative: max(0, page.totalNegativeReviews ?? 0),
        neutral: max(0, page.totalNeutralReviews ?? 0)
      )
      part.reviewsSummary = summary.isEmpty ? nil : summary
      if let total = page.total, total > 0 { part.reviewTotals[.kinopoisk] = total }
    }
    return part
  }

  private static func reviews(from items: [ProxyReview]) -> [Review] {
    items.compactMap { item in
      let author = (item.author ?? "").trimmingCharacters(in: .whitespaces)
      let body = KinopoiskSource.stripHTML(item.description ?? "")
      guard !author.isEmpty, !body.isEmpty else { return nil }
      return Review(
        author: author,
        title: KinopoiskSource.stripHTML(item.title ?? ""),
        body: body,
        sentiment: item.type,
        date: item.date,
        postedAt: item.date.flatMap(Self.parseTimestamp),
        helpfulVotes: max(0, item.positiveRating ?? 0),
        unhelpfulVotes: max(0, item.negativeRating ?? 0),
        sourceId: item.kinopoiskId
      )
    }
  }

  /// Page `page` (from 1, twenty a page) of a film's reviews, newest first as the title
  /// page's first one: the reviews list pages on with it (`?page=`, probed 2026-11-30:
  /// 384 reviews in 20 pages of 20).
  public func reviewPage(filmId: Int, page: Int) async throws -> ReviewPage {
    guard let url = URL(string: "\(baseURL)/\(filmId)/reviews?page=\(max(page, 1))") else {
      throw MetadataError.decodingFailed
    }
    let dto: ProxyReviewsPage
    do {
      dto = try await client.get(ProxyReviewsPage.self, url: url)
    } catch {
      // 404 is an answer: no such film.
      guard error as? MetadataError != .httpStatus(404), !Task.isCancelled,
            let fallback = workerReviewsURL(filmId: filmId, page: max(page, 1)) else { throw error }
      dto = try await client.get(ProxyReviewsPage.self, url: fallback)
    }
    let pages = dto.totalPages ?? page
    return ReviewPage(reviews: Self.reviews(from: dto.items),
                      next: page < pages && !dto.items.isEmpty ? page + 1 : nil,
                      total: dto.total)
  }

  private func workerReviewsURL(filmId: Int, page: Int) -> URL? {
    reviewsWorker?.appending(path: "v1/kinopoisk/\(filmId)/reviews")
      .appending(queryItems: [URLQueryItem(name: "page", value: String(page))])
  }

  /// `2022-02-18T21:51:09` — no zone offset, so there is no instant to recover. We
  /// read it in the **current** calendar's zone, which keeps the wall-clock date the
  /// author's page shows; anything else shifts the printed day by the offset.
  private static let timestampFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return formatter
  }()

  private static func parseTimestamp(_ raw: String) -> Date? {
    timestampFormatter.date(from: raw)
  }

  // MARK: - Network

  private struct ItemsEnvelope<T: Decodable & Sendable>: Decodable, Sendable {
    let items: [T]
  }

  private struct ProxyFact: Decodable, Sendable {
    let text: String
    let type: String?
    let spoiler: Bool?
  }

  private struct ProxyImage: Decodable, Sendable {
    let imageUrl: String?
    let previewUrl: String?
  }

  private struct ProxyStaff: Decodable, Sendable {
    let staffId: Int?
    let nameRu: String?
    let nameEn: String?
    let description: String?
    let posterUrl: String?
    let professionKey: String?

    var displayName: String {
      let ru = (nameRu ?? "").trimmingCharacters(in: .whitespaces)
      if !ru.isEmpty { return ru }
      return (nameEn ?? "").trimmingCharacters(in: .whitespaces)
    }
  }

  private struct ProxyReview: Decodable, Sendable {
    let kinopoiskId: Int?
    let type: String?
    let date: String?
    let author: String?
    let title: String?
    let description: String?
    /// "Useful / not useful" tallies, not the review's sentiment.
    let positiveRating: Int?
    let negativeRating: Int?
  }

  /// `items` is one page of `totalPages`; the title page reads the first, the reviews
  /// list the rest (`reviewPage`).
  private struct ProxyReviewsPage: Decodable, Sendable {
    let total: Int?
    let totalPages: Int?
    let totalPositiveReviews: Int?
    let totalNegativeReviews: Int?
    let totalNeutralReviews: Int?
    let items: [ProxyReview]
  }

  private func fetch<T: Decodable & Sendable>(
    _ type: [T].Type,
    filmId: Int,
    resource: String
  ) async -> ([T]?, SourceDebugEntry) {
    let urlString = "\(baseURL)/\(filmId)/\(resource)"
    let key = "kinopoiskProxy/\(resource)/\(filmId)"
    let started = ContinuousClock().now
    let entry = await cache.deduped(key: key, ttl: Self.ttl) { [self] in
      await getAndCache(urlString: urlString, type: ItemsEnvelope<T>.self)
    }
    let debug = SourceDebugEntry(
      source: .kinopoiskProxy,
      endpoint: resource,
      url: urlString,
      proxied: true,
      succeeded: entry != nil && !(entry?.isNegative ?? true),
      responseBody: entry.map { String(data: $0.payload.prefix(8_192), encoding: .utf8) ?? "" } ?? "",
      elapsedMilliseconds: MetadataTiming.milliseconds(since: started)
    )
    guard let entry, !entry.isNegative else { return (nil, debug) }
    let decoded = try? client.decode(ItemsEnvelope<T>.self, from: entry.payload)
    return (decoded?.items, debug)
  }

  private func fetchStaffMembers(filmId: Int) async -> ([ProxyStaff]?, SourceDebugEntry) {
    let urlString = "\(baseURL)/\(filmId)/staff"
    let key = "kinopoiskProxy/staff/\(filmId)"
    let started = ContinuousClock().now
    let entry = await cache.deduped(key: key, ttl: Self.ttl) { [self] in
      await getAndCache(urlString: urlString, type: [ProxyStaff].self)
    }
    let debug = SourceDebugEntry(
      source: .kinopoiskProxy,
      endpoint: "staff",
      url: urlString,
      proxied: true,
      succeeded: entry != nil && !(entry?.isNegative ?? true),
      responseBody: entry.map { String(data: $0.payload.prefix(8_192), encoding: .utf8) ?? "" } ?? "",
      elapsedMilliseconds: MetadataTiming.milliseconds(since: started)
    )
    guard let entry, !entry.isNegative else { return (nil, debug) }
    return (try? client.decode([ProxyStaff].self, from: entry.payload), debug)
  }

  private func fetchReviewsPage(filmId: Int) async -> (ProxyReviewsPage?, SourceDebugEntry) {
    let urlString = "\(baseURL)/\(filmId)/reviews"
    let key = "kinopoiskProxy/reviews/\(filmId)"
    let started = ContinuousClock().now
    // Reviews held from before show at once and are asked again behind. A held "none" waits:
    // it is what hid a new film's first reviews for a month.
    let held = await cache.entry(for: key, ttl: .infinity).flatMap(reviewsPage)
    let hasReviews = held?.items.isEmpty == false
    let entry = await cache.deduped(key: key, ttl: hasReviews ? Self.reviewsTTL : Self.noReviewsTTL,
                                    serveStale: hasReviews) { [self] in
      await firstReviewsPage(filmId: filmId, urlString: urlString)
    }
    let debug = SourceDebugEntry(
      source: .kinopoiskProxy,
      endpoint: "reviews",
      url: urlString,
      proxied: true,
      succeeded: entry != nil && !(entry?.isNegative ?? true),
      responseBody: entry.map { String(data: $0.payload.prefix(8_192), encoding: .utf8) ?? "" } ?? "",
      elapsedMilliseconds: MetadataTiming.milliseconds(since: started)
    )
    return (entry.flatMap(reviewsPage), debug)
  }

  /// The worker's page, or kpapp.link's when the worker does not answer or has only a part of
  /// the page (its own API's day is spent) and kpapp.link has more.
  private func firstReviewsPage(filmId: Int, urlString: String) async -> MetadataCache.Entry? {
    var worker: MetadataCache.Entry?
    if let url = workerReviewsURL(filmId: filmId, page: 1) {
      worker = await getAndCache(urlString: url.absoluteString, type: ProxyReviewsPage.self)
      if let page = worker.flatMap(reviewsPage),
         page.items.count >= min(page.total ?? .max, Self.reviewsPageSize) { return worker }
      guard !Task.isCancelled else { return nil }
    }
    let proxy = await getAndCache(urlString: urlString, type: ProxyReviewsPage.self)
    guard let worker, let part = reviewsPage(worker) else { return proxy ?? worker }
    return (proxy.flatMap(reviewsPage)?.items.count ?? 0) > part.items.count ? proxy : worker
  }

  private func reviewsPage(_ entry: MetadataCache.Entry) -> ProxyReviewsPage? {
    entry.isNegative ? nil : try? client.decode(ProxyReviewsPage.self, from: entry.payload)
  }

  private func getAndCache<T: Decodable & Sendable>(
    urlString: String,
    type: T.Type
  ) async -> MetadataCache.Entry? {
    guard let url = URL(string: urlString) else { return nil }
    do {
      let data = try await client.getData(url: url, headers: [:])
      _ = try client.decode(T.self, from: data)
      return MetadataCache.Entry(payload: data)
    } catch MetadataError.httpStatus(404) {
      return MetadataCache.Entry(payload: Data(), isNegative: true)
    } catch {
      return nil
    }
  }
}
