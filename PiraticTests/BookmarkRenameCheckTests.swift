//
//  BookmarkRenameCheckTests.swift
//  PiraticTests
//

import XCTest
import KinoPubBackend
@testable import Piratic

@MainActor
final class BookmarkRenameCheckTests: XCTestCase {

  /// An account with one folder of the viewer's own.
  private final class Account {
    var titles = [7: "Закладки"]
    var removed: [Int] = []
    private var next = 100

    func make(_ title: String) -> Int {
      next += 1
      titles[next] = title
      return next
    }
  }

  private func check(_ account: Account,
                     send: @escaping (Int, String, BookmarkRenameCheck.Form) -> Void) -> BookmarkRenameCheck {
    BookmarkRenameCheck(
      list: { account.titles.map { Bookmark(id: $0.key, title: $0.value, views: 0, count: "0", created: 0, updated: 0) } },
      create: { account.make($0) },
      send: { send($0, $1, $2) },
      remove: { account.titles[$0] = nil; account.removed.append($0) })
  }

  func testStopsAtTheFormThatRenamesAndLeavesNothingBehind() async throws {
    let account = Account()
    var sent: [BookmarkRenameCheck.Form] = []
    let report = try await check(account) { id, title, form in
      sent.append(form)
      if form == .idInBody { account.titles[id] = title }
    }.run()
    XCTAssertEqual(report.works, .idInBody)
    XCTAssertEqual(sent, [.folderInBody, .idInBody])
    XCTAssertTrue(report.othersAreAsBefore && report.isCleanedUp)
    XCTAssertEqual(account.titles, [7: "Закладки"])
  }

  func testRemovesTheFoldersMadeInsteadOfRenaming() async throws {
    let account = Account()
    let report = try await check(account) { _, title, _ in _ = account.make(title) }.run()
    XCTAssertNil(report.works)
    XCTAssertTrue(report.isCleanedUp)
    XCTAssertEqual(account.titles, [7: "Закладки"])
    XCTAssertFalse(account.removed.contains(7))
  }

  func testStopsWhenAnotherFolderChanged() async throws {
    let account = Account()
    let report = try await check(account) { _, title, _ in account.titles[7] = title }.run()
    XCTAssertFalse(report.othersAreAsBefore)
    XCTAssertEqual(report.lines.count, 1)
    XCTAssertFalse(account.removed.contains(7))
  }
}
