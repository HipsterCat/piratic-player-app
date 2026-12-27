import Foundation

extension Integration {
  public static let tmdb = Integration(
    id: "tmdb",
    nameKey: "The Movie Database",
    aboutKey: "Integration_TMDB_About",
    helpKey: "Integration_TMDB_KeyHelp",
    website: "https://www.themoviedb.org",
    icon: Icon(mark: "tmdb_big_color", red: 0.05, green: 0.15, blue: 0.25),
    provides: [Provided("Integration_Provides_TMDB", mark: "tmdb_big_color"), .images, .episodes],
    notes: [.attribution("This product uses the TMDB API but is not endorsed or certified by TMDB.")],
    connection: .key(KeyEntry(
      keychainService: "com.soda.kinopub.tmdb",
      validatedKey: "tmdbAPIKeyValidated",
      enabledKey: "tmdbAPIKeyEnabled",
      page: "https://www.themoviedb.org/settings/api",
      promptKey: "Integration_TMDB_KeyPrompt",
      check: .request { key in
        var components = URLComponents(string: "https://api.themoviedb.org/3/configuration")!
        // A v4 read access token is a JWT and goes in the header; a v3 key is a query item.
        if key.hasPrefix("eyJ") { return (components.url!, ["Authorization": "Bearer \(key)"]) }
        components.queryItems = [URLQueryItem(name: "api_key", value: key)]
        return (components.url!, [:])
      })))
}
