//
//  BlockCard.swift
//  PiraticUI
//
//  One card shape for every page "block" on the pointer platforms.
//

import SwiftUI

/// The card every block-shaped section is built from — reviews, facts, stills,
/// information columns. **One component, configured**: a block does not get its own
/// card because it is a different block, and two blocks side by side are the same
/// shape, the same fill and the same corner radius or they are a bug.
///
/// Two kinds, one look:
///
/// - `.interactive` — the whole card is the control. Press and pointer feedback come
///   from the card, so the content inside must not also be tappable.
/// - `.flat` — the card is a surface. It holds its own rows, any of which may be
///   controls (the table shape), or none at all.
///
/// **Fill is `CardSurface`**: the system's see-through fill, so the page's own colours show
/// through the card. Not a `Material`: over the title's blurred picture a material samples
/// the same colours the page is made of and the card disappears (Sasha, 2026-12-26). Nor
/// `piraticGlass`: glass is chrome floating *over* content, and a block card is content.
///
/// tvOS is not a customer of this yet (its media surfaces are TVUIKit), but the card
/// compiles there and takes the system `.card` button style when interactive, so
/// nothing here has to be re-decided if a TV block ever wants it.
/// How a `BlockCard` behaves. Top-level rather than nested in the generic card, so a
/// call site can name it (`BlockCardKind.link(value:)`) without naming the card's
/// content type.
public enum BlockCardKind {
  /// The card is the control.
  case interactive(action: () -> Void)
  /// The card is the control, and what it does is navigate. A `NavigationLink` rather
  /// than a `Button` calling `push`, so Back, drag-to-open and the pointer
  /// affordances are the system's.
  case link(value: any Hashable)
  /// The card is a surface; whatever is inside owns its own interactions.
  case flat
}

public struct BlockCard<Content: View>: View {

  public typealias Kind = BlockCardKind

  private let kind: Kind
  private let width: CGFloat?
  private let height: CGFloat?
  /// Fill the height a rail hands down, rather than the card's natural one.
  private let fillsHeight: Bool
  /// A wash instead of the card's surface — a review's tone. Nil is the plain card.
  private let tint: Color?
  /// The pointer is over the control a `.flat` card is the face of (Кинопаб's on «Где
  /// смотреть», inside its `PlayerLink`): that control has the hover, the card draws it.
  private let hovered: Bool
  private let content: Content

