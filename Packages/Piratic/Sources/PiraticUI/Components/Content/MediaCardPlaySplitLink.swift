//
//  MediaCardPlaySplitLink.swift
//  PiraticUI
//
//  Continue Watching / Recently Watched landscape cards: still → player, title → detail.
//

import SwiftUI

/// Split hit targets for a play-primary landscape card. The still (and its play chrome)
/// resumes; the caption under it opens the title / episode page. Title fades to ~0.8
/// under the pointer.
public struct MediaCardPlaySplitLink: View {
  private let card: MediaCard
  private let caption: MediaCardCaption
  private let detail: any Hashable
  private let onPlay: () -> Void
  /// Inside a keyboard-focusable rail cell (`keyboardFocusCard`): the two links are
  /// no keyboard stops of their own.
  private let isRailCell: Bool
  private let width: CGFloat?

  public init(card: MediaCard,
              caption: MediaCardCaption,
              detail: any Hashable,
              isRailCell: Bool = false,
              width: CGFloat? = nil,
              onPlay: @escaping () -> Void) {
    self.card = card
    self.caption = caption
    self.detail = detail
    self.onPlay = onPlay
    self.isRailCell = isRailCell
    self.width = width
  }

  public var body: some View {
    VStack(alignment: .center, spacing: Metrics.cardCaptionSpacing) {
      Button(action: onPlay) {
        MediaCardView(card: card, caption: .none, width: width)
      }
      .railCardInnerControl(isRailCell)
#if os(tvOS)
      .buttonStyle(.borderless)
#else
      .buttonStyle(MediaCardButtonStyle())
#endif

      MediaCardCaptionLink(card: card, caption: caption, detail: detail, isRailCell: isRailCell)
    }
  }
}

/// The caption half of a split card (`MediaCardPlaySplitLink`): the card's words without
/// its artwork, as their own link or button, fading to ~0.8 under the pointer. For a card
/// whose still is a different control — the title page's episodes, where the still plays
/// and the caption opens the episode's Info (Sasha, 2026-12-02).
public struct MediaCardCaptionLink: View {
  private let card: MediaCard
  private let caption: MediaCardCaption
  private let detail: (any Hashable)?
  private let action: (() -> Void)?
  private let isRailCell: Bool
  private let menu: (() -> [MediaCardContextEntry])?

#if !os(tvOS)
  @State private var isHovered = false
  /// The «…» of a large episode card: its circle, and the room the title leaves it.
  private static let menuSide: CGFloat = 28
#endif

  /// Pushes `detail`.
  public init(card: MediaCard, caption: MediaCardCaption, detail: any Hashable, isRailCell: Bool = false) {
    self.card = card
    self.caption = caption
    self.detail = detail
    self.action = nil
    self.isRailCell = isRailCell
    self.menu = nil
  }

  /// Runs `action`.
  /// - Parameter menu: the card's right-click menu, which a large episode card opens from a
  ///   «…» in its title line too, always in sight (Sasha, 2026-12-26).
  public init(card: MediaCard, caption: MediaCardCaption, isRailCell: Bool = false,
              menu: (() -> [MediaCardContextEntry])? = nil,
              action: @escaping () -> Void) {
    self.card = card
    self.caption = caption
    self.detail = nil
    self.action = action
    self.isRailCell = isRailCell
    self.menu = card.episodeCaption == nil ? nil : menu
  }

  public var body: some View {
    control
      .railCardInnerControl(isRailCell)
#if os(tvOS)
      .buttonStyle(.borderless)
#else
      .buttonStyle(MediaCardButtonStyle())
      .opacity(isHovered ? 0.8 : 1)
      .onHover { isHovered = $0 }
      .animation(.easeOut(duration: 0.2), value: isHovered)
      .environment(\.episodeCardMenuWidth, menu == nil ? 0 : Self.menuSide)
      // Beside the button, not in it: a control inside a button is not pressed on its own.
      .overlay(alignment: .topTrailing) {
        if let menu {
          // A finger's size, higher than the title: laid over a line of the title's own type,
          // it is centred on the title at every text size.
          Text(verbatim: " ")
            .font(TypeScale.episodeCardTitle.weight(.semibold))
            .hidden()
            .overlay(alignment: .trailing) { menuButton(menu) }
        }
      }
#endif
  }

#if !os(tvOS)
  private func menuButton(_ entries: @escaping () -> [MediaCardContextEntry]) -> some View {
    Menu {
      DeferredMenuContent { MediaCardContextMenuItems(entries: entries()) }
    } label: {
      Image(systemName: "ellipsis")
        .font(TypeScale.episodeCardTitle)
        .foregroundStyle(Color.Piratic.subtitle)
        .frame(width: Self.menuSide, height: Self.menuSide, alignment: .trailing)
        .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .railCardInnerControl(isRailCell)
    .accessibilityLabel(Text("SectionMenuMore", bundle: .main))
    .accessibilityIdentifier("piratic.episodeCard.more")
  }
#endif

  @ViewBuilder
  private var control: some View {
    if let detail {
      NavigationLink(value: detail) { label }
    } else {
      Button { action?() } label: { label }
    }
  }

  private var label: some View {
    MediaCardView(card: card, caption: caption, showsArtwork: false)
  }
}
