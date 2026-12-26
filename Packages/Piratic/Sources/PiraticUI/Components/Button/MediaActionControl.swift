//
//  MediaActionControl.swift
//  PiraticUI
//
//  The button that draws a `MediaActionAppearance`. Owns spacing, the loading
//  swap, symbol transitions, and the system chrome application so callers do
//  not re-pad or restyle each time. Behaviour (Menu / PlayerLink / plain action)
//  stays at the call site — wrap `MediaActionLabel` or use `MediaActionButton`.
//

import SwiftUI

// MARK: - Label

/// Glyph + optional progress + title, with inline loading for Play. Spacing
/// and type come from `MediaActionMetrics` — do not pad around this.
public struct MediaActionLabel: View {
  public var appearance: MediaActionAppearance
  @Environment(\.playLaunching) private var launchPending
#if !os(tvOS)
  @Environment(\.mediaActionLabelFont) private var labelFontOverride
  @Environment(\.mediaActionLabelHeight) private var labelHeight
  /// Added to each side of a pill at `labelHeight`: the regular glass's own margin again.
  static let compactPillExtraInset: CGFloat = 12
#endif

  private var playLaunching: Bool {
    launchPending || (appearance.chrome == .playPill && appearance.isLoading)
  }

  public init(_ appearance: MediaActionAppearance) {
    self.appearance = appearance
  }


  public var body: some View {
    Group {
      if appearance.isLoading && appearance.chrome != .playPill {
        if appearance.chrome == .circle {
          MediaActionGlyphSlot {
            ProgressView()
#if !os(tvOS)
              .controlSize(.small)
#endif
          }
        } else {
          ProgressView()
#if !os(tvOS)
            .controlSize(.small)
#endif
        }
      } else {
        content
      }
    }
    .font(labelFont)
#if !os(tvOS)
    // A circle exactly the square: in a bar the item is offered the bar's own height,
    // and a floor alone let it grow to that.
    .frame(width: appearance.chrome == .circle ? labelHeight : nil,
           height: appearance.chrome == .circle ? labelHeight : nil)
    .frame(minHeight: appearance.chrome == .circle ? nil : labelHeight)
    // The regular glass's own side margin was half what the large pill had: twice it
    // (Sasha, 2026-12-17: «горизонтальный отступ у смотреть… в два раза больше»).
    .padding(.horizontal, appearance.chrome != .circle && labelHeight != nil ? Self.compactPillExtraInset : 0)
#endif
    // The white Play's dark label (`mediaActionPlayPillStyle`), set on the label.
    .modifier(PlayPillLabelColor(isPlayPill: appearance.chrome == .playPill))
#if os(tvOS)
    // UIKit draws a button's symbol at the large scale of its title font; SwiftUI's
    // default (medium) left the detail page's glyphs ~25% smaller than the Home hero's
    // at the same type size (measured 2026-10-25).
    .imageScale(.medium)
#endif
    .accessibilityLabel(Text(appearance.accessibilityLabel))
    .accessibilityValue(playLaunching ? Text("Loading") : Text(""))
    .animation(.easeOut(duration: 0.2), value: appearance.isLoading)
  }

  private var labelFont: Font? {
#if !os(tvOS)
    if let labelFontOverride { return labelFontOverride }
#endif
    // Circles take the pills' type too: their side is that type's line (`MediaActionGlyphSlot`).
#if os(macOS)
    return TypeScale.largeActionLabel
#else
#if os(iOS) || os(visionOS)
    if UIDevice.current.userInterfaceIdiom == .pad { return TypeScale.largeActionLabel }
#endif
    return MediaActionMetrics.labelFont
#endif
  }