  @State private var isHovered = false
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.mediaNavigation) private var mediaNavigation
  @Environment(\.dynamicTypeSize) private var typeSize
  /// One keyboard stop per control card on the Mac (`keyboardFocusCard`).
  @State private var keyboardID = UUID()

  public init(
    _ kind: Kind = .flat,
    width: CGFloat? = nil,
    height: CGFloat? = nil,
    fillsHeight: Bool = false,
    tint: Color? = nil,
    hovered: Bool = false,
    @ViewBuilder content: () -> Content
  ) {
    self.kind = kind
    self.width = width
    self.height = height
    self.fillsHeight = fillsHeight
    self.tint = tint
    self.hovered = hovered
    self.content = content()
  }

  public var body: some View {
    switch kind {
    case .flat:
      surface
    case .interactive(let action):
      control { Button(action: action) { surface } }
        .keyboardFocusCard(keyboardID, action: action)
    case .link(let value):
      control { NavigationLink(value: value) { surface } }
        .keyboardFocusCard(keyboardID) { mediaNavigation?(value) }
    }
  }

  /// Both control kinds wear the same style, hover and press — a card that navigates
  /// must not look different from one that does something else.
  @ViewBuilder
  private func control(@ViewBuilder _ content: () -> some View) -> some View {
    content()
      .railCardInnerControl()
#if os(tvOS)
      // The system card style: focus scale, highlight and parallax are Apple's.
      .buttonStyle(.card)
#else
      .buttonStyle(CardPressStyle())
      .onHover { inside in
        withAnimation(.easeOut(duration: 0.15)) { isHovered = inside }
      }
//      .pointingHandCursorOnHover()
#endif
  }

  /// The inner frame comes **before** the padding on purpose: it is what stretches the
  /// content to the card's height, so a `Spacer` in the caller's stack can push a
  /// footer to the bottom. Sizing only the outer frame leaves the content at its
  /// natural height, pinned to the top, and every `Spacer` inside it collapsing to
  /// `minLength`.
  private var surface: some View {
    // Inside the button's label, where `CardPressStyle` says whether it is held down.
    CardPressReader { isPressed in
      CardFocusReader { isFocused in
        surface(isPressed: isPressed, isEngaged: isHovered || hovered || isFocused)
      }
    }
  }

  /// Above the default text size the given height is the least the card takes, as in
  /// `BlockRail`: a fixed one leaves the footer below the card's edge.
  private var growsWithText: Bool { typeSize > .large }

  private func surface(isPressed: Bool, isEngaged: Bool) -> some View {
    content
      .frame(maxWidth: .infinity,
             maxHeight: fillsHeight ? .infinity : nil,
             alignment: .topLeading)
      .padding(BlockMetrics.padding)
      .frame(width: width, height: growsWithText ? nil : height, alignment: .topLeading)
      .frame(minHeight: growsWithText ? height : nil,
             maxHeight: fillsHeight ? .infinity : nil,
             alignment: .topLeading)
      .background {
        ZStack {
          if let tint {
            // A tinted card is its tint alone. Over a grey surface the green and red
            // read muddy (Sasha, 2026-11-30); the wash deepens on hover and press.
            BlockMetrics.shape.fill(tint.opacity(isPressed ? 0.30 : (isEngaged ? 0.24 : 0.16)))
          } else {
            CardSurface(BlockMetrics.shape, hovered: isEngaged, pressed: isPressed)
          }
        }
        .overlay {
          // Increase Contrast: the tint does not deepen by itself, so it gets an edge.
          if let tint, colorSchemeContrast == .increased {
            BlockMetrics.shape.strokeBorder(tint, lineWidth: 1)
          }
        }
      }
      .contentShape(BlockMetrics.shape)
  }
}

// MARK: - Surface

/// What every card on the title page lies on: companies, «Где смотреть», ratings, reviews,
/// awards, facts, the age card, tags. One fill, so cards side by side match (Sasha,
/// 2026-12-26). The system's own fills, which adapt to Increase Contrast; a step denser in
/// the light, where the dark theme's one is all but white on a white page.
public struct CardSurface<S: Shape>: View {
  private let shape: S
  private let hovered: Bool
  private let pressed: Bool
  @Environment(\.colorScheme) private var colorScheme

  public init(_ shape: S, hovered: Bool = false, pressed: Bool = false) {
    self.shape = shape
    self.hovered = hovered
    self.pressed = pressed
  }

  public var body: some View {
    ZStack {
      shape.fill(colorScheme == .dark ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.fill.secondary))
      shape.fill(Color.primary.opacity(CardPressStyle.wash(hovered: hovered, pressed: pressed)))
    }
  }
}

// MARK: - Press

public extension EnvironmentValues {
  /// The card around this view is held down (`CardPressStyle`), so its content can show what
  /// it shows under the pointer — the chevron, the deeper wash — on a touch screen too.
  @Entry var cardIsPressed: Bool = false
}

/// Reads `cardIsPressed` where it is set — inside the card's label. A card's own
/// `@Environment` sits outside its button and never sees the press.
public struct CardPressReader<Content: View>: View {
  @Environment(\.cardIsPressed) private var isPressed
  private let content: (Bool) -> Content

  public init(@ViewBuilder content: @escaping (Bool) -> Content) {
    self.content = content
  }

  public var body: some View { content(isPressed) }
}

