//
//  BookmarkFolderDeletion.swift
//  Piratic
//
//  «Удалить папку» for a bookmark folder on the Mac, iPad and iPhone (Sasha, 2027-01-01):
//  one question and one way out of every list, wherever the menu was opened. Apple TV's
//  «Моё» asks and deletes through `LibraryModel`.
//

#if !os(tvOS)
import SwiftUI
import KinoPubBackend
import PiraticUI

extension Notification.Name {
  /// A bookmark folder is gone from the account; `object` is its id.
  static let bookmarkFolderDidDelete = Notification.Name("bookmarkFolderDidDelete")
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

/// The menu row; it only asks, `bookmarkFolderDeletion(_:)` deletes.
struct DeleteBookmarkFolderButton: View {
  let action: () -> Void

  var body: some View {
    Button(role: .destructive, action: action) {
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

  func onBookmarkFolderDeleted(_ action: @escaping (Int) -> Void) -> some View {
    onReceive(NotificationCenter.default.publisher(for: .bookmarkFolderDidDelete)) { note in
      if let id = note.object as? Int { action(id) }
    }
  }
}
#endif
