#if os(tvOS)
//
//  TVSearchPage.swift
//  PiraticUI
//
//  The tvOS search screen, the way UIKit ships it: a `UISearchContainerViewController`
//  presenting a `UISearchController` — the system keyboard, the dictation hint, the
//  suggestion row, the scope bar — over a results controller. The results controller is
//  the same `TVPageCollectionViewController` every other page uses, so a result is the
//  same poster at the same size as on Watch Now.
//
//  Everything on this screen is the system's except the results and what we *feed* it:
//  - suggestions: `searchSuggestions` of `UISearchSuggestionItem` with an icon — a clock
//    for a recent query, a magnifying glass for a suggestion (HIG: "provide popular and
//    context-specific search suggestions, including recent searches when available");
//  - scope: `scopeButtonTitles` on the search bar — the native segmented control;
//  - minimising: the results controller reports its collection through
//    `setContentScrollView(_:for:)` (the replacement for the deprecated
//    `searchControllerObservedScrollView`), so the keyboard scrolls away with results.
//  - the grid keyboard (Settings → General → Keyboard) stands on the left, the results
//    in whole columns beside it (`staysBesideGridKeyboard`). The scopes are then a pull-down
//    at the head of the filter row, as on iPhone: the scope bar came and went with the
//    third letter and moved the page under it. With «Grid keyboard always visible» off,
//    focus in the results hides the keyboard (`hidesGridKeyboardWhenUnfocused`, the one
//    private switch), the posters keep the full-screen size and the last column clips.
//  The stack itself is built by `TVSearchChrome` when the tab bar is created, so the
//  first paint is the field and keyboard; posters apply on the next run-loop turn.
//  Remembering recent queries is the app's job — the system keeps no search history.
//  Menu-back is the same `StagedMenuBack` path as every other `TVPage`: below the
//  top results row, Menu returns there; at that row it passes through to the field.
//

import PiraticMetadata
import SwiftUI
import UIKit

/// One entry in the suggestion row.
public struct TVSearchSuggestion: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    /// Something the user searched before — clock glyph.
    case recent
    /// A starter or a completion — magnifying glass.
    case suggested
  }

  public let text: String
  public let kind: Kind

  public init(_ text: String, kind: Kind) {
    self.text = text
    self.kind = kind
  }

  var systemImage: String {
    switch kind {
    case .recent: "clock.arrow.circlepath"
    case .suggested: "magnifyingglass"
    }
  }
}