/// Inside a card button's label: whether the keyboard has focused that button. Focus =
/// hover (Sasha, 2026-12-01): a card reached with Tab / arrows wears its hover wash and
/// affordance (chevron, arrow) exactly as under the pointer. Always false on tvOS, where
/// the system `.card` style already draws focus.
public struct CardFocusReader<Content: View>: View {
  @Environment(\.isFocused) private var isFocused
  @Environment(\.pageHoldsKeyboardFocus) private var pageHoldsKeyboardFocus
  @Environment(\.keyboardCardFocused) private var keyboardCardFocused
  private let content: (Bool) -> Content

  public init(@ViewBuilder content: @escaping (Bool) -> Content) {
    self.content = content
  }

  public var body: some View {
#if os(tvOS)
    content(false)
#else
    // The page's own focus reaches every card as `isFocused`: not the card's.
    content(keyboardCardFocused || (isFocused && !pageHoldsKeyboardFocus))
#endif
  }
}

public extension EnvironmentValues {
  /// True while a page container itself holds the keyboard (the Mac shell's focusable
  /// page, for Left / Right and scrolling keys). Every view inside then reads
  /// `isFocused == true`, so a card must not take that for its own focus: all of
  /// «Продолжить» lit up with Play at once (Sasha, 2026-12-01).
  @Entry var pageHoldsKeyboardFocus: Bool = false

  /// The card around this view holds the keyboard (`keyboardFocusCard`, Mac): set by the
  /// card itself, since `isFocused` does not reach every label inside it (the episode
  /// cards' `PlayerLink` never saw it, measured 2026-12-02). Inside such a card
  /// `pageHoldsKeyboardFocus` is true, so this is the only focus a card there reads.
  @Entry var keyboardCardFocused: Bool = false

  /// Tooltip on a landscape card's date line only (the episode rail's air-time source),
  /// never on the whole card: a card-wide `.help` popped up over the still and even the
  /// season pills above it (Sasha, 2026-12-07).
  @Entry var mediaCardDateHelp: String? = nil

  /// The card leaves its download glyph to its row: a Downloads list row says the status
  /// at its trailing edge, where a download's ring is, not twice (Sasha, 2026-12-13).
  @Entry var mediaCardHidesDownloadMark: Bool = false

  /// The same for the watched tick and the bare runtime: an episode list's row says both.
  @Entry var mediaCardHidesWatchedMark: Bool = false
}

/// Press feedback for every card-shaped control on the pointer platforms (`BlockCard`,
/// «Зрители»/«Критики», «Где смотреть»): the card shrinks, its wash deepens past the hover
/// one and its hover affordance (chevron, arrow) shows, with a light tap on iPhone — what the
/// TV app's «How to Watch» card does under a finger. The old 0.98 scale alone was invisible
/// under a thumb (Sasha, 2026-11-30).
///
/// The card draws its own wash from `cardIsPressed` and hover, so the darkening sits under
/// the content, never over the logo or text.
public struct CardPressStyle {
  public init() {}

  /// The primary wash over the card's surface: 0 at rest, 0.06 under the pointer
  /// («Зрители», Sasha 2026-11-29), 0.14 held down.
  public static func wash(hovered: Bool, pressed: Bool) -> Double {
    pressed ? 0.14 : (hovered ? 0.06 : 0)
  }
}

#if os(macOS)
extension CardPressStyle: PrimitiveButtonStyle {
  public func makeBody(configuration: Configuration) -> some View {
    ReleasesBeforeOpening(configuration: configuration, press: CardPressLook())
  }
}
#else
extension CardPressStyle: ButtonStyle {
  public func makeBody(configuration: Configuration) -> some View {
    CardPressLook().makeBody(configuration: configuration)
  }
}
#endif

private struct CardPressLook: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .environment(\.cardIsPressed, configuration.isPressed)
      .modifier(ZoomSourcePressReporter(isPressed: configuration.isPressed))
      .scaleEffect(configuration.isPressed ? 0.95 : 1)
      .animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
#if os(iOS) || os(visionOS)
      .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, pressed in pressed }
