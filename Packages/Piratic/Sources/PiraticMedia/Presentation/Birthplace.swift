import Foundation

/// A person's birthplace in one short line, from TMDB's «Brooklyn, New York City, New York,
/// USA»: the flag for the country, the city, the state as people write it — «🇺🇸 New York
/// City, NY» (Sasha, 2026-12-26). TMDB has the words in English only, so they stay in English.
public enum Birthplace {
  public static func short(_ raw: String?, language: MediaLanguage = .current) -> String? {
    guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    // «Moscow, RSFSR, USSR [now Russia]»: today's country has the flag.
    var today: String?
    if let bracket = text.range(of: #"\s*[\[(]\s*now\s+[^\])]+[\])]"#, options: [.regularExpression, .caseInsensitive]) {
      today = text[bracket].trimmingCharacters(in: CharacterSet(charactersIn: " []()"))
        .replacingOccurrences(of: #"^now\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        .split(separator: ",").last.map { $0.trimmingCharacters(in: .whitespaces) }
      text.removeSubrange(bracket)
    }
    var parts = text.replacingOccurrences(of: " - ", with: ", ").split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard let last = parts.last else { return nil }

    guard let country = today.flatMap(code) ?? code(last) else {
      // No flag to stand for the country: its name stays.
      return parts.suffix(2).joined(separator: ", ")
    }
    parts.removeLast()
    // A part of the country the flag already says: England, the Ukrainian SSR.
    while let region = parts.last, isNation(region), parts.count > 1 { parts.removeLast() }
    if let region = parts.last, parts.count > 1, let state = states[country]?[region.lowercased()] {
      parts[parts.count - 1] = state
    }
    let place = parts.isEmpty ? CountryName.name(forCode: country, language: language)
      : parts.suffix(2).joined(separator: ", ")
    return "\(CountryName.flag(country)) \(place)"
  }

  private static func code(_ name: String) -> String? {
    switch name.lowercased() {
    case "u.s.", "u.s.a.", "us", "united states of america": return "US"
    case "england", "scotland", "wales", "northern ireland", "u.k.": return "GB"
    default: return CountryName.isoCode(name)
    }
  }

  private static func isNation(_ region: String) -> Bool {
    let name = region.lowercased()
    return ["england", "scotland", "wales", "northern ireland", "rsfsr"].contains(name) || name.hasSuffix(" ssr")
  }

  private static let states: [String: [String: String]] = [
    "US": [
      "alabama": "AL", "alaska": "AK", "arizona": "AZ", "arkansas": "AR", "california": "CA",
      "colorado": "CO", "connecticut": "CT", "delaware": "DE", "district of columbia": "DC",
      "florida": "FL", "georgia": "GA", "hawaii": "HI", "idaho": "ID", "illinois": "IL",
      "indiana": "IN", "iowa": "IA", "kansas": "KS", "kentucky": "KY", "louisiana": "LA",
      "maine": "ME", "maryland": "MD", "massachusetts": "MA", "michigan": "MI", "minnesota": "MN",
      "mississippi": "MS", "missouri": "MO", "montana": "MT", "nebraska": "NE", "nevada": "NV",
      "new hampshire": "NH", "new jersey": "NJ", "new mexico": "NM", "new york": "NY",
      "north carolina": "NC", "north dakota": "ND", "ohio": "OH", "oklahoma": "OK", "oregon": "OR",
      "pennsylvania": "PA", "rhode island": "RI", "south carolina": "SC", "south dakota": "SD",
      "tennessee": "TN", "texas": "TX", "utah": "UT", "vermont": "VT", "virginia": "VA",
      "washington": "WA", "west virginia": "WV", "wisconsin": "WI", "wyoming": "WY",
    ],
    "CA": [
      "alberta": "AB", "british columbia": "BC", "manitoba": "MB", "new brunswick": "NB",
      "newfoundland and labrador": "NL", "nova scotia": "NS", "ontario": "ON",
      "prince edward island": "PE", "quebec": "QC", "québec": "QC", "saskatchewan": "SK",
      "northwest territories": "NT", "nunavut": "NU", "yukon": "YT",
    ],
    "AU": [
      "new south wales": "NSW", "victoria": "VIC", "queensland": "QLD", "western australia": "WA",
      "south australia": "SA", "tasmania": "TAS", "australian capital territory": "ACT",
      "northern territory": "NT",
    ],
  ]
}
