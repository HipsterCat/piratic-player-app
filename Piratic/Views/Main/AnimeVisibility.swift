//
//  AnimeVisibility.swift
//  Piratic
//
//  Settings › «Скрыть аниме»: what the app offers by itself comes without anime. What the
//  viewer asked for is left alone: search, a person's works, subscriptions, history,
//  bookmarks, downloads, the Anime page. docs/product/hide-anime.md
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

enum AnimeVisibility {
  static let key = "hidesAnime"
  /// The setting changed, here or on another device (`SettingsCloudSync`).
  static let didChange = Notification.Name("AnimeVisibility.didChange")

  /// Off by default.
  static var isHidden: Bool { UserDefaults.standard.bool(forKey: key) }

  static func set(_ isHidden: Bool) {
    guard isHidden != self.isHidden else { return }
    UserDefaults.standard.set(isHidden, forKey: key)
    NotificationCenter.default.post(name: didChange, object: nil)
  }

  // MARK: What is anime

  static func isAnime(_ item: MediaItem) -> Bool { item.presentation.isAnime }

  /// A title's card by its genres, a collection's by its name.
  static func isAnime(_ card: MediaCard) -> Bool {
    card.opensCollection ? namesAnime(card.title) : card.genres.contains { $0.id == AnimeRule.genreID }
  }

  /// A collection or a list that says it is of anime.
  static func namesAnime(_ name: String) -> Bool {
    name.range(of: "аниме|anime", options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// A list made of anime: the anime sites' charts, TMDB's Japanese animation and its keyword.
  static func isAnimeList(_ path: String) -> Bool {
    path.hasPrefix("v1/lists/mal/") || path.hasPrefix("v1/lists/shikimori/")
      || path.contains("with_keywords=210024")
      || (path.contains("with_genres=16") && path.contains("with_original_language=ja"))
  }

  // MARK: Where it is hidden

  /// Among the titles of a list. One made of anime is opened for it, so it stays whole.
  static func hides(inList path: String) -> Bool { isHidden && !isAnimeList(path) }

  /// In a listing of Кинопаб's catalogue, unless the filter asks for anime or for a person.
  static func hides(in filter: LibraryFilter) -> Bool {
    isHidden && filter.person == nil && !asksForAnime(filter)
  }

  static func asksForAnime(_ filter: LibraryFilter) -> Bool {
    let genre = CatalogKind.anime.genreID
    return filter.kinds.contains(.anime) || filter.genreID == genre || filter.genreIDs.contains { $0 == genre }
  }

  /// A studio's or a curator's list that is mostly anime (Studio Ghibli) is about it: with the
  /// anime gone its page would be empty. Not TMDB's own genres and charts.
  static func isAboutAnime(_ path: String, firstPage titles: [CatalogTitlesClient.ListTitle]) -> Bool {
    guard path.hasPrefix("v1/lists/") || path.contains("with_companies=") || path.contains("with_networks=") else { return false }
    return titles.filter(\.isAnime).count * 2 > titles.count
  }

  static func isAboutAnime(_ items: [MediaItem]) -> Bool { items.filter(isAnime).count * 2 > items.count }

  // MARK: Pages

  /// Pages in a row with nothing but anime before the answer is taken as empty.
  private static let hiddenPagesInARow = 8

  /// Кинопаб cannot leave a genre out, so it is done here: the first page from `page` on that
  /// has something to show, and how many titles were left out on the way. Without the loop an
  /// all-anime page would add no card, and the grid asks for the next page only on a new one.
  @MainActor
  static func firstShown(
    from page: Int, hides: Bool, read: @MainActor (Int) async throws -> PaginatedData<MediaItem>
  ) async throws -> (data: PaginatedData<MediaItem>, hidden: Int) {
    var data = try await read(page)
    guard hides else { return (data, 0) }
    var hidden = 0
    var number = page
    while true {
      let shown = data.items.filter { !isAnime($0) }
      hidden += data.items.count - shown.count
      let isLast = data.items.isEmpty || data.pagination.current >= data.pagination.total
      if !shown.isEmpty || isLast || number - page >= hiddenPagesInARow {
        data.items = shown
        return (data, hidden)
      }
      number += 1
      data = try await read(number)
    }
  }
}
