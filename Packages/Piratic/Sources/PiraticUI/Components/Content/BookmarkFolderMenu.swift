//
//  BookmarkFolderMenu.swift
//  PiraticUI
//
//  «Сохранить в папку…»: the one list of bookmark folders behind the Home banner's and the
//  title page's Bookmarks, their «…» and every card menu (Sasha, 2026-12-27: «везде одинаково
//  писать и делать»). The folders are names alone («закладки не папки внутри же»), and a line
//  parts them from New Folder. No heading: the row or the button that opened it already says
//  what it is.
//

import SwiftUI
#if os(tvOS)
import UIKit
#endif

public enum BookmarkFolderMenu {
  /// The row that opens the folders.
  public static let saveGlyph = "bookmark"
  public static let newFolderGlyph = "plus.circle"

  public static func folder(id: Int, title: String, isOn: Bool,
                            toggle: @escaping () -> Void) -> MediaCardContextAction {
    MediaCardContextAction(id: "bookmark-folder-\(id)", title: title, systemImage: nil,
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
        folder.label
      }
    }
    if !footer.isEmpty { Divider() }
    ForEach(footer) { item in
      Button(action: item.handler) {
        item.label
      }
    }
    .labelStyle(.titleAndIcon)
  }
}

#if os(tvOS)
public extension BookmarkFolderMenu {
  /// The words in place of folders: never enabled, unlike the rows `elements` holds back.
  @MainActor static let emptyRow = UIAction.Identifier("no-bookmark-folders")

  /// The system makes room for its checkmark only while some row has one, so the first folder
  /// checked in an open menu pushed every name aside. There the checkmark is the row's image,
  /// and an unchecked row has the same one unseen. VoiceOver reads the system's state, so with
  /// it on the rows keep that.
  @MainActor
  private static func setCheck(_ isOn: Bool, on row: UIAction, drawn: Bool) {
    guard drawn else {
      row.state = isOn ? .on : .off
      return
    }
    let mark = UIImage(systemName: "checkmark")
    row.image = isOn ? mark : mark?.withTintColor(.clear, renderingMode: .alwaysOriginal)
  }

  /// Turns the checkmark of a row in the open menu.
  @MainActor
  static func flipCheck(of row: UIAction) {
    if let image = row.image {
      setCheck(image.renderingMode == .alwaysOriginal, on: row, drawn: true)
    } else {
      setCheck(row.state != .on, on: row, drawn: false)
    }
  }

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
    let drawsCheck = flipCheck != nil && !UIAccessibility.isVoiceOverRunning
    var rows = folders.map { folder in
      let row = UIAction(title: folder.title, identifier: UIAction.Identifier(folder.id),
                         attributes: flipCheck == nil ? [] : .keepsMenuPresented) { _ in
        guard let flipCheck else { return TVContextMenuHandoff.afterMenuCloses(folder.handler) }
        folder.handler()
        flipCheck(folder.id)
      }
      setCheck(folder.isOn, on: row, drawn: drawsCheck)
      return row
    }
    if rows.isEmpty, let emptyText, !emptyText.isEmpty {
      rows = [UIAction(title: emptyText, identifier: emptyRow, attributes: .disabled) { _ in }]
    }
    // Its alert cannot come up over a menu that is still closing.
    let last = footer.map { item in
      UIAction(title: item.title, image: item.systemImage.flatMap { UIImage(systemName: $0) }) { _ in
        TVContextMenuHandoff.afterMenuCloses(item.handler)
      }
    }
    guard opensUpward else { return TVUIKitContextMenuBuilder.ruled([rows, last]) }
    // The folder next to the button takes focus; `TVPageMenuButton.menuOpensUpward` enables
    // the rest once the menu is open.
    if !folders.isEmpty {
      for row in rows.dropFirst() + last { row.attributes.insert(.disabled) }
    }
    return TVUIKitContextMenuBuilder.ruled([last.reversed(), rows.reversed()])
  }
}
#endif
