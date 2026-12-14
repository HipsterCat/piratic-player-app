//
//  TitleSpotlightIndex.swift
//  Piratic
//
//  Keeps the system's Spotlight index in step with the viewer's own titles: Continue
//  Watching, the watchlist, unfinished series, bookmarks and history — what Home and
//  Library show, never the whole catalogue (Apple: index what the person interacts with).
//

import Foundation
import ImageIO
import UniformTypeIdentifiers
import KinoPubBackend
import OSLog
import PiraticLogging
import PiraticUI
#if canImport(CoreSpotlight) && !os(tvOS)
import AppIntents
import CoreSpotlight
#endif
#if DEBUG && os(iOS)
import UIKit
#endif

/// Posters copied to disk for the system. Spotlight shows a result's picture from its
/// index (`thumbnailData`), not the network; one small JPEG per indexed title, kept so a
/// re-index does not download it again, removed with the title.
enum TitlePosterFiles {
  /// A Spotlight result's picture is a list-row icon; the poster is scaled so its long
  /// side covers that at the screen's scale, and the index keeps no more than it draws.
  static let maxPixelSize = 360

  static var directory: URL {
    URL.applicationSupportDirectory.appending(path: "SpotlightPosters", directoryHint: .isDirectory)
  }

  static func file(for itemID: Int) -> URL {
    directory.appending(path: "\(itemID).jpg")
  }

  static func existingFile(for itemID: Int) -> URL? {
    let url = file(for: itemID)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  /// Downloads the card's cover once; a title already on disk keeps its file.
  static func ensure(itemID: Int, from remote: URL) async -> URL? {
    if let existing = existingFile(for: itemID) { return existing }
    do {
      let (data, response) = try await URLSession.shared.data(from: remote)
      guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let url = file(for: itemID)
      try (downsampled(data) ?? data).write(to: url, options: .atomic)
      return url
    } catch {
      return nil
    }
  }

  private static func downsampled(_ data: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
          ] as CFDictionary) else { return nil }
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? out as Data : nil
  }

  static func removeAll(except keep: Set<Int>) {
    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    for file in files {
      guard let id = Int(file.deletingPathExtension().lastPathComponent), !keep.contains(id) else { continue }
      try? FileManager.default.removeItem(at: file)
    }
  }
}

/// Writes the personal titles to Spotlight as `TitleEntity`s. Called whenever
/// `ContentStore` saves its rows; coalesced, and an unchanged set writes nothing.
@MainActor
final class TitleSpotlightIndex {
  static let shared = TitleSpotlightIndex()

  /// Past this many the index is a catalogue, not the viewer's titles.
  private static let limit = 300
  private static let indexName = "titles"

  private var pending: Task<Void, Never>?
  private var running = false
  private var rerun = false
  /// What the index holds, title id → what it was written with. Persisted, so a launch
  /// removes the titles that left every row since the last one without wiping the index
  /// first (`deleteAllSearchableItems` on a named index nothing was written to yet never
  /// completed on the iOS 27.3 simulator, and the titles never went in).
  private var lastIndexed: [TitleEntity.ID: String] {
    get { UserDefaults.standard.dictionary(forKey: Self.indexedKey) as? [String: String] ?? [:] }
    set { UserDefaults.standard.set(newValue, forKey: Self.indexedKey) }
  }
  private static let indexedKey = "TitleSpotlightIndex.indexed.v1"

  /// Re-reads the personal rows a moment after the last change: a refresh saves several
  /// rows in a burst, and one write is enough. A write in progress is never cancelled;
  /// a change during it runs one more pass after it.
  func scheduleRefresh() {
#if canImport(CoreSpotlight) && !os(tvOS)
    pending?.cancel()
    pending = Task { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      guard !Task.isCancelled else { return }
      await self?.runRefresh()
    }
#endif
  }

  /// Signed out: nothing of the last account stays searchable.
  func clear() {
#if canImport(CoreSpotlight) && !os(tvOS)
    pending?.cancel()
    let ids = Array(lastIndexed.keys)
    lastIndexed = [:]
    guard !ids.isEmpty else { return }
    // Completion-handler form, not awaited: the delete must not hold up sign-out.
    CSSearchableIndex(name: Self.indexName).deleteAllSearchableItems { error in
      if let error { Logger.app.error("Spotlight: clearing failed: \(error)") }
    }
    TitlePosterFiles.removeAll(except: [])
#endif
  }

#if canImport(CoreSpotlight) && !os(tvOS)
  private func runRefresh() async {
    guard !running else {
      rerun = true
      return
    }
    running = true
    repeat {
      rerun = false
      await refresh()
    } while rerun
    running = false
  }

  private func refresh() async {
    let context = AppContext.shared
    let entities = Array(TitleEntityCatalog.personal(context: context).prefix(Self.limit))
    // Posters first, so each entity goes in with its picture.
    var withPosters: [TitleEntity] = []
    for var entity in entities {
      if entity.posterFile == nil, let id = entity.itemID, let remote = entity.coverURL {
        entity.posterFile = await TitlePosterFiles.ensure(itemID: id, from: remote)
      }
      withPosters.append(entity)
    }

    let previous = lastIndexed
    let signature = Dictionary(withPosters.map { ($0.id, $0.indexSignature) },
                               uniquingKeysWith: { first, _ in first })
    guard signature != previous else { return }
    let gone = Array(Set(previous.keys).subtracting(signature.keys))
    let changed = withPosters.filter { previous[$0.id] != signature[$0.id] }

    let index = CSSearchableIndex(name: Self.indexName)
    do {
      if !gone.isEmpty {
        try await index.deleteAppEntities(identifiedBy: gone, ofType: TitleEntity.self)
      }
      if !changed.isEmpty {
        try await index.indexAppEntities(changed)
      }
      lastIndexed = signature
      TitlePosterFiles.removeAll(except: Set(withPosters.compactMap(\.itemID)))
      Logger.app.info("Spotlight: indexed \(changed.count), removed \(gone.count), total \(withPosters.count)")
    } catch {
      Logger.app.error("Spotlight: indexing failed: \(error)")
    }
  }
#endif
}

