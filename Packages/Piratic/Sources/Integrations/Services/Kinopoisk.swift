import Foundation

extension Integration {
  public static let kinopoisk = Integration(
    id: "kinopoisk",
    nameKey: "Kinopoisk",
    aboutKey: "Integration_Kinopoisk_About",
    helpKey: "Integration_Kinopoisk_KeyHelp",
    website: "https://kinopoiskapiunofficial.tech",
    icon: Icon(mark: "kinopoisk_big_colorful", red: 1, green: 0.4, blue: 0),
    provides: [Provided("Integration_Provides_Kinopoisk", mark: "kinopoisk_big_colorful"), .imdb, .reviews],
    connection: .key(KeyEntry(
      keychainService: "com.soda.kinopub.kinopoisk",
      validatedKey: "kinopoiskAPIKeyValidated",
      enabledKey: "kinopoiskAPIKeyEnabled",
      page: "https://kinopoiskapiunofficial.tech/signup",
      promptKey: "Integration_Kinopoisk_KeyPrompt",
      quotaStatus: 402,
      check: .request { key in
        // A permanently-stable Kinopoisk id (The Shawshank Redemption).
        (URL(string: "https://kinopoiskapiunofficial.tech/api/v2.2/films/326")!, ["X-API-KEY": key])
      })))
}
