//
//  PulseArchiveTests.swift
//
//  Our off-main `.pulse` writer against Pulse's own export: same Core Data model (or the
//  Pulse app refuses the file) and the same records.
//

import CoreData
import Pulse
import XCTest
@testable import PiraticUI

final class PulseArchiveTests: XCTestCase {

  func testMatchesPulsesOwnExport() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "pulse-archive-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let store = try LoggerStore(storeURL: folder.appending(path: "store", directoryHint: .isDirectory),
                                options: [.create])
    let request = URLRequest(url: try XCTUnwrap(URL(string: "https://example.com/items")))
    // Large enough and random enough to live in a blob file, not inline in the database.
    let body = Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
    store.storeRequest(request, response: nil, error: nil, data: body)
    store.storeMessage(label: "test", level: .info, message: "hello")
    // Pulse saves on a timer; until then the database on disk is empty.
    for _ in 0..<100 {
      if try await store.info().messageCount > 0 { break }
      try await Task.sleep(for: .milliseconds(100))
    }

    let theirs = folder.appending(path: "theirs.pulse")
    let ours = folder.appending(path: "ours.pulse")
    try await store.export(to: theirs)
    try await PulseArchive.write(store, to: ours)
    // Before anything opens the file: the share sheet hands over this one alone.
    XCTAssertFalse(FileManager.default.fileExists(atPath: ours.path + "-wal"))

    let expected = try contents(of: theirs)
    let written = try contents(of: ours)
    XCTAssertEqual(written.hashes, expected.hashes)
    XCTAssertEqual(written.records.keys.sorted(), expected.records.keys.sorted())
    XCTAssertGreaterThan(written.records.count, 2, "the body should be a record of its own")
    for (key, data) in expected.records where key != "info" && key != "database" {
      XCTAssertEqual(written.records[key], data)
    }
    let info = try JSONDecoder().decode(LoggerStore.Info.self, from: XCTUnwrap(written.records["info"]))
    XCTAssertEqual(info.taskCount, 1)
    XCTAssertEqual(info.messageCount, 1)
    let database = try (XCTUnwrap(written.records["database"]) as NSData).decompressed(using: .lzfse) as Data
    XCTAssertTrue(database.starts(with: Data("SQLite format 3".utf8)))

    try store.close()
  }

  private func contents(of url: URL) throws -> (hashes: [String: Data], records: [String: Data]) {
    let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: NSSQLiteStoreType, at: url)
    let hashes = try XCTUnwrap(metadata[NSStoreModelVersionHashesKey] as? [String: Data])

    let entity = NSEntityDescription()
    entity.name = "PulseBlobEntity"
    entity.properties = [("key", NSAttributeType.stringAttributeType), ("data", .binaryDataAttributeType)].map {
      let attribute = NSAttributeDescription()
      attribute.name = $0.0
      attribute.attributeType = $0.1
      return attribute
    }
    let model = NSManagedObjectModel()
    model.entities = [entity]
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    let store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url)
    defer { try? coordinator.remove(store) }
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    let records = try context.performAndWait {
      try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "PulseBlobEntity"))
        .reduce(into: [String: Data]()) { result, row in
          guard let key = row.value(forKey: "key") as? String else { return }
          result[key] = row.value(forKey: "data") as? Data
        }
    }
    return (hashes, records)
  }
}
