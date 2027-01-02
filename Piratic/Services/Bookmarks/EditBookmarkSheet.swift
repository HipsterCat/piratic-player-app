//
//  EditBookmarkSheet.swift
//  Piratic
//
//  «Изменить закладку» — Safari's Edit Bookmark sheet, opened from the chevron of the
//  «Добавлено в Закладки ⌄» banner (Sasha, 2026-12-07, with Safari iOS screenshots):
//  the trash leading, the ✓ trailing, the title's card, «Новая папка» and «Папки» with the one
//  the title is in checked. Every folder at once, not behind Safari's «Показать все места…»
//  (Sasha, 2027-01-01).
//  One folder, as in Safari: ✓ leaves the title in the checked one alone. Under them the connected
//  services' own lists (`BookmarkPlaces`), each on or off at a tap.
//

#if !os(tvOS)
import SwiftUI
import KinoPubBackend
import PiraticUI

struct EditBookmarkSheet: View {
  let banner: BookmarkAddedBanner
  let onBanner: @MainActor (BookmarkAddedBanner) -> Void
  let onError: @MainActor (Error) -> Void

  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var folders = BookmarkFoldersStore.shared
  @State private var selected: Int
  @State private var services = BookmarkPlaces()
#if !os(macOS)
  @State private var detent: PresentationDetent
#endif
  @State private var newFolderPrompt = false
  @State private var newFolderName = ""
  @State private var isCreating = false

  init(banner: BookmarkAddedBanner,
       onBanner: @escaping @MainActor (BookmarkAddedBanner) -> Void,
       onError: @escaping @MainActor (Error) -> Void) {
    self.banner = banner
    self.onBanner = onBanner
    self.onError = onError
    _selected = State(initialValue: banner.folderID)
#if !os(macOS)
    let rows = (banner.isLocal ? 1 : BookmarkFoldersStore.shared.folders.count) + SavedTitlesSource.connected.count
    _detent = State(initialValue: rows > Self.rowsInHalfSheet ? .large : .medium)
#endif
  }

