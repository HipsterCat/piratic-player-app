//
//  AppChangelogTests.swift
//  PiraticTests
//

import XCTest
@testable import Piratic

final class AppChangelogTests: XCTestCase {
  /// The bundled catalog loads, and every file under `WhatsNew/entries` decodes with a
  /// version and both languages. A version bump needs no notes edit: "new" is per
  /// bullet, and each PR adds its own file, so no shared entry to conflict on.
  func testBundledCatalogAndEveryFragmentHaveBothLanguages() throws {
    let catalog = AppChangelog.load()
    XCTAssertFalse(catalog.entries.isEmpty, "the catalog must ship at least one version")
    for entry in catalog.entries {
      XCTAssertFalse(entry.ru.isEmpty, "ru bullets are required for \(entry.version)")
      XCTAssertFalse(entry.en.isEmpty, "en bullets are required for \(entry.version)")
    }
    let urls = Bundle.main.urls(forResourcesWithExtension: "json",
                                subdirectory: AppChangelog.entriesSubdirectory) ?? []
    XCTAssertFalse(urls.isEmpty, "WhatsNew/entries must be bundled as a folder reference")
    let versions = AppChangelog.loadVersionStarts()
    for url in urls {
      let name = url.lastPathComponent
      let fragment = try AppChangelog.decodeFragment(
        Data(contentsOf: url), fallbackID: url.deletingPathExtension().lastPathComponent,
        versions: versions)
      XCTAssertFalse(fragment.ru.isEmpty, "\(name): ru bullets are required")
      XCTAssertFalse(fragment.en.isEmpty, "\(name): en bullets are required")
      XCTAssertNotNil(fragment.date, "\(name): date sorts the list")
    }
  }

  /// Sasha 2026-12-17: one short plain line per note, typed New / Improved / Fixed, the same
  /// notes in both languages. A long paragraph fails here instead of reaching the popup.
  func testBundledNotesAreShortAndTyped() throws {
    let versions = AppChangelog.loadVersionStarts()
    for url in Bundle.main.urls(forResourcesWithExtension: "json",
                                subdirectory: AppChangelog.entriesSubdirectory) ?? [] {
      let name = url.lastPathComponent
      let fragment = try AppChangelog.decodeFragment(
        Data(contentsOf: url), fallbackID: url.deletingPathExtension().lastPathComponent,
        versions: versions)
      XCTAssertEqual(fragment.ru.count, fragment.en.count, "\(name): one en line per ru line")
      for note in fragment.ru + fragment.en {
        XCTAssertNotNil(note.kind, "\(name): \"kind\" is new, improved or fixed")
        XCTAssertLessThanOrEqual(note.text.count, AppChangelog.maxNoteLength,
                                 "\(name): «\(note.text)» is too long — one short plain line")
      }
    }
  }

  /// A device lists only notes for it (or for every device), grouped New → Improved → Fixed.
  func testNotesFilterByPlatformAndGroupByKind() throws {
    let versions = try AppChangelog.decodeVersionStarts(Data("""
    {"versions":[{"version":"1.1","since":"2026-01-01"}]}
    """.utf8))
    let fix = try AppChangelog.decodeFragment(Data("""
    {"date":"2026-12-17","kind":"fixed","platforms":["iphone"],"ru":["Починили"],"en":["Fixed it"]}
    """.utf8), fallbackID: "fix", versions: versions)
    let added = try AppChangelog.decodeFragment(Data("""
    {"date":"2026-12-16","kind":"new","ru":["Добавили"],"en":["Added"]}
    """.utf8), fallbackID: "new", versions: versions)
    let catalog = AppChangelog.merge(legacy: .empty, fragments: [fix, added])
    let entry = try XCTUnwrap(catalog.entry(for: "1.1"))
    XCTAssertEqual(entry.bullets(languageCode: "en", platform: .tv).map(\.text), ["Added"])
    XCTAssertEqual(entry.bullets(languageCode: "en", platform: .iphone).map(\.text), ["Fixed it", "Added"])

    let iphone = entry.bullets(languageCode: "ru", platform: .iphone)
    XCTAssertEqual(AppChangelog.Note.grouped(iphone).map(\.kind), [.new, .fixed])
    XCTAssertEqual(AppChangelog.Note.plainText(iphone, languageCode: "ru"),
                   "Новое\n• Добавили\n\nИсправлено\n• Починили")

    let defaults = try makeDefaults()
    defaults.set("1.0", forKey: AppChangelog.lastSeenVersionKey)
    XCTAssertEqual(catalog.pendingWhatsNew(currentVersion: "1.1", languageCode: "ru", platform: .mac,
                                           defaults: defaults)?.bullets.map(\.text), ["Добавили"])
  }

