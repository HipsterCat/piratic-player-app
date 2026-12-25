//
//  MacSearchDropDown.swift
//  Piratic
//
//  The list under the Mac's search field. The app's own, drawn as the system's: the system's
//  closed the title page behind it as soon as the mouse went over a row (Sasha, 2026-12-25;
//  docs/engineering/adapters.md).
//

#if os(macOS)
import AppKit
import PiraticUI
import SwiftUI

// MARK: - Rows

struct MacSearchRow: Identifiable {
  enum Content {
    case text(String)
    case showAll
    case title(name: String, caption: String?, poster: URL?)
    case person(TitleSearch.Person)
  }

  let id: String
  let content: Content
  let action: @MainActor () -> Void

  /// What VoiceOver says of it.
  var spokenText: String {
    switch content {
    case .text(let text): text
    case .showAll: "Search_ShowAll".localized
    case .title(let name, let caption, _): [name, caption].compactMap { $0 }.joined(separator: ", ")
    case .person(let person): [person.name, person.caption].compactMap { $0 }.joined(separator: ", ")
    }
  }
}

struct MacSearchSection: Identifiable {
  let id: String
  let title: String?
  let rows: [MacSearchRow]
}

extension MacSearchSection {
  /// What the drop-down shows for the text in the field. `close` gives up the field's focus, and
  /// the drop-down goes with it.
  @MainActor
  static func current(_ navigation: NavigationState, signedIn: Bool,
                      close: @escaping @MainActor () -> Void, submit: @escaping @MainActor () -> Void) -> [MacSearchSection] {
    let text = navigation.macSearchFieldText
    var sections: [MacSearchSection] = []
    // Recents first, as Safari and Music put them: under ten trending rows they fell off the
    // bottom of the drop-down.
    if text.isEmpty, !navigation.macSearchRecents.isEmpty {
      let recents = navigation.macSearchRecents.map { recent in
        MacSearchRow(id: "recent/\(recent)", content: .text(recent)) {
          navigation.macSearchFieldText = recent
          submit()
        }
      }
      let clear = MacSearchRow(id: "clear", content: .text("Clear".localized)) { navigation.clearMacSearchRecents() }
      sections.append(MacSearchSection(id: "recents", title: "Recents".localized, rows: recents + [clear]))
    }
    // Empty: who and what is current right now (TMDB, IMDb, Trakt), not fixed examples.
    // Typing: quick results, people and titles that open in one click.
    let found = text.trimmingCharacters(in: .whitespaces).isEmpty
      ? trending(navigation, signedIn: signedIn, close: close)
      : typed(navigation, signedIn: signedIn, close: close, submit: submit)
    return sections + found.filter { !$0.rows.isEmpty }
  }

  @MainActor
  private static func trending(_ navigation: NavigationState, signedIn: Bool,
                               close: @escaping @MainActor () -> Void) -> [MacSearchSection] {
    let search = TitleSearch.shared
    let people = search.trendingPeople.prefix(5).map { person in
      MacSearchRow(id: "person/\(person.id)", content: .person(person)) {
        close()
        navigation.openFromSearchField(.person(person.mediaPerson))
      }
    }
    let titles = search.trendingCards.prefix(5).map { card in
      MacSearchRow(id: "card/\(card.id)", content: .title(name: card.title, caption: card.suggestionCaption,
                                                          poster: URL(string: card.posterURL))) {
        close()
        Task { navigation.openFromSearchField(await search.route(for: card, signedIn: signedIn)) }
      }
    }
    return [MacSearchSection(id: "people", title: "Search_TrendingPeople".localized, rows: Array(people)),
            MacSearchSection(id: "titles", title: "Search_TrendingTitles".localized, rows: Array(titles))]
  }

