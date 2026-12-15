//
//  DebugTrace.swift
//  PiraticLogging
//
//  Per-request and per-tick traces (`[Artwork]`, `image …`, `art OK …`, `[HomeHero] …`)
//  printed several lines per card, which buried everything else in Xcode's console on
//  every launch. They stay in the code and are off unless asked for with a launch
//  argument (Xcode scheme › Arguments, or `open … --args`):
//
//    -PIRATICTraceArtwork YES   artwork requests, answers, candidate ladders
//    -PIRATICTraceHero YES      Home hero clock, dwell and turns
//

import Foundation

public enum DebugTrace {
  /// Artwork: every network ask (`image`), loaded rung (`art OK`), miss and upgrade.
  public static let artwork = UserDefaults.standard.bool(forKey: "PIRATICTraceArtwork")
  /// Home hero: scroll phase, advance gates, dwell timers, turns, caption state.
  public static let hero = UserDefaults.standard.bool(forKey: "PIRATICTraceHero")
}
