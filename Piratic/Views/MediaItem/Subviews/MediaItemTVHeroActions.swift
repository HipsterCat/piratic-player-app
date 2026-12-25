#if os(tvOS)
import KinoPubBackend
import PiraticMedia
import PiraticUI
import SwiftUI
import UIKit

/// One of the title hero's buttons on Apple TV: its look from `MediaActionCatalog`, what a
/// press does, and its menu.
struct MediaItemTVHeroButton {
  var appearance: MediaActionAppearance
  var hint: String? = nil
  var opensMenuOnPress = false
  var menu: TVHeroAction.Menu? = nil
  /// Gets the button's own mark for `PlaybackLauncher.nextSource`, so that only it spins.
  var press: (_ source: UUID) -> Void = { _ in }
}

/// The row of them. Only this small view watches the launcher: a press redraws the row,
/// not the hero.
struct MediaItemTVHeroActions: View {
  let buttons: [MediaItemTVHeroButton]
  let entry: MediaActionID
  let link: TVHeroActionRowLink
  let onLightPage: Bool
  let onFocusChange: (MediaActionID?) -> Void
  let onFocusLeftHero: () -> Void

  @ObservedObject private var launcher = PlaybackLauncher.shared
  @State private var sources = Dictionary(uniqueKeysWithValues: MediaActionID.allCases.map { ($0, UUID()) })

  var body: some View {
    TVHeroActionRow(buttons.map(action), entry: entry, link: link, onLightPage: onLightPage, onFocusChange: onFocusChange,
                    onFocusLeftHero: onFocusLeftHero)
  }

  private func action(_ button: MediaItemTVHeroButton) -> TVHeroAction {
    let source = sources[button.appearance.id] ?? UUID()
    return TVHeroAction(button.appearance,
                        isLaunching: launcher.pendingItemID != nil && launcher.pendingSource == source,
                        hint: button.hint,
                        opensMenuOnPress: button.opensMenuOnPress,
                        menu: button.menu,
                        press: { button.press(source) })
  }
}

// MARK: - Menus

/// The rows of the hero buttons' menus.
@MainActor
enum MediaItemTVHeroMenus {
  /// A row that runs once the menu has gone: what it opens (a sheet, an alert, another
  /// page) cannot come up over a menu that is still closing.
  static func row(_ title: String, symbol: String?, destructive: Bool = false,
                  _ work: @escaping () -> Void) -> UIAction {
    UIAction(title: title, image: symbol.flatMap { UIImage(systemName: $0) },
             attributes: destructive ? .destructive : []) { _ in
      TVContextMenuHandoff.afterMenuCloses(work)
    }
  }

  static func group(_ title: String, _ children: [UIMenuElement]) -> UIMenu {
    UIMenu(title: title, options: .displayInline, children: children)
  }

  /// The folders, checked where the title is. The menu stays open while they are toggled;
  /// a toggle runs at once.
  static func bookmarkFolders(_ folders: [Bookmark], containing ids: Set<Int>,
                              toggle: @escaping (Bookmark) -> Void,
                              newFolder: (() -> Void)?,
                              flipCheck: @escaping (String) -> Void) -> [UIMenuElement] {
    var rows: [UIMenuElement] = folders.map { folder in
      let id = "folder.\(folder.id)"
      return UIAction(title: folder.title, identifier: UIAction.Identifier(id),
                      attributes: .keepsMenuPresented,
                      state: ids.contains(folder.id) ? .on : .off) { _ in
        toggle(folder)
        flipCheck(id)
      }
    }
    if rows.isEmpty {
      rows = [UIAction(title: "No bookmark folders yet".localized, attributes: .disabled) { _ in }]
    }
    var elements: [UIMenuElement] = [group("Bookmarks".localized, rows)]
    if let newFolder {
      elements.append(group("", [row("New Folder".localized, symbol: "plus.circle", newFolder)]))
    }
    return elements
  }
}
#endif
