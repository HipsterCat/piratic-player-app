//
//  EPGService.swift
//  Piratic
//
//  The schedule of kino.pub's live channels. `/v1/tv` sends none (`current` / `playlist` are
//  empty), so it comes from an guides our worker collects.
//

import Foundation
import KinoPubBackend

protocol EPGService: Sendable {
  /// Each channel's schedule around now, keyed by `TVChannel.id`, in start order. A channel the
  /// guide does not carry, or could not be fetched, is simply absent: the grid shows it without.
  func schedules(for channels: [TVChannel]) async -> [Int: [EPGProgram]]
  /// The broadcasts of kino.pub's channels worth a card of their own; empty when not known.
  func events() async -> [TVEvent]
}

extension EPGService {
  func events() async -> [TVEvent] { [] }
}

/// Answers with what it is given — previews, fixtures, tests.
struct EPGServiceMock: EPGService {
  var schedules: @Sendable ([TVChannel]) -> [Int: [EPGProgram]] = { _ in [:] }

  func schedules(for channels: [TVChannel]) async -> [Int: [EPGProgram]] {
    schedules(channels)
  }
}
