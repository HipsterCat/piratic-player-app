//
//  PreviewPages.swift
//  PiraticUI
//
//  Whole pages put together from the pieces, and the list of everything worth looking at.
//  Open this file in Xcode with the `PiraticUI` scheme: only the package is built, not the app.
//

#if DEBUG
import SwiftUI

/// Home: the app's own page component over the shared sample.
struct PreviewHomePage: View {
  var body: some View {
#if os(tvOS)
    MediaRowsView(rows: PreviewSample.homeRows, bannerCards: PreviewSample.hero.features.map(\.card),
                  navigationLinkProvider: { $0.id })
#else
    MediaRowsView(rows: PreviewSample.homeRows, hero: PreviewSample.hero, onHeroPlay: { _ in },
                  onHeroDetails: { _ in }, navigationLinkProvider: { $0.id })
#if os(macOS)
      // The window's toolbar: without its inset the page takes itself for not placed yet
      // and keeps the hero back.
      .safeAreaPadding(.top, 52)
#endif
#endif
  }
}

/// A series' page: only pieces, in the page's order.
struct PreviewTitlePage: View {
  var body: some View {
    GeometryReader { proxy in
      let inset = PreviewLayout.inset(width: proxy.size.width)
      ScrollView {
        VStack(alignment: .leading, spacing: 28) {
          PreviewTitleHead(size: CGSize(width: proxy.size.width, height: max(420, proxy.size.width * 9 / 16)),
                           inset: inset)
          PreviewEpisodeRail(inset: inset)
          PreviewRatings(inset: inset)
#if !os(tvOS)
          PreviewReviews(inset: inset)
#endif
          PreviewPosterShelf()
        }
      }
    }
    .background(Color.Piratic.background)
  }
}

struct PreviewLibraryPage: View {
  var body: some View {
    MediaCardsListView(cards: PreviewSample.posters, onLoadMoreContent: { _ in },
                       navigationLinkProvider: { $0.id })
      .background(Color.Piratic.background)
  }
}

/// Everything above under one name each: `PreviewCatalogTests` draws the whole list, so a
/// piece that stops drawing fails there and not in front of whoever opens it next.
@MainActor
enum PreviewCatalog {
  struct Entry {
    let name: String
    let size: CGSize
    let view: AnyView

    init(_ name: String, _ width: CGFloat, _ height: CGFloat, @ViewBuilder view: () -> some View) {
      self.name = name
      self.size = CGSize(width: width, height: height)
      self.view = AnyView(view())
    }
  }

  static var entries: [Entry] {
    let pieces = [
      Entry("scores", 420, 80) { PreviewScores().previewStage() },
      Entry("badges", 420, 150) { PreviewBadgeKinds().previewStage() },
      Entry("actions", 720, 100) { PreviewActions().previewStage() },
      Entry("poster-states", 1060, 400) { PreviewPosterStates().previewStage() },
      Entry("wide-card", 360, 280) { PreviewWideCard(showsPlay: true).frame(width: 300).previewStage() },
      Entry("title-head", 900, 500) { PreviewTitleHead(size: CGSize(width: 900, height: 500), inset: 40) },
      Entry("episode-rail", 900, 330) { PreviewEpisodeRail(inset: 40).padding(.vertical, 24) },
      Entry("ratings", 900, 480) { PreviewRatings(inset: 40).padding(.vertical, 24) },
      Entry("poster-shelf", 1000, 410) { NavigationStack { PreviewPosterShelf().padding(.vertical, 24) } },
      Entry("catalog-list", 600, 1400) { PreviewCatalogList().previewStage() },
      Entry("collections", 900, 500) { PreviewCollections().previewStage() }
    ]
    let pages = [
      Entry("page-home", 1200, 1700) { NavigationStack { PreviewHomePage() } },
      Entry("page-title", 1200, 1900) { NavigationStack { PreviewTitlePage() } },
      Entry("page-title-narrow", 402, 1700) { NavigationStack { PreviewTitlePage() } },
      Entry("page-library", 1200, 800) { NavigationStack { PreviewLibraryPage() } }
    ]
#if os(tvOS)
    return pieces + pages
#else
    return pieces + [Entry("reviews", 1100, 240) { PreviewReviews(inset: 40) },
                     Entry("capsules", 900, 180) { NavigationStack { PreviewCapsules(inset: 40).padding(.vertical, 24) } },
                     Entry("theme-picker", 560, 130) { PreviewThemePicker() }] + pages
#endif
  }
}

#Preview("Home page") { NavigationStack { PreviewHomePage() } }
#Preview("Title page") { NavigationStack { PreviewTitlePage() } }
#Preview("Library page") { NavigationStack { PreviewLibraryPage() } }
#endif
