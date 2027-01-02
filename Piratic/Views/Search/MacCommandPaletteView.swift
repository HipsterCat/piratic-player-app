//
//  MacCommandPaletteView.swift
//  Piratic
//
//  How ⌘K looks (`MacCommandPalette`): Siri's panel of macOS 27, in the app's own light or dark
//  (Siri's is always dark). Glass, densest at the top and clearing downwards, large text, a caret that glows in Siri's colours, what
//  Return opens written on after the text, «Показать все» as a pill under the panel.
//

#if os(macOS)
import AppKit
import PiraticUI
import SwiftUI

// MARK: - Over the window

/// The panel's place in a library window. Goes over the whole split view.
struct MacCommandPaletteHost: View {
  @Environment(NavigationState.self) private var navigationState
  @Environment(ErrorHandler.self) private var errorHandler
  @Environment(\.openWindow) private var openWindow
  @EnvironmentObject private var authState: AuthState
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  private var palette: MacCommandPalette { navigationState.macCommandPalette }

  /// Share of the window above the panel.
  private static let top: CGFloat = 0.14
  /// The field, the tabs, the hints, «Показать все» under the panel and a margin below it.
  private static let aroundList: CGFloat = 194

  /// In a low window the list gives way, so that the pill under the panel is not cut off.
  private static func listLimit(in height: CGFloat) -> CGFloat {
    max(120, min(440, height * 0.56, height * (1 - top) - aroundList))
  }

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .top) {
        if palette.isOpen {
          MacCommandPalettePanel(palette: palette, listLimit: Self.listLimit(in: proxy.size.height))
            .frame(maxWidth: 640)
            .padding(.horizontal, 24)
            // From the top, not centred: the field stays put while the list under it grows.
            .padding(.top, proxy.size.height * Self.top)
            .transition(.siriPanel)
#if DEBUG
            // `-PIRATICHighContrast YES`: Increase Contrast for this panel, not for the whole Mac.
            .transformEnvironment(\._colorSchemeContrast) {
              if UserDefaults.standard.bool(forKey: "PIRATICHighContrast") { $0 = .increased }
            }
#endif
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .animation(.smooth(duration: 0.28), value: palette.isOpen)
    .background {
      PaletteWindowReader { window, probe in
        palette.attach(to: window, by: probe, context: MacCommandPalette.Context(
          navigation: navigationState, signedIn: authState.phase == .signedIn,
          play: { cardMenu.play($0, navigation: navigationState) },
          openWindow: { openWindow(id: $0) }))
#if DEBUG
        // `-PIRATICCommandPalette ""|<text>`: open with that typed, for pictures without a key.
        if window != nil, !palette.isOpen, let text = Self.debugText {
          Self.debugText = nil
          palette.open()
          palette.query = text
        }
#endif
      }
    }
#if DEBUG
    // Keys for a copy that must not come to the front: the shell posts `PIRATICDebugKey`,
    // object `<pid>:<key code>:<command|option|shift or empty>:<characters>`.
    .onReceive(DistributedNotificationCenter.default()
      .publisher(for: Notification.Name("PIRATICDebugKey"))) { note in
      let parts = (note.object as? String)?.components(separatedBy: ":") ?? []
      guard parts.count == 4, parts[0] == String(ProcessInfo.processInfo.processIdentifier),
            let code = UInt16(parts[1]), let window = palette.hostWindow else { return }
      let flags: NSEvent.ModifierFlags = switch parts[2] {
      case "command": .command
      case "option": .option
      case "shift": .shift
      default: []
      }
      if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: parts[3],
                                      charactersIgnoringModifiers: parts[3], isARepeat: false, keyCode: code) {
        NSApp.postEvent(event, atStart: false)
      }
    }
#endif
    .mediaCardNewFolderAlert(cardMenu)
    .task { cardMenu.bind(errorHandler: errorHandler) }
  }

#if DEBUG
  private static var debugText = UserDefaults.standard.string(forKey: "PIRATICCommandPalette")
#endif
}

/// The page under the open panel takes no hover.
struct MacCommandPaletteShield: ViewModifier {
  let isBlocked: Bool
  @Environment(NavigationState.self) private var navigationState

  func body(content: Content) -> some View {
    content.allowsHitTesting(!isBlocked && !navigationState.macCommandPalette.isOpen)
  }
}

private extension ColorScheme {
  /// What the panel's text, caret and fills are drawn with.
  var paletteInk: Color { self == .dark ? .white : .black }
  /// The same fill shows more in black on white than in white on black.
  func paletteFill(_ opacity: Double) -> Color { paletteInk.opacity(self == .dark ? opacity : opacity * 0.55) }
}

