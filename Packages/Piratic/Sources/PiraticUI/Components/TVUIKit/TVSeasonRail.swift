#if os(tvOS)
//
//  TVSeasonRail.swift
//  PiraticUI
//
//  A series' season tabs over one rail of every episode, as one UIKit controller, so
//  where the remote lands is decided by the engine's own hooks rather than by SwiftUI
//  focus state chasing it:
//
//  * **Down from the hero** passes the tabs and lands on the episode the hero's main
//    button stands for (`openingItemID`), whose art the rail has already parked on the
//    page margin — on opening. After that the rail stays where the remote left it, and
//    Down from the hero is the episode you left (Sasha, 2026-10-11).
//  * **Up from an episode** lands on the selected tab — never a neighbour that happens to
//    be nearer — and the rail does not move.
//  * **Left / Right on the tabs** selects as it goes, and the rail goes to that tab's
//    entry (`entryByTab`: the season's resume episode, or its first).
//  * **Down from the tabs** comes back to the episode you left, or to the new tab's entry.
//  * **Up from the tabs** leaves for the hero, whose action row takes it to its main
//    button (`defaultFocus` there).
//
//  The tabs are the system's list cell in a row, like the Library's sidebar rows: focus,
//  selection and their colours are the cell's own, not a button style of ours. The selected
//  tab says its season whole («2 сезон»), the rest are numbers, as on iPhone, iPad and Mac;
//  no word stands before them (Sasha, 2026-12-30). A long press on a tab is the season's menu.
//
//  One tab is not a choice: a single season, or a row with no seasons at all (the trailers),
//  wears the page rows' own header (`TVPageHeaderView`) — title, count, and the title a button
//  that opens the row whole and steps out of the lifted card's way (Sasha, 2026-12-26).
//
//  How: a focus guide over the tab row and one over the rail redirect a move into this
//  controller to the collection view that should take it, whose
//  `indexPathForPreferredFocusedView` names the item; `canFocusItemAt` keeps the remote
//  off the items it must not land on (every tab while focus is outside, every episode but
//  the entry while it is on the tabs).
//

import SwiftUI
import UIKit

/// One stop on the tab row: a season, or a run of seasons standing in one place.
public struct TVSeasonTab: Identifiable, Equatable {
  public let id: Int
  /// «4», or «4–7» for a run; dated soon chips: the leading counter («8»).
  public let label: String
  /// What the tab says while it is the selected one: «4 сезон». Nil keeps `label`.
  public let selectedLabel: String?
  /// Calendar for announced, lock for missing. Dated soon chips put it between counter and `detail`.
  public let symbol: String?
  /// Short premiere after the calendar on a soon chip («29 дек 2026»).
  public let detail: String?
  /// False for a season with nothing to watch: its label is secondary at rest.
  public let isAvailable: Bool
  public let accessibilityLabel: String

  public init(id: Int, label: String, selectedLabel: String? = nil, symbol: String?, detail: String? = nil,
              isAvailable: Bool, accessibilityLabel: String) {
    self.id = id
    self.label = label
    self.selectedLabel = selectedLabel
    self.symbol = symbol
    self.detail = detail
    self.isAvailable = isAvailable
    self.accessibilityLabel = accessibilityLabel
  }
}

public struct TVSeasonRail: UIViewControllerRepresentable {
  private let id: String
  private let title: String
  private let count: String?
  private let tabs: [TVSeasonTab]
  private let items: [TVUIKitMediaItem]
  private let tabOfItem: [Int: Int]
  private let entryByTab: [Int: Int]
  private let openingItemID: Int?
  private let contentInset: CGFloat
  private let columns: Int
  private let onSelect: (Int) -> Void
  private let onTitleSelect: (() -> Void)?
  private let onTabSelected: ((Int) -> Void)?
  /// A cell is about to appear — used to expand the hydrated season window (placeholders
  /// → real cards) without fetching every season on appear.
  private let onItemDisplayed: ((Int) -> Void)?
  private let contextMenuProvider: ((Int) -> [MediaCardContextEntry])?
  private let tabMenuProvider: ((Int) -> [MediaCardContextEntry])?

