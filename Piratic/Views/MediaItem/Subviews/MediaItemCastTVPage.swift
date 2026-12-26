#if os(tvOS)
//
//  MediaItemCastTVPage.swift
//  Piratic
//
//  What «Актёры и съёмочная группа» opens on Apple TV: everyone in a grid, in the same blocks
//  as the page on the Mac (`MediaItemCastAndCrewPage`).
//

import SwiftUI
import PiraticUI

struct MediaItemCastTVPage: View {
  let payload: CastAndCrew
  let linkProvider: NavigationLinkProvider
  @Environment(\.mediaNavigation) private var mediaNavigation

  var body: some View {
    let blocks = payload.sections(for: .all)
    TVPage(
      sections: [
        .masthead(id: "cast-and-crew-header",
                  TVPageMasthead(style: .collection, eyebrow: payload.item.displayTitle,
                                 title: "MediaItem_CastAndCrew".localized,
                                 count: Self.count(payload.cast.count + payload.crew.count)))
      ] + blocks.map { block in
        .cards(id: block.id, title: block.title, count: Self.count(block.rows.count), flow: .grid,
               items: block.rows.map { .person(Self.card($0)) })
      },
      accessibilityID: "piratic.page.castAndCrew",
      onSelect: { _, item in
        guard case .person(let card) = item,
              let entry = blocks.lazy.flatMap(\.rows).first(where: { $0.id == card.id }) else { return }
        mediaNavigation?(linkProvider.person(for: entry.person))
      }
    )
    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
  }

  private static func count(_ value: Int) -> String {
    value.formatted(.number.grouping(.automatic))
  }

  private static func card(_ entry: CastAndCrew.Entry) -> TVUIKitPerson {
    let lines = [entry.roleLine, entry.episodeLine].compactMap { $0 }
    return TVUIKitPerson(id: entry.id, name: entry.person.name,
                         nameComponents: TVUIKitPerson.nameComponents(from: entry.person.name),
                         caption: lines.isEmpty ? nil : lines.joined(separator: " · "),
                         photoURL: entry.person.photoURL)
  }
}
#endif
