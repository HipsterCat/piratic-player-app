extension Integration {
  public static let tvmaze = Integration(
    id: "tvmaze",
    nameKey: "TVmaze",
    aboutKey: "Integration_TVmaze_About",
    helpKey: "Integration_TVmaze_Help",
    website: "https://www.tvmaze.com",
    icon: Icon(symbol: "calendar.badge.clock", red: 0.24, green: 0.58, blue: 0.55),
    provides: [Provided("Integration_Provides_AirTimes", symbol: "clock.fill", .teal), .episodes, .images],
    dataSwitch: Switch("tvmazeMetadataEnabled", title: "Integration_TVmaze_DataToggle",
                       footer: "Integration_TVmaze_DataFooter"))
}
