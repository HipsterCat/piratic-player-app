//
//  RailTrailers.swift
//  PiraticUI
//
//  A rail whose cards play their trailers over their stills, muted: the card the rail came
//  to rest on, or the one under the pointer. One plays at a time, on the app's one trailer
//  player (`HeroVideoSource`), and only while the Home hero does not want it.
//

import SwiftUI

public extension EnvironmentValues {
  /// Plays the trailers of cards with `MediaCard.trailer`; nil = stills only.
  @Entry var railVideo: (any HeroVideoSource)? = nil
  /// The page with the rail is the one on screen: nothing pushed or presented over it.
  @Entry var railVideoIsActive: Bool = true
  /// tvOS: a poster of a row that rests under focus opens out to the first of these pictures
  /// that loads, and plays its trailer there; nil = posters stay posters.
  @Entry var posterOpening: ((MediaCard) -> [URL])? = nil
}

public enum RailTrailers {
  /// How long a card stays put before its trailer is asked for: a rail scrolled past, or
  /// the hero between two titles, asks for nothing.
  static let settle: Duration = .milliseconds(800)

  /// The card a rail at rest plays. Leading at the rail's start, trailing at its end and in
  /// between on the way, so that on a wide screen the last cards have their turn too.
  static func settledIndex(offset: CGFloat, maxOffset: CGFloat, count: Int) -> Int {
    guard count > 1, maxOffset > 1 else { return 0 }
    let share = min(max(offset / maxOffset, 0), 1)
    return Int((share * CGFloat(count - 1)).rounded())
  }
}

#if !os(tvOS)
/// What the rail and its cards report, read by `RailTrailerDriver` alone: neither the rail
/// nor its cards redraw for a scroll.
@MainActor
@Observable
final class RailTrailerState {
  /// The card the rail rests on; nil in a grid.
  var settledIndex: Int? = 0
  var isScrolling = false
  var isVisible = false
  /// Under the pointer, or focused from the keyboard.
  var engagedID: Int?
}

extension EnvironmentValues {
  @Entry var railTrailerState: RailTrailerState? = nil
}

/// On the horizontal scroll view of a shelf, or on a grid's. Does nothing without trailers.
struct RailTrailerTracking: ViewModifier {
  let cards: [MediaCard]
  /// A grid has no one card it rests on: only the one under the pointer or in focus plays.
  var isGrid = false

  func body(content: Content) -> some View {
    if cards.first?.trailer != nil {
      if isGrid {
        content.modifier(GridTrailerObserver(cards: cards))
      } else {
        content.modifier(RailTrailerObserver(cards: cards))
      }
    } else {
      content
    }
  }
}

private struct RailTrailerObserver: ViewModifier {
  let cards: [MediaCard]
  @State private var state = RailTrailerState()

  func body(content: Content) -> some View {
    content
      .environment(\.railTrailerState, state)
      .onScrollPhaseChange { [state] _, phase in
        let scrolling = phase != .idle
        if state.isScrolling != scrolling { state.isScrolling = scrolling }
      }
      .onScrollGeometryChange(for: Int.self) { [count = cards.count] geometry in
        let insets = geometry.contentInsets
        return RailTrailers.settledIndex(
          offset: geometry.contentOffset.x + insets.leading,
          maxOffset: geometry.contentSize.width + insets.leading + insets.trailing - geometry.containerSize.width,
          count: count)
      } action: { [state] _, index in
        state.settledIndex = index
      }
      .onScrollVisibilityChange(threshold: 0.7) { [state] visible in
        state.isVisible = visible
      }
      .background { RailTrailerDriver(cards: cards, state: state) }
  }
}

private struct GridTrailerObserver: ViewModifier {
  let cards: [MediaCard]
  @State private var state = RailTrailerState()

  func body(content: Content) -> some View {
    content
      .environment(\.railTrailerState, state)
      .onScrollPhaseChange { [state] _, phase in
        let scrolling = phase != .idle
        if state.isScrolling != scrolling { state.isScrolling = scrolling }
      }
      .onAppear { [state] in
        state.settledIndex = nil
        state.isVisible = true
      }
      .onDisappear { [state] in state.isVisible = false }
      .background { RailTrailerDriver(cards: cards, state: state) }
  }
}

/// Tells the source which card plays. Its own view, so that a scroll or a hover runs this
/// body and not the rail's.
private struct RailTrailerDriver: View {
  let cards: [MediaCard]
  let state: RailTrailerState
  @Environment(\.railVideo) private var source
  @Environment(\.railVideoIsActive) private var isPageActive
  @Environment(\.heroVideo) private var heroVideo
  @Environment(\.scenePhase) private var scenePhase
#if os(macOS)
  @State private var isWindowHeld = false
#endif

  private var isWindowSeen: Bool {
#if os(macOS)
    !isWindowHeld
#else
    true
#endif
  }

  private var candidate: Int? {
    guard isPageActive, scenePhase == .active, isWindowSeen, state.isVisible, !state.isScrolling,
          heroVideo?.isWanted != true else { return nil }
    if let engaged = state.engagedID { return engaged }
    guard let settled = state.settledIndex, cards.indices.contains(settled) else { return nil }
    return cards[settled].id
  }

  var body: some View {
    Color.clear
      .accessibilityHidden(true)
      .allowsHitTesting(false)
#if os(macOS)
      .background(WindowSheetProbe(isWindowHeld: $isWindowHeld))
#endif
      .task(id: candidate) { [source, candidate] in
        source?.want(nil)
        guard let candidate else { return }
        try? await Task.sleep(for: RailTrailers.settle)
        guard !Task.isCancelled else { return }
        source?.want(candidate)
      }
      .onDisappear { [source] in source?.want(nil) }
  }
}

/// The card's trailer over its still while it plays. Only this view reads the source, so a
/// trailer starting or ending does not redraw the card.
struct RailCardTrailer: View {
  let cardID: Int
  let isEngaged: Bool
  @Environment(\.railVideo) private var source
  @Environment(\.railTrailerState) private var state

  var body: some View {
    let playing = source?.playing.flatMap { $0.cardID == cardID ? $0 : nil }
    ZStack {
      // No Play of its own: the card's comes up on hover and focus, as on every still
      // that plays (Sasha, 2026-12-24).
      if let playing {
        TrailerVideoLayer(player: playing.player)
          .id(ObjectIdentifier(playing.player))
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .onChange(of: isEngaged) { _, engaged in
      if engaged {
        state?.engagedID = cardID
      } else if state?.engagedID == cardID {
        state?.engagedID = nil
      }
    }
    .onDisappear {
      if state?.engagedID == cardID { state?.engagedID = nil }
    }
  }
}
#else
/// tvOS draws the focused tile's trailer in its UIKit cell (`TVUIKitMediaItemOverlayView`).
struct RailCardTrailer: View {
  let cardID: Int
  let isEngaged: Bool

  var body: some View { EmptyView() }
}
#endif
