//
//  HomeSectionView.swift
//  Piratic
//
//  A row of Home's feed whole, behind its header's «›» (`HomeSection`): every tag by genre,
//  every genre, country and decade, the services, the studios, the people, the broadcasts.
//

import FeatureLiveTVCore
import PiraticMetadata
import PiraticUI
import SwiftUI

struct HomeSectionView: View {
  let section: HomeSection
  let isGuest: Bool
  private let groups: [HomeFeedEntry.CapsuleGroup]
  @State private var feed: HomeFeed

  init(section: HomeSection, isGuest: Bool, feed: @autoclosure () -> HomeFeed) {
    self.section = section
    self.isGuest = isGuest
    groups = HomeFeedEntry.whole(section)
    _feed = State(initialValue: feed())
  }

  @State private var places: HomeFeed.Places?
  @State private var isWhole = false
  @State private var didFail = false

  /// Whose account `places` is for: Кинопаб's card connects it or opens it.
  @State private var loadedAsGuest: Bool?

  private func load() async {
    guard !section.isCapsules else { return }
    let isFirst = loadedAsGuest == nil
    if loadedAsGuest != isGuest {
      isWhole = false
      if section == .services { places = nil }
    }
    loadedAsGuest = isGuest
    guard !isWhole else { return }
    if isFirst, let seed = HomeFeed.seed(of: section, isGuest: isGuest) {
      places = seed.places
      isWhole = seed.isWhole
      if isWhole { return }
    }
    didFail = false
    // A studio that did not answer is asked for once more; those that did are kept.
    for _ in 0..<2 {
      let answer = await feed.whole(section, isGuest: isGuest)
      guard !Task.isCancelled else { return }
      if let answer, section == .onAir || section == .comingUp || answer.places.count >= places?.count ?? 0 { places = answer.places }
      isWhole = answer?.isWhole ?? false
      if isWhole { return }
    }
    didFail = places == nil
  }

#if os(tvOS)
  @Environment(NavigationState.self) private var navigationState
  /// A broadcast picked before it has begun.
  @State private var coming: TVBroadcast?

  var body: some View {
    TVPage(
      sections: sections,
      status: didFail
        ? .failed(message: "Check your connection and try again.".localized, retryTitle: "Try Again".localized)
        : .content,
      accessibilityID: "piratic.page.homeSection",
      onSelect: { _, item in
        if case .chip(let chip) = item {
          guard let capsule = groups.lazy.flatMap(\.capsules).first(where: { $0.id == chip.id }) else { return }
          navigationState.push(capsule.route)
        } else if let places, let broadcast = HomeFeedTV.coming(item, among: places) {
          coming = broadcast
        } else if let places, let route = HomeFeedTV.route(for: item, among: places) {
          navigationState.push(route)
        } else if case .tile = item {
          SourceConnection.shared.connectKinoPub() // Кинопаб's card without an account.
        }
      },
      onTitleSelect: { section in
        guard let route = groups.first(where: { "\($0.id)-0" == section.id })?.route else { return }
        navigationState.push(route)
      },
      onRetry: { Task { await load() } }
    )
    .modifier(TVComingBroadcastAlert(broadcast: $coming))
    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
    .task(id: isGuest) { await load() }
  }

  private static let chipsInLine = 8

  private var sections: [TVPageSection] {
    let header = TVPageSection.masthead(id: "home-section-header",
                                        TVPageMasthead(style: .collection, title: section.titleKey.localized))
    guard section.isCapsules else {
      guard let places else { return [header] }
      return [header] + HomeFeedTV.sections(for: places, id: "home-section", title: nil, flow: .grid, feed: feed)
    }
    return [header] + groups.flatMap { group -> [TVPageSection] in
      // A group with a name is one row; the others are laid out in lines.
      let length = group.title == nil ? Self.chipsInLine : group.capsules.count
      return stride(from: 0, to: group.capsules.count, by: length).map { start in
        .chips(id: "\(group.id)-\(start)", title: group.title, chips: group.capsules.dropFirst(start).prefix(length).map {
          TVPageChip(id: $0.id, title: $0.title, picture: $0.picture)
        }).openingWhole(group.route != nil)
      }
    }
  }
#else
  @State private var width: CGFloat = 390
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .subheadline) private var studioWidth: CGFloat = 148
  @ScaledMetric(relativeTo: .caption) private var personWidth: CGFloat = 120

  private var metrics: ShelfMetrics { .landscape(width: width, typeSize: typeSize) }

  var body: some View {
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
      .platformNavigationTitle(section.titleKey.localized)
      .background(Color.Piratic.background)
      .task(id: isGuest) { await load() }
  }

  @ViewBuilder
  private var content: some View {
    if section.isCapsules {
      page { capsules }
    } else if let places {
      page { grid(places) }
    } else if didFail {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { Task { await load() } })
        .pageStateScrollRoot()
    } else {
      LoadingIndicatorView()
        .pageStateScrollRoot()
    }
  }

  private func page(@ViewBuilder _ content: () -> some View) -> some View {
    ScrollView {
      content()
        .frame(maxWidth: .infinity, alignment: .leading)
        .pageMarginPadding(fallback: metrics.inset)
        .padding(.vertical, Metrics.rowSpacing)
    }
    .remembersScroll()
  }

  private var capsules: some View {
    VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
      ForEach(groups) { group in
        VStack(alignment: .leading, spacing: 14) {
          if let title = group.title {
            if let route = group.route {
              NavigationLink(value: route) { SectionHeader(title: title, showsChevron: true) }
                .buttonStyle(.plain)
            } else {
              SectionHeader(title: title)
            }
          }
          AboutFlowLayout(spacing: 10, lineSpacing: 12) {
            ForEach(group.capsules) { MediaCapsuleLink(capsule: $0.link) }
          }
          .capsuleShadow()
        }
      }
    }
  }

  @ViewBuilder
  private func grid(_ places: HomeFeed.Places) -> some View {
    switch places {
    case .services(let services):
      cards { ForEach(services) { HomePlaceCard(service: $0) } }
    case .streaming(let services):
      cards { ForEach(services) { HomePlaceCard(streaming: $0) } }
    case .studios(let hubs):
      LazyVGrid(columns: [GridItem(.adaptive(minimum: studioWidth), spacing: metrics.gutter, alignment: .top)],
                spacing: 24) {
        ForEach(hubs, id: \.key) { HomeStudioCard(hub: $0) }
      }
    case .people(let people):
      LazyVGrid(columns: [GridItem(.adaptive(minimum: personWidth), spacing: 12, alignment: .top)], spacing: 24) {
        ForEach(people) { person in
          NavigationLink(value: Route.person(person.mediaPerson)) {
            CastPortraitView(person: person.mediaPerson,
                             member: CastMember(name: person.name, character: person.caption))
          }
          .buttonStyle(PortraitButtonStyle())
        }
      }
    case .broadcasts(let moment, let all):
      TimelineView(.everyMinute) { context in
        cards {
          ForEach(TVBroadcasts.at(moment, of: all, now: context.date)) {
            TVBroadcastCard(broadcast: $0, now: context.date)
          }
        }
      }
    }
  }

  private func cards(@ViewBuilder _ content: () -> some View) -> some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: metrics.gutter, alignment: .top),
                             count: max(metrics.columns, 1)), spacing: 24, content: content)
  }
#endif
}