private extension AnyTransition {
  static var siriPanel: AnyTransition {
    .scale(scale: 0.96, anchor: .top).combined(with: .opacity)
  }
}

// MARK: - The panel

private struct MacCommandPalettePanel: View {
  let palette: MacCommandPalette
  let listLimit: CGFloat

  @State private var listHeight: CGFloat = 0
  @Environment(\.colorScheme) private var colorScheme
  private static let radius: CGFloat = 30
  private static let fade: CGFloat = 26
  private static let topFade: CGFloat = 12
  private static let listTop = "list top"
  private static let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

  var body: some View {
    let sections = palette.sections
    let current = palette.current
    VStack(spacing: 12) {
      VStack(spacing: 0) {
        PaletteQueryLine(palette: palette, current: current)
          .padding(.horizontal, 26)
          .padding(.top, 20)
          .padding(.bottom, 12)
        scopes
          .padding(.horizontal, 18)
          .padding(.bottom, 4)
        if palette.foundNothing {
          Text("No Results")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
        } else {
          list(sections, current: current)
        }
        hints(current)
      }
      .piraticSiriGlass(in: Self.shape)
      .overlay { SiriEdgeLight(shape: Self.shape, isSearching: palette.isSearching) }
      .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.22), radius: 30, y: 14)

      if palette.showsAllResults {
        Button { palette.showAllResults() } label: {
          HStack(spacing: 8) {
            Text("Search_ShowAll")
            KeyCap("⌘⏎")
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 9)
          .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .piraticSiriGlass(in: Capsule())
        .transition(.scale(scale: 0.9, anchor: .top).combined(with: .opacity))
      }
    }
    .animation(.smooth(duration: 0.25), value: palette.showsAllResults)
    .animation(.smooth(duration: 0.25), value: listHeight)
    .background { PaletteSurfaceReader(palette: palette) }
    .foregroundStyle(.primary)
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isModal)
  }

  private var scopes: some View {
    HStack(spacing: 2) {
      ForEach(MacCommandPalette.Scope.allCases) { scope in
        let isOn = scope == palette.scope
        Button { palette.show(scope) } label: {
          Text(verbatim: scope.title)
            .foregroundStyle(.primary.opacity(isOn ? 1 : 0.7))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(colorScheme.paletteFill(isOn ? 0.16 : 0), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
      }
      Spacer(minLength: 0)
    }
    .animation(.smooth(duration: 0.2), value: palette.scope)
  }

  private func list(_ sections: [MacCommandPalette.Section], current: MacCommandPalette.Row?) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(sections) { section in
            // The heading scrolls with its first row, not left half in the fade above it.
            VStack(alignment: .leading, spacing: 0) {
              Text(verbatim: section.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary.opacity(0.7))
                .padding(.horizontal, 14)
                // Under the tabs the fade's own room does for most of it.
                .padding(.top, section.id == sections.first?.id ? 4 : 10)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
              if let first = section.rows.first { rowView(first, current: current) }
            }
            .id(Self.headID(section))
            ForEach(section.rows.dropFirst()) { rowView($0, current: current) }
          }
        }
        .padding(.horizontal, 12)
        .id(Self.listTop)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 + Self.topFade + Self.fade }
      }
      // The safe area, not the content's padding: a row scrolled to stops above the fade.
      .safeAreaPadding(.top, Self.topFade)
      .safeAreaPadding(.bottom, Self.fade)
      .scrollBounceBehavior(.basedOnSize)
      // A list longer than its room melts into the glass at both ends, not cut at a line.
      .mask {
        VStack(spacing: 0) {
          LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.topFade)
          Color.black
          LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
        }
      }
      .onChange(of: palette.scrollTarget) { _, row in
        guard let row else { return }
        if row == sections.first?.rows.first?.id {
          proxy.scrollTo(Self.listTop, anchor: .top)
        } else if let section = sections.first(where: { $0.rows.first?.id == row }) {
          proxy.scrollTo(Self.headID(section))
        } else {
          proxy.scrollTo(row)
        }
      }
    }
    .frame(height: min(listHeight, listLimit))
  }

  private static func headID(_ section: MacCommandPalette.Section) -> String { "heading/\(section.id)" }

  private func rowView(_ row: MacCommandPalette.Row, current: MacCommandPalette.Row?) -> some View {
    PaletteRow(row: row, isCurrent: row.id == current?.id) { palette.pick(row) }
      .onContinuousHover { phase in
        if case .active = phase { palette.pointerMoved(over: row) }
      }
  }

  private func hints(_ current: MacCommandPalette.Row?) -> some View {
    HStack(spacing: 16) {
      KeyHint("Close".localized, "esc")
      KeyHint("Settings_List_Section".localized, "⇥")
      Spacer()
      if current?.openPage != nil { KeyHint("Palette_Page".localized, "⌥⏎") }
      if let current { KeyHint(current.verb, "⏎") }
    }
    .padding(.horizontal, 26)
    .padding(.top, 8)
    .padding(.bottom, 16)
    .accessibilityHidden(true)
  }
}

