//  The Library's «Загружено»: everything downloaded or downloading, both engines,
//  through `DownloadsCenter`.
//
//  The best of the TV app's and Podcasts' pages (Sasha, 2026-12-03: «мы можем лучше,
//  чем у Эпл ТВ, и лучше, чем в подкастах»): one «⋯» menu holds Hide Watched, Delete All
//  Downloads, the order (release date or download date) and the look, grid or list —
//  both grouped by series. The grid is covers — posters or wide covers — each series
//  captioned with its episode count and opening onto its seasons; the list heads each
//  series' episodes with its name, the episodes in the order they came out. A download
//  in flight sits in the same list with its ring, not apart.
//  Two tips lead the page: automatic downloads and removing watched ones.
//

import SwiftUI
import Combine
import TipKit
import KinoPubBackend
import PiraticKit
import PiraticUI
import PiraticMedia
import PiraticMetadata

struct DownloadsView: View {

  @Environment(NavigationState.self) var navigationState
  @Environment(\.mediaNavigation) private var mediaNavigation
  @Environment(\.openURL) private var openURL
  /// Hosts Change Images, as on every other card grid.
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
#if os(macOS)
  @Environment(\.openWindow) private var openWindow
#endif
  /// The list redraws when a download starts, finishes or goes — not on progress.
  @ObservedObject private var badge: DownloadsBadge
  private let center: DownloadsCenter

  @AppStorage(DownloadsOptions.groupKey) private var groupsBySeries = true
  @AppStorage(DownloadsOptions.hideWatchedKey) private var hidesWatched = false
  @AppStorage(DownloadsOptions.sortKey) private var sortRaw = DownloadsSort.releaseDate.rawValue
  @AppStorage(DownloadsOptions.descendingKey) private var sortDescending = true
  @AppStorage(DownloadsOptions.coverStyleKey) private var coverStyleRaw = MediaCardRailStyle.posters.rawValue
  /// The row under the pointer (Mac): lit as a list cell, its still's Play on.
  @State private var hoveredRow: String?
  /// The flat list's frame in the window, for the grid's page margin on its rows.
  @State private var listFrame: CGRect = .zero
  /// How far in from the list's sides the Mac's table lays its cells (see
  /// `DownloadsListMargin`), measured on the download rows.
  @State private var cellInset = EdgeInsets()
  /// Automatic Downloads, watched so the empty page's offer turns into its «on» line.
  @AppStorage(AutoContinueDownloads.enabledKey) private var autoDownloadsOn = false

  /// Watched downloads, worked out when the list changes (it reads saved payloads).
  @State private var watched: Set<String> = []
  /// Watched marks and places mid-way, for the rows' stills.
  @State private var viewing = DownloadWatched.Viewing()
  @State private var confirmsDeleteAll = false
  /// Bumps when watch marks change, so Hide Watched and the cleanup tip follow them.
  @State private var watchRevision = 0

  /// Pushed onto the Library's stack (`Route.downloads`, iPhone) rather than a place of
  /// its own: no stack of its own then.
  private let embedded: Bool

  init(center: DownloadsCenter = AppContext.shared.downloadsCenter, embedded: Bool = false) {
    self.center = center
    self.embedded = embedded
    self.badge = center.badge
  }

  private var sort: DownloadsSort { DownloadsSort(rawValue: sortRaw) ?? .releaseDate }

  private var entries: [DownloadEntry] {
    let all = DownloadsLibrary.entries(activities: center.activities, downloaded: center.downloaded)
    return DownloadsLibrary.visible(all, hidingWatched: hidesWatched, watched: watched)
  }

  var body: some View {
    if embedded {
      page
    } else {
      RouteStack(tab: .downloads) { page }
    }
  }

