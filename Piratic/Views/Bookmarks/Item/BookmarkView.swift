import Foundation
import SwiftUI
import PiraticUI
import KinoPubBackend
import KinoPubCards

struct BookmarkView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL

  @StateObject private var model: BookmarkModel
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @Environment(\.appContext) var appContext

  init(model: @autoclosure @escaping () -> BookmarkModel) {
    _model = StateObject(wrappedValue: model())
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    VStack {
      listView
    }
    .pullToRefresh { await model.reload() }
    .platformNavigationTitle(model.bookmark.title)
    .titleCount(TitleCountText.titles(model.titleCount, onlyIsSeries: model.items.first?.isSeries))
    .background(Color.Piratic.background)
    .task {
      cardMenu.bind(errorHandler: errorHandler)
      await model.fetchItems()
      // What kino.pub has by now of the device's bookmarks goes over to its folder.
      if LocalBookmarkHome.holds(model.bookmark.id) { await LocalBookmarkPromotion.run(force: true) }
    }
    .task { await cardMenu.refreshFolders() }
    .onReceive(NotificationCenter.default.publisher(for: .bookmarkMembershipDidChange)) { note in
      guard let change = BookmarkFolderToggle.change(from: note) else { return }
      model.membershipChanged(itemID: change.itemID, folderIDs: change.folderIDs)
    }
    .mediaCardNewFolderAlert(cardMenu)
    .handleError(state: $errorHandler.state)
  }

  @ViewBuilder
  var listView: some View {
    if model.items.isEmpty && model.isLoading {
      LoadingIndicatorView()
        .pageStateScrollRoot()
    } else {
      grid
    }
  }

  private var grid: some View {
    ContentItemsListView(
      items: $model.items,
      onLoadMoreContent: { item in
        model.loadMoreContent(after: item)
      },
      navigationLinkProvider: { item in
        BookmarksRoutesLinkProvider().link(for: item)
      },
      contextMenuProvider: { item in
        LocalBookmarkHome.menuEntries(for: MediaCard(item), menu: cardMenu,
                                      pushRoute: { navigationState.push($0) },
                                      openURL: { openURL($0) })
        ?? MediaCardContextMenus.entries(
          for: item,
          menu: cardMenu,
          pushRoute: { navigationState.push($0) },
          openURL: { openURL($0) },
          listedInFolders: [model.bookmark.id]
        )
      },
      pagination: model.paginationState,
      onRetryPagination: {
        model.retryPagination()
      }
    )
  }
}