private struct KeyHint: View {
  let title: String
  let key: String
  init(_ title: String, _ key: String) { (self.title, self.key) = (title, key) }

  var body: some View {
    HStack(spacing: 6) {
      Text(verbatim: title)
      KeyCap(key)
    }
    .font(.subheadline)
    .foregroundStyle(.primary.opacity(0.75))
  }
}

private struct KeyCap: View {
  let key: String
  @Environment(\.colorScheme) private var colorScheme
  init(_ key: String) { self.key = key }

  var body: some View {
    Text(verbatim: key)
      .font(.caption.weight(.medium))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(colorScheme.paletteFill(0.12), in: .rect(cornerRadius: 5))
  }
}

private struct PaletteRow: View {
  let row: MacCommandPalette.Row
  let isCurrent: Bool
  let pick: () -> Void
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Button(action: pick) {
      HStack(spacing: 12) {
        icon.frame(width: 28, height: 28)
        // One line, as Spotlight's: the name, then what it is.
        // One text, so a long name ends in one «…».
        Text("\(Text(verbatim: row.title))  \(Text(verbatim: row.caption ?? "").foregroundStyle(colorScheme.paletteInk.opacity(0.65)))")
          .lineLimit(1)
          .font(.title3)
        Spacer(minLength: 0)
        if isCurrent { Image(systemName: "return").foregroundStyle(.secondary) }
      }
      .padding(.horizontal, 14)
      .frame(minHeight: 42)
      .background(colorScheme.paletteFill(isCurrent ? 0.15 : 0), in: .rect(cornerRadius: 18, style: .continuous))
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isCurrent ? .isSelected : [])
  }

  @ViewBuilder
  private var icon: some View {
    switch row.icon {
    case .poster(let url):
      SearchSuggestionPoster(url: url)
    case .person(let person):
      CastAvatarView(name: person.name, photoURL: person.photoURL, style: .circle,
                     diameter: SearchSuggestionPoster.side)
    case .glyph(let name):
      Image(glyph: name).font(.title3)
    case .place(let place):
      place.label.labelStyle(.iconOnly).font(.title3)
    }
  }
}

// MARK: - The text

/// What is typed, Siri's caret, and after them what Return opens.
private struct PaletteQueryLine: View {
  @Bindable var palette: MacCommandPalette
  let current: MacCommandPalette.Row?
  @State private var caret: CGFloat?

  /// After the text as Siri's «— Ask Siri».
  private var ending: String? {
    guard !palette.query.isEmpty, !palette.isSearching else { return nil }
    return "— " + (current?.title ?? "Search".localized)
  }

  private var textWidth: CGFloat {
    (palette.query as NSString).size(withAttributes: [.font: PaletteField.font]).width
  }

