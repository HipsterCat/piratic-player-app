#if os(tvOS)
//
//  TVPage.swift
//  PiraticUI
//
//  SwiftUI face of `TVPageCollectionViewController`: one representable per page
//  (Watch Now, Movies, Series, a person, a collection, Library's grid pane). The page's
//  sections are the only input; width, heights and focus come from UIKit inside.
//

import PiraticMetadata
import SwiftUI
import UIKit

public struct TVPage: View {
  public let sections: [TVPageSection]
  public let status: TVPageStatus
  /// Leading/trailing content inset. Defaults to the HIG 80 pt example; the
  /// collection reads live `safeAreaInsets` and only uses this while they are 0.
  public let sideInset: CGFloat
  public let onSelect: (TVPageSection, TVPageItem) -> Void
  /// A pull-down chip's option was picked: (chip id, option id). Search's filter row.
  public let onChipOption: (String, String) -> Void
  /// A multi-select pull-down closed with a new selection: (chip id, option ids).
  public let onChipSelection: (String, Set<String>) -> Void
  /// A row's title was pressed (`TVPageSection.opensWhole`).
  public let onTitleSelect: ((TVPageSection) -> Void)?
  public let onNearEnd: ((TVPageSection) -> Void)?
  /// The page's last few sections are coming on screen: a page with more to add adds it now,
  /// before the remote gets there.
  public let onNearBottom: (() -> Void)?
  public let contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])?
  /// The menu of a `.media` still, by its id.
  public let mediaMenuProvider: ((Int) -> [MediaCardContextEntry])?
  /// The menu of a `.tile`, by its id.
  public let tileMenuProvider: ((String) -> [MediaCardContextEntry])?
  /// The hero's Play (`TVPageSection.hero`). Its Details is `onSelect` with a `.feature`.
  public let onPlay: ((MediaCard) -> Void)?
  /// The hero's Bookmark menu for a title; nil hides the button.
  public let heroBookmarkEntries: ((MediaCard) -> [MediaCardContextEntry])?
  public let onRetry: (() -> Void)?
  public let prefersFirstPosterFocus: Bool
  /// Surfaces as `piratic.page.<name>` on the collection view for UI tests.
  public let accessibilityID: String?
  /// Menu below the top row returns there first; at the top it passes through
  /// (tab bar, NavigationStack pop, or Search's field). `nil`: only on a stack's root;
  /// a pushed page goes straight back. Search uses the same collection controller
  /// through `TVSearchPage`.
  public let returnsToTopOnMenu: Bool?
  /// While set, Menu below the top row does this instead of returning there: it cancels
  /// what a card is loading.
  public let onMenu: (() -> Void)?
  /// Menu at the top row, for a page that no tab bar or stack stands behind: in a full-screen
  /// cover the pass-through closes the cover.
  public let onMenuAtTop: (() -> Void)?
  /// What the page shows; a new value starts the page at its top
  /// (`TVPageCollectionViewController.contentIdentity`).
  public let contentID: String?
  /// SwiftUI views for `.hosted` sections, keyed by the hosted item's id.
  public let hosted: [String: AnyView]
  /// Changes when the parent rebuilds this page (new hosted roots). Stays put when
  /// only Menu-back state moves, so `updateUIViewController` can skip rewriting
  /// hosted cells on a focus-only pass.
  private let hostedStamp: UUID
  /// Off when something else on the page names the first focus — the title hero's Play.
  public let claimsInitialFocus: Bool
  /// Focus reached the last card and words follow it.
  public let onReachesLastFocusTarget: (() -> Void)?
  /// A new value moves focus, already in the page, to that section.
  public let focusRequest: TVPageFocusRequest?
  /// Light or dark for everything on the page, hosted views too, when its background is not
  /// the app's appearance (`PageBackdropStage.pageScheme`). Nil follows the appearance.
  public let pageScheme: ColorScheme?

  @State private var belowTop = false
  @StateObject private var bridge = TVPageMenuBackBridge()

  public init(sections: [TVPageSection],
              status: TVPageStatus = .content,
              sideInset: CGFloat = TVHIGGrid.sideInset,
              accessibilityID: String? = nil,
              onSelect: @escaping (TVPageSection, TVPageItem) -> Void,
              onChipOption: @escaping (String, String) -> Void = { _, _ in },
              onChipSelection: @escaping (String, Set<String>) -> Void = { _, _ in },
              onTitleSelect: ((TVPageSection) -> Void)? = nil,
              onNearEnd: ((TVPageSection) -> Void)? = nil,
              onNearBottom: (() -> Void)? = nil,
              contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])? = nil,
              mediaMenuProvider: ((Int) -> [MediaCardContextEntry])? = nil,
              tileMenuProvider: ((String) -> [MediaCardContextEntry])? = nil,
              onPlay: ((MediaCard) -> Void)? = nil,
              heroBookmarkEntries: ((MediaCard) -> [MediaCardContextEntry])? = nil,
              onRetry: (() -> Void)? = nil,
              prefersFirstPosterFocus: Bool = false,
              returnsToTopOnMenu: Bool? = nil,
              onMenu: (() -> Void)? = nil,
              onMenuAtTop: (() -> Void)? = nil,
              contentID: String? = nil,
              hosted: [String: AnyView] = [:],
              claimsInitialFocus: Bool = true,
              onReachesLastFocusTarget: (() -> Void)? = nil,
              focusRequest: TVPageFocusRequest? = nil,
              pageScheme: ColorScheme? = nil) {
    self.sections = sections
    self.status = status
    self.sideInset = sideInset
    self.accessibilityID = accessibilityID
    self.onSelect = onSelect
    self.onChipOption = onChipOption
    self.onChipSelection = onChipSelection
    self.onTitleSelect = onTitleSelect
    self.onNearEnd = onNearEnd
    self.onNearBottom = onNearBottom
    self.contextMenuProvider = contextMenuProvider
    self.mediaMenuProvider = mediaMenuProvider
    self.tileMenuProvider = tileMenuProvider
    self.onPlay = onPlay
    self.heroBookmarkEntries = heroBookmarkEntries
    self.onRetry = onRetry
    self.prefersFirstPosterFocus = prefersFirstPosterFocus
    self.returnsToTopOnMenu = returnsToTopOnMenu
    self.onMenu = onMenu
    self.onMenuAtTop = onMenuAtTop
    self.contentID = contentID
    self.hosted = hosted
    self.claimsInitialFocus = claimsInitialFocus
    self.onReachesLastFocusTarget = onReachesLastFocusTarget
    self.focusRequest = focusRequest
    self.pageScheme = pageScheme
    self.hostedStamp = UUID()
  }

  public var body: some View {
    // `.onExitCommand(perform: nil)` is the pass-through: at the top row the
    // system TabView moves focus to the tab bar, and a pushed page still pops.
    // Non-nil only while this page owns focus below the top row.
    TVPageRepresentable(
      sections: sections,
      status: status,
      sideInset: sideInset,
      accessibilityID: accessibilityID,
      onSelect: onSelect,
      onChipOption: onChipOption,
      onChipSelection: onChipSelection,
      onTitleSelect: onTitleSelect,
      onNearEnd: onNearEnd,
      onNearBottom: onNearBottom,
      contextMenuProvider: contextMenuProvider,
      mediaMenuProvider: mediaMenuProvider,
      tileMenuProvider: tileMenuProvider,
      onPlay: onPlay,
      heroBookmarkEntries: heroBookmarkEntries,
      onRetry: onRetry,
      prefersFirstPosterFocus: prefersFirstPosterFocus,
      returnsToTopOnMenu: returnsToTopOnMenu,
      onMenu: onMenu,
      contentID: contentID,
      hosted: hosted,
      hostedStamp: hostedStamp,
      claimsInitialFocus: claimsInitialFocus,
      onReachesLastFocusTarget: onReachesLastFocusTarget,
      focusRequest: focusRequest,
      pageScheme: pageScheme,
      belowTop: $belowTop,
      bridge: bridge
    )
    .stagedMenuBack(enabled: returnsToTopOnMenu ?? true, belowTop: belowTop, bridge: bridge, atTop: onMenuAtTop)
  }
}

