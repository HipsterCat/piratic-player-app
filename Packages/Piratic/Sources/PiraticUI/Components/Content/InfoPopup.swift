//
//  InfoPopup.swift
//  PiraticUI
//
//  One popup for "show me the rest of this", on every platform.
//
//  The reference app hangs its expanded info off a small round `i` button. We do not:
//  the thing that was clipped is the thing you select. A synopsis that got cut at five
//  lines opens itself; a column of facts that got summarised opens itself. That keeps
//  the affordance where the content is instead of adding a second, tiny target beside
//  it — and on a remote it means one Select on the paragraph you were already reading,
//  not a trip sideways to an icon.
//
//  Presentation is the system's, per platform: a sheet everywhere, drawn as a centred
//  panel over a scrim on tvOS (where Menu dismisses it for free), large +
//  `.presentationSizing(.page)` with a navigation bar (title, subtitle, close button)
//  on iPhone/iPad, and a page-hosted panel on macOS. A UIKit screen presents the same view through
//  `InfoPopupPresenter`. What's New, the changelog and the licences use it too.
//  `.claude/skills/tvos-surface/SKILL.md` — `description handlesOverflow` is a popup,
//  and there is exactly one of it.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

// MARK: - Metrics

public enum InfoPopupMetrics {
#if os(tvOS)
  public static let maxWidth: CGFloat = 1280
  public static let padding: CGFloat = 64
  /// The system sheet's corner. What's New and the info sheet keep this size
  /// (Sasha, 2026-11-20: the dimensions were already right).
  public static let cornerRadius: CGFloat = 56
  /// The panel's outline, drawn just outside its edge.
  public static let outlineWidth: CGFloat = 1
  public static let titleFont: Font = .title3
  public static let subtitleFont: Font = .subheadline
  public static let bodyFont: Font = .caption
  /// Smaller than the body: fact labels, the facts line, genres.
  public static let captionFont: Font = .caption2
  /// A section heading inside the popup («Информация»).
  public static let sectionFont: Font = .headline
  /// `InfoPopupSection`'s heading. tvOS keeps the section font.
  public static let sectionHeadingFont: Font = sectionFont
  /// The subject's name at the top of the body (`InfoPopupHeading`).
  public static let headingFont: Font = titleFont
  /// A row inside a section: a language, a video line, a fact.
  public static let rowFont: Font = bodyFont
  /// The gap above a section's heading, on top of `contentSpacing`.
  public static let sectionTopSpacing: CGFloat = 14
  /// Between a fact's label and its value, and between facts.
  public static let factLabelSpacing: CGFloat = 4
  public static let factSpacing: CGFloat = contentSpacing * 0.75
  public static let contentSpacing: CGFloat = 28
  public static let scrimOpacity: Double = 0.5
  /// A frame in a row of an episode's stills.
  public static let frameCornerRadius: CGFloat = 16
#elseif os(macOS)
  public static let maxWidth: CGFloat = 620
  public static let padding: CGFloat = 28
  public static let cornerRadius: CGFloat = 24
     public static let titleFont: Font = .title2.weight(.semibold)
  public static let subtitleFont: Font = .subheadline
  public static let bodyFont: Font = .body
  public static let captionFont: Font = .footnote
  public static let sectionFont: Font = .title2.weight(.semibold)
  /// «Аудио», «Видео», «Информация» one step under `sectionFont`, the rows one step
  /// under the body, the name one step over the title (Sasha, 2026-12-06).
  public static let sectionHeadingFont: Font = .title3.weight(.semibold)
  public static let headingFont: Font = .title.weight(.semibold)
  public static let rowFont: Font = .callout
  public static let sectionTopSpacing: CGFloat = 12
  /// Label and value close together; a third more between facts than the section's own gap
  /// (Sasha, 2026-12-07).
  public static let factLabelSpacing: CGFloat = 1
  public static let factSpacing: CGFloat = contentSpacing * 0.75 * 1.35
  public static let contentSpacing: CGFloat = 12
  public static let scrimOpacity: Double = 0.5
  public static let frameCornerRadius: CGFloat = 8
#else
  public static let maxWidth: CGFloat = 640
  public static let padding: CGFloat = 24
  public static let cornerRadius: CGFloat = 16
     public static let titleFont: Font = .title2.weight(.semibold)
  public static let subtitleFont: Font = .subheadline
  public static let bodyFont: Font = .body
  public static let captionFont: Font = .footnote
     public static let sectionFont: Font = .title2.weight(.semibold)
  /// «Аудио», «Видео», «Информация» one step under `sectionFont`, the rows one step
  /// under the body, the name one step over the title (Sasha, 2026-12-06).
  public static let sectionHeadingFont: Font = .title3.weight(.semibold)
  public static let headingFont: Font = .title.weight(.semibold)
  public static let rowFont: Font = .callout
  public static let sectionTopSpacing: CGFloat = 18
  /// Label and value close together; a third more between facts than the section's own gap
  /// (Sasha, 2026-12-07).
  public static let factLabelSpacing: CGFloat = 1
  public static let factSpacing: CGFloat = contentSpacing * 0.75 * 1.35
  public static let contentSpacing: CGFloat = 18
  public static let scrimOpacity: Double = 0.5
  public static let frameCornerRadius: CGFloat = 10
#endif
}

#if os(tvOS)
/// Chrome for «Выберите версию» only. What's New and the info sheet keep
/// `InfoPopupView`'s own size.
private enum VersionSheetChromeMetrics {
  static let maxWidth: CGFloat = 760
  static let cornerRadius: CGFloat = 46
}

public extension View {
  /// The version chooser's content-sized card. Not the info sheet.
  /// `clips`: a list inside scrolls under the card's own rounded edge.
  func tvHeroSheet(clips: Bool = false) -> some View {
    modifier(TVHeroSheetChrome(clips: clips))
  }
}

private struct TVHeroSheetClip: Shape {
  let shape: RoundedRectangle
  let isOn: Bool

  func path(in rect: CGRect) -> Path {
    // Off: far enough out for a focused row's shadow.
    isOn ? shape.path(in: rect) : Path(rect.insetBy(dx: -200, dy: -200))
  }
}

