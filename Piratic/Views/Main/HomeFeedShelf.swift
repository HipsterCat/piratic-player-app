//
//  HomeFeedShelf.swift
//  Piratic
//
//  Home's rows of ways into other parts of the app (`HomeFeed.Places`): services, streaming
//  services, studios, people, broadcasts. Drawn here where the page is SwiftUI, as sections of
//  the page on Apple TV.
//

import FeatureLiveTVCore
import KinoPubBackend
import PiraticMetadata
import PiraticUI
import SwiftUI

#if os(tvOS)
/// What a broadcast that has not begun answers Select with.
struct TVComingBroadcastAlert: ViewModifier {
  @Binding var broadcast: TVBroadcast?
  @Environment(NavigationState.self) private var navigationState

  func body(content: Content) -> some View {
    content.alert(broadcast?.title ?? "", isPresented: Binding(get: { broadcast != nil }, set: { if !$0 { broadcast = nil } }),
                  presenting: broadcast) { broadcast in
      Button("TVBroadcast_OpenChannel".localized) {
        navigationState.push(.livePlayer(broadcast.channel, token: UUID()))
      }
      Button("Close".localized, role: .cancel) {}
    } message: { broadcast in
      Text(verbatim: [broadcast.caption(at: Date()), broadcast.program.summary].compactMap { $0 }.joined(separator: "\n\n"))
    }
  }
}

/// The same rows for `TVPage`.
@MainActor
enum HomeFeedTV {
  private static let showAllID = "show-all"
  /// «Показать все» at a row's end. Switched off for now (Sasha, 2026-12-26): a row goes on by
  /// itself, and its title opens it whole.
  static let showsAllAtRowEnd = false

  /// Whether the row's title opens it. The calendar has no page of its own here.
  static func opensWhole(_ row: MediaRow) -> Bool {
    guard let route = row.destination as? Route else { return false }
    return route != .calendar
  }

  static func section(for row: MediaRow, feed: HomeFeed?) -> TVPageSection? {
    if case .capsules(let capsules) = row.places {
      return .chips(id: row.id, title: row.title, chips: capsules.map {
        TVPageChip(id: $0.id, title: $0.title, picture: feed?.capsules[$0.id]?.picture)
      } + (row.destination == nil || !showsAllAtRowEnd ? [] : [
        TVPageChip(id: showAllID, title: "Search_ShowAll".localized, systemImage: "square.grid.2x2"),
      ]))
    }
    guard let feed, let places = feed.places[row.id] else { return nil }
    return sections(for: places, id: row.id, title: row.title, flow: .rail, feed: feed).first
  }

  private static let studiosInLine = 5

  /// The cards as Home's one row, or as the grid of the section's own page. The studios' cards
  /// have no grid: there they are lines of a row's length.
  static func sections(for places: HomeFeed.Places, id: String, title: String?, flow: TVPageFlow,
                       feed: HomeFeed) -> [TVPageSection] {
    func tiles(_ tiles: [TVPageTile]) -> [TVPageSection] {
      [.tiles(id: id, title: title, columns: TVChannelsView.columns, flow: flow, tiles: tiles)]
    }
    switch places {
    case .services(let services):
      return tiles(services.map {
        TVPageTile(id: $0.id, title: $0.page.title, brand: $0.page.plate)
      })
    case .streaming(let services):
      return tiles(services.map {
        TVPageTile(id: $0.id, title: $0.name, style: .flat, logo: .bundled($0.artwork))
      })
    case .studios(let hubs):
      let length = flow == .rail ? max(hubs.count, 1) : studiosInLine
      return stride(from: 0, to: hubs.count, by: length).map { start in
        let lineID = start == 0 ? id : "\(id)-\(start)"
        return .strip(id: lineID, title: start == 0 ? title : nil, groups: [
          TVPageGroup(id: lineID, title: nil, columns: studiosInLine, items: hubs.dropFirst(start).prefix(length).map {
            .info(.company(TVPageInfoCard.Company(id: $0.key, name: $0.name, logo: $0.chosenLogoURL ?? $0.logoURL)))
          }),
        ])
      }
    case .people(let people):
      // The wide cards people have on the title page and in Search (Sasha, 2026-12-26).
      return [.cards(id: id, title: title, flow: flow, items: people.map {
        .person(TVUIKitPerson(id: String($0.id), name: $0.name,
                              nameComponents: TVUIKitPerson.nameComponents(from: $0.name),
                              caption: $0.caption, photoURL: $0.photoURL))
      })]
    case .broadcasts(let moment, let all):
      // Continue Watching's cards: four across, and in the row a name that comes with focus
      // (Sasha, 2026-12-26: a video is never smaller than there).
      let now = Date(), isRow = flow == .rail
      return [.tiles(id: id, title: title, columns: MainView.stillColumns, flow: flow, caption: isRow ? .onFocus : nil,
                     tiles: TVBroadcasts.at(moment, of: all, now: now, varied: isRow).map {
                       TVChannelsView.tile(for: $0, at: now, inRow: isRow)
                     })]
    }
  }

