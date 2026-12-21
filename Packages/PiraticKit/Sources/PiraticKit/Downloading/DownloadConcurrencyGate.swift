//
//  DownloadConcurrencyGate.swift
//  PiraticKit
//
//  How many downloads may run at once against kino.pub's CDN. With Simultaneous
//  Downloads on, a whole season used to start every episode together, each with its own
//  segment requests, and the CDN answers that with 429. The kino.pub downloaders
//  (niazlv/kinopub-downloader, yt-dlp-kinopub, 2026-12-21) run 2 at a time by default,
//  halve on every 429 and widen back one step once the pushback has stopped; this gate
//  does the same with whole downloads.
//

import Foundation

public struct DownloadConcurrencyGate: Equatable, Sendable {
  /// The most downloads that ever run together.
  public let maximum: Int
  /// How long after the last 429 the limit stays down before it grows by one.
  public let recoverAfter: TimeInterval
  /// How many may run now, in `1...maximum`.
  public private(set) var limit: Int
  private var lastStep: Date?

  public init(maximum: Int = 2, recoverAfter: TimeInterval = 120) {
    self.maximum = max(1, maximum)
    self.recoverAfter = recoverAfter
    limit = max(1, maximum)
  }

  /// kino.pub answered 429: halve the limit (never below one). Running downloads are not
  /// stopped; the lower limit holds new ones back as they finish.
  public mutating func penalize(now: Date = Date()) {
    lastStep = now
    limit = max(1, (limit + 1) / 2)
  }

  /// One step back toward `maximum` per `recoverAfter` without a 429. Returns true when
  /// the limit grew.
  @discardableResult
  public mutating func recover(now: Date = Date()) -> Bool {
    guard limit < maximum, let lastStep, now.timeIntervalSince(lastStep) >= recoverAfter else {
      return false
    }
    limit += 1
    self.lastStep = now
    if limit == maximum { self.lastStep = nil }
    return true
  }
}
