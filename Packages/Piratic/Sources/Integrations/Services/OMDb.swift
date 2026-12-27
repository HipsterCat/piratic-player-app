import Foundation
import PiraticMetadata

extension Integration {
  public static let omdb = Integration(
    id: "omdb",
    nameKey: "OMDb",
    aboutKey: "Integration_OMDb_About",
    helpKey: "Integration_OMDb_KeyHelp",
    website: "https://www.omdbapi.com",
    icon: Icon(symbol: "star.fill", red: 0.8, green: 0.62, blue: 0.1),
    provides: [.rottenTomatoes, .metacritic, .imdb, .boxOffice, .awards],
    worksByDefault: false,
    connection: .key(KeyEntry(
      keychainService: "com.soda.kinopub.omdb",
      validatedKey: "omdbAPIKeyValidated",
      enabledKey: "omdbAPIKeyEnabled",
      page: "https://www.omdbapi.com/apikey.aspx",
      promptKey: "Integration_OMDb_KeyPrompt",
      check: .request { key in
        // The Shawshank Redemption again. A bad key answers 401 "Invalid API key!".
        (OMDbSource.requestURL(imdb: "tt0111161", key: key)!, [:])
      })))
}