  @ViewBuilder
  private var content: some View {
    switch appearance.chrome {
    case .circle:
      if let circular = appearance.circularProgress {
        // The App Store / Music download control: a thin ring, a small glyph inside it.
        // It was a 4 pt ring the size of the glyph with a full-size pause over it, and the
        // two ran into one another (a mangled «D», Sasha 2026-12-02).
        MediaActionGlyphSlot {
          ZStack {
            CircularProgressRing(progress: circular, lineWidth: MediaActionMetrics.downloadRingWidth)
              .padding(-MediaActionMetrics.downloadRingOutset)
              .animation(.linear(duration: 0.25), value: circular)
            Image(systemName: appearance.systemImage)
              .scaleEffect(MediaActionMetrics.downloadRingGlyphScale)
          }
        }
      } else {
        MediaActionGlyphSlot {
          actionGlyph
        }
      }
    case .playPill, .pill:
      HStack(spacing: MediaActionMetrics.contentSpacing) {
        // A text-only pill («+ ещё 2») names no symbol.
        if !appearance.systemImage.isEmpty {
          if appearance.glyphKeepsSlot {
            MediaActionGlyphSlot { actionGlyph }
          } else {
            actionGlyph
          }
        }
        if let progress = appearance.progress {
          MediaActionProgressTrack(progress: progress)
        }
        if let title = appearance.title {
          Text(title)
#if os(iOS)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
#else
            .fixedSize(horizontal: true, vertical: false)
#endif
            .contentTransition(.opacity)
            .opacity(playLaunching ? 0.6 : 1)
            .animation(.easeOut(duration: 0.2), value: playLaunching)
        }
      }
      .animation(.easeOut(duration: 0.25), value: appearance.systemImage)
      .animation(.easeOut(duration: 0.25), value: appearance.title)
    }
  }

  private var actionGlyph: some View {
    // Outline → filled (Bookmarks, the checkmark) as the system swaps a symbol: the replace
    // transition, run by its own animation — a circle's glyph had none, so it jumped, and a
    // bounce on top read as a glitch (Sasha, 2026-12-16).
    Image(systemName: appearance.systemImage)
      .contentTransition(.symbolEffect(.replace))
      .animation(.default, value: appearance.systemImage)
      .opacity(playLaunching ? 0 : 1)
      // The spinner stays in the label and only fades: adding and removing a view inside
      // a focused tvOS Button's label left focus nowhere back from the player (Replay).
      .overlay {
        launchSpinner
          .opacity(playLaunching ? 1 : 0)
          .accessibilityHidden(true)
      }
  }

  @ViewBuilder
  private var launchSpinner: some View {
#if os(macOS)
    if appearance.chrome == .playPill {
      // The Mac prominent button draws ProgressView in the fill colour even with
      // an explicit tint. This system symbol follows the same ink as the title.
      Image(systemName: "progress.indicator")
        .symbolEffect(.variableColor.iterative, options: .repeating, isActive: playLaunching)
    } else {
      ProgressView().controlSize(.mini)
    }
#elseif os(tvOS)
    // Mini × 0.5 was invisible on the 10-foot Play pill. The same SF Symbol the Mac
    // uses follows the button's label colour (white at rest, dark under focus).
    Image(systemName: "progress.indicator")
      .symbolEffect(.variableColor.iterative, options: .repeating, isActive: playLaunching)
#else
    ProgressView()
      .controlSize(.mini)
#endif
  }
}

extension EnvironmentValues {
  /// The colour a label's words were given, when it was given one (the Play pill), so
  /// its progress bar is drawn in the same colour. A shape filled with `.primary` in a
  /// glass button did not come out as the words' colour: the bar stayed a greyish white
  /// over the grey pill while the words were black.
  @Entry var mediaActionLabelColor: Color? = nil
}

/// Only the Play pill: any other label keeps the colour its button style gives it.
/// The pill is filled with `.primary`, so its label is the other end of the scheme —
/// black on the white pill over a picture or in dark, white on the black one in light.
/// Not `.background`: inside a button label it resolves to the button's own fill, and
/// the label vanished into the pill (white on white on iOS, black on black on a Mac).
/// In an inactive Mac window the system greys the fill; the label is then the row's own.
private struct PlayPillLabelColor: ViewModifier {
  let isPlayPill: Bool

  @Environment(\.colorScheme) private var colorScheme
#if os(macOS)
  @Environment(\.appearsActive) private var appearsActive
#else
  private let appearsActive = true
#endif

  func body(content: Content) -> some View {
#if os(tvOS)
    // tvOS Play is plain glass like every button of the row (2026-12-16): the system gives
    // its label white at rest and dark under focus, the resume bar follows `.primary`.
    content
#else
    if isPlayPill {
      if appearsActive {
        // Black on the white Play (hero is forced dark); white on the black Play in light.
        let label = colorScheme == .dark ? Color.black : Color.white
        content
          .foregroundStyle(label)
          .tint(label)
          .environment(\.mediaActionLabelColor, label)
      } else {
        // An inactive window greys the white fill like any button's, and the label
        // reads as every other button's in the row does (`.primary`), not dimmed.
        content.foregroundStyle(.primary)
      }
    } else {
      content
    }
#endif
  }
}