/// «Put focus on this section»; the number tells one ask from the next.
public struct TVPageFocusRequest: Equatable, Sendable {
  let sectionID: String
  public let number: Int

  public init(sectionID: String, number: Int) {
    self.sectionID = sectionID
    self.number = number
  }
}

/// Holds the page controller so `.onExitCommand` can ask it to return to the
/// top row without making `TVPage` a representable itself. Search uses the
/// same bridge.
@MainActor
final class TVPageMenuBackBridge: ObservableObject {
  weak var controller: TVPageCollectionViewController?
}

extension View {
  /// Arms `.onExitCommand` only while focus is below the top row. `nil` is
  /// Apple's documented pass-through (tab bar, stack pop, search field), unless the page
  /// names what Menu does `atTop`.
  func stagedMenuBack(enabled: Bool, belowTop: Bool, bridge: TVPageMenuBackBridge,
                      atTop: (() -> Void)? = nil) -> some View {
    onExitCommand(perform: enabled && belowTop ? { [bridge] in
      _ = bridge.controller?.returnToTopRow()
    } : atTop)
  }
}

private struct TVPageRepresentable: UIViewControllerRepresentable {
  let sections: [TVPageSection]
  let status: TVPageStatus
  let sideInset: CGFloat
  let accessibilityID: String?
  let onSelect: (TVPageSection, TVPageItem) -> Void
  let onChipOption: (String, String) -> Void
  let onChipSelection: (String, Set<String>) -> Void
  let onTitleSelect: ((TVPageSection) -> Void)?
  let onNearEnd: ((TVPageSection) -> Void)?
  let onNearBottom: (() -> Void)?
  let contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])?
  let mediaMenuProvider: ((Int) -> [MediaCardContextEntry])?
  let tileMenuProvider: ((String) -> [MediaCardContextEntry])?
  let onPlay: ((MediaCard) -> Void)?
  let heroBookmarkEntries: ((MediaCard) -> [MediaCardContextEntry])?
  let onRetry: (() -> Void)?
  let prefersFirstPosterFocus: Bool
  let returnsToTopOnMenu: Bool?
  let onMenu: (() -> Void)?
  let contentID: String?
  let hosted: [String: AnyView]
  let hostedStamp: UUID
  let claimsInitialFocus: Bool
  let onReachesLastFocusTarget: (() -> Void)?
  let focusRequest: TVPageFocusRequest?
  let pageScheme: ColorScheme?
  @Binding var belowTop: Bool
  let bridge: TVPageMenuBackBridge
  @Environment(\.titleImageRoute) private var titleImageRoute
  @Environment(\.heroVideo) private var heroVideo
  @Environment(\.railVideo) private var railVideo
  @Environment(\.posterOpening) private var posterOpening

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIViewController(context: Context) -> TVPageCollectionViewController {
    let controller = TVPageCollectionViewController(sideInset: sideInset,
                                                    prefersFirstPosterFocus: prefersFirstPosterFocus)
    controller.claimsInitialFocus = claimsInitialFocus
    bind(controller)
    controller.apply(sections: sections, status: status, animated: false)
    controller.refreshHostedCells()
    context.coordinator.hostedStamp = hostedStamp
    bridge.controller = controller
    return controller
  }

  func updateUIViewController(_ controller: TVPageCollectionViewController, context: Context) {
    bind(controller)
    controller.apply(sections: sections, status: status, animated: true)
    // Rewriting every hosted root on a Menu-back / below-top pass rebuilds the
    // SwiftUI graphs under focus and thrashes the remote on Apple TV 4K 1st gen.
    if context.coordinator.hostedStamp != hostedStamp {
      controller.refreshHostedCells()
      context.coordinator.hostedStamp = hostedStamp
    }
    bridge.controller = controller
  }

  final class Coordinator {
    var hostedStamp: UUID?
  }

  private func bind(_ controller: TVPageCollectionViewController) {
    controller.pageStyle = UIUserInterfaceStyle(pageScheme)
    controller.accessibilityID = accessibilityID
    // The banner and the wide cells too: whatever was pressed names its page.
    controller.onSelect = { [onSelect] section, item in
      if let card = item.card { ShownCards.shared.note(card) }
      onSelect(section, item)
    }
    controller.onChipOption = onChipOption
    controller.onChipSelection = onChipSelection
    controller.onTitleSelect = onTitleSelect
    controller.onNearEnd = onNearEnd
    controller.onNearBottom = onNearBottom
    controller.contextMenuProvider = contextMenuProvider
    controller.mediaMenuProvider = mediaMenuProvider
    controller.tileMenuProvider = tileMenuProvider
    controller.titleImageRoute = titleImageRoute
    controller.heroVideo = heroVideo
    controller.railVideo = railVideo
    controller.posterOpening = posterOpening
    controller.onPlay = onPlay
    controller.heroBookmarkEntries = heroBookmarkEntries
    controller.onRetry = onRetry
    controller.returnsToTopOnMenu = returnsToTopOnMenu
    controller.onMenu = onMenu
    controller.contentIdentity = contentID
    controller.hostedContent = hosted
    controller.claimsInitialFocus = claimsInitialFocus
    controller.onReachesLastFocusTarget = onReachesLastFocusTarget
    controller.focusRequest = focusRequest
    controller.onBelowTopRowChange = { below in
      // Only publish when it changes — a no-op write still rebuilds the representable
      // and re-enters `NavigationStack`'s path sync in the same frame.
      guard belowTop != below else { return }
      belowTop = below
    }
  }
}
#endif
