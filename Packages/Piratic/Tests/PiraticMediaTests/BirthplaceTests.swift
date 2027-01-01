import XCTest
@testable import PiraticMedia

/// TMDB's own strings (2026-12-26).
final class BirthplaceTests: XCTestCase {
  func testShortForms() {
    let cases: [(String, String)] = [
      ("New York City, New York, USA", "🇺🇸 New York City, NY"),
      ("Brooklyn, New York City, New York, USA", "🇺🇸 New York City, NY"),
      ("Owensboro, Kentucky, USA ", "🇺🇸 Owensboro, KY"),
      ("Hammersmith, London, England, UK", "🇬🇧 Hammersmith, London"),
      ("Consett, County Durham, UK", "🇬🇧 Consett, County Durham"),
      ("Vancouver, British Columbia, Canada", "🇨🇦 Vancouver, BC"),
      ("Sydney, New South Wales, Australia", "🇦🇺 Sydney, NSW"),
      ("Gimhae, South Gyeongsang, South Korea", "🇰🇷 Gimhae, South Gyeongsang"),
      ("Beirut, Lebanon", "🇱🇧 Beirut"),
      ("Moscow, RSFSR, USSR [now Russia]", "🇷🇺 Moscow"),
      ("Tbilisi, Georgia", "🇬🇪 Tbilisi"),
      ("Leningrad, USSR", "🇷🇺 Leningrad"),
      ("Leningrad, USSR (St. Petersburg, Russia)", "🇷🇺 Leningrad"),
      ("Sarajevo, Bosnia and Herzegovina, Yugoslavia", "🇧🇦 Sarajevo"),
      ("Klushino, Soviet Union", "Klushino, Soviet Union"),
    ]
    for (raw, short) in cases { XCTAssertEqual(Birthplace.short(raw, language: .ru), short) }
    XCTAssertEqual(Birthplace.short("USA", language: .ru), "🇺🇸 США")
    XCTAssertNil(Birthplace.short(" "))
    XCTAssertNil(Birthplace.short(nil))
  }

  /// The flag goes before the place, whose words stay as they are (Sasha, 2027-01-02).
  func testFlagKeepsTheWords() {
    XCTAssertEqual(Birthplace.flagged("Moscow, Russian SFSR, USSR [now Russia] "),
                   "🇷🇺 Moscow, Russian SFSR, USSR [now Russia]")
    XCTAssertEqual(Birthplace.flagged("Brooklyn, New York, USA"), "🇺🇸 Brooklyn, New York, USA")
    XCTAssertEqual(Birthplace.flagged("Kojšov, Czechoslovakia"), "Kojšov, Czechoslovakia")
    XCTAssertNil(Birthplace.flagged(" "))
    XCTAssertNil(Birthplace.flagged(nil))
  }

  /// Real places of people on TMDB (2027-01-02), one of each way a state that is no more is written.
  func testFormerStates() {
    let cases: [(String, String?)] = [
      // Today's country in brackets.
      ("Kiev, Ukrainian SSR, USSR [now Kyiv, Ukraine]", "UA"),
      ("Alma-Ata, Kazakh SSR, USSR, (now Almaty, Kazakhstan)", "KZ"),
      ("Tiflis, Russian Empire [now Tbilisi, Republic of Georgia]", "GE"),
      ("Sverdlovsk, USSR (Yekaterinburg, Russia)", "RU"),
      ("Москва, СССР (Россия)", "RU"),
      ("Praha, Československo [nyní Česká Republika]", "CZ"),
      ("Bratislava, Czechoslovakia [now Slovak Republic]", "SK"),
      ("Rózsahegy (now Ružomberok), Austria-Hungary (now Slovakia)", "SK"),
      ("Stettin, Pomerania, Germany [now Szczecin, Zachodniopomorskie, Poland]", "PL"),
      ("Bogodukhov, Ukrainian SSR, USSR [Ukraine]", "UA"),
      // Brackets about something else.
      ("Krasnokamsk, Permskaya oblast, Russia (Permsky kray)", "RU"),
      // The republic.
      ("Omsk, RSFSR, USSR", "RU"),
      ("Petrograd, Russian SFSR", "RU"),
      ("Kokand, Uzbek SSR", "UZ"),
      ("Sukhumi, Gruzinskaya SSR, USSR", "GE"),
      ("village Karakastek, Kazakh SSR, RSFSR, USSR.", "KZ"),
      ("Yudino, Tatarskaya ASSR, USSR", "RU"),
      ("Mykolaiv, Ukraine, USSR", "UA"),
      ("Latvia - USSR", "LV"),
      ("Lendava, SR Slovenia, SFR Yugoslavia", "SI"),
      ("Skopje, Macedonia, Yugoslavia", "MK"),
      // The city.
      ("Moscow, USSR", "RU"),
      ("Tbilisi, USSR", "GE"),
      ("Красногорск, СССР", "RU"),
      ("Belgrade, Yugoslavia", "RS"),
      ("Plzeň, Czechoslovakia", "CZ"),
      ("Žilina, Československo", "SK"),
      ("Riga, Russian Empire", "LV"),
      ("Dessau, German Democratic Republic", "DE"),
      ("West Berlin, West Germany", "DE"),
      // Nothing settles these.
      ("USSR", nil),
      ("Zavrazhye, USSR", nil),
      ("Staškov, Czechoslovakia", nil),
      ("Metković, Kingdom of Dalmatia, Austria-Hungary", nil),
      ("Simferopol, Crimean Oblast, Ukrainian SSR, USSR", nil),
      // States of today keep theirs.
      ("Tbilisi, Georgia", "GE"),
      ("Atlanta, Georgia", "US"),
      ("Brno, Czech Republic", "CZ"),
      ("Riga, Latvian Republic", "LV"),
      ("Zenica, Bosnia and Herzegovina", "BA"),
    ]
    for (raw, code) in cases { XCTAssertEqual(BirthCountry.code(raw), code, raw) }
  }
}
