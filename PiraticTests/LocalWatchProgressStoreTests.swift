//
//  LocalWatchProgressStoreTests.swift
//  PiraticTests
//
//  Persistence of local resume points through SwiftData: what a relaunch reads back,
//  per-episode records, and clearing. A second store on the same container stands in
//  for the relaunch.
//

import XCTest
import SwiftData
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
@testable import Piratic

final class LocalWatchProgressStoreTests: XCTestCase {

  private var container: ModelContainer!

  override func setUpWithError() throws {
    let configuration = ModelConfiguration(schema: WatchLibrary.schema,
                                           isStoredInMemoryOnly: true,
                                           cloudKitDatabase: .none)
    container = try ModelContainer(for: WatchLibrary.schema, configurations: configuration)
  }

  private let seriesID = 4242
  private let filmID = 777

  @MainActor
  func testFilmResumePointSurvivesRelaunch() async {
    let store = LocalWatchProgressStore(container: container)
    store.cacheItem(.mock(id: filmID, type: "movie"))
    store.recordProgress(mediaId: filmID, position: 600, duration: 6000, season: nil, episode: 1)
    await store.flush()

    let relaunched = LocalWatchProgressStore(container: container)
    let entry = relaunched.entry(forId: filmID, season: nil, episode: nil)
    XCTAssertEqual(entry?.position, 600)
    XCTAssertEqual(entry?.item.id, filmID, "the payload snapshot comes back with the record")
    XCTAssertNotNil(relaunched.snapshot(for: filmID))
  }

  @MainActor
  func testEachEpisodeKeepsItsOwnRecord() async {
    let store = LocalWatchProgressStore(container: container)
    store.cacheItem(.mock(id: seriesID, type: "serial"))
    store.recordFinished(mediaId: seriesID, duration: 2400, season: 1, episode: 3)
    store.recordProgress(mediaId: seriesID, position: 300, duration: 2400, season: 1, episode: 4)
    await store.flush()

    let relaunched = LocalWatchProgressStore(container: container)
    let records = relaunched.records(forItem: seriesID)
    XCTAssertEqual(Set(records.compactMap(\.episode)), [3, 4])
    XCTAssertEqual(relaunched.entry(forId: seriesID, season: 1, episode: 4)?.position, 300)
    // A finished episode is a tombstone, not a resume point.
    XCTAssertNil(relaunched.entry(forId: seriesID, season: 1, episode: 3))
    XCTAssertEqual(relaunched.allEntries().first?.episode, 4, "newest record per title")
  }

  /// No payload, no card — but the play keeps its date and position, on disk too:
  /// Continue Watching orders the row by it (2026-11-28, a title watched on the iPad
  /// lost its place hours later).
  @MainActor
  func testAPlayWithoutAPayloadKeepsItsDateButDrawsNoCard() async {
    let store = LocalWatchProgressStore(container: container)
    store.recordProgress(mediaId: filmID, position: 600, duration: 6000, season: nil, episode: 1)
    XCTAssertNil(store.entry(forId: filmID, season: nil, episode: nil))
    XCTAssertTrue(store.allEntries().isEmpty)
    XCTAssertEqual(store.lastPlayedByItemID()[filmID]?.position, 600)
    await store.flush()

    let relaunched = LocalWatchProgressStore(container: container)
    XCTAssertEqual(relaunched.lastPlayedByItemID()[filmID]?.position, 600)
    relaunched.cacheItem(.mock(id: filmID, type: "movie"))
    XCTAssertEqual(relaunched.entry(forId: filmID, season: nil, episode: nil)?.position, 600,
                   "the card appears once the payload is known")
  }

  @MainActor
  func testLastPlayedKeepsTheNewestEpisodePerTitle() async {
    let store = LocalWatchProgressStore(container: container)
    store.cacheItem(.mock(id: seriesID, type: "serial"))
    store.recordProgress(mediaId: seriesID, position: 300, duration: 2400, season: 1, episode: 6)
    store.recordFinished(mediaId: seriesID, duration: 2400, season: 1, episode: 7)
    let played = store.lastPlayedByItemID()
    XCTAssertEqual(played.count, 1)
    XCTAssertEqual(played[seriesID]?.episode, 7, "a finished episode is still the newest play")
  }