/// One box for every circle's glyph, so `bell` → `bell.and.waves…` (or a spinner)
/// cannot widen the button and look like the row's spacing grew. Play's glyph stands in it
/// too (`glyphKeepsSlot`).
///
/// tvOS: the measured slot. iOS / macOS: a square as tall as a line of the label's own
/// type at the current Dynamic Type size, with the glyph centred over it, so a circle is
/// exactly as tall as the pills beside it (Sasha, 2026-12-25: Bookmarks was smaller than
/// Play and Trailer; the `square` symbol measured here before is shorter than a line).
private struct MediaActionGlyphSlot<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
#if os(tvOS)
    content
      .frame(width: MediaActionMetrics.circleGlyphSlot,
             height: MediaActionMetrics.circleGlyphSlot)
#else
    LineHeightSquare { Text(verbatim: "0") }
      .hidden()
      .overlay { content }
#endif
  }
}

#if !os(tvOS)
/// A square whose side is the height of the line inside it.
private struct LineHeightSquare: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let side = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
    return CGSize(width: side, height: side)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for subview in subviews {
      subview.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
    }
  }
}
#endif

// MARK: - Plain button

/// `Button` + label + chrome. Prefer this for actions that are not a `Menu` or
/// `PlayerLink`. Those wrap `MediaActionLabel` and call `mediaActionStyle(_:)`.
public struct MediaActionButton: View {
  public var appearance: MediaActionAppearance
  public var action: () -> Void

  public init(_ appearance: MediaActionAppearance, action: @escaping () -> Void) {
    self.appearance = appearance
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      MediaActionLabel(appearance)
    }
    .mediaActionStyle(appearance)
    .disabled(appearance.isLoading)
    .accessibilityLabel(Text(appearance.accessibilityLabel))
  }
}

// MARK: - Row

/// Horizontal stack with catalog row spacing. Insert/remove transitions match the
/// Mark Watched "scale out on success" sketch — animate **ids only**, not glyph
/// swaps, so a bell toggle cannot look like the gaps grew.
public struct MediaActionRow<Content: View>: View {
  private let content: Content
  /// Where each line of controls sits: leading, or centred (the phone hero).
  private let alignment: HorizontalAlignment
  private let spacing: CGFloat

  public init(alignment: HorizontalAlignment = .leading,
              spacing: CGFloat = MediaActionMetrics.rowSpacing,
              @ViewBuilder content: () -> Content) {
    self.alignment = alignment
    self.spacing = spacing
    self.content = content()
  }

  public var body: some View {
#if os(tvOS)
    HStack(alignment: .center, spacing: spacing) {
      content
    }
#else
    // One line while the labels fit. When they do not, Trailer leaves the row first: the
    // trailers have their own row under the hero (Sasha, 2026-12-25). Only if the rest is
    // still too wide (several versions, accessibility type) do the next ones drop to
    // another line — a label is never cut down to "Play…".
    ActionWrapLayout(spacing: spacing, centersRows: alignment == .center) {
      content
    }
#endif
  }
}

#if !os(tvOS)
/// The control leaves the row when the row has no room for it.
private struct LeavesFullRow: LayoutValueKey {
  static let defaultValue = false
}
#endif

public extension View {
  /// Lets `MediaActionRow` drop Trailer when the row does not fit on one line. Decided in
  /// the layout pass, so the first frame is already right and nothing blinks. Offered no
  /// width, the control is not drawn at all: no click, focus or VoiceOver stop is left.
  @ViewBuilder
  func leavesFullActionRow(_ appearance: MediaActionAppearance) -> some View {
#if os(tvOS)
    self
#else
    if appearance.id == .trailer {
      ViewThatFits(in: .horizontal) {
        self.fixedSize(horizontal: true, vertical: false)
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
      }
      .layoutValue(key: LeavesFullRow.self, value: true)
    } else {
      self
    }
#endif
  }
}

#if !os(tvOS)
/// Left-to-right rows: one line without Trailer if need be, wrapped once even that does
/// not fit.
private struct ActionWrapLayout: Layout {
  var spacing: CGFloat
  var centersRows = false

  private typealias Line = [(subview: LayoutSubview, size: CGSize)]

