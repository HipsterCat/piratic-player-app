import Foundation

/// Shikimori's reviews of an anime and the comments under it, read a page at a time from our
/// worker's `/v1/shikimori/{id}/reviews` (`workers/tmdb-proxy/src/shikimori.js`): the reviews
/// first, then the comments, newest first, without their spoilers.
public final class ShikimoriReviewsSource: Sendable {
  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient

  public init(configuration: MetadataConfiguration, client: MetadataHTTPClient = MetadataHTTPClient()) {
    self.configuration = configuration
    self.client = client
  }

  public func page(id: Int, cursor: Int) async throws -> ReviewPage {
    guard let base = configuration.proxyBaseURL else { throw MetadataError.notConfigured }
    var components = URLComponents(url: base.appending(path: "v1/shikimori/\(id)/reviews"),
                                   resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "cursor", value: String(max(cursor, 1)))]
    guard let url = components?.url else { throw MetadataError.decodingFailed }
    let page = try await client.get(ShikimoriReviewsPageDTO.self, url: url)
    return ReviewPage(reviews: page.reviews.map(\.review), next: page.next, total: nil)
  }
}

struct ShikimoriReviewsPageDTO: Decodable {
  struct User: Decodable {
    let name: String?
    let avatar: String?
  }
  struct Row: Decodable {
    let id: Int
    let body: String
    let date: String?
    /// `positive`, `neutral`, `negative`; nil for a comment.
    let opinion: String?
    let likes: Int?
    let dislikes: Int?
    let replies: Int?
    let url: String?
    let user: User?

    var review: Review {
      let parser = ISO8601DateFormatter()
      parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      return Review(
        author: user?.name ?? "Shikimori",
        title: "",
        body: body,
        sentiment: opinion?.uppercased(),
        date: date,
        postedAt: date.flatMap { parser.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) },
        helpfulVotes: likes ?? 0,
        unhelpfulVotes: dislikes ?? 0,
        sourceId: id,
        source: .shikimori,
        language: body.range(of: "[а-яёА-ЯЁ]", options: .regularExpression) != nil ? "ru" : nil,
        replyCount: replies ?? 0,
        authorAvatar: user?.avatar.flatMap(URL.init(string:)),
        pageURL: url.flatMap(URL.init(string:)))
    }
  }
  let next: Int?
  let reviews: [Row]
}
