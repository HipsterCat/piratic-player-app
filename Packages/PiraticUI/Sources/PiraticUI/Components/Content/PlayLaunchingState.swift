import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// **Which Play is waiting on its stream**, so tvOS UIKit tiles can spin the same
/// per-press spinner SwiftUI cards already show through `playLaunching`.
///
/// One id at a time: the card that was pressed (`cardID`), the episode or film it
/// resolved to (`itemID`), and a Home banner Play (`heroID`). A tile asks
/// `isLaunching(id:)` with its own id and only that tile’s centre Play becomes the
/// spinner — neighbouring cards stay still, and swapping the glyph does not rebuild
/// the cell (focus stays put).
@MainActor
public final class PlayLaunchingState {
  public static let shared = PlayLaunchingState()
  public static let didChange = Notification.Name("piratic.playLaunchingDidChange")

  public private(set) var cardID: Int?
  public private(set) var itemID: Int?
  public private(set) var heroID: Int?

  public init() {}

  /// The ids `PlaybackLauncher` is currently preparing. Nil in a slot clears it.
  public func update(cardID: Int? = nil, itemID: Int? = nil, heroID: Int? = nil) {
    let nextCard = cardID
    let nextItem = itemID
    let nextHero = heroID
    guard nextCard != self.cardID || nextItem != self.itemID || nextHero != self.heroID else {
      return
    }
    self.cardID = nextCard
    self.itemID = nextItem
    self.heroID = nextHero
    NotificationCenter.default.post(name: Self.didChange, object: self)
  }

  /// Press started: this card (or its resolved item) is the one that spins.
  public func begin(cardID: Int? = nil, itemID: Int? = nil, heroID: Int? = nil) {
    update(cardID: cardID, itemID: itemID, heroID: heroID)
  }

  /// Player opened, the press was cancelled, or loading failed: every spinner goes.
  public func finish() {
    update(cardID: nil, itemID: nil, heroID: nil)
  }

  public var isLaunching: Bool { cardID != nil || itemID != nil || heroID != nil }

  public func isLaunching(id: Int) -> Bool {
    id == cardID || id == itemID || id == heroID
  }

  /// The centre glyph a TVUIKit tile should draw. Only a Play circle becomes the
  /// spinner — Follow, Find elsewhere and YouTube keep their own mark.
  public func focusGlyph(_ glyph: LandscapePlayGlyph?, forID id: Int) -> LandscapePlayGlyph? {
    guard isLaunching(id: id), glyph == .play || glyph == .loading else { return glyph }
    return .loading
  }
}