#if DEBUG && os(iOS) && canImport(CoreSpotlight)

/// `-PIRATICSpotlightProbe YES` (DEBUG, iOS): writes stand-in results whose names start
/// with «Pirotest», so a UI test can search Spotlight and long-press each one to see what
/// the system's preview draws from which attribute. Entities go through the app's own
/// path; plain `CSSearchableItem`s show what a bare attribute set gets.
@MainActor
enum SpotlightProbe {
  static var isActive: Bool { UserDefaults.standard.bool(forKey: "PIRATICSpotlightProbe") }

  static let synopsis = """
    Капитан Джек Воробей ищет сокровища в далёких морях, а его команда пытается вернуть \
    корабль, угнанный проклятыми пиратами. Сюжет переплетает погони, шторма и старые \
    обиды. Второе предложение, чтобы было видно, сколько строк вмещает превью.
    """

  static func runIfAsked() {
    guard isActive else { return }
    Task { await run() }
  }

  private static func run() async {
    let poster = image(width: 240, height: 360, text: "POSTER", hue: 0.02)
    let bigPoster = image(width: 1000, height: 1500, text: "BIG", hue: 0.6)
    let wide = image(width: 1280, height: 720, text: "WIDE", hue: 0.33)
    let entityPoster = write(poster, id: 990_001)
    let entityBig = write(bigPoster, id: 990_002)

    let entities = [
      TitleEntity(probeID: 990_001, name: "Pirotest Entity", metaLine: "Фильм · 2026 · Боевик",
                  synopsis: synopsis, genres: ["Боевик", "Приключения"], runtimeSeconds: 8_580,
                  imdb: 7.8, kinopoisk: 8.1, posterFile: entityPoster),
      TitleEntity(probeID: 990_002, name: "Pirotest Bigposter", metaLine: "Сериал · 2026 · Драма",
                  synopsis: synopsis, genres: ["Драма"], runtimeSeconds: nil,
                  imdb: 6.4, kinopoisk: nil, posterFile: entityBig),
    ]

    func plain(_ id: String, _ name: String, thumbnail: Data, rich: Bool) -> CSSearchableItem {
      let set = CSSearchableItemAttributeSet(contentType: .movie)
      set.title = name
      set.displayName = name
      set.contentDescription = synopsis
      set.thumbnailData = thumbnail
      if rich {
        set.genre = "Боевик, Приключения"
        set.duration = NSNumber(value: 8_580)
        set.rating = 3.9
        set.ratingDescription = "IMDb 7,8 · КП 8,1"
        set.director = "Гор Вербински"
        set.performers = ["Джонни Депп", "Орландо Блум"]
        set.contentCreationDate = Calendar.current.date(from: DateComponents(year: 2026))
        set.contentURL = URL(string: "https://piratic.app/title/1")
        set.namedLocation = "США"
      }
      return CSSearchableItem(uniqueIdentifier: id, domainIdentifier: "probe", attributeSet: set)
    }
    let items = [
      plain("probe-plain", "Pirotest Plain", thumbnail: poster, rich: false),
      plain("probe-rich", "Pirotest Rich", thumbnail: poster, rich: true),
      plain("probe-wide", "Pirotest Wide", thumbnail: wide, rich: true),
    ]
    do {
      try await CSSearchableIndex(name: "titles").indexAppEntities(entities)
      try await CSSearchableIndex(name: "probe").indexSearchableItems(items)
      UserDefaults.standard.set(true, forKey: "PIRATICSpotlightProbe.done")
      Logger.app.info("Spotlight probe: indexed \(entities.count) entities, \(items.count) items")
    } catch {
      Logger.app.error("Spotlight probe failed: \(error)")
    }
  }

  private static func write(_ data: Data, id: Int) -> URL? {
    try? FileManager.default.createDirectory(at: TitlePosterFiles.directory, withIntermediateDirectories: true)
    let url = TitlePosterFiles.file(for: id)
    return (try? data.write(to: url)) != nil ? url : nil
  }

  private static func image(width: CGFloat, height: CGFloat, text: String, hue: CGFloat) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
    return renderer.jpegData(withCompressionQuality: 0.9) { context in
      UIColor(hue: hue, saturation: 0.7, brightness: 0.8, alpha: 1).setFill()
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      UIColor(hue: hue + 0.3, saturation: 0.8, brightness: 0.5, alpha: 1).setFill()
      context.fill(CGRect(x: 0, y: height * 0.75, width: width, height: height * 0.25))
      let font = UIFont.boldSystemFont(ofSize: width / 6)
      (text as NSString).draw(at: CGPoint(x: width * 0.08, y: height * 0.3),
                              withAttributes: [.font: font, .foregroundColor: UIColor.white])
    }
  }
}
#endif
