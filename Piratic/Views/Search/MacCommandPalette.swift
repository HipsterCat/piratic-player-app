//
//  MacCommandPalette.swift
//  Piratic
//
//  ⌘K: one field over the window that opens a title, a person, a section or a command, after
//  Siri's own in macOS 27 (Sasha, 2027-01-01: «cmd k меню в стиле эппл/сири… независимо от
//  текущего поиска, скрыто по cmd k»). No menu item or button names it while it is tuned. This
//  file is what it holds and its keys; `MacCommandPaletteView` is how it looks.
//

#if os(macOS)
import AppKit
import KinoPubBackend
import PiraticMedia
import PiraticUI
import SwiftUI

@MainActor
@Observable
final class MacCommandPalette {

  // MARK: Rows

  enum Scope: CaseIterable, Identifiable {
    case all, movies, series, people, places
    var id: Self { self }

    var title: String {
      switch self {
      case .all: "All".localized
      case .movies: "Movies".localized
      case .series: "Series".localized
      case .people: "Search_People".localized
      case .places: "Palette_Places".localized
      }
    }
  }

  enum Icon {
    case poster(URL?)
    case person(TitleSearch.Person)
    case glyph(String)
    case place(SidebarPlace)
  }

  struct Row: Identifiable {
    let id: String
    let icon: Icon
    let title: String
    var caption: String?
    /// What Return does, in a word.
    var verb = "Open".localized
    let action: @MainActor () -> Void
    /// ⌥Return: a playing row's page.
    var openPage: (@MainActor () -> Void)?
    /// From the network, so for a moment it may still answer the text before.
    var isAnswer = false
    /// The field's text becomes this, and the panel stays.
    var keepsOpen = false
  }

  struct Section: Identifiable {
    let id: String
    let title: String
    let rows: [Row]
  }

  /// What the rows act on, handed over by the window that hosts the panel.
  struct Context {
    let navigation: NavigationState
    let signedIn: Bool
    let play: @MainActor (MediaCard) -> Void
    let openWindow: @MainActor (String) -> Void
  }

  private(set) var isOpen = false
  private(set) var scope = Scope.all
  /// The row the arrows went to, for the list to bring into view.
  private(set) var scrollTarget: Row.ID?
  var query = "" {
    didSet {
      guard query != oldValue else { return }
      picked = nil
      scrollTarget = nil
      restPointer()
      suggestions.update(query: query, signedIn: context?.signedIn == true)
    }
  }

  /// The row the arrows or the mouse chose; without one it is the first.
  private var picked: Row.ID?
  /// Read once an opening: the list must not reorder under the keys.
  private var resuming: [MediaCard] = []
  private var following: [MediaCard] = []

  /// Its own, so the sidebar's field and this one never answer each other.
  @ObservationIgnored private lazy var suggestions = SearchSuggestions()
  @ObservationIgnored private var context: Context?
  @ObservationIgnored private var monitor: Any?
  @ObservationIgnored private var owner: ObjectIdentifier?
  @ObservationIgnored private weak var window: NSWindow?
  @ObservationIgnored private weak var previousResponder: NSResponder?
  /// The panel as laid out: a press outside it closes it.
  @ObservationIgnored weak var surface: NSView?
  /// The field as last put into a window. Kept here because a panel opened again while it is
  /// still fading out is the same view: nothing in it is told of the second opening.
  @ObservationIgnored private weak var field: NSTextField?
  /// Keys pressed between ⌘K and the panel's first frame, for the field to get in their order.
  @ObservationIgnored private var early: [NSEvent] = []
  /// Where the pointer lay when the rows last changed by themselves: one that has not moved
  /// since chooses nothing.
  @ObservationIgnored private var pointerAtRest = NSPoint.zero

#if DEBUG
  var hostWindow: NSWindow? { window }
#endif

  private var typed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// An answer to the text in the field is on its way.
  var isSearching: Bool { typed.count >= 2 && scope != .places && suggestions.answeredQuery != typed && !suggestions.isFinished }
  var showsAllResults: Bool { !typed.isEmpty }
  var foundNothing: Bool { !typed.isEmpty && !isSearching && sections.isEmpty }

  var current: Row? {
    let rows = sections.flatMap(\.rows)
    return rows.first { $0.id == picked } ?? rows.first
  }

