//
//  SectionList.swift
//  Piratic
//
//  Settings › Sidebar / Tabs: one page's shelves, which are shown and in what order. Each
//  platform edits it its own system's way (Sasha, 2026-12-23): the Mac a table with «+»
//  and «−» under it, as System Settings › Login Items; iPhone and iPad a list with the
//  delete and drag controls; Apple TV the page of `TVSettingsCatalog.orderedListPage`.
//

import SwiftUI
import KinoPubBackend

/// The order of a list some rows of which are hidden.
enum SectionOrder {
  /// `all` with the ids of `shown` put, in their new order, into the places they held.
  static func merged(_ all: [String], shown: [String]) -> [String] {
    let moved = Set(shown)
    var next = shown.makeIterator()
    return all.map { moved.contains($0) ? next.next() ?? $0 : $0 }
  }
}

#if !os(tvOS)

/// An ordered list of things a page shows: the tabs, kino.pub's shelves of a page, or the
/// other services' (`ServiceListStore`).
enum SectionList: Hashable {
  case tabs, home, movies, series
  case service(ServiceListStore.Page)

  struct Item: Identifiable, Hashable {
    let id: String
    let title: String
    var source: String?
    /// Home is always a tab, and the last tab left stays.
    var canRemove = true
  }

  /// The pages' lists on offer: kino.pub's own while it is connected, the other services'
  /// without it or where the viewer chose them.
  @MainActor
  static func pages(isGuest: Bool) -> [SectionList] {
    let services = ServiceListStore.Page.allCases
    if isGuest { return services.map(SectionList.service) }
    if ServiceListStore.shared.replacesKinopub {
      return [.home] + services.filter { $0 != .home }.map(SectionList.service)
    }
    return [.home, .movies, .series]
  }

  @MainActor var title: String {
    switch self {
    case .tabs: "Settings_Tabs".localized
    // The shelves of Кинопаб's own page; Home is made of every service's.
    case .home: "Collection_SourceName".localized
    case .movies: "Movies".localized
    case .series: "Series".localized
    case .service(let page): page.title
    }
  }

  /// What one row is, over the Mac table's column.
  @MainActor var columnTitle: String {
    switch self {
    case .service(.streaming): "Settings_List_Service".localized
    default: "Settings_List_Section".localized
    }
  }

  /// Everything, shown or not, in the viewer's order.
  @MainActor var items: [Item] {
    let store = SectionVisibilityStore.shared
    func items(_ sections: [HomeSectionMeta]) -> [Item] { sections.map { Item(id: $0.id, title: $0.title) } }
    switch self {
    case .tabs:
      return store.orderedBrowseTabs.map {
        Item(id: $0.id, title: $0.localizedTitle, canRemove: $0.canHide && store.canHideTab($0.id))
      }
    case .home: return items(store.orderedHomeSections)
    case .movies: return items(store.orderedMovieSections)
    case .series: return items(store.orderedSeriesSections)
    case .service(let page):
      return ServiceListStore.shared.ordered(page).map { Item(id: $0.id, title: $0.title, source: $0.source) }
    }
  }

  @MainActor var shown: [Item] { items.filter { isShown($0.id) } }
  @MainActor var hidden: [Item] { items.filter { !isShown($0.id) } }

  @MainActor private func isShown(_ id: String) -> Bool {
    let store = SectionVisibilityStore.shared
    return switch self {
    case .tabs: store.isTabVisible(id)
    case .home: store.isHomeSectionVisible(id)
    case .movies: store.isMovieSectionVisible(id)
    case .series: store.isSeriesSectionVisible(id)
    case .service(let page): ServiceListStore.shared.isVisible(id, on: page)
    }
  }

  @MainActor func setShown(_ isShown: Bool, _ id: String) {
    let store = SectionVisibilityStore.shared
    switch self {
    case .tabs: store.setTabVisible(isShown, id: id)
    case .home: store.setHomeSectionVisible(isShown, id: id)
    case .movies: store.setMovieSectionVisible(isShown, id: id)
    case .series: store.setSeriesSectionVisible(isShown, id: id)
    case .service(let page): ServiceListStore.shared.setVisible(isShown, id: id, on: page)
    }
  }