  /// - Parameters:
  ///   - id: names the title for UI tests (`piratic.rowTitle.<id>`).
  ///   - title: the whole line for one season; not drawn with tabs.
  ///   - count: beside `title`; not drawn with tabs.
  ///   - tabs: more than one draws the row; one or none draws `title` as a page row's header.
  ///   - items: every episode of every tab, in order, and the trailing cards.
  ///   - tabOfItem: item id → the tab it sits under. Items of the tabs that are not
  ///     selected stand back.
  ///   - entryByTab: tab id → the item the rail goes to when that tab is picked.
  ///   - openingItemID: where the rail sits and focus lands coming down from the hero,
  ///     until the remote has been in the rail. Nil without tabs: focus lands on the nearest
  ///     card, as in any row of the page.
  ///   - onTitleSelect: the title of a row without tabs was pressed; nil leaves it plain text.
  ///   - onTabSelected: a tab became the selected one, by the remote or by an episode.
  ///   - onItemDisplayed: `willDisplay` for each item — hydrate the next/previous season.
  ///   - tabMenuProvider: a tab's long-press menu, by tab id; empty for none.
  public init(id: String,
              title: String,
              count: String? = nil,
              tabs: [TVSeasonTab] = [],
              items: [TVUIKitMediaItem],
              tabOfItem: [Int: Int] = [:],
              entryByTab: [Int: Int] = [:],
              openingItemID: Int? = nil,
              contentInset: CGFloat,
              columns: Int,
              onSelect: @escaping (Int) -> Void,
              onTitleSelect: (() -> Void)? = nil,
              onTabSelected: ((Int) -> Void)? = nil,
              onItemDisplayed: ((Int) -> Void)? = nil,
              contextMenuProvider: ((Int) -> [MediaCardContextEntry])? = nil,
              tabMenuProvider: ((Int) -> [MediaCardContextEntry])? = nil) {
    self.tabMenuProvider = tabMenuProvider
    self.id = id
    self.title = title
    self.count = count
    self.tabs = tabs
    self.items = items
    self.tabOfItem = tabOfItem
    self.entryByTab = entryByTab
    self.openingItemID = openingItemID
    self.contentInset = contentInset
    self.columns = columns
    self.onSelect = onSelect
    self.onTitleSelect = onTitleSelect
    self.onTabSelected = onTabSelected
    self.onItemDisplayed = onItemDisplayed
    self.contextMenuProvider = contextMenuProvider
  }

  public func makeUIViewController(context: Context) -> TVSeasonRailController {
    let controller = TVSeasonRailController(contentInset: contentInset, columns: columns)
    update(controller)
    return controller
  }

  public func updateUIViewController(_ controller: TVSeasonRailController, context: Context) {
    update(controller)
  }

  private func update(_ controller: TVSeasonRailController) {
    controller.apply(id: id,
                     title: title,
                     count: count,
                     tabs: tabs,
                     items: items,
                     tabOfItem: tabOfItem,
                     entryByTab: entryByTab,
                     openingItemID: openingItemID,
                     onSelect: onSelect,
                     onTitleSelect: onTitleSelect,
                     onTabSelected: onTabSelected,
                     onItemDisplayed: onItemDisplayed,
                     contextMenuProvider: contextMenuProvider,
                     tabMenuProvider: tabMenuProvider)
  }

  public func sizeThatFits(_ proposal: ProposedViewSize,
                           uiViewController: TVSeasonRailController,
                           context: Context) -> CGSize? {
    guard let width = proposal.width, width > 1 else { return nil }
    let rail = items.isEmpty ? 0 : TVPageLayout.stillRailHeight(columns: columns, caption: .always,
                                                                containerWidth: width,
                                                                sideInset: contentInset)
    return CGSize(width: width,
                  height: TVSeasonRailController.tabRowHeight() + TVSeasonRailController.tabsToRail + rail)
  }
}