  /// `NavigationState` makes one with itself, off any actor.
  nonisolated init() {}

  // MARK: Opening and closing

  /// Listens for ⌘K in `window`; called again with nil when the window goes.
  /// `owner` is the view that says so: one going away late does not unhook the one after it.
  func attach(to window: NSWindow?, by owner: ObjectIdentifier, context: Context) {
    if window == nil, self.owner != owner { return }
    self.owner = owner
    self.context = context
    guard window !== self.window || (window != nil && monitor == nil) else { return }
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    self.window = window
    guard window != nil else {
      isOpen = false
      return
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
      guard let self, let window = self.window, event.window === window else { return event }
      return takes(event) ? nil : event
    }
  }

  func open() {
    guard !isOpen, let context else { return }
    let app = AppContext.shared
    resuming = HomeCatalog.paintedContinueWatchingCards(store: app.contentStore,
                                                        localProgressStore: app.localProgressStore)
    following = SubscriptionCalendar.shared.followedCards(SubscriptionCalendar.listed, images: app.metadataService.images)
      .filter { $0.followedUnwatchedEpisodes != nil }
    context.navigation.reloadMacSearchRecents()
    TitleSearch.shared.loadTrending()
    // A field's editor belongs to whichever field is edited: the field is what to go back to.
    let responder = window?.firstResponder
    let edited = (responder as? NSTextView)?.isFieldEditor == true
      ? (responder as? NSTextView)?.delegate as? NSResponder : responder
    if edited == nil || edited !== field { previousResponder = edited }
    query = ""
    scope = .all
    picked = nil
    scrollTarget = nil
    restPointer()
    isOpen = true
    focusField()
  }

  func close() {
    guard isOpen else { return }
    isOpen = false
    early = []
    query = ""
    // At once: the field stays in the window while the panel fades, and a later hand-over
    // would take the focus from a panel opened again meanwhile.
    guard let window else { return }
    let previous = previousResponder.flatMap { responder in
      (responder as? NSView).map { $0.window === window } ?? true ? responder : nil
    }
    window.makeFirstResponder(previous)
  }

  func fieldArrived(_ field: NSTextField) {
    self.field = field
    guard focusField() else { return }
    // Ahead of whatever has been pressed since.
    for event in early.reversed() { NSApp.postEvent(event, atStart: true) }
    early = []
  }

  /// Puts the keyboard into the open panel's field; false while there is no field yet.
  @discardableResult
  private func focusField() -> Bool {
    guard isOpen, let window, let field, field.window === window else { return false }
    if field.currentEditor() == nil {
      window.makeFirstResponder(field)
      // Focus selects the whole text; the caret belongs after it.
      field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }
    return field.currentEditor() != nil
  }

  // MARK: Keys and mouse