  private var page: some View {
    content
      .platformNavigationTitle("Downloaded")
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          DownloadsOptionsMenu(layout: layoutBinding,
                               hidesWatched: $hidesWatched,
                               sort: sortBinding,
                               sortDescending: $sortDescending,
                               coverStyleRaw: $coverStyleRaw,
                               center: center,
                               hasDownloads: !(center.downloaded.isEmpty && center.activities.isEmpty),
                               onDeleteAll: { confirmsDeleteAll = true })
        }
      }
      .confirmationDialog("Downloads_DeleteAllTitle".localized,
                          isPresented: $confirmsDeleteAll, titleVisibility: .visible) {
        Button("Downloads_DeleteAll".localized, role: .destructive) { center.deleteAll() }
        Button("Cancel".localized, role: .cancel) {}
      } message: {
        Text("Downloads_DeleteAllMessage".localized)
      }
      .mediaCardNewFolderAlert(cardMenu)
      // The rows' right-click menu reaches Change Images through it.
      .environmentObject(cardMenu)
      // A watched mark from a row's menu: its tick at once (the mark is local first).
      .onReceive(cardMenu.$hudToast.compactMap { $0 }) { _ in watchRevision &+= 1 }
      .task { await cardMenu.refreshFolders() }
      .onAppear {
        center.reloadDownloaded()
        DownloadsCleanup.sweep()
      }
      .task(id: [badge.revision, watchRevision]) {
        let metas = center.downloaded.map(\.meta)
        viewing = DownloadWatched.viewing(of: metas)
        watched = viewing.watched
        DownloadsTips.update(center: center, watched: watched)
        // Then the account's marks and places, as the series' pages have them.
        let fresh = await DownloadWatched.freshItems(for: metas)
        guard !Task.isCancelled, !fresh.isEmpty else { return }
        viewing = DownloadWatched.viewing(of: metas, fresh: fresh)
        watched = viewing.watched
      }
      // An episode finished in the player (the Mac's is another window, nothing
      // remounts this page). The player writes its resume point every few seconds: the
      // quiet after the last write is one recount, not one per tick.
      .onReceive(NotificationCenter.default.publisher(for: .localWatchProgressDidChange)
        .debounce(for: .seconds(10), scheduler: RunLoop.main)) { _ in
        watchRevision &+= 1
      }
  }

  @ViewBuilder
  private var content: some View {
    let entries = entries
    if center.activities.isEmpty && center.downloaded.isEmpty {
      emptyView
    } else if groupsBySeries {
      grid(entries)
    } else {
      list(entries)
    }
  }

  // MARK: Grouped

  private var coverStyle: MediaCardRailStyle {
    MediaCardRailStyle(rawValue: coverStyleRaw) ?? .posters
  }

  private func grid(_ entries: [DownloadEntry]) -> some View {
    let groups = DownloadsLibrary.groups(entries, by: sort, descending: sortDescending)
    let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
    return MediaCardsListView(
      cards: groups.map(card(for:)),
      onLoadMoreContent: { _ in },
      // A series opens its downloaded seasons; a film its title page.
      navigationLinkProvider: { $0.isSeries ? Route.downloadedSeries($0.itemID) : Route.detailsById($0.itemID) },
      onPlay: { card in
        // A finished copy, not one still on its way (in-flight entries come first).
        if let meta = byID[card.itemID]?.entries.first(where: { $0.downloadedTitle != nil })?.meta {
          play(meta)
        }
      },
      contextMenuProvider: { card in
        guard let group = byID[card.itemID] else { return [] }
        return contextEntries(for: group, card: card)
      },
      // The tips scroll with the grid, as Podcasts' card scrolls with its Library — not
      // a bar pinned over it (Sasha, 2026-12-06).
      header: { inset in
        AnyView(VStack(spacing: 0) {
          DownloadsHeldBackNote(center: center)
            .padding(.horizontal, inset)
          DownloadsTipsBar(horizontalInset: inset)
        })
      })
  }

  /// A series opens its seasons; a film plays (it is on the device), its caption the
  /// year and runtime. «6 серий» sits where a collection's counts do.
  private func card(for group: DownloadGroup) -> MediaCard {
    let first = group.entries.first?.meta
    // The stored file is only the rung for a worker outage: `MediaCard.coverURL` asks the
    // worker's poster route by the title id, the same request as on every other page.
    let poster = group.poster
      ?? AppContext.shared.metadataService.images.url(.poster, kinopubID: group.id, imdb: nil, width: 400)?.absoluteString
      ?? first?.imageUrl ?? ""
    var stats: [MediaCardCaptionStat] = []
    if group.isSeries {
      // Plain words, as the film's year line: the cover already wears the download glyph
      // (Sasha, 2026-12-13: «иконка какая-то у кол-ва серий»).
      stats.append(MediaCardCaptionStat(systemImage: "", value: episodeCount(group.entries.count)))
    } else if let first {
      let parts = [first.year.map(String.init), first.durationSeconds.flatMap { RuntimeText(seconds: $0).formatted(.medium) }]
        .compactMap { $0 }
      if !parts.isEmpty {
        // Plain text, like the year line under every other card: no film glyph (Sasha,
        // 2026-12-09, «зачем, когда везде не так»).
        stats.append(MediaCardCaptionStat(systemImage: "", value: parts.joined(separator: " · ")))
      }
    }
    if let status = status(of: group) {
      // In place of a film's year line; after a series' episode count.
      if !group.isSeries { stats = [] }
      stats.append(MediaCardCaptionStat(systemImage: "", value: status))
    }
    let card = MediaCard(id: group.id,
                         posterURL: poster,
                         title: group.title,
                         itemID: group.id,
                         isSeries: group.isSeries,
                         // A film plays once it is on the device; on its way, its page. As a
                         // poster it opens its page all the same (`opensPlayerOnSelect`).
                         primaryAction: group.isSeries || !group.entries.contains { $0.downloadedTitle != nil }
                           ? .openDetail : .play,
                         captionStats: stats)
    return coverStyle == .wide ? card.asWideTitleCard() : card
  }

  private func activities(of group: DownloadGroup) -> [DownloadActivity] {
    let ids = Set(group.entries.compactMap { entry in
      if case .active(let id) = entry.state { return id }
      return nil
    })
    return ids.isEmpty ? [] : center.activities.filter { ids.contains($0.id) }
  }

  /// What the cover cannot say: a download that failed, and why, first of all; then what
  /// the ones on their way are doing. Nil when everything is on the device.
  private func status(of group: DownloadGroup) -> String? {
    let activities = activities(of: group)
    if let failed = activities.first(where: { $0.phase == .failed }) { return (failed.failure ?? .other).message }
    if activities.contains(where: \.isActive) { return "Downloading".localized }
    if activities.contains(where: { $0.phase == .preparing }) { return "Downloads_Preparing".localized }
    if activities.contains(where: { $0.phase == .queued }) { return "Waiting".localized }
    if activities.contains(where: { $0.phase == .interrupted }) { return "Interrupted".localized }
    return nil
  }

  private func contextEntries(for group: DownloadGroup, card: MediaCard) -> [MediaCardContextEntry] {
    var entries: [MediaCardContextEntry] = [
      .action(MediaCardContextAction(id: "open", title: group.isSeries ? "Downloads_OpenSeries".localized
                                                           : "Downloads_OpenTitle".localized,
                                     systemImage: "info.circle", handler: {
        mediaNavigation?(Route.detailsById(group.id))
      }))
    ]
    // The poster opens the title page; the copy on the device plays from here, offline too.
    if !group.isSeries, let meta = group.entries.first(where: { $0.downloadedTitle != nil })?.meta {
      entries.insert(.action(MediaCardContextAction(id: "play", title: "Play".localized,
                                                    systemImage: "play.fill", handler: {
        play(meta)
      })), at: 0)
    }
    let failed = activities(of: group).filter(\.needsRetry)
    if !failed.isEmpty {
      entries.insert(.action(MediaCardContextAction(id: "retry", title: "Retry Download".localized,
                                                    systemImage: "arrow.clockwise", handler: {
        for activity in failed { center.retry(activity) }
      })), at: 0)
    }
    entries.append(.action(MediaCardContextAction(id: "delete", title: "Delete Download".localized,
                                                  systemImage: "trash", role: .destructive, handler: {
      remove(group.entries)
    })))
    // The image actions every other card has: Change Images and the picture URLs.
    if cardMenu.canChangeImages {
      entries.append(.divider(id: "images-divider"))
      entries.append(.action(MediaCardContextAction(id: "change-images", title: String(localized: "Change Images"),
                                                    systemImage: "photo.on.rectangle",
                                                    handler: { cardMenu.changeImages(card) })))
    }
    let rows = MediaCardContextMenus.imageURLRowsEnabled
      ? MediaCardContextMenus.artworkURLRows(for: card, surface: .shelf) : []
    if !rows.isEmpty {
      entries.append(.divider(id: "image-urls-divider"))
      for (index, row) in rows.enumerated() {
        entries.append(MediaCardContextMenus.imageURLEntry(index: index, role: row.role, url: row.url,
                                                           open: { openURL($0) }))
      }
    }
    return entries
  }

  // MARK: Flat

  /// The list, grouped as the grid is (Sasha, 2026-12-17: «надо группировать и тут…
  /// иначе группировка подзаголовками»): each series under its name, its episodes in the
  /// order they came out; the series and films in the page's order.
  private func list(_ entries: [DownloadEntry]) -> some View {
    let groups = DownloadsLibrary.groups(entries, by: sort, descending: sortDescending)
    let order = groups.flatMap(\.entries).map(\.id)
    return List {
      Section {
        DownloadsHeldBackNote(center: center)
          .listRowInsets(.vertical, 0)
          .modifier(DownloadsListMargin(list: listFrame, cellInset: cellInset))
#if !os(tvOS)
          .listRowSeparator(.hidden)
#endif
        DownloadsTipsBar(horizontalInset: 0)
          .listRowInsets(.vertical, 0)
          .modifier(DownloadsListMargin(list: listFrame, cellInset: cellInset))
#if !os(tvOS)
          .listRowSeparator(.hidden)
#endif
      }
      ForEach(groups) { group in
        Section {
#if os(macOS)
          // The heading in the page, as the series page's seasons (the Mac's pinned
          // section bar ran edge to edge, off the rows' margin).
          if group.isSeries {
            listHeading(group.title)
              .padding(.top, group.id == groups.first?.id ? 0 : 12)
              .listRowSeparator(.hidden)
              .modifier(DownloadsListMargin(list: listFrame, cellInset: cellInset))
          }
#endif
          ForEach(group.entries) { entry in
            let index = order.firstIndex(of: entry.id) ?? 0
            DownloadEntryRow(entry: entry, center: center, showsSeriesTitle: !group.isSeries,
                             watch: DownloadWatched.state(of: entry.meta, in: viewing),
                             isLit: hoveredRow == entry.id, play: play)
              .modifier(DownloadsListMargin(list: listFrame, cellInset: cellInset, measured: $cellInset))
#if os(iOS) || os(visionOS)
              // No line over a section's first row: its heading is above it.
              .listRowSeparator(entry.id == group.entries.first?.id ? .hidden : .automatic, edges: .top)
#endif
              .modifier(DownloadRowHoverChrome(id: entry.id,
                                               previousID: index > 0 ? order[index - 1] : nil,
                                               nextID: index + 1 < order.count ? order[index + 1] : nil,
                                               hovered: $hoveredRow))
          }
        } header: {
#if !os(macOS)
          if group.isSeries { listHeading(group.title) }
#endif
        }
      }
    }
    .listStyle(.plain)
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { listFrame = $0 }
    // The note and the tips are rows that are often empty: at the system's 44 pt
    // minimum they left a gap under the title (Sasha, 2026-12-13: «отступ гигантский»).
    .environment(\.defaultMinListRowHeight, 0)
  }

  /// A series' name over its episodes in the list.
  private func listHeading(_ title: String) -> some View {
    Text(verbatim: title)
#if os(macOS)
      .font(.title3.weight(.semibold))
#endif
  }

  // MARK: Actions

  private var layoutBinding: Binding<DownloadsLayout> {
    Binding(get: { groupsBySeries ? .grid : .list }, set: { groupsBySeries = $0 == .grid })
  }

  private var sortBinding: Binding<DownloadsSort> {
    Binding(get: { sort }, set: { sortRaw = $0.rawValue; sortDescending = $0.prefersDescending })
  }

  private func play(_ meta: DownloadMeta) {
    playDownload(meta, navigation: mediaNavigation, navigationState: navigationState) {
#if os(macOS)
      openWindow(id: PlaybackWindowState.windowID)
#endif
    }
  }

  private func remove(_ entries: [DownloadEntry]) {
    for entry in entries {
      if case .active(let id) = entry.state, let activity = center.activities.first(where: { $0.id == id }) {
        center.cancel(activity)
      }
    }
    center.delete(entries.compactMap(\.downloadedTitle))
  }

  /// Downloads is a local-only feature — nothing here can fail to "load", so this
  /// is always an empty state, never an error one. Automatic Downloads is offered in
  /// the empty state itself (its action, as the system empty states carry theirs), not
  /// as a tip above it (Sasha, 2026-12-04); once on, the line says what it does.
  private var emptyView: some View {
    let message = String(format: (autoDownloadsOn ? "Downloads_EmptyAutoOnMessage" : "Downloads_EmptyAutoOffMessage").localized,
                         AutoContinueDownloads.episodesAhead)
    return UnavailableView(title: "You don't have any downloads yet",
                           systemImage: "arrow.down.circle",
                           message: message,
                           retryTitle: autoDownloadsOn ? nil : "Downloads_TurnOnAutomatic",
                           onRetry: autoDownloadsOn ? nil : {
      withAnimation {
        AutoContinueDownloads.isOn = true
        AutomaticDownloadsTip.isOff = false
      }
    })
    .animation(.default, value: autoDownloadsOn)
  }
}

