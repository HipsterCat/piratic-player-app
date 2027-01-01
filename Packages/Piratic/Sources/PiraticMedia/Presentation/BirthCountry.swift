import Foundation

/// **Which country of today a birthplace is in**, for its flag (Sasha, 2027-01-02: «все кто в
/// ссср родился» had none). TMDB's places are typed by hand: «Moscow, Russian SFSR, USSR [now
/// Russia]», «Leningrad, USSR (St. Petersburg, Russia)», «Kiev, Ukrainian SSR, USSR», «Praha,
/// Československo», «Moscow, USSR».
///
/// What the place says itself comes first: today's country in brackets, then the country at the
/// end. Behind a state that is no more, its republic, then a city everybody can place. A place
/// none of these settles has no flag: a wrong one is worse than none.
enum BirthCountry {
  /// The ISO 3166 code. Nil when the place does not say for certain.
  static func code(_ raw: String) -> String? {
    let (outside, brackets) = split(raw)
    let parts = self.parts(outside)
    let isFormer = parts.last.map(isFormerState) ?? true

    for bracket in brackets.reversed() {
      let today = strippingNow(bracket)
      // «Russia (Permsky kray)»: brackets that are not about today count only after a former state.
      guard today != nil || isFormer else { continue }
      if let code = self.parts(today ?? bracket).last.flatMap(country) { return code }
    }
    guard let last = parts.last else { return nil }
    guard isFormer else {
      if last.key == "georgia", parts.contains(where: { georgiaUSCities.contains($0.key) }) { return "US" }
      return country(last)
    }

    // Two countries claim it, or the borders ran elsewhere: only the brackets could tell.
    if parts.contains(where: { part in unsettled.contains { part.key.hasPrefix($0) } }) { return nil }
    // In a union the republic is today's country. In an empire a country's name covered other
    // land than it does now, so there only the city counts.
    if !parts.contains(where: { empires.contains($0.key) }) {
      for part in parts.reversed() {
        if let code = sovietRepublic(part.key) ?? country(part) { return code }
      }
    }
    for part in parts { if let code = cities[part.key] { return code } }
    // After the rest: «Kazakh SSR, RSFSR, USSR».
    return parts.contains { isRussianRepublic($0.key) || isRussianAutonomy($0.key) } ? "RU" : nil
  }

  /// A part of the line the flag already says: the country, its republic, the former state.
  static func isSaidByFlag(_ part: String, code: String) -> Bool {
    let part = Part(part)
    return isFormerState(part) || country(part) == code
  }

  /// The place without its brackets, and what the brackets hold.
  static func split(_ raw: String) -> (outside: String, brackets: [String]) {
    var outside = "", brackets: [String] = [], current: String?
    for character in raw {
      switch character {
      case "(", "[":
        if let current { brackets.append(current) }
        current = ""
      case ")", "]":
        if let inside = current { brackets.append(inside) }
        current = nil
      default:
        if current != nil { current?.append(character) } else { outside.append(character) }
      }
    }
    // A bracket nobody closed.
    if let current { brackets.append(current) }
    return (outside, brackets)
  }

  // MARK: Words

  /// A piece between commas: as typed, and its key for the tables below (small letters, no diacritics).
  private struct Part {
    let text: String
    let key: String

    init(_ text: String) {
      self.text = text.trimmingCharacters(in: CharacterSet(charactersIn: " .\n\t\u{a0}"))
      key = normalized(text)
    }
  }

  private static func parts(_ text: String) -> [Part] {
    text.replacingOccurrences(of: " - ", with: ",").split(separator: ",")
      .map { Part(String($0)) }.filter { !$0.key.isEmpty }
  }