  private func takes(_ event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if event.type == .leftMouseDown {
      guard isOpen, let surface else { return false }
      if surface.bounds.contains(surface.convert(event.locationInWindow, from: nil)) { return false }
      close()
      return true
    }
    // By its place as well: on a Russian layout the key gives «л».
    if modifiers == .command, event.keyCode == 40 || event.charactersIgnoringModifiers?.lowercased() == "k" {
      if isOpen { close() } else { open() }
      return true
    }
    guard isOpen else { return false }
    // Every key, so that no letter goes past the field whatever took the focus.
    guard focusField() else {
      early.append(event)
      return true
    }
    guard (window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
    switch (event.keyCode, modifiers) {
    case (53, []):  // Escape: the text first, then the panel, as Spotlight's
      if query.isEmpty { close() } else { query = "" }
    case (125, []): move(by: 1)
    case (126, []): move(by: -1)
    case (36, []), (76, []): submit()
    case (36, .command), (76, .command): showAllResults()
    case (36, .option), (76, .option):
      guard let row = current, let openPage = row.openPage else { return true }
      close()
      openPage()
    case (48, []): step(by: 1)
    case (48, .shift): step(by: -1)
    case (124, []) where query.isEmpty: step(by: 1)
    case (123, []) where query.isEmpty: step(by: -1)
    default: return false
    }
    return true
  }

  private func move(by step: Int) {
    let rows = sections.flatMap(\.rows)
    guard let current, let index = rows.firstIndex(where: { $0.id == current.id }) else { return }
    let row = rows[(index + step + rows.count) % rows.count]
    picked = row.id
    scrollTarget = row.id
    restPointer()
    // The keyboard stays in the field, so VoiceOver has to be told of the row.
    if let window {
      NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
        .announcement: [row.title, row.caption].compactMap { $0 }.joined(separator: ", "),
        .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
    }
  }

  private func step(by step: Int) {
    let all = Scope.allCases
    guard let index = all.firstIndex(of: scope) else { return }
    show(all[(index + step + all.count) % all.count])
  }

  func show(_ scope: Scope) {
    self.scope = scope
    picked = nil
    scrollTarget = nil
    restPointer()
  }

  /// Return. A title still answering the text before is not what was asked for: the whole
  /// search is.
  private func submit() {
    guard let row = current, !(row.isAnswer && picked == nil && isSearching) else { return showAllResults() }
    pick(row)
  }

  func pick(_ row: Row) {
    if !row.keepsOpen {
      if row.isAnswer { context?.navigation.rememberSearchQuery(typed) }
      close()
    }
    row.action()
  }

  /// The Search page with what is typed.
  func showAllResults() {
    let text = typed
    guard !text.isEmpty, let navigation = context?.navigation else { return }
    close()
    navigation.macSearchFieldText = text
    navigation.submitToolbarSearch()
  }

  func pointerMoved(over row: Row) {
    // A pointer crossing on its way to another app's window chooses nothing either.
    guard window?.isKeyWindow == true, NSEvent.mouseLocation != pointerAtRest, picked != row.id else { return }
    picked = row.id
  }

  private func restPointer() { pointerAtRest = NSEvent.mouseLocation }

  // MARK: Sections

  var sections: [Section] {
    guard let context else { return [] }
    let found = typed.isEmpty ? suggested(context) : matching(context)
    return found.filter { !$0.rows.isEmpty }
  }

  /// Nothing typed: what to go on with.
  private func suggested(_ context: Context) -> [Section] {
    let trending = TitleSearch.shared
    switch scope {
    case .all:
      var sections = [
        Section(id: "resume", title: "Continue Watching".localized, rows: resuming.prefix(4).map { resume($0, context) }),
        Section(id: "follow", title: "NewEpisodesTitle".localized, rows: following.prefix(3).map { follow($0, context) }),
      ]
      if resuming.isEmpty, following.isEmpty {
        sections.append(Section(id: "trending", title: "Search_TrendingTitles".localized,
                                rows: trending.trendingCards.prefix(4).map { trend($0, context) }))
      }
      sections.append(Section(id: "recents", title: "Recents".localized,
                              rows: context.navigation.macSearchRecents.prefix(3).map { recent in
        Row(id: "recent/\(recent)", icon: .glyph("magnifyingglass"), title: recent, verb: "Search".localized,
            action: { [weak self] in self?.query = recent }, keepsOpen: true)
      }))
      sections.append(Section(id: "commands", title: "Palette_Commands".localized, rows: commands(context)))
      return sections
    case .movies, .series:
      let series = scope == .series
      return [
        Section(id: "resume", title: "Continue Watching".localized,
                rows: resuming.filter { $0.isSeries == series }.prefix(5).map { resume($0, context) }),
        Section(id: "trending", title: "Search_TrendingTitles".localized,
                rows: trending.trendingCards.filter { $0.isSeries == series }.prefix(6).map { trend($0, context) }),
      ]
    case .people:
      return [Section(id: "people", title: "Search_TrendingPeople".localized,
                      rows: trending.trendingPeople.prefix(8).map { person($0, context, isAnswer: false) })]
    case .places:
      return [Section(id: "places", title: "Palette_Places".localized, rows: places(context))]
    }
  }

  /// Typed: what this Mac knows comes at once and stands first, so the network's rows are only
  /// ever added under it.
  private func matching(_ context: Context) -> [Section] {
    let matches = { [typed] (row: Row) in SearchSuggestion.matches(typed, in: [row.title]) }
    let titles = suggestions.titles.filter { title in
      switch scope {
      case .movies: !title.isSeries
      case .series: title.isSeries
      default: true
      }
    }
    var sections: [Section] = []
    if scope == .all || scope == .places {
      let limit = scope == .all ? 3 : 20
      sections.append(Section(id: "places", title: "Palette_Places".localized,
                              rows: Array((places(context) + commands(context)).filter(matches).prefix(limit))))
    }
    if scope != .places, scope != .people {
      let resumed = resuming.filter { scope == .all || $0.isSeries == (scope == .series) }
      sections.append(Section(id: "resume", title: "Continue Watching".localized,
                              rows: Array(resumed.map { resume($0, context) }.filter(matches).prefix(2))))
      sections.append(Section(id: "titles", title: "Search_Titles".localized, rows: titles.map { found($0, context) }))
    }
    if scope == .all || scope == .people {
      sections.append(Section(id: "people", title: "Search_People".localized,
                              rows: suggestions.people.map { person($0, context, isAnswer: true) }))
    }
    return sections
  }

  private func resume(_ card: MediaCard, _ context: Context) -> Row {
    Row(id: "resume/\(card.id)", icon: .poster(URL(string: card.coverURL)), title: card.catalogTitle,
        caption: card.overlayLabel, verb: "Play".localized, action: { context.play(card) },
        openPage: { context.navigation.openFromSearchField(SubscriptionCalendar.route(for: card)) })
  }

  private func follow(_ card: MediaCard, _ context: Context) -> Row {
    Row(id: "follow/\(card.id)", icon: .poster(URL(string: card.coverURL)), title: card.catalogTitle,
        caption: card.followedUnwatchedEpisodes.map { "+\($0)" },
        action: { context.navigation.openFromSearchField(SubscriptionCalendar.route(for: card)) })
  }

  private func trend(_ card: MediaCard, _ context: Context) -> Row {
    Row(id: "trend/\(card.id)", icon: .poster(URL(string: card.coverURL)), title: card.title,
        caption: card.suggestionCaption, action: {
      Task {
        context.navigation.openFromSearchField(await TitleSearch.shared.route(for: card, signedIn: context.signedIn))
      }
    })
  }

  private func found(_ title: SearchSuggestion, _ context: Context) -> Row {
    Row(id: "title/\(title.id)", icon: .poster(title.posterURL), title: title.title,
        caption: title.caption(for: suggestions.answeredQuery), action: { [suggestions] in
      Task {
        guard let route = await suggestions.route(for: title, signedIn: context.signedIn) else { return }
        context.navigation.openFromSearchField(route)
      }
    }, isAnswer: true)
  }

  private func person(_ person: TitleSearch.Person, _ context: Context, isAnswer: Bool) -> Row {
    Row(id: "person/\(person.id)", icon: .person(person), title: person.name, caption: person.caption,
        action: { context.navigation.openFromSearchField(.person(person.mediaPerson)) }, isAnswer: isAnswer)
  }

  private func places(_ context: Context) -> [Row] {
    let go = { (tab: NavigationTabs) in
      let navigation = context.navigation
      guard tab != navigation.selectedTab else { return navigation.reselect(tab) }
      // As a row of the sidebar (`sidebarSelection`).
      navigation.popPagesOfAnotherPlace(before: tab)
      navigation.selectedTab = tab
      navigation.leaveSearch()
    }
    let home = Row(id: "place/home", icon: .glyph(HomeGlyph.outline), title: "Home".localized, action: { go(.home) })
    // The catalogue and the viewer's own first; the services are the long tail.
    let ordered = [SidebarPlace.Group.browse, .library, .services].flatMap(SidebarPlace.places(in:))
    let sidebar = ordered.filter { context.signedIn || $0.worksWithoutSource }.map { place in
      Row(id: "place/\(place.id)", icon: .place(place), title: place.title, action: { go(place.tab) })
    }
    let folders = context.signedIn ? BookmarkFoldersStore.shared.folders.map { folder in
      Row(id: "folder/\(folder.id)", icon: .glyph("bookmark"), title: folder.title, action: { go(.bookmark(folder.id)) })
    } : []
    return [home] + sidebar + folders
  }

  private func commands(_ context: Context) -> [Row] {
    [Row(id: "command/settings", icon: .glyph("gearshape"), title: "Settings".localized,
         action: { context.openWindow(SettingsWindow.id) }),
     Row(id: "command/activity", icon: .glyph("arrow.down.circle"), title: "Activity".localized,
         action: { context.openWindow(ActivityWindow.id) }),
     Row(id: "command/whats-new", icon: .glyph("sparkles"), title: "What's new".localized,
         action: { context.openWindow(AboutWindow.whatsNewID) })]
  }
}
#endif
