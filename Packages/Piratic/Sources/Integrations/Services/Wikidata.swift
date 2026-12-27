extension Integration {
  public static let wikidata = Integration(
    id: "wikidata",
    nameKey: "Wikidata",
    aboutKey: "Integration_Wikidata_About",
    helpKey: "Integration_Wikidata_Help",
    website: "https://www.wikidata.org",
    icon: Icon(mark: "wikidata", red: 0.2, green: 0.4, blue: 0.6),
    provides: [
      Provided("Integration_Provides_Links", symbol: "link", .blue),
      .boxOffice,
      Provided("Integration_Provides_Budget", symbol: "banknote.fill", .green),
      .awards
    ],
    dataSwitch: Switch("wikidataMetadataEnabled", title: "Integration_Wikidata_DataToggle",
                       footer: "Integration_Wikidata_DataFooter"))
}
