import Foundation

/// The next pages of one source's reviews, for the reviews list that pages on as it is
/// scrolled. Nothing is stored: a page is asked for when the list reaches its end (Sasha,
/// 2026-11-30: «можно было бы бесконечно подгружать, мы же их не храним»).
///
/// Sources that page: Kinopoisk (the keyless proxy, `?page=`), Trakt (`/comments/likes`,
/// `page`), Must (the worker's `/v1/must/{id}/reviews`, `offset`), MyShows films (the whole
/// thread asked once when the page opens, then paged in memory); Yandex, Okko and soap4.me
/// send what the worker read. Shikimori's reviews, then its comments (the worker's
/// `/v1/shikimori/{id}/reviews`, `cursor`).
public struct ReviewPager: Sendable {
  /// Where a source's reviews page on from.
  public enum Feed: Hashable, Sendable {
    case kinopoisk(filmID: Int)
    case trakt(imdb: String, isSeries: Bool)
    case must(id: Int, isShow: Bool)
    case myShowsMovie(id: Int)
    case shikimori(id: Int)

    /// The first cursor the list asks for. Pages the title page already holds come back
    /// again where it kept only part of them (Trakt's 20 of 50, Must's Russian-first 20 of
    /// 40, Kinopoisk's from the worker, whose pages may not meet kpapp.link's); the list
    /// skips reviews it shows already.
    public var firstCursor: Int {
      switch self {
      case .kinopoisk: 1
      case .trakt: 1
      case .must: 0
      case .myShowsMovie: 0
      case .shikimori: 1
      }
    }
  }

  private let kinopoisk: KinopoiskProxySource
  private let trakt: TraktSource
  private let must: MustSource
  private let myShows: MyShowsSource?
  private let critics: CriticsLiveRatingsSource?
  private let shikimori: ShikimoriReviewsSource?

  public init(kinopoisk: KinopoiskProxySource, trakt: TraktSource, must: MustSource,
              myShows: MyShowsSource? = nil, critics: CriticsLiveRatingsSource? = nil,
              shikimori: ShikimoriReviewsSource? = nil) {
    self.kinopoisk = kinopoisk
    self.trakt = trakt
    self.must = must
    self.myShows = myShows
    self.critics = critics
    self.shikimori = shikimori
  }

  /// The critics' reviews, all at once. Empty when there are none or the ask failed.
  public func criticReviews(imdb: String, isSeries: Bool, kinopubID: Int) async -> [Review] {
    (try? await critics?.reviews(imdb: imdb, isSeries: isSeries, kinopubID: kinopubID)) ?? []
  }

  /// Kinopoisk's first page with its counts (`ReviewsSummary`, total), for a ratings page that
  /// opens without them.
  public func kinopoiskFirstPage(filmID: Int) async -> TitleMetadata {
    await kinopoisk.reviewsPart(filmId: filmID)
  }

  public func page(_ feed: Feed, cursor: Int) async throws -> ReviewPage {
    switch feed {
    case .kinopoisk(let filmID):
      return try await kinopoisk.reviewPage(filmId: filmID, page: cursor)
    case .trakt(let imdb, let isSeries):
      return try await trakt.commentsPage(imdb: imdb, isSeries: isSeries, page: cursor)
    case .must(let id, let isShow):
      return try await must.reviewsPage(mustID: id, isShow: isShow, offset: cursor)
    case .myShowsMovie(let id):
      guard let myShows else { throw MetadataError.notConfigured }
      return try await myShows.movieCommentsPage(id: id, offset: cursor)
    case .shikimori(let id):
      guard let shikimori else { throw MetadataError.notConfigured }
      return try await shikimori.page(id: id, cursor: cursor)
    }
  }
}

public extension Array {
  /// One from each source in turn: the first of every one, then the second. The sources keep
  /// the order they first come in, and each its own.
  func interleaved<Source: Hashable>(by source: (Element) -> Source) -> [Element] {
    var order: [Source] = []
    var lists: [Source: [Element]] = [:]
    for element in self {
      let key = source(element)
      if lists[key] == nil { order.append(key) }
      lists[key, default: []].append(element)
    }
    let longest = lists.values.map(\.count).max() ?? 0
    return (0..<longest).flatMap { index in
      order.compactMap { key in
        lists[key].flatMap { index < $0.count ? $0[index] : nil }
      }
    }
  }
}
