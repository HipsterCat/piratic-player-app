//
//  PickerSheet.swift
//  Piratic
//
//  The title page's list sheet, one control for every "pick one of these" it asks:
//  Choose a Version, and Download's seasons → episodes (Sasha, 2026-12-03: «надо
//  переиспользовать тот же контрол, где версии на выбор предлагались, однако в виде
//  пейджа, как у Эпл»). A row is a picture, an optional eyebrow, a title, a subtitle and
//  a trailing control; a page is a system list in a navigation stack with the sheet's
//  close button, so a second page is a push with the system Back. The row itself is
//  PiraticUI's `PickerSheetRow`.
//
//  iOS / iPadOS / macOS. tvOS keeps its own compact version sheet.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif
import PiraticUI
import KinoPubBackend
import PiraticMedia

#if !os(tvOS)

/// Choose a Version's row: the hero's playback line (runtime, quality, sound, voicing,
/// CC) under the title in place of a typed subtitle; what does not fit gives way as in
/// the hero — the voicing, then the studio.
extension PickerSheetRow {
  init(thumbURL: URL?, thumb: PickerSheetThumb = .still, eyebrow: String? = nil,
       title: String, subtitle: String? = nil, facts: TitlePlaybackFacts?,
       playback: PickerSheetPlayback? = nil, badge: AnyView? = nil, isDownloaded: Bool = false,
       @ViewBuilder trailing: @escaping () -> Trailing) {
    self.init(thumbURL: thumbURL, thumb: thumb, eyebrow: eyebrow, title: title, subtitle: subtitle,
              detail: facts.flatMap { $0.isEmpty ? nil : AnyView(PickerSheetFactsLine(facts: $0)) },
              playback: playback, badge: badge, isDownloaded: isDownloaded, trailing: trailing)
  }
}

extension PickerSheetRow where Trailing == EmptyView {
  init(thumbURL: URL?, thumb: PickerSheetThumb = .still, eyebrow: String? = nil,
       title: String, subtitle: String? = nil, facts: TitlePlaybackFacts?,
       playback: PickerSheetPlayback? = nil, badge: AnyView? = nil, isDownloaded: Bool = false) {
    self.init(thumbURL: thumbURL, thumb: thumb, eyebrow: eyebrow, title: title,
              subtitle: subtitle, facts: facts, playback: playback, badge: badge, isDownloaded: isDownloaded,
              trailing: { EmptyView() })
  }
}

private struct PickerSheetFactsLine: View {
  let facts: TitlePlaybackFacts

  var body: some View {
    ViewThatFits(in: .horizontal) {
      row(facts)
      row(facts.trimmed(voicing: true))
      row(facts.trimmed(voicing: true, studio: true))
    }
  }

  private func row(_ facts: TitlePlaybackFacts) -> some View {
    HStack(spacing: MediaItemHeroView.metaSpacing) {
      TitlePlaybackItems(facts: facts)
    }
    .lineLimit(1)
    .fixedSize()
  }
}

extension PickerSheetPlayback {
  init(_ variant: PlaybackVariant) {
    self.init(durationSeconds: variant.duration,
              progress: variant.isWatched ? nil : variant.watchProgress.resumeFraction,
              isWatched: variant.isWatched)
  }

  /// An episode's still that does not play: the time chip and progress, no circle.
  init(episode: Episode) {
    self.init(durationSeconds: episode.duration,
              progress: episode.watchProgress.resumeFraction,
              isWatched: episode.showsWatched,
              showsPlay: false)
  }
}

/// A clickable row's light under the pointer or keyboard focus (focus = hover), the
/// player sidebar's episode rows' plate.
private struct PickerSheetRowHighlight: ViewModifier {
  /// Told when the light comes and goes, for a list that hides the separators beside it.
  var onChange: ((Bool) -> Void)? = nil
  @Environment(\.isFocused) private var isFocused
  @State private var isHovered = false

