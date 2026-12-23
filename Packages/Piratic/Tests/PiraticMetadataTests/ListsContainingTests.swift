//
//  ListsContainingTests.swift
//
//  `/v1/lists/containing/{tv|movie}-{id}`: the lists a title is in, as the worker answers.
//

import XCTest
@testable import PiraticMetadata

final class ListsContainingTests: XCTestCase {
  func testListsCarryAuthorLikesAndDate() throws {
    let json = #"""
    {"item_count":2,"lists":[
      {"id":"trakt/22537852","source":"trakt","title":"Sci-Fi","subtitle":"ann","avatar":"https://example.com/a.jpg",
       "count":198,"likes":7,"updated_at":"2026-10-20T05:45:15.000Z","path":"v1/lists/trakt/22537852"},
      {"id":"ivi/12","source":"ivi","title":"Фантастика","subtitle":null,"avatar":null,
       "count":40,"likes":null,"updated_at":null,"path":"v1/lists/ivi/12"}
    ]}
    """#
    let lists = try XCTUnwrap(CatalogTitlesClient.listEntries(Data(json.utf8)))
    XCTAssertEqual(lists.map(\.source), ["trakt", "ivi"])
    XCTAssertEqual(lists[0].subtitle, "ann")
    XCTAssertEqual(lists[0].avatar?.absoluteString, "https://example.com/a.jpg")
    XCTAssertEqual(lists[0].likes, 7)
    XCTAssertEqual(lists[0].updatedAt, Date(timeIntervalSince1970: 1_792_475_115))
    XCTAssertNil(lists[1].avatar)
    XCTAssertNil(lists[1].likes)
    XCTAssertNil(lists[1].updatedAt)
    XCTAssertEqual(lists[0].renamed("Наука").title, "Наука")
    XCTAssertEqual(lists[0].renamed("Наука").likes, 7)
  }

  func testAnotherAnswerIsNoList() {
    XCTAssertNil(CatalogTitlesClient.listEntries(Data(#"{"error":"not_found"}"#.utf8)))
  }
}
