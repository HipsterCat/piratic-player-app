import XCTest
@testable import PiraticMetadata

/// MyAnimeList's roles beside TMDB's credits (Sasha, 2027-01-01).
final class VoiceRolesTests: XCTestCase {
  private let answer = """
  {"mal":82716,"tmdb":6527393,"name":"Sayaka Hashi","image":"https://example.com/p.jpg","roles":[
    {"mal":4,"tmdb":"tv/20","title":"B2","main":false,"favorites":1,"character":{"mal":1,"name":"Rin"}},
    {"mal":3,"tmdb":"tv/20","title":"B","main":true,"favorites":7,
     "character":{"mal":2,"name":"Aoi","name_ru":"Аой","image":"https://example.com/a.jpg"}},
    {"mal":3,"tmdb":"tv/20","title":"B","main":true,"favorites":7,"character":{"mal":2,"name":"Aoi"}},
    {"mal":2,"tmdb":"tv/10","title":"A","main":true,"favorites":0,"character":{"mal":9,"name":"Mio"}},
    {"mal":1,"tmdb":null,"title":"C","main":false,"favorites":0,"character":{"mal":5,"name":"Yui"}},
    {"mal":5,"tmdb":"movie/30","title":"D","main":false,"favorites":0,"character":{"mal":6,"name":"Ema"}}]}
  """

  private func person() -> PersonMetadata {
    var credit = PersonCredit(tmdbId: 10, mediaType: "tv", title: "А", character: "Mio (voice)")
    credit.roles = [.acting]
    var person = PersonMetadata(gender: .female, credits: [credit])
    person.roleCounts = [.acting: 1]
    return person
  }

  func testEachMissingTitleJoinsOnceWithEveryCharacter() throws {
    let voice = try XCTUnwrap(VoicePersonDTO.person(Data(answer.utf8)))
    XCTAssertEqual(voice.tmdbID, 6527393)
    XCTAssertEqual(voice.photo?.absoluteString, "https://example.com/p.jpg")
    XCTAssertEqual(voice.roles[1].localizedCharacter, "Аой")
    XCTAssertEqual(person().missingTitles(of: voice.roles), ["tv/20", "movie/30"])

    var title = CatalogTitlesClient.ListTitle(tmdbID: 20, isSeries: true, title: "Б", originalTitle: "B", year: 2026,
                                              posterPath: "/b.jpg", voteAverage: 0, voteCount: 0, overview: nil)
    title.releaseDay = "2026-10-05"
    let poster = URL(string: "https://example.com/p.jpg")
    let merged = person().adding(voice.roles, titles: ["tv/20": title]) { _ in poster }
    // The film without a row is left out; TMDB's own credit stays first and as it was.
    XCTAssertEqual(merged.credits.map(\.id), ["tv:10", "tv:20"])
    XCTAssertEqual(merged.credits[0], person().credits[0])
    let added = merged.credits[1]
    XCTAssertEqual(added.parts.map(\.character), ["Aoi (voice)", "Rin (voice)"])
    XCTAssertEqual(added.year, 2026)
    XCTAssertEqual(added.posterURL, poster)
    XCTAssertNil(added.voteAverage)
    XCTAssertEqual(merged.roleCounts[.acting], 2)
    XCTAssertTrue(TitleCharacter.isVoiceActor(merged.credits))
  }

  func testSomeoneNotOnMyAnimeListHasNoRoles() {
    let voice = VoicePersonDTO.person(Data(#"{"mal":null,"tmdb":31,"roles":[]}"#.utf8))
    XCTAssertEqual(voice?.roles, [])
    XCTAssertNil(voice?.malID)
  }
}
