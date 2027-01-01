//
//  UpdateBookmarkFolderRequest.swift
//

import Foundation

/// `POST /v1/bookmarks/update`: answers 401 without a sign-in where made-up names answer 404, so
/// it exists; documented nowhere. Which fields it reads is what `BookmarkRenameCheck` finds out.
public struct UpdateBookmarkFolderRequest: Endpoint {

  public enum Form: String, CaseIterable, Sendable {
    /// As `remove-folder` names the folder.
    case folderInBody = "folder + title"
    case idInBody = "id + title"
    /// As the site's own page: `favorites/update?id=`.
    case idInAddress = "?id= + title"
    case folderInAddress = "?folder= + title"
  }

  public var id: Int
  public var title: String
  public var form: Form

  public init(id: Int, title: String, form: Form) {
    self.id = id
    self.title = title
    self.form = form
  }

  public var path: String {
    switch form {
    case .folderInBody, .idInBody: "/v1/bookmarks/update"
    case .idInAddress: "/v1/bookmarks/update?id=\(id)"
    case .folderInAddress: "/v1/bookmarks/update?folder=\(id)"
    }
  }

  public var method: String { "POST" }

  public var parameters: [String: Any]? {
    switch form {
    case .folderInBody: ["folder": id, "title": title]
    case .idInBody: ["id": id, "title": title]
    case .idInAddress, .folderInAddress: ["title": title]
    }
  }

  public var headers: [String: String]? { nil }
  public var forceSendAsGetParams: Bool { false }
}
