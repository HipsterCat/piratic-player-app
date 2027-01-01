//
//  BookmarkRenameCheck.swift
//  Piratic
//
//  Does Кинопаб's undocumented `bookmarks/update` rename a folder, and with which fields?
//  (Sasha, 2027-01-01: «уверен, он все-таки есть».) Asked on a folder the check makes itself and
//  removes; the viewer's own folders are only read. Temporary: goes, with its button in
//  Settings › Advanced, once the answer is known.
//

import Foundation
import KinoPubBackend

@MainActor
struct BookmarkRenameCheck {
  typealias Form = UpdateBookmarkFolderRequest.Form

  struct Report {
    /// What each form came to, in the order tried.
    var lines: [String] = []
    var works: Form?
    /// Every folder that was there before is there still, under its own name.
    var othersAreAsBefore = true
    var isCleanedUp = true
  }

  var list: () async throws -> [Bookmark]
  var create: (_ title: String) async throws -> Int
  var send: (_ id: Int, _ title: String, _ form: Form) async throws -> Void
  var remove: (_ id: Int) async throws -> Void

  func run() async throws -> Report {
    var report = Report()
    let before = try await list()
    let known = Set(before.map(\.id))
    let id = try await create("Piratic test")
    // An answer naming a folder that was already there would put the viewer's own one at stake.
    guard !known.contains(id) else {
      report.lines = ["create: \(id)?"]
      return report
    }
    /// The test folder, and any a form made instead of renaming it.
    var made: Set<Int> = [id]
    do {
      for (index, form) in Form.allCases.enumerated() {
        let title = "Piratic test \(index + 1)"
        var answer = "200"
        do { try await send(id, title, form) } catch { answer = "\(error)" }
        let now = try await list()
        let extra = now.filter { !known.contains($0.id) && !made.contains($0.id) && $0.title == title }
        made.formUnion(extra.map(\.id))
        report.othersAreAsBefore = Self.sameNames(before, in: now)
        if now.first(where: { $0.id == id })?.title == title { report.works = form }
        report.lines.append("\(form.rawValue): \(answer.prefix(160))\(extra.isEmpty ? "" : ", +1")")
        if report.works != nil || !report.othersAreAsBefore { break }
      }
    } catch {
      report.lines.append("\(error)")
    }
    for folder in made { try? await remove(folder) }
    let after = try? await list()
    report.isCleanedUp = after.map { now in !now.contains { made.contains($0.id) } } ?? false
    if let after { report.othersAreAsBefore = report.othersAreAsBefore && Self.sameNames(before, in: after) }
    return report
  }

  private static func sameNames(_ before: [Bookmark], in now: [Bookmark]) -> Bool {
    before.allSatisfy { old in now.contains { $0.id == old.id && $0.title == old.title } }
  }
}
