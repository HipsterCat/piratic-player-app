import Foundation

public struct ToggleWatchingRequest: Endpoint {

  public var id: Int
  public var video: Int = -1
  public var season: Int = -1
  /// Sets the mark instead of flipping it, as Кинопаб's Android app and the Kodi plugin send it;
  /// not in the vendor's docs (piratic-watch docs/player-app/providers/kinopub/kodi-plugin.md).
  public var status: Int?

  /// - Parameters:
  ///   - video: Episode/video number. Omit to toggle every episode in `season`.
  ///   - season: Series only. Omit for films.
  public init(id: Int, video: Int? = nil, season: Int? = nil, status: Int? = nil) {
    self.id = id
    self.video = video ?? -1
    self.season = season ?? -1
    self.status = status
  }

  public var path: String {
    "/v1/watching/toggle"
  }

  /// A toggle: sent twice it undoes itself, so it never moves to another API host.
  public var isRepeatable: Bool { false }

  public var method: String {
    "GET"
  }

  public var parameters: [String: Any]? {
    var parameters = ["id": id, "video": video, "season": season].filter { $0.value != -1 }
    parameters["status"] = status
    return parameters
  }

  public var headers: [String: String]? {
    nil
  }

  public var forceSendAsGetParams: Bool { true }
}
