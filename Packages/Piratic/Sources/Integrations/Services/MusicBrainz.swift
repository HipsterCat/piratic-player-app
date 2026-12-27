extension Integration {
  public static let musicBrainz = Integration(
    id: "musicBrainz",
    nameKey: "MusicBrainz",
    aboutKey: "Integration_MusicBrainz_About",
    helpKey: "Integration_Images_Help",
    website: "https://musicbrainz.org",
    icon: Icon(symbol: "music.mic", red: 0.73, green: 0.28, blue: 0.53),
    provides: [Provided("Integration_Provides_ConcertArtwork", symbol: "music.mic", .pink)])
}
