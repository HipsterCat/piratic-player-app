import Foundation
import KinoPubBackend
import PiraticMetadata
import Testing
@testable import Piratic

@MainActor
struct SourceDownloadsTests {
  private func meta(quality: String? = nil, source: DownloadSource? = nil, files: [FileInfo] = []) -> DownloadMeta {
    var meta = DownloadMeta(id: 42, files: files, originalTitle: "Title", localizedTitle: "Title", imageUrl: "",
                            metadata: WatchingMetadata(id: 42, video: 3, season: 1), quality: quality, episode: "S1E3")
    meta.source = source
    return meta
  }

  @Test("A wide 4K picture is 4K, not its height", arguments: [
    ("1740p", "4K"), ("2160p", "4K"), ("1080p", "HD"), ("816p", "HD"), ("720p", "HD"), ("480p", "SD"),
  ])
  func qualityMark(label: String, mark: String) {
    #expect(meta(quality: label).qualityMark == mark)
  }

  @Test("«Скачать» goes for the episode or the film it would download again")
  func namesTheSameDownload() {
    let episode = meta()
    #expect(DownloadsCenter.names(episode, itemID: 42, season: 1, video: 3))
    #expect(!DownloadsCenter.names(episode, itemID: 42, season: 1, video: 4))
    #expect(!DownloadsCenter.names(episode, itemID: 42, season: 2, video: 3))
    #expect(!DownloadsCenter.names(episode, itemID: 42, season: nil, video: nil))
    #expect(!DownloadsCenter.names(episode, itemID: 7, season: 1, video: 3))
    let film = DownloadMeta(id: 42, files: [], originalTitle: "Title", localizedTitle: "Title", imageUrl: "",
                            metadata: WatchingMetadata(id: 42, video: 1, season: nil), quality: nil, episode: nil)
    #expect(DownloadsCenter.names(film, itemID: 42, season: nil, video: nil))
    #expect(DownloadsCenter.names(film, itemID: 42, season: nil, video: 1))
    #expect(!DownloadsCenter.names(film, itemID: 42, season: nil, video: 2))
  }

  @Test("The source survives the record, and an older record has none")
  func coding() throws {
    let source = DownloadSource(id: "soap4me", season: 2, episode: 7)
    let kept = try JSONDecoder().decode(DownloadMeta.self, from: JSONEncoder().encode(meta(source: source)))
    #expect(kept.source == source)
    let old = try JSONDecoder().decode(DownloadMeta.self, from: JSONEncoder().encode(meta()))
    #expect(old.source == nil)
  }

  @Test("The address of the viewer's own server is not recorded")
  func recordURL() {
    #expect(meta(source: DownloadSource(id: "plex")).downloadRecordURL?.scheme == DownloadMeta.sourceScheme)
    #expect(meta(source: DownloadSource(id: "soap4me")).downloadRecordURL == nil)
    #expect(meta().downloadRecordURL == nil)
  }

  @Test("A watched download waits at least an hour", arguments: [
    (WatchedRemoval.afterHour, 1.0), (.afterDay, 24), (.afterWeek, 168),
  ])
  func removalDelay(rule: WatchedRemoval, hours: Double) {
    #expect(rule.delay == hours * 3_600)
    #expect(WatchedRemoval.never.delay == nil)
    #expect(WatchedRemoval(rawValue: 0) == .afterHour)
  }

  @Test("The wait starts over once a watched download has been played again")
  func removalClock() {
    let start = Date(timeIntervalSince1970: 1_000), later = Date(timeIntervalSince1970: 9_000)
    let first = DownloadsCleanup.watchedTimes(["a", "b"], stored: [:], now: start)
    #expect(DownloadsCleanup.watchedTimes(["a", "b"], stored: first, now: later) == first)
    // «a» is open in the player: it leaves the list, and comes back once closed.
    let playing = DownloadsCleanup.watchedTimes(["b"], stored: first, now: later)
    #expect(DownloadsCleanup.watchedTimes(["a", "b"], stored: playing, now: later) == ["a": 9_000, "b": 1_000])
  }

  @Test("A server's key is taken out of the address and nothing else is")
  func withoutKey() throws {
    let plex = try #require(URL(string: "http://server:32400/library/parts/1/file.mp4?X-Plex-Token=secret"))
    #expect(SourceDownloads.withoutKey(plex).absoluteString == "http://server:32400/library/parts/1/file.mp4")
    let jellyfin = try #require(URL(string: "http://server:8096/Videos/1/stream.mp4?static=true&ApiKey=secret"))
    #expect(SourceDownloads.withoutKey(jellyfin).absoluteString == "http://server:8096/Videos/1/stream.mp4?static=true")
  }

  @Test("A copy on the device belongs to the source it came from")
  func downloadKey() {
    #expect(VersionSourceMemory.id(forSourceKey: VersionSourceMemory.downloadKey("plex")) == "plex")
    #expect(VersionSourceMemory.id(forSourceKey: VersionSourceMemory.downloadKey("vkvideo")) == "vkvideo")
  }

  @Test("soap4.me's quality stays within the limit", arguments: [(480, 1), (720, 2), (1080, 3), (2160, 4)])
  func soapQuality(lines: Int, quality: Int) {
    #expect(PlaybackResolver.soap4meQuality(lines) == quality)
  }

  @Test("A failure names its own source")
  func failureText() {
    let own = DownloadFailureReason.refused.message(source: nil)
    let plex = DownloadFailureReason.refused.message(source: "Plex")
    #expect(own != plex)
    #expect(plex.contains("Plex"))
  }
}
