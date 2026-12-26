//
//  HomeFeedShelf.swift
//  Piratic
//
//  Home's rows of ways into other parts of the app (`HomeFeed.Places`): services, streaming
//  services, studios, people, channels. Drawn here where the page is SwiftUI, as sections of
//  the page on Apple TV.
//

import KinoPubBackend
import PiraticMetadata
import PiraticUI
import SwiftUI

#if os(tvOS)
/// The same rows for `TVPage`.
@MainActor
enum HomeFeedTV {
  private static let showAllID = "show-all"

  static func section(for row: MediaRow, feed: HomeFeed?) -> TVPageSection? {
    if case .capsules(let capsules) = row.places {
      // Headers are not buttons here: the whole section opens from the row's end.
      return .chips(id: row.id, title: row.title, chips: capsules.map {
        TVPageChip(id: $0.id, title: $0.title, picture: feed?.capsules[$0.id]?.picture)
      } + (row.destination == nil ? [] : [
        TVPageChip(id: showAllID, title: "Search_ShowAll".localized, systemImage: "square.grid.2x2"),
      ]))
    }
    guard let feed, let places = feed.places[row.id] else { return nil }
    switch places {
    case .services(let services):
      return tiles(row, services.map {
        TVPageTile(id: $0.id, title: $0.page.title, tint: $0.page.plate, style: .gradient, logo: .bundled($0.page.plateMark))
      })
    case .streaming(let services):
      return tiles(row, services.map {
        TVPageTile(id: $0.id, title: $0.name, style: .flat, logo: .bundled($0.artwork))
      })
    case .studios(let hubs):
      return .strip(id: row.id, title: row.title, groups: [
        TVPageGroup(id: row.id, title: nil, columns: 5, items: hubs.map {
          .info(.company(TVPageInfoCard.Company(id: $0.key, name: $0.name, kind: "InfoSheet_Studio".localized,
                                                logo: $0.logoURL)))
        }),
      ])
    case .people(let people):
      // The wide cards people have on the title page and in Search (Sasha, 2026-12-26).
      return .cards(id: row.id, title: row.title, items: people.map {
        .person(TVUIKitPerson(id: String($0.id), name: $0.name,
                              nameComponents: TVUIKitPerson.nameComponents(from: $0.name),
                              caption: $0.caption, photoURL: $0.photoURL))
      })
    case .channels(let channels):
      let now = Date()
      return tiles(row, channels.map { TVChannelsView.tile(for: $0, onAir: feed.onAir($0, at: now)) })
    }
  }

  private static func tiles(_ row: MediaRow, _ tiles: [TVPageTile]) -> TVPageSection {
    .tiles(id: row.id, title: row.title, columns: TVChannelsView.columns, flow: .rail, tiles: tiles)
  }

  /// Where a card leads; nil for Кинопаб's without an account, which connects it.
  static func route(for item: TVPageItem, in rowID: String, feed: HomeFeed) -> Route? {
    switch (item, feed.places[rowID]) {
    case (.chip(let chip), _) where chip.id == showAllID:
      return feed.rows.first { $0.id == rowID }?.destination as? Route
    case (.chip(let chip), _):
      return feed.capsules[chip.id]?.route
    case (.tile(let tile), .services(let services)):
      return services.first { $0.id == tile.id && !$0.needsConnecting }.map { .homePlace(.service($0.page)) }
    case (.tile(let tile), .streaming(let services)):
      return services.first { $0.id == tile.id }.map { .homePlace(.streaming($0)) }
    case (.tile(let tile), .channels(let channels)):
      return channels.first { String($0.id) == tile.id }.map { .livePlayer($0, token: UUID()) }
    case (.info(.company(let card)), .studios(let hubs)):
      return hubs.first { $0.key == card.id }.map(Route.hub)
    case (.person(let card), .people(let people)):
      return people.first { String($0.id) == card.id }.map { .person($0.mediaPerson) }
    default:
      return nil
    }
  }
}
#endif

