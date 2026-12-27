import PiraticMetadata

extension Integration {
  /// Subtitles for a language the stream lacks, with the viewer's own key; their account
  /// lifts the daily download quota (Sasha, 2026-12-01).
  public static let openSubtitles = Integration(
    id: "openSubtitles",
    nameKey: "OpenSubtitles",
    aboutKey: "Integration_OpenSubtitles_About",
    helpKey: "Integration_OpenSubtitles_KeyHelp",
    website: "https://www.opensubtitles.com",
    icon: Icon(symbol: "captions.bubble.fill", red: 0.11, green: 0.47, blue: 0.8),
    provides: [.subtitles],
    worksByDefault: false,
    isDetailsSource: false,
    connection: .key(KeyEntry(
      keychainService: "com.soda.kinopub.opensubtitles",
      validatedKey: "openSubtitlesAPIKeyValidated",
      enabledKey: "openSubtitlesAPIKeyEnabled",
      page: "https://www.opensubtitles.com/consumers",
      promptKey: "Integration_OpenSubtitles_KeyPrompt",
      takesLogin: true,
      rejectedKey: "Integration_OpenSubtitles_Rejected",
      check: .subtitles(.openSubtitles))))
}