  /// A note reworded twice stays seen under its first wording.
  func testRewordedChainStaysSeen() throws {
    let defaults = try makeDefaults()
    let before = try AppChangelog.decode(Self.sampleJSON)
    before.markSeen(currentVersion: "1.1", defaults: defaults)
    var after = try AppChangelog.decode(Data("""
    {"entries":[{"version":"1.1","ru":["Третье"],"en":["Third"]}]}
    """.utf8))
    let hex = { (text: String) in String(AppChangelog.bulletDigest(text), radix: 16) }
    after.reworded = try AppChangelog.decodeReworded(Data("""
    {"reworded": [["\(hex("Третье"))", "\(hex("Второе"))"], ["\(hex("Второе"))", "\(hex("Новое в 1.1"))"], ["\(hex("Third"))", "\(hex("New in 1.1"))"]]}
    """.utf8))
    XCTAssertNil(after.pendingWhatsNew(currentVersion: "1.1", languageCode: "ru", defaults: defaults))
  }

  /// An entry's version comes from its date and `WhatsNew/versions.json` (a bump adds its
  /// line there by itself: .github/workflows/whats-new-versions.yml), never ahead of the app.
  func testNoEntryIsAheadOfTheApp() throws {
    let running = Bundle.main.appVersionLong
    XCTAssertFalse(AppChangelog.loadVersionStarts().isEmpty, "WhatsNew/versions.json must ship")
    for fragment in AppChangelog.loadFragments() {
      XCTAssertNotEqual(AppChangelog.compareVersions(fragment.version, running), .orderedDescending,
                        "\(fragment.id): version \(fragment.version) is newer than the app (\(running))")
    }
  }

  func testVersionFollowsTheEntryDate() throws {
    let versions = try AppChangelog.decodeVersionStarts(Data("""
    {"versions":[{"version":"1.0.1","since":"2026-11-27"},{"version":"1.0","since":"2026-08-01"}]}
    """.utf8))
    XCTAssertEqual(AppChangelog.version(forDate: "2026-11-26", versions: versions), "1.0")
    XCTAssertEqual(AppChangelog.version(forDate: "2026-11-27", versions: versions), "1.0.1")
    XCTAssertEqual(AppChangelog.version(forDate: "2026-12-10", versions: versions), "1.0.1")
    XCTAssertEqual(AppChangelog.version(forDate: "2026-01-01", versions: versions), "1.0")
    XCTAssertEqual(AppChangelog.version(forDate: nil, versions: versions), "1.0.1")

    let dated = try AppChangelog.decodeFragment(Data("""
    {"date":"2026-12-10","ru":["Раз"],"en":["One"]}
    """.utf8), fallbackID: "2026-12-10-one", versions: versions)
    XCTAssertEqual(dated.version, "1.0.1")
    let pinned = try AppChangelog.decodeFragment(Data("""
    {"version":"1.0.1","date":"2026-11-26","ru":["Два"],"en":["Two"]}
    """.utf8), fallbackID: "2026-11-26-two", versions: versions)
    XCTAssertEqual(pinned.version, "1.0.1")
  }

  func testFreshInstallMarksEverythingSeenAndDoesNotPrompt() throws {
    let defaults = try makeDefaults()
    let catalog = try AppChangelog.decode(Self.sampleJSON)
    XCTAssertNil(catalog.pendingWhatsNew(currentVersion: "1.1", languageCode: "ru", defaults: defaults))
    XCTAssertEqual(defaults.string(forKey: AppChangelog.lastSeenVersionKey), "1.1")
    XCTAssertNil(catalog.pendingWhatsNew(currentVersion: "1.1", languageCode: "ru", defaults: defaults))
  }

  /// Installs from before the seen list recorded only the version, and were never shown
  /// anything: every bullet is new to them.
  func testInstallWithOnlyALastSeenVersionSeesEverything() throws {
    let defaults = try makeDefaults()
    defaults.set("1.0", forKey: AppChangelog.lastSeenVersionKey)
    let catalog = try AppChangelog.decode(Self.sampleJSON)
    let pending = catalog.pendingWhatsNew(currentVersion: "1.0", languageCode: "ru", defaults: defaults)
    XCTAssertEqual(pending?.bullets, ["Новое в 1.1", "Старое"])
  }

