//
//  PulseArchive.swift
//  PiraticUI
//
//  Writes a `.pulse` document from the network store without the main thread.
//
//  Pulse's own `LoggerStore.export(to:)` does the same job through the document's
//  `viewContext`, so compressing the database (up to 32 MB, LZFSE) runs on the main thread
//  whoever calls it: a 0.72 s hang on iPad while sharing the log (2026-12-23). Same file,
//  written through a background context. `PulseArchiveTests` holds it to Pulse's format.
//

import CoreData
import Foundation
import Pulse

enum PulseArchive {

  /// The destination's folder must exist, the file must not.
  @concurrent
  static func write(_ store: LoggerStore, to url: URL) async throws {
    guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "pulse-archive-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let databaseURL = folder.appending(path: "logs.sqlite")
    try copyDatabase(of: store.container.persistentStoreCoordinator, to: databaseURL)
    let database = try (Data(contentsOf: databaseURL) as NSData).compressed(using: .lzfse) as Data
    let info = try await store.info()
    let blobsURL = store.storeURL.appending(path: "blobs", directoryHint: .isDirectory)

    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    // One self-contained file: no `-wal` beside it.
    let document = try coordinator.addPersistentStore(
      ofType: NSSQLiteStoreType, configurationName: nil, at: url,
      options: [NSSQLitePragmasOption: ["journal_mode": "OFF"]])
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    do {
      try await context.perform {
        var size = Int64(database.count)
        try insert([["key": "database", "data": database]], in: context)

        let blobs = (try? FileManager.default.contentsOfDirectory(at: blobsURL, includingPropertiesForKeys: nil)) ?? []
        for start in stride(from: 0, to: blobs.count, by: 100) {
          try autoreleasepool {
            let rows: [[String: Any]] = blobs[start..<min(start + 100, blobs.count)].compactMap { blob in
              // The store may sweep a blob away meanwhile.
              guard let data = try? Data(contentsOf: blob) else { return nil }
              size += Int64(data.count)
              return ["key": blob.lastPathComponent, "data": data]
            }
            try insert(rows, in: context)
          }
        }

        var info = info
        info.storeId = UUID()
        info.totalStoreSize = size + 500 // plus this record, as Pulse counts it
        info.creationDate = Date()
        info.modifiedDate = info.creationDate
        try insert([["key": "info", "data": JSONEncoder().encode(info)]], in: context)
      }
      try coordinator.remove(document)
    } catch {
      try? coordinator.remove(document)
      try? FileManager.default.removeItem(at: url)
      throw error
    }
  }

  private static func insert(_ rows: [[String: Any]], in context: NSManagedObjectContext) throws {
    guard !rows.isEmpty else { return }
    try context.execute(NSBatchInsertRequest(entityName: entityName, objects: rows))
  }

  /// A consistent copy of the live database, `-wal` included, as one file.
  private static func copyDatabase(of source: NSPersistentStoreCoordinator, to url: URL) throws {
    guard let live = source.persistentStores.first else { throw CocoaError(.fileNoSuchFile) }
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: source.managedObjectModel)
    let opened = try coordinator.addPersistentStore(
      ofType: live.type, configurationName: live.configurationName, at: live.url, options: live.options)
    let copy = try coordinator.migratePersistentStore(
      opened, to: url, options: [NSSQLitePragmasOption: ["journal_mode": "OFF"]], withType: NSSQLiteStoreType)
    try coordinator.remove(copy)
  }

  private static let entityName = "PulseBlobEntity"

  /// Pulse's document model. Core Data opens a file only when the entity's name and
  /// attributes match, so nothing here is ours to rename.
  private static var model: NSManagedObjectModel {
    let key = NSAttributeDescription()
    key.name = "key"
    key.attributeType = .stringAttributeType
    let data = NSAttributeDescription()
    data.name = "data"
    data.attributeType = .binaryDataAttributeType
    let blob = NSEntityDescription()
    blob.name = entityName
    blob.properties = [key, data]
    let model = NSManagedObjectModel()
    model.entities = [blob]
    return model
  }
}