private struct TVHeroSheetChrome: ViewModifier {
  let clips: Bool

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: VersionSheetChromeMetrics.cornerRadius, style: .continuous)
    ZStack {
      Color.clear
      content
        .frame(maxWidth: VersionSheetChromeMetrics.maxWidth)
        .fixedSize(horizontal: false, vertical: true)
        // One modifier either way: a branch would rebuild the list and lose its focus.
        .clipShape(TVHeroSheetClip(shape: shape, isOn: clips))
        .background {
          shape
            .fill(Color.black.opacity(0.01))
            .shadow(color: .black.opacity(0.55), radius: 40, y: 20)
        }
        .piraticGlass(in: shape)
        .overlay {
          shape.strokeBorder(Color.primary.opacity(0.28), lineWidth: 1.5)
        }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
#endif

// MARK: - Panel

/// The page elsewhere that a popup's content comes from: an arrow alone in the bar's trailing
/// corner, named for VoiceOver and the pointer's help (Sasha, 2026-12-25: not a worded link
/// under the content).
public struct InfoPopupPageLink: View {
  let title: Text
  let url: URL

  public init(_ title: Text, url: URL) {
    self.title = title
    self.url = url
  }

  public var body: some View {
    Link(destination: url) {
      Label { title } icon: { Image(systemName: "arrow.up.forward") }
        .labelStyle(.iconOnly)
    }
#if os(macOS)
    .help(title)
#endif
    .accessibilityIdentifier("piratic.infoPopup.page")
  }
}

/// One of the subject's pages elsewhere, for the arrow menu in a popup's bar.
public struct InfoPopupLink: Identifiable, Equatable, Sendable {
  public let name: String
  public let url: URL
  public var id: String { name }

  public init(name: String, url: URL) {
    self.name = name
    self.url = url
  }
}

/// The popup's own chrome. Everything inside is content the caller supplies — this
/// owns the frame, the scroll, and the way out.
///
/// `confirmTitle` adds a real button under the content: on tvOS What's New's «Готово»
/// (entry focus; without it Menu alone dismisses); on iPhone / iPad / Mac
/// «Продолжить» / Continue in the system's prominent style at the bottom.
/// iPhone / iPad: a navigation stack — inline title + `navigationSubtitle`, the system
/// close button (`Button(role: .close)`), Continue in a bottom `safeAreaBar`.
/// Mac: the same parts in the page-hosted panel; the body takes its own height and
/// scrolls once the window has no more room.
public struct InfoPopupView<Content: View>: View {
  let title: Text
  let subtitle: Text?
  let confirmTitle: Text?
  let onDismiss: (() -> Void)?
  /// Drawn in the title's place — a segmented switch between what the popup can show
  /// (an episode's Info: «Сериал | Сезон | Серия», Sasha 2026-11-29). `title` still names
  /// the popup for VoiceOver.
  let header: AnyView?
  /// The items of a «…» menu at the bar's trailing end, across from the close button: an
  /// episode's pages elsewhere (TMDB, IMDb, TVmaze…, Sasha 2026-12-15). Nil: no «…».
  let menu: AnyView?
  /// The content's own page elsewhere, an arrow in the «…»'s place; not drawn beside a «…».
  let pageLink: InfoPopupPageLink?
  /// The subject's pages elsewhere, «Перейти в» under an arrow in the «…»'s place, as in a
  /// person's bar: «…» stays for menus with something to do in them. Empty: no arrow.
  let links: [InfoPopupLink]
  /// A classic grouped form's background (`FormSection`s inside): iPhone and iPad's grouped
  /// grey behind the whole sheet (Sasha 2026-12-20, «Где смотреть»: «мб даже фон другой у
  /// попапа»). The Mac panel keeps the window colour, as System Settings does.
  let grouped: Bool
  /// The content opens with its own heading (a title's name), so tvOS, whose panel has no
  /// bar, draws no `title` over it: both came out the same size (Sasha, 2026-12-27).
  let contentHasHeading: Bool
  /// tvOS: the content has focus stops of its own (pictures to open, `infoPopupStop()` on the
  /// text between them), so the text is no single stop, and it grows while it is up: the
  /// panel hangs from the top instead of re-centring, and its scroll view stays the same one,
  /// or a late answer would drop the focus and close an open picture.
  let contentHasStops: Bool
  let content: () -> Content
#if os(iOS) || os(visionOS)
  private let showsToolbarTitle: Bool
  /// `navigationTitle(_:)` takes unstyled text only (it traps on a `Text` with images,
  /// e.g. a review's stars). When `title` is drawn as the principal item, this plain
  /// name still names the bar for VoiceOver and the back menu.
  private let plainTitle: Text?
#endif

  @Environment(\.dismiss) private var environmentDismiss
  @Environment(\.openURL) private var openURL
#if os(tvOS)
  @FocusState private var confirmFocused: Bool
  @State private var scrollPosition = ScrollPosition(edge: .top)
  @State private var scrollGeometry = ScrollPage.Geometry()
  @State private var textHeight: CGFloat?
#endif
#if !os(tvOS)
  @Environment(\.colorScheme) private var colorScheme
#endif

  /// `onDismiss` closes a popup presented outside SwiftUI (`InfoPopupPresenter`); a
  /// sheet leaves it nil and uses its own `dismiss`.
  public init(
    title: Text,
    subtitle: Text? = nil,
    confirmTitle: Text? = nil,
    onDismiss: (() -> Void)? = nil,
    showsToolbarTitle: Bool = false,
    plainTitle: Text? = nil,
    header: AnyView? = nil,
    menu: AnyView? = nil,
    pageLink: InfoPopupPageLink? = nil,
    links: [InfoPopupLink] = [],
    grouped: Bool = false,
    contentHasHeading: Bool = false,
    contentHasStops: Bool = false,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.menu = menu
    self.contentHasHeading = contentHasHeading
    self.contentHasStops = contentHasStops
    self.pageLink = pageLink
    self.links = links
    self.grouped = grouped
    self.title = title
    self.subtitle = subtitle
    self.confirmTitle = confirmTitle
    self.onDismiss = onDismiss
    self.header = header
    self.content = content
#if os(iOS) || os(visionOS)
    self.showsToolbarTitle = showsToolbarTitle
    self.plainTitle = plainTitle
#endif
  }

  public var body: some View {
#if os(tvOS)
    // Same panel as before: the page dims, the card stays the wide sheet. The glass
    // shadow was right and too light, and the platter had no stroke (Sasha, 2026-11-20).
    ZStack {
      Color.black.opacity(InfoPopupMetrics.scrimOpacity)
        .ignoresSafeArea()
      VStack(spacing: 0) {
        // No `header` here: Apple TV has no switches over a popup (Sasha, 2026-12-27).
        if contentHasStops { stoppingText } else { scrollingText }
        if let confirmTitle {
          Button(action: close) { confirmTitle }
            .focused($confirmFocused)
            .padding(.bottom, InfoPopupMetrics.padding)
        }
      }
      .frame(maxWidth: InfoPopupMetrics.maxWidth)
      .background {
        RoundedRectangle(cornerRadius: InfoPopupMetrics.cornerRadius, style: .continuous)
          .fill(Color.black.opacity(0.01))
          .shadow(color: .black.opacity(0.8), radius: 70, y: 32)
      }
      .piraticGlass(in: RoundedRectangle(cornerRadius: InfoPopupMetrics.cornerRadius, style: .continuous))
      .overlay {
        // Outside the glass edge, tertiary (Sasha 2026-12-17: primary at 35 % inside was too much).
        RoundedRectangle(cornerRadius: InfoPopupMetrics.cornerRadius + InfoPopupMetrics.outlineWidth,
                         style: .continuous)
          .strokeBorder(.tertiary, lineWidth: InfoPopupMetrics.outlineWidth)
          .padding(-InfoPopupMetrics.outlineWidth)
          .allowsHitTesting(false)
      }
      .padding(60)
      .frame(maxHeight: .infinity, alignment: contentHasStops ? .top : .center)
      .defaultFocus($confirmFocused, confirmTitle != nil, priority: .userInitiated)
      // One focus stop — the button, or the text when there is none — so Up and Down
      // have nowhere to move focus and page the text instead. With the text as a second
      // stop, Down from it jumped straight back to the button and nothing ever scrolled.
      // Text with stops of its own is scrolled by the focus engine: the command comes with
      // every press, moved focus or not, and paging on top took the focused frame off screen.
      .onMoveCommand { direction in
        guard !contentHasStops, let target = ScrollPage.target(of: scrollGeometry, direction: direction) else { return }
        withAnimation(.easeInOut(duration: 0.3)) { scrollPosition.scrollTo(y: target) }
      }
    }
    // A popup shown by UIKit has no sheet to pop; Menu closes it the same way.
    .onExitCommand(perform: close)
#else
    // System chrome on iPhone / iPad (navigation bar title + subtitle, close button,
    // Continue in a bottom bar); the same pieces drawn in the Mac panel (Sasha, 2026-11-26).
    systemPanel
      .environment(\.closeInfoPopup, CloseInfoPopupAction(action: close))
#endif
  }

#if os(iOS) || os(visionOS)
  @State private var iosContentHeight: CGFloat = 0
  @Environment(\.infoPopupReportsHeight) private var reportsHeight

  /// A navigation stack, so the title, the subtitle («Версия 1.0 · Сборка 1», the
  /// original title) and the close button are the system's own bar — as the TV app's
  /// info sheet and TestFlight draw them. Continue rides in a bottom safe-area bar, over
  /// the scroll edge effect.
  private var systemPanel: some View {
    NavigationStack {
      ScrollView(.vertical) {
        if header != nil, let subtitle {
          // With a switch in the title's place the subtitle leaves the bar: under the
          // principal item it made the bar taller and lifted the switch ~20 pt above the
          // close button (a friend's iPhone, Sasha 2026-12-14). It leads the content instead.
          subtitle
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, InfoPopupMetrics.padding)
        }
        panelBody
      }
      .scrollBounceBehavior(.basedOnSize)
      // The body's height with the bars around it, for a sheet that sizes itself to it
      // (a review on iPad: `FittedPageSizing`). `.form.fitted` read the stack's ideal
      // height as the bar alone and cut every review off at ~140 pt (2026-11-30).
      // Only for such a sheet: a popup's first layouts run through several heights in one frame,
      // and SwiftUI logged «OnScrollGeometryChange tried to update multiple times per frame»
      // over every popup on iPhone for a number nobody read (2027-01-02).
      .onScrollReading(for: CGFloat.self) { [reportsHeight] in
        reportsHeight ? $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom : 0
      } action: { _, height in
        iosContentHeight = height
      }
      .preference(key: InfoPopupContentHeightKey.self, value: iosContentHeight)
      .modifier(GroupedPopupBackground(isOn: grouped))
      .navigationTitle(plainTitle ?? title)
      .modifier(OptionalNavigationSubtitle(subtitle: header == nil ? subtitle : nil))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if let header {
          ToolbarItem(placement: .principal) { header }
        } else if showsToolbarTitle {
          ToolbarItem(placement: .principal) {
            title.font(.headline).lineLimit(1)
          }
        }
        ToolbarItem(placement: .cancellationAction) {
          Button(role: .close, action: close)
        }
        if let menu {
          ToolbarItem(placement: .primaryAction) {
            Menu {
              menu
            } label: {
              Label("More", systemImage: "ellipsis")
            }
            .accessibilityIdentifier("piratic.infoPopup.more")
          }
        } else if let pageLink {
          ToolbarItem(placement: .primaryAction) { pageLink }
        } else if !links.isEmpty {
          ToolbarItem(placement: .primaryAction) {
            Menu {
              linkItems
            } label: {
              Label("Go To", systemImage: "arrow.up.forward")
            }
            .accessibilityIdentifier("piratic.infoPopup.goTo")
          }
        }
      }
      .safeAreaBar(edge: .bottom) {
        if let confirmTitle {
          continueButton(confirmTitle)
            .padding(.horizontal, InfoPopupMetrics.padding)
            .padding(.vertical, 12)
        }
      }
#if os(iOS)
      // Stated outright: built with the iOS 27 SDK, `.automatic` under a bottom
      // `safeAreaBar` turned into the hard edge (frosted plate, sharp line). The soft one
      // is the progressive blur under Continue (Sasha, 2026-12-10).
      .scrollEdgeEffectStyle(.soft, for: .bottom)
#endif
    }
  }
