import Foundation
import KinoPubBackend

protocol UserActionsService: Sendable {
  func markWatch(id: Int, time: Int, video: Int?, season: Int?) async throws
  /// Toggles watched for a film (`video` usually 1) or one episode (`video` + `season`).
  /// Returns the new watched flag when the service sends one.
  @discardableResult
  func toggleWatching(id: Int, video: Int?, season: Int?) async throws -> Int?
  /// The same request with `status`, which seems to set the flag rather than flip it
  /// (`WatchedStatusCheck`). Returns the flag after it.
  func sendWatchedStatus(_ status: Int, id: Int, video: Int?, season: Int?) async throws -> Int?
  /// Subscribe / unsubscribe a series on the watchlist (`GET /v1/watching/togglewatchlist`).
  func toggleWatchlist(id: Int) async throws
  func createBookmarkFolder(title: String) async throws -> Int
  /// The unproven rename (`BookmarkRenameCheck`).
  func sendFolderUpdate(_ request: UpdateBookmarkFolderRequest) async throws
  func removeBookmarkFolder(id: Int) async throws
  func fetchWatchMark(id: Int, video: Int?, season: Int?) async throws -> WatchData
  /// Removes a title from history / Continue Watching.
  func clearHistoryForItem(id: Int) async throws
  /// Removes one episode/video from history.
  func clearHistoryForMedia(id: Int) async throws
  /// Removes one season's history. DESIGN: season-rail action chrome TBD.
  func clearHistoryForSeason(id: Int) async throws
  /// Casts a thumbs vote (`like=1` up, `like=0` down). One-shot — `voted: false` means already voted.
  @discardableResult
  func vote(id: Int, like: Int) async throws -> VoteData
}

extension UserActionsService {
  func sendWatchedStatus(_ status: Int, id: Int, video: Int?, season: Int?) async throws -> Int? { nil }
  func sendFolderUpdate(_ request: UpdateBookmarkFolderRequest) async throws {}

  /// The mark the viewer asked for, whatever Кинопаб had: its request only flips the flag, and a
  /// card from a list without marks («Недосмотрено») took it off a film already watched there.
  func setWatched(_ watched: Bool, id: Int, video: Int, season: Int?) async throws {
    guard let now = try await toggleWatching(id: id, video: video, season: season),
          (now > 0) != watched else { return }
    try await toggleWatching(id: id, video: video, season: season)
  }
}

/// Does `/v1/watching/toggle?…&status=1` set the mark or flip it? Asked once of the newest watched
/// episode in History: sent twice, and the episode put back as it was (Sasha, 2027-01-01).
/// Temporary: goes, with its button in Settings › Advanced, once the answer is known.
struct WatchedStatusCheck {
  struct Mark: Equatable {
    var status: Int
    var time: Int
  }

  struct Result: Equatable {
    /// What each of the two requests answered.
    var answers: [Int?]
    var before: Mark
    var after: Mark
    var restored: Mark
    /// Both left the episode watched: the request sets the mark.
    var setsMark: Bool { answers == [1, 1] && after.status == 1 }
    var isAsBefore: Bool { restored == before }
  }

  let service: UserActionsService

  /// The episode's own mark, out of the whole title's.
  func mark(id: Int, season: Int, video: Int) async throws -> Mark? {
    let item = try await service.fetchWatchMark(id: id, video: nil, season: nil).item
    return item.seasons?.first { $0.number == season }?.episodes.first { $0.number == video }
      .map { Mark(status: $0.status, time: Int($0.time)) }
  }

  /// Nil when the episode is not marked watched: nothing was sent then.
  func run(id: Int, season: Int, video: Int) async throws -> Result? {
    guard let before = try await mark(id: id, season: season, video: video), before.status == 1 else { return nil }
    var answers: [Int?] = []
    do {
      for _ in 0..<2 {
        answers.append(try await service.sendWatchedStatus(1, id: id, video: video, season: season))
      }
    } catch {
      _ = try await restore(before, id: id, season: season, video: video)
      throw error
    }
    let after = try await mark(id: id, season: season, video: video) ?? before
    let restored = try await restore(before, id: id, season: season, video: video)
    return Result(answers: answers, before: before, after: after, restored: restored)
  }

  private func restore(_ before: Mark, id: Int, season: Int, video: Int) async throws -> Mark {
    guard let now = try await mark(id: id, season: season, video: video), now != before else { return before }
    if now.time != before.time {
      try await service.markWatch(id: id, time: before.time, video: video, season: season)
    }
    if let status = try await mark(id: id, season: season, video: video)?.status, status != 1 {
      try await service.setWatched(true, id: id, video: video, season: season)
    }
    return try await mark(id: id, season: season, video: video) ?? now
  }
}

protocol UserActionsServiceProvider {
  var actionsService: UserActionsService { get set }
}

struct UserActionsServiceMock: UserActionsService {
  /// What a toggle does, for the fixtures; without it nothing, as before.
  var toggled: (@Sendable (_ id: Int, _ video: Int?, _ season: Int?) -> Int?)?

  func markWatch(id: Int, time: Int, video: Int?, season: Int?) async throws {
  }

  func toggleWatching(id: Int, video: Int?, season: Int?) async throws -> Int? {
    toggled?(id, video, season)
  }

  func toggleWatchlist(id: Int) async throws {
  }

  func createBookmarkFolder(title: String) async throws -> Int {
    0
  }

  func removeBookmarkFolder(id: Int) async throws {
  }

  func fetchWatchMark(id: Int, video: Int?, season: Int?) async throws -> WatchData {
    WatchData.mock
  }

  func clearHistoryForItem(id: Int) async throws {
  }

  func clearHistoryForMedia(id: Int) async throws {
  }

  func clearHistoryForSeason(id: Int) async throws {
  }

  func vote(id: Int, like: Int) async throws -> VoteData {
    VoteData(voted: true, total: "1", positive: like == 1 ? "1" : "0", negative: like == 0 ? "1" : "0", rating: like == 1 ? 1 : -1)
  }
}
