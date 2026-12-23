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
struct FollowTopicButton: View {
  let topic: TopicFollow
  @ObservedObject private var store = TopicFollowStore.shared

  var body: some View {
    let isFollowed = store.contains(topic.id)
    Button {
      if store.toggle(topic) {
        NotificationPermission.shared.requestInContext()
        Task { await TopicFollowCheck.seed(topic) }
      } else {
        TopicFollowCheck.forget(topic)
      }
    } label: {
      Label(isFollowed ? "Tracking" : "Track", systemImage: isFollowed ? "bell.fill" : "bell")
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .contentTransition(.opacity)
    }
    .fixedSize()
    .modifier(LibraryFilterGlassStyle(isProminent: !isFollowed))
    .sensoryFeedback(.selection, trigger: isFollowed)
    .accessibilityIdentifier("piratic.follow-topic")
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
    let companies = topics.filter { $0.kind != .person }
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
      if !companies.isEmpty {
        rail("MediaItem_Companies", spacing: MediaItemCastSection.spacing) {
          ForEach(companies) { topic in
            if let hub = topic.hub {
              NavigationLink(value: Route.hub(hub)) {
                CompanyTile(company: ProductionCompany(name: topic.name, logoURL: topic.pictureURL),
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
#endif