  /// «Показать все» stands first and is there from the first letter: below the results it would
  /// move with every answer. People stand under the titles: they come from the slower source and
  /// would push the titles down.
  @MainActor
  private static func typed(_ navigation: NavigationState, signedIn: Bool, close: @escaping @MainActor () -> Void,
                            submit: @escaping @MainActor () -> Void) -> [MacSearchSection] {
    let suggestions = SearchSuggestions.shared
    let query = suggestions.answeredQuery
    let titles = suggestions.titles.map { title in
      MacSearchRow(id: "title/\(title.id)", content: .title(name: title.title, caption: title.caption(for: query),
                                                            poster: title.posterURL)) {
        navigation.rememberSearchQuery(navigation.macSearchFieldText)
        close()
        Task {
          guard let route = await suggestions.route(for: title, signedIn: signedIn) else { return }
          navigation.openFromSearchField(route)
        }
      }
    }
    let people = suggestions.people.map { person in
      MacSearchRow(id: "person/\(person.id)", content: .person(person)) {
        navigation.rememberSearchQuery(navigation.macSearchFieldText)
        close()
        navigation.openFromSearchField(.person(person.mediaPerson))
      }
    }
    return [MacSearchSection(id: "all", title: nil, rows: [MacSearchRow(id: "all", content: .showAll, action: submit)]),
            MacSearchSection(id: "titles", title: "Search_Titles".localized, rows: titles),
            MacSearchSection(id: "people", title: "Search_People".localized, rows: people)]
  }
}

struct MacSearchRowLabel: View {
  let content: MacSearchRow.Content

  var body: some View {
    switch content {
    case .text(let text):
      Text(verbatim: text).lineLimit(1)
    case .showAll:
      Label("Search_ShowAll", systemImage: "magnifyingglass")
    case .title(let name, let caption, let poster):
      SearchSuggestionRow(title: name, caption: caption) { SearchSuggestionPoster(url: poster) }
    case .person(let person):
      SearchSuggestionRow(title: person.name, caption: person.caption) {
        CastAvatarView(name: person.name, photoURL: person.photoURL, style: .circle,
                       diameter: SearchSuggestionPoster.side)
      }
    }
  }
}

/// The system's list, for `MacSearchDropDown.usesSystemList`.
struct MacSystemSearchSuggestions: ViewModifier {
  let sections: [MacSearchSection]

  func body(content: Content) -> some View {
    if MacSearchDropDown.usesSystemList {
      content.searchSuggestions {
        ForEach(sections) { section in
          if let title = section.title {
            Section { rows(section) } header: { Text(verbatim: title) }
          } else {
            rows(section)
          }
        }
      }
    } else {
      content
    }
  }

  private func rows(_ section: MacSearchSection) -> some View {
    ForEach(section.rows) { row in
      Button(action: row.action) { MacSearchRowLabel(content: row.content) }
    }
  }
}

// MARK: - The panel

/// The drop-down's panel, its highlighted row, and the keys and clicks that move it. The panel
/// never becomes key: the field keeps the keyboard, as under the system's list.
@MainActor
@Observable
final class MacSearchDropDown {
  /// `true` brings the system's list back, and with it the title page closing under the mouse.
  static let usesSystemList = false

  private(set) var highlighted: MacSearchRow.ID?
  /// The row the arrows went to, for the list to scroll to. The mouse is on a visible one.
  private(set) var scrollTarget: MacSearchRow.ID?

  @ObservationIgnored private var sections: [MacSearchSection] = []
  /// Where each row is in the list, as laid out.
  @ObservationIgnored private var frames: [MacSearchRow.ID: CGRect] = [:]
  @ObservationIgnored private var contentHeight: CGFloat = 0
  /// The person is in the field.
  @ObservationIgnored private var isActive = false
  /// Not put away with Escape or a click elsewhere.
  @ObservationIgnored private var isOpen = false
  @ObservationIgnored private var submit: @MainActor () -> Void = {}
  @ObservationIgnored private weak var window: NSWindow?
  @ObservationIgnored private var panel: MacSearchPanel?
  @ObservationIgnored private var monitor: Any?
  @ObservationIgnored private var observers: [any NSObjectProtocol] = []

  private var rows: [MacSearchRow] { sections.flatMap(\.rows) }

  func update(_ sections: [MacSearchSection], in window: NSWindow?) {
    self.sections = sections
    // A view leaving the window as SwiftUI rebuilds it says nothing of the field.
    if let window { self.window = window }
    if let highlighted, !rows.contains(where: { $0.id == highlighted }) { self.highlighted = nil }
    refresh()
  }