/// One such row under the shelves' own header. It reads the feed itself: the guide comes after
/// the channels do, and only this row is drawn again for it.
struct HomeFeedShelf: View {
  let row: MediaRow
  let feed: HomeFeed?

#if os(tvOS)
  var body: some View { EmptyView() } // `HomeFeedTV`
#else
  @Environment(NavigationState.self) private var navigationState
  @Environment(\.pageMargins) private var pageMargins
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .subheadline) private var studioWidth: CGFloat = 148
  @State private var width: CGFloat = 390

  var body: some View {
    let metrics = ShelfMetrics.landscape(width: width, typeSize: typeSize)
    let cardWidth = metrics.cardWidth(in: width)
    VStack(alignment: .leading, spacing: Metrics.sectionHeaderSpacing) {
      header
        .pageMarginPadding(fallback: metrics.inset)
      switch feed?.places[row.id] {
      case .services(let services):
        BlockRail(inset: metrics.inset, spacing: metrics.gutter, snapLimit: .never) {
          ForEach(services) { HomePlaceCard(service: $0).frame(width: cardWidth) }
        }
      case .streaming(let services):
        BlockRail(inset: metrics.inset, spacing: metrics.gutter, snapLimit: .never) {
          ForEach(services) { HomePlaceCard(streaming: $0).frame(width: cardWidth) }
        }
      case .channels(let channels):
        TimelineView(.everyMinute) { context in
          BlockRail(inset: metrics.inset, spacing: metrics.gutter, snapLimit: .never) {
            ForEach(channels) { channel in
              Button {
                navigationState.push(.livePlayer(channel, token: UUID()))
              } label: {
                ChannelTile(channel: channel, onAir: feed?.onAir(channel, at: context.date), now: context.date,
                            playable: true)
              }
              .railCardInnerControl()
              .buttonStyle(MediaCardButtonStyle())
              .keyboardFocusCard(channel.id) { navigationState.push(.livePlayer(channel, token: UUID())) }
              .frame(width: cardWidth)
            }
          }
        }
      case .studios(let hubs):
        BlockRail(inset: metrics.inset, spacing: MediaItemCastSection.spacing, snapLimit: .never) {
          ForEach(hubs, id: \.key) { HomeStudioCard(hub: $0).frame(width: studioWidth) }
        }
      case .people(let people):
        SearchPeopleRail(title: nil, people: people, inset: pageMargins?.leading ?? metrics.inset)
      case nil:
        EmptyView()
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
  }

  @ViewBuilder
  private var header: some View {
    if let route = row.destination as? Route {
      NavigationLink(value: route) { SectionHeader(title: row.title, showsChevron: true) }
        .buttonStyle(.plain)
    } else {
      SectionHeader(title: row.title)
    }
  }
#endif
}

#if !os(tvOS)
/// A service's or a streaming service's card, in the row and on the section's own page.
struct HomePlaceCard: View {
  private let id: String
  /// Nil: Кинопаб without an account, whose card connects it.
  private let route: Route?
  private let tile: CollectionTile
  private var mark: ServicePage?
  @Environment(NavigationState.self) private var navigationState

  init(service: HomeFeed.Service) {
    id = service.id
    route = service.needsConnecting ? nil : .homePlace(.service(service.page))
    tile = CollectionTile(title: service.page.title, total: nil, posters: service.cards,
                          cover: service.cards.isEmpty ? .logo(Image.piraticUI(service.page.artwork)) : nil)
    mark = service.cards.isEmpty ? nil : service.page
  }

  init(streaming service: StreamingService) {
    id = service.id
    route = .homePlace(.streaming(service))
    tile = CollectionTile(title: service.name, total: nil, posters: [], cover: .art(Image.piraticUI(service.artwork)))
  }

  var body: some View {
    if let route {
      NavigationLink(value: route) { label }
        .railCardInnerControl()
        .buttonStyle(MediaCardButtonStyle())
        .keyboardFocusCard(id) { navigationState.push(route) }
    } else {
      Button { SourceConnection.shared.connectKinoPub() } label: { label }
        .railCardInnerControl()
        .buttonStyle(MediaCardButtonStyle())
        .keyboardFocusCard(id) { SourceConnection.shared.connectKinoPub() }
    }
  }

  private var label: some View {
    tile.overlay(alignment: .topLeading) {
      if let mark { ServiceCornerMark(page: mark) }
    }
  }
}

/// A studio's card, in the row and on the section's own page.
struct HomeStudioCard: View {
  let hub: CatalogHub

  var body: some View {
    NavigationLink(value: Route.hub(hub)) {
      CompanyTile(company: ProductionCompany(name: hub.name, logoURL: hub.logoURL), isNetwork: false)
    }
    .buttonStyle(CardPressStyle())
  }
}

/// Whose titles the card's covers are.
private struct ServiceCornerMark: View {
  let page: ServicePage
  @ScaledMetric(relativeTo: .headline) private var side: CGFloat = 26

  var body: some View {
    Image.piraticUI(page.artwork)
      .resizable()
      .scaledToFit()
      .frame(width: side, height: side)
      .padding(10)
      .accessibilityHidden(true)
  }
}
#endif
