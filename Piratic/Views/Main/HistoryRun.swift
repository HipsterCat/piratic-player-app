//
//  HistoryRun.swift
//  Piratic
//
//  What a press on History's joined card opens: the episodes folded into it, in the list of
//  seasons and episodes the title page and Download show (`EpisodeBlockList`; Sasha,
//  2027-01-01). Apple TV has no such list: there it is the page of stills «Все серии» is.
//

import SwiftUI
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// Episodes of one series standing in a row in History, each at its newest play.
struct HistoryRun: Identifiable {
  /// The card's: its newest play's.
  let id: Int
  let itemID: Int
  let title: String
  let caption: String
  /// First to last, whatever order they were watched in.
  let episodes: [MediaCard]

  /// The run `card` stands for, out of the plays it was made of.
  init?(_ card: MediaCard, in plays: [MediaCard]) {
    guard let group = card.playGroup,
          let run = HistoryView.runs(of: plays).first(where: { $0.first?.id == card.id }) else { return nil }
    id = card.id
    itemID = card.itemID
    title = card.title
    caption = group.caption
    episodes = run.sorted { ($0.season ?? 0, $0.video ?? 0) < ($1.season ?? 0, $1.video ?? 0) }
  }

  /// By season; plays that name none come first, with no head over them.
  var seasons: [(number: Int?, episodes: [MediaCard])] {
    episodes.reduce(into: []) { seasons, episode in
      if let last = seasons.last, last.number == episode.season {
        seasons[seasons.count - 1].episodes.append(episode)
      } else {
        seasons.append((episode.season, [episode]))
      }
    }
  }

  /// The play with the episode's own still: in a list of one series its cover says nothing.
  @MainActor
  static func still(_ play: MediaCard, points: CGFloat) -> MediaCard {
    guard let season = play.season, let episode = play.video else { return play }
    let still = AppContext.shared.metadataService.images.episodeStill(
      kinopubID: play.itemID, imdb: nil, season: season, episode: episode,
      pixelWidth: Int(points * 3), kinopubThumb: play.hoverStillURL)?.absoluteString ?? play.hoverStillURL
    guard let still else { return play }
    var card = play.withLandscapeImageURL(still)
    card.fallbackLandscapeURL = play.hoverStillURL
    card.fallbackBackdropURL = play.landscapeImageURL
    return card
  }
}

extension View {
  /// Shows `run` while there is one. An episode pressed there plays once the list has gone:
  /// a player asked for from under a sheet never comes.
  func historyRun(_ run: Binding<HistoryRun?>, play: @escaping (MediaCard) -> Void,
                  menu: @escaping (MediaCard) -> [MediaCardContextEntry]) -> some View {
    modifier(HistoryRunHost(run: run, play: play, menu: menu))
  }
}

private struct HistoryRunHost: ViewModifier {
  @Binding var run: HistoryRun?
  let play: (MediaCard) -> Void
  let menu: (MediaCard) -> [MediaCardContextEntry]

#if os(tvOS)
  @Environment(NavigationState.self) private var navigationState

  func body(content: Content) -> some View {
    content.onChange(of: run?.id) {
      guard let run else { return }
      self.run = nil
      navigationState.push(.allEpisodes(AllEpisodes(itemID: run.itemID) {
        AnyView(HistoryRunTVPage(run: run, play: play, menu: menu))
      }))
    }
  }
#else
  @State private var pressed: MediaCard?

  func body(content: Content) -> some View {
    content.sheet(item: $run, onDismiss: {
      guard let pressed else { return }
      self.pressed = nil
      play(pressed)
    }) { run in
      HistoryRunSheet(run: run, play: {
        pressed = $0
        self.run = nil
      }, close: { self.run = nil })
        .unforcingColorScheme()
    }
  }
#endif
}

#if os(tvOS)
private struct HistoryRunTVPage: View {
  let run: HistoryRun
  let play: (MediaCard) -> Void
  let menu: (MediaCard) -> [MediaCardContextEntry]

