import Foundation

public struct BookmarksRequest: Endpoint, Sendable {


  public init() {}

  public var path: String {
    "/v1/bookmarks"
  }

  public var method: String {
    "GET"
  }

  public var parameters: [String: Any]? {
    nil
  }

  public var headers: [String: String]? {
    nil
  }

  public var forceSendAsGetParams: Bool { false }
}