  @MainActor
  func testClearRemovesEveryRecordOfTheTitle() async {
    let store = LocalWatchProgressStore(container: container)
    store.cacheItem(.mock(id: seriesID, type: "serial"))
    store.recordProgress(mediaId: seriesID, position: 300, duration: 2400, season: 1, episode: 1)
    store.recordProgress(mediaId: seriesID, position: 300, duration: 2400, season: 1, episode: 2)
    store.clear(id: seriesID)
    await store.flush()

    XCTAssertTrue(store.records(forItem: seriesID).isEmpty)
    let relaunched = LocalWatchProgressStore(container: container)
    XCTAssertTrue(relaunched.records(forItem: seriesID).isEmpty)
    XCTAssertTrue(relaunched.allEntries().isEmpty)
  }

  /// Writers on several threads: the disk ends where memory ends. Queued after the lock,
  /// two writes could reach the writer in the other order and a relaunch read an older
  /// position than the one the app had shown.
  @MainActor
  func testConcurrentWritesLandInMemoryOrder() async {
    let store = LocalWatchProgressStore(container: container)
    store.cacheItem(.mock(id: filmID, type: "movie"))
    let id = filmID
    DispatchQueue.concurrentPerform(iterations: 200) { @Sendable step in
      store.recordProgress(mediaId: id, position: Double(600 + step), duration: 6000,
                           season: nil, episode: 1)
    }
    await store.flush()

    let shown = store.entry(forId: filmID, season: nil, episode: nil)?.position
    let relaunched = LocalWatchProgressStore(container: container)
    XCTAssertNotNil(shown)
    XCTAssertEqual(relaunched.entry(forId: filmID, season: nil, episode: nil)?.position, shown)
  }

  @MainActor
  func testAutomaticDownloadsRespectFinishedAndCancelledEpisodes() throws {
    var context = AppContext.shared
    context.localProgressStore = LocalWatchProgressStore(container: container)
    let episodes = try XCTUnwrap(series().seasons?.first?.episodes)
    context.localProgressStore.recordFinished(mediaId: seriesID, duration: 2400, season: 1, episode: 1)
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = "\(seriesID)|1|2"
    AutomaticDownloadExclusions(defaults: defaults).set(key, excluded: true)
    let restored = AutomaticDownloadExclusions(defaults: defaults)
    for origin in [DownloadOrigin.continueWatching, .newEpisodes, .manual] {
      let allowed = episodes.filter {
        origin.allows(id: seriesID, season: 1, episode: $0, excluded: restored.keys, context: context)
      }
      XCTAssertEqual(allowed.map(\.number), origin == .manual ? [1, 2, 3] : [3])
    }
    restored.set(key, excluded: false)
    XCTAssertTrue(restored.keys.isEmpty)
  }

  @MainActor
  func testAutomaticDownloadsWaitForNewsAfterSignIn() throws {
    let suite = "AutoContinueDownloads.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    typealias Place = AutoContinueDownloads.Place
    let hour = AutoContinueDownloads.cooldown, start = Date(timeIntervalSince1970: 1_000_000)
    func due(_ places: [Place], after time: TimeInterval, atOnce: Bool = false) -> [Int] {
      AutoContinueDownloads.due(places, atOnce: atOnce, now: start.addingTimeInterval(time), defaults: defaults).map(\.id)
    }
    let first = Place(id: 1, season: 1, episode: 3), second = Place(id: 2, season: 2, episode: 7)
    // The row a sign-in brings asks for nothing, however long it stands. An empty one before
    // it is not the row.
    XCTAssertEqual(due([], after: 0), [])
    XCTAssertEqual(due([first, second], after: 0), [])
    XCTAssertEqual(due([first, second], after: hour * 5), [])

    // A series followed now waits an hour, and every episode marked starts the hour over.
    var followed = Place(id: 3, season: 1, episode: 1)
    let t = hour * 6
    XCTAssertEqual(due([followed, first, second], after: t), [])
    followed = Place(id: 3, season: 4, episode: 6)
    XCTAssertEqual(due([followed, first, second], after: t + hour * 0.9), [])
    XCTAssertEqual(due([followed, first, second], after: t + hour * 1.5), [])
    XCTAssertEqual(due([followed, first, second], after: t + hour * 1.9), [3])
    // So does watching on.
    followed.progress = 0.4
    XCTAssertEqual(due([followed, first, second], after: t + hour * 2), [])

    // Turned on by hand: what is there, now.
    XCTAssertEqual(due([first, second], after: t + hour * 2, atOnce: true), [1, 2])
    AutoContinueDownloads.waitForNewsAfterSignIn(defaults: defaults)
    XCTAssertEqual(due([first, second], after: t + hour * 9), [])
  }

