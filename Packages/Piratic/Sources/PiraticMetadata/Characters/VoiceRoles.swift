import Foundation

/// One anime role of a voice actor, from MyAnimeList through the worker's `/v1/person/voice`.
/// The same character comes once per season or film.
public struct VoiceRole: Sendable, Hashable {
  /// `tv/123`, `movie/5`: the title on TMDB, a season under its show. Nil where none is known.
  public let tmdbKey: String?
  public let isMain: Bool
  /// How many on MyAnimeList like the character.
  public let favorites: Int
  /// MyAnimeList's id of the character.
  public let characterID: Int
  /// In Latin letters.
  public let character: String
  /// In Russian (Shikimori), when known.
  public let localizedCharacter: String?
  /// The character's own picture.
  public let image: URL?

  public init(tmdbKey: String?, isMain: Bool = false, favorites: Int = 0, characterID: Int,
              character: String, localizedCharacter: String? = nil, image: URL? = nil) {
    self.tmdbKey = tmdbKey
    self.isMain = isMain
    self.favorites = favorites
    self.characterID = characterID
    self.character = character
    self.localizedCharacter = localizedCharacter
    self.image = image
  }
}

/// A voice actor as MyAnimeList knows them, with the TMDB person the worker found them to be.
public struct VoicePerson: Sendable, Hashable {
  public let malID: Int?
  public let tmdbID: Int?
  /// Their portrait on MyAnimeList: TMDB often has none of a voice.
  public let photo: URL?
  /// Newest first; empty for someone MyAnimeList does not have.
  public let roles: [VoiceRole]
}

extension CharactersClient {
  /// Who a voice actor is on the other site, and every role. By the TMDB person where it is
  /// known, else by MyAnimeList's. Nil when the worker could not be asked.
  public func voicePerson(tmdb: Int?, mal: Int? = nil) async -> VoicePerson? {
    let query = tmdb.map { ("tmdb", $0) } ?? mal.map { ("mal", $0) }
    guard let query, query.1 > 0 else { return nil }
    guard let data = await payload(path: "v1/person/voice",
                                   items: [URLQueryItem(name: query.0, value: String(query.1))],
                                   cachePrefix: "voice-person/1/") else { return nil }
    return VoicePersonDTO.person(data)
  }
}

struct VoicePersonDTO: Decodable {
  struct Character: Decodable {
    let mal: Int
    let name: String
    let name_ru: String?
    let image: String?
  }
  struct Role: Decodable {
    let tmdb: String?
    let main: Bool?
    let favorites: Int?
    let character: Character
  }
  let mal: Int?
  let tmdb: Int?
  let image: String?
  let roles: [Role]

  static func person(_ data: Data) -> VoicePerson? {
    guard let body = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
    return VoicePerson(malID: body.mal, tmdbID: body.tmdb, photo: body.image.flatMap(URL.init(string:)),
                       roles: body.roles.map {
      VoiceRole(tmdbKey: $0.tmdb, isMain: $0.main ?? false, favorites: $0.favorites ?? 0,
                characterID: $0.character.mal, character: $0.character.name,
                localizedCharacter: $0.character.name_ru, image: $0.character.image.flatMap(URL.init(string:)))
    })
  }
}

extension PersonMetadata {
  /// The TMDB titles of `roles` that TMDB does not list the person in.
  public func missingTitles(of roles: [VoiceRole]) -> [String] {
    var seen = Set(credits.map { "\($0.mediaType)/\($0.tmdbId)" })
    return roles.compactMap(\.tmdbKey).filter { seen.insert($0).inserted }
  }

  /// With those titles among the credits, each once, with every character in it; TMDB's own
  /// credits stay as they are. `titles`: our rows of them; one without a row is left out.
  public func adding(_ roles: [VoiceRole], titles: [String: CatalogTitlesClient.ListTitle],
                     poster: (CatalogTitlesClient.ListTitle) -> URL?) -> PersonMetadata {
    var copy = self
    let byTitle = Dictionary(grouping: roles) { $0.tmdbKey ?? "" }
    for key in missingTitles(of: roles) {
      guard let title = titles[key], let played = byTitle[key] else { continue }
      var seen = Set<Int>()
      let names = played.sorted { $0.isMain && !$1.isMain }
        .filter { seen.insert($0.characterID).inserted }.map { "\($0.character) (voice)" }
      var credit = PersonCredit(
        tmdbId: title.tmdbID, mediaType: title.isSeries ? "tv" : "movie",
        title: title.title, originalTitle: title.originalTitle, character: names.first,
        releaseDate: title.releaseDate,
        posterURL: title.hasPoster ? poster(title) : nil,
        voteAverage: (title.voteAverage ?? 0) > 0 ? title.voteAverage : nil, voteCount: title.voteCount)
      credit.roles = [.acting]
      credit.parts = names.map { PersonCreditPart(character: $0) }
      credit.gender = gender
      credit.overview = title.overview
      credit.tmdbGenreIDs = title.tmdbGenreIDs
      copy.credits.append(credit)
      copy.roleCounts[.acting, default: 0] += 1
    }
    return copy
  }
}

extension MetadataService {
  /// The person with the anime roles TMDB lacks, for who is heard more than seen. Nil when there
  /// is nothing to add.
  public func addingVoiceRoles(to person: PersonMetadata, id: Int?,
                               mal: Int? = nil) async -> (person: PersonMetadata, roles: [VoiceRole])? {
    guard person.isVoiceActor, let voice = await characters?.voicePerson(tmdb: id, mal: mal),
          !voice.roles.isEmpty else { return nil }
    var person = person
    person.photo = person.photo ?? voice.photo
    let missing = person.missingTitles(of: voice.roles)
    guard !missing.isEmpty, let titles = await catalogTitles?.rows(tmdb: missing) else { return (person, voice.roles) }
    return (adding(voice.roles, titles: titles, to: person), voice.roles)
  }

  /// Someone known by MyAnimeList's id alone: their TMDB id where the worker finds one, else
  /// the page their roles make.
  public func voicePerson(mal: Int) async -> (tmdbID: Int?, person: PersonMetadata)? {
    guard let voice = await characters?.voicePerson(tmdb: nil, mal: mal) else { return nil }
    var person = PersonMetadata()
    person.isVoiceActor = true
    person.photo = voice.photo
    guard voice.tmdbID == nil, !voice.roles.isEmpty,
          let titles = await catalogTitles?.rows(tmdb: person.missingTitles(of: voice.roles))
    else { return (voice.tmdbID, person) }
    return (nil, adding(voice.roles, titles: titles, to: person))
  }

  private func adding(_ roles: [VoiceRole], titles: [String: CatalogTitlesClient.ListTitle],
                      to person: PersonMetadata) -> PersonMetadata {
    person.adding(roles, titles: titles) { images.url(.poster, tmdb: $0.key, width: 500) }
  }
}
