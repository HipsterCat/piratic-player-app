//
//  DownloadEpisodesSheet.swift
//  Piratic
//
//  What a series' Download opens: its seasons and their episodes in the same list as «Все
//  серии» on the title page (`EpisodeBlockList`), each episode with its own button and «Все»
//  on the season (Sasha, 2026-12-23: «очень похожи (и должны быть…) на наш список при
//  загрузке»; before that, the Apple TV app's seasons page → episodes page, 2026-12-03).
//

import SwiftUI
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticMetadata
import PiraticUI

#if !os(tvOS)

struct DownloadEpisodesSheet: View {
  var model: MediaItemModel
  /// The season the page is on (the one Play opens): where the list opens.
  let initialSeason: Int?

  @Environment(\.dismiss) private var dismiss
  @State private var collapsed: Set<String> = []

  private struct Row: Identifiable {
    let season: Season
    let episode: Episode
    var id: String { "\(season.number)-\(episode.number)" }
  }

  private var item: MediaItem { model.hero.mediaItem }
  private var seasons: [Season] { model.downloadSeasons }

  private static func blockID(_ season: Int) -> String { "season-\(season)" }

  private var blocks: [EpisodeListBlock<Row>] {
    seasons.map { season in
      EpisodeListBlock(id: Self.blockID(season.number),
                       title: SeasonsRailView.seasonName(season.title, number: season.number),
                       subtitle: episodeCount(season.episodes.count),
                       posters: [seasonPosterURL(item: item, season: season.number)].compactMap { $0 },
                       rows: season.episodes.map { Row(season: season, episode: $0) })
    }
  }

  var body: some View {
#if os(macOS)
    // No navigation stack on the Mac: nothing is pushed, and its bar would carry the
    // title the sheet's own header draws (`pickerSheetPage`).
    page.frame(minWidth: 500, idealWidth: 600, minHeight: 460, idealHeight: 700)
#else
    NavigationStack { page }
#endif
  }

  private var page: some View {
    list
      .pickerSheetPage(item.localizedTitle, subtitle: subtitle, foldAll: foldAll, close: { dismiss() })
      // Asked from here: the page's own alerts sit under the sheet.
      .downloadPrompts(model)
  }

  private var subtitle: String {
    [SeasonCountText(seasons.count)?.formatted(),
     EpisodesLeftText(seasons.reduce(0) { $0 + $1.episodes.count })?.formatted()]
      .compactMap { $0 }.joined(separator: " · ")
  }

  private var foldAll: PickerSheetFoldAll {
    let all = Set(blocks.map(\.id))
    let isAllCollapsed = all.isSubset(of: collapsed)
    return PickerSheetFoldAll(isAllCollapsed: isAllCollapsed, toggle: all.count > 1 ? {
      withAnimation(.snappy(duration: 0.3)) { collapsed = isAllCollapsed ? [] : all }
    } : nil)
  }

  private var list: some View {
    let blocks = blocks
    return EpisodeBlockList(
      blocks: blocks,
      collapsed: $collapsed,
      initialID: initialSeason.flatMap { $0 == seasons.first?.number ? nil : Self.blockID($0) },
      top: { DownloadsHeldBackNote(center: AppContext.shared.downloadsCenter) },
      row: { row in
        EpisodeDownloadRow(model: model, item: item, season: row.season, episode: row.episode)
          .accessibilityIdentifier("piratic.downloadSheet.episode.\(row.season.number).\(row.episode.number)")
      },
      trailing: { block in
        if let season = seasons.first(where: { Self.blockID($0.number) == block.id }) {
          SeasonDownloadAllButton(itemID: item.id, season: season,
                                  isPreparing: model.seasons.preparingSeasonDownloads.contains(season.number)) {
            model.downloadSeason(season)
          }
        }
      },
      menu: { block in
        if let season = seasons.first(where: { Self.blockID($0.number) == block.id }) {
          DownloadFromMenu(model: model) { model.downloadSeason(season, from: $0) }
        }
      })
  }
}

// MARK: - Controls

/// One episode's row: the row itself is the button (one click does what the circle
/// would: download, pause / continue).
private struct EpisodeDownloadRow: View {
  var model: MediaItemModel
  let item: MediaItem
  let season: Season
  let episode: Episode

  @ObservedObject private var center = AppContext.shared.downloadsCenter

  private var key: String {
    MediaItemModel.episodeDownloadKey(season: season.number, episode: episode.number)
  }

  @Environment(\.episodeListRowIsLit) private var isLit