// MARK: - Controller

@MainActor
public final class TVSeasonRailController: UIViewController {

  /// The rail also reserves room for its own focus lift.
  public static let tabsToRail: CGFloat = 8
  /// Headline text plus this above and below is a tab's height — and the row's.
  static let tabVerticalPadding: CGFloat = 10
  /// Each side of a tab's text. A tab is never narrower than tall, so one digit is a circle.
  static let tabHorizontalPadding: CGFloat = 20
  static func tabFont(compatibleWith traits: UITraitCollection? = nil) -> UIFont {
    let base = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits)
    let descriptor = base.fontDescriptor.addingAttributes([
      .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]
    ])
    return UIFont(descriptor: descriptor, size: 0)
  }

  public static func tabRowHeight(compatibleWith traits: UITraitCollection? = nil) -> CGFloat {
    (tabFont(compatibleWith: traits).lineHeight + tabVerticalPadding * 2).rounded(.up)
  }

  private enum Zone: String { case outside, tabs, rail }

  private let contentInset: CGFloat
  private let columns: Int
  private let rail: TVUIKitMediaItemRailController

  private var rowID = ""
  private var rowTitle = ""
  private var rowCount: String?
  private var tabs: [TVSeasonTab] = []
  private var items: [TVUIKitMediaItem] = []
  private var tabOfItem: [Int: Int] = [:]
  private var entryByTab: [Int: Int] = [:]
  private var openingItemID: Int?
  private var onTabSelected: ((Int) -> Void)?
  private var onTitleSelect: (() -> Void)?
  private var tabMenuProvider: ((Int) -> [MediaCardContextEntry])?

  private var selectedTabID: Int?
  /// The tab the row is laid out for: the selected one is wider by its word.
  private var laidOutTabID: Int?
  /// The tab whose menu is up. The menu takes the focus out of here, and the tabs take none
  /// from outside: without this one the closing menu had no tab to give the focus back to,
  /// and it went to the hero's Play, the page to its top (tvOS 27.3 simulator, 2026-12-30).
  private var menuTabID: Int?
  private var zone: Zone = .outside
  /// Until focus has been in here, the rail follows `openingItemID` as data arrives;
  /// after, it stays where the remote left it until the page is opened again.
  private var hasHadFocus = false

  /// A tab row only when there is a choice.
  private var showsTabs: Bool { tabs.count > 1 }
  /// No seasons and nothing Play stands for: the remote comes in on the nearest card.
  private var entersAnywhere: Bool { !showsTabs && openingItemID == nil }

  /// The line of a row without tabs, the page rows' own.
  private let header = TVPageHeaderView()
  /// The title was pressed: its page is over this one, and Menu comes back to it. It stays
  /// focusable meanwhile, so UIKit can restore it.
  private var returnsToTitle = false

  private lazy var tabsView: UICollectionView = {
    let layout = UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
      self?.tabSection(index, environment: environment)
    }, configuration: {
      let configuration = UICollectionViewCompositionalLayoutConfiguration()
      configuration.scrollDirection = .horizontal
      configuration.contentInsetsReference = .none
      return configuration
    }())
    let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
    view.backgroundColor = .clear
    view.clipsToBounds = false
    view.contentInsetAdjustmentBehavior = .never
    // By identity, from `indexPathForPreferredFocusedView`: the selected tab.
    view.remembersLastFocusedIndexPath = false
    view.showsHorizontalScrollIndicator = false
    view.dataSource = self
    view.delegate = self
    view.register(TVSeasonTabCell.self, forCellWithReuseIdentifier: TVSeasonTabCell.reuseID)
    return view
  }()

  /// Over the tab row, full width. From outside it sends focus down past the tabs to the
  /// rail's entry; from the rail, up to the selected tab.
  private let tabsGuide = UIFocusGuide()
  /// Over the rail, full width, while focus is on the tabs: Down goes to the rail's entry,
  /// not to whichever episode is under the tab.
  private let railGuide = UIFocusGuide()

  init(contentInset: CGFloat, columns: Int) {
    self.contentInset = contentInset
    self.columns = columns
    // Same as Home Continue Watching: runtime / progress only while focused. The season
    // rail was painting «1ч» / «52м» at rest (Sasha, 2026-11-14).
    let rail = TVUIKitMediaItemRailController(contentInset: contentInset, columns: columns,
                                             caption: .always, overlayOnFocus: true)
    rail.reportsSeasonScroll = true
    self.rail = rail
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  public override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    view.clipsToBounds = false
    view.insetsLayoutMarginsFromSafeArea = false

    tabsView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(tabsView)

    addChild(rail)
    rail.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(rail.view)
    rail.didMove(toParent: self)
    rail.canFocusItem = { [weak self] id in self?.canFocusRailItem(id) ?? true }

    // Over the rail: the title steps up over a lifted card, never under it.
    header.translatesAutoresizingMaskIntoConstraints = false
    header.onTitleSelect = { [weak self] in
      guard let self else { return }
      self.returnsToTitle = true
      self.onTitleSelect?()
    }
    view.addSubview(header)
    configureHeader()

    view.addLayoutGuide(tabsGuide)
    view.addLayoutGuide(railGuide)

    NSLayoutConstraint.activate([
      tabsView.topAnchor.constraint(equalTo: view.topAnchor),
      tabsView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tabsView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tabsView.heightAnchor.constraint(equalToConstant: Self.tabRowHeight(compatibleWith: traitCollection)),

      header.topAnchor.constraint(equalTo: tabsView.topAnchor),
      header.bottomAnchor.constraint(equalTo: tabsView.bottomAnchor),
      header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: contentInset),
      header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -contentInset),

      rail.view.topAnchor.constraint(equalTo: tabsView.bottomAnchor, constant: Self.tabsToRail),
      rail.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      rail.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      rail.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      tabsGuide.topAnchor.constraint(equalTo: tabsView.topAnchor),
      tabsGuide.bottomAnchor.constraint(equalTo: tabsView.bottomAnchor),
      tabsGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tabsGuide.trailingAnchor.constraint(equalTo: view.trailingAnchor),

      railGuide.topAnchor.constraint(equalTo: rail.view.topAnchor),
      railGuide.bottomAnchor.constraint(equalTo: rail.view.bottomAnchor),
      railGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      railGuide.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    ])
    updateGuides()
  }

  public override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // The first pass is the first time the rail has a width to align in — and the tabs have
    // cells to select: the first `apply` comes before the view loads, and on tvOS 26.5 no
    // second one followed, so no tab was selected (2026-10-11).
    paintSelectedTab()
    if !hasHadFocus, let openingItemID {
      rail.align(to: alignmentTarget(for: openingItemID), animated: false)
    }
  }

  func apply(id: String = "",
             title: String,
             count: String? = nil,
             tabs: [TVSeasonTab],
             items: [TVUIKitMediaItem],
             tabOfItem: [Int: Int],
             entryByTab: [Int: Int],
             openingItemID: Int?,
             onSelect: @escaping (Int) -> Void,
             onTitleSelect: (() -> Void)? = nil,
             onTabSelected: ((Int) -> Void)?,
             onItemDisplayed: ((Int) -> Void)? = nil,
             contextMenuProvider: ((Int) -> [MediaCardContextEntry])?,
             tabMenuProvider: ((Int) -> [MediaCardContextEntry])? = nil) {
    self.tabMenuProvider = tabMenuProvider
    let tabsChanged = self.tabs != tabs || rowTitle != title
    let openingMoved = self.openingItemID != openingItemID
    let itemsChanged = self.items != items
    let headerChanged = tabsChanged || rowCount != count || rowID != id
      || (self.onTitleSelect == nil) != (onTitleSelect == nil)
    rowID = id
    rowTitle = title
    rowCount = count
    self.onTitleSelect = onTitleSelect
    self.tabs = tabs
    self.items = items
    self.tabOfItem = tabOfItem
    self.entryByTab = entryByTab
    self.openingItemID = openingItemID
    self.onTabSelected = onTabSelected

    rail.configure(items: items,
                   onSelect: onSelect,
                   onFocusedItem: { [weak self] id in self?.railFocused(id) },
                   onNearEnd: onItemDisplayed,
                   contextMenuProvider: contextMenuProvider)

    if tabsChanged {
      laidOutTabID = nil
      tabsView.collectionViewLayout.invalidateLayout()
      tabsView.reloadData()
    }
    if headerChanged, isViewLoaded {
      configureHeader()
      updateGuides()
    }
    // Data lands after the page opens (TMDB schedules, the awaited episode): until the
    // remote has been here, the rail keeps standing where the hero's button points. After
    // that it is the user's, coming back from the player included.
    if !hasHadFocus, itemsChanged || openingMoved || tabsChanged {
      parkOnOpening(animated: false)
    } else if tabsChanged {
      applyTabSelection()
    }
  }

  private func configureHeader() {
    tabsView.isHidden = !showsTabs
    header.isHidden = showsTabs
    header.configure(id: rowID, title: rowTitle, count: rowCount,
                     opensWhole: !showsTabs && onTitleSelect != nil)
  }

  // MARK: - Where things stand

  /// On the episode the hero's main button stands for: the rail aligned on it, its tab
  /// selected, and the entry for the first move down.
  private func parkOnOpening(animated: Bool) {
    guard let opening = openingItemID ?? items.first?.id else { return }
    rail.preferredItemID = opening
    selectedTabID = tabOfItem[opening] ?? tabs.first?.id
    applyTabSelection()
    if isViewLoaded {
      rail.align(to: alignmentTarget(for: opening), animated: animated)
    }
  }

  private var selectedTabIndex: Int? {
    selectedTabID.flatMap { id in tabs.firstIndex { $0.id == id } }
  }

  /// Paints the selected tab.
  private func applyTabSelection() {
    guard isViewLoaded else { return }
    paintSelectedTab()
  }

  private func paintSelectedTab() {
    guard isViewLoaded, showsTabs else { return }
    guard let index = selectedTabIndex else { return }
    let path = IndexPath(item: index, section: 0)
    guard tabsView.numberOfSections > 0, tabsView.numberOfItems(inSection: 0) > index else { return }
    // The word moves to the new tab: it grows, the old one shrinks, the rest step aside.
    if laidOutTabID != selectedTabID {
      let animated = laidOutTabID != nil && hasHadFocus && view.window != nil
      laidOutTabID = selectedTabID
      tabsView.collectionViewLayout.invalidateLayout()
      if animated {
        tabsView.performBatchUpdates(nil)
      } else {
        tabsView.layoutIfNeeded()
      }
    }
    // Center the selected pill — otherwise a 12+ season strip leaves the active
    // tab off-screen with empty-looking space to the right (Sasha, 2026-11-14).
    if tabsView.indexPathsForSelectedItems?.first != path {
      tabsView.selectItem(at: path, animated: hasHadFocus,
                          scrollPosition: .centeredHorizontally)
    } else {
      tabsView.scrollToItem(at: path, at: .centeredHorizontally, animated: hasHadFocus)
    }
  }

  /// The engine stood on an episode: its tab is the selected one (the rail does not
  /// move — the engine has already framed it), and it is where Down from the tabs returns.
  private func railFocused(_ id: Int) {
    // Until the remote has been here, the entry stays the episode Play stands for.
    // A focus update that only passes through must not replace it.
    if hasHadFocus || entersAnywhere {
      rail.preferredItemID = id
    }
    guard let tab = tabOfItem[id], tab != selectedTabID else { return }
    selectedTabID = tab
    applyTabSelection()
    onTabSelected?(tab)
  }

  /// The remote moved onto another tab: select it and take the rail to its entry.
  private func tabFocused(at index: Int) {
    guard tabs.indices.contains(index) else { return }
    let tab = tabs[index]
    guard tab.id != selectedTabID else { return }
    selectedTabID = tab.id
    applyTabSelection()
    let entry = entryByTab[tab.id] ?? items.first { tabOfItem[$0.id] == tab.id }?.id
    FocusLog.seasonTab(tab.label, entryItem: entry, animated: true)
    if let entry {
      rail.preferredItemID = entry
      rail.align(to: alignmentTarget(for: entry), animated: true)
    }
    onTabSelected?(tab.id)
  }

  /// What goes to the page margin when the rail stands on `id`: the season's card when
  /// `id` is the first episode after it, so the season is seen to start there; else `id`.
  /// Focus still lands on the episode; the card is a stop only when moved onto.
  private func alignmentTarget(for id: Int) -> Int {
    guard let index = items.firstIndex(where: { $0.id == id }), index > 0 else { return id }
    let before = items[index - 1]
    guard before.seasonCard != nil, tabOfItem[before.id] == tabOfItem[id] else { return id }
    return before.id
  }

  // MARK: - Focus

  private func canFocusRailItem(_ id: Int) -> Bool {
    zone == .rail || (zone == .outside && entersAnywhere) || id == rail.preferredItemID
  }

  private func canFocusTab(at index: Int) -> Bool {
    switch zone {
    case .tabs: return true
    case .rail: return index == selectedTabIndex
    case .outside: return menuTabID != nil && tabs.indices.contains(index) && tabs[index].id == menuTabID
    }
  }

  private func updateGuides() {
    switch zone {
    case .outside:
      tabsGuide.isEnabled = !entersAnywhere
      tabsGuide.preferredFocusEnvironments = [rail.focusTarget]
      railGuide.isEnabled = false
    case .rail:
      tabsGuide.isEnabled = showsTabs
      tabsGuide.preferredFocusEnvironments = [tabsView]
      railGuide.isEnabled = false
    case .tabs:
      tabsGuide.isEnabled = false
      railGuide.isEnabled = true
      railGuide.preferredFocusEnvironments = [rail.focusTarget]
    }
    // Down from the title is `railGuide`'s, as from a tab: back to the card it was left from.
    header.updateFocusGuides(cardsFocused: !showsTabs && zone == .rail,
                             headerFocused: !showsTabs && zone == .tabs,
                             returningToTitle: returnsToTitle, returnCard: nil)
  }

  /// Back from the page the title opened: the title, not the card under it.
  public override var preferredFocusEnvironments: [UIFocusEnvironment] {
    if returnsToTitle, !showsTabs, let title = header.focusableTitle { return [title] }
    return super.preferredFocusEnvironments
  }

  public override func didUpdateFocus(in context: UIFocusUpdateContext,
                                      with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    let next = context.nextFocusedItem
    let newZone: Zone
    if Self.environment(next, isInside: tabsView, header) {
      newZone = .tabs
    } else if Self.environment(next, isInside: rail.view) {
      newZone = .rail
    } else {
      newZone = .outside
    }
    if !showsTabs {
      let cell = newZone == .rail ? context.nextFocusedView as? TVUIKitMediaItemCell : nil
      let header = header
      coordinator.addCoordinatedAnimations {
        let target = cell.map { TVShelfTitle.transform(title: header.titles, span: header.titleSpan, cell: $0) }
        TVShelfTitle.move(header.titles, to: target ?? .identity)
      }
    }
    // Focus moved by the remote, or it is back here: the title's page is behind it.
    let leftTitle = returnsToTitle && (newZone != .outside || !context.focusHeading.isEmpty)
    if leftTitle { returnsToTitle = false }
    // The focus is back from the tab's menu, or the remote went on elsewhere.
    if newZone != .outside || !context.focusHeading.isEmpty { menuTabID = nil }
    guard newZone != zone else {
      if leftTitle { updateGuides() }
      return
    }
    zone = newZone
    // The engine's first search can pass through a cell on the way to the hero.
    // That is not the remote: it must not freeze the rail on that cell, or Down
    // from Play lands on whatever was nearest (S1E1) instead of the episode Play
    // stands for. A real entry has a heading and something focused before it.
    // The collection's focus callback runs first and still sees `hasHadFocus` false,
    // so it does not adopt that passing cell as the entry.
    if newZone != .outside,
       !context.focusHeading.isEmpty,
       context.previouslyFocusedItem != nil {
      hasHadFocus = true
    }
    FocusLog.enteredSection("season-rail:\(newZone.rawValue)")
    updateGuides()
  }


  /// Walks the focus-environment chain: SwiftUI's items are not always views.
  private static func environment(_ item: UIFocusEnvironment?, isInside containers: UIView...) -> Bool {
    var current = item
    while let environment = current {
      if let view = environment as? UIView { return containers.contains { view.isDescendant(of: $0) } }
      current = environment.parentFocusEnvironment
    }
    return false
  }
}