  func testMissingSegmentFallsBackToMuxedAudioOnlyOnce() throws {
    let links = URLInfo(http: "", hls: "https://example.invalid/video.m3u8",
                        hls4: "https://example.invalid/master.m3u8", hls2: "https://example.invalid/muxed.m3u8")
    let file = FileInfo(codec: "h264", w: 1920, h: 960, quality: "1080p", qualityID: 4, url: links)
    let master = try XCTUnwrap(URL(string: links.hls4))
    let missing = NSError(domain: "CoreMediaErrorDomain", code: -12938)
    let retry = try XCTUnwrap(HLSDownloadRecovery.muxedURL(after: missing, current: master, files: [file], quality: nil))
    XCTAssertEqual(retry.absoluteString, links.hls2)
    let voiced = FileInfo(codec: file.codec, w: file.w, h: file.h, quality: file.quality, qualityID: file.qualityID,
                          url: URLInfo(http: "", hls: "https://cdn.example/f.mp4/master-v1a1.m3u8?loc=nl",
                                       hls4: links.hls4, hls2: links.hls2))
    for (audio, link) in [(3, "https://cdn.example/f.mp4/master-v1a3.m3u8?loc=nl"), (1, links.hls2)] {
      XCTAssertEqual(HLSDownloadRecovery.muxedURL(after: missing, current: master, files: [voiced], quality: nil,
                                                  audio: audio)?.absoluteString, link)
    }
    XCTAssertNil(HLSDownloadRecovery.muxedURL(after: missing, current: retry, files: [file], quality: nil))
    XCTAssertNil(HLSDownloadRecovery.muxedURL(after: URLError(.timedOut) as NSError,
                                              current: master, files: [file], quality: nil))
  }

  func testALostPackageFileStartsTheDownloadOver() {
    let lost = NSError(domain: "CoreMediaErrorDomain", code: -17913)
    XCTAssertTrue(HLSDownloadRecovery.restartsAfterLostFile(lost, attempt: 0))
    XCTAssertFalse(HLSDownloadRecovery.restartsAfterLostFile(lost, attempt: 2))
    XCTAssertFalse(HLSDownloadRecovery.restartsAfterLostFile(URLError(.timedOut) as NSError, attempt: 0))
  }