  /// The shown rows moved; the hidden ones keep their places among them.
  @MainActor func move(fromOffsets source: IndexSet, toOffset destination: Int) {
    var moved = shown.map(\.id)
    moved.move(fromOffsets: source, toOffset: destination)
    let order = SectionOrder.merged(items.map(\.id), shown: moved)
    let store = SectionVisibilityStore.shared
    switch self {
    case .tabs: store.setTabOrder(order)
    case .home: store.setHomeSectionOrder(order)
    case .movies: store.setMovieSectionOrder(order)
    case .series: store.setSeriesSectionOrder(order)
    case .service(let page): ServiceListStore.shared.setOrder(order, on: page)
    }
  }
}

#if os(iOS) || os(visionOS)
/// Which of a page's sections show and in what order, the way iOS edits such a list: the
/// shown ones with the system's delete and drag controls, the rest under them to add.
struct SectionListEditor: View {
  let list: SectionList
  @ObservedObject private var sections = SectionVisibilityStore.shared
  @ObservedObject private var lists = ServiceListStore.shared

  var body: some View {
    let shown = list.shown
    let hidden = list.hidden
    Form {
      Section {
        ForEach(shown) { item in
          SectionListRow(item: item)
            .deleteDisabled(!item.canRemove)
        }
        .onMove { list.move(fromOffsets: $0, toOffset: $1) }
        .onDelete { offsets in
          for id in offsets.map({ shown[$0].id }) { list.setShown(false, id) }
        }
      }
      if !hidden.isEmpty {
        Section("Settings_List_More") {
          ForEach(hidden) { item in
            Button {
              withAnimation { list.setShown(true, item.id) }
            } label: {
              Label {
                SectionListRow(item: item)
              } icon: {
                Image(systemName: "plus.circle.fill")
                  .symbolRenderingMode(.multicolor)
              }
            }
            .foregroundStyle(.primary)
            .accessibilityHint(Text("Settings_List_Add"))
          }
        }
      }
    }
    .formStyle(.grouped)
    .environment(\.editMode, .constant(.active))
    .navigationTitle(Text(verbatim: list.title))
    .navigationBarTitleDisplayMode(.inline)
  }
}

private struct SectionListRow: View {
  let item: SectionList.Item