#endif

#if os(macOS)
  // Keep the switch and close button in place through tab changes and incremental
  // results. The scroll view accepts a smaller proposal in short windows.
  // A grouped form fills in as its sources answer: one height from the start, so the panel
  // neither grows nor re-centres under the pointer (Sasha 2026-12-20: «чтобы не прыгало»).
  private var macPanelHeight: CGFloat { header == nil && !grouped ? macContentHeight : 540 }
  @State private var macContentHeight: CGFloat = 0
  /// The fades' strength past the header and past Continue, 0…1: none with the text at
  /// that end, so the first and the last line are never greyed (2026-12-11). Clamped in
  /// the geometry transform, so scrolling through the middle redraws nothing.
  @State private var macEdgeFades = EdgeFades()

  private struct EdgeFades: Equatable {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
  }

  /// No navigation stack here: inside the page-hosted panel its toolbar would land in the
  /// window's toolbar. The same parts instead — a centred title over its subtitle, the
  /// system close button, the body at its own height up to what the window leaves, then
  /// a scroll view with its scroller.
  private var systemPanel: some View {
    VStack(spacing: 0) {
      ScrollView(.vertical) {
        panelBody
      }
      .scrollBounceBehavior(.basedOnSize)
      .onScrollReading(for: CGFloat.self) { [measuresBody = header == nil && !grouped] geometry in
        measuresBody ? geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom : 0
      } action: { _, height in
        macContentHeight = height
      }
      .onScrollReading(for: EdgeFades.self) { geometry in
        let fromTop = geometry.contentOffset.y + geometry.contentInsets.top
        // `containerSize` is the viewport less the bars' insets: the offset runs from
        // −top to contentSize − container − top (logged on Sasha's Mac, 2026-12-11).
        let toBottom = geometry.contentSize.height - geometry.containerSize.height - fromTop
        func strength(_ distance: CGFloat) -> CGFloat {
          (min(1, max(0, distance / Self.fadeHeight)) * 20).rounded() / 20
        }
        return EdgeFades(top: strength(fromTop), bottom: strength(toBottom))
      } action: { _, fades in
        macEdgeFades = fades
      }
      // Continue rides over the text's end, and the text fades out under it into the
      // panel's own colour — no strip of padding it stops dead at (Sasha, 2026-12-10/11).
      // Not the system's soft scroll edge effect: macOS draws none in this page-hosted
      // panel and only the hard one (plate + hairline) for a bottom bar in a real sheet
      // (13 variants tried on the Mac, 2026-12-10). The bar's height is in the content
      // insets above, so the last line still ends clear of the button. The system's edge
      // is hidden so a real sheet does not lay its hard plate over the fade.
      .scrollEdgeEffectHidden(true, for: [.top, .bottom])
      // The header rides over the text's top the same way, fading it out under the title
      // and the xmark (Sasha, 2026-12-11) rather than cutting lines in half at its edge.
      // Without the fade the body ran bare under the tabs and the xmark (2026-12-07,
      // South Park's name over ✕): macOS draws no scroll edge effect here.
      .safeAreaBar(edge: .top) {
        macHeader
          .background { edgeFade(towards: .top, fadeOpacity: macEdgeFades.top) }
      }
      .safeAreaBar(edge: .bottom) {
        if let confirmTitle {
          continueButton(confirmTitle)
            .padding(.horizontal, InfoPopupMetrics.padding)
            .padding(.top, 8)
            .padding(.bottom, InfoPopupMetrics.padding * 0.75)
            .background { edgeFade(towards: .bottom, fadeOpacity: macEdgeFades.bottom) }
        } else {
          // No button: lines still fade out at the panel's bottom edge while more is below,
          // not cut flat by its rounded corner (Sasha 2026-12-14, the version list).
          Color.clear
            .frame(height: 0)
            .background { edgeFade(towards: .bottom, fadeOpacity: macEdgeFades.bottom) }
        }
      }
      // After the bar, so the clip takes the bar's height in too: clipped on the scroll view
      // alone, the text stopped at the bar's top edge.
      .clipped()
      // Ideal height too: a plain `.sheet` (no page host, e.g. a review) sizes itself from
      // it. A measured body leaves it to the scroll view, which answers for the width asked
      // about: a sheet is first laid out 143 pt wide, and the height measured there opened
      // the window at its tallest, where it sometimes stayed, 40 pt empty above the header
      // and below the text (Sasha, 2027-01-02).
      .frame(idealHeight: header == nil && !grouped ? nil : macPanelHeight, maxHeight: macPanelHeight)
    }
    .frame(maxWidth: InfoPopupMetrics.maxWidth)
    // In a real sheet (a review, a comment, Licenses) the window's own ground takes the
    // wallpaper's tint in Dark, and the header's solid ground stood on it as a darker band
    // (Sasha, 2027-01-01). One colour for both; the page-hosted panel already has it.
    .sheetGround(Self.ground)
  }

  /// The one colour of the panel, its header's and its button's ground.
  private static var ground: Color { Color(nsColor: .windowBackgroundColor) }

  /// The panel's colour (`InfoPopupHostOverlay.hostedCard`, a Mac sheet's too): solid
  /// behind the bar itself, so the title and the button sit on a clean ground, then a
  /// short fade past the bar to clear, towards the text.
  /// Two lines' worth, so a line under the bar dims away rather than losing its tops flat.
  /// `nonisolated`: the scroll-geometry transform (`Sendable`) reads it.
  private nonisolated static var fadeHeight: CGFloat { InfoPopupMetrics.padding * 2 }

  /// `fadeOpacity` is the fade's own strength past the bar: it grows in as the text
  /// scrolls away from that end; the solid ground behind the bar stays.
  private func edgeFade(towards edge: VerticalEdge, fadeOpacity: CGFloat = 1) -> some View {
    let background = Self.ground
    let fade = LinearGradient(stops: [.init(color: background, location: 0),
                                      .init(color: background.opacity(0.6), location: 0.4),
                                      .init(color: background.opacity(0), location: 1)],
                              startPoint: edge == .top ? .top : .bottom,
                              endPoint: edge == .top ? .bottom : .top)
      .frame(height: Self.fadeHeight)
      .opacity(fadeOpacity)
    return VStack(spacing: 0) {
      if edge == .bottom { fade }
      background
      if edge == .top { fade }
    }
    .padding(edge == .top ? .bottom : .top, -Self.fadeHeight)
    .allowsHitTesting(false)
  }

  private var macHeader: some View {
    Group {
      if let header {
        // The switch is drawn as a window toolbar draws one — Sasha picked the sheet
        // toolbar's look over the content-area control (2026-12-07): no track, no
        // dividers, a quiet grey selected segment, at the toolbar's large size, on the
        // glass capsule a toolbar item sits on. Without `ToolbarControlContext` the
        // selected segment fills with the tint, black under the app-wide `.tint(.primary)`.
        //
        // Not `.interactive()` glass: its hover/press bounce resized the AppKit segmented
        // control by fractions of a point every frame, and SwiftUI logged «maximum
        // length (36.x) doesn't satisfy min <= max» for each (Sasha's Mac, 2026-12-07).
        // The control shows its own press.
        ToolbarControlContext {
          header
            .controlSize(.large)
        }
          .fixedSize()
          .glassEffect(.regular, in: .capsule)
          .frame(maxWidth: .infinity)
          .padding(.horizontal, 48)
          // The xmark takes the switch's height and sits on its line, as a toolbar's
          // items share one height.
          .overlay(alignment: .leading) {
            closeButton(fillsHeight: true)
              .aspectRatio(1, contentMode: .fit)
          }
          // The «…» mirrors it on the right, at the same height, as a toolbar's items share one.
          .overlay(alignment: .trailing) {
            if menu != nil {
              moreMenu(fillsHeight: true)
                .aspectRatio(1, contentMode: .fit)
            } else if let pageLink {
              pageLinkButton(pageLink, fillsHeight: true)
                .aspectRatio(1, contentMode: .fit)
            } else if !links.isEmpty {
              goToMenu(fillsHeight: true)
                .aspectRatio(1, contentMode: .fit)
            }
          }
      } else {
        // A title and subtitle hang from the close button's line; a title alone is centred on it.
        ZStack(alignment: subtitle == nil ? .leading : .topLeading) {
          VStack(spacing: 2) {
            title
              .font(.headline)
            if let subtitle {
              subtitle
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
          }
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity)
          .padding(.horizontal, 48)
          .padding(.top, subtitle == nil ? 0 : 4)
          closeButton(fillsHeight: false)
          if menu != nil {
            moreMenu(fillsHeight: false)
              .frame(maxWidth: .infinity, alignment: .trailing)
          } else if let pageLink {
            pageLinkButton(pageLink, fillsHeight: false)
              .frame(maxWidth: .infinity, alignment: .trailing)
          } else if !links.isEmpty {
            goToMenu(fillsHeight: false)
              .frame(maxWidth: .infinity, alignment: .trailing)
          }
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.top, 14)
  }

  /// The shared glass xmark (`SheetCloseButton`), also on the code sign-in sheet.
  private func closeButton(fillsHeight: Bool) -> some View {
    SheetCloseButton(fillsHeight: fillsHeight, action: close)
  }

  /// A bar button drawn as the xmark is, at the xmark's own size: a hidden padded xmark glyph
  /// sizes the circle and the control lies over it. The ellipsis glyph is only a few points
  /// tall, so on its own it shrank to the tabs' 28 pt beside the xmark's 33 (Mac, 2026-12-15).
  private func barCircle(fillsHeight: Bool, @ViewBuilder control: () -> some View) -> some View {
    Label("Close", systemImage: "xmark")
      .labelStyle(.iconOnly)
      .font(.title3.weight(.medium))
      .padding(9)
      .frame(maxWidth: fillsHeight ? .infinity : nil, maxHeight: fillsHeight ? .infinity : nil)
      .hidden()
      .overlay(content: control)
      .contentShape(Circle())
      .piraticGlass(in: Circle(), interactive: true)
  }

  private func moreMenu(fillsHeight: Bool) -> some View {
    barMenu("More", systemImage: "ellipsis", fillsHeight: fillsHeight) { menu }
      .accessibilityIdentifier("piratic.infoPopup.more")
  }

  private func goToMenu(fillsHeight: Bool) -> some View {
    barMenu("Go To", systemImage: "arrow.up.forward", fillsHeight: fillsHeight) { linkItems }
      .accessibilityIdentifier("piratic.infoPopup.goTo")
  }

  private func barMenu(_ title: LocalizedStringKey, systemImage: String, fillsHeight: Bool,
                       @ViewBuilder items: () -> some View) -> some View {
    barCircle(fillsHeight: fillsHeight) {
      Menu {
        items()
      } label: {
        Label(title, systemImage: systemImage)
          .labelStyle(.iconOnly)
          .font(.title3.weight(.medium))
          .foregroundStyle(.primary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .contentShape(Circle())
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
    }
    .help(title)
  }

  private func pageLinkButton(_ link: InfoPopupPageLink, fillsHeight: Bool) -> some View {
    barCircle(fillsHeight: fillsHeight) {
      Link(destination: link.url) {
        Label { link.title } icon: { Image(systemName: "arrow.up.forward") }
          .labelStyle(.iconOnly)
          .font(.title3.weight(.medium))
          .foregroundStyle(.primary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
    }
    .help(link.title)
    .accessibilityIdentifier("piratic.infoPopup.page")
  }
#endif

#if !os(tvOS)
  private var linkItems: some View {
    Section("Go To") {
      ForEach(links) { link in
        Button(link.name) { openURL(link.url) }
      }
    }
  }

  private var panelBody: some View {
    content()
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, InfoPopupMetrics.padding)
      .padding(.top, panelBodyTopPadding)
      .padding(.bottom, InfoPopupMetrics.padding)
  }

  /// The gap under the header, to the first line's capitals. On the Mac the header's
  /// 14 pt above the close button is measured to a drawn edge, and a text line starts
  /// above its capitals by the font's ascender less its cap height (~3 pt at 13 pt), so
  /// the same 14 pt below read 17–18 (Sasha, 2026-12-02: «снизу отступ больше, чем
  /// сверху»). The body text style's own metrics take that back out.
  private var panelBodyTopPadding: CGFloat {
#if os(macOS)
    let font = NSFont.preferredFont(forTextStyle: .body)
    return InfoPopupMetrics.padding * 0.5 - (font.ascender - font.capHeight).rounded()
#else
    InfoPopupMetrics.padding * 0.5
#endif
  }

  /// The system's prominent button in the monochrome tint the app's main Play wears:
  /// black with a white label in light, white with a dark label in dark. The app-wide
  /// `.tint(.primary)` left a white label on a white fill in dark.
  private func continueButton(_ title: Text) -> some View {
    Button(action: close) {
      title
        .font(TypeScale.largeActionLabel)
        // iOS keeps a white label on the white fill in dark: the label is the
        // opposite of the fill, as on the Mac.
        .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
        .frame(maxWidth: .infinity)
    }
    .buttonStyle(.borderedProminent)
    .buttonBorderShape(.capsule)
    .controlSize(.extraLarge)
    .tint(colorScheme == .dark ? Color.white : Color.black)
    .keyboardShortcut(.defaultAction)
  }
#endif

  /// The text at its natural height when it fits, a scroll view when it does not.
  private var scrollingText: some View {
    ViewThatFits(in: .vertical) {
      text
      ScrollView(.vertical) { text }
#if os(tvOS)
        .scrollPosition($scrollPosition)
        .onScrollReading(for: ScrollPage.Geometry.self) {
          ScrollPage.Geometry(offset: $0.contentOffset.y,
                              viewport: $0.containerSize.height,
                              content: $0.contentSize.height)
        } action: { _, geometry in
          scrollGeometry = geometry
        }
#endif
#if os(tvOS)
        .mask { edgeMask }
#endif
    }
#if os(tvOS)
    // The text is the focus stop when there is no button: a modal with no focusable
    // view never gets the Menu press.
    .focusable(confirmTitle == nil)
#endif
  }

#if os(tvOS)
  /// The text with focus stops in it: the focus engine scrolls from one to the next, so a
  /// stop has to fit the panel.
  private var stoppingText: some View {
    ScrollView(.vertical) {
      text.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
    }
    .frame(maxHeight: textHeight)
    .mask { edgeMask }
    // A row runs to the panel's edges: cut by its corners, not square past them.
    .clipShape(RoundedRectangle(cornerRadius: InfoPopupMetrics.cornerRadius, style: .continuous))
  }

  /// Lines fade at the edges rather than being cut by them — the padding is the fade.
  private var edgeMask: LinearGradient {
    LinearGradient(stops: [.init(color: .clear, location: 0),
                           .init(color: .black, location: 0.05),
                           .init(color: .black, location: 0.92),
                           .init(color: .clear, location: 1)],
                   startPoint: .top, endPoint: .bottom)
  }
#endif

  private var text: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
#if os(tvOS)
      if !contentHasHeading {
      VStack(alignment: .leading, spacing: 8) {
        title
          .font(InfoPopupMetrics.titleFont)
          .foregroundStyle(Color.Piratic.text)
        if let subtitle {
          subtitle
            .font(InfoPopupMetrics.subtitleFont)
            .foregroundStyle(Color.Piratic.subtitle)
        }
      }
      }
#endif
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(InfoPopupMetrics.padding)
  }

  private func close() {
    if let onDismiss { onDismiss() } else { environmentDismiss() }
  }
}

/// Plain text a viewer can select a part of and copy; tvOS, which has no selection, shows it
/// as it is. Laid out as `Text` with `fixedSize(horizontal: false, vertical: true)`.
///
/// iPhone and iPad draw it in a `UITextView`: `textSelection(.enabled)` selects a range only
/// from iOS 27 and only in an app linked with its SDK, and TestFlight is built with Xcode 26,
/// where a long press offers the whole text (checked on iOS 27.3, 2026-12-30). Once
/// TestFlight is built with Xcode 27 the `Text` branch does for iOS too.
public struct SelectableText: View {
  let text: String
  let font: Font
  let color: Color

  public init(_ text: String, font: Font, color: Color) {
    self.text = text
    self.font = font
    self.color = color
  }

#if os(iOS)
  @Environment(\.fontResolutionContext) private var fontContext
  @Environment(\.displayScale) private var displayScale

  /// `Text` rounds its first baseline to the nearest pixel, a text view always down the
  /// screen: at some sizes its lines stood a pixel lower (measured on iOS 27.3, 2026-12-31).
  private var baselineShift: CGFloat {
    let ascender = (font.resolve(in: fontContext).ctFont as UIFont).ascender * displayScale
    return (ascender.rounded() - ascender.rounded(.up)) / displayScale
  }
#endif

  public var body: some View {
    let label = Text(verbatim: text)
      .font(font)
      .foregroundStyle(color)
      .multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true)
#if os(iOS)
    // `Text` takes the room and the text view only draws: its own height comes out up to
    // 2 pt taller, and everything under the text moved down.
    label
      .frame(maxWidth: .infinity, alignment: .leading)
      .hidden()
      .overlay(alignment: .topLeading) {
        SelectableTextView(text: text, font: font, color: color)
          .offset(y: baselineShift)
      }
#elseif os(tvOS)
    label
#else
    label.textSelection(.enabled)
#endif
  }
}

#if os(iOS)
private struct SelectableTextView: UIViewRepresentable {
  let text: String
  let font: Font
  let color: Color

  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.isEditable = false
    view.isSelectable = true
    view.isScrollEnabled = false
    view.backgroundColor = .clear
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return view
  }

  func updateUIView(_ view: UITextView, context: Context) {
    // `Text`'s own line breaking: hyphens, no short word left alone at a line's end.
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakStrategy = .standard
    paragraph.usesDefaultHyphenation = true
    // The resolved font follows Dynamic Type through the context.
    let resolved = font.resolve(in: context.environment.fontResolutionContext).ctFont as UIFont
    let string = NSAttributedString(string: text, attributes: [
      .font: resolved,
      .foregroundColor: UIColor(color),
      .paragraphStyle: paragraph,
    ])
    // Only when it differs: setting the text drops the viewer's selection, and the popup
    // is redrawn as the title's metadata lands.
    guard context.coordinator.shown != string else { return }
    context.coordinator.shown = string
    view.attributedText = string
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
    let width = proposal.width ?? .greatestFiniteMagnitude
    let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    return CGSize(width: width.isFinite && proposal.width != nil ? width : fitting.width, height: fitting.height)
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator {
    var shown: NSAttributedString?
  }
}
#endif

/// A headed block inside the popup — «Информация» under a synopsis. `accessory` sits on
/// the heading's line after it: the quality marks beside «Видео».
public struct InfoPopupSection<Content: View, Accessory: View>: View {
  let title: Text
  let accessory: () -> Accessory
  let content: () -> Content

  public init(_ title: Text,
              @ViewBuilder accessory: @escaping () -> Accessory,
              @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.accessory = accessory
    self.content = content
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing * 0.75) {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        title
#if os(tvOS)
          .foregroundStyle(Color.Piratic.subtitle)
#else
          // The TV app's sheet: «Информация», «Языки» in bold primary.
          .foregroundStyle(Color.Piratic.text)
#endif
        accessory()
          .foregroundStyle(Color.Piratic.subtitle)
      }
      .font(InfoPopupMetrics.sectionHeadingFont)
      content()
    }
    .padding(.top, InfoPopupMetrics.sectionTopSpacing)
  }
}

