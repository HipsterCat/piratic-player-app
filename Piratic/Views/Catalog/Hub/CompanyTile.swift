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
/// own page. A company that did both stands once, as a network with a `studioID`.
struct TitleCompany: Identifiable, Hashable {
  let company: ProductionCompany
  let isNetwork: Bool

  /// Its own page; nil where TMDB gave no id.
  var hub: CatalogHub? { CatalogHub(company: company, isNetwork: isNetwork) }

  /// «Телесеть», «Студия» or both.
  static func kindKey(_ company: ProductionCompany, isNetwork: Bool) -> String {
    guard isNetwork else { return "InfoSheet_Studio" }
    return company.studioID == nil ? "SeasonInfo_Network" : "Hub_NetworkAndStudio"
  }

  var id: String { "\(isNetwork ? "network" : "studio")-\(company.name)" }

  static func companies(_ metadata: TitleMetadata, isSeries: Bool) -> [TitleCompany] {
    let networks = isSeries ? metadata.productionCompanies : []
    let studios = isSeries || !metadata.studios.isEmpty ? metadata.studios : metadata.productionCompanies
    let shown = networks.map { network -> TitleCompany in
      let own = studios.first { isSame($0, network) }
      return TitleCompany(company: own.map { both(network, studio: $0) } ?? network, isNetwork: true)
    }
    let made = studios.filter { studio in !networks.contains { isSame(studio, $0) } }
      .map { TitleCompany(company: $0, isNetwork: false) }
    var seen = Set<String>()
    return (shown + made).filter { seen.insert($0.id).inserted }
  }

  /// TMDB numbers networks and studios apart, so a name is all that ties them: the same but
  /// for the case («iQiyi» the network, «iQIYI» the studio). Namesakes of two countries (CBC of
  /// Canada and of Japan) stay two, unless they share the logo.
  private static func isSame(_ studio: ProductionCompany, _ network: ProductionCompany) -> Bool {
    guard studio.name.compare(network.name, options: .caseInsensitive) == .orderedSame else { return false }
    if let logo = studio.logoURL, logo == network.logoURL { return true }
    guard let a = studio.originCountry, let b = network.originCountry, !a.isEmpty, !b.isEmpty else { return true }
    return a == b
  }

  private static func both(_ network: ProductionCompany, studio: ProductionCompany) -> ProductionCompany {
    ProductionCompany(name: network.name, logoURL: network.logoURL ?? studio.logoURL,
                      originCountry: network.originCountry, tmdbID: network.tmdbID, studioID: studio.tmdbID)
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
        BlockRail(inset: MediaItemLayout.horizontalInset,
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
        .overlay { CompanyLogo(company: company.withChosenLogo(isNetwork: isNetwork)).padding(20) }
        .modifier(CompanyCardBackground(isEngaged: isEngaged))
      VStack(spacing: 1) {
        Text(verbatim: company.name)
          .font(TypeScale.episodeCardTitle)
          .foregroundStyle(Color.Piratic.text)
        if showsKind {
          Text(LocalizedStringKey(TitleCompany.kindKey(company, isNetwork: isNetwork)))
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
  /// White over a picture.
  var ink = Color.Piratic.text
  /// Over a picture with the name written under it the place of a missing logo stays empty.
  var namesMissing = true
  /// Whether the logo's file loaded; without it the name stays in its place.
  var onLoaded: ((Bool) -> Void)?
  @State private var mark: CompanyMark?
  @State private var failed = false

  var body: some View {
    if let url = company.logoURL {
      ZStack {
        // Fetched already (the tile it was opened from): no name for a moment first.
        if let mark = mark ?? PiraticUI.Artwork.cachedCompanyMark(for: url) {
          mark.image
            .scaledToFit()
            .foregroundStyle(ink)
            .clipShape(RoundedRectangle(cornerRadius: mark.isStencil ? 0 : 6, style: .continuous))
            .transition(.opacity)
        } else if namesWhileLoading || (failed && namesMissing) {
          name
            .transition(.opacity)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .accessibilityHidden(true)
      .task(id: url) {
        // A slow network drops a file now and then: asked for again while the logo is on screen.
        for pause in [2, 6, 20, nil] as [Int?] {
          let loaded = try? await PiraticUI.Artwork.companyMark(for: url)
          guard !Task.isCancelled else { return }
          withAnimation(.easeInOut(duration: 0.25)) {
            mark = loaded
            failed = loaded == nil
          }
          onLoaded?(loaded != nil)
          guard loaded == nil, let pause else { return }
          do { try await Task.sleep(for: .seconds(pause)) } catch { return }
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
        CardSurface(BlockMetrics.shape, hovered: isEngaged, pressed: isPressed)
      }
      .contentShape(BlockMetrics.shape)
  }
}
#endif