  /// A refusal is not the end of a download: it is tried again, later each time, and only what
  /// cannot be helped ends at once.
  func testADownloadThatBrokeOffIsTriedAgainLater() {
    typealias Recovery = HLSDownloadRecovery
    func media(_ code: Int) -> NSError { NSError(domain: "CoreMediaErrorDomain", code: code) }
    XCTAssertEqual(Recovery.cause(of: media(-16845)), .rateLimited)
    XCTAssertEqual(Recovery.cause(of: media(-12660)), .refused)
    XCTAssertEqual(Recovery.cause(of: NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown,
                                              userInfo: [NSUnderlyingErrorKey: media(-12660)])), .refused)
    XCTAssertEqual(Recovery.cause(of: URLError(.timedOut) as NSError), .broken)
    XCTAssertEqual(Recovery.cause(of: nil), .broken)
    XCTAssertNil(Recovery.cause(of: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)))
    for cause in [Recovery.Cause.rateLimited, .refused, .broken] {
      let waits = (0..<20).compactMap { Recovery.delay(cause, attempt: $0) }
      XCTAssertGreaterThanOrEqual(waits.count, 6)
      XCTAssertEqual(waits, waits.sorted())
      XCTAssertGreaterThanOrEqual(waits[0], 10)
      XCTAssertNil(Recovery.delay(cause, attempt: 19))
    }
  }

  /// What was fetched is kept while going on from it may help.
  func testAPackageIsKeptWhileItsAddressMayStillAnswer() {
    XCTAssertTrue(HLSDownloadRecovery.keepsPackage(after: .broken, wasContinued: false, gained: true, attempt: 0))
    XCTAssertFalse(HLSDownloadRecovery.keepsPackage(after: .broken, wasContinued: false, gained: false, attempt: 0))
    XCTAssertTrue(HLSDownloadRecovery.keepsPackage(after: .broken, wasContinued: true, gained: false, attempt: 2))
    XCTAssertFalse(HLSDownloadRecovery.keepsPackage(after: .broken, wasContinued: true, gained: false, attempt: 3))
    XCTAssertTrue(HLSDownloadRecovery.keepsPackage(after: .broken, wasContinued: true, gained: true, attempt: 5))
    XCTAssertFalse(HLSDownloadRecovery.keepsPackage(after: .refused, wasContinued: true, gained: false, attempt: 2))
  }

  /// The app is looked at again when a series' hour is over, without being opened.
  @MainActor
  func testTheNextAutomaticLookIsWhenTheHourEnds() throws {
    let start = Date(timeIntervalSince1970: 2_000_000)
    let suite = "auto-next-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = AutoContinueDownloads.Place(id: 1, season: 1, episode: 1)
    _ = AutoContinueDownloads.due([first], now: start, defaults: defaults)
    XCTAssertNil(AutoContinueDownloads.nextDue(now: start, defaults: defaults))
    let next = AutoContinueDownloads.Place(id: 1, season: 1, episode: 2)
    _ = AutoContinueDownloads.due([next], now: start, defaults: defaults)
    XCTAssertEqual(AutoContinueDownloads.nextDue(now: start, defaults: defaults),
                   start.addingTimeInterval(AutoContinueDownloads.cooldown))
    XCTAssertNil(AutoContinueDownloads.nextDue(now: start.addingTimeInterval(4000), defaults: defaults))
  }

  private func series() throws -> MediaItem {
    let watching = try JSONDecoder().decode(SeasonWatching.self, from: Data(#"{"status": 0}"#.utf8))
    var item = MediaItem.mock(id: seriesID, type: "serial")
    item.seasons = [Season(id: 1, title: "", number: 1, watching: watching, episodes: (1...3).map {
      Episode(id: 10 + $0, title: "", thumbnail: "", duration: 2_400, tracks: 1, number: $0, ac3: 0,
              audios: [], watched: -1, watching: EpisodeWatching(status: -1, time: 0),
              subtitles: [], files: [])
    })]
    return item
  }

  /// A position the player wrote lands on its episode, starts it, and leaves the others.
  @MainActor
  func testPositionsAreLaidOverTheRightEpisode() throws {
    let store = LocalWatchProgressStore(container: container)
    var item = try series()
    store.cacheItem(item)
    let asked = Date(timeIntervalSinceNow: -60)
    store.recordProgress(mediaId: seriesID, position: 900, duration: 2_400, season: 1, episode: 2)

    XCTAssertTrue(store.layPositions(over: &item, writtenAfter: asked))
    XCTAssertEqual(item.seasons?[0].episodes.map(\.watching.time), [0, 900, 0])
    XCTAssertEqual(item.seasons?[0].episodes.map(\.watched), [-1, 0, -1])
    XCTAssertFalse(store.layPositions(over: &item, writtenAfter: asked), "nothing left to change")
  }

  /// A copy opened before kino.pub answers takes the episodes finished here or on another
  /// device, so the rail opens on the next one; unfinished points do not touch it.
  @MainActor
  func testFinishedEpisodesAreLaidOverAnOlderCopy() throws {
    let store = LocalWatchProgressStore(container: container)
    var item = try series()
    let now = Date().timeIntervalSince1970
    XCTAssertTrue(store.mergeFromCloud(records: [point(1, position: 2_400, at: now - 120),
                                                 point(2, position: 600, at: now - 60)],
                                       cleared: [:]))

    XCTAssertTrue(store.layFinishedEpisodes(over: &item))
    XCTAssertEqual(item.seasons?[0].episodes.map(\.isWatched), [true, false, false])
    XCTAssertEqual(item.seasons?[0].episodes.map(\.watching.time), [2_400, 0, 0], "the unfinished point stays out")
    XCTAssertFalse(store.layFinishedEpisodes(over: &item), "nothing left to change")
  }

  /// Left at 12 minutes on the phone, then played from «Загружено» on the Mac, where the
  /// title was never opened (Sasha, 2027-01-01): the row had the place, the player began at zero.
  @MainActor
  func testADownloadOpensWhereAnotherDeviceStopped() throws {
    var context = AppContext.shared
    let store = LocalWatchProgressStore(container: container)
    context.localProgressStore = store
    DownloadWatched.accountItems = [:]
    defer { DownloadWatched.accountItems = [:] }
    func download(_ episode: Int, from source: String? = nil) -> DownloadMeta {
      var meta = DownloadMeta(id: seriesID, files: [], originalTitle: "", localizedTitle: "", imageUrl: "",
                              metadata: WatchingMetadata(id: seriesID, video: episode, season: 1))
      meta.source = source.map { DownloadSource(id: $0, season: 1, episode: episode) }
      return meta
    }
    func place(_ meta: DownloadMeta) -> TimeInterval? { DownloadWatched.resumePosition(of: meta, context: context) }

    // Through iCloud: a place without a payload.
    let now = Date().timeIntervalSince1970
    store.mergeFromCloud(records: [point(1, position: 720, at: now - 60), point(2, position: 2_400, at: now - 60)],
                         cleared: [:])
    XCTAssertNil(store.snapshot(for: seriesID))
    for source in [nil, "filmix", "plex", "jellyfin", "soap4me"] { XCTAssertEqual(place(download(1, from: source)), 720) }
    XCTAssertEqual(store.resumePosition(forId: seriesID, season: 1, episode: 1), 720)
    XCTAssertNil(place(download(2)), "watched: from the beginning")
    XCTAssertNil(place(download(3)))

    // Through the account: only the payload the page brought knows it.
    var item = try series()
    for episode in item.seasons?[0].episodes ?? [] {
      item.updateEpisode(id: episode.id) { $0.watching = EpisodeWatching(status: $0.watching.status, time: 600) }
    }
    DownloadWatched.accountItems[seriesID] = item
    XCTAssertEqual(place(download(3, from: "filmix")), 600)
    XCTAssertEqual(place(download(1)), 720, "this device's store first, as on the row")
    XCTAssertNil(place(download(2)))
    store.recordUnwatched(mediaId: seriesID, duration: 2_400, season: 1, episode: 1)
    XCTAssertNil(place(download(1)), "marked as new here")
  }

  /// The queue that reads iCloud merges here while the main thread may be waiting for it
  /// (`CloudKeyValueStore.flush`): an observer on the main queue must not hold it.
  @MainActor
  func testAMergeOffTheMainThreadDoesNotWaitForIt() throws {
    let store = LocalWatchProgressStore(container: container)
    let records = [point(1, position: 600, at: Date().timeIntervalSince1970)]
    let told = expectation(description: "observer told")
    let observer = NotificationCenter.default.addObserver(
      forName: .localWatchRecordsDidChange, object: nil, queue: .main) { _ in told.fulfill() }
    defer { NotificationCenter.default.removeObserver(observer) }
    told.assertForOverFulfill = false
    let merged = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      store.mergeFromCloud(records: records, cleared: [:])
      merged.signal()
    }
    XCTAssertEqual(merged.wait(timeout: .now() + 5), .success)
    wait(for: [told], timeout: 5)
  }

  /// Watched from another source on TMDB's page: the place comes along to Кинопаб's page of
  /// the title, and neither goes back nor undoes what was done here since.
  @MainActor
  func testPlacesFromTMDBsPageGoOnHere() throws {
    let store = LocalWatchProgressStore(container: container)
    let official = (1...3).map {
      EpisodeSchedule(episodeNumber: $0, seasonNumber: 1, name: nil, runtime: 40, still: nil)
    }
    func place(_ episode: Int, _ position: Double, of duration: Double = 2_400, ago: TimeInterval) -> ExternalTitleProgress.Place {
      .init(season: 1, episode: episode, watch: WatchProgress(position: position, duration: duration),
            date: Date(timeIntervalSinceNow: -ago))
    }
    let item = try series()
    let places = [place(1, 1, of: 1, ago: 200), place(2, 600, ago: 100)]
    let carried = try XCTUnwrap(MediaItemModel.carrying(places, into: item, official: official, store: store))
    XCTAssertEqual(carried.seasons?[0].episodes.map(\.isWatched), [true, false, false])
    XCTAssertEqual(carried.seasons?[0].episodes[1].watching.time, 600)
    XCTAssertEqual(store.record(itemID: seriesID, season: 1, episode: 2)?.position, 600)
    XCTAssertNil(MediaItemModel.carrying(places, into: carried, official: official, store: store), "already here")
    XCTAssertNil(MediaItemModel.carrying([place(2, 12, ago: 0)], into: carried, official: official, store: store),
                 "Кинопаб is further on")

    store.recordUnwatched(mediaId: seriesID, duration: 2_400, season: 1, episode: 2)
    XCTAssertNil(MediaItemModel.carrying([places[1]], into: item, official: official, store: store), "marked as new since")
  }

  /// A mark kino.pub refused is taken back: the copy no longer opens past the episode, and
  /// only finishes inside the window count for a fresh payload.
  @MainActor
  func testRevertedAndOlderFinishesAreNotLaid() throws {
    let store = LocalWatchProgressStore(container: container)
    let finish = try XCTUnwrap(store.recordFinished(mediaId: seriesID, duration: 2_400, season: 1, episode: 1))
    XCTAssertNil(finish.previous)
    store.revertFinished(finish.value, to: finish.previous)
    var item = try series()
    XCTAssertFalse(store.layFinishedEpisodes(over: &item))
    XCTAssertEqual(store.record(itemID: seriesID, season: 1, episode: 1)?.position, 0)

    // A play head written after the mark, before the caller reads anything back, stays.
    let third = try XCTUnwrap(store.recordFinished(mediaId: seriesID, duration: 2_400, season: 1, episode: 3))
    store.recordProgress(mediaId: seriesID, position: 700, duration: 2_400, season: 1, episode: 3)
    XCTAssertEqual(third.value.position, 2_400, "the finish itself, not what replaced it")
    store.revertFinished(third.value, to: third.previous)
    XCTAssertEqual(store.record(itemID: seriesID, season: 1, episode: 3)?.position, 700)

    store.recordFinished(mediaId: seriesID, duration: 2_400, season: 1, episode: 2)
    XCTAssertFalse(store.layFinishedEpisodes(over: &item, since: Date(timeIntervalSinceNow: 60)))
    XCTAssertTrue(store.layFinishedEpisodes(over: &item, since: Date(timeIntervalSinceNow: -60)))
    XCTAssertEqual(item.seasons?[0].episodes.map(\.isWatched), [false, true, false])
  }

  /// The player's copy of the title is changed where the page says, and only that.
  @MainActor
  func testUpdatingTheSnapshotChangesWhatThePlayerReads() throws {
    let store = LocalWatchProgressStore(container: container)
    let item = try series()
    store.cacheItem(item)
    store.updateSnapshot(for: seriesID) { $0.updateEpisode(id: 12) { $0.watched = 1 } }
    XCTAssertEqual(store.snapshot(for: seriesID)?.seasons?[0].episodes.map(\.watched), [-1, 1, -1])
    XCTAssertEqual(item.seasons?[0].episodes.map(\.watched), [-1, -1, -1])
    store.updateSnapshot(for: 1) { _ in XCTFail("no such title") }
  }

  // MARK: - iCloud

  private func point(_ episode: Int?, position: Double, at seconds: TimeInterval) -> WatchRecordValue {
    WatchRecordValue(itemID: seriesID, season: episode == nil ? nil : 1, episode: episode,
                     position: position, duration: 2_400,
                     updatedAt: Date(timeIntervalSince1970: seconds))
  }

  /// Another device's newer point wins, an older one is ignored, and the merge reaches disk.
  @MainActor
  func testCloudMergeKeepsTheNewestPointPerEpisode() async {
    let store = LocalWatchProgressStore(container: container)
    let now = Date().timeIntervalSince1970
    store.recordProgress(mediaId: seriesID, position: 300, duration: 2_400, season: 1, episode: 1)

    XCTAssertTrue(store.mergeFromCloud(records: [point(1, position: 100, at: now - 3_600),
                                                 point(2, position: 900, at: now - 60)],
                                       cleared: [:]))
    XCTAssertEqual(store.record(itemID: seriesID, season: 1, episode: 1)?.position, 300, "this device's is newer")
    XCTAssertEqual(store.record(itemID: seriesID, season: 1, episode: 2)?.position, 900)
    XCTAssertFalse(store.mergeFromCloud(records: [point(2, position: 900, at: now - 60)], cleared: [:]),
                   "the same point again changes nothing")
    await store.flush()
    let relaunched = LocalWatchProgressStore(container: container)
    XCTAssertEqual(relaunched.record(itemID: seriesID, season: 1, episode: 2)?.position, 900)
  }

  /// «Убрать из Продолжить» on one device: an older copy from another device does not
  /// bring the title back, and a removal made elsewhere removes it here.
  @MainActor
  func testRemovalBeatsOlderPointsBothWays() {
    let store = LocalWatchProgressStore(container: container)
    let now = Date().timeIntervalSince1970
    store.recordProgress(mediaId: seriesID, position: 300, duration: 2_400, season: 1, episode: 1)
    store.clear(id: seriesID)
    XCTAssertFalse(store.mergeFromCloud(records: [point(1, position: 300, at: now - 10)], cleared: [:]))
    XCTAssertTrue(store.records(forItem: seriesID).isEmpty)
    XCTAssertNotNil(store.cloudExport(limit: 10).cleared[seriesID], "the removal is published")

    let other = LocalWatchProgressStore(container: WatchLibrary.makeInMemoryContainer())
    XCTAssertTrue(other.mergeFromCloud(records: [point(1, position: 300, at: now - 10),
                                                 point(2, position: 50, at: now + 10)],
                                       cleared: [:]))
    XCTAssertTrue(other.mergeFromCloud(records: [], cleared: [seriesID: Date(timeIntervalSince1970: now)]))
    XCTAssertNil(other.record(itemID: seriesID, season: 1, episode: 1), "older than the removal")
    XCTAssertNotNil(other.record(itemID: seriesID, season: 1, episode: 2), "played after it")
  }

  /// A removal made before this device had the point still keeps it from arriving.
  @MainActor
  func testRemovalWithoutALocalPointIsPublished() {
    let store = LocalWatchProgressStore(container: container)
    let now = Date().timeIntervalSince1970
    store.clear(id: seriesID)
    XCTAssertNotNil(store.cloudExport(limit: 10).cleared[seriesID])
    XCTAssertFalse(store.mergeFromCloud(records: [point(1, position: 300, at: now - 10)], cleared: [:]))
    store.clear(id: filmID, publish: false)
    XCTAssertNil(store.cloudExport(limit: 10).cleared[filmID], "fixture clean-up stays local")
  }

  /// Signing out wipes this device only: nothing is published as removed, and nothing
  /// played before it comes back from iCloud.
  @MainActor
  func testSignOutIsNotARemovalElsewhere() {
    let store = LocalWatchProgressStore(container: container)
    let now = Date().timeIntervalSince1970
    store.recordProgress(mediaId: seriesID, position: 300, duration: 2_400, season: 1, episode: 1)
    store.clearAll()
    XCTAssertTrue(store.cloudExport(limit: 10).cleared.isEmpty)
    XCTAssertFalse(store.mergeFromCloud(records: [point(1, position: 300, at: now - 10)], cleared: [:]))
    XCTAssertTrue(store.mergeFromCloud(records: [point(2, position: 60, at: now + 10)], cleared: [:]))
  }

  /// A point on either side of the watched line reads the same on the receiving device.
  func testCloudPayloadKeepsTheWatchedLine() {
    let points = [(5_099.97, 6_000.04), (85.01, 100.01), (84.99, 100.0)].map {
      WatchRecordValue(itemID: filmID, season: nil, episode: nil,
                       position: $0.0, duration: $0.1, updatedAt: Date(timeIntervalSince1970: 1))
    }
    let received = WatchProgressCloudSync.Payload(records: points, cleared: [:]).records
    XCTAssertEqual(received.map(\.watch.isResumable), points.map(\.watch.isResumable))
    XCTAssertEqual(received.map(\.watch.isFinished), points.map(\.watch.isFinished))
  }

  /// Removals survive a relaunch when the store keeps them.
  @MainActor
  func testRemovalsAreKeptAcrossRelaunch() throws {
    let suite = "LocalWatchProgressStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = LocalWatchProgressStore(container: container, tombstones: defaults)
    store.recordProgress(mediaId: filmID, position: 600, duration: 6_000, season: nil, episode: nil)
    store.clear(id: filmID)

    let relaunched = LocalWatchProgressStore(container: container, tombstones: defaults)
    XCTAssertNotNil(relaunched.cloudExport(limit: 10).cleared[filmID])
  }

  /// What goes to iCloud reads back as the same points.
  func testCloudPayloadRoundTrips() throws {
    let points = [point(nil, position: 600, at: 1_000), point(3, position: 1_200, at: 2_000)]
    let payload = WatchProgressCloudSync.Payload(records: points, cleared: [filmID: Date(timeIntervalSince1970: 5)])
    let decoded = try JSONDecoder().decode(WatchProgressCloudSync.Payload.self,
                                           from: JSONEncoder().encode(payload))
    XCTAssertEqual(decoded.records, points)
    XCTAssertEqual(decoded.clearedDates, [filmID: Date(timeIntervalSince1970: 5)])
  }

  /// An older build's store in Caches moves to the kept folder once, and never over a
  /// store already there.
  func testStoreMovesOutOfCachesOnce() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let old = root.appendingPathComponent("Caches")
    let new = root.appendingPathComponent("Support")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    try Data("store".utf8).write(to: old.appendingPathComponent("watch.store"))
    try Data("wal".utf8).write(to: old.appendingPathComponent("watch.store-wal"))

    XCTAssertTrue(WatchLibrary.moveStore(from: old, to: new))
    XCTAssertEqual(try Data(contentsOf: new.appendingPathComponent("watch.store")), Data("store".utf8))
    XCTAssertEqual(try Data(contentsOf: new.appendingPathComponent("watch.store-wal")), Data("wal".utf8))
    XCTAssertFalse(FileManager.default.fileExists(atPath: old.appendingPathComponent("watch.store").path))

    try Data("stale".utf8).write(to: old.appendingPathComponent("watch.store"))
    XCTAssertTrue(WatchLibrary.moveStore(from: old, to: new))
    XCTAssertEqual(try Data(contentsOf: new.appendingPathComponent("watch.store")), Data("store".utf8))
  }
}
