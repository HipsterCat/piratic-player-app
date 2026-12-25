//
//  MediaCardMenuAlerts.swift
//  Piratic
//

import SwiftUI
import PiraticUI

extension View {
  /// Presents the New Folder alert driven by `MediaCardMenuCoordinator`, and the HUD
  /// its bookmark toggles show (the same one the detail page's Bookmark menu shows).
  /// Also hosts the Change Images sheet a card's menu opens, and what its «Скачать» opens
  /// or asks (`CardDownloadHost`), and the other sources of a card whose own gave nothing.
  func mediaCardNewFolderAlert(_ menu: MediaCardMenuCoordinator) -> some View {
    hudToast(Binding(get: { menu.hudToast }, set: { menu.hudToast = $0 }))
    .bookmarkAddedBanner(Binding(get: { menu.bookmarkBanner }, set: { menu.bookmarkBanner = $0 })) {
      menu.report($0)
    }
    .sheet(item: Binding(get: { menu.imagePickerTarget }, set: { menu.imagePickerTarget = $0 })) { target in
      TitleImagePickerSheet(target: target,
                            images: AppContext.shared.metadataService.images,
                            onSaved: {},
                            initialKind: target.initialKind)
      // On the dark title page (its rows' cards) the sheet would inherit forced dark.
      .unforcingColorScheme()
    }
    .alert("Couldn't Load".localized, isPresented: Binding(
      get: { menu.unavailableSource != nil },
      set: { if !$0 { menu.unavailableSource = nil } }
    ), presenting: menu.unavailableSource) { source in
      ForEach(source.alternatives) { other in
        Button(other.title) { source.play(other) }
      }
      Button("MediaItem_WhereToWatch".localized) { source.openPage() }
      Button("Close", role: .cancel) {}
    } message: { source in
      Text(verbatim: source.text)
    }
#if !os(tvOS)
    .modifier(CardDownloadHost(menu: menu))
    .modifier(CardWhereToWatchHost(menu: menu))
#endif
    .alert("New Folder", isPresented: Binding(
      get: { menu.newFolderItemID != nil },
      set: { if !$0 { menu.cancelNewFolder() } }
    )) {
      TextField("Folder name", text: Binding(
        get: { menu.newFolderName },
        set: { menu.newFolderName = $0 }
      ))
      Button("Create") { menu.confirmNewFolder() }
      Button("Cancel", role: .cancel) { menu.cancelNewFolder() }
    }
  }
}

extension View {
  /// The sidebar's «New Folder» (Mail's button in a section header): the same alert the
  /// card menus show, without a title to add.
  func newBookmarkFolderPrompt(isPresented: Binding<Bool>,
                               name: Binding<String>,
                               create: @escaping (String) -> Void) -> some View {
    alert("New Folder", isPresented: isPresented) {
      TextField("Folder name", text: name)
      Button("Create") { create(name.wrappedValue) }
      Button("Cancel", role: .cancel) {}
    }
  }
}

#if !os(tvOS)
/// What a card's «Скачать» puts on screen (`MediaCardMenuCoordinator.download`): a
/// series' episodes sheet, the detail page's own; for a film, the questions its download
/// may ask (quality, cellular, no room) and the «Загружается» HUD.
private struct CardDownloadHost: ViewModifier {
  @ObservedObject var menu: MediaCardMenuCoordinator

  func body(content: Content) -> some View {
    content
      .background {
        // The sheet asks its own questions while it is up.
        if let model = menu.downloadModel, !menu.showsDownloadSheet {
          CardDownloadPrompts(model: model, menu: menu)
        }
      }
      .onAppear { menu.downloadHosts += 1 }
      .onDisappear { menu.downloadHosts -= 1 }
      .sheet(isPresented: $menu.showsDownloadSheet) {
        if let model = menu.downloadModel {
          DownloadEpisodesSheet(model: model,
                                initialSeason: model.hero.mediaItem.primaryEpisode?.0.number)
            .unforcingColorScheme()
        }
      }
  }
}

private struct CardDownloadPrompts: View {
  var model: MediaItemModel
  let menu: MediaCardMenuCoordinator

  var body: some View {
    Color.clear
      .downloadPrompts(model)
      .onChange(of: model.hero.hudToast) { _, toast in
        if let toast { menu.hudToast = toast }
      }
  }
}
#endif

#if !os(tvOS)
/// The quick row's «Найти» on a TMDB title: the same «Где смотреть» sheet as the guest banner.
private struct CardWhereToWatchHost: ViewModifier {
  let menu: MediaCardMenuCoordinator
  @EnvironmentObject private var authState: AuthState
  @Environment(NavigationState.self) private var navigationState: NavigationState?

  func body(content: Content) -> some View {
    content
      .modifier(GuestWhereToWatchPresenter(
        model: menu.whereToWatch,
        kinoPubConnected: authState.userState == .authorized,
        openKinoPub: { id in
          if authState.userState == .authorized {
            navigationState?.push(Route.detailsById(id))
          } else {
            SourceConnection.shared.connectKinoPub()
          }
        },
        metadata: AppContext.shared.metadataService))
  }
}
#endif
