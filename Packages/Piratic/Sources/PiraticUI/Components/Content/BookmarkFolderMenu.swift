//
//  BookmarkFolderMenu.swift
//  PiraticUI
//
//  «Сохранить в папку…»: the one list of bookmark folders behind the Home banner's and the
//  title page's Bookmarks, their «…» and every card menu (Sasha, 2026-12-27: «везде одинаково
//  писать и делать»). Each row has a symbol, so the names keep one line whether or not any
//  folder is checked. No heading: the row or the button that opened it already says what it is.
//

import SwiftUI
#if os(tvOS)
import UIKit
#endif

public enum BookmarkFolderMenu {
  /// The row that opens the folders.
  public static let saveGlyph = "bookmark"
  public static let folderGlyph = "folder"
  public static let newFolderGlyph = "plus.circle"

  public static func folder(id: Int, title: String, isOn: Bool,
                            toggle: @escaping () -> Void) -> MediaCardContextAction {
    MediaCardContextAction(id: "bookmark-folder-\(id)", title: title, systemImage: folderGlyph,
                           isSelection: true, isOn: isOn, handler: toggle)
  }

  public static func newFolder(title: String, create: @escaping () -> Void) -> MediaCardContextAction {
    MediaCardContextAction(id: "new-bookmark-folder", title: title, systemImage: newFolderGlyph, handler: create)
  }
}

/// The rows, in a SwiftUI menu.
public struct BookmarkFolderMenuRows: View {
  private let folders: [MediaCardContextAction]
  private let footer: [MediaCardContextAction]
  private let emptyText: String

  public init(folders: [MediaCardContextAction], footer: [MediaCardContextAction], emptyText: String) {
    self.folders = folders
    self.footer = footer
    self.emptyText = emptyText
  }

  public var body: some View {
    if folders.isEmpty {
      Text(verbatim: emptyText)
    }
    ForEach(folders) { folder in
      Toggle(isOn: Binding(get: { folder.isOn }, set: { _ in folder.handler() })) {
        Label(folder.title, systemImage: folder.systemImage)
      }
    }
    .labelStyle(.titleAndIcon)
    ForEach(footer) { item in
      Button(action: item.handler) {
        Label(item.title, systemImage: item.systemImage)
      }
    }
    .labelStyle(.titleAndIcon)
  }
}

#if os(tvOS)
public extension BookmarkFolderMenu {
  /// The words in place of folders: never enabled, unlike the rows `elements` holds back.
  @MainActor static let emptyRow = UIAction.Identifier("no-bookmark-folders")

  /// The rows, in a UIKit menu.
  /// - Parameters:
  ///   - opensUpward: the menu stands over its button, so it reads from the bottom: the first
  ///     folder next to the button, New Folder on top. Only for a `TVPageMenuButton` with
  ///     `menuOpensUpward`, which enables the rows this leaves disabled.
  ///   - flipCheck: the menu stays open while folders are toggled, and this turns the
  ///     checkmark of a row (`UIAction.identifier`) in it. Nil: a pick closes the menu.
  @MainActor
  static func elements(folders: [MediaCardContextAction], footer: [MediaCardContextAction],
                       emptyText: String?, opensUpward: Bool = false,
                       flipCheck: ((String) -> Void)? = nil) -> [UIMenuElement] {
    var rows: [UIMenuElement] = folders.map { folder in
      UIAction(title: folder.title, image: UIImage(systemName: folder.systemImage),
               identifier: UIAction.Identifier(folder.id),
               attributes: flipCheck == nil ? [] : .keepsMenuPresented,
               state: folder.isOn ? .on : .off) { _ in
        guard let flipCheck else { return TVContextMenuHandoff.afterMenuCloses(folder.handler) }
        folder.handler()
        flipCheck(folder.id)
      }
    }
    if rows.isEmpty, let emptyText, !emptyText.isEmpty {
      rows = [UIAction(title: emptyText, identifier: emptyRow, attributes: .disabled) { _ in }]
    }
    // Its alert cannot come up over a menu that is still closing.
    rows += footer.map { item in
      UIAction(title: item.title, image: UIImage(systemName: item.systemImage)) { _ in
        TVContextMenuHandoff.afterMenuCloses(item.handler)
      }
    }
    guard opensUpward else { return rows }
    // The folder next to the button takes focus; `TVPageMenuButton.menuOpensUpward` enables
    // the rest once the menu is open.
    if !folders.isEmpty {
      for case let row as UIAction in rows.dropFirst() { row.attributes.insert(.disabled) }
    }
    return rows.reversed()
  }
}
#endif
