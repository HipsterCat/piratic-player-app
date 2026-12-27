import PiraticMetadata

extension Integration {
  /// SubDL (subdl.com), the viewer's key (Sasha, 2026-12-01).
  public static let subDL = Integration(
    id: "subDL",
    nameKey: "SubDL",
    aboutKey: "Integration_SubDL_About",
    helpKey: "Integration_SubDL_KeyHelp",
    website: "https://subdl.com",
    icon: Icon(symbol: "text.bubble.fill", red: 0.16, green: 0.65, blue: 0.47),
    provides: [.subtitles],
    worksByDefault: false,
    isDetailsSource: false,
    connection: .key(KeyEntry(
      keychainService: "com.soda.kinopub.subdl",
      validatedKey: "subDLAPIKeyValidated",
      enabledKey: "subDLAPIKeyEnabled",
      page: "https://subdl.com/panel/api",
      promptKey: "Integration_SubtitleService_KeyPrompt",
      check: .subtitles(.subDL))))
}
