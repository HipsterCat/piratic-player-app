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

#if !os(tvOS)
struct CompanyTile: View {
  let company: ProductionCompany
  let isNetwork: Bool

  var body: some View {
    VStack(spacing: Metrics.cardCaptionSpacing) {
      Color.clear
        .aspectRatio(16 / 10, contentMode: .fit)
        .overlay { CompanyLogo(company: company).padding(20) }
        .modifier(CompanyCardBackground())
      VStack(spacing: 1) {
        Text(verbatim: company.name)
          .font(TypeScale.episodeCardTitle)
          .foregroundStyle(Color.Piratic.text)
        Text(isNetwork ? "SeasonInfo_Network" : "InfoSheet_Studio")
          .font(TypeScale.cardMeta)
          .foregroundStyle(Color.Piratic.subtitle)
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

/// The cards' own surface on the iPhone title page and a studio's tile, darker under a finger (`CardPressStyle`).
struct CompanyCardBackground: ViewModifier {
  @Environment(\.cardIsPressed) private var isPressed

  func body(content: Content) -> some View {
    content
      .background {
        ZStack {
          BlockMetrics.shape.fill(.fill.quaternary)
          BlockMetrics.shape.fill(Color.primary.opacity(CardPressStyle.wash(hovered: false, pressed: isPressed)))
        }
      }
      .contentShape(BlockMetrics.shape)
  }
}
#endif