public extension InfoPopupSection where Accessory == EmptyView {
  init(_ title: Text, @ViewBuilder content: @escaping () -> Content) {
    self.init(title, accessory: { EmptyView() }, content: content)
  }
}

/// One fact: a grey label over its value, as the TV app's information table stacks them.
public struct InfoPopupFact: View {
  let label: Text
  let value: String

  public init(_ label: Text, value: String) {
    self.label = label
    self.value = value
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.factLabelSpacing) {
#if os(tvOS)
      label
        .font(InfoPopupMetrics.captionFont)
        .foregroundStyle(Color.Piratic.subtitle)
      if !value.isEmpty {
        Text(verbatim: value)
          .font(InfoPopupMetrics.bodyFont)
          .foregroundStyle(Color.Piratic.text)
          .fixedSize(horizontal: false, vertical: true)
      }
#else
      // The row's name secondary over what it says in primary, close together: «Телесеть»
      // over «Comedy Central» (Sasha, 2026-12-07). A row with nothing to say is its name alone.
      label
        .font(InfoPopupMetrics.rowFont)
        .foregroundStyle(Color.Piratic.subtitle)
      if !value.isEmpty {
        Text(verbatim: value)
          .font(InfoPopupMetrics.rowFont)
          .foregroundStyle(Color.Piratic.text)
          .fixedSize(horizontal: false, vertical: true)
      }
#endif
    }
  }
}