  var body: some View {
    TVPage(
      sections: [
        .masthead(id: "history-run-header",
                  TVPageMasthead(style: .collection, eyebrow: nil, title: run.title, count: run.caption)),
        .stills(id: "history-run", title: nil, columns: MainView.stillColumns, flow: .grid,
                caption: .always, overlayOnFocus: true,
                cards: run.episodes.map { HistoryRun.still($0, points: 400) })
      ],
      accessibilityID: "piratic.page.historyRun",
      onSelect: { _, item in
        if case .card(let card) = item { play(card) }
      },
      contextMenuProvider: menu,
      prefersFirstPosterFocus: true
    )
    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
  }
}
#else
private struct HistoryRunSheet: View {
  let run: HistoryRun
  let play: (MediaCard) -> Void
  let close: () -> Void

  @State private var collapsed: Set<String> = []

  private struct Row: Identifiable {
    let card: MediaCard
    var id: String { String(card.id) }
  }

  private var blocks: [EpisodeListBlock<Row>] {
    run.seasons.map { season in
      let poster = season.number.flatMap {
        AppContext.shared.metadataService.images.seasonPoster(
          itemID: run.itemID, imdb: nil, width: Int(PickerSheetThumb.poster.size.width * 3), season: $0)
      }
      return EpisodeListBlock(
        id: "season-\(season.number ?? -1)",
        title: season.number.map { SeasonsRailView.seasonName(nil, number: $0) } ?? "",
        subtitle: UnwatchedEpisodesCountText(season.episodes.count, noun: .of(run.itemID)).formatted(),
        posters: [poster].compactMap { $0 },
        rows: season.episodes.map(Row.init), showsHeader: season.number != nil)
    }
  }

  var body: some View {
#if os(macOS)
    page.frame(minWidth: 500, idealWidth: 600, minHeight: 460, idealHeight: 700)
#else
    NavigationStack { page }
#endif
  }

  private var page: some View {
    let blocks = blocks
    let all = Set(blocks.filter(\.showsHeader).map(\.id))
    let isAllCollapsed = all.isSubset(of: collapsed)
    return EpisodeBlockList(blocks: blocks, collapsed: $collapsed,
                            row: { row($0.card) }, trailing: { _ in EmptyView() }, menu: { _ in EmptyView() })
      .accessibilityIdentifier("piratic.historyRun")
      .pickerSheetPage(run.title, subtitle: run.caption,
                       foldAll: PickerSheetFoldAll(isAllCollapsed: isAllCollapsed, toggle: all.count > 1 ? {
                         withAnimation(.snappy(duration: 0.3)) { collapsed = isAllCollapsed ? [] : all }
                       } : nil),
                       close: close)
  }

  private func row(_ episode: MediaCard) -> some View {
    Button { play(episode) } label: {
      EpisodeListRow(
        title: episode.video.map { EpisodeText(season: nil, number: $0, name: name(of: episode), noun: .of(run.itemID)).listItem() }
          ?? episode.title,
        date: HistoryEventText(episode.watchedAt)?.formatted(),
        runtime: episode.durationSeconds.flatMap { RuntimeText(seconds: $0).formatted(.short) },
        picture: {
          MediaCardView(card: HistoryRun.still(episode, points: EpisodeListMetrics.pictureWidth), caption: .none)
            .accessibilityHidden(true)
        })
      .contentShape(Rectangle().inset(by: -10))
    }
    .buttonStyle(.plain)
    .accessibilityHint(Text("Plays or resumes"))
  }

  /// The one the title page settled on, else kino.pub's.
  private func name(of episode: MediaCard) -> String? {
    episode.mediaID.flatMap { EpisodeNames.shared.name(for: $0) }
      ?? EpisodeTitle.localized(episode.episodeName, number: episode.video)
  }
}
#endif