  /// Where a card leads; nil for Кинопаб's without an account, which connects it.
  static func route(for item: TVPageItem, in rowID: String, feed: HomeFeed) -> Route? {
    guard case .chip(let chip) = item else {
      return feed.places[rowID].flatMap { route(for: item, among: $0) }
    }
    if chip.id == showAllID { return feed.rows.first { $0.id == rowID }?.destination as? Route }
    return feed.capsules[chip.id]?.route
  }

  /// The broadcast a tile stands for, when it has not begun: there is nothing to open yet.
  static func coming(_ item: TVPageItem, in rowID: String, feed: HomeFeed) -> TVBroadcast? {
    feed.places[rowID].flatMap { coming(item, among: $0) }
  }

  static func coming(_ item: TVPageItem, among places: HomeFeed.Places) -> TVBroadcast? {
    guard case .tile(let tile) = item, case .broadcasts(_, let all) = places else { return nil }
    return all.first { $0.id == tile.id && $0.program.start > Date() }
  }

  static func route(for item: TVPageItem, among places: HomeFeed.Places) -> Route? {
    switch (item, places) {
    case (.tile(let tile), .services(let services)):
      return services.first { $0.id == tile.id && !$0.needsConnecting }.map { .homePlace(.service($0.page)) }
    case (.tile(let tile), .streaming(let services)):
      return services.first { $0.id == tile.id }.map { .homePlace(.streaming($0)) }
    case (.tile(let tile), .broadcasts(_, let all)):
      return all.first { $0.id == tile.id }.map { .livePlayer($0.channel, token: UUID()) }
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

/// One such row under the shelves' own header.
struct HomeFeedShelf: View {
  let row: MediaRow
  let places: HomeFeed.Places?

#if os(tvOS)
  var body: some View { EmptyView() } // `HomeFeedTV`
#else
  @Environment(\.pageMargins) private var pageMargins
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .subheadline) private var studioWidth: CGFloat = 148
  @Environment(\.pageWidth) private var pageWidth
  @State private var measuredWidth: CGFloat?
  private var width: CGFloat { measuredWidth ?? pageWidth ?? 390 }

  var body: some View {
    // Continue Watching's cards, to the point: a video is never smaller here (Sasha, 2026-12-26).
    let (metrics, cardWidth) = ShelfMetrics.landscapeShelf(width: width, margins: pageMargins, typeSize: typeSize)
    VStack(alignment: .leading, spacing: Metrics.sectionHeaderSpacing) {
      header
        .pageMarginPadding(fallback: metrics.inset)
      switch places {
      case .services(let services):
        BlockRail(inset: metrics.inset, spacing: metrics.gutter,
                  artworkHeight: CollectionTileArt.height(width: cardWidth)) {
          ForEach(services) { HomePlaceCard(service: $0).frame(width: cardWidth) }
        }
      case .streaming(let services):
        BlockRail(inset: metrics.inset, spacing: metrics.gutter,
                  artworkHeight: CollectionTileArt.height(width: cardWidth)) {
          ForEach(services) { HomePlaceCard(streaming: $0).frame(width: cardWidth) }
        }
      case .broadcasts(let moment, let all):
        TimelineView(.everyMinute) { context in
          BlockRail(inset: metrics.inset, spacing: metrics.gutter,
                    artworkHeight: ChannelTile.artworkHeight(width: cardWidth)) {
            ForEach(TVBroadcasts.at(moment, of: all, now: context.date, varied: true)) {
              TVBroadcastCard(broadcast: $0, now: context.date).frame(width: cardWidth)
            }
          }
        }
      case .studios(let hubs):
        BlockRail(inset: metrics.inset, spacing: MediaItemCastSection.spacing,
                  artworkHeight: CompanyTile.artworkHeight(width: studioWidth)) {
          ForEach(hubs, id: \.key) { HomeStudioCard(hub: $0).frame(width: studioWidth) }
        }
      case .people(let people):
        SearchPeopleRail(title: nil, people: people, inset: pageMargins?.leading ?? metrics.inset)
      case nil:
        EmptyView()
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0, $0 != width { measuredWidth = $0 } }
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
  @Environment(NavigationState.self) private var navigationState

  init(service: HomeFeed.Service) {
    id = service.id
    route = service.needsConnecting ? nil : .homePlace(.service(service.page))
    tile = CollectionTile(title: service.page.title, total: nil, posters: [],
                          cover: .brand(service.page.plate))
  }

  init(streaming service: StreamingService) {
    id = service.id
    route = .homePlace(.streaming(service))
    let cover: CollectionCover = if let appArtwork = service.appArtwork {
      .logo(Image.piraticUI(appArtwork))
    } else {
      .art(Image.piraticUI(service.artwork))
    }
    tile = CollectionTile(title: service.name, total: nil, posters: [], cover: cover)
  }

  var body: some View {
    if let route {
      NavigationLink(value: route) { tile }
        .railCardInnerControl()
        .buttonStyle(MediaCardButtonStyle())
        .keyboardFocusCard(id) { navigationState.push(route) }
    } else {
      Button { SourceConnection.shared.connectKinoPub() } label: { tile }
        .railCardInnerControl()
        .buttonStyle(MediaCardButtonStyle())
        .keyboardFocusCard(id) { SourceConnection.shared.connectKinoPub() }
    }
  }
}

/// A broadcast's card, in the row and on the section's own page: one that is on plays, one that
/// is coming tells what it is and when.
struct TVBroadcastCard: View {
  let broadcast: TVBroadcast
  let now: Date
  @State private var showsInfo = false
  @Environment(NavigationState.self) private var navigationState

  private var program: EPGProgram {
    EPGProgram(title: broadcast.title, start: broadcast.program.start, stop: broadcast.program.stop,
               image: broadcast.program.image, live: broadcast.program.isLiveBroadcast,
               summary: broadcast.program.summary, picture: broadcast.program.picture)
  }

  var body: some View {
    Button(action: open) {
      ChannelTile(channel: broadcast.channel, onAir: program, now: now, playable: broadcast.isOnAir(at: now),
                  detail: broadcast.caption(at: now))
    }
    .railCardInnerControl()
    .buttonStyle(MediaCardButtonStyle())
    .keyboardFocusCard(broadcast.id, action: open)
    .contextMenu {
      if broadcast.isOnAir(at: now) {
        Button(action: play) { Label("Play".localized, systemImage: "play.fill") }
      } else {
        Button(action: play) { Label("TVBroadcast_OpenChannel".localized, systemImage: "tv") }
      }
      Button { showsInfo = true } label: { Label("About the Programme".localized, systemImage: "info.circle") }
    }
    .sheet(isPresented: $showsInfo) {
      TVProgrammeInfoSheet(channel: broadcast.channel, program: program,
                           play: broadcast.isOnAir(at: Date()) ? { play() } : nil)
    }
  }

  private func open() {
    if broadcast.program.start > Date() { showsInfo = true } else { play() }
  }

  private func play() { navigationState.push(.livePlayer(broadcast.channel, token: UUID())) }
}

/// A studio's card, in the row and on the section's own page.
struct HomeStudioCard: View {
  let hub: CatalogHub

  var body: some View {
    NavigationLink(value: Route.hub(hub)) {
      CompanyTile(company: ProductionCompany(name: hub.name, logoURL: hub.logoURL, tmdbID: hub.tmdbID), isNetwork: false,
                  showsKind: false)
    }
    .buttonStyle(CardPressStyle())
  }
}
#endif