#if os(tvOS)
/// Up / Down on the remote, as a page of the popup's text.
public enum ScrollPage {
  public struct Geometry: Equatable {
    public var offset: CGFloat
    public var viewport: CGFloat
    public var content: CGFloat

    public init(offset: CGFloat = 0, viewport: CGFloat = 0, content: CGFloat = 0) {
      self.offset = offset
      self.viewport = viewport
      self.content = content
    }
  }

  /// Where a press moves the text: most of a page, so a line or two stays on screen
  /// for the eye to follow. Nil when it would not move.
  public static func target(of geometry: Geometry, direction: MoveCommandDirection) -> CGFloat? {
    let step: CGFloat
    switch direction {
    case .up: step = -geometry.viewport * 0.8
    case .down: step = geometry.viewport * 0.8
    default: return nil
    }
    let maxOffset = max(0, geometry.content - geometry.viewport)
    let target = min(max(0, geometry.offset + step), maxOffset)
    return abs(target - geometry.offset) > 0.5 ? target : nil
  }
}
#endif

// MARK: - Presentation

public extension View {
  /// Presents `content` in the shared info popup.
  ///
  /// Prefer `expandsIntoInfoPopup` — it makes the clipped content itself the control,
  /// which is the whole point. Use this directly only when the trigger genuinely is
  /// somewhere else.
  func infoPopup<Content: View>(
    _ title: Text,
    subtitle: Text? = nil,
    confirmTitle: Text? = nil,
    isPresented: Binding<Bool>,
    onDismiss: (() -> Void)? = nil,
    header: AnyView? = nil,
    contentHasHeading: Bool = false,
    @ViewBuilder content: @escaping () -> Content
  ) -> some View {
    modifier(InfoPopupModifier(title: title, subtitle: subtitle, confirmTitle: confirmTitle,
                               isPresented: isPresented, onDismiss: onDismiss,
                               header: header, contentHasHeading: contentHasHeading, refreshKey: 0,
                               popupContent: content))
  }

