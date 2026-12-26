//
//  CompanyTile.swift
//  Piratic
//
//  A studio or a TV network as a tile and as a logo: the title page's rail, «Подписки» and
//  the company's own page.
//

import SwiftUI
import PiraticUI
import PiraticMetadata

// MARK: - Companies

/// Who shows it and who made it: a series' networks first, then the studios, each with its
/// own page.
struct TitleCompany: Identifiable, Hashable {
  let company: ProductionCompany
  let isNetwork: Bool

  /// Its own page; nil where TMDB gave no id.
  var hub: CatalogHub? { CatalogHub(company: company, isNetwork: isNetwork) }

  var id: String { "\(isNetwork ? "network" : "studio")-\(company.name)" }

  static func companies(_ metadata: TitleMetadata, isSeries: Bool) -> [TitleCompany] {
    let networks = isSeries ? metadata.productionCompanies : []
    let studios = isSeries || !metadata.studios.isEmpty ? metadata.studios : metadata.productionCompanies
    let names = Set(networks.map(\.name))
    var seen = Set<String>()
    return (networks.map { TitleCompany(company: $0, isNetwork: true) }
      + studios.filter { !names.contains($0.name) }
        .map { TitleCompany(company: $0, isNetwork: false) })
      .filter { seen.insert($0.id).inserted }
  }
}

#if !os(tvOS)
/// «Компании» on the title page, after the people.
struct MediaItemCompaniesSection: View {
  let companies: [TitleCompany]
  @Environment(\.mediaNavigation) private var mediaNavigation
  @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 148

  var body: some View {
    if !companies.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader("MediaItem_Companies", count: "\(companies.count)")
        BlockRail(inset: MediaItemLayout.horizontalInset, snapLimit: .never,
                  artworkHeight: CompanyTile.artworkHeight(width: width)) {
          ForEach(companies) { item in
            Group {
              if let hub = item.hub {
                NavigationLink(value: Route.hub(hub)) { CompanyTile(company: item.company, isNetwork: item.isNetwork) }
                  .railCardInnerControl()
                  .buttonStyle(CardPressStyle())
                  .keyboardFocusCard(item.id) { mediaNavigation?(Route.hub(hub)) }
              } else {
                CompanyTile(company: item.company, isNetwork: item.isNetwork)
              }
            }
            .frame(width: width)
          }
        }
      }
    }
  }
}

struct CompanyTile: View {
  let company: ProductionCompany
  let isNetwork: Bool
  /// «Студия» under the name; off in a row of studios alone.
  var showsKind = true
  @State private var isHovered = false

  private static let aspect: CGFloat = 16 / 10

  /// The plate's height on a card this wide, for a rail's arrows (`BlockRail`).
  static func artworkHeight(width: CGFloat) -> CGFloat { width / aspect }

  var body: some View {
    // Inside the button's label, where the keyboard's focus is known: focus = hover.
    CardFocusReader { isFocused in tile(isEngaged: isHovered || isFocused) }
      .onHover { inside in
        withAnimation(.easeOut(duration: 0.15)) { isHovered = inside }
      }
  }

  private func tile(isEngaged: Bool) -> some View {
    VStack(spacing: Metrics.cardCaptionSpacing) {
      Color.clear
        .aspectRatio(Self.aspect, contentMode: .fit)
        .overlay { CompanyLogo(company: company).padding(20) }
        .modifier(CompanyCardBackground(isEngaged: isEngaged))
      VStack(spacing: 1) {
        Text(verbatim: company.name)
          .font(TypeScale.episodeCardTitle)
          .foregroundStyle(Color.Piratic.text)
        if showsKind {
          Text(isNetwork ? "SeasonInfo_Network" : "InfoSheet_Studio")
            .font(TypeScale.cardMeta)
            .foregroundStyle(Color.Piratic.subtitle)
        }
      }
      .lineLimit(1)
    }
    .accessibilityElement(children: .combine)
  }
}

/// The company's logo in the page's ink, its name where TMDB has none
/// (`CompanyMarkProcessor` makes the ink; a photograph stays as it came).
struct CompanyLogo: View {
  let company: ProductionCompany
  var nameFont: Font = TypeScale.actionLabel
  /// On the company's own page the name holds the logo's place; a tile has it underneath.
  var namesWhileLoading = false
  @State private var mark: CompanyMark?
  @State private var failed = false

  var body: some View {
    if let url = company.logoURL {
      ZStack {
        // Fetched already (the tile it was opened from): no name for a moment first.
        if let mark = mark ?? PiraticUI.Artwork.cachedCompanyMark(for: url) {
          mark.image
            .scaledToFit()
            .foregroundStyle(Color.Piratic.text)
            .clipShape(RoundedRectangle(cornerRadius: mark.isStencil ? 0 : 6, style: .continuous))
            .transition(.opacity)
        } else if namesWhileLoading || failed {
          name
            .transition(.opacity)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .accessibilityHidden(true)
      .task(id: url) {
        let loaded = try? await PiraticUI.Artwork.companyMark(for: url)
        guard !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
          mark = loaded
          failed = loaded == nil
        }
      }
    } else {
      name
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var name: some View {
    Text(verbatim: company.name)
      .font(nameFont)
      .foregroundStyle(Color.Piratic.subtitle)
      .multilineTextAlignment(.center)
      .lineLimit(3)
      .minimumScaleFactor(0.5)
      .accessibilityHidden(true)
  }
}

/// The cards' own surface on the iPhone title page and a studio's tile, darker under a finger
/// (`CardPressStyle`) and, where the card says so, under the pointer.
struct CompanyCardBackground: ViewModifier {
  var isEngaged = false
  @Environment(\.cardIsPressed) private var isPressed

  func body(content: Content) -> some View {
    content
      .background {
        ZStack {
          BlockMetrics.shape.fill(.fill.quaternary)
          BlockMetrics.shape.fill(Color.primary.opacity(CardPressStyle.wash(hovered: isEngaged, pressed: isPressed)))
        }
      }
      .contentShape(BlockMetrics.shape)
  }
}
#endif
