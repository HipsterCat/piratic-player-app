//
//  DownloadTimeEstimate.swift
//  PiraticKit
//
//  «Осталось 5 мин» of a download. The estimate used to come from the gap between two
//  progress callbacks: the first ones, while the connection warms up or a playlist loads,
//  read as hours, and the smoothing kept those hours for a download that took seconds
//  (Sasha, 2027-01-01). Here the speed is what the last half minute or so really brought,
//  and nothing is said until there is enough of it to go by.
//

import Foundation

public struct DownloadTimeEstimate: Equatable, Sendable {
  private struct Sample: Equatable, Sendable {
    let time: Date
    let done: Double
  }

  /// How far back the speed looks.
  private let window: TimeInterval
  /// How long a download is watched before anything is said of it.
  private let settling: TimeInterval
  private var samples: [Sample] = []
  /// Seconds left, or nil while that is not known.
  public private(set) var remaining: TimeInterval?

  public init(window: TimeInterval = 40, settling: TimeInterval = 8) {
    self.window = window
    self.settling = settling
  }

  /// `done` of the whole, 0…1.
  public mutating func update(done: Double, at now: Date = Date()) {
    guard done.isFinite else { return }
    if let last = samples.last {
      // Started over, or the app slept: what came before says nothing about now.
      if done < last.done || now.timeIntervalSince(last.time) > window { reset() }
      // Callbacks come many times a second; one sample a second is enough.
      else if now.timeIntervalSince(last.time) < 1 { return }
    }
    samples.append(Sample(time: now, done: done))
    // The newest one older than the window stays: the speed is over the whole of it.
    while samples.count > 2, now.timeIntervalSince(samples[1].time) >= window { samples.removeFirst() }
    guard let first = samples.first else { return }
    let elapsed = now.timeIntervalSince(first.time), gained = done - first.done
    guard elapsed >= settling, gained > 0 else {
      if elapsed >= settling { remaining = nil }
      return
    }
    remaining = max(0, 1 - done) * elapsed / gained
  }

  /// Paused or started over.
  public mutating func reset() {
    samples = []
    remaining = nil
  }
}