// MARK: - Tab row

extension TVSeasonRailController: UICollectionViewDataSource, UICollectionViewDelegate {

  /// Widths come from the text, so a tab is its label plus padding and never narrower than
  /// tall. The selected one is measured with its word.
  private func tabSection(_ index: Int, environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection? {
    let traits = environment.traitCollection
    let font = Self.tabFont(compatibleWith: traits)
    let height = Self.tabRowHeight(compatibleWith: traits)
    var frames: [CGRect] = []
    var x: CGFloat = 0
    if showsTabs {
      for tab in tabs {
        let text = TVSeasonTabCell.text(for: tab, isSelected: tab.id == selectedTabID, font: font)
          .size().width.rounded(.up)
        let width = max(text + Self.tabHorizontalPadding * 2, height)
        frames.append(CGRect(x: x, y: 0, width: width, height: height))
        x += width
      }
    }
    let group = NSCollectionLayoutGroup.custom(
      layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(max(x, 1)),
                                         heightDimension: .absolute(height))
    ) { _ in frames.map { NSCollectionLayoutGroupCustomItem(frame: $0) } }
    let section = NSCollectionLayoutSection(group: group)
    section.contentInsets = NSDirectionalEdgeInsets(top: 0,
                                                    leading: contentInset,
                                                    bottom: 0,
                                                    trailing: contentInset)
    return section
  }

