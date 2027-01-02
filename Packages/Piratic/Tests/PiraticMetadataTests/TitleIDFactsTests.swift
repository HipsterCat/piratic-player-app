import XCTest
@testable import PiraticMetadata

final class TitleIDFactsTests: XCTestCase {
  func testAPlaylistTellsWhatItIs() throws {
    let json = """
    {"ok":true,"title":{"name":"Спасатели Малибу","year":2027,"premiere":1798934400},"found":[
      {"source":"vkvideo_page","value":"playlist/-102814524_5","url":"https://vkvideo.ru/playlist/-102814524_5","by":"name",
       "via":"vkvideo","saved":false,"query":"Спасатели Малибу","name":"Спасатели Малибу/Сезон 5","owner":"Pammy","videos":22,
       "picture":"https://example.com/a.jpg","updated":1495301191,"uploaded":{"from":1495200000,"to":1495301191},"seasons":null,
       "facts":{"for":["name","new_code"],"against":["unreleased","before_premiere","name_only"]}},
      {"source":"douban","value":35159709,"url":"https://movie.douban.com/subject/35159709/","by":"id","via":"imdb","saved":true}]}
    """
    let found = try WorkerFoundID.list(Data(json.utf8))
    XCTAssertEqual(found.count, 2)
    let facts = try XCTUnwrap(found[0].facts)
    XCTAssertEqual(facts.query, "Спасатели Малибу")
    XCTAssertEqual(facts.owner, "Pammy")
    XCTAssertEqual(facts.videos, 22)
    XCTAssertNil(facts.seasons)
    XCTAssertEqual(facts.uploaded?.upperBound, Date(timeIntervalSince1970: 1_495_301_191))
    // A code from a newer worker is left out.
    XCTAssertEqual(facts.supports, [.name])
    XCTAssertEqual(facts.doubts, [.unreleased, .beforePremiere, .nameOnly])
    XCTAssertEqual(facts.titleYear, 2027)
    XCTAssertEqual(facts.premiere, Date(timeIntervalSince1970: 1_798_934_400))
    XCTAssertEqual(found[1].value, "35159709")
    XCTAssertNil(found[1].facts)
  }
}