  private static func table(_ names: [String: String]) -> [String: String] {
    Dictionary(names.map { (normalized($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
  }

  private static func normalized(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
      .trimmingCharacters(in: CharacterSet(charactersIn: " .\n\t\u{a0}"))
  }

  /// «now Russia» → «Russia»; nil when the words are not about today.
  private static func strippingNow(_ bracket: String) -> String? {
    let words = bracket.split(whereSeparator: \.isWhitespace)
    guard let first = words.first, nowWords.contains(normalized(String(first))) else { return nil }
    return words.dropFirst().joined(separator: " ")
  }

  private static let nowWords: Set<String> = [
    "now", "today", "currently", "present-day", "modern", "nyni", "dnes", "teraz", "danas", "sada",
    "heute", "jetzt", "ныне", "сейчас", "теперь",
  ]

  /// A country of today, as people type it.
  private static func country(_ part: Part) -> String? {
    if let code = names[part.key] ?? CountryName.isoCode(part.text) { return code }
    // «Republic of Latvia», «SR Slovenia», «Latvian Republic».
    for prefix in ["republic of ", "the republic of ", "sr "] where part.key.hasPrefix(prefix) {
      return country(Part(String(part.key.dropFirst(prefix.count))))
    }
    return part.key.hasSuffix(" republic") ? republicStem(part.key) : nil
  }

  private static func isFormerState(_ part: Part) -> Bool {
    unions.contains(part.key) || empires.contains(part.key) || isSovietRepublic(part.key)
  }

  private static func isRussianRepublic(_ part: String) -> Bool {
    ["rsfsr", "russian sfsr", "russian ssr", "soviet russia", "рсфср",
     "russian soviet federative socialist republic"].contains(part)
  }

  /// «Kazan, Tatar ASSR, USSR», with no RSFSR.
  private static func isRussianAutonomy(_ part: String) -> Bool {
    guard part.hasSuffix(" assr") || part.hasSuffix(" асср") else { return false }
    return ["bashkir", "buryat", "chechen", "chuvash", "dagestan", "kabardin", "kalmyk", "karel", "komi",
            "mari ", "mordov", "north osset", "tatar", "tuva", "udmurt", "yakut",
            "башкир", "бурят", "дагестан", "татар", "удмурт", "чуваш", "якут"].contains { part.hasPrefix($0) }
  }

  private static func isSovietRepublic(_ part: String) -> Bool {
    isRussianRepublic(part) || sovietRepublic(part) != nil
      || ["tsfsr", "zsfsr", "transcaucasian sfsr"].contains(part)
  }

  /// «Ukrainian SSR», «Gruzinskaya SSR», «Kazakh ASSR», «Узбекская ССР».
  private static func sovietRepublic(_ part: String) -> String? {
    if let code = ["bssr": "BY", "усср": "UA", "бсср": "BY"][part] { return code }
    guard ["ssr", "assr", "сср", "асср", "soviet socialist republic"].contains(where: { part.hasSuffix(" \($0)") }) else { return nil }
    return republicStem(part)
  }

  private static func republicStem(_ part: String) -> String? {
    republicStems.first { part.hasPrefix($0.stem) }?.code
  }

  private static let republicStems: [(stem: String, code: String)] = [
    ("armenia", "AM"), ("azerba", "AZ"), ("beloruss", "BY"), ("byeloruss", "BY"), ("belarus", "BY"),
    ("estonia", "EE"), ("georgia", "GE"), ("gruzin", "GE"), ("kazakh", "KZ"), ("kazak", "KZ"),
    ("kirg", "KG"), ("kyrgyz", "KG"), ("latvi", "LV"), ("lithuania", "LT"), ("litov", "LT"),
    ("moldav", "MD"), ("moldov", "MD"), ("tajik", "TJ"), ("tadzhik", "TJ"), ("turkmen", "TM"),
    ("ukrain", "UA"), ("uzbek", "UZ"),
    ("армян", "AM"), ("азербаиджан", "AZ"), ("белорус", "BY"), ("эстон", "EE"), ("грузин", "GE"),
    ("казах", "KZ"), ("киргиз", "KG"), ("латв", "LV"), ("литов", "LT"), ("молдав", "MD"),
    ("таджик", "TJ"), ("туркмен", "TM"), ("украин", "UA"), ("узбек", "UZ"),
  ]

  /// Spellings the system's own names do not have, diacritics folded.
  private static let names = table([
    "u.s": "US", "u.s.a": "US", "us": "US", "united states of america": "US",
    "england": "GB", "scotland": "GB", "wales": "GB", "northern ireland": "GB", "u.k": "GB",
    "czech republic": "CZ", "ceska republika": "CZ", "cesko": "CZ", "slovak republic": "SK", "slovensko": "SK",
    "bosnia and herzegovina": "BA", "bosnia and hercegovina": "BA", "bosna i hercegovina": "BA",
    "macedonia": "MK", "srbija": "RS", "serbien": "RS", "hrvatska": "HR", "slovenija": "SI",
    "crna gora": "ME", "україна": "UA", "polska": "PL", "deutschland": "DE", "osterreich": "AT",
    "italia": "IT", "espana": "ES", "turkey": "TR", "turkiye": "TR", "norge": "NO", "sverige": "SE",
    "danmark": "DK", "suomi": "FI", "latvija": "LV", "latvijas republika": "LV", "lietuva": "LT", "eesti": "EE",
    // One country of today stands where each of these stood.
    "west germany": "DE", "east germany": "DE", "federal republic of germany": "DE",
    "german democratic republic": "DE", "frg": "DE", "gdr": "DE", "ddr": "DE", "гдр": "DE",
    "persia": "IR", "siam": "TH", "ceylon": "LK", "burma": "MM", "zaire": "CD", "rhodesia": "ZW",
    "southern rhodesia": "ZW", "british hong kong": "HK", "north vietnam": "VN", "south vietnam": "VN", "kazakstan": "KZ",
  ])

  // MARK: States that are no more

  /// Made of republics that are countries now.
  private static let unions = Set([
    "ussr", "u.s.s.r", "soviet union", "union of soviet socialist republics", "ссср", "советский союз",
    "soviet russia",
    "yugoslavia", "sfr yugoslavia", "fr yugoslavia", "sfry", "socialist federal republic of yugoslavia",
    "federal republic of yugoslavia", "kingdom of yugoslavia", "jugoslavija", "югославия",
    "serbia and montenegro",
    "czechoslovakia", "ceskoslovensko", "czechoslovak republic", "czechoslovak socialist republic",
    "tschechoslowakei", "cecoslovacchia", "чехословакия",
  ].map(normalized))

  /// Their lands went to several countries, and not by the names inside them.
  private static let empires = Set([
    "russian empire", "the russian empire", "российская империя", "austria-hungary", "austro-hungary",
    "austro-hungarian empire", "austrian empire", "rakousko-uhersko", "австро-венгрия", "german empire",
    "nazi germany", "german reich", "prussia", "ottoman empire", "protectorate of bohemia and moravia",
    "protectorate bohemia and moravia", "protektorat cechy a morava",
  ].map(normalized))

  private static let unsettled = ["crimea", "krym", "крым", "turkestan", "south ossetia", "abkhaz"]

  /// «Atlanta, Georgia», the state.
  private static let georgiaUSCities: Set<String> = [
    "atlanta", "augusta", "athens", "columbus", "decatur", "macon", "marietta", "savannah",
  ]

  /// Read only behind a former state, so «Kirov» and «Martin» are not anybody else's.
  private static let cities: [String: String] = {
    let lists: [String: [String]] = [
      "RU": [
        "moscow", "leningrad", "petrograd", "saint petersburg", "st petersburg", "st. petersburg",
        "sankt petersburg", "sankt-petersburg", "kronstadt", "gorky", "gorkiy", "nizhny novgorod",
        "nizhniy novgorod", "novosibirsk", "sverdlovsk", "yekaterinburg", "ekaterinburg", "kuybyshev",
        "samara", "omsk", "tomsk", "chelyabinsk", "kazan", "perm", "ufa", "rostov-on-don", "rostov-na-donu",
        "volgograd", "stalingrad", "voronezh", "saratov", "krasnodar", "krasnoyarsk", "irkutsk",
        "khabarovsk", "vladivostok", "yaroslavl", "izhevsk", "barnaul", "tula", "ryazan", "penza",
        "astrakhan", "kemerovo", "novokuznetsk", "tyumen", "orenburg", "lipetsk", "kirov", "kalinin", "tver",
        "kaliningrad", "bryansk", "ivanovo", "kursk", "magnitogorsk", "murmansk", "arkhangelsk", "sochi",
        "smolensk", "vologda", "petrozavodsk", "pskov", "novgorod", "kaluga", "oryol", "orel", "tambov",
        "vladimir", "belgorod", "grozny", "groznyy", "makhachkala", "ordzhonikidze", "vladikavkaz",
        "nalchik", "stavropol", "taganrog", "chita", "ulan-ude", "yakutsk", "magadan", "norilsk",
        "petropavlovsk-kamchatsky", "petropavlovsk kamchatsky", "yuzhno-sakhalinsk", "syktyvkar", "saransk",
        "cheboksary", "ulyanovsk", "kurgan", "nizhny tagil", "tolyatti", "severodvinsk", "volgodonsk",
        "pavlovsky posad", "podolsk", "zelenograd", "москва", "ленинград", "петроград", "санкт-петербург",
        "горький", "свердловск", "новосибирск", "куйбышев", "казань", "красногорск",
      ],
      "UA": [
        "kiev", "kyiv", "kharkov", "kharkiv", "odessa", "odesa", "lvov", "lviv", "lemberg", "dnepropetrovsk",
        "dnipropetrovsk", "yekaterinoslav", "donetsk", "zaporozhye", "krivoy rog", "nikolaev", "mykolaiv",
        "kherson", "poltava", "chernigov", "chernihiv", "zhitomir", "zhytomyr", "vinnitsa", "vinnytsia",
        "chernovtsy", "chernivtsi", "ivano-frankivsk", "ternopil", "lutsk", "uzhgorod", "uzhhorod",
        "cherkasy", "sumy", "mariupol", "melitopol", "pryluky", "киев", "харьков", "одесса", "львов",
      ],
      "BY": ["minsk", "gomel", "vitebsk", "mogilev", "bobruisk", "минск"],
      "GE": ["tbilisi", "tiflis", "kutaisi", "batumi", "тбилиси"],
      "AM": ["yerevan", "erevan", "erivan", "leninakan", "gyumri", "ереван"],
      "AZ": ["baku", "kirovabad", "sumgait", "баку"],
      "KZ": ["alma-ata", "almaty", "karaganda", "tselinograd", "chimkent", "dzhambul", "semipalatinsk", "алма-ата"],
      "UZ": ["tashkent", "samarkand", "bukhara", "fergana", "andijan", "ташкент"],
      "KG": ["frunze", "bishkek", "фрунзе"],
      "TJ": ["dushanbe", "stalinabad", "душанбе"],
      "TM": ["ashgabat", "ashkhabad", "ашхабад"],
      "MD": ["kishinev", "chisinau", "kishinyov", "кишинев"],
      "LV": ["riga", "liepaja", "daugavpils", "jurmala", "рига"],
      "LT": ["vilnius", "kaunas", "klaipeda", "siauliai", "вильнюс"],
      "EE": ["tallinn", "tartu", "narva", "таллин"],
      "PL": ["warsaw", "warszawa", "lodz", "krakow", "cracow"],
      "FI": ["helsinki"],
      "RS": ["belgrade", "beograd", "novi sad", "nis", "kragujevac", "subotica", "белград"],
      "HR": ["zagreb", "split", "rijeka", "osijek", "zadar", "dubrovnik", "pula", "sibenik"],
      "BA": ["sarajevo", "mostar", "banja luka", "tuzla", "zenica", "trebinje"],
      "SI": ["ljubljana", "maribor", "celje", "kranj"],
      "MK": ["skopje", "bitola", "ohrid", "prilep"],
      "ME": ["podgorica", "titograd", "cetinje", "niksic", "pljevlja"],
      "CZ": [
        "prague", "praha", "brno", "ostrava", "moravska ostrava", "plzen", "pilsen", "olomouc", "liberec",
        "ceske budejovice", "hradec kralove", "pardubice", "zlin", "gottwaldov", "kladno", "karlovy vary",
        "jihlava", "chomutov", "trebic", "nachod", "bohemia", "moravia", "cechy", "morava", "прага",
      ],
      "SK": [
        "bratislava", "kosice", "zilina", "nitra", "presov", "trnava", "banska bystrica", "martin",
        "trencin", "poprad", "piestany", "banska stiavnica", "братислава",
      ],
      "AT": ["vienna", "wien", "graz", "linz", "salzburg", "innsbruck"],
      "HU": ["budapest"],
      "DE": [
        "berlin", "munich", "hamburg", "cologne", "frankfurt", "dresden", "leipzig", "stuttgart",
        "dusseldorf", "hanover", "nuremberg", "bremen",
      ],
      "TR": ["istanbul", "constantinople"],
    ]
    return table(Dictionary(lists.flatMap { code, names in names.map { ($0, code) } },
                            uniquingKeysWith: { first, _ in first }))
  }()
}
