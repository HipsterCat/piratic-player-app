//
//  AllIntegrations.swift
//  Integrations
//
//  The services, in the order Settings lists them. A new one: its file in `Services/` and a
//  line here; one that is told what is watched has a line in `trackers` too.
//

extension Integration: CaseIterable {
  public static let allCases: [Integration] = [
    .kinopoisk,
    .tmdb,
    .imdb,
    .omdb,
    .rottenTomatoes,
    .metacritic,
    .letterboxd,
    .trakt,
    .plex,
    .douban,
    .myShows,
    .must,
    .yandex,
    .soap4me,
    .ivi,
    .okko,
    .kion,
    .wink,
    .amediateka,
    .tvmaze,
    .tvdb,
    .tvoe,
    .fanart,
    .posterDB,
    .musicBrainz,
    .wikidata,
    .youTube,
    .skipDB,
    .theIntroDB,
    .introDB,
    .aniSkip,
    .animeSkip,
    .aniLibria,
    .yummyAnime,
    .openSubtitles,
    .subDL,
    .subSource,
    .simkl,
    .wetrakr,
    .cub,
    .anilist,
    .myAnimeList,
    .shikimori
  ]

  /// In the order of Watch Tracking.
  public static let trackers: [Integration] = [.trakt, .simkl, .myShows, .wetrakr, .cub, .shikimori, .anilist]

  public static func withID(_ id: String) -> Integration? { allCases.first { $0.id == id } }
}