  /// The marketing version does not move between TestFlight builds; a bullet added to
  /// the same version is what makes the next build show the popup — and only that bullet.
  func testABulletAddedToTheSameVersionPromptsOnce() throws {
    let defaults = try makeDefaults()
    let before = try AppChangelog.decode(Self.sampleJSON)
    before.markSeen(currentVersion: "1.1", defaults: defaults)
    XCTAssertNil(before.pendingWhatsNew(currentVersion: "1.1", languageCode: "en", defaults: defaults))

    let after = try AppChangelog.decode(Data("""
    {
      "entries": [
        {"version": "1.0", "ru": ["Старое"], "en": ["Old"]},
        {"version": "1.1", "ru": ["Свежее", "Новое в 1.1"], "en": ["Fresh", "New in 1.1"]}
      ]
    }
    """.utf8))
    XCTAssertEqual(after.pendingWhatsNew(currentVersion: "1.1", languageCode: "en", defaults: defaults)?.bullets,
                   ["Fresh"])
    XCTAssertEqual(after.pendingWhatsNew(currentVersion: "1.1", languageCode: "ru", defaults: defaults)?.bullets,
                   ["Свежее"])

    after.markSeen(currentVersion: "1.1", defaults: defaults)
    XCTAssertNil(after.pendingWhatsNew(currentVersion: "1.1", languageCode: "en", defaults: defaults))
    XCTAssertNil(after.pendingWhatsNew(currentVersion: "1.1", languageCode: "ru", defaults: defaults))
  }

  /// A wording fix (`WhatsNew/reworded.json`) does not bring a shown note back as new.
  func testRewordedBulletStaysSeen() throws {
    let defaults = try makeDefaults()
    let before = try AppChangelog.decode(Self.sampleJSON)
    before.markSeen(currentVersion: "1.1", defaults: defaults)

    var after = try AppChangelog.decode(Data("""
    {
      "entries": [
        {"version": "1.0", "ru": ["Старое"], "en": ["Old"]},
        {"version": "1.1", "ru": ["Новое в 1.1 (поправлено)", "Свежее"], "en": ["New in 1.1", "Fresh"]}
      ]
    }
    """.utf8))
    let hex = { (text: String) in String(AppChangelog.bulletDigest(text), radix: 16) }
    after.reworded = try AppChangelog.decodeReworded(Data("""
    {"reworded": [["\(hex("Новое в 1.1 (поправлено)"))", "\(hex("Новое в 1.1"))"]]}
    """.utf8))
    XCTAssertEqual(after.pendingWhatsNew(currentVersion: "1.1", languageCode: "ru", defaults: defaults)?.bullets,
                   ["Свежее"])
  }

  /// Every pair in the bundled `reworded.json` parses, and the bundle has a launch stamp.
  func testBundledRewordedAndStamp() throws {
    XCTAssertFalse(AppChangelog.loadReworded().isEmpty, "WhatsNew/reworded.json must ship")
    let defaults = try makeDefaults()
    XCTAssertNotNil(AppChangelog.bundleStamp())
    XCTAssertFalse(AppChangelog.bundleAlreadyShown(defaults: defaults))
    AppChangelog.recordBundleShown(defaults: defaults)
    XCTAssertTrue(AppChangelog.bundleAlreadyShown(defaults: defaults))
  }

  /// The old seen list held whole bullet texts. It is read once, kept as digests, and
  /// dropped, so nothing already shown comes back and the text stops taking space.
  func testLegacyTextSeenListMigratesToDigests() throws {
    let defaults = try makeDefaults()
    defaults.set("1.1", forKey: AppChangelog.lastSeenVersionKey)
    defaults.set(["Старое", "Old"], forKey: AppChangelog.legacySeenBulletsKey)
    let catalog = try AppChangelog.decode(Self.sampleJSON)
    XCTAssertEqual(catalog.pendingWhatsNew(currentVersion: "1.1", languageCode: "ru", defaults: defaults)?.bullets,
                   ["Новое в 1.1"])
    XCTAssertNil(defaults.object(forKey: AppChangelog.legacySeenBulletsKey))
    XCTAssertEqual(AppChangelog.unpack(try XCTUnwrap(defaults.data(forKey: AppChangelog.seenBulletsKey))),
                   Set(["Старое", "Old"].map(AppChangelog.bulletDigest)))
    XCTAssertEqual(defaults.data(forKey: AppChangelog.seenBulletsKey)?.count, 16)
  }

