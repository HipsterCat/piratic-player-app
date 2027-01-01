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
  @ObservedObject private var store = TopicFollowStore.shared

  var body: some View {
    let isFollowed = store.contains(topic)
    Button {
      let current = store.current(topic)
      if store.toggle(topic) {
        NotificationPermission.shared.requestInContext()
        Task { await TopicFollowCheck.seed(topic) }
      } else {
        for record in current { TopicFollowCheck.forget(record) }
      }
    } label: {
      Label {
        Text(isFollowed ? "Tracking" : "Track")
          .contentTransition(.opacity)
      } icon: {
        Image(systemName: isFollowed ? "checkmark" : "plus")
          .contentTransition(.symbolEffect(.replace))
      }
      .labelStyle(.titleAndIcon)
      .lineLimit(1)
    }
    .fixedSize()
    .modifier(FollowGlassStyle(isProminent: !isFollowed))
    // The symbol, the words, the capsule's width and its fill, in one move.
    .animation(.smooth, value: isFollowed)
    .sensoryFeedback(.selection, trigger: isFollowed)
    .accessibilityIdentifier("piratic.follow-topic")
  }
}

/// The filter chips' two looks as **one** button style on iPhone and iPad. `LibraryFilterGlassStyle`
/// swaps `.glassProminent` for `.glass` there: SwiftUI builds another button, and nothing inside it
/// can animate from one to the other (Sasha, 2027-01-01). The Mac's chip is one style already.
private struct FollowGlassStyle: ViewModifier {
  let isProminent: Bool
#if os(iOS)
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    let solid = reduceTransparency || contrast == .increased
    let onTint: Color = colorScheme == .dark ? .black : .white
    content
      .buttonStyle(.glass(.regular.tint(isProminent ? Color.primary.opacity(solid ? 1 : 0.8) : nil)))
      .foregroundStyle(isProminent ? onTint : Color.primary)
      .buttonBorderShape(.capsule)
      .controlSize(LibraryFilterMetrics.controlSize)
  }
#else
  func body(content: Content) -> some View {
    content.modifier(LibraryFilterGlassStyle(isProminent: isProminent))
  }
#endif
}

/// The bar's menu where all it does is lead elsewhere: an arrow, not «…», which stays for the
/// menus with something to do in them (Sasha, 2026-12-23).
struct GoToMenu: View {
  let links: [(name: String, url: URL)]
  @Environment(\.openURL) private var openURL

  var body: some View {
    Menu {
      Section("Go To") {
        ForEach(links, id: \.name) { link in
          Button(link.name) { openURL(link.url) }
        }
      }
    } label: {
      Label("Go To", systemImage: "arrow.up.forward")
    }
#if os(macOS)
    .menuIndicator(.hidden)
    .help("Go To")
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
                CompanyTile(company: ProductionCompany(name: topic.name, logoURL: topic.pictureURL,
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