public struct TVSearchPage: View {
  public let sections: [TVPageSection]
  public let status: TVPageStatus
  /// What the field shows. Set from outside for a jump into search ("more by this
  /// director"); typing reports back through `onTextChange`.
  public let text: String
  public let placeholder: String
  public let suggestions: [TVSearchSuggestion]
  /// Titles for the native scope bar; fewer than two hides it.
  public let scopes: [String]
  public let selectedScope: Int
  /// The scope pull-down's title beside the grid keyboard; nil is the scope's own name.
  public let scopeMenuTitle: String?
  /// The heading over the scopes in that pull-down.
  public let scopeMenuHeading: String?
  public let onTextChange: (String) -> Void
  public let onScopeChange: (Int) -> Void
  /// A query the user settled on (picked a suggestion) — worth remembering.
  public let onCommit: (String) -> Void
  public let onSelect: (TVPageSection, TVPageItem) -> Void
  /// A pull-down chip in the results (sort, filters): (chip id, option id).
  public let onChipOption: (String, String) -> Void
  /// A multi-select pull-down closed with a new selection: (chip id, option ids).
  public let onChipSelection: (String, Set<String>) -> Void
  public let onNearEnd: ((TVPageSection) -> Void)?
  public let contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])?
  public let onRetry: (() -> Void)?

  public init(sections: [TVPageSection],
              status: TVPageStatus = .content,
              text: String,
              placeholder: String,
              suggestions: [TVSearchSuggestion] = [],
              scopes: [String] = [],
              selectedScope: Int = 0,
              scopeMenuTitle: String? = nil,
              scopeMenuHeading: String? = nil,
              onTextChange: @escaping (String) -> Void,
              onScopeChange: @escaping (Int) -> Void = { _ in },
              onCommit: @escaping (String) -> Void = { _ in },
              onSelect: @escaping (TVPageSection, TVPageItem) -> Void,
              onChipOption: @escaping (String, String) -> Void = { _, _ in },
              onChipSelection: @escaping (String, Set<String>) -> Void = { _, _ in },
              onNearEnd: ((TVPageSection) -> Void)? = nil,
              contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])? = nil,
              onRetry: (() -> Void)? = nil) {
    self.sections = sections
    self.status = status
    self.text = text
    self.placeholder = placeholder
    self.suggestions = suggestions
    self.scopes = scopes
    self.selectedScope = selectedScope
    self.scopeMenuTitle = scopeMenuTitle
    self.scopeMenuHeading = scopeMenuHeading
    self.onTextChange = onTextChange
    self.onScopeChange = onScopeChange
    self.onCommit = onCommit
    self.onSelect = onSelect
    self.onChipOption = onChipOption
    self.onChipSelection = onChipSelection
    self.onNearEnd = onNearEnd
    self.contextMenuProvider = contextMenuProvider
    self.onRetry = onRetry
  }

  @State private var belowTop = false
  @StateObject private var bridge = TVPageMenuBackBridge()

  public var body: some View {
    TVSearchPageRepresentable(
      sections: sections,
      status: status,
      text: text,
      placeholder: placeholder,
      suggestions: suggestions,
      scopes: scopes,
      selectedScope: selectedScope,
      scopeMenuTitle: scopeMenuTitle,
      scopeMenuHeading: scopeMenuHeading,
      onTextChange: onTextChange,
      onScopeChange: onScopeChange,
      onCommit: onCommit,
      onSelect: onSelect,
      onChipOption: onChipOption,
      onChipSelection: onChipSelection,
      onNearEnd: onNearEnd,
      contextMenuProvider: contextMenuProvider,
      onRetry: onRetry,
      belowTop: $belowTop,
      bridge: bridge
    )
    .stagedMenuBack(enabled: true, belowTop: belowTop, bridge: bridge)
  }
}

