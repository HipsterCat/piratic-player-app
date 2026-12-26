//
//  SeriesTotalsStore.swift
//  Piratic
//
//  How many seasons and episodes a kino.pub series has, for the card that stands for all of it
//  in History: kino.pub's history says neither. Our catalogue's rows do (`/v2/titles`), and the
//  numbers are kept on disk, so the caption is there from the first frame after launch.
//

import Foundation
import PiraticMetadata

@MainActor
final class SeriesTotalsStore {
  typealias Totals = CatalogTitlesClient.SeriesTotals
  static let shared = SeriesTotalsStore()

  /// By kino.pub id.
  private var totals: [Int: Totals] = [:]
  /// Asked since launch: a series grows, so what is on disk is asked about once more.
  private var asked: Set<Int> = []
  private let file: URL?
  private let fetch: @MainActor ([Int]) async -> [Int: Totals]?

  init(directory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
       fetch: @escaping @MainActor ([Int]) async -> [Int: Totals]? = {
         await AppContext.shared.metadataService.catalogTitles?.seriesTotals(kinopub: $0)
       }) {
    self.fetch = fetch
    file = directory?.appending(path: "SeriesTotals.json")
    if let file, let data = try? Data(contentsOf: file),
       let kept = try? JSONDecoder().decode([Int: Totals].self, from: data) {
      totals = kept
    }
  }

  func totals(of itemID: Int) -> Totals? { totals[itemID] }

  /// Whether the answer said anything new.
  func refresh(for itemIDs: some Sequence<Int>) async -> Bool {
    let ids = Set(itemIDs).filter { $0 > 0 }.subtracting(asked)
    guard !ids.isEmpty else { return false }
    asked.formUnion(ids)
    guard let found = await fetch(Array(ids)) else {
      asked.subtract(ids)
      return false
    }
    return learn(found)
  }

  @discardableResult
  func learn(_ found: [Int: Totals]) -> Bool {
    let fresh = found.filter { totals[$0.key] != $0.value }
    guard !fresh.isEmpty else { return false }
    totals.merge(fresh) { _, new in new }
    if let file, let data = try? JSONEncoder().encode(totals) { try? data.write(to: file, options: .atomic) }
    return true
  }
}