  func body(content: Content) -> some View {
    content
      // The still answers the row: hover anywhere on it = hover on the picture.
      .environment(\.pickerSheetRowHighlighted, isHovered || isFocused)
      .padding(.horizontal, 6)
      .background(.primary.opacity(isHovered || isFocused ? 0.08 : 0),
                  in: .rect(cornerRadius: 10, style: .continuous))
      .contentShape(.rect(cornerRadius: 10, style: .continuous))
      .padding(.horizontal, -6)
      .onHover { isHovered = $0 }
      .animation(.easeOut(duration: 0.12), value: isHovered || isFocused)
      .onChange(of: isHovered || isFocused) { _, lit in onChange?(lit) }
  }
}

extension View {
  /// Lights a clickable picker row under the pointer or keyboard focus.
  func pickerSheetRowHighlight(onChange: ((Bool) -> Void)? = nil) -> some View {
    modifier(PickerSheetRowHighlight(onChange: onChange))
  }

  /// A picker sheet page's chrome: its title in the bar and the sheet's close button, on
  /// the root and on every pushed page alike (the TV app keeps the cross on the episodes
  /// page beside Back).
  func pickerSheetPage(_ title: String, subtitle: String? = nil, foldAll: PickerSheetFoldAll? = nil,
                       close: @escaping () -> Void) -> some View {
    modifier(PickerSheetPageChrome(title: title, subtitle: subtitle, foldAll: foldAll, close: close))
  }
}

#if os(macOS)
/// A Mac picker sheet's rows, Choose a Version's shape, shared so every sheet built on
/// `PickerSheetRow` has the same insets, hover plate and separators (Sasha 2026-12-09:
/// Download's season sheet sat in a system list with its own, tighter insets). Not a
/// `List`: rows stack at their own height, the separators start at the text's edge and
/// give way beside the lit row, as in a system list.
struct PickerSheetRowStack<Item: Identifiable, Row: View>: View {
  let items: [Item]
  /// The rows' picture, for the separators' leading edge.
  var thumb: PickerSheetThumb = .playableStill
  /// One row, already a button; its label ends with `pickerSheetStackRow(onHighlight:)`.
  @ViewBuilder let row: (Item, _ onHighlight: @escaping (Bool) -> Void) -> Row

  @State private var highlightedID: Item.ID?

  var body: some View {
    VStack(spacing: 0) {
      ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
        let id = item.id
        if index > 0 {
          Divider()
            .padding(.leading, thumb.size.width + PickerSheetRow<EmptyView>.thumbSpacing)
            .opacity(highlightedID == id || highlightedID == items[index - 1].id ? 0 : 1)
        }
        row(item) { lit in
          if lit {
            highlightedID = id
          } else if highlightedID == id {
            highlightedID = nil
          }
        }
      }
    }
    .padding(.horizontal, PickerSheetLayout.sideInset)
  }
}
#endif

/// A picker sheet's insets, one set for every sheet built on `PickerSheetRow`.
enum PickerSheetLayout {
  /// The Mac sheet's side inset; anything above the rows (a header row) uses it too.
  static let sideInset: CGFloat = 16
  /// A stack row's cell around its content: the light fills it up to the separators.
  static let cellPadding: CGFloat = 4
}

extension View {
  /// A `PickerSheetRowStack` row's label: the light fills the cell up to its separators.
  func pickerSheetStackRow(onHighlight: @escaping (Bool) -> Void) -> some View {
    padding(.vertical, PickerSheetLayout.cellPadding)
      .pickerSheetRowHighlight(onChange: onHighlight)
  }
}

/// «Свернуть все» / «Развернуть все» in the bar's top right corner, for a sheet that lists
/// seasons (Sasha, 2026-12-25). The close button stands across from it, as beside the Info
/// popup's «…».
struct PickerSheetFoldAll {
  let isAllCollapsed: Bool
  /// Nil with nothing to fold: no button; the close button leads all the same.
  let toggle: (() -> Void)?