// MARK: - Options menu

/// The page's «⋯»: Hide Watched, Delete All Downloads, the order, grid or list and, as a
/// grid, the cover shape; while something downloads, Pause All and Simultaneous
/// Downloads too (what the Mac's Activity window has).
private struct DownloadsOptionsMenu: View {
  @Binding var layout: DownloadsLayout
  @Binding var hidesWatched: Bool
  @Binding var sort: DownloadsSort
  @Binding var sortDescending: Bool
  @Binding var coverStyleRaw: String
  @ObservedObject var center: DownloadsCenter
  let hasDownloads: Bool
  let onDeleteAll: () -> Void

  var body: some View {
    Menu {
      Section {
        Toggle(isOn: $hidesWatched) {
          Label("Downloads_HideWatched", systemImage: "eye.slash")
        }
        Button(role: .destructive, action: onDeleteAll) {
          Label("Downloads_DeleteAll", systemImage: "trash")
        }
        .systemDestructiveTint()
        .disabled(!hasDownloads)
      }
      // «Сортировка ›» with the order inside: inline, its four rows ran the menu off
      // an iPhone's screen (simulator).
      Menu {
        SortMenuSections(fields: DownloadsSort.allCases,
                         field: $sort,
                         descending: $sortDescending,
                         titleKey: \.titleKey,
                         descendingTitleKey: \.descendingTitleKey,
                         ascendingTitleKey: \.ascendingTitleKey)
      } label: {
        Label("Sort_By", systemImage: "arrow.up.arrow.down")
        Text(LocalizedStringKey(sort.titleKey))
      }
      // Grid or list, both grouped by series (Sasha, 2026-12-17): the look, as the
      // Collections page's View Options pick theirs.
      Picker(selection: $layout) {
        ForEach(DownloadsLayout.allCases) { layout in
          Label(LocalizedStringKey(layout.titleKey), systemImage: layout.systemImage).tag(layout)
        }
      } label: {
        Text("View Options")
      }
      .pickerStyle(.inline)
      Section {
        if layout == .grid {
          Picker(selection: $coverStyleRaw) {
            Label("Downloads_CoversPosters", systemImage: "rectangle.portrait")
              .tag(MediaCardRailStyle.posters.rawValue)
            Label("Downloads_CoversWide", systemImage: "rectangle")
              .tag(MediaCardRailStyle.wide.rawValue)
          } label: {
            Label("Downloads_Covers", systemImage: "rectangle.on.rectangle")
          }
          // A submenu with the shape as its value: inline, the menu ran off an iPhone's
          // screen (simulator).
          .pickerStyle(.menu)
        }
      }
      if center.hasActivity {
        Section {
          if center.isAnyActive {
            Button { center.pauseAll() } label: { Label("Pause Downloads", systemImage: "pause") }
          } else if center.isAnyResumable {
            Button { center.resumeAll() } label: { Label("Resume Downloads", systemImage: "arrow.down") }
          }
          Toggle("Simultaneous Downloads", isOn: $center.simultaneous)
        }
      }
    } label: {
      Label("Download Options", systemImage: "ellipsis")
    }
    .accessibilityIdentifier("piratic.downloads.options")
  }
}