#endif
  }
}

// MARK: - Rail

/// A row of `BlockCard`s: fixed height, horizontal scroll, page inset applied once.
///
/// The height is fixed rather than tallest-card-wins because the cards hold prose of
/// wildly different lengths — a rail that sizes itself to its longest review is a
/// rail whose height changes per title.
public struct BlockRail<Content: View>: View {
  private let height: CGFloat?
  private let inset: CGFloat
  private let outset: CGFloat
  private let spacing: CGFloat
  private let snapLimit: ViewAlignedScrollTargetBehavior.LimitBehavior
  private let isCapsules: Bool
  private let artworkHeight: CGFloat?
  private let content: Content
  @Environment(\.dynamicTypeSize) private var typeSize

  /// `snapLimit`: `.automatic` holds a swipe on iPhone to one card (the system's limit in a
  /// compact width); `.never` is the light magnet a rail of narrow cards wants — a flick runs
  /// past several and only the landing aligns (the episode rail's, Sasha 2026-12-16).
  /// `isCapsules`: a rail of low capsules in lines: small arrows (`horizontalPagingArrows`),
  /// one shadow under them all, and no aligning (the lines have no common edges).
  /// `artworkHeight`: the picture's height on cards with a caption under it, so the paging
  /// arrows stand on the picture's middle, not the card's (Sasha, 2026-12-26).
  public init(
    height: CGFloat? = nil,
    inset: CGFloat,
    outset: CGFloat = 0,
    spacing: CGFloat = BlockMetrics.spacing,
    snapLimit: ViewAlignedScrollTargetBehavior.LimitBehavior = .automatic,
    isCapsules: Bool = false,
    artworkHeight: CGFloat? = nil,
    @ViewBuilder content: () -> Content
  ) {
    self.height = height
    self.inset = inset
    self.outset = outset
    self.spacing = spacing
    self.snapLimit = snapLimit
    self.isCapsules = isCapsules
    self.artworkHeight = artworkHeight
    self.content = content()
  }

  public var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      Group {
        if typeSize > .large, height != nil {
          // The first card may be shorter than the next one. Measure the whole
          // bounded preview row so the scroll view reserves its tallest card.
          HStack(alignment: .top, spacing: spacing) { content }
            .fixedSize(horizontal: false, vertical: true)
        } else {
          LazyHStack(alignment: .top, spacing: spacing) { content }
            .frame(height: height)
        }
      }
      .scrollTargetLayout()
      // The page's margins where it bleeds (`PageMargins`), `inset` elsewhere.
      .pageMarginPadding(fallback: inset)
      // Cards whose visible edge sits inside their frame (an icon over a wider name) reach
      // past the margin by that much, so the edge, not the frame, is on it.
      .padding(.horizontal, -outset)
      // Room above and below, as a poster shelf's rail has it: header → cards and cards →
      // the next section read the same under a block rail as under a shelf.
      .padding(.vertical, Metrics.focusPadding)
    }
    // The capsules' shadow reaches past the rail's own height.
    .scrollClipDisabled(isCapsules)
    .modifier(SharedCapsuleShadow(isOn: isCapsules))
    .horizontalPagingArrows(artwork: artworkHeight.map { (top: Metrics.focusPadding, height: $0) },
                            compact: isCapsules)
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    // Aligning to the cards lands a card edge at the inset instead of stopping mid-card.
    // The system owns the deceleration.
    .modifier(RailAlignment(isOn: !isCapsules, limit: snapLimit))
    // Left / Right card by card when a card in it holds the keyboard (Mac).
    .keyboardFocusRail()
    // A long-pressed card (a collection's peek) grows past the rail's top edge.
    .modifier(ContextMenuLiftRoom())
  }
}

private struct RailAlignment: ViewModifier {
  let isOn: Bool
  let limit: ViewAlignedScrollTargetBehavior.LimitBehavior