  @MainActor fileprivate func button(_ toggle: @escaping () -> Void) -> some View {
    let title: LocalizedStringKey = isAllCollapsed ? "EpisodeList_ExpandAll" : "EpisodeList_CollapseAll"
    return Button(action: toggle) {
      Label(title, systemImage: isAllCollapsed ? "arrow.up.and.line.horizontal.and.arrow.down"
                                               : "arrow.down.and.line.horizontal.and.arrow.up")
        .labelStyle(.iconOnly)
        .contentTransition(.symbolEffect(.replace))
    }
    .help(Text(title))
    .accessibilityIdentifier("piratic.episodeList.collapseAll")
  }
}

private struct PickerSheetPageChrome: ViewModifier {
  let title: String
  let subtitle: String?
  let foldAll: PickerSheetFoldAll?
  let close: () -> Void

  func body(content: Content) -> some View {
#if os(iOS) || os(visionOS)
    content
      .navigationTitle(Text(verbatim: title))
      .modifier(Subtitle(text: subtitle))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: foldAll == nil ? .topBarTrailing : .cancellationAction) {
          Button(role: .close, action: close)
        }
        if let foldAll, let toggle = foldAll.toggle {
          ToolbarItem(placement: .primaryAction) { foldAll.button(toggle) }
        }
      }
#else
    // The Info sheet's shape, as every Mac sheet of ours (Sasha 2026-12-05, again
    // 2026-12-07 on Download's season sheet): the glass xmark leading, the title centred,
    // the list scrolling under them; no «Закрыть» row at the bottom.
    content
      .scrollBounceBehavior(.basedOnSize)
      .scrollEdgeEffectStyle(.soft, for: .top)
      .safeAreaBar(edge: .top) { macHeader }
      // A click beside the sheet closes it, as beside the Info panel (Sasha, 2026-12-09).
      .modifier(SheetClosesOnOutsideClick(close: close))
#endif
  }

#if os(iOS) || os(visionOS)
  private struct Subtitle: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
#if os(iOS)
      if let text { content.navigationSubtitle(Text(verbatim: text)) } else { content }
#else
      content
#endif
    }
  }
#endif

#if os(macOS)
  private var macHeader: some View {
    HStack {
      SheetCloseButton(action: close)
      Spacer(minLength: 0)
      if let foldAll, let toggle = foldAll.toggle {
        macFoldButton(foldAll, toggle)
      }
    }
    .overlay {
      VStack(spacing: 1) {
        Text(verbatim: title)
          .font(.headline)
        if let subtitle {
          Text(verbatim: subtitle)
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      .lineLimit(1)
      .padding(.horizontal, 56)
    }
    .padding(.horizontal, SheetCloseButton.inset)
    .padding(.top, SheetCloseButton.inset)
    .padding(.bottom, 6)
  }

  /// The xmark's own circle: its hidden glyph sizes it, whatever the symbol over it.
  private func macFoldButton(_ foldAll: PickerSheetFoldAll, _ toggle: @escaping () -> Void) -> some View {
    Image(systemName: "xmark")
      .font(.title3.weight(.medium))
      .padding(9)
      .hidden()
      .overlay {
        foldAll.button(toggle)
          .buttonStyle(MacBarCircleStyle())
      }
      .piraticGlass(in: Circle(), interactive: true)
  }

  /// The whole circle takes the click.
  private struct MacBarCircleStyle: ButtonStyle {
    // Spelled out: the app has a `Configuration` of its own.
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
      configuration.label
        .font(.body.weight(.medium))
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Circle())
    }
  }
#endif
}

#if os(macOS)
/// Closes a window sheet on a click in the window it hangs from. A system sheet blocks
/// that window, so the click would only beep; it is taken here and goes nowhere, as the
/// Info panel's Escape does. Watches only while the sheet is up.
struct SheetClosesOnOutsideClick: ViewModifier {
  let close: () -> Void
  @State private var monitor: Any?

  func body(content: Content) -> some View {
    content
      // A finger's tap there: touches never reach the monitor below.
      .onWindowTouchTap(isActive: true, inSheetParent: true) { _ in close() }
      .onAppear {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
          // Only the window under the sheet: a click in the sheet itself, or in another
          // window, goes where it was aimed.
          guard let window = event.window, window.attachedSheet != nil else { return event }
          close()
          return nil
        }
      }
      .onDisappear {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
      }
  }
}
#endif

#endif
