//
//  TVChannelsView.swift
//  Piratic
//

import FeatureLiveTVCore

#if os(tvOS)
import SwiftUI
import UIKit
import PiraticUI
import PiraticMedia
import KinoPubBackend

/// The TV tab: kino.pub's live channels as a grid, each with what it has on air now
/// (`EPGService`), as the Mac's grid shows them. Select plays the channel's stream in the
/// app's one player, in live mode (`Route.livePlayer`).
///
/// A channel is a drawn tile in the 16:9 still cell — the same section every genre grid
/// is — with its logo letterboxed onto it (`TVPageTile.logoURL`) and the programme's picture
/// over the logo; the programme and the channel are named under it. Rows by schedule are a
/// later stage (Asana › TV).
struct TVChannelsView: View {
  @Environment(NavigationState.self) private var navigationState
  @Environment(ErrorHandler.self) private var errorHandler
  @EnvironmentObject private var authState: AuthState
  @StateObject private var model: TVChannelsModel
  /// The viewer's own sources: added here (the empty page's button, «+» in the tab bar) or
  /// on another device, arriving through the iCloud Keychain.
  @State private var sources = TVSourceStore.shared
  /// The kind of source whose add sheet is open.
  @State private var adding: TVSource.Kind?
  @AppStorage(TVChannelSort.storageKey) private var sort = TVChannelSort.standard
  @AppStorage(TVNavigationStyle.storageKey) private var tvNavigationStyleRaw = TVNavigationStyle.tabBar.rawValue
  /// Read when the page appears and when the order changes: a play from this page is
  /// counted once the player opens, and the grid must not reshuffle under the viewer.
  @State private var history = TVChannelHistory.ledger()

  init(model: @autoclosure @escaping () -> TVChannelsModel) {
    _model = StateObject(wrappedValue: model())
  }

  private var hasKinoPub: Bool { authState.userState == .authorized }

  var body: some View {
    RouteStack(tab: .tv) {
      // Once a minute, so a programme that ended gives way to the next under its channel.
      TimelineView(.everyMinute) { timeline in
        page(at: timeline.date)
      }
      // Under the tab bar, as every tab's page is (`MainView.page`); below the sidebar's
      // collapsed button, which only the safe area counts in.
      .ignoresSafeArea(edges: hasSidebar ? [.horizontal, .bottom] : .all)
      // `load` reuses a fresh `/v1/tv` answer (≤1 h); Retry still calls `fetch`.
      .task(id: hasKinoPub) { if hasKinoPub { await model.load() } }
      .task { await sources.refresh() }
      .onAppear { history = TVChannelHistory.ledger() }
      .onChange(of: sort) { history = TVChannelHistory.ledger() }
      // Full screen, as the sign-in is: the system sheet is a small platter that cut the
      // form's title and its focused rows (Sasha 2026-12-17).
      .tvFullScreenForm(item: $adding) { TVSourceSheet(kind: $0) }
      // The page's buttons in the top bar, as the Mac's toolbar has them (Sasha 2026-12-17):
      // the order left of the tabs, add right of them (Sasha 2026-12-25). Order only once
      // there are channels to order. The sidebar has no such bar: there they lead the page.
      .background {
        if !hasSidebar {
          ZStack {
            TVTabBarAccessory(edge: .leading, items: isEmptyPage ? [] : [sortItem])
            TVTabBarAccessory(edge: .trailing, items: [addItem])
          }
          .frame(width: 0, height: 0)
        }
      }
    }
  }

  private var hasSidebar: Bool { TVNavigationStyle(rawValue: tvNavigationStyleRaw) == .sidebar }

  private static let sortID = "piratic.tv.sort"
  private static let addID = "piratic.tv.add"