  var body: some View {
    VStack(alignment: .leading) {
      Text(verbatim: item.title)
      if let source = item.source {
        Text(verbatim: source)
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
  }
}
#endif

#if os(macOS)
/// System Settings › General › Login Items' table: a selectable row per section, dragged
/// to reorder, «+» and «−» in the strip under it.
struct SectionListTable: View {
  let list: SectionList
  @ObservedObject private var sections = SectionVisibilityStore.shared
  @ObservedObject private var lists = ServiceListStore.shared
  @State private var selection: String?

  /// What a grouped form puts around a row.
  fileprivate static let rowInset: CGFloat = 10

  var body: some View {
    let shown = list.shown
    let hidden = list.hidden
    VStack(spacing: 0) {
      SectionTableView(items: shown, column: list.columnTitle,
                       selection: $selection,
                       move: { list.move(fromOffsets: $0, toOffset: $1) },
                       remove: { remove($0, from: shown) })
      Divider()
      HStack(spacing: 0) {
        Menu {
          ForEach(hidden) { item in
            Button {
              list.setShown(true, item.id)
              selection = item.id
            } label: {
              Text(verbatim: item.title)
              if let source = item.source { Text(verbatim: source) }
            }
          }
        } label: {
          stripIcon("plus")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(hidden.isEmpty)
        .accessibilityLabel(Text("Settings_List_Add"))
        Divider()
          .padding(.vertical, 4)
        Button {
          if let selection { remove(selection, from: shown) }
        } label: {
          stripIcon("minus")
        }
        .disabled(shown.first { $0.id == selection }?.canRemove != true)
        .accessibilityLabel(Text("Remove"))
        Spacer()
      }
      .buttonStyle(.borderless)
      .fixedSize(horizontal: false, vertical: true)
      .background(Color(nsColor: .quaternarySystemFill))
    }
    // A grouped form keeps its rows' insets whatever `listRowInsets` says; the system's
    // tables run to the edges of their box and are cut by its corners.
    .clipShape(ConcentricRectangle(corners: .concentric, isUniform: true))
    .padding(-Self.rowInset)
    // The form places a row by its first line of text; the table has none of its own there.
    .alignmentGuide(.firstTextBaseline) { $0[.top] }
    .onChange(of: list) { selection = nil }
  }

  /// Every glyph in one box, so «+» and «−» are the same size to press.
  private func stripIcon(_ name: String) -> some View {
    Image(systemName: "plus")
      .hidden()
      .overlay { Image(systemName: name) }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .contentShape(.rect)
  }

  /// The next row takes the selection, so «−» again removes the next one.
  private func remove(_ id: String, from shown: [SectionList.Item]) {
    guard let index = shown.firstIndex(where: { $0.id == id }), shown[index].canRemove else { return }
    let rest = shown.filter { $0.id != id }
    selection = rest.isEmpty ? nil : rest[min(index, rest.count - 1)].id
    list.setShown(false, id)
  }
}

/// AppKit's own table: SwiftUI's `Table` scrolls inside the pane and has no height of its
/// own there, and this one is as tall as its rows.
private struct SectionTableView: NSViewRepresentable {
  let items: [SectionList.Item]
  let column: String
  @Binding var selection: String?
  let move: (IndexSet, Int) -> Void
  let remove: (String) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> FittedScrollView {
    let table = DeletableTable()
    table.style = .fullWidth
    table.backgroundColor = .clear
    table.usesAlternatingRowBackgroundColors = false
    table.allowsEmptySelection = true
    table.allowsColumnReordering = false
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    for id in [Coordinator.nameColumn, Coordinator.sourceColumn] {
      let column = NSTableColumn(identifier: id)
      column.headerCell = HeaderCell()
      column.resizingMask = .autoresizingMask
      table.addTableColumn(column)
    }
    table.tableColumns[1].title = "Settings_List_Source".localized
    table.dataSource = context.coordinator
    table.delegate = context.coordinator
    table.registerForDraggedTypes([Coordinator.rowType])
    table.draggingDestinationFeedbackStyle = .gap
    table.onDelete = { [weak coordinator = context.coordinator] in coordinator?.removeSelected() }
    let menu = NSMenu()
    menu.delegate = context.coordinator
    table.menu = menu

    let scroll = FittedScrollView()
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.hasHorizontalScroller = false
    scroll.verticalScrollElasticity = .none
    scroll.horizontalScrollElasticity = .none
    context.coordinator.table = table
    return scroll
  }

  func updateNSView(_ scroll: FittedScrollView, context: Context) {
    context.coordinator.update(self)
    scroll.invalidateIntrinsicContentSize()
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: FittedScrollView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? nsView.bounds.width, height: nsView.fittedHeight)
  }

  /// As tall as the header and the rows; the wheel scrolls the pane, not the table.
  final class FittedScrollView: NSScrollView {
    /// A short list keeps the room of a few rows, as Login Items does.
    private static let fewestRows = 3

    var fittedHeight: CGFloat {
      guard let table = documentView as? NSTableView else { return 0 }
      let rows = max(table.numberOfRows, Self.fewestRows)
      return (table.headerView?.frame.height ?? 0)
        + CGFloat(rows) * (table.rowHeight + table.intercellSpacing.height)
    }

    /// The header's band, the one the strip under the table has.
    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let header = (documentView as? NSTableView)?.headerView else { return }
      NSColor.quaternarySystemFill.setFill()
      convert(header.bounds, from: header).fill()
    }

    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: fittedHeight)
    }

    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
  }

  /// A title that starts where the cells' text does.
  final class HeaderCell: NSTableHeaderCell {
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
      super.drawInterior(withFrame: cellFrame.offsetBy(dx: 2, dy: 0), in: controlView)
    }
  }

  final class DeletableTable: NSTableView {
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
      if event.specialKey == .delete || event.specialKey == .deleteForward {
        onDelete?()
      } else {
        super.keyDown(with: event)
      }
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    static let nameColumn = NSUserInterfaceItemIdentifier("name")
    static let sourceColumn = NSUserInterfaceItemIdentifier("source")
    static let rowType = NSPasteboard.PasteboardType("app.piratic.section-row")

    private var parent: SectionTableView
    private var items: [SectionList.Item] = []
    weak var table: NSTableView?

    init(_ parent: SectionTableView) { self.parent = parent }

    func update(_ parent: SectionTableView) {
      self.parent = parent
      guard let table else { return }
      table.tableColumns[0].title = parent.column
      table.tableColumns[1].isHidden = parent.items.allSatisfy { $0.source == nil }
      if items != parent.items {
        items = parent.items
        table.reloadData()
        table.sizeToFit()
      }
      let row = items.firstIndex { $0.id == parent.selection }
      let wanted = row.map { IndexSet(integer: $0) } ?? []
      if table.selectedRowIndexes != wanted { table.selectRowIndexes(wanted, byExtendingSelection: false) }
    }

    func removeSelected() {
      guard let table, items.indices.contains(table.selectedRow) else { return }
      parent.remove(items[table.selectedRow].id)
    }

    // MARK: Rows

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
      guard let tableColumn, items.indices.contains(row) else { return nil }
      let cell = tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? NSTableCellView
        ?? Self.makeCell(tableColumn.identifier)
      let item = items[row]
      let isName = tableColumn.identifier == Self.nameColumn
      cell.textField?.stringValue = isName ? item.title : item.source ?? ""
      cell.textField?.textColor = isName ? .labelColor : .secondaryLabelColor
      return cell
    }

    private static func makeCell(_ identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
      let cell = NSTableCellView()
      cell.identifier = identifier
      let label = NSTextField(labelWithString: "")
      label.lineBreakMode = .byTruncatingTail
      label.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(label)
      cell.textField = label
      NSLayoutConstraint.activate([
        // In line with the other groups' rows.
        label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
        label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
        label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      ])
      return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
      guard let table else { return }
      let selected = items.indices.contains(table.selectedRow) ? items[table.selectedRow].id : nil
      if parent.selection != selected { parent.selection = selected }
    }

    // MARK: Dragging

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
      let item = NSPasteboardItem()
      item.setString(String(row), forType: Self.rowType)
      return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
      guard info.draggingSource as? NSTableView === tableView, operation == .above else { return [] }
      return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
      guard let text = info.draggingPasteboard.string(forType: Self.rowType), let from = Int(text),
            items.indices.contains(from) else { return false }
      shift(from, to: row)
      return true
    }

    /// `destination` counts the rows as they stand, the moved one included.
    private func shift(_ from: Int, to destination: Int) {
      guard destination != from, destination != from + 1 else { return }
      let id = items[from].id
      items.move(fromOffsets: IndexSet(integer: from), toOffset: destination)
      table?.moveRow(at: from, to: destination > from ? destination - 1 : destination)
      parent.move(IndexSet(integer: from), destination)
      if parent.selection != id { parent.selection = id }
    }

    // MARK: Menu

    /// Moving without a drag: VoiceOver and a trackpad that finds dragging hard.
    func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      guard let row = table?.clickedRow, items.indices.contains(row) else { return }
      menu.autoenablesItems = false
      func add(_ key: String, _ action: Selector, _ isEnabled: Bool) {
        let entry = NSMenuItem(title: key.localized, action: action, keyEquivalent: "")
        entry.target = self
        entry.tag = row
        entry.isEnabled = isEnabled
        menu.addItem(entry)
      }
      add("Move Up", #selector(moveUp(_:)), row > 0)
      add("Move Down", #selector(moveDown(_:)), row < items.count - 1)
      menu.addItem(.separator())
      add("Remove", #selector(removeClicked(_:)), items[row].canRemove)
    }

    @objc private func moveUp(_ sender: NSMenuItem) { shift(sender.tag, to: sender.tag - 1) }
    @objc private func moveDown(_ sender: NSMenuItem) { shift(sender.tag, to: sender.tag + 2) }
    @objc private func removeClicked(_ sender: NSMenuItem) {
      guard items.indices.contains(sender.tag) else { return }
      parent.remove(items[sender.tag].id)
    }
  }
}
#endif

#endif