/// Plays a download: the player window on the Mac (`openPlayerWindow` opens it), the
/// player pushed on the stack elsewhere.
@MainActor
func playDownload(_ meta: DownloadMeta, navigation: (@MainActor (any Hashable) -> Void)?,
                  navigationState: NavigationState, openPlayerWindow: () -> Void) {
#if os(macOS)
  PlaybackWindowState.shared.show(item: meta, mode: .media, from: navigationState)
  openPlayerWindow()
#else
  navigation?(DownloadsRoutes.player(meta, token: UUID()))
#endif
}

// MARK: - Series page

/// One series: its downloaded episodes by season, newest season last, as the TV app's
/// show page. The same rows as the flat list, without the series' name on each.
struct DownloadedSeriesPage: View {
  let seriesID: Int
  let center: DownloadsCenter

  @ObservedObject private var badge: DownloadsBadge
  @AppStorage(DownloadsOptions.hideWatchedKey) private var hidesWatched = false
  @State private var watched: Set<String> = []
  /// Watched marks and places mid-way, for the rows' stills.
  @State private var viewing = DownloadWatched.Viewing()
  /// Bumps when watch marks change, so the rows' bars and ticks follow them.
  @State private var watchRevision = 0
  /// The row under the pointer (Mac): lit as a list cell, its still's Play on.
  @State private var hoveredRow: String?
  /// Hosts Change Images from a row's right-click menu.
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  /// The list's frame and the Mac table's own cell inset: the rows on the grid's margins.
  @State private var listFrame: CGRect = .zero
  @State private var cellInset = EdgeInsets()
  @Environment(\.mediaNavigation) private var mediaNavigation
  @Environment(\.dismiss) private var dismiss
  @Environment(NavigationState.self) private var navigationState
#if os(macOS)
  @Environment(\.openWindow) private var openWindow
#endif

  init(seriesID: Int, center: DownloadsCenter) {
    self.seriesID = seriesID
    self.center = center
    self.badge = center.badge
  }

  private func play(_ meta: DownloadMeta) {
    playDownload(meta, navigation: mediaNavigation, navigationState: navigationState) {
#if os(macOS)
      openWindow(id: PlaybackWindowState.windowID)
#endif
    }
  }

  /// Every download of the series, hidden ones too: what Delete removes and what
  /// leaving the page goes by.
  private var allEntries: [DownloadEntry] {
    DownloadsLibrary.entries(activities: center.activities, downloaded: center.downloaded)
      .filter { $0.meta.id == seriesID }
  }

  private var entries: [DownloadEntry] {
    DownloadsLibrary.visible(allEntries, hidingWatched: hidesWatched, watched: watched)
  }

  private var title: String {
    (center.downloaded.first { $0.meta.id == seriesID }?.meta
      ?? center.activities.first { $0.meta.id == seriesID }?.meta)?.localizedTitle ?? ""
  }

  var body: some View {
    let sections = DownloadsLibrary.seasons(of: entries)
    List {
      ForEach(sections) { section in
        Section {
#if os(macOS)
          // The season as a heading in the page, as iOS's list has it: the Mac's pinned
          // section bar ran edge to edge with a rule under it, off the rows' margin
          // (Sasha, 2026-12-13: «убери такой заголовок… сделай как на айос»).
          if section.season > 0 {
            Text(verbatim: SeasonText(section.season).formatted(.long))
              .font(.title3.weight(.semibold))
              .padding(.top, section.id == sections.first?.id ? 0 : 12)
              .listRowSeparator(.hidden)
              .modifier(DownloadsListMargin(list: listFrame, cellInset: cellInset))
          }
#endif
          let rows = section.entries
          ForEach(rows.indices, id: \.self) { index in
            let entry = rows[index]
            DownloadEntryRow(entry: entry, center: center, showsSeriesTitle: false,
                             watch: DownloadWatched.state(of: entry.meta, in: viewing),
                             isLit: hoveredRow == entry.id, play: play)
              .modifier(DownloadsListMargin(list: listFrame, cellInset: cellInset, measured: $cellInset))
              .modifier(DownloadRowHoverChrome(id: entry.id,
                                               previousID: index > 0 ? rows[index - 1].id : nil,
                                               nextID: index + 1 < rows.count ? rows[index + 1].id : nil,
                                               hovered: $hoveredRow))
          }
        } header: {
#if !os(macOS)
          if section.season > 0 {
            Text(verbatim: SeasonText(section.season).formatted(.long))
          }
#endif
        }
      }
    }
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { listFrame = $0 }
    .environment(\.defaultMinListRowHeight, 0)
    .listStyle(.plain)
    .navigationTitle(Text(verbatim: title))
#if os(iOS) || os(visionOS)
    // A series' name is often long: inline, it fits (large, it was cut off).
    .navigationBarTitleDisplayMode(.inline)
#endif
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Button {
            mediaNavigation?(Route.detailsById(seriesID))
          } label: {
            Label("Downloads_OpenSeries", systemImage: "info.circle")
          }
          Toggle(isOn: $hidesWatched) {
            Label("Downloads_HideWatched", systemImage: "eye.slash")
          }
          Button(role: .destructive) {
            let entries = allEntries
            for entry in entries {
              if case .active(let id) = entry.state,
                 let activity = center.activities.first(where: { $0.id == id }) {
                center.cancel(activity)
              }
            }
            center.delete(entries.compactMap(\.downloadedTitle))
          } label: {
            Label("Downloads_DeleteSeries", systemImage: "trash")
          }
          .systemDestructiveTint()
        } label: {
          Label("Download Options", systemImage: "ellipsis")
        }
      }
    }
    .task(id: [badge.revision, watchRevision]) {
      let metas = center.downloaded.filter { $0.meta.id == seriesID }.map(\.meta)
      viewing = DownloadWatched.viewing(of: metas)
      watched = viewing.watched
      // Then the account's marks and places, as the series' page has them.
      let fresh = await DownloadWatched.freshItems(for: metas)
      guard !Task.isCancelled, !fresh.isEmpty else { return }
      viewing = DownloadWatched.viewing(of: metas, fresh: fresh)
      watched = viewing.watched
    }
    // As on the Downloads page: one recount after the player's last resume-point write.
    .onReceive(NotificationCenter.default.publisher(for: .localWatchProgressDidChange)
      .debounce(for: .seconds(10), scheduler: RunLoop.main)) { _ in
      watchRevision &+= 1
    }
    .mediaCardNewFolderAlert(cardMenu)
    .environmentObject(cardMenu)
    .onReceive(cardMenu.$hudToast.compactMap { $0 }) { _ in watchRevision &+= 1 }
    .task { await cardMenu.refreshFolders() }
    .onChange(of: allEntries.isEmpty) { _, empty in
      // The last episode went: back to the list rather than an empty page.
      if empty { dismiss() }
    }
  }
}

