import Foundation

/// A person's birthplace in one short line, from TMDB's «Brooklyn, New York City, New York,
/// USA»: the flag for the country, the city, the state as people write it — «🇺🇸 New York
/// City, NY» (Sasha, 2026-12-26). TMDB has the words in English only, so they stay in English.
public enum Birthplace {
  public static func short(_ raw: String?, language: MediaLanguage = .current) -> String? {
    guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    guard let country = BirthCountry.code(text) else {
      // No flag to stand for the country: its name stays.
      let parts = self.parts(text)
      return parts.isEmpty ? nil : parts.suffix(2).joined(separator: ", ")
    }
    // «Moscow, RSFSR, USSR [now Russia]»: the flag is today's country, and says it all.
    var parts = self.parts(BirthCountry.split(text).outside)
    if parts.count == 1, BirthCountry.isSaidByFlag(parts[0], code: country) { parts = [] }
    while let region = parts.last, parts.count > 1, BirthCountry.isSaidByFlag(region, code: country) {
      parts.removeLast()
    }
    if let region = parts.last, parts.count > 1, let state = states[country]?[region.lowercased()] {
      parts[parts.count - 1] = state
    }
    let place = parts.isEmpty ? CountryName.name(forCode: country, language: language)
      : parts.suffix(2).joined(separator: ", ")
    return "\(CountryName.flag(country)) \(place)"
  }

  /// The place as TMDB has it, the flag of today's country before it: «🇷🇺 Moscow, Russian SFSR,
  /// USSR [now Russia]». No flag when the place does not say the country for certain.
  public static func flagged(_ raw: String?) -> String? {
    guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return BirthCountry.code(text).map { "\(CountryName.flag($0)) \(text)" } ?? text
  }

  private static func parts(_ text: String) -> [String] {
    text.replacingOccurrences(of: " - ", with: ", ").split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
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