private struct TVSearchPageRepresentable: UIViewControllerRepresentable {
  let sections: [TVPageSection]
  let status: TVPageStatus
  let text: String
  let placeholder: String
  let suggestions: [TVSearchSuggestion]
  let scopes: [String]
  let selectedScope: Int
  let scopeMenuTitle: String?
  let scopeMenuHeading: String?
  let onTextChange: (String) -> Void
  let onScopeChange: (Int) -> Void
  let onCommit: (String) -> Void
  let onSelect: (TVPageSection, TVPageItem) -> Void
  let onChipOption: (String, String) -> Void
  let onChipSelection: (String, Set<String>) -> Void
  let onNearEnd: ((TVPageSection) -> Void)?
  let contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])?
  let onRetry: (() -> Void)?
  @Binding var belowTop: Bool
  let bridge: TVPageMenuBackBridge
  @Environment(\.titleImageRoute) private var titleImageRoute

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIViewController(context: Context) -> UIViewController {
    let stack = TVSearchChrome.takePrepared()
    let results = stack.results
    results.accessibilityID = "piratic.page.search"
    results.claimsInitialFocus = false
    results.remembersFocus = false
    results.spansScreenWidth = true
    results.returnsToTopOnMenu = true
    bindMenuBack(results)
    let search = stack.search
    search.searchResultsUpdater = context.coordinator
    // Never take the search bar's delegate: the search controller drives its tvOS
    // keyboard through it. Ours left `_UISearchControllerTVKeyboardContainerView` with
    // user interaction off (UIFocusDebugger, 2026-09-23) — keyboard, suggestions and
    // scope unreachable, focus trapped in the results. Scope changes arrive through
    // `updateSearchResults(for:)` instead.
    search.searchBar.placeholder = placeholder
    search.searchBar.text = text
    context.coordinator.results = results
    context.coordinator.search = search
    context.coordinator.lastReported = text
    // First layout is the field, keyboard and filter chips. Posters wait one
    // run-loop turn so keyboard presentation is not behind a 60-cover grid.
    context.coordinator.mediaReady = false
    update(context.coordinator, animated: false)
    DispatchQueue.main.async { context.coordinator.commitMedia() }
    if DebugLaunch.layoutDebug {
      // Magenta: the search container's own view — where SwiftUI placed it.
      stack.container.view.backgroundColor = UIColor.systemPink.withAlphaComponent(0.12)
      stack.container.view.layer.borderColor = UIColor.systemPink.cgColor
      stack.container.view.layer.borderWidth = 4
    }
    return stack.host
  }

  func updateUIViewController(_ controller: UIViewController, context: Context) {
    let coordinator = context.coordinator
    guard let search = coordinator.search else { return }
    // Only an outside change is written into the field; echoing our own report back
    // would move the caret under the user mid-word.
    if text != coordinator.lastReported, search.searchBar.text != text {
      coordinator.lastReported = text
      search.searchBar.text = text
    }
    search.searchBar.placeholder = placeholder
    update(coordinator, animated: true)
    if let results = coordinator.results {
      bindMenuBack(results)
    }
    (controller as? TVSearchPageHostViewController)?.noteOnScreenIfNeeded()
    (controller as? TVSearchPageHostViewController)?.fadeSuggestionRowEnds()
  }

  private func bindMenuBack(_ results: TVPageCollectionViewController) {
    results.returnsToTopOnMenu = true
    results.titleImageRoute = titleImageRoute
    results.onBelowTopRowChange = { below in
      belowTop = below
    }
    bridge.controller = results
  }

  private func update(_ coordinator: Coordinator, animated: Bool) {
    coordinator.onTextChange = onTextChange
    coordinator.onScopeChange = onScopeChange
    coordinator.onCommit = onCommit
    coordinator.pendingSections = sections
    coordinator.scopes = scopes
    coordinator.selectedScope = selectedScope
    coordinator.scopeMenuTitle = scopeMenuTitle
    coordinator.scopeMenuHeading = scopeMenuHeading
    coordinator.pendingStatus = status
    guard let results = coordinator.results, let search = coordinator.search else { return }
    results.onSelect = onSelect
    results.onChipOption = { chip, option in
      guard chip == Coordinator.scopeChipID else { return onChipOption(chip, option) }
      if let index = Int(option) { onScopeChange(index) }
    }
    results.onGridKeyboardPaneChange = { [weak coordinator] in coordinator?.paneChanged() }
    results.onChipSelection = onChipSelection
    results.onNearEnd = onNearEnd
    results.contextMenuProvider = contextMenuProvider
    results.onRetry = onRetry
    coordinator.applySections()
    coordinator.applyScopes()

    if coordinator.shownSuggestions != suggestions {
      coordinator.shownSuggestions = suggestions
      search.searchSuggestions = suggestions.isEmpty ? nil : suggestions.map {
        UISearchSuggestionItem(localizedSuggestion: $0.text,
                               localizedDescription: $0.text,
                               iconImage: UIImage(systemName: $0.systemImage))
      }
    }
  }

  @MainActor
  public final class Coordinator: NSObject, UISearchResultsUpdating {
    var results: TVPageCollectionViewController?
    var search: UISearchController?
    var onTextChange: ((String) -> Void)?
    var onScopeChange: ((Int) -> Void)?
    var onCommit: ((String) -> Void)?
    var lastReported = ""
    var shownSuggestions: [TVSearchSuggestion] = []
    var pendingSections: [TVPageSection] = []
    var pendingStatus: TVPageStatus = .content
    var mediaReady = false

    var lastScope = 0
    var isUpdatingScopes = false

    var scopes: [String] = []
    var selectedScope = 0
    var scopeMenuTitle: String?
    var scopeMenuHeading: String?
    static let scopeChipID = "search.scope"

    func commitMedia() {
      guard !mediaReady else { return }
      mediaReady = true
      applySections()
    }

    func paneChanged() {
      applySections()
      applyScopes()
    }

    /// Never animated: results change on every keystroke, and a diff animation had the
    /// cards hopping about while the list settled — a rebuild is cheaper on an Apple TV.
    /// Until the keyboard has had a frame, only chips (filters) — not posters.
    func applySections() {
      guard let results else { return }
      var sections = mediaReady ? pendingSections : pendingSections.filter { $0.kind == .chip }
      if results.isBesideGridKeyboard, scopes.count > 1 {
        sections = Self.addingScopeChip(scopeChip, to: sections)
      }
      results.apply(sections: sections, status: mediaReady ? pendingStatus : .content, animated: false)
    }

    /// The scope bar, except beside the grid keyboard (`scopeChip`).
    func applyScopes() {
      guard let bar = search?.searchBar else { return }
      let titles = results?.isBesideGridKeyboard == true ? [] : scopes
      // Our own changes to the bar are not the viewer's pick.
      isUpdatingScopes = true
      defer { isUpdatingScopes = false }
      if bar.scopeButtonTitles ?? [] != titles {
        bar.scopeButtonTitles = titles.count > 1 ? titles : nil
        bar.showsScopeBar = titles.count > 1
        lastScope = bar.selectedScopeButtonIndex
      }
      if titles.indices.contains(selectedScope), bar.selectedScopeButtonIndex != selectedScope {
        bar.selectedScopeButtonIndex = selectedScope
        lastScope = selectedScope
      }
    }

    private var scopeChip: TVPageChip {
      let current = scopes.indices.contains(selectedScope) ? selectedScope : 0
      let options = scopes.indices.map { index in
        TVPageChip.MenuNode.option(.init(id: "\(index)", title: scopes[index]), isSelected: index == current)
      }
      return TVPageChip(id: Self.scopeChipID,
                        title: scopeMenuTitle ?? scopes[current],
                        menu: .init(nodes: [.section(title: scopeMenuHeading, children: options)]))
    }

    /// First in the filter row; a page without one gets the row for it.
    static func addingScopeChip(_ chip: TVPageChip, to sections: [TVPageSection]) -> [TVPageSection] {
      guard let first = sections.first, first.kind == .chip, first.title == nil else {
        return [.chips(id: "filters", title: nil, chips: [chip])] + sections
      }
      let chips = first.items.compactMap { item -> TVPageChip? in
        if case .chip(let chip) = item { chip } else { nil }
      }
      return [.chips(id: first.id, title: nil, chips: [chip] + chips)] + sections.dropFirst()
    }

    public func updateSearchResults(for searchController: UISearchController) {
      let scope = searchController.searchBar.selectedScopeButtonIndex
      if !isUpdatingScopes, scope != lastScope {
        lastScope = scope
        onScopeChange?(scope)
      }
      report(searchController.searchBar.text ?? "")
    }

    public func updateSearchResults(for searchController: UISearchController,
                                    selecting searchSuggestion: any UISearchSuggestion) {
      let text = searchSuggestion.localizedSuggestion ?? ""
      searchController.searchBar.text = text
      // The system clears the row on selection; let the next update rebuild it.
      shownSuggestions = []
      report(text)
      onCommit?(text)
    }

    private func report(_ text: String) {
      guard text != lastReported else { return }
      // Another query is another list: it starts at its top, not where the last one was left.
      results?.startOver()
      lastReported = text
      onTextChange?(text)
    }
  }
}
#endif
