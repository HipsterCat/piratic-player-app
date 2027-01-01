import Foundation
import Testing
@testable import PiraticMetadata

@Suite struct KnownRolesTests {
  private let art = URL(string: "https://artworks.thetvdb.com/a.jpg")!

  @Test func aRoleCountsAllItsTitlesAndOpensTheBestKnown() throws {
    let data = Data("""
    {"tmdb":1,"tvdb":2,"roles":[
      {"name":"Nathan Drake","titles":[{"tmdb":"movie/3","image":"https://x/3.jpg"}]},
      {"name":"Peter Parker / Spider-Man","name_ru":"Питер Паркер","titles":[
        {"tmdb":"movie/1","image":"https://x/1.jpg"},{"tmdb":"movie/2","image":"https://x/2.jpg"}]},
      {"name":"Unlisted","titles":[{"tmdb":"movie/9","image":"https://x/9.jpg"}]}]}
    """.utf8)
    let roles = try #require(PersonRolesDTO.roles(data))
    let renown: [String: Double] = ["movie/1": 50, "movie/2": 70, "movie/3": 100]
    let known = KnownRole.known(roles: roles) { renown[$0] }
    #expect(known.map(\.name) == ["Peter Parker / Spider-Man", "Nathan Drake"])
    #expect(known.first?.localizedName == "Питер Паркер")
    #expect(known.first?.tmdbKey == "movie/2")
    #expect(known.first?.image.absoluteString == "https://x/2.jpg")
  }

  @Test func oneRoleAloneIsNoRow() {
    let role = PersonRole(name: "Neo", titles: [.init(tmdbKey: "movie/603", image: art)])
    #expect(KnownRole.known(roles: [role]) { _ in 1 }.isEmpty)
  }

  @Test func animeCharactersAreOneAPersonMainFirst() {
    let voices = [
      VoiceRole(tmdbKey: "tv/1", favorites: 900, characterID: 1, character: "Side", image: art),
      VoiceRole(tmdbKey: "tv/2", isMain: true, favorites: 10, characterID: 2, character: "Lead", image: art),
      VoiceRole(tmdbKey: "movie/3", isMain: true, favorites: 10, characterID: 2, character: "Lead", image: art),
      VoiceRole(tmdbKey: "tv/4", isMain: true, favorites: 99, characterID: 3, character: "No picture"),
      VoiceRole(tmdbKey: nil, isMain: true, favorites: 99, characterID: 4, character: "No title", image: art),
    ]
    let known = KnownRole.known(roles: [], voices: voices) { $0 == "movie/3" ? 5 : 0 }
    #expect(known.map(\.name) == ["Lead", "Side"])
    #expect(known.first?.tmdbKey == "movie/3")
  }
}
