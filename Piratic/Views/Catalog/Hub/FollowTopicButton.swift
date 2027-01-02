//
//  FollowTopicButton.swift
//  Piratic
//
//  «Подписаться» on a person's and a company's page, and the followed ones on «Подписки».
//

import SwiftUI
import KinoPubBackend
import PiraticMetadata
import PiraticUI

#if !os(tvOS)
/// A plus, then a checkmark. The bell is a series' own: new episodes (Sasha, 2026-12-23).
struct FollowTopicButton: View {
  let topic: TopicFollow
  var inToolbar = false
  @ObservedObject private var store = TopicFollowStore.shared

  var body: some View {
    let isFollowed = store.contains(topic)
    Group {
      if inToolbar {
        button(isFollowed: isFollowed)
      } else {
        button(isFollowed: isFollowed)
          .modifier(LibraryFilterGlassStyle(isProminent: !isFollowed))
      }
    }
    .sensoryFeedback(.selection, trigger: isFollowed)
    .accessibilityIdentifier("piratic.follow-topic")
  }

  private func button(isFollowed: Bool) -> some View {
    Button {
      let current = store.current(topic)
      if store.toggle(topic) {
        NotificationPermission.shared.requestInContext()
        Task { await TopicFollowCheck.seed(topic) }
      } else {
        for record in current { TopicFollowCheck.forget(record) }
      }
    } label: {
      Label(isFollowed ? "Tracking" : "Track", systemImage: isFollowed ? "checkmark" : "plus")
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .contentTransition(.opacity)
    }
    .fixedSize()
  }
}

/// The bar's menu where all it does is lead elsewhere: an arrow, not «…», which stays for the
/// menus with something to do in them (Sasha, 2026-12-23).
struct GoToMenu: View {
  let links: [(name: String, url: URL)]
  /// The admin's «Картинки». With something to do in it the menu is «…».
  var onEditPictures: (() -> Void)?
  @Environment(\.openURL) private var openURL

  var body: some View {
    Menu {
      if let onEditPictures {
        Button("Pictures", systemImage: "photo.on.rectangle", action: onEditPictures)
          .accessibilityIdentifier("piratic.page-art.open")
      }
      Section("Go To") {
        ForEach(links, id: \.name) { link in
          Button(link.name) { openURL(link.url) }
        }
      }
    } label: {
      if onEditPictures == nil {
        Label("Go To", systemImage: "arrow.up.forward")
      } else {
        Label("SectionMenuMore", systemImage: "ellipsis")
      }
    }
#if os(macOS)
    .menuIndicator(.hidden)
    .help(onEditPictures == nil ? "Go To" : "SectionMenuMore")
#endif
    .accessibilityIdentifier("piratic.go-to")
  }
}

/// The followed people, then the followed studios and networks, a rail each.
struct FollowedTopicsRails: View {
  let topics: [TopicFollow]

  @Environment(\.pageMargins) private var pageMargins
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .subheadline) private var tileWidth: CGFloat = 148
  @State private var width: CGFloat = 390

  private var inset: CGFloat {
    pageMargins?.leading ?? ShelfMetrics.posters(width: width, typeSize: typeSize).inset
  }

  var body: some View {
    let people = topics.filter { $0.kind == .person }
    let companies = topics.filter { $0.hub != nil }
    let streaming = topics.compactMap(\.streamingService)
    VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
      if !people.isEmpty {
        rail("Search_People", spacing: MediaItemCastSection.spacing) {
          ForEach(people) { topic in
            if let person = topic.person {
              NavigationLink(value: Route.person(person)) {
                CastPortraitView(person: person, member: CastMember(name: person.name, character: nil))
              }
              .buttonStyle(PortraitButtonStyle())
            }
          }
        }
      }
      if !streaming.isEmpty {
        rail("Service_Streaming", spacing: MediaItemCastSection.spacing) {
          ForEach(streaming) { service in
            NavigationLink(value: Route.homePlace(.streaming(service))) {
              CollectionTile(title: service.name, total: nil, posters: [],
                             cover: .art(Image.piraticUI(service.artwork)))
            }
            .buttonStyle(CardPressStyle())
            .frame(width: tileWidth)
          }
        }
      }
      if !companies.isEmpty {
        rail("MediaItem_Companies", spacing: MediaItemCastSection.spacing) {
          ForEach(companies) { topic in
            if let hub = topic.hub {
              NavigationLink(value: Route.hub(hub)) {
                CompanyTile(company: ProductionCompany(name: topic.name, logoURL: topic.pictureURL, tmdbID: topic.tmdbID,
                                                       studioID: topic.studioID),
                            isNetwork: topic.kind == .network)
              }
              .buttonStyle(CardPressStyle())
              .frame(width: tileWidth)
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
  }

  private func rail(_ title: LocalizedStringKey, spacing: CGFloat,
                    @ViewBuilder items: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
      SectionHeader(title, leadingInset: inset)
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(alignment: .top, spacing: spacing, content: items)
          .padding(.horizontal, inset)
          .padding(.vertical, MediaItemCastSection.focusPadding)
      }
    }
  }
}
#else
extension TVPageChip {
  static let followID = "follow"

  /// «Подписаться» in a page's header: a plus, then a checkmark, as `FollowTopicButton` has it. Not
  /// filled as there: a filled button on Apple TV is as white as the one under focus, and two
  /// looked focused at once.
  static func follow(isFollowed: Bool) -> TVPageChip {
    TVPageChip(id: followID, title: (isFollowed ? "Tracking" : "Track").localized,
               systemImage: isFollowed ? "checkmark" : "plus")
  }
}
#endif