  /// The same two buttons over the channels, where the sidebar takes the tab bar's place.
  /// The empty page has none: its own button adds.
  private var controls: [TVPageSection] {
    guard hasSidebar, !isEmptyPage else { return [] }
    let current = sort
    return [.chips(id: "piratic.tv.controls", title: nil, chips: [
      TVPageChip(id: Self.sortID, title: "Sort_By".localized, systemImage: "arrow.up.arrow.down",
                 menu: .init(nodes: [.section(title: "Sort_By".localized, children: TVChannelSort.allCases.map {
                   .option(.init(id: $0.rawValue, title: $0.title(hasKinoPub: hasKinoPub)), isSelected: $0 == current)
                 })]),
                 showsTitle: false),
      TVPageChip(id: Self.addID, title: "TVSource_AddMenu".localized, systemImage: "plus",
                 menu: .init(nodes: [.section(title: "TVSource_AddMenu".localized, children: TVSource.Kind.allCases.map {
                   .option(.init(id: $0.rawValue, title: $0.title, systemImage: $0.systemImage), isSelected: false)
                 })]),
                 showsTitle: false)
    ])]
  }

  private var isEmptyPage: Bool { !hasKinoPub && sources.channelSources.isEmpty }

  private var sortItem: TVTabBarAccessory.Item {
    let current = sort
    return .init(id: Self.sortID, systemImage: "arrow.up.arrow.down",
                 accessibilityLabel: "Sort_By".localized, menuSignature: "\(current.rawValue)-\(hasKinoPub)") {
      UIMenu(title: "Sort_By".localized, options: .singleSelection, children: TVChannelSort.allCases.map { option in
        UIAction(title: option.title(hasKinoPub: hasKinoPub), state: option == current ? .on : .off) { _ in
          UserDefaults.standard.set(option.rawValue, forKey: TVChannelSort.storageKey)
        }
      })
    }
  }

  private var addItem: TVTabBarAccessory.Item {
    .init(id: Self.addID, systemImage: "plus",
          accessibilityLabel: "TVSource_AddMenu".localized, menuSignature: "") {
      UIMenu(title: "TVSource_AddMenu".localized, children: TVSource.Kind.allCases.map { kind in
        UIAction(title: kind.title, image: UIImage(systemName: kind.systemImage)) { _ in
          adding = kind
        }
      })
    }
  }

  private func page(at date: Date) -> some View {
    TVPage(
      sections: controls + sections(at: date),
      status: status,
      accessibilityID: "piratic.page.tv",
      onSelect: { _, item in
        guard case .tile(let tile) = item, let id = Int(tile.id) else { return }
        if let channel = model.channel(id: id), hasKinoPub, !channel.stream.isEmpty {
          navigationState.push(.livePlayer(channel, token: UUID()))
          return
        }
        guard let channel = ownChannel(id: id) else { return }
        Task {
          do {
            let playable = try await sources.playable(channel)
            navigationState.push(.livePlayer(playable, token: UUID()))
          } catch {
            errorHandler.setError(error)
          }
        }
      },
      // The empty page's button is a pull-down of the kinds of source (the bar's «+» is
      // out of the remote's reach there: Right from «ТВ» selects Settings).
      onChipOption: { chip, option in
        if chip == Self.sortID {
          if let picked = TVChannelSort(rawValue: option) { sort = picked }
          return
        }
        guard chip == TVPageStatus.actionChipID || chip == Self.addID,
              let kind = TVSource.Kind(rawValue: option) else { return }
        adding = kind
      },
      onRetry: { Task { await model.fetch() } },
      prefersFirstPosterFocus: true,
      // Stable across the minute TimelineView tick (EPG subtitles change; the list does not),
      // so focus memory survives the player pop.
      contentID: contentID
    )
  }

  private var contentID: String {
    let kinoPub = hasKinoPub ? model.channels.map { String($0.id) } : []
    let own = sources.channelSources.flatMap { sources.channels[$0.id] ?? [] }.map { String($0.id) }
    return ([sort.rawValue] + kinoPub + own).joined(separator: ",")
  }

  private func ownChannel(id: Int) -> TVChannel? {
    guard id < 0 else { return nil }
    for source in sources.channelSources {
      if let found = sources.channels[source.id]?.first(where: { $0.id == id }) { return found }
    }
    return nil
  }