  private func lines(_ subviews: Subviews, limit: CGFloat) -> (shown: [Line], dropped: [LayoutSubview]) {
    let all: Line = subviews.map { ($0, $0.sizeThatFits(.unspecified)) }
    if width(of: all) <= limit { return ([all], []) }
    let dropped = subviews.filter { $0[LeavesFullRow.self] }
    let kept = all.filter { !$0.subview[LeavesFullRow.self] }
    guard !kept.isEmpty else { return ([all], []) }

    var lines: [Line] = [[]]
    var x: CGFloat = 0
    for (subview, ideal) in kept {
      let size = ideal.width > limit
        ? subview.sizeThatFits(ProposedViewSize(width: limit, height: nil))
        : ideal
      if x > 0, x + size.width > limit {
        lines.append([])
        x = 0
      }
      lines[lines.count - 1].append((subview, size))
      x += size.width + spacing
    }
    return (lines, dropped)
  }

  private func width(of line: Line) -> CGFloat {
    line.map(\.size.width).reduce(0, +) + spacing * CGFloat(max(0, line.count - 1))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let lines = lines(subviews, limit: proposal.width ?? .greatestFiniteMagnitude).shown
    let height = lines.map { $0.map(\.size.height).max() ?? 0 }.reduce(0, +)
      + spacing * CGFloat(max(0, lines.count - 1))
    return CGSize(width: proposal.width ?? lines.map(width(of:)).max() ?? 0, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let (lines, dropped) = lines(subviews, limit: bounds.width)
    for subview in dropped {
      subview.place(at: bounds.origin, proposal: .zero)
    }
    var y = bounds.minY
    for line in lines where !line.isEmpty {
      var x = centersRows ? bounds.minX + max(0, (bounds.width - width(of: line)) / 2) : bounds.minX
      let rowHeight = line.map(\.size.height).max() ?? 0
      for (subview, size) in line {
        subview.place(at: CGPoint(x: x, y: y + (rowHeight - size.height) / 2),
                      proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
      y += rowHeight + spacing
    }
  }
}
#endif

/// Typed row over appearances — use when every slot is a plain `MediaActionButton`.
/// Hero / detail pass a custom content builder because Play is a `PlayerLink` and
/// Bookmark is a `Menu`.
public struct MediaActionButtonRow: View {
  public var appearances: [MediaActionAppearance]
  public var action: (MediaActionID) -> Void

  public init(
    _ appearances: [MediaActionAppearance],
    action: @escaping (MediaActionID) -> Void
  ) {
    self.appearances = appearances
    self.action = action
  }

  public var body: some View {
    MediaActionRow {
      ForEach(appearances) { appearance in
        MediaActionButton(appearance) {
          action(appearance.id)
        }
        .leavesFullActionRow(appearance)
        .transition(.asymmetric(
          insertion: .scale(scale: 0.85).combined(with: .opacity),
          removal: .scale(scale: 0.85).combined(with: .opacity)
        ))
      }
    }
//    .animation(.easeOut(duration: 0.25), value: appearances.map(\.id))
  }
}

// MARK: - Chrome application

public extension View {
  /// Apply the catalog chrome to a `Button`, `Menu`, or `PlayerLink` label host.
  @ViewBuilder
  func mediaActionStyle(_ chrome: MediaActionChrome) -> some View {
    switch chrome {
    case .playPill:
      self.mediaActionPlayPillStyle()
    case .pill:
      self.mediaActionPillStyle()
    case .circle:
      self.mediaActionCircleStyle()
    }
  }

  /// The chrome, plus on a Mac the action's name as a tooltip on the icon-only circles:
  /// hovering a glyph is the only way to learn what it does there.
  @ViewBuilder
  func mediaActionStyle(_ appearance: MediaActionAppearance) -> some View {
#if os(macOS)
    if appearance.chrome == .circle {
      mediaActionStyle(appearance.chrome)
        .help(Text(appearance.accessibilityLabel))
    } else {
      mediaActionStyle(appearance.chrome)
    }
#elseif os(tvOS)
    switch appearance.id {
    case .play:
      // One view type in both chromes, so a chrome change keeps the control (and focus).
      mediaActionPlayControlStyle(primary: appearance.chrome == .playPill)
    default:
      mediaActionStyle(appearance.chrome)
    }
#else
    mediaActionStyle(appearance.chrome)
#endif
  }
}