// MARK: - Row

/// One episode or film, finished or downloading — the flat list and a series' page.
/// Picture, a small line above the name (series and episode, or the year), the name,
/// and under it quality and size; the download's status trails. No buttons in the row
/// (Sasha, 2026-12-13): the still plays, as on every episode card, and a tap anywhere
/// plays a finished one or opens the title of one still downloading. The trailing glyph
/// opens the row's menu (as the TV app's), swipe deletes or cancels.
private struct DownloadEntryRow: View {
  let entry: DownloadEntry
  @ObservedObject var center: DownloadsCenter
  let showsSeriesTitle: Bool
  /// The viewing: the still's bar or watched tick, as every episode card has them.
  var watch = DownloadWatched.State(progress: nil, isWatched: false)
  /// The pointer is on the row (Mac): the still is in its hover state — Play and the
  /// runtime on it — wherever on the row the pointer is (Sasha, 2026-12-09).
  var isLit: Bool = false
  let play: (DownloadMeta) -> Void

  @Environment(\.mediaNavigation) private var mediaNavigation
  @Environment(\.openURL) private var openURL
  @EnvironmentObject private var cardMenu: MediaCardMenuCoordinator
  /// Wider than the 110 pt it was: the picture is what a row is read by (Sasha,
  /// 2026-12-13: «увеличить по умолчанию широкую карточку»).
  @ScaledMetric(relativeTo: .body) private var thumbWidth: CGFloat = 150
  /// `DownloadActivityControl`'s ring size, so finished and running rows line up.
  @ScaledMetric(relativeTo: .body) private var glyphSide: CGFloat = 26
  @State private var size: Int64?
  /// This row's press, for the player's zoom out of its still.
  @State private var zoomKey = UUID()

  private var meta: DownloadMeta { entry.meta }

  private var activity: DownloadActivity? {
    guard case .active(let id) = entry.state else { return nil }
    return center.activities.first { $0.id == id }
  }

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      thumb
      VStack(alignment: .leading, spacing: 3) {
        if let eyebrow {
          Text(eyebrow)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Text(title)
          .font(.body.weight(.semibold))
          .lineLimit(2)
        if let activity {
          DownloadActivityStatus(activity: activity)
        } else {
          footer
        }
      }
#if !os(tvOS)
      // The separator from the text, past the picture, as Mail's rows have it.
      .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
#endif
      Spacer(minLength: 8)
      // The status where the ring is: the ring on its way, the downloaded glyph once
      // done — here and not again on the still (Sasha, 2026-12-13).
      if let activity {
        DownloadActivityControl(activity: activity, center: center)
      } else {
        downloadedGlyph
      }
      // The right-click menu as a button of its own, for whoever does not right-click
      // (Sasha, 2026-12-13: «три точки добавь еще как отдельную кнопку»).
      moreMenu
    }
#if !os(tvOS)
    // …and to the row's end on the margin: the Mac's table ran it to the window's edge.
    .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
#endif
    .padding(.vertical, 4)
#if os(macOS)
    // The lit row's plate: as far past the picture on the left as above and below it
    // (Sasha, 2026-12-13: «слева от миниатюры меньше чем сверху и снизу»).
    .background {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(Color.primary.opacity(isLit ? 0.08 : 0))
        .padding(.horizontal, -8)
        .padding(.vertical, -4)
    }
#endif
    .contentShape(Rectangle())
    .onTapGesture { primaryAction() }
#if !os(tvOS)
    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
      if let activity {
        Button(role: .destructive) { center.cancel(activity) } label: {
          Label("Cancel Download", systemImage: "xmark")
        }
        // Red said outright: the root tint (the label colour) painted the Mac's swipe
        // button a blank white pill in Dark, black in Light (Sasha, 2026-12-13).
        .tint(.red)
        if activity.isActive {
          Button { center.pause(activity) } label: { Label("Pause Download", systemImage: "pause") }
            .tint(.orange)
        }
      } else if let title = entry.downloadedTitle {
        Button(role: .destructive) { center.delete(title) } label: {
          Label("Delete Download", systemImage: "trash")
        }
        .tint(.red)
      }
    }