  var body: some View {
    Button(action: primary) {
      EpisodeListRow(
        title: EpisodeText(season: nil, number: episode.number,
                           name: EpisodeSpoilers.shownTitle(episode.displayName, of: episode)).listItem(),
        picture: {
          MediaCardView(card: card, caption: .none)
            .environment(\.keyboardCardFocused, isLit)
            .environment(\.mediaCardHidesDownloadMark, true)
            .accessibilityHidden(true)
        },
        trailing: {
          EpisodeDownloadControl(
            itemID: item.id, season: season.number, episode: episode.number,
            isPreparing: model.seasons.preparingEpisodeDownloads.contains(key),
            onDownload: { model.downloadEpisode(episode, in: season) },
            onDelete: { model.deleteEpisodeDownload(episode, in: season) })
        })
      .contentShape(Rectangle().inset(by: -10))
    }
    .buttonStyle(.plain)
    .contextMenu {
      if center.activity(itemID: item.id, season: season.number, video: episode.number) == nil,
         center.downloadedTitle(itemID: item.id, season: season.number, video: episode.number) == nil {
        DownloadFromMenu(model: model) { model.downloadEpisode(episode, in: season, from: $0) }
      }
    }
  }

  /// The episode's still with its watched tick, no Play: a press here downloads.
  private var card: MediaCard {
    let still = episodeStillURL(item: item, season: season.number, episode: episode)?.absoluteString
    var card = MediaCard(episode: episode, in: season, stillURL: still, primaryAction: .openDetail)
    if !episode.thumbnail.isEmpty, episode.thumbnail != still {
      card.fallbackLandscapeURL = EpisodeSpoilers.blursStill(of: episode)
        ? EpisodeSpoilers.blurred(episode.thumbnail) : episode.thumbnail
    }
    return card
  }

  private func primary() {
    if let activity = center.activity(itemID: item.id, season: season.number, video: episode.number) {
      if activity.needsRetry {
        center.retry(activity)
      } else if activity.isActive {
        center.pause(activity)
      } else {
        center.resume(activity)
      }
    } else if center.downloadedTitle(itemID: item.id, season: season.number, video: episode.number) == nil {
      model.downloadEpisode(episode, in: season)
    }
  }
}

/// One episode's button, from the center: a down arrow to start it, a spinner while its
/// links and size are got, the ring that pauses it, and once it is on the device the
/// filled circle whose menu deletes it. Only this view redraws on progress.
struct EpisodeDownloadControl: View {
  let itemID: Int
  let season: Int
  let episode: Int
  var isPreparing = false
  let onDownload: () -> Void
  let onDelete: () -> Void

  @ObservedObject private var center = AppContext.shared.downloadsCenter
  @ScaledMetric(relativeTo: .body) private var side: CGFloat = 26

  var body: some View {
    Group {
      if let activity = center.activity(itemID: itemID, season: season, video: episode) {
        DownloadActivityControl(activity: activity, center: center)
      } else if center.downloadedTitle(itemID: itemID, season: season, video: episode) != nil {
        Menu {
          Button(role: .destructive, action: onDelete) {
            Label("Delete Download", systemImage: "trash")
          }
          .systemDestructiveTint()
        } label: {
          Image(systemName: "arrow.down.circle.fill")
            .resizable()
            .scaledToFit()
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(.secondary)
            .frame(width: side, height: side)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text("Downloaded"))
      } else if isPreparing {
        ProgressView()
          .controlSize(.small)
          .frame(width: side, height: side)
      } else {
        // The ring's own circle at rest, so idle, preparing, downloading and done are one
        // size (Sasha 2026-12-07: a bordered circle read smaller than the ring beside it).
        Button(action: onDownload) {
          ZStack {
            Circle().strokeBorder(.secondary.opacity(0.3), lineWidth: 2)
            Image(systemName: "arrow.down")
              .font(.system(size: side * 0.38, weight: .bold))
              .foregroundStyle(.secondary)
          }
          .frame(width: side, height: side)
          .contentShape(Circle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text("Download"))
      }
    }
    .animation(.easeOut(duration: 0.2), value: phaseKey)
  }

  /// What the button is, for the cross-fade between its states.
  private var phaseKey: Int {
    if center.activity(itemID: itemID, season: season, video: episode) != nil { return 2 }
    if center.downloadedTitle(itemID: itemID, season: season, video: episode) != nil { return 3 }
    return isPreparing ? 1 : 0
  }
}

/// «↓ Все»: the season's episodes that are not on the device or on their way. Gone
/// once there is nothing left to ask for.
private struct SeasonDownloadAllButton: View {
  let itemID: Int
  let season: Season
  /// From the press until every episode has been handed over: a spinner, and a second
  /// press does nothing (it used to gather the season again, six times in a row).
  var isPreparing = false
  let action: () -> Void

  /// What is on the device or on its way, not progress: redraws on a start, a finish
  /// or a delete only.
  @ObservedObject private var badge = AppContext.shared.downloadsCenter.badge
  private var center: DownloadsCenter { AppContext.shared.downloadsCenter }