  func begin(submit: @escaping @MainActor () -> Void) {
    end()
    self.submit = submit
    isActive = true
    isOpen = true
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
      guard let self else { return event }
      return takes(event) ? nil : event
    }
    if let window {
      let center = NotificationCenter.default
      observers = [
        center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.windowResignedKey() }
        },
        center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.refresh() }
        },
      ]
    }
    refresh()
  }

  func end() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    isActive = false
    put(away: true)
  }

  /// A new letter: no row of the old list is chosen, and a list put away comes back.
  func textChanged() {
    highlighted = nil
    guard isActive else { return }
    put(away: false)
  }

  /// Only if it stays so: the key can leave and come back within one pass.
  private func windowResignedKey() {
    DispatchQueue.main.async { [weak self] in
      guard let self, window?.isKeyWindow == false else { return }
      put(away: true)
    }
  }

  private func put(away: Bool) {
    isOpen = !away
    if away { highlighted = nil }
    refresh()
  }

  // MARK: Keys and mouse

  /// Whether the drop-down took the event from the field.
  private func takes(_ event: NSEvent) -> Bool {
    guard let window, event.window === window, let field = window.appSearchField else { return false }
    if event.type == .leftMouseDown {
      put(away: !field.bounds.contains(field.convert(event.locationInWindow, from: nil)))
      return false
    }
    // An input method's own keys choose and accept its text.
    guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, editor.delegate === field,
          !editor.hasMarkedText(),
          event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return false }
    switch event.keyCode {
    case 125, 126:  // Down, Up
      if isShown {
        moveHighlight(by: event.keyCode == 125 ? 1 : -1)
      } else {
        put(away: false)
      }
      return true
    case 36, 76:  // Return, the keypad's Enter
      if isShown, let row = rows.first(where: { $0.id == highlighted }) {
        pick(row)
      } else {
        submit()
      }
      return true
    case 53 where isShown:  // Escape; the next one is the field's own
      put(away: true)
      return true
    default:
      return false
    }
  }

  private func moveHighlight(by step: Int) {
    let rows = rows
    guard !rows.isEmpty else { return }
    let current = rows.firstIndex { $0.id == highlighted }
    // Up from the first row leaves the list for the field.
    let next = current.map { $0 + step } ?? (step > 0 ? 0 : rows.count - 1)
    guard next >= 0 else {
      highlighted = nil
      return
    }
    let row = rows[min(next, rows.count - 1)]
    highlighted = row.id
    scrollTarget = row.id
    // The keyboard stays in the field, so VoiceOver has to be told of the row.
    if let window {
      NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
        .announcement: row.spokenText,
        .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
    }
  }

  func pick(_ row: MacSearchRow) {
    highlighted = nil
    row.action()
  }

  /// The mouse moved over the list (nil: off it). Only a move highlights, so a list opening
  /// under a still pointer leaves Return to the search.
  fileprivate func pointerMoved(to point: CGPoint?) {
    let row = point.flatMap { point in rows.first { frames[$0.id]?.contains(point) == true } }
    if row?.id != highlighted { highlighted = row?.id }
  }

  // MARK: Layout

  fileprivate func place(_ row: MacSearchRow.ID, at frame: CGRect) { frames[row] = frame }

  fileprivate func contentHeightChanged(to height: CGFloat) {
    guard height != contentHeight else { return }
    contentHeight = height
    // The height comes in the middle of the list's own layout.
    DispatchQueue.main.async { [weak self] in self?.refresh() }
  }

  private var isShown: Bool { panel?.isVisible == true }

  private func refresh() {
    guard isActive, isOpen, !rows.isEmpty else {
      if let panel, panel.isVisible {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
      }
      return
    }
    // The sidebar can be without its field for a moment while the toolbar is rebuilt.
    guard let window, let field = window.appSearchField else { return }
    let panel = panel ?? MacSearchPanel(dropDown: self)
    self.panel = panel
    // A child window does not take its parent's theme.
    panel.appearance = window.effectiveAppearance
    panel.host.rootView = MacSearchList(sections: sections, dropDown: self)
    let anchor = window.convertToScreen(field.convert(field.bounds, to: nil))
    let top = anchor.minY - MacSearchList.gap
    let bottom = (window.screen?.visibleFrame.minY ?? 0) + MacSearchList.gap
    // Not laid out yet: tall enough for the list to measure itself.
    let height = min(contentHeight > 0 ? contentHeight : 300, max(top - bottom, 100))
    let frame = NSRect(x: anchor.minX - MacSearchList.overhang, y: top - height,
                       width: anchor.width + 2 * MacSearchList.overhang, height: height)
    if panel.frame != frame {
      panel.setFrame(frame, display: true)
      panel.invalidateShadow()
    }
    if panel.parent !== window {
      window.addChildWindow(panel, ordered: .above)
      field.setAccessibilitySharedFocusElements([panel.host])
    }
  }
}