  /// A piece of text the remote can stop on in a popup with `contentHasStops`: nothing is
  /// drawn, it only lets the popup scroll to it. Not taller than the panel. Nothing on the other platforms.
  @ViewBuilder
  func infoPopupStop() -> some View {
#if os(tvOS)
    focusable()
#else
    self
#endif
  }

  /// The same popup, for content that changes while it is up: `refreshKey` is what the
  /// content is drawn from (`InfoPopupModifier.refreshKey`).
  func infoPopup<Content: View, Key: Equatable>(
    _ title: Text,
    subtitle: Text? = nil,
    confirmTitle: Text? = nil,
    isPresented: Binding<Bool>,
    onDismiss: (() -> Void)? = nil,
    header: AnyView? = nil,
    menu: AnyView? = nil,
    links: [InfoPopupLink] = [],
    grouped: Bool = false,
    contentHasHeading: Bool = false,
    contentHasStops: Bool = false,
    refreshKey: Key,
    @ViewBuilder content: @escaping () -> Content
  ) -> some View {
    modifier(InfoPopupModifier(title: title, subtitle: subtitle, confirmTitle: confirmTitle,
                               isPresented: isPresented, onDismiss: onDismiss,
                               header: header, menu: menu, links: links, grouped: grouped,
                               contentHasHeading: contentHasHeading, contentHasStops: contentHasStops,
                               refreshKey: refreshKey,
                               popupContent: content))
  }

  /// Makes this view the control that opens its own expanded form.
  ///
  /// `isEnabled: false` leaves the view as plain, unfocusable content — for the case
  /// where nothing was clipped and there is nothing more to show. Focus bindings and
  /// accessibility belong on the call site, outside this modifier: it does not know
  /// which focus target it is.
  ///
  /// `chrome` says what the content is: `.card` for a container of facts (a column, a
  /// tile), `.text` for running prose that sits on artwork, such as the hero synopsis.
  func expandsIntoInfoPopup<Expanded: View>(
    title: Text,
    subtitle: Text? = nil,
    isEnabled: Bool = true,
    chrome: InfoPopupTriggerChrome = .card,
    openRequest: Int = 0,
    links: [InfoPopupLink] = [],
    grouped: Bool = false,
    @ViewBuilder expanded: @escaping () -> Expanded
  ) -> some View {
    modifier(InfoPopupTrigger(title: title, subtitle: subtitle, isEnabled: isEnabled,
                              chrome: chrome, openRequest: openRequest, links: links, grouped: grouped,
                              expanded: expanded))
  }
}

#if os(iOS) || os(visionOS)
/// The grouped grey behind a `grouped` popup's sheet and its bar.
private struct GroupedPopupBackground: ViewModifier {
  let isOn: Bool

  func body(content: Content) -> some View {
#if os(iOS)
    if isOn {
      content.containerBackground(Color(uiColor: .systemGroupedBackground), for: .navigation)
    } else {
      content
    }
#else
    // visionOS has no `.navigation` container background: the sheet keeps its glass.
    content
#endif
  }
}
#endif