#endif
    // The card menu every picture has: the row's actions, then Change Images and (DEBUG)
    // the picture links to open or copy (Sasha, 2026-12-13: «пкм пусть работает с
    // нашими приколами копирования обложки»).
    .modifier(MediaCardContextMenuModifier(isEnabled: true, entriesProvider: { contextEntries }))
    .task(id: entry.id) {
      guard let title = entry.downloadedTitle else { return }
      let url = title.localURL
      size = await Task.detached(priority: .utility) { DownloadedTitle.diskSize(at: url) }.value
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }

  private func primaryAction() {
    if entry.downloadedTitle != nil {
#if os(iOS) || os(visionOS)
      PlaybackLauncher.shared.nextSource = zoomKey
#endif
      play(meta)
    } else {
      mediaNavigation?(Route.detailsById(meta.id))
    }
  }

  // Words

  /// «Сериал · 2 сезон, 6 серия» in the flat list, «6 серия» on the series' page, the
  /// year for a film.
  private var eyebrow: String? {
    if entry.isEpisode {
      let marker = meta.metadata.video.map {
        // Under a season header the season is said already.
        EpisodeText(season: showsSeriesTitle ? meta.metadata.season : nil, number: $0).formatted(.long)
      } ?? meta.episodeLabel
      let line = [showsSeriesTitle ? meta.localizedTitle : nil, marker].compactMap { $0 }.joined(separator: " · ")
      // An episode with no name is called by its number: once, not over itself (Sasha,
      // 2026-12-13, «2 серия» over «2 серия»).
      return line == title ? nil : line
    }
    return meta.year.map(String.init)
  }

  private var title: String {
    if entry.isEpisode {
      if let name = meta.episodeTitle, !name.isEmpty { return name }
      return meta.originalTitle.isEmpty ? (meta.episodeLabel ?? meta.localizedTitle) : meta.originalTitle
    }
    return meta.localizedTitle
  }

  /// The quality mark (4K / HD / SD, the drawn badges of the title page and the Info
  /// sheet — never «816p»), then the size.
  private var footer: some View {
    HStack(spacing: 6) {
      if let qualityMark {
        MediaBadgeImages([qualityMark])
      }
      if let detail {
        Text(verbatim: detail)
          .lineLimit(1)
      }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }

  /// The tier of the file that was downloaded, by its picture as the Info sheet counts it:
  /// a 1920×816 film is HD, anything taller than 1080 lines comes from a 4K master.
  private var qualityMark: String? {
    guard let quality = meta.quality, !quality.isEmpty else { return nil }
    let file = meta.files.first { $0.honestQualityLabel == quality || $0.quality == quality }
    let width = file?.w ?? 0
    let height = (file?.h).flatMap { $0 > 0 ? $0 : nil } ?? Int(quality.dropLast()) ?? 0
    if width >= 3840 || height > 1080 { return "4K" }
    if width >= 1280 || height >= 720 { return "HD" }
    return height > 0 ? "SD" : nil
  }

  private var detail: String? {
    var parts: [String] = []
    // Size only: «Нет меток пропуска» is not the row's business (Sasha, 2026-12-13).
    if let size, size > 0 { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  // Picture

  private var thumbURL: URL? {
    let images = AppContext.shared.metadataService.images
    if entry.isEpisode, let season = meta.metadata.season, let number = meta.metadata.video {
      return images.episodeStill(kinopubID: meta.id, imdb: nil, season: season, episode: number,
                                 pixelWidth: 360, kinopubThumb: meta.stillUrl ?? meta.imageUrl)
    }
    return downloadPosterURL(meta).flatMap(URL.init(string:))
  }

  /// One 16:9 card for both (`MediaCardView`): an episode's still, a film's wide cover
  /// (the worker's cover chain, as the grid's «Широкие»), never a poster in a row (Sasha,
  /// 2026-12-13: «у фильмов тоже показывать широкую… кавер»). Play and the runtime under
  /// the pointer; the row's hover reaches it as the card's own (focus = hover), so the
  /// whole row lights it. The download status trails the row, not on the picture.
  private var thumb: some View {
    MediaCardView(card: entry.isEpisode ? stillCard : coverCard, caption: .none)
      .environment(\.keyboardCardFocused, isLit)
      .environment(\.mediaCardHidesDownloadMark, true)
      .frame(width: thumbWidth)
#if os(iOS) || os(visionOS)
      // The player grows out of this still (`PlayerZoomSource`).
      .playerZoomSource(key: zoomKey)
#endif
      .accessibilityHidden(true)
  }

  private var coverCard: MediaCard {
    MediaCard(id: meta.id,
              posterURL: downloadPosterURL(meta) ?? "",
              title: title,
              progress: watch.progress,
              itemID: meta.id,
              video: meta.metadata.video,
              isWatched: watch.isWatched,
              durationSeconds: meta.durationSeconds,
              primaryAction: entry.downloadedTitle != nil ? .play : .openDetail)
      .asWideTitleCard()
  }

  private var stillCard: MediaCard {
    let still = thumbURL?.absoluteString ?? ""
    return MediaCard(id: meta.metadata.video ?? meta.id,
                     posterURL: still,
                     title: title,
                     progress: watch.progress,
                     landscapeImageURL: still,
                     itemID: meta.id,
                     video: meta.metadata.video,
                     season: meta.metadata.season,
                     isWatched: watch.isWatched,
                     isSeries: true,
                     durationSeconds: meta.durationSeconds,
                     // Plays only once it is on the device: no Play on one on its way.
                     primaryAction: entry.downloadedTitle != nil ? .play : .openDetail)
  }

  // Menu

  /// A finished download's glyph, where a download's ring is: the status, nothing to press.
  private var downloadedGlyph: some View {
    Image(systemName: "arrow.down.circle.fill")
      .font(.system(size: glyphSide * 0.8))
      .foregroundStyle(.secondary)
      .frame(width: glyphSide, height: glyphSide)
      .accessibilityLabel(Text("Downloaded"))
  }

  /// «⋯»: the same menu as the row's right-click.
  private var moreMenu: some View {
    Menu {
      MediaCardContextMenuItems(entries: contextEntries)
    } label: {
      Image(systemName: "ellipsis")
        .font(.body.weight(.semibold))
        .foregroundStyle(.secondary)
        .frame(width: glyphSide, height: glyphSide)
        .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.borderless)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel(Text("More"))
  }

  /// The download's own actions first (Play, pause / resume / cancel, Delete), then the
  /// card menu every picture has — watched marks, bookmarks, the title, Change Images and
  /// the picture links (Sasha, 2026-12-13: «действия по контексту = загрузке» on top,
  /// «с большинством» of the card's below).
  private var contextEntries: [MediaCardContextEntry] {
    var entries: [MediaCardContextEntry] = []
    func action(_ id: String, _ title: String, _ image: String, role: ButtonRole? = nil,
                _ handler: @escaping () -> Void) {
      entries.append(.action(MediaCardContextAction(id: "download-\(id)", title: title.localized,
                                                    systemImage: image, role: role, handler: handler)))
    }
    if entry.downloadedTitle != nil {
      action("play", "Play", "play.fill") { play(meta) }
    }
    if let activity {
      if activity.isActive {
        action("pause", "Pause Download", "pause") { center.pause(activity) }
      } else if activity.needsRetry {
        action("retry", "Retry Download", "arrow.clockwise") { center.retry(activity) }
      } else if activity.phase != .preparing {
        action("resume", "Resume Download", "arrow.down") { center.resume(activity) }
      }
      action("cancel", "Cancel Download", "xmark", role: .destructive) { center.cancel(activity) }
    } else if let title = entry.downloadedTitle {
      action("delete", "Delete Download", "trash", role: .destructive) { center.delete(title) }
    }
    let card = entry.isEpisode ? stillCard : coverCard
    let standard = MediaCardContextMenus.entries(for: card,
                                                 surface: .shelf,
                                                 menu: cardMenu,
                                                 pushRoute: { mediaNavigation?($0) },
                                                 openURL: { openURL($0) },
                                                 marksEpisodes: true)
      // «Повторить загрузку» above is this row's Download.
      .compactMap { entry -> MediaCardContextEntry? in
        guard activity?.needsRetry == true else { return entry }
        switch entry {
        case .action(let action):
          return action.id == "download" ? nil : entry
        case .quickRow(let id, let actions):
          let kept = actions.filter { $0.id != "download" }
          return kept.isEmpty ? nil : .quickRow(id: id, actions: kept)
        default:
          return entry
        }
      }
    if !standard.isEmpty {
      entries.append(.divider(id: "download-card-divider"))
      entries.append(contentsOf: standard)
    }
    return entries
  }
}

/// A download in flight's line: how far, how big, how long left.
private struct DownloadActivityStatus: View {
  let activity: DownloadActivity

  var body: some View {
    Text(verbatim: downloadStatusText(activity, includeDetail: false))
      .font(.caption)
      .foregroundStyle(.secondary)
      .monospacedDigit()
      .lineLimit(1)
  }
}

/// «Загрузки продолжатся после отключения режима энергосбережения»: while the system
/// holds running downloads back (`DownloadsCenter.heldBack`), the reason and that they
/// continue on their own, as Яндекс Музыка says it (Sasha 2026-12-07). Nothing otherwise.
struct DownloadsHeldBackNote: View {
  @ObservedObject var center: DownloadsCenter

  var body: some View {
    if let reason = center.heldBack {
      VStack(spacing: 2) {
        Text(reason.message)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
        if case .watching = reason {
          Button { center.continueWhileWatching() } label: {
            Text("Downloads_Continue_Now")
#if os(iOS) || os(visionOS)
              .frame(minHeight: 44)
              .contentShape(Rectangle())
#endif
          }
          .buttonStyle(.borderless)
        }
      }
      .font(.footnote)
      .frame(maxWidth: .infinity)
      .padding(.vertical, 6)
      .transition(.opacity)
    }
  }
}

// MARK: - Rows

/// Row title: episode marker inside a series section, else the title itself.
private func downloadHeadline(_ meta: DownloadMeta) -> String {
  meta.episodeLabel ?? meta.localizedTitle
}

private func downloadDetail(_ meta: DownloadMeta, includeSeriesTitle: Bool = false) -> String? {
  var parts: [String] = []
  if includeSeriesTitle, meta.episode != nil { parts.append(meta.localizedTitle) }
  if let quality = meta.quality, !quality.isEmpty { parts.append(quality) }
  if meta.showsMissingSkipTimings {
    parts.append("No skip timings".localized)
  }
  return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

/// A download's poster: the worker's route for the title in the cover language, as on every
/// other page; the file stored with the download only without a worker. The stored one is
/// the Kinopoisk one-sheet picked at download time, English for a title that was new then.
func downloadPosterURL(_ meta: DownloadMeta) -> String? {
  CoverArtwork.workerPosterURL(kinopubID: meta.id)
    ?? [meta.posterUrl, meta.imageUrl].compactMap { $0 }.first { !$0.isEmpty }
}

/// Artwork beside a download row, at the row's own type size.
private struct DownloadArtwork: View {
  let url: String
  @ScaledMetric(relativeTo: .body) private var height: CGFloat = 54

  var body: some View {
    ArtworkImage(url: URL(string: url)) { phase in
      if let image = phase.image {
        image.resizable().aspectRatio(contentMode: .fill)
      } else {
        Color.secondary.opacity(0.15)
      }
    }
    .frame(width: height * 2 / 3, height: height)
    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    .accessibilityHidden(true)
  }
}

/// One download in flight: title, what it is and how far, and the ring that pauses it —
/// the TV app's Activity row. Used by the Downloads list and the Mac's Activity window.
struct DownloadActivityRow: View {
  let activity: DownloadActivity
  @ObservedObject var center: DownloadsCenter
  var showsArtwork = false

  var body: some View {
    HStack(spacing: 12) {
      if showsArtwork { DownloadArtwork(url: downloadPosterURL(activity.meta) ?? "") }
      VStack(alignment: .leading, spacing: 2) {
        Text(downloadHeadline(activity.meta))
          .lineLimit(1)
        Text(status)
          .font(.callout)
          .foregroundStyle(.secondary)
          .monospacedDigit()
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      DownloadActivityControl(activity: activity, center: center)
    }
    .accessibilityElement(children: .combine)
  }

  private var status: String { downloadStatusText(activity, includeDetail: true) }
}

/// The ring with pause / continue in it, or Retry for an interrupted download.
struct DownloadActivityControl: View {
  let activity: DownloadActivity
  @ObservedObject var center: DownloadsCenter
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = 26

  var body: some View {
    Button {
      if activity.isActive { center.pause(activity) } else { center.resume(activity) }
    } label: {
      ZStack {
        CircularProgressRing(progress: activity.needsRetry ? 0 : activity.progress,
                             lineWidth: 2, color: .accentColor, track: .secondary.opacity(0.3))
        Image(systemName: glyph)
          .font(.system(size: size * 0.38, weight: .bold))
          .foregroundStyle(.secondary)
      }
      .frame(width: size, height: size)
      .contentShape(Circle())
    }
    .buttonStyle(.borderless)
    .accessibilityLabel(Text(LocalizedStringKey(accessibilityTitle)))
    .help(Text(LocalizedStringKey(accessibilityTitle)))
    // Nothing to press yet, and the row says it in words.
    .accessibilityHidden(activity.phase == .preparing)
  }

  private var glyph: String {
    switch activity.phase {
    case .downloading, .retrying: "pause.fill"
    case .paused, .queued: "arrow.down"
    case .interrupted, .failed: "arrow.clockwise"
    case .preparing: "ellipsis"
    }
  }

  private var accessibilityTitle: String {
    switch activity.phase {
    case .downloading, .retrying: "Pause Download"
    case .paused, .queued: "Resume Download"
    case .interrupted, .failed: "Retry Download"
    case .preparing: "Downloads_Preparing"
    }
  }
}

/// A row's context menu: the same actions as the ring, plus cancel.
struct DownloadActivityMenuItems: View {
  let activity: DownloadActivity
  @ObservedObject var center: DownloadsCenter

  var body: some View {
    if activity.isActive {
      Button { center.pause(activity) } label: { Label("Pause Download", systemImage: "pause") }
    } else if activity.needsRetry {
      Button { center.retry(activity) } label: { Label("Retry Download", systemImage: "arrow.clockwise") }
    } else if activity.phase != .preparing {
      Button { center.resume(activity) } label: { Label("Resume Download", systemImage: "arrow.down") }
    }
    Button(role: .destructive) { center.cancel(activity) } label: {
      Label("Cancel Download", systemImage: "xmark")
    }
    .systemDestructiveTint()
  }
}

/// Pause / resume everything and Simultaneous Downloads — the Activity window's footer,
/// as a menu where a page has a toolbar.
struct DownloadsControlsMenu: View {
  @ObservedObject var center: DownloadsCenter

  var body: some View {
    Menu {
      if center.isAnyActive {
        Button { center.pauseAll() } label: { Label("Pause Downloads", systemImage: "pause") }
      } else {
        Button { center.resumeAll() } label: { Label("Resume Downloads", systemImage: "arrow.down") }
      }
      Toggle("Simultaneous Downloads", isOn: $center.simultaneous)
    } label: {
      Label("Download Options", systemImage: "ellipsis")
    }
  }
}


/// A download in flight in words: «Раскопки · 1080p · 42 % · 1,2 ГБ из 3 ГБ · 5 мин осталось».
/// `includeDetail` keeps the series title, episode marker and quality in front.
func downloadStatusText(_ activity: DownloadActivity, includeDetail: Bool) -> String {
    var parts: [String] = []
    // In-flight list is flat — keep the series title next to S/E · quality.
    if includeDetail, let detail = downloadDetail(activity.meta, includeSeriesTitle: true) { parts.append(detail) }
    switch activity.phase {
    case .downloading:
      parts.append(activity.progress.formatted(.percent.precision(.fractionLength(0))))
      if activity.totalBytes > 0 {
        parts.append(String(format: "%@ of %@".localized,
                            ByteCountFormatter.string(fromByteCount: activity.bytesWritten, countStyle: .file),
                            ByteCountFormatter.string(fromByteCount: activity.totalBytes, countStyle: .file)))
      }
      if let remaining = activity.remaining, remaining.isFinite, remaining > 0 {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.allowedUnits = remaining >= 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.maximumUnitCount = 2
        if let text = formatter.string(from: remaining) {
          parts.append(String(format: "%@ left".localized, text))
        }
      }
    case .paused:
      parts.append(String(format: "Paused · %@".localized,
                          activity.progress.formatted(.percent.precision(.fractionLength(0)))))
    case .queued:
      parts.append("Waiting".localized)
    case .retrying:
      parts.append("Server is busy, retrying soon".localized)
    case .interrupted:
      parts.append("Interrupted".localized)
    case .preparing:
      parts.append("Downloads_Preparing".localized)
    case .failed:
      parts.append((activity.failure ?? .other).message)
    }
    return parts.joined(separator: " · ")
  }


/// The grid's page margin on a row of the flat list, so «Загружено» keeps its edges
/// grouped or not (Sasha, 2026-12-13: «сделай отступы просто такие же как у грида»):
/// the Mac's scene padding, as `MediaCardsListView` has there; elsewhere the shelf
/// inset for the list's width. Given as the row's own insets, not padding inside a row
/// with none, so the list keeps its cell: the separator starts at the text and ends on
/// the margin, and moves with the row on a swipe, as Mail's does (Sasha, 2026-12-13:
/// «в ячейках по умолчанию… отодвигается полоска… а тут кастом наворотил»).
private struct DownloadsListMargin: ViewModifier {
  /// The list's frame in the window.
  let list: CGRect
  /// Mac: how far in from the list's sides the table lays its cells, which no row inset
  /// or content margin takes away; the row's inset is the scene padding less that.
  let cellInset: EdgeInsets
  /// Where a row that measures writes it. The note and the tips, often empty, only read.
  var measured: Binding<EdgeInsets>? = nil
  @Environment(\.dynamicTypeSize) private var typeSize
#if os(macOS)
  /// The window's scene padding, read off a probe: the system's margin, not a number of ours.
  @State private var scenePadding: CGFloat = 0
#endif

  func body(content: Content) -> some View {
#if os(macOS)
    let leading = max(0, scenePadding - cellInset.leading)
    let trailing = max(0, scenePadding - cellInset.trailing)
    content
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { row in
        // The row lies the table's own inset plus ours in from the list's sides.
        guard let measured, list.width > 0 else { return }
        let inset = EdgeInsets(top: 0, leading: max(0, (row.minX - list.minX - leading).rounded()),
                               bottom: 0, trailing: max(0, (list.maxX - row.maxX - trailing).rounded()))
        if inset != measured.wrappedValue { measured.wrappedValue = inset }
      }
      .background {
        Color.clear.frame(width: 0, height: 0)
          .scenePadding(.horizontal)
          .onGeometryChange(for: CGFloat.self) { $0.size.width / 2 } action: { scenePadding = $0 }
          .hidden()
      }
      .listRowInsets(.leading, leading)
      .listRowInsets(.trailing, trailing)
#elseif os(tvOS)
    content
#else
    content
      .listRowInsets(.horizontal, ShelfMetrics.posters(width: list.width, typeSize: typeSize).inset)
#endif
  }
}

/// Mac: the row under the pointer lit as a list cell — the light edge to edge in the row,
/// the separators on both its sides gone (Sasha, 2026-12-09: a separator crossing the lit
/// row read as unfinished). Elsewhere the list as it is.
private struct DownloadRowHoverChrome: ViewModifier {
  let id: String
  let previousID: String?
  let nextID: String?
  @Binding var hovered: String?

  func body(content: Content) -> some View {
#if os(macOS)
    let lit = hovered == id
    content
      .onHover { inside in
        if inside { hovered = id } else if hovered == id { hovered = nil }
      }
      .listRowSeparator(lit || (nextID != nil && hovered == nextID) ? .hidden : .automatic, edges: .bottom)
      .listRowSeparator(lit || previousID == nil || hovered == previousID ? .hidden : .automatic, edges: .top)
#else
    content
#endif
  }
}