  public func numberOfSections(in collectionView: UICollectionView) -> Int { 1 }

  public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
    showsTabs ? tabs.count : 0
  }

  public func collectionView(_ collectionView: UICollectionView,
                             cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
    let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TVSeasonTabCell.reuseID,
                                                  for: indexPath) as! TVSeasonTabCell
    cell.configure(tabs[indexPath.item], font: Self.tabFont(compatibleWith: traitCollection))
    return cell
  }

  public func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool {
    canFocusTab(at: indexPath.item)
  }

  public func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
    selectedTabIndex.map { IndexPath(item: $0, section: 0) }
  }

  public func collectionView(_ collectionView: UICollectionView,
                             didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                             with coordinator: UIFocusAnimationCoordinator) {
    guard let path = context.nextFocusedIndexPath else { return }
    tabFocused(at: path.item)
  }

  /// Select on a tab is the same as standing on it: the rail is already there.
  public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    tabFocused(at: indexPath.item)
  }

  // Selection is ours — it follows focus, and a deselect would leave no tab selected.
  public func collectionView(_ collectionView: UICollectionView, shouldDeselectItemAt indexPath: IndexPath) -> Bool {
    false
  }

  // A long press on a tab is its season's menu, the season card's own (Sasha, 2026-12-30).
  // On tvOS only the plural `…ForItemsAt indexPaths:` variant exists.
  public func collectionView(_ collectionView: UICollectionView,
                             contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                             point: CGPoint) -> UIContextMenuConfiguration? {
    guard let indexPath = indexPaths.first, tabs.indices.contains(indexPath.item),
          let entries = tabMenuProvider?(tabs[indexPath.item].id), !entries.isEmpty
    else { return nil }
    menuTabID = tabs[indexPath.item].id
    return TVUIKitContextMenuBuilder.configuration(identifier: indexPath as NSIndexPath, entries: entries)
  }

  public func collectionView(_ collectionView: UICollectionView,
                             willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
                             animator: (any UIContextMenuInteractionAnimating)?) {
    TVContextMenuHandoff.menuWillEnd(animator: animator, in: collectionView)
  }
}