  /// Each own source as a titled grid under kino.pub's.
  private func ownSections(at date: Date) -> [TVPageSection] {
    sources.channelSources.compactMap { source -> TVPageSection? in
      let list = sort.sorted(sources.channels[source.id] ?? [], history: history)
      guard !list.isEmpty else { return nil }
      return .tiles(id: "source-\(source.id.uuidString)", title: source.name, columns: Self.columns, flow: .grid,
                    tiles: list.map { channel in
                      Self.gridTile(for: channel, onAir: sources.schedules[channel.id]?.live(at: date), at: date)
                    })
    }
  }

  /// Five across — the HIG's 320 pt still, which is the logos' own 240×180 at 1080p.
  static let columns = 5

  private func sections(at date: Date) -> [TVPageSection] {
    let own = ownSections(at: date)
    guard hasKinoPub else { return own }
    let title: String? = own.isEmpty ? nil : "Collection_SourceName".localized
    if model.channels.isEmpty && model.isLoading {
      // The same cells the baked list paints, so a cold load is not a shorter grid.
      return [.placeholder(id: "channels", title: title, kind: .still, columns: Self.columns,
                           flow: .grid, count: TVChannelCatalog.channels.count)] + own
    }
    guard !model.channels.isEmpty else { return own }
    return [.tiles(id: "channels", title: title, columns: Self.columns, flow: .grid,
                   tiles: sort.sorted(model.channels, history: history).map { channel in
                     Self.gridTile(for: channel, onAir: model.nowPlaying(channelID: channel.id, at: date), at: date)
                   })] + own
  }

  /// The logo's plate, or the quiet grey a channel outside the baked list gets.
  private static func plate(for id: Int) -> UIColor {
    guard let hex = TVChannelCatalog.plateHex(for: id) else {
      return UIColor(white: 0.16, alpha: 1)
    }
    return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                   green: CGFloat((hex >> 8) & 0xFF) / 255,
                   blue: CGFloat(hex & 0xFF) / 255,
                   alpha: 1)
  }

  /// The channel's logo, named by what is on air (falling back to the channel's name),
  /// focused and at rest — no channel-name swap.
  static func tile(for channel: TVChannel, onAir: EPGProgram? = nil, at now: Date = Date()) -> TVPageTile {
    var tile = TVPageTile(id: String(channel.id),
                          title: onAir?.displayTitle ?? channel.title,
                          tint: Self.plate(for: channel.id),
                          style: .flat,
                          logo: Self.logo(for: channel))
    tile.broadcast = onAir.map { look(of: $0, at: now) }
    // A Plex or Jellyfin channel has no stream until it is tuned.
    tile.plays = !channel.stream.isEmpty || TVSourceStore.isOwn(channel)
    return tile
  }

  /// The page's tile, as the Mac's: the programme's own picture over the logo where the guide
  /// has one, the programme and the channel under it (Sasha, 2026-12-26).
  static func gridTile(for channel: TVChannel, onAir: EPGProgram?, at now: Date) -> TVPageTile {
    let channelTile = tile(for: channel, onAir: onAir, at: now)
    var tile = onAir == nil ? channelTile : TVPageTile(
      id: channelTile.id, title: channelTile.title, tint: channelTile.tint, style: .flat,
      logo: channelTile.logo, subtitle: channel.title)
    tile.broadcast = channelTile.broadcast
    tile.plays = channelTile.plays
    tile.picture = onAir?.image(alias: "960x540")
    tile.hasTwoLines = true
    return tile
  }

  /// What a programme's tile says over its picture: live, and how far it is.
  static func look(of program: EPGProgram, at now: Date) -> TVUIKitMediaItem.Broadcast {
    .init(liveText: program.isLiveBroadcast && program.start <= now ? "Live Broadcast".localized : nil,
          elapsed: program.elapsed(at: now)?.fraction)
  }

  /// A broadcast's picture, with a badge that says it is live, or when it begins. No bar:
  /// Home does not draw its rows again every minute. `inRow`: one line, as Continue Watching
  /// has it, says all of it. The channel's logo stands until the picture comes, and for good when
  /// it does not: a bare plate with no name under it said nothing.
  static func tile(for broadcast: TVBroadcast, at now: Date, inRow: Bool = false) -> TVPageTile {
    var tile = TVPageTile(id: broadcast.id, title: broadcast.title, tint: Self.plate(for: broadcast.channel.id),
                          style: .flat, logo: Self.logo(for: broadcast.channel), focusedTitle: inRow ? "\(broadcast.title) ∙ \(broadcast.place)" : nil,
                          subtitle: broadcast.place)
    tile.badge = broadcast.startText(at: now)
    tile.broadcast = .init(liveText: look(of: broadcast.program, at: now).liveText)
    tile.plays = broadcast.isOnAir(at: now)
    tile.picture = broadcast.program.image(alias: "960x540")
    return tile
  }

  /// Bundled asset when the catalog has one; otherwise the CDN / payload URL.
  static func logo(for channel: TVChannel) -> TVPageLogo? {
    switch TVChannelCatalog.bundledLogo(for: channel.id) {
    case .full(let name):
      return .bundled(name)
    case .mark(let logo, let focusBackground):
      return .bundledMark(logo: logo, focusBackground: focusBackground)
    case nil:
      return channel.logo.flatMap(URL.init(string:)).map { .remote($0) }
    }
  }

  private var status: TVPageStatus {
    if !hasKinoPub {
      guard !sources.channelSources.isEmpty else {
        return .unavailable(title: "TVSource_Empty_Title", systemImage: "antenna.radiowaves.left.and.right",
                            message: "TVSource_Empty_MessageTV".localized,
                            actionTitle: "TVSource_AddMenu".localized,
                            actionOptions: TVSource.Kind.allCases.map {
                              TVPageStatusOption(id: $0.rawValue, title: $0.title, systemImage: $0.systemImage)
                            })
      }
      return .content
    }
    if sources.channelSources.isEmpty, model.channels.isEmpty, let error = model.loadError {
      return .failed(message: error.userFacingMessage, retryTitle: "Try Again".localized)
    }
    if model.channels.isEmpty && !model.isLoading && sources.channelSources.isEmpty {
      return .message("No channels on air right now".localized)
    }
    return .content
  }
}
#else
import SwiftUI
import PiraticUI
import KinoPubBackend

