//
//  SubscriptionCalendarView.swift
//  Piratic
//
//  «Календарь» in full, behind the arrow of its section on «Подписки» (Sasha, 2026-12-23):
//  every coming episode of the followed series under its day.
//

import SwiftUI
import KinoPubBackend
import PiraticUI

#if !os(tvOS)
struct SubscriptionCalendarView: View {
  @Environment(NavigationState.self) private var navigationState
  @Environment(ErrorHandler.self) private var errorHandler
  @Environment(\.appContext) private var appContext
  @Environment(\.openURL) private var openURL
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  private let calendar = SubscriptionCalendar.shared

  var body: some View {
    content
      .pullToRefresh { await refresh(force: true) }
      .platformNavigationTitle("Library_Calendar".localized)
      .background(Color.Piratic.background)
      .catalogGridChrome()
      // Everything here is followed, as on «Подписки».
      .environment(\.hidesMediaCardBookmarkSymbol, true)
      // Days evenly apart: no blank line under a day whose episodes have no names yet.
      .environment(\.mediaCardPadsCaption, false)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await refresh()
      }
      .task { await cardMenu.refreshFolders() }
      .mediaCardNewFolderAlert(cardMenu)
  }

  @ViewBuilder
  private var content: some View {
    let days = calendar.days(images: appContext.metadataService.images)
    if days.isEmpty {
      UnavailableView(title: "Library_EmptyCalendar", systemImage: "calendar", takesFocus: true)
    } else {
      MediaCardsListView(
        cards: days.flatMap(\.cards),
        onLoadMoreContent: { _ in },
        navigationLinkProvider: { SubscriptionCalendar.route(for: $0) },
        contextMenuProvider: { card in
          SubscriptionCalendar.menuEntries(for: card, following: calendar.following, menu: cardMenu,
                                           pushRoute: { navigationState.push($0) },
                                           openURL: { openURL($0) })
        },
        sections: days
      )
    }
  }

  private func refresh(force: Bool = false) async {
    // Opened with «Подписки» not yet drawn (a restored window): the list it keeps.
    let followed = calendar.following.isEmpty ? appContext.contentStore.cards(.watchlist) : calendar.following
    await calendar.refresh(cards: followed, client: appContext.metadataService.catalogTitles, force: force)
  }
}
#endif

extension SubscriptionCalendar {
  /// The menu of the series' own card in the list, or a TMDB series' one.
  static func menuEntries(for card: MediaCard, following: [MediaCard], menu: MediaCardMenuCoordinator,
                          pushRoute: @escaping (Route) -> Void,
                          openURL: @escaping (URL) -> Void) -> [MediaCardContextEntry] {
    guard ExternalTitle(itemID: card.itemID) != nil else {
      return MediaCardContextMenus.entries(for: following.first { $0.itemID == card.itemID } ?? card,
                                           surface: .shelf, menu: menu, pushRoute: pushRoute, openURL: openURL)
    }
    let route = route(for: card)
    return MediaCardContextMenus.externalEntries(for: card, menu: menu, onGoToTitle: { pushRoute(route) },
                                                 openURL: openURL, pushRoute: pushRoute)
  }
}