  var body: some View {
    PaletteField(text: $palette.query, caret: $caret, prompt: "Palette_Prompt".localized,
                 arrived: palette.fieldArrived)
      .frame(height: 30)
      .overlay(alignment: .leading) {
        if let ending {
          Text(verbatim: ending)
            .font(.title)
            .foregroundStyle(.primary.opacity(0.6))
            .lineLimit(1)
            .padding(.leading, textWidth + 10)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
      }
      .overlay(alignment: .leading) {
        if let caret {
          // Before the prompt, not over its first letter.
          SiriCaret().offset(x: caret - (palette.query.isEmpty ? SiriCaret.width + 2 : SiriCaret.width / 2))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .animation(.easeOut(duration: 0.15), value: ending)
  }
}

private enum SiriColors {
  static let all: [Color] = [.orange, .yellow, .mint, .cyan, .blue, .purple, .pink]
}

private struct SiriCaret: View {
  static let width: CGFloat = 3
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Capsule()
      .fill(colorScheme.paletteInk)
      .frame(width: Self.width, height: 27)
      .background {
        Capsule()
          .fill(LinearGradient(colors: SiriColors.all, startPoint: .topTrailing, endPoint: .bottomLeading))
          .frame(width: 11, height: 31)
          .blur(radius: 5)
      }
      .phaseAnimator(reduceMotion ? [1.0] : [1.0, 0.45]) { view, glow in
        view.opacity(glow)
      } animation: { _ in .easeInOut(duration: 0.7) }
  }
}

/// Siri's light along the edge: once as the panel opens, and while an answer is on its way.
private struct SiriEdgeLight<S: InsettableShape>: View {
  let shape: S
  let isSearching: Bool
  @State private var isOpening = true
  @State private var angle = Angle.zero
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var light: some View {
    shape.strokeBorder(AngularGradient(colors: SiriColors.all + [SiriColors.all[0]], center: .center, angle: angle),
                       lineWidth: 2)
  }

  var body: some View {
    ZStack {
      light.blur(radius: 7)
      light.blur(radius: 1)
    }
    .opacity(isOpening ? 0.95 : isSearching ? 0.55 : 0)
    .animation(.easeInOut(duration: 0.35), value: isSearching)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .onAppear {
      withAnimation(.easeOut(duration: 1.3)) { isOpening = false }
      guard !reduceMotion else { return }
      withAnimation(.easeOut(duration: 1.6)) { angle = .degrees(220) }
    }
  }
}

/// AppKit's own field: SwiftUI's says neither where its caret is nor lets it be drawn.
private struct PaletteField: NSViewRepresentable {
  @Binding var text: String
  /// From the field's leading edge; nil while there is none (a selection, no focus).
  @Binding var caret: CGFloat?
  let prompt: String
  /// The field is in a window and can take the keyboard.
  let arrived: @MainActor (NSTextField) -> Void

  static var font: NSFont { .preferredFont(forTextStyle: .title1) }

  final class Field: NSTextField {
    var caretMoved: (CGFloat?) -> Void = { _ in }
    var arrived: @MainActor (NSTextField) -> Void = { _ in }
    /// SwiftUI is setting the text: the caret is reported after its update.
    var isBeingSet = false
    private var observer: (any NSObjectProtocol)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, window != nil else { return }
        arrived(self)
      }
    }

    override func becomeFirstResponder() -> Bool {
      let became = super.becomeFirstResponder()
      if became, let editor = currentEditor() as? NSTextView {
        editor.insertionPointColor = .clear
        observer = NotificationCenter.default.addObserver(
          forName: NSTextView.didChangeSelectionNotification, object: editor, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.reportCaret() }
        }
        DispatchQueue.main.async { [weak self] in self?.reportCaret() }
      }
      return became
    }

    override func textDidEndEditing(_ notification: Notification) {
      if let observer { NotificationCenter.default.removeObserver(observer) }
      observer = nil
      // The window lends the same editor to its other fields.
      (notification.object as? NSTextView)?.insertionPointColor = .textInsertionPointColor
      super.textDidEndEditing(notification)
      caretMoved(nil)
    }

    func reportCaret() {
      guard !isBeingSet else { return }
      guard let editor = currentEditor() as? NSTextView, let window, editor.selectedRange().length == 0 else {
        return caretMoved(nil)
      }
      let onScreen = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
      caretMoved(convert(window.convertFromScreen(onScreen), from: nil).minX)
    }
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var text: Binding<String>
    init(text: Binding<String>) { self.text = text }

    func controlTextDidChange(_ note: Notification) {
      guard let field = note.object as? Field else { return }
      text.wrappedValue = field.stringValue
      field.reportCaret()
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

  func makeNSView(context: Context) -> Field {
    let field = Field()
    field.arrived = arrived
    field.delegate = context.coordinator
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.font = Self.font
    field.placeholderString = prompt
    field.setAccessibilityLabel(prompt)
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
  }

  func updateNSView(_ field: Field, context: Context) {
    context.coordinator.text = $text
    let isDark = context.environment.colorScheme == .dark
    let appearance: NSAppearance.Name = isDark ? .darkAqua : .aqua
    if field.appearance?.name != appearance {
      field.appearance = NSAppearance(named: appearance)
      field.textColor = isDark ? .white : .black
    }
    field.caretMoved = { x in
      if caret != x { caret = x }
    }
    guard field.stringValue != text else { return }
    field.isBeingSet = true
    field.stringValue = text
    field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    field.isBeingSet = false
    DispatchQueue.main.async { [weak field] in field?.reportCaret() }
  }
}

// MARK: - Into AppKit

private struct PaletteWindowReader: NSViewRepresentable {
  let changed: @MainActor (NSWindow?, ObjectIdentifier) -> Void

  final class Probe: NSView {
    var changed: @MainActor (NSWindow?, ObjectIdentifier) -> Void = { _, _ in }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      report()
    }
    func report() {
      // Not within SwiftUI's own update.
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        changed(window, ObjectIdentifier(self))
      }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  func makeNSView(context: Context) -> Probe { Probe() }

  func updateNSView(_ view: Probe, context: Context) {
    view.changed = changed
    view.report()
  }

  static func dismantleNSView(_ view: Probe, coordinator: ()) {
    view.changed(nil, ObjectIdentifier(view))
  }
}

private struct PaletteSurfaceReader: NSViewRepresentable {
  let palette: MacCommandPalette

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    palette.surface = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) { palette.surface = view }
}
#endif