private struct InfoPopupModifier<PopupContent: View, Key: Equatable>: ViewModifier {
  let title: Text
  let subtitle: Text?
  let confirmTitle: Text?
  @Binding var isPresented: Bool
  let onDismiss: (() -> Void)?
  /// Drawn in the title's place (`InfoPopupView.header`).
  let header: AnyView?
  /// The bar's «…» items (`InfoPopupView.menu`).
  var menu: AnyView? = nil
  /// The bar's arrow menu (`InfoPopupView.links`).
  var links: [InfoPopupLink] = []
  /// A grouped form's background (`InfoPopupView.grouped`).
  var grouped = false
  /// `InfoPopupView.contentHasHeading`.
  var contentHasHeading = false
  /// `InfoPopupView.contentHasStops`.
  var contentHasStops = false
  /// What the content is drawn from, when it changes while the popup is up (an episode's
  /// MyShows score and frames arrive late). The Mac's page-hosted panel holds a copy of
  /// the view; a new key hands it a fresh one. Sheets and covers read the content live.
  let refreshKey: Key
  @ViewBuilder let popupContent: () -> PopupContent

  /// What's New dims the Mac host; detail info stays undimmed but still outside-clickable.
  private var usesConfirmLayout: Bool { confirmTitle != nil }

  func body(content: Content) -> some View {
#if os(tvOS)
    // A cover, not a sheet: our own scrim + panel draw the popup, and a tvOS sheet frames
    // them in a second, larger platter of its own. Clear, or the cover lays an opaque
    // page behind them and it reads as a pushed screen rather than a popup.
    content
      .fullScreenCover(isPresented: $isPresented, onDismiss: onDismiss) {
        panel
          .presentationBackground(.clear)
      }
#elseif os(macOS)
    if let host {
      // Inside a page that hosts popups: the TV app's panel, not a sheet — click outside
      // closes it. What's New also dims and blocks the page so it cannot scroll behind.
      content
        .onChange(of: isPresented) { _, presented in
          if presented {
            host.present(AnyView(hostedPanel),
                         dimsBackground: usesConfirmLayout,
                         onClose: { isPresented = false })
          } else {
            host.dismiss()
            onDismiss?()
          }
        }
        .onChange(of: refreshKey) { _, _ in
          if isPresented { host.update(AnyView(hostedPanel)) }
        }
    } else {
      content
        .sheet(isPresented: $isPresented, onDismiss: onDismiss) {
          panel
            .frame(idealWidth: 520)
        }
    }
#else
    content
      .sheet(isPresented: $isPresented, onDismiss: onDismiss) {
        // What's New and film info: large / page at once — not a half-height drawer
        // (Sasha, 2026-11-21).
        panel
          .presentationDetents([.large])
          .presentationSizing(.page)
      }
#endif
  }

#if os(macOS)
  @Environment(\.infoPopupHost) private var host

  private var hostedPanel: some View {
    InfoPopupView(title: title, subtitle: subtitle, confirmTitle: confirmTitle,
                  onDismiss: { isPresented = false },
                  header: header,
                  menu: menu,
                  links: links,
                  grouped: grouped,
                  content: popupContent)
      .pageColorScheme()
  }
#endif

  /// In the window's appearance, not the presenter's: the hero forces itself dark.
  private var panel: some View {
    InfoPopupView(title: title, subtitle: subtitle, confirmTitle: confirmTitle,
                  header: header,
                  menu: menu,
                  links: links,
                  grouped: grouped,
                  contentHasHeading: contentHasHeading,
                  contentHasStops: contentHasStops,
                  content: popupContent)
      .pageColorScheme()
  }
}

#if canImport(UIKit)
/// The same popup, for a UIKit screen that has no SwiftUI view to hang `.infoPopup` on
/// (tvOS Settings runs on TVSettingKit). Over the full screen with a crossfade, as the
/// tvOS sheet draws it.
@MainActor
public enum InfoPopupPresenter {
  public static func controller<Content: View>(
    title: Text,
    subtitle: Text? = nil,
    confirmTitle: Text? = nil,
    onDismiss: (() -> Void)? = nil,
    @ViewBuilder content: @escaping () -> Content
  ) -> UIViewController {
    let controller = UIHostingController(rootView: AnyView(EmptyView()))
    controller.rootView = AnyView(
      InfoPopupView(title: title, subtitle: subtitle, confirmTitle: confirmTitle,
                    onDismiss: { [weak controller] in
                      controller?.presentingViewController?.dismiss(animated: true, completion: onDismiss)
                    },
                    content: content)
    )
    controller.view.backgroundColor = .clear
    controller.modalPresentationStyle = .overFullScreen
    controller.modalTransitionStyle = .crossDissolve
    return controller
  }
}
#endif

private struct InfoPopupTrigger<Expanded: View>: ViewModifier {
  let title: Text
  let subtitle: Text?
  let isEnabled: Bool
  let chrome: InfoPopupTriggerChrome
  /// Bumped by a control elsewhere that opens the same popup (the hero's logo).
  var openRequest: Int = 0
  /// `InfoPopupView.links`. The refresh key too: they can land while the popup is up.
  var links: [InfoPopupLink] = []
  /// `InfoPopupView.grouped`.
  var grouped = false
  @ViewBuilder let expanded: () -> Expanded

  @State private var isPresented = false

  func body(content: Content) -> some View {
    if isEnabled {
      trigger(content)
        .infoPopup(title, subtitle: subtitle, isPresented: $isPresented, links: links, grouped: grouped,
                   refreshKey: links) {
          expanded()
        }
        .onChange(of: openRequest) { _, _ in isPresented = true }
#if DEBUG
        // `-PIRATICOpenSynopsis YES`: the hero synopsis opens its popup, for screenshots.
        .task {
          guard chrome == .text, UserDefaults.standard.bool(forKey: "PIRATICOpenSynopsis") else { return }
          try? await Task.sleep(for: .seconds(2))
          isPresented = true
        }
#endif
    } else {
      content
    }
  }

  @ViewBuilder
  private func trigger(_ content: Content) -> some View {
    let button = Button {
      isPresented = true
    } label: {
      content
    }
    switch chrome {
    case .card:
      button.buttonStyle(InfoPopupTriggerStyle.buttonStyle)
    case .text:
      button.buttonStyle(InfoPopupTriggerStyle.textButtonStyle)
    }
  }
}

/// What the trigger looks like at rest.
public enum InfoPopupTriggerChrome: Sendable {
  /// A platter at rest and the card lift on focus — for containers.
  case card
  /// Nothing at rest; the platform's own treatment only while focused. On tvOS `.card`
  /// draws its platter whether or not the control is focused, so a synopsis wearing it
  /// looked focused next to the button that actually was (Sasha, on device, 2026-09-28).
  case text
}

/// `.card` on tvOS, `.plain` elsewhere — the same pairing Apple's own `DestinationVideo`
/// sample applies to every card in the app, and the one this project already settled on
/// after a hand-rolled focus style read as non-native.
#if os(iOS) || os(visionOS)
/// `navigationSubtitle` only when there is one: an empty subtitle still takes the line.
private struct OptionalNavigationSubtitle: ViewModifier {
  let subtitle: Text?

  func body(content: Content) -> some View {
#if os(visionOS)
    // visionOS has no navigation subtitle.
    content
#else
    if let subtitle {
      content.navigationSubtitle(subtitle)
    } else {
      content
    }
#endif
  }
}
#endif

public enum InfoPopupTriggerStyle {
  @MainActor
  public static var buttonStyle: some PrimitiveButtonStyle {
#if os(tvOS)
    .card
#else
    .plain
#endif
  }

