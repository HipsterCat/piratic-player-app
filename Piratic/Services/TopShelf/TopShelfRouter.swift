//
//  TopShelfRouter.swift
//  Piratic
//

import Foundation
import PiraticUI
import OSLog
import PiraticLogging

/// Opens a `piratic://` link — from the Top Shelf, or a Spotlight result / Siri request
/// (`SystemRoute`) — on Watch Now's stack, the way the same card on Home would: the title's page, or the player over it for a Continue Watching
/// card. Menu from either lands on the title, then Home.
@MainActor
enum TopShelfRouter {
  static func open(_ link: TopShelfLink, navigation: NavigationState, context: AppContext = .shared,
                   openingCard: MediaCard? = nil) {
    let itemID: Int
    switch link {
    case .title(let id), .play(let id), .episode(let id, _, _): itemID = id
    }
    navigation.selectBrowseTab(.home)
    let route = Route.detailsById(itemID, card: openingCard)
    navigation.mainRoutes = [route]

    // One named episode (a new-episode notification's Play): the player over its page.
    if case .episode(_, let season, let episode) = link {
      Task {
        do {
          var item = try await context.contentService.fetchDetails(for: "\(itemID)").item
          item.stampSeasons()
          context.localProgressStore.cacheItem(item)
          guard let found = item.seasons?.first(where: { $0.number == season }),
                let picked = found.episodes.first(where: { $0.number == episode }),
                navigation.mainRoutes == [route] else { return }
          let stamped = picked.stamped(season: found.number, mediaId: item.id,
                                       seriesTitle: picked.seriesTitle)
          navigation.showPlayer(.player(stamped, token: UUID()), on: .home)
        } catch {
          Logger.app.error("Link: could not load \(itemID) S\(season)E\(episode) for playback: \(error)")
        }
      }
      return
    }

    // Play resumes what Continue Watching offers. A title that is not there (a catalog
    // poster, or a card that left the row since the shelf was written) has nothing to
    // resume, so its page is the answer.
    guard case .play = link,
          let card = HomeCatalog.paintedContinueWatchingCards(store: context.contentStore,
                                                              localProgressStore: context.localProgressStore)
            .first(where: { $0.itemID == itemID }) else { return }
    Task {
      do {
        let (_, playable) = try await MediaCardMenuCoordinator.resolve(card, using: context.contentService)
        // The viewer may have moved on while the details loaded.
        guard navigation.mainRoutes == [route] else { return }
        navigation.showPlayer(.titlePlayer(playable, token: UUID()), on: .home)
      } catch let unavailable as SourceUnavailable {
        guard navigation.mainRoutes == [route] else { return }
        // The player says why and offers the other sources.
        navigation.showPlayer(.player(DeferredCardPlayback(card: card, failure: unavailable), token: UUID()), on: .home)
      } catch {
        Logger.app.error("TopShelf: could not resolve \(itemID) for playback: \(error)")
      }
    }
  }
}
