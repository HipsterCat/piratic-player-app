import Foundation

public enum MetadataSourceID: String, Sendable, Hashable, Codable {
  case tmdb
  case trakt
  /// omdbapi.com with the viewer's own key.
  case omdb
  /// Douban, through our worker's signed Frodo route.
  case douban
  /// Wikidata's public API: ids on other sites, box office, Wikipedia.
  case wikidata
  /// MyShows.me's public JSON-RPC API: series (v2) and films (v3).
  case myShows
  /// Must (mustapp.com) through our worker: its score, rates and viewers' reviews.
  case must
  /// Yandex search's film card through our worker: its 1…5 star rating and viewers' reviews.
  case yandex
  /// soap4.me through our worker: its viewers' score, reviews and episode scores.
  case soap4me
  /// Иви (ivi.ru) through our worker: its viewers' score, by Kinopoisk id.
  case ivi
  /// Okko through our worker (Russian proxy): its viewers' average and reviews, by Kinopoisk id.
  case okko
  /// KION (kion.ru) through our worker: its viewers' score, by Kinopoisk's KION link or the Russian name.
  case kion
  /// Wink (wink.ru) through our worker: its viewers' score, by Kinopoisk's Wink link or the Russian name.
  case wink
  /// Амедиатека (amediateka.ru) through our worker: its viewers' score and votes, by Kinopoisk's link or the Russian name.
  case amediateka
  /// Simkl's viewers' score through our worker, by the title's Simkl id or its IMDb / TMDB / MAL match.
  case simkl
  /// WeTrakr's community score and how the votes fall, through our worker, by IMDb / TMDB id.
  case wetrakr
  /// Кино Mail's viewers' score, through our worker, by name, kind and year.
  case kinoMail
  /// TVmaze through our worker: episode air times to the minute, episode names.
  case tvmaze
  /// TheTVDB through our worker: Russian episode names and synopses, episodes dated further ahead.
  case tvdb
  /// Official MyAnimeList API v2 (`X-MAL-CLIENT-ID`). Anime ratings.
  case myAnimeList
  /// Shikimori: its reviews and comments through our worker (its score comes with `myAnimeList`'s
  /// answer), and OAuth for the viewer's `user_rates`.
  case shikimori
  /// Plex's cloud catalogue (Discover), with the viewer's Plex account.
  case plex
  case kinopoisk
  /// Keyless kpapp.link proxy (same unofficial Kinopoisk payload the community fork uses).
  case kinopoiskProxy
  /// Kinopoisk's and IMDb's live scores through our worker (Kinopoisk GraphQL).
  case kinopoiskLive
  /// Rotten Tomatoes, Metacritic and Letterboxd from their own pages, through our worker.
  case criticsLive
  /// The critics' reviews on Rotten Tomatoes' page, read with `criticsLive`; not a source of its own.
  case rottenTomatoes
  /// Awards (Kinopoisk), IMDb's Parents Guide and Does the Dog Die?, through our worker.
  case advisory
  /// One `/v2/title` card from our worker, by kino.pub id.
  case titleCard
  /// TheIntroDB (theintrodb.org): skip times, read without a key.
  case introdb
  /// SkipDB (skipdb.tv): open skip times (ODbL), read without a key.
  case skipDB
  /// IntroDB (introdb.app): skip times by IMDb id, open data (ODbL), read without a key.
  case introDBApp
  /// AniSkip (aniskip.com): anime openings, endings and recaps by MyAnimeList id.
  case aniSkip
  /// Anime Skip (anime-skip.com): anime sections by AniList id, GraphQL.
  case animeSkip
  /// AniLibria (anilibria.top): anime opening and ending times of its own releases.
  case aniLibria
  /// YummyAnime (yummyani.me): anime openings and endings its players mark, through our worker.
  case yummyAnime
  /// The viewer's own Plex or Jellyfin server: skip times it found in the file being played.
  case mediaServer
}

public enum MetadataError: Error, Sendable, Equatable {
  case notConfigured
  case badURL
  case httpStatus(Int)
  case decodingFailed
  case notFound
}
