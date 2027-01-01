//
//  BookmarkFolderActions.swift
//  Piratic
//
//  A bookmark folder's menu on the Mac, iPad and iPhone (Sasha, 2027-01-01): «Переименовать
//  на сайте» and «Удалить папку», the same wherever the menu was opened. Apple TV's «Моё»
//  deletes through `LibraryModel` and has no renaming: it has no browser.
//

#if !os(tvOS)
#if os(macOS)
import AppIntents
import AppKit
#endif
import SwiftUI
import KinoPubBackend
import PiraticUI

extension Notification.Name {
  /// A bookmark folder is gone from the account; `object` is its id.
  static let bookmarkFolderDidDelete = Notification.Name("bookmarkFolderDidDelete")
  /// The folder list was read again after a visit to the site's rename page.
  static let bookmarkFoldersDidReload = Notification.Name("bookmarkFoldersDidReload")
}

/// Кинопаб's API renames no folder and none of its apps do; only its site has the page, and
/// it needs the browser's own sign-in. The app opens it and reads the names again when the
/// viewer is back.
@MainActor
enum BookmarkFolderRename {
  /// Opened on the site and not seen renamed yet; given up on after `patience`.
  private static var waiting: (folder: Bookmark, since: Date)?
  private static let patience: TimeInterval = 10 * 60

  nonisolated static func pageURL(folderID: Int) -> URL? {
    guard folderID > 0 else { return nil }
    return URL(string: "https://kino.watch/favorites/update?id=\(folderID)")
  }

  static func opened(_ folder: Bookmark) {
    waiting = (folder, Date())
  }

  static func appDidBecomeActive() {
    guard let (folder, since) = waiting else { return }
    if Date().timeIntervalSince(since) > patience { waiting = nil }
    Task {
      let folders = await BookmarkFoldersStore.shared.reload(using: BookmarkQuickAdd.Services.app.content)
      guard folders.first(where: { $0.id == folder.id })?.title != folder.title else { return }
      waiting = nil
      NotificationCenter.default.post(name: .bookmarkFoldersDidReload, object: nil)
    }
  }
}

@MainActor
enum BookmarkFolderDeletion {
  static func delete(_ folder: Bookmark, services: BookmarkQuickAdd.Services = .app,
                     onError: @escaping @MainActor (Error) -> Void) {
    Task {
      do {
        try await services.actions.removeBookmarkFolder(id: folder.id)
      } catch {
        onError(error)
        return
      }
      let store = BookmarkFoldersStore.shared
      let left = store.folders.filter { $0.id != folder.id }
      store.adopt(left)
      // The glyph of every title that was only in this folder.
      let membership = BookmarkMembershipStore.shared
      membership.keepOnly(folders: Set(left.map(\.id)), epoch: membership.epoch)
      services.contentStore.invalidateBookmarkMembership()
      NotificationCenter.default.post(name: .bookmarkFolderDidDelete, object: folder.id)
      NotificationCenter.default.post(name: .bookmarkMembershipDidChange, object: nil)
    }
  }
}

#if os(macOS)
/// Put behind a sidebar row: macOS 27 heads its context menu with «Ask Siri» when the table has
/// an App Intents data source, and SwiftUI gives every `List` one.
struct SidebarWithoutAskSiri: NSViewRepresentable {
  func makeNSView(context: Context) -> Finder { Finder() }
  func updateNSView(_ view: Finder, context: Context) { view.clear() }

  final class Finder: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      clear()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func clear() {
#if compiler(>=6.4)
      guard #available(macOS 27, *) else { return }
      var view = superview
      while let current = view, !(current is NSTableView) { view = current.superview }
      (view as? NSTableView)?.appIntentsDataSource = nil
#endif
    }
  }
}
#endif

/// The folder's menu. Deleting only asks here, `bookmarkFolderDeletion(_:)` deletes.
struct BookmarkFolderMenuItems: View {
  let folder: Bookmark
  let onDelete: () -> Void
  @Environment(\.openURL) private var openURL

  var body: some View {
    if let page = BookmarkFolderRename.pageURL(folderID: folder.id) {
      Button {
        BookmarkFolderRename.opened(folder)
        openURL(page)
      } label: {
        Label("Bookmark_RenameOnSite", systemImage: "pencil")
      }
    }
    Button(role: .destructive, action: onDelete) {
      Label("Delete Folder", systemImage: "trash")
    }
    .systemDestructiveTint()
  }
}

extension View {
  /// Asks about the folder put in `folder`, then deletes it.
  func bookmarkFolderDeletion(_ folder: Binding<Bookmark?>,
                              onError: @escaping @MainActor (Error) -> Void) -> some View {
    alert("Delete Folder",
          isPresented: Binding(get: { folder.wrappedValue != nil },
                               set: { if !$0 { folder.wrappedValue = nil } }),
          presenting: folder.wrappedValue) { asked in
      Button("Delete Folder", role: .destructive) {
        BookmarkFolderDeletion.delete(asked, onError: onError)
      }
      Button("Cancel", role: .cancel) {}
    } message: { asked in
      Text(String(format: "Delete Folder Confirmation".localized, asked.title))
    }
  }

  /// Once, on the shell: back in the app, the names may have changed on the site.
  func watchesBookmarkFolderRename() -> some View {
#if os(macOS)
    let active = NSApplication.didBecomeActiveNotification
#else
    let active = UIApplication.didBecomeActiveNotification
#endif
    return onReceive(NotificationCenter.default.publisher(for: active)) { _ in
      BookmarkFolderRename.appDidBecomeActive()
    }
  }

  func onBookmarkFoldersReloaded(_ action: @escaping () -> Void) -> some View {
    onReceive(NotificationCenter.default.publisher(for: .bookmarkFoldersDidReload)) { _ in action() }
  }

  func onBookmarkFolderDeleted(_ action: @escaping (Int) -> Void) -> some View {
    onReceive(NotificationCenter.default.publisher(for: .bookmarkFolderDidDelete)) { note in
      if let id = note.object as? Int { action(id) }
    }
  }
}
#endif
