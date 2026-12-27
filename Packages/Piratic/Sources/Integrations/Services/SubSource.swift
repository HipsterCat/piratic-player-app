import PiraticMetadata

extension Integration {
  /// SubSource (subsource.net), the viewer's key (Sasha, 2026-12-01).
  public static let subSource = Integration(
    id: "subSource",
    nameKey: "SubSource",
    aboutKey: "Integration_SubSource_About",
    helpKey: "Integration_SubSource_KeyHelp",
    website: "https://subsource.net",
    icon: Icon(symbol: "character.bubble.fill", red: 0.55, green: 0.27, blue: 0.85),
    provides: [.subtitles],
    worksByDefault: false,
    isDetailsSource: false,
    connection: .key(KeyEntry(
      keychainService: "com.soda.kinopub.subsource",
      validatedKey: "subSourceAPIKeyValidated",
      enabledKey: "subSourceAPIKeyEnabled",
      page: "https://subsource.net/api-docs",
      promptKey: "Integration_SubtitleService_KeyPrompt",
      check: .subtitles(.subSource))))
}
