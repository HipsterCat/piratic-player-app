import Foundation
import PiraticMedia

public extension CatalogTitlesClient.ListTitle {
  /// The title as the media model takes it in: what our `/v2/titles` row says, named in the
  /// language it was asked in. No pictures: a cover comes from the worker by the title's id.
  func mediaFragment(language: MediaLanguage) -> MediaFragment {
    MediaFragment(.tmdb, isSeries ? .show : .movie, language: language.rawValue) { entity in
      entity.ids = [ExternalID(.tmdb, String(tmdbID))]
      entity.title = title
      entity.originalTitle = originalTitle
      entity.synopsis = Synopsis(full: overview)
      entity.release = Self.release(day: releaseDay) ?? year.flatMap(ReleaseDate.init(year:))
      entity.scores = [Score(.tmdb, value: voteAverage, votes: voteCount)].compactMap { $0 }
    }
  }

  private static func release(day: String?) -> ReleaseDate? {
    let parts = (day ?? "").split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3, parts[0] > 0 else { return nil }
    return .day(year: parts[0], month: parts[1], day: parts[2])
  }
}
