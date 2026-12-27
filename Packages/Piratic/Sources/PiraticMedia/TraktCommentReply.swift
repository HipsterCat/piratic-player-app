//
//  TraktCommentReply.swift
//  PiraticMedia
//

import Foundation

/// One answer under a Trakt review.
public struct TraktCommentReply: Identifiable, Equatable, Sendable {
  public let id: Int
  public let author: String?
  public let text: String
  public let postedAt: Date?
  public let isSpoiler: Bool

  public init(id: Int, author: String?, text: String, postedAt: Date? = nil, isSpoiler: Bool = false) {
    self.id = id
    self.author = author
    self.text = text
    self.postedAt = postedAt
    self.isSpoiler = isSpoiler
  }
}
