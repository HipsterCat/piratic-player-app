import Foundation
import KinoPubBackend

final class UserActionsServiceImpl: UserActionsService, Sendable {

  private let apiClient: APIClient

  init(apiClient: APIClient) {
    self.apiClient = apiClient
  }

  func markWatch(id: Int, time: Int, video: Int?, season: Int?) async throws {
    let request = MarkTimeRequest(id: id, time: time, video: video, season: season)
    _ = try await apiClient.performRequest(with: request, decodingType: EmptyResponseData.self)
    await SharedContentRequests.shared.forget(id)
  }

  func fetchWatchMark(id: Int, video: Int?, season: Int?) async throws -> WatchData {
    let request = GetWatchingDataRequest(id: id, video: video, season: season)
    return try await apiClient.performRequest(with: request, decodingType: WatchData.self)
  }

  @discardableResult
  func toggleWatching(id: Int, video: Int?, season: Int?) async throws -> Int? {
    try await sendToggle(ToggleWatchingRequest(id: id, video: video, season: season), id: id)
  }

  func sendWatchedStatus(_ status: Int, id: Int, video: Int?, season: Int?) async throws -> Int? {
    try await sendToggle(ToggleWatchingRequest(id: id, video: video, season: season, status: status), id: id)
  }

  private func sendToggle(_ request: ToggleWatchingRequest, id: Int) async throws -> Int? {
    let response = try await apiClient.performRequest(with: request,
                                                      decodingType: ToggleWatchingResponse.self)
    await SharedContentRequests.shared.forget(id)
    return response.watched
  }

  func toggleWatchlist(id: Int) async throws {
    let request = ToggleWatchlistRequest(id: id)
    _ = try await apiClient.performRequest(with: request, decodingType: EmptyResponseData.self)
    await SharedContentRequests.shared.forget(id)
  }

  func createBookmarkFolder(title: String) async throws -> Int {
    let request = CreateBookmarkFolderRequest(title: title)
    let response = try await apiClient.performRequest(with: request,
                                                      decodingType: CreateBookmarkFolderData.self)
    await SharedContentRequests.shared.invalidateBookmarks()
    return response.folder.id
  }

  func renameBookmarkFolder(id: Int, title: String) async throws {
    let request = UpdateBookmarkFolderRequest(id: id, title: title)
    _ = try await apiClient.performRequest(with: request, decodingType: EmptyResponseData.self)
    await SharedContentRequests.shared.invalidateBookmarks()
  }

  func removeBookmarkFolder(id: Int) async throws {
    let request = RemoveBookmarkFolderRequest(id: id)
    _ = try await apiClient.performRequest(with: request, decodingType: EmptyResponseData.self)
    await SharedContentRequests.shared.invalidate()
  }

  func clearHistoryForItem(id: Int) async throws {
    let request = ClearHistoryForItemRequest(id: id)
    _ = try await apiClient.performRequest(with: request, decodingType: EmptyResponseData.self)
    await SharedContentRequests.shared.forget(id)
  }

  func clearHistoryForMedia(id: Int) async throws {
    let request = ClearHistoryForMediaRequest(id: id)
    _ = try await apiClient.performRequest(with: request, decodingType: EmptyResponseData.self)
    await SharedContentRequests.shared.invalidate()
  }

  func clearHistoryForSeason(id: Int) async throws {
    let request = ClearHistoryForSeasonRequest(id: id)
    _ = try await apiClient.performRequest(with: request, decodingType: EmptyResponseData.self)
    await SharedContentRequests.shared.invalidate()
  }

  @discardableResult
  func vote(id: Int, like: Int) async throws -> VoteData {
    let request = VoteRequest(id: id, like: like)
    let response = try await apiClient.performRequest(with: request, decodingType: VoteData.self)
    await SharedContentRequests.shared.forget(id)
    return response
  }

}