  /// The hex digest list from the first fix (one day on main) converts without loss.
  func testHexDigestListMigratesToPackedHashes() throws {
    let defaults = try makeDefaults()
    defaults.set("1.1", forKey: AppChangelog.lastSeenVersionKey)
    let hex = ["Старое", "Old"].map { String(AppChangelog.bulletDigest($0), radix: 16) }
    defaults.set(hex, forKey: AppChangelog.legacySeenDigestsKey)
    let catalog = try AppChangelog.decode(Self.sampleJSON)
    XCTAssertEqual(catalog.pendingWhatsNew(currentVersion: "1.1", languageCode: "en", defaults: defaults)?.bullets,
                   ["New in 1.1"])
    XCTAssertNil(defaults.object(forKey: AppChangelog.legacySeenDigestsKey))
  }

  func testNewestFirstOrdersByVersion() throws {
    let catalog = try AppChangelog.decode(Self.sampleJSON)
    XCTAssertEqual(catalog.newestFirst.map(\.version), ["1.1", "1.0"])
  }

  /// New contributions live as isolated files; they prepend onto the legacy version
  /// group and sort by date (newest first) without editing the mega-file.
  func testFragmentsMergeAheadOfLegacyAndSortByDate() throws {
    let legacy = try AppChangelog.decode(Self.sampleJSON)
    let older = try AppChangelog.decodeFragment(Data("""
    {
      "version": "1.1",
      "date": "2026-11-01",
      "ru": ["Старый фрагмент"],
      "en": ["Older fragment"]
    }
    """.utf8), fallbackID: "2026-11-01-older")
    let newer = try AppChangelog.decodeFragment(Data("""
    {
      "version": "1.1",
      "date": "2026-11-26",
      "ru": ["Новый фрагмент"],
      "en": ["Newer fragment"]
    }
    """.utf8), fallbackID: "2026-11-26-newer")

    let catalog = AppChangelog.merge(legacy: legacy, fragments: [older, newer])
    let entry = try XCTUnwrap(catalog.entry(for: "1.1"))
    XCTAssertEqual(entry.ru, ["Новый фрагмент", "Старый фрагмент", "Новое в 1.1"])
    XCTAssertEqual(entry.en, ["Newer fragment", "Older fragment", "New in 1.1"])
    XCTAssertEqual(entry.date, "2026-11-26")
  }

  func testFragmentCreatesVersionMissingFromLegacy() throws {
    let legacy = try AppChangelog.decode(Data("""
    {"entries":[{"version":"1.0","ru":["Старое"],"en":["Old"]}]}
    """.utf8))
    let fragment = try AppChangelog.decodeFragment(Data("""
    {
      "version": "1.2",
      "date": "2026-12-01",
      "ru": ["Два"],
      "en": ["Two"]
    }
    """.utf8), fallbackID: "2026-12-01-two")

    let catalog = AppChangelog.merge(legacy: legacy, fragments: [fragment])
    XCTAssertEqual(catalog.newestFirst.map(\.version), ["1.2", "1.0"])
    XCTAssertEqual(catalog.entry(for: "1.2")?.en, ["Two"])
  }

  func testLoadFragmentsFromDirectoryUsesFilenameAsID() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("WhatsNewEntries-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let url = directory.appendingPathComponent("2026-11-20-sample.json")
    try Data("""
    {"version":"1.0","date":"2026-11-20","ru":["Раз"],"en":["One"]}
    """.utf8).write(to: url)

    let fragments = AppChangelog.loadFragments(from: [url])
    XCTAssertEqual(fragments.count, 1)
    XCTAssertEqual(fragments[0].id, "2026-11-20-sample")
    XCTAssertEqual(fragments[0].en, ["One"])
  }

  private func makeDefaults() throws -> UserDefaults {
    let suite = "AppChangelogTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    addTeardownBlock {
      UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }
    return defaults
  }

  private static let sampleJSON = Data("""
  {
    "entries": [
      {"version": "1.0", "ru": ["Старое"], "en": ["Old"]},
      {"version": "1.1", "ru": ["Новое в 1.1"], "en": ["New in 1.1"]}
    ]
  }
  """.utf8)
}