  var body: some View {
    let left = season.episodes.filter {
      center.activity(itemID: itemID, season: season.number, video: $0.number) == nil
        && center.downloadedTitle(itemID: itemID, season: season.number, video: $0.number) == nil
    }
    if isPreparing || !left.isEmpty {
      Button(action: action) {
        // Not a `Label`: in a list its icon takes the list's own icon column.
        HStack(spacing: 4) {
          if isPreparing {
            ProgressView().controlSize(.mini)
          } else {
            Image(systemName: "arrow.down").imageScale(.small)
          }
          Text("Downloads_All")
        }
        .fontWeight(.semibold)
      }
      .buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .disabled(isPreparing)
      .animation(.easeOut(duration: 0.2), value: isPreparing)
      .accessibilityIdentifier("piratic.downloadSheet.all.\(season.number)")
    }
  }
}

/// «Скачать из»: every source of the title a download can come from. Nothing with only one.
struct DownloadFromMenu: View {
  let model: MediaItemModel
  let action: (String) -> Void

  var body: some View {
    let sources = (model.isExternal ? [] : [VersionSourceMemory.kinoPub]) + model.downloadSources
    if sources.count > 1 {
      Menu {
        ForEach(sources, id: \.self) { id in
          Button(VersionSourceMemory.name(of: id)) { action(id) }
        }
      } label: {
        Label("Downloads_FromMenu", systemImage: "arrow.down.circle")
      }
    }
  }
}

// MARK: - Pictures and words

/// The season's poster from the worker (TMDB's season poster, else the title's).
@MainActor
func seasonPosterURL(item: MediaItem, season: Int?) -> URL? {
  AppContext.shared.metadataService.images.seasonPoster(
    itemID: item.id, imdb: item.imdb,
    width: Int(PickerSheetThumb.poster.size.width * 3), season: season)
}

/// An episode's still, by the one rule every surface uses (`TitleImageRoute.episodeStill`).
@MainActor
func episodeStillURL(item: MediaItem, season: Int, episode: Episode) -> URL? {
  AppContext.shared.metadataService.images.episodeStill(
    kinopubID: item.id, imdb: item.imdb, season: season, episode: episode.number,
    pixelWidth: Int(EpisodeListMetrics.pictureWidth * 3), kinopubThumb: episode.thumbnail)
}


/// What a title's downloads may ask before they start, on the page and on its download
/// sheet: no room (`DownloadSpaceShortage`), which quality (Settings › Downloads ›
/// «Спрашивать качество»), and whether cellular may carry it (› Сотовая сеть).
private struct DownloadPrompts: ViewModifier {
  var model: MediaItemModel

  private var qualityOptions: [DownloadQualityOption]? {
    if case .quality(let options) = model.hero.downloadPrompt?.kind { return options }
    return nil
  }

  private var cellularBytes: Int64? {
    if case .cellular(let bytes) = model.hero.downloadPrompt?.kind { return bytes }
    return nil
  }

  func body(content: Content) -> some View {
    content
      .alert("Downloads_NoSpaceTitle".localized,
             isPresented: Binding(get: { model.hero.downloadShortage != nil },
                                  set: { if !$0 { model.hero.downloadShortage = nil } }),
             presenting: model.hero.downloadShortage) { shortage in
        if shortage.fitting > 0 {
          Button(String(format: "Downloads_NoSpaceStartFitting".localized, shortage.fitting)) {
            shortage.startFitting()
          }
          Button("Cancel".localized, role: .cancel) {}
        } else {
          Button("OK".localized, role: .cancel) {}
        }
      } message: { shortage in
        Text(shortage.message)
      }
      .choiceAlert("DownloadPrompt_QualityTitle".localized,
                   style: .confirmationDialog,
                   isPresented: Binding(get: { qualityOptions != nil },
                                        set: { if !$0 { model.hero.downloadPrompt?.answer(nil) } }),
                   presenting: qualityOptions) { options in
        options.map { option in
          ChoiceAlertAction(option.title) { model.hero.downloadPrompt?.answer(option.label) }
        } + [ChoiceAlertAction("Cancel".localized, role: .cancel) { model.hero.downloadPrompt?.answer(nil) }]
      }
      .alert("DownloadPrompt_CellularTitle".localized,
             isPresented: Binding(get: { cellularBytes != nil },
                                  set: { if !$0 { model.hero.downloadPrompt?.answer(nil) } }),
             presenting: cellularBytes) { _ in
        Button("DownloadPrompt_Download".localized) { model.hero.downloadPrompt?.answer("yes") }
        Button("Cancel".localized, role: .cancel) { model.hero.downloadPrompt?.answer(nil) }
      } message: { bytes in
        Text(String(format: "DownloadPrompt_CellularMessage".localized,
                    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))
      }
  }
}

extension View {
  func downloadPrompts(_ model: MediaItemModel) -> some View {
    modifier(DownloadPrompts(model: model))
  }
}

#endif