private final class MacSearchPanel: NSPanel {
  let host: MacSearchHost

  init(dropDown: MacSearchDropDown) {
    host = MacSearchHost(rootView: MacSearchList(sections: [], dropDown: dropDown))
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    isReleasedWhenClosed = false
    animationBehavior = .none
    let background = MacSearchBackground(dropDown: dropDown, host: host)
    contentView = background
    host.sizingOptions = []
    host.frame = background.bounds
    host.autoresizingMask = [.width, .height]
    background.addSubview(host)
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

private final class MacSearchHost: NSHostingView<MacSearchList> {
  /// The panel is never key, so every click is a «first» one.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The menu's material, and the mouse: SwiftUI's hover speaks for a still pointer too.
private final class MacSearchBackground: NSVisualEffectView {
  private let dropDown: MacSearchDropDown
  private let host: NSView

  init(dropDown: MacSearchDropDown, host: NSView) {
    self.dropDown = dropDown
    self.host = host
    super.init(frame: .zero)
    material = .menu
    blendingMode = .behindWindow
    state = .active
    let radius = MacSearchList.cornerRadius
    let mask = NSImage(size: NSSize(width: 2 * radius + 1, height: 2 * radius + 1), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      return true
    }
    mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    mask.resizingMode = .stretch
    maskImage = mask
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                   owner: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func mouseMoved(with event: NSEvent) {
    dropDown.pointerMoved(to: host.convert(event.locationInWindow, from: nil))
  }

  override func mouseExited(with event: NSEvent) { dropDown.pointerMoved(to: nil) }
}

/// Gives the drop-down its window and its rows.
struct MacSearchDropDownAnchor: NSViewRepresentable {
  let dropDown: MacSearchDropDown
  let sections: [MacSearchSection]

  final class Probe: NSView {
    var dropDown: MacSearchDropDown?
    var sections: [MacSearchSection] = []

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      update()
    }

    func update() { dropDown?.update(sections, in: window) }
  }

  func makeNSView(context: Context) -> Probe { Probe() }

  func updateNSView(_ view: Probe, context: Context) {
    view.dropDown = dropDown
    view.sections = sections
    // Not within SwiftUI's own update: the panel lays out another hosting view.
    DispatchQueue.main.async { [weak view] in view?.update() }
  }
}

// MARK: - The list

/// The system drop-down's look, measured on macOS 26.7.
private struct MacSearchList: View {
  /// Between the field and the list, and past the field's sides.
  static let gap: CGFloat = 2
  static let overhang: CGFloat = 8
  static let cornerRadius: CGFloat = 10
  /// Read off the main actor, by the rows' geometry.
  nonisolated private static let space = "MacSearchList"

  let sections: [MacSearchSection]
  let dropDown: MacSearchDropDown

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(sections) { section in
            if let title = section.title {
              Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10))
                .accessibilityAddTraits(.isHeader)
            }
            ForEach(section.rows) { row in
              MacSearchListRow(row: row, isHighlighted: dropDown.highlighted == row.id) { dropDown.pick(row) }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: {
                  dropDown.place(row.id, at: $0)
                }
            }
          }
        }
        .padding(5)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dropDown.contentHeightChanged(to: $0) }
      }
      .scrollBounceBehavior(.basedOnSize)
      .onChange(of: dropDown.scrollTarget) { _, row in
        if let row { proxy.scrollTo(row) }
      }
    }
    .coordinateSpace(.named(Self.space))
    .overlay {
      RoundedRectangle(cornerRadius: Self.cornerRadius)
        .strokeBorder(Color(nsColor: .separatorColor))
        .allowsHitTesting(false)
    }
    // Never key, but the list of the window that is.
    .environment(\.appearsActive, true)
  }
}

private struct MacSearchListRow: View {
  let row: MacSearchRow
  let isHighlighted: Bool
  let pick: () -> Void

  var body: some View {
    Button(action: pick) {
      MacSearchRowLabel(content: row.content)
        .foregroundStyle(isHighlighted ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                                       : AnyShapeStyle(Color(nsColor: .textColor)))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
          if isHighlighted {
            RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .selectedContentBackgroundColor))
          }
        }
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: row.spokenText))
    .accessibilityAddTraits(isHighlighted ? .isSelected : [])
  }
}
#endif