// MARK: - Cells

/// A season tab: the system list cell — its focused and selected looks are the cell's own,
/// as on the Library's sidebar rows — shaped as a pill. Selected, it says its season whole
/// («2 сезон»). A season with nothing to watch is secondary at rest.
final class TVSeasonTabCell: UICollectionViewListCell {
  static let reuseID = "TVSeasonTabCell"
  private var tab: TVSeasonTab?
  private var font = UIFont.preferredFont(forTextStyle: .headline)
  private var showsSelectedText: Bool?
  private let label = UILabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    label.adjustsFontForContentSizeCategory = true
    label.textAlignment = .center
    label.isUserInteractionEnabled = false
    label.isAccessibilityElement = false
    label.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The label with its glyph as a character of the text, not a separate image view.
  /// Dated soon: «8 📅 29 дек 2026» — counter, calendar, short date (Sasha, 2026-11-14).
  static func text(for tab: TVSeasonTab, isSelected: Bool = false, font: UIFont) -> NSAttributedString {
    let text = NSMutableAttributedString(string: isSelected ? tab.selectedLabel ?? tab.label : tab.label,
                                         attributes: [.font: font])
    if let symbol = tab.symbol,
       let image = UIImage(systemName: symbol,
                           withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote)) {
      text.append(NSAttributedString(string: " ", attributes: [.font: font]))
      text.append(NSAttributedString(attachment: NSTextAttachment(image: image.withRenderingMode(.alwaysTemplate))))
    }
    if let detail = tab.detail, !detail.isEmpty {
      text.append(NSAttributedString(string: " \(detail)", attributes: [.font: font]))
    }
    return text
  }

  func configure(_ tab: TVSeasonTab, font: UIFont) {
    self.tab = tab
    self.font = font
    label.font = font
    showsSelectedText = nil
    accessibilityIdentifier = "piratic.season.tab.\(tab.label)"
    accessibilityLabel = tab.accessibilityLabel
    setNeedsUpdateConfiguration()
  }

  override func updateConfiguration(using state: UICellConfigurationState) {
    guard let tab else { return }
    // Keep one label throughout selection and focus changes. Replacing a list
    // content configuration also replaces or reconfigures its label during the
    // system’s focus animation.
    let content = UIListContentConfiguration.cell().updated(for: state)
    if showsSelectedText != state.isSelected {
      showsSelectedText = state.isSelected
      label.attributedText = Self.text(for: tab, isSelected: state.isSelected, font: font)
    }
    label.textColor = tab.isAvailable || state.isFocused || state.isSelected
      ? content.textProperties.resolvedColor() : .secondaryLabel

    var background = UIBackgroundConfiguration.listCell().updated(for: state)
    background.cornerRadius = bounds.height / 2
    backgroundConfiguration = background
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    if var background = backgroundConfiguration, background.cornerRadius != bounds.height / 2 {
      background.cornerRadius = bounds.height / 2
      backgroundConfiguration = background
    }
  }
}
#endif