/// Mac and iPad: the TV page — kino.pub's live channels while kino.pub is connected, then
/// each of the viewer's own sources (an IPTV playlist, a Plex or Jellyfin server's Live
/// TV) as its own section, added from «+» in the bar (Sasha, 2026-12-04). A grid of logos,
/// what is on air under each, a click plays the channel live (`Route.livePlayer`). Same
/// model and logos as the tvOS grid; the cells are plain SwiftUI, sized by the window (an
/// adaptive column of a preferred width, not a column count).
struct TVChannelsView: View {
  @Environment(NavigationState.self) private var navigationState
  @Environment(ErrorHandler.self) private var errorHandler
  @EnvironmentObject private var authState: AuthState
  @StateObject private var model: TVChannelsModel
  @State private var sources = TVSourceStore.shared
  @AppStorage(TVChannelSort.storageKey) private var sort = TVChannelSort.standard
  /// Read when the page appears and when the order changes: a play from this page is
  /// counted once the player opens, and the grid must not reshuffle under the viewer.
  @State private var history = TVChannelHistory.ledger()
  /// The programme whose «О передаче» is open, from a tile's menu.
  @State private var info: ProgrammeInfo?
  /// The kind of source whose add sheet is open.
  @State private var adding: TVSource.Kind?
  /// A source the viewer asked to remove, waiting for the confirmation.
  @State private var removing: TVSource?
  /// A Plex / Jellyfin channel being tuned before the player opens.
  @State private var tuning: Int?

  private struct ProgrammeInfo: Identifiable {
    let channel: TVChannel
    let program: EPGProgram
    let play: (() -> Void)?
    var id: String { "\(channel.id)-\(program.start.timeIntervalSince1970)" }
  }

  init(model: @autoclosure @escaping () -> TVChannelsModel) {
    _model = StateObject(wrappedValue: model())
  }

  private var hasKinoPub: Bool { authState.userState == .authorized }

  /// Nothing connected: the page is its empty state.
  private var isEmptyPage: Bool { !hasKinoPub && sources.channelSources.isEmpty }