  var body: some View {
#if os(macOS)
    form
      .scrollBounceBehavior(.basedOnSize)
      .scrollEdgeEffectStyle(.soft, for: .top)
      .safeAreaBar(edge: .top) { macHeader }
      .scrollEdgeEffectStyle(.soft, for: .bottom)
      // Under the lists, never in their box, and in sight however many folders there are.
      .safeAreaBar(edge: .bottom) {
        if canPick {
          newFolderButton
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 10)
            .padding([.horizontal, .bottom], SheetCloseButton.inset)
        }
      }
      .frame(width: 420)
      .frame(minHeight: 340, idealHeight: idealHeight)
      .onExitCommand { dismiss() }
      .folderPrompt(isPresented: $newFolderPrompt, name: $newFolderName, create: createFolder)
#else
    NavigationStack {
      form
        .navigationTitle(Text("Edit Bookmark"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(role: .destructive, action: remove) {
              Label("Remove from Bookmarks", systemImage: "trash")
            }
            .tint(.red)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button(role: .confirm, action: apply)
          }
        }
    }
    .presentationDetents([.medium, .large], selection: $detent)
    .folderPrompt(isPresented: $newFolderPrompt, name: $newFolderName, create: createFolder)
#endif
  }

  // MARK: - Form

  private var form: some View {
    Form {
      if let subject {
        Section { card(subject) }
      }
#if !os(macOS)
      // Above the folders: under a long list it would be off the screen.
      if canPick {
        Section { newFolderButton }
      }
#endif
      Section {
        ForEach(shownFolders) { folderRow($0) }
      } header: {
        Text("Folders")
      }
      if !services.places.isEmpty {
        Section {
          ForEach(services.places) { place in
            row(place.source.title, systemImage: place.source.systemImage, isOn: place.isSaved) {
              services.toggle(place.source, onError: onError)
            }
          }
        }
      }
    }
    .formStyle(.grouped)
    .animation(.default, value: shownFolders.map(\.id))
    .animation(.default, value: services.places.map(\.id))
    .task { await services.load(itemID: banner.itemID) }
  }

  private var newFolderButton: some View {
    Button {
      newFolderName = ""
      newFolderPrompt = true
    } label: {
      if isCreating {
        ProgressView().controlSize(.small)
      } else {
        Label("New Folder", systemImage: BookmarkFolderMenu.newFolderGlyph)
      }
    }
    .disabled(isCreating)
  }

  private func card(_ subject: BookmarkSubject) -> some View {
    HStack(spacing: 14) {
      // The plate stays under the poster: a title nobody has a poster for leaves no hole.
      ZStack {
        ArtworkPlate()
        if !subject.posters.isEmpty {
          FallbackRemoteImage(urls: subject.posters, contentMode: .fill, size: Self.posterSize)
        }
      }
      .frame(width: Self.posterSize.width, height: Self.posterSize.height)
      .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: subject.title)
          .font(.headline)
          .lineLimit(2)
        if let year = subject.year {
          Text(verbatim: String(year))
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .combine)
  }

  /// Every folder wears the sidebar's bookmark, whatever it is called (Sasha, 2027-01-01).
  private func folderRow(_ folder: Folder) -> some View {
    row(folder.title, systemImage: "bookmark", isOn: folder.id == selected) { selected = folder.id }
  }

  private func row(_ title: String, systemImage: String, isOn: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Image(systemName: systemImage)
          .font(.body.weight(.medium))
          .foregroundStyle(.tint)
          .frame(width: 28, height: 28)
          .background(.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        Text(verbatim: title)
          .foregroundStyle(.primary)
          .lineLimit(1)
        Spacer(minLength: 0)
        if isOn {
          Image(systemName: "checkmark")
            .font(.body.weight(.semibold))
            .foregroundStyle(.tint)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }

#if os(macOS)
  /// The Info sheet's header: the trash on the xmark's glass circle leading, the title
  /// centred, the accent ✓ trailing. «Новая папка» stands at the sheet's foot.
  private var macHeader: some View {
    HStack {
      Button(action: remove) {
        Label("Remove from Bookmarks", systemImage: "trash")
          .labelStyle(.iconOnly)
          .font(.title3.weight(.medium))
          .foregroundStyle(.red)
          .padding(9)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .glassEffect(.regular.interactive(), in: Circle())
      .help(Text("Remove from Bookmarks"))
      Spacer(minLength: 0)
      Button(action: apply) {
        Label("Done", systemImage: "checkmark")
          .labelStyle(.iconOnly)
          .font(.title3.weight(.semibold))
          .foregroundStyle(.white)
          .padding(9)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .piraticGlass(in: Circle(), tint: .accentColor, interactive: true)
      .keyboardShortcut(.defaultAction)
      .help(Text("Done"))
    }
    .overlay {
      Text("Edit Bookmark")
        .font(.headline)
        .lineLimit(1)
        .padding(.horizontal, 96)
    }
    .padding(.horizontal, SheetCloseButton.inset)
    .padding(.top, SheetCloseButton.inset)
  }
#endif

  // MARK: - Folders

  /// A row of the list: kino.pub's folders, or the device's own «Закладки».
  struct Folder: Identifiable {
    let id: Int
    let title: String
  }

  private static let posterSize = CGSize(width: 44, height: 66)

  private var subject: BookmarkSubject? {
    banner.subject ?? LocalBookmarkStore.shared.bookmark(banner.itemID).map(BookmarkSubject.init(local:))
  }

  /// A TMDB title lives only in the device's list: nothing to move it to.
  private var canPick: Bool { !banner.isLocal }

  /// «Закладки» first, as Safari keeps its Bookmarks on top; the rest newest first.
  private var orderedFolders: [Folder] {
    if banner.isLocal {
      return [Folder(id: LocalBookmarkStore.folderID, title: LocalBookmarkHome.title)]
    }
    let all = folders.folders.recentlyUpdatedFirst()
    let main = BookmarkQuickAdd.defaultFolder(in: all)
    let rest = all.filter { $0.id != main?.id }
    return ((main.map { [$0] } ?? []) + rest).map { Folder(id: $0.id, title: $0.title) }
  }

  /// The folder the banner names ahead of a list that does not have it yet.
  private var shownFolders: [Folder] {
    let rows = orderedFolders
    return rows.contains { $0.id == banner.folderID }
      ? rows
      : [Folder(id: banner.folderID, title: banner.folderTitle)] + rows
  }

#if os(macOS)
  /// Grows with the folders, then scrolls.
  private var idealHeight: CGFloat {
    let lists = CGFloat(services.places.count)
    return min(560, 340 + (CGFloat(shownFolders.count - 1) + lists) * 45 + (lists > 0 ? 20 : 0))
  }
#else
  /// With more the sheet opens at its full height.
  private static let rowsInHalfSheet = 2
#endif

  // MARK: - Actions

  private func apply() {
    defer { dismiss() }
    guard !banner.isLocal,
          let folder = folders.folders.first(where: { $0.id == selected }) else { return }
    BookmarkQuickAdd.relocate(itemID: banner.itemID, to: folder, banner: onBanner, onError: onError)
  }

  private func remove() {
    defer { dismiss() }
    if banner.isLocal {
      LocalBookmarkStore.shared.remove(banner.itemID)
      onBanner(BookmarkQuickAdd.removedBanner(itemID: banner.itemID, from: [LocalBookmarkStore.folderID]))
      return
    }
    guard !BookmarkQuickAdd.isMoving(banner.itemID) else { return }
    let current = BookmarkMembershipStore.shared.folderIDs(for: banner.itemID)
    BookmarkQuickAdd.removeAll(itemID: banner.itemID, from: current, update: { _ in }, onError: onError)
    onBanner(BookmarkQuickAdd.removedBanner(itemID: banner.itemID, from: current))
  }

  /// Safari's New Folder: made at once and checked; the title moves there on ✓.
  private func createFolder() {
    let title = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    newFolderName = ""
    guard !title.isEmpty else { return }
    isCreating = true
    Task {
      defer { isCreating = false }
      do {
        let services = BookmarkQuickAdd.Services.app
        let id = try await services.actions.createBookmarkFolder(title: title)
        _ = await BookmarkFoldersStore.shared.reload(using: services.content)
        selected = id
      } catch {
        onError(error)
      }
    }
  }
}

private extension View {
  func folderPrompt(isPresented: Binding<Bool>, name: Binding<String>,
                    create: @escaping () -> Void) -> some View {
    alert("New Folder", isPresented: isPresented) {
      TextField("Folder name", text: name)
      Button("Create", action: create)
      Button("Cancel", role: .cancel) {}
    }
  }
}
#endif