  func body(content: Content) -> some View {
    if isOn {
      content.scrollTargetBehavior(.viewAligned(limitBehavior: limit))
    } else {
      content
    }
  }
}

public extension View {
  /// The capsules' shadow for a page that lays them out in lines (`MediaCapsuleLink`).
  func capsuleShadow() -> some View { modifier(SharedCapsuleShadow(isOn: true)) }
}

/// One shadow for the whole rail, so a capsule's never falls on its neighbour. Under the
/// paging arrows' fade, which takes the shadow away together with the capsules. Wide and
/// faint in the light (Sasha, 2026-12-26).
private struct SharedCapsuleShadow: ViewModifier {
  let isOn: Bool
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    if isOn {
      content
        .compositingGroup()
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.1), radius: colorScheme == .dark ? 6 : 14,
                y: colorScheme == .dark ? 2 : 4)
    } else {
      content
    }
  }
}

// MARK: - Metrics

/// Card geometry, in one place, so two blocks cannot drift apart.
public enum BlockMetrics {
#if os(tvOS)
  public static let cornerRadius: CGFloat = 20
  public static let padding: CGFloat = 24
  public static let spacing: CGFloat = 24
  /// A card holding running text: wide enough for a readable measure, tall enough for
  /// a heading, a few lines and a footer.
  public static let textCardWidth: CGFloat = 520
  public static let textCardHeight: CGFloat = 300
#elseif os(macOS)
  public static let cornerRadius: CGFloat = 14
  public static let padding: CGFloat = 16
  public static let spacing: CGFloat = 12
  public static let textCardWidth: CGFloat = 340
  public static let textCardHeight: CGFloat = 190
  /// A review beside another on the ratings page: a title, four lines of text and the footer. Most reviews
  /// are short, and a taller card stood half empty (Sasha, 2026-12-26).
  public static let reviewCardHeight: CGFloat = 152
#else
  public static let cornerRadius: CGFloat = 14
  public static let padding: CGFloat = 14
  public static let spacing: CGFloat = 10
  public static let textCardWidth: CGFloat = 300
  public static let textCardHeight: CGFloat = 190
  /// As on the Mac: a title, four lines of text and the footer.
  public static let reviewCardHeight: CGFloat = 172
#endif

  public static var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
  }
}

// MARK: - Preview

#Preview("Block cards") {
  ScrollView {
    VStack(alignment: .leading, spacing: 24) {
      SectionHeader("Flat — the card is a surface", leadingInset: 20)
      BlockRail(height: BlockMetrics.textCardHeight, inset: 20) {
        ForEach(0..<4, id: \.self) { index in
          BlockCard(width: BlockMetrics.textCardWidth, fillsHeight: true) {
            VStack(alignment: .leading, spacing: 8) {
              Text("Card \(index + 1)")
                .font(.headline)
              Text("Fixed height, horizontal scroll, page inset applied once by the rail.")
                .font(TypeScale.detailBody)
                .foregroundStyle(.secondary)
              Spacer(minLength: 0)
              Text("Footer")
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
          }
        }
      }

      SectionHeader("Interactive — the card is the control", leadingInset: 20)
      BlockRail(height: 120, inset: 20) {
        ForEach(0..<4, id: \.self) { index in
          BlockCard(.interactive(action: {}),
                    width: BlockMetrics.textCardWidth,
                    fillsHeight: true) {
            VStack(alignment: .leading, spacing: 6) {
              Text("Card \(index + 1)")
                .font(.headline)
              Text("Hover deepens the wash; press deepens it more and scales.")
                .font(TypeScale.detailBody)
                .foregroundStyle(.secondary)
            }
          }
        }
      }
    }
    .padding(.vertical, 24)
  }
  .background {
    // Colours behind the cards: their surface is see-through.
    LinearGradient(colors: [.indigo, .black, .teal],
                   startPoint: .topLeading,
                   endPoint: .bottomTrailing)
      .ignoresSafeArea()
  }
  // .preferredColorScheme(.dark)
}