  /// The stock borderless style on tvOS: no chrome at rest, the platform's own treatment
  /// on focus. The same choice the season tabs made (`SeasonsRailView`).
  @MainActor
  public static var textButtonStyle: some PrimitiveButtonStyle {
#if os(tvOS)
    .borderless
#else
    .plain
#endif
  }
}

#if DEBUG
#Preview("Info popup trigger") {
  VStack(alignment: .leading, spacing: 24) {
    Text("Select the paragraph, not an icon beside it.")
      .font(.headline)
    Text(String(repeating: "Синопсис, который не поместился целиком. ", count: 8))
      .lineLimit(3)
      .expandsIntoInfoPopup(title: Text("Synopsis")) {
        Text(String(repeating: "Синопсис, который не поместился целиком. ", count: 8))
          .font(InfoPopupMetrics.bodyFont)
          .foregroundStyle(Color.Piratic.subtitle)
      }
  }
  .padding(40)
  .frame(maxWidth: 820, alignment: .leading)
  // .preferredColorScheme(.dark)
}
#endif

#if os(macOS)
// MARK: - Page-hosted panel (macOS)

/// Where a page shows its info popups on a Mac: over the page, as the TV app does — a
/// panel in the window's background colour that belongs to the page, leaves the page
/// behind it live (it still scrolls) and closes on a click anywhere outside it or on
/// Escape. A system sheet blocked the whole window and only «Готово» closed it (Sasha,
/// 2026-10-30). Pages without a host keep the sheet.
@MainActor
@Observable
public final class InfoPopupHost {
  fileprivate var panel: AnyView?
  fileprivate var onClose: (() -> Void)?
  /// What's New dims the page; detail info leaves it live and undimmed.
  fileprivate var dimsBackground: Bool = false
  /// The panel's frame in the window, top-left origin, for the outside-click test.
  fileprivate var panelFrame: CGRect = .zero

  public init() {}

  fileprivate func present(
    _ view: AnyView,
    dimsBackground: Bool = false,
    onClose: @escaping () -> Void
  ) {
    self.onClose = onClose
    self.dimsBackground = dimsBackground
    panel = view
  }

  /// The shown panel, redrawn from newer content; its close and dimming stay as they are.
  fileprivate func update(_ view: AnyView) {
    guard panel != nil else { return }
    panel = view
  }

  fileprivate func dismiss() {
    guard panel != nil else { return }
    panel = nil
    dimsBackground = false
    let close = onClose
    onClose = nil
    close?()
  }
}

public extension EnvironmentValues {
  @Entry var infoPopupHost: InfoPopupHost? = nil
}

public extension View {
  /// Shows this page's info popups as the TV app's panel over it (see `InfoPopupHost`).
  func hostsInfoPopups() -> some View {
    modifier(InfoPopupHostOverlay())
  }
}

private struct InfoPopupHostOverlay: ViewModifier {
  @State private var host = InfoPopupHost()
  @State private var monitor: Any?

  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: InfoPopupMetrics.cornerRadius, style: .continuous)
  }

  func body(content: Content) -> some View {
    content
      .environment(\.infoPopupHost, host)
      .overlay {
        if let panel = host.panel {
          ZStack {
            if host.dimsBackground {
              // Absorb clicks and scroll so the page behind cannot move (Sasha, 2026-11-21).
              Color.black.opacity(InfoPopupMetrics.scrimOpacity)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { host.dismiss() }
            }
            hostedCard(panel)
          }
          .transition(.opacity.animation(.easeOut(duration: 0.2)))
        }
      }
      // A finger's tap outside the panel closes it too: touches never reach the monitor
      // below. The dimmed scrim already closes on its own tap gesture.
      .onWindowTouchTap(isActive: host.panel != nil && !host.dimsBackground) { [host] point in
        if !host.panelFrame.contains(point) { host.dismiss() }
      }
      .onChange(of: host.panel != nil) { _, shown in
        shown ? startMonitoring() : stopMonitoring()
      }
      .onDisappear {
        stopMonitoring()
        host.dismiss()
      }
  }

  /// Content-sized card centred in the window — What's New and detail info both hug
  /// their text; a lone bullet must not stretch to a full-height Reminders card.
  private func hostedCard(_ panel: AnyView) -> some View {
    panel
      .background(Color(nsColor: .windowBackgroundColor), in: shape)
      .clipShape(shape)
      .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
      // One layer, so it fades in and out as one object: the opacity transition reached
      // each layer apart, and the header's solid ground over the panel's own came in
      // nearly opaque while the rows under it were still see-through (Sasha 2026-12-20:
      // «окно как две отдельных сущности появляется … будто лаг»).
      .compositingGroup()
      .shadow(color: .black.opacity(0.3), radius: 30, y: 12)
      .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { host.panelFrame = $0 }
      .frame(maxWidth: 520)
      .padding(InfoPopupMetrics.padding * 2)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// A click outside the panel closes it and still goes where it was aimed; Escape closes
  /// it and goes nowhere. When the page is dimmed, scroll wheels *outside* the panel are
  /// swallowed so the page behind cannot move — events over the panel must reach the
  /// ScrollView (swallowing all wheels made What's New unscrollable; Sasha, 2026-11-26).
  private func startMonitoring() {
    stopMonitoring()
    let host = host
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]
    ) { event in
      // A sheet over the window (an episode frame opened from the panel) owns its clicks
      // and Escape: closing the panel under it closed both (Sasha, 2026-11-29).
      // So does the photo viewer, a window of its own over the panel (Sasha, 2026-12-26).
      if let window = event.window,
         window is GalleryWindow || window.sheetParent != nil || window.attachedSheet != nil {
        return event
      }
      let height = event.window?.contentView?.bounds.height ?? 0
      let point = CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)
      if event.type == .scrollWheel {
        if host.dimsBackground, !host.panelFrame.contains(point) { return nil }
        return event
      }
      if event.type == .keyDown {
        guard event.keyCode == 53 else { return event }
        host.dismiss()
        return nil
      }
      if !host.panelFrame.contains(point) { host.dismiss() }
      return event
    }
  }

  private func stopMonitoring() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}
#endif

#if os(iOS) || os(visionOS)
/// The full height an iPhone / iPad popup wants: its text plus its bars.
public struct InfoPopupContentHeightKey: PreferenceKey {
  public static let defaultValue: CGFloat = 0
  public static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = max(value, nextValue())
  }
}

/// A page sheet as tall as its popup's text, up to the page's own height (a short review
/// on iPad no longer opens a page of empty space, Sasha 2026-11-30). The system's sheet
/// on iPhone is the page one either way.
public struct FittedPageSizing: PresentationSizing {
  public var contentHeight: CGFloat

  public init(contentHeight: CGFloat) {
    self.contentHeight = contentHeight
  }

  public func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
    let page = PagePresentationSizing.page.proposedSize(for: root, context: context)
    guard contentHeight > 0, let pageHeight = page.height else { return page }
    return ProposedViewSize(width: page.width, height: min(contentHeight.rounded(.up), pageHeight))
  }
}
#endif

public extension EnvironmentValues {
  /// Closes the info popup around a view: a row of it that leads to a page closes it first.
  @Entry var closeInfoPopup = CloseInfoPopupAction()
  /// The sheet around the popup takes its height from `InfoPopupContentHeightKey`.
  @Entry var infoPopupReportsHeight = false
}

/// Called as a function, like `dismiss`.
public struct CloseInfoPopupAction {
  var action: () -> Void = {}

  public func callAsFunction() { action() }
}