  var body: some View {
    RouteStack(tab: .tv) {
      ScrollView {
        TimelineView(.everyMinute) { timeline in
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 20, alignment: .top)],
                    alignment: .leading, spacing: 24) {
            if hasKinoPub {
              Section {
                ForEach(sort.sorted(model.channels, history: history)) { channel in
                  channelCell(channel, at: timeline.date)
                }
              } header: {
                if !sources.channelSources.isEmpty {
                  sectionHeader(title: "Collection_SourceName".localized, error: model.channels.contains { !$0.stream.isEmpty }
                                ? nil : model.loadError?.userFacingMessage)
                }
              }
            }
            ForEach(sources.channelSources) { source in
              sourceSections(source, at: timeline.date)
            }
          }
          .scenePadding()
        }
      }
      .overlay { statusView }
      .sheet(item: $info) { info in
        TVProgrammeInfoSheet(channel: info.channel, program: info.program, play: info.play)
      }
      .sheet(item: $adding) { kind in
        TVSourceSheet(kind: kind)
      }
      .confirmationDialog(String(format: "TVSource_Remove_Title".localized, removing?.name ?? ""),
                          isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                          titleVisibility: .visible) {
        Button("TVSource_Remove".localized, role: .destructive) {
          if let removing { sources.remove(removing.id) }
          removing = nil
        }
      }
      .platformNavigationTitle("TV".localized)
      .toolbar {
        // Page buttons left of the shared gear: the order, then add right beside the gear.
        // Add is there on the empty page too (Sasha 2026-12-06), next to the centre button,
        // and keeps its place when the sort button appears with the first channels.
        if !isEmptyPage {
          ToolbarItem(placement: .primaryAction) {
            Menu {
              Picker("Sort_By".localized, selection: $sort) {
                ForEach(TVChannelSort.allCases) { Text($0.title(hasKinoPub: hasKinoPub)).tag($0) }
              }
              .pickerStyle(.inline)
            } label: {
              Label("Sort_By".localized, systemImage: "arrow.up.arrow.down")
            }
            .help(Text("Sort_By"))
          }
        }
        ToolbarItem(placement: .primaryAction) {
          addMenu {
            Label("TVSource_AddMenu".localized, systemImage: "plus")
          }
          .help(Text("TVSource_AddMenu"))
        }
      }
      .onAppear { history = TVChannelHistory.ledger() }
      .onChange(of: sort) { history = TVChannelHistory.ledger() }
      .task(id: hasKinoPub) {
        if hasKinoPub { await model.load() }
      }
      .task {
        await sources.refresh()
#if DEBUG
        // `-PIRATICPlayOwnChannel <n>`: the n-th channel of the first own source, live —
        // for checking playback without clicking through the page.
        if let index = Int(UserDefaults.standard.string(forKey: "PIRATICPlayOwnChannel") ?? "") {
          // A playlist added by `-PIRATICAddPlaylist` in this launch is still loading.
          for _ in 0..<60 {
            if let source = sources.channelSources.first, let list = sources.channels[source.id], !list.isEmpty {
              if list.indices.contains(index), let play = playAction(for: list[index]) { play() }
              break
            }
            try? await Task.sleep(for: .milliseconds(500))
          }
        }
#endif
      }
    }
  }

  /// The «+» menu: one row per kind of source.
  private func addMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
    Menu {
      ForEach(TVSource.Kind.allCases) { kind in
        Button {
          adding = kind
        } label: {
          SwiftUI.Label(String(format: "TVSource_AddKind".localized, kind.title), systemImage: kind.systemImage)
        }
      }
    } label: {
      label()
    }
  }

  /// A source's section; a playlist with groups gets one section per group under its name.
  @ViewBuilder
  private func sourceSections(_ source: TVSource, at date: Date) -> some View {
    let list = sort.sorted(sources.channels[source.id] ?? [], history: history)
    let groups = Self.groups(list, origin: sources.origin(of:))
    if groups.count > 1 {
      Section {
      } header: {
        sourceHeader(source, isEmpty: list.isEmpty)
      }
      ForEach(groups, id: \.name) { group in
        Section {
          ForEach(group.channels) { channelCell($0, at: date) }
        } header: {
          Text(group.name)
            .font(TypeScale.cardMeta.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    } else {
      Section {
        ForEach(list) { channelCell($0, at: date) }
      } header: {
        sourceHeader(source, isEmpty: list.isEmpty)
      }
    }
  }

  private struct ChannelGroup {
    let name: String
    let channels: [TVChannel]
  }

  /// `group-title`s in the playlist's own order; channels without one go under the first.
  private static func groups(_ channels: [TVChannel], origin: (TVChannel) -> TVSourceChannel?) -> [ChannelGroup] {
    var order: [String] = []
    var byName: [String: [TVChannel]] = [:]
    for channel in channels {
      let name = origin(channel)?.group ?? ""
      if byName[name] == nil { order.append(name) }
      byName[name, default: []].append(channel)
    }
    guard order.count > 1 else { return [] }
    return order.map { ChannelGroup(name: $0.isEmpty ? "TVSource_Group_Other".localized : $0, channels: byName[$0] ?? []) }
  }

  private func sourceHeader(_ source: TVSource, isEmpty: Bool) -> some View {
    let error = sources.errors[source.id]
    return HStack(alignment: .firstTextBaseline, spacing: 8) {
      sectionHeader(title: source.name, error: isEmpty ? error : nil)
      if sources.loading.contains(source.id) {
        ProgressView().controlSize(.small)
      }
      Menu {
        Button {
          Task { await sources.load(source, force: true) }
        } label: {
          Label("TVSource_Refresh".localized, systemImage: "arrow.clockwise")
        }
        Button(role: .destructive) {
          removing = source
        } label: {
          Label("TVSource_Remove".localized, systemImage: "trash")
        }
        .systemDestructiveTint()
      } label: {
        Label("TVSource_SourceMenu".localized, systemImage: "ellipsis.circle")
          .labelStyle(.iconOnly)
      }
      .menuIndicator(.hidden)
      .fixedSize()
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)
    }
  }

  private func sectionHeader(title: String, error: String?) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: title)
        .font(TypeScale.rowHeader)
        .foregroundStyle(.secondary)
      if let error {
        Text(error)
          .font(TypeScale.cardMeta)
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func onAir(_ channel: TVChannel, at date: Date) -> EPGProgram? {
    TVSourceStore.isOwn(channel) ? sources.schedules[channel.id]?.live(at: date)
      : model.nowPlaying(channelID: channel.id, at: date)
  }

  private func upcoming(_ channel: TVChannel, after date: Date) -> [EPGProgram] {
    guard TVSourceStore.isOwn(channel) else { return model.upcoming(channelID: channel.id, after: date) }
    return Array((sources.schedules[channel.id] ?? []).filter { $0.start > date }.prefix(3))
  }

  /// Plays `channel`: a Plex / Jellyfin channel is tuned first (its stream is the server's
  /// answer to that one play).
  private func playAction(for channel: TVChannel) -> (() -> Void)? {
    if !channel.stream.isEmpty {
      return { navigationState.push(.livePlayer(channel, token: UUID())) }
    }
    guard TVSourceStore.isOwn(channel) else { return nil }
    return {
      guard tuning == nil else { return }
      tuning = channel.id
      Task {
        defer { tuning = nil }
        do {
          let playable = try await sources.playable(channel)
          navigationState.push(.livePlayer(playable, token: UUID()))
        } catch {
          errorHandler.setError(error)
        }
      }
    }
  }

  private func channelCell(_ channel: TVChannel, at date: Date) -> some View {
    let play = playAction(for: channel)
    let program = onAir(channel, at: date)
    return Button {
      play?()
    } label: {
      ChannelTile(channel: channel, onAir: program, now: date, playable: play != nil)
        .overlay {
          if tuning == channel.id {
            ProgressView().controlSize(.regular).tint(.white)
          }
        }
    }
    .railCardInnerControl()
    .buttonStyle(MediaCardButtonStyle())
    .disabled(play == nil)
    // One keyboard stop per channel; its focus wears the hover look.
    .keyboardFocusCard(channel.id, action: play)
    // Right click on the Mac, touch and hold on iPhone/iPad, as the episode
    // cards have (Sasha, 2026-12-02): play, and what comes on next.
    .contextMenu {
      if let play {
        Button(action: play) { Label("Play".localized, systemImage: "play.fill") }
      }
      // What the guide says the programme is, as the system player's Info shows a
      // film's (Sasha, 2026-12-02).
      if let program {
        Button {
          info = ProgrammeInfo(channel: channel, program: program, play: play)
        } label: {
          Label("About the Programme".localized, systemImage: "info.circle")
        }
      }
      let next = upcoming(channel, after: date)
      if !next.isEmpty {
        Section("Up Next".localized) {
          ForEach(next, id: \.start) { program in
            Text(verbatim: program.start.formatted(date: .omitted, time: .shortened)
                 + "  " + program.displayTitle)
          }
        }
      }
    }
  }

  @ViewBuilder
  private var statusView: some View {
    if isEmptyPage {
      // Nothing connected yet: what this page is for, and the way to fill it.
      ContentUnavailableView {
        Label("TVSource_Empty_Title".localized, systemImage: "antenna.radiowaves.left.and.right")
      } description: {
        Text("TVSource_Empty_Message")
      } actions: {
        // The empty pages' glass capsule («Продолжить» on an empty «Загружено»,
        // `UnavailableView`), Sasha 2026-12-04.
#if os(macOS)
        // A Mac `Menu` ignores `.buttonStyle(.glass)` and stays a grey pop-up slab
        // (Sasha 2026-12-05: «кнопка не стеклянная»): the glass surface itself under a
        // borderless menu, as the Mac filter chips do (LibraryFiltersBar).
        addMenu {
          Text("TVSource_AddMenu")
            .padding(.horizontal, 6)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .controlSize(.large)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(.capsule)
        .piraticGlass(in: .capsule, interactive: true)
        .fixedSize()
#else
        addMenu {
          Text("TVSource_AddMenu")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .fixedSize()
#endif
      }
    } else if hasKinoPub && sources.channelSources.isEmpty {
      kinoPubStatus
    }
  }

  @ViewBuilder
  private var kinoPubStatus: some View {
    if let error = model.loadError, !model.channels.contains(where: { !$0.stream.isEmpty }) {
      ContentUnavailableView {
        Label("TV".localized, systemImage: "antenna.radiowaves.left.and.right")
      } description: {
        Text(error.userFacingMessage)
      } actions: {
        Button("Try Again".localized) { Task { await model.fetch() } }
      }
      .background(.background)
    } else if model.channels.isEmpty {
      if model.isLoading {
        ProgressView()
      } else {
        ContentUnavailableView("No channels on air right now".localized,
                               systemImage: "antenna.radiowaves.left.and.right")
      }
    }
  }
}

/// One channel: its logo on its plate at 16:9, the programme on air (or the name) under it.
///
/// The caption always takes two lines, so the grid does not jump when the guide arrives:
/// the programme fades in over the channel's name, which then moves to the second line —
/// held empty until then (Sasha, 2026-12-02). Hover and keyboard focus wear the horizontal
/// cards' look: the plate dims and the glass Play comes up (focus = hover).
struct ChannelTile: View {
  let channel: TVChannel
  let onAir: EPGProgram?
  /// The minute the grid was drawn for: how far into the programme it is.
  let now: Date
  let playable: Bool
  /// The second line, where it says more than the channel's name (Home's broadcasts).
  var detail: String?

  @Environment(\.keyboardCardFocused) private var keyboardCardFocused
  @State private var isHovered = false

  private var isEngaged: Bool { playable && (isHovered || keyboardCardFocused) }

  private static let aspect: CGFloat = 16 / 9

  /// The picture's height on a card this wide, for a rail's arrows (`BlockRail`).
  static func artworkHeight(width: CGFloat) -> CGFloat { width / aspect }

  /// The episode cards' corner (`MediaCardView.artworkShape`).
  private static let shape = RoundedRectangle(cornerRadius: Metrics.cardCornerRadius, style: .continuous)

  var body: some View {
    VStack(spacing: 6) {
      artwork
      // The episode card's caption (Continue Watching, History): centred, its title and
      // the line under it in the same type (Sasha, 2026-12-02).
      ZStack(alignment: .top) {
        // A match is named in up to two lines; the cards beside it keep the same height.
        if detail != nil { caption(title: "\n", line: " ").hidden() }
        caption(title: onAir?.displayTitle ?? channel.title, line: detail ?? channel.title)
      }
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
    }
    .animation(.easeInOut(duration: 0.3), value: onAir?.title)
    .contentShape(Rectangle())
    // Hover = click: the caption plays too, so the pointer over it lights the picture
    // as well (Sasha, 2026-12-02) — the whole card is one hover target.
    .onHover { isHovered = $0 }
    .accessibilityElement(children: .combine)
  }

  private func caption(title: String, line: String) -> some View {
    VStack(spacing: 4) {
      Text(title)
        .font(TypeScale.episodeCardTitle)
        .lineLimit(detail == nil ? 1 : 2)
        .contentTransition(.opacity)
        .help(title)
      Text(line)
        .font(TypeScale.cardMeta)
        .foregroundStyle(Color.Piratic.subtitle)
        .lineLimit(1)
        .opacity(onAir == nil ? 0 : 1)
        .accessibilityHidden(onAir == nil)
    }
  }

  private var artwork: some View {
    Self.shape
      .fill(plate)
      .aspectRatio(Self.aspect, contentMode: .fit)
      .overlay { picture }
      .overlay(alignment: .topLeading) {
        if let onAir, onAir.isLiveBroadcast, onAir.start <= now {
          LiveBadge(spoken: "Live Broadcast".localized).padding(5).transition(.opacity)
        }
      }
      .overlay { CardHoverShade(isEngaged: isEngaged) }
#if os(macOS)
      .overlay(alignment: .bottomLeading) {
        // Hover / focus: how far the programme is, as «Продолжить» shows how far a film is
        // — the bar along the bottom and «Ещё 14 мин» (Sasha, 2026-12-02).
        if isEngaged, let elapsed {
          ZStack(alignment: .bottomLeading) {
            ProgressBar(fraction: elapsed.fraction)
              .frame(maxHeight: .infinity, alignment: .bottom)
            LandscapeTimeBadge(durationSeconds: elapsed.duration, progress: elapsed.fraction,
                               isWatched: false)
              .padding(6)
          }
          .transition(.opacity)
          .allowsHitTesting(false)
        }
      }
      .overlay {
        if isEngaged {
          LandscapePlayChromeView(glyph: .play)
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
            .allowsHitTesting(false)
        }
      }
#endif
      .clipShape(Self.shape)
      // The episode cards' hairline rim, so a white picture keeps its edge on a white
      // page (Sasha, 2026-12-02).
      .piraticGlassRim(in: Self.shape)
      .animation(.easeOut(duration: 0.15), value: isEngaged)
  }

  /// The programme's length and how much of it has gone, when the guide knows it.
  private var elapsed: (duration: Int, fraction: Double)? { onAir?.elapsed(at: now) }

  /// The programme's own picture when the guide has one (Yandex TV), over the logo, which
  /// stays while it loads and if it fails (Sasha, 2026-12-02).
  @ViewBuilder
  private var picture: some View {
    if let url = onAir?.image(alias: "960x540") {
      CachedRemoteImage(url: url, contentMode: .fill) { logo } failure: { logo }
    } else {
      logo
    }
  }

  private var logo: some View { TVChannelLogoPlate.logo(for: channel) }

  private var plate: Color { TVChannelLogoPlate.plate(for: channel) }
}
/// The progress line along a still's bottom edge, drawn as the horizontal cards draw it
/// (`MediaCardView.progressBar`): white on a translucent track, over the picture.
private struct ProgressBar: View {
  let fraction: Double

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.white.opacity(0.35))
        Capsule()
          .fill(Color.white)
          .frame(width: geometry.size.width * min(max(fraction, 0), 1))
      }
    }
    .frame(height: 3)
    .padding(.horizontal, 1)
  }
}

#endif
