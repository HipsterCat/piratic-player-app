import Foundation

/// A character someone has played, from the worker's `/v1/person/roles`: one a character, with
/// every title it is in and the picture from each.
public struct PersonRole: Sendable, Hashable {
  public struct Title: Sendable, Hashable {
    /// `movie/315635`, `tv/1399`.
    public let tmdbKey: String
    public let image: URL

    public init(tmdbKey: String, image: URL) {
      self.tmdbKey = tmdbKey
      self.image = image
    }
  }

  /// In Latin letters, as TheTVDB writes it: «Peter Parker / Spider-Man».
  public let name: String
  /// In Russian (Wikidata), when known.
  public let localizedName: String?
  public let titles: [Title]

  public init(name: String, localizedName: String? = nil, titles: [Title]) {
    self.name = name
    self.localizedName = localizedName
    self.titles = titles
  }
}

/// A character someone is known as, for the row on their page (Sasha, 2027-01-01: «типа известен
/// как питер паркер том холланд»). Always with a picture in the role.
public struct KnownRole: Sendable, Hashable, Identifiable {
  public var id: String { "\(tmdbKey)|\(name)" }
  public let name: String
  public let localizedName: String?
  public let image: URL
  /// The title they are best known for in this role; the card opens it.
  public let tmdbKey: String

  /// The best known first, at most `limit`; none where there are fewer than two, which say
  /// less than the titles under them.
  ///
  /// `renown`: how well known someone is by a title (`tmdbKey`), nil for one the page does not
  /// have, which a card could not open. A role's own is all its titles together: six films as
  /// Spider-Man outweigh one more popular part. Anime characters go by MyAnimeList: main ones
  /// first, then by how many like them.
  public static func known(roles: [PersonRole], voices: [VoiceRole] = [], limit: Int = 12,
                           renown: (String) -> Double?) -> [KnownRole] {
    var known: [KnownRole] = []
    var names = Set<String>()

    var order: [Int] = []
    var byCharacter: [Int: [VoiceRole]] = [:]
    for voice in voices where voice.image != nil {
      if byCharacter[voice.characterID] == nil { order.append(voice.characterID) }
      byCharacter[voice.characterID, default: []].append(voice)
    }
    let drawn = order.compactMap { id -> (role: KnownRole, isMain: Bool, favorites: Int)? in
      guard let all = byCharacter[id], let image = all[0].image,
            let title = best(all.compactMap(\.tmdbKey), renown: renown) else { return nil }
      return (KnownRole(name: all[0].character, localizedName: all[0].localizedCharacter, image: image, tmdbKey: title),
              all.contains(where: \.isMain), all[0].favorites)
    }.enumerated().sorted { a, b in
      if a.element.isMain != b.element.isMain { return a.element.isMain }
      if a.element.favorites != b.element.favorites { return a.element.favorites > b.element.favorites }
      return a.offset < b.offset
    }
    for entry in drawn where names.insert(TitleMetadata.normalize(entry.element.role.name)).inserted {
      known.append(entry.element.role)
    }

    let played = roles.compactMap { role -> (role: KnownRole, score: Double)? in
      let scored = role.titles.compactMap { title in renown(title.tmdbKey).map { (title, $0) } }
      let score = scored.reduce(0) { $0 + $1.1 }
      guard score > 0, let top = scored.max(by: { $0.1 < $1.1 })?.0 else { return nil }
      return (KnownRole(name: role.name, localizedName: role.localizedName, image: top.image, tmdbKey: top.tmdbKey), score)
    }.sorted { $0.score > $1.score }
    for entry in played where names.insert(TitleMetadata.normalize(entry.role.name)).inserted {
      known.append(entry.role)
    }
    return known.count < 2 ? [] : Array(known.prefix(limit))
  }

  private static func best(_ keys: [String], renown: (String) -> Double?) -> String? {
    keys.compactMap { key in renown(key).map { (key, $0) } }.max { $0.1 < $1.1 }?.0
  }
}

extension CharactersClient {
  /// The characters a TMDB person has played. Nil when the worker could not be asked.
  public func personRoles(tmdb: Int) async -> [PersonRole]? {
    guard let data = await payload(path: "v1/person/roles",
                                   items: [URLQueryItem(name: "tmdb", value: String(tmdb))],
                                   cachePrefix: "person-roles/1/") else { return nil }
    return PersonRolesDTO.roles(data)
  }
}

struct PersonRolesDTO: Decodable {
  struct Title: Decodable {
    let tmdb: String
    let image: String
  }
  struct Role: Decodable {
    let name: String
    let name_ru: String?
    let titles: [Title]
  }
  let roles: [Role]

  static func roles(_ data: Data) -> [PersonRole]? {
    guard let body = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
    return body.roles.map { role in
      PersonRole(name: role.name, localizedName: role.name_ru, titles: role.titles.compactMap { title in
        URL(string: title.image).map { PersonRole.Title(tmdbKey: title.tmdb, image: $0) }
      })
    }
  }
}
