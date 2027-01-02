#if os(iOS) || os(visionOS) || os(macOS)
import KinoPubBackend
import PiraticLogging
import PiraticMedia
import PiraticMetadata
import PiraticUI
import SwiftUI

/// What the title page's «…» lists, as plain values: the menu draws from this and never
/// reads the page's model itself.
///
/// A Mac toolbar menu cannot fill a submenu as it opens. SwiftUI builds the whole menu with
/// the toolbar, submenus included, and a change to any one row, a page redraw, or a new label
/// hands AppKit new items for all of it. An open menu blinked each time while the page loaded
/// (Sasha, 2026-12-27; counted with `NSMenu.didAddItemNotification`).
struct TitleMenuState: Equatable {
  /// What Mark as Watched marks: nil hides it (watched).
  enum Mark: Equatable {
    /// The details are not here yet: the row is in its place, grey.
    case waiting
    case film
    /// `seasonCount`: an only season is not said. `wider`: the rows beside the episode's own.
    case episode(season: Int, number: Int, seasonCount: Int, wider: WiderWatchedMarks)
  }

  struct Folder: Equatable, Identifiable {
    let id: Int
    let title: String
    let isOn: Bool
  }

  struct Admin: Equatable {
    let target: TitleImagePickerTarget
    let kinopoisk: Int?
    let trailers: TrailerOptions?
  }

  var canRate = false
  /// A series' rating needs its episodes: the row is in its place, grey, until they come.
  var rateWaits = false
  var ownScore: Int?
  var mark: Mark?
  /// The id behind «Download New Episodes»; nil hides the switch.
  var autoDownloadID: Int?
  var links: [SeasonLinks.Link] = []
  var admin: Admin?
  /// A title Кинопаб lacks has no history, folders or marks: rate, links and the admin's.
  var isExternal = false
  var isSeries = false
  var isWatched = false
  var isBookmarked = false
  var isInHistory = false
  /// Nil hides «Save to Folder…».
  var folders: [Folder]?
  var shareURL: URL?
  var title = ""
}

/// What its rows do. Held by the view, not by `TitleMenuHold`: these capture the page.
struct TitleMenuActions {
  let rate: () -> Void
  let toggleFolder: (Int) -> Void
  let newFolder: () -> Void
  let browseWatchlist: () -> Void
  let admin: (TitleMenuState.Admin) -> TitleImageAdminActions?
}

/// The rows of «…» on every platform with a toolbar.
struct TitleMenuItems: View {
  let state: TitleMenuState
  let model: MediaItemModel
  let actions: TitleMenuActions
  @Environment(\.openURL) private var openURL

  private var noun: EpisodeNoun { model.hero.mediaItem.episodeNoun }

  var body: some View {
    if state.canRate || state.rateWaits {
      Button(action: actions.rate) { RateLabel(score: state.ownScore) }
        .disabled(!state.canRate)
    }
    markItems
    if let id = state.autoDownloadID {
      Toggle(isOn: AutoDownloads.shared.binding(for: id)) {
        Label("Download New Episodes".localized(noun), systemImage: "arrow.down.circle.dotted")
      }
      Divider()
    }
    if !state.links.isEmpty {
      // A submenu, not a section: with every id of the title the list is long (Sasha 2026-12-06).
      Menu {
        ForEach(state.links) { link in
          Button(link.name) { openURL(link.url) }
        }
      } label: {
        Label("Go To", systemImage: "arrow.up.forward")
      }
      Divider()
    }
    // No «Смотреть на Filmix» or «Смотреть через Lampac»: their sources are in «Где смотреть»
    // and «Выберите версию», each by name (Sasha 2026-12-22, 2026-12-23).
    if let admin = state.admin, let adminActions = actions.admin(admin) {
      TitleImageAdminMenuItems(actions: adminActions)
      if !state.isExternal { Divider() }
    }
    if !state.isExternal {
      MediaItemOverflowMenu(isSeries: state.isSeries,
                            isWatched: state.isWatched,
                            isBookmarked: state.isBookmarked,
                            onWatchedToggle: { model.toggleWatched() },
                            onClearFromContinueWatching: { model.clearFromContinueWatching() },
                            onBrowseWatchlist: actions.browseWatchlist,
                            showsRemoveFromHistory: state.isInHistory)
      if let folders = state.folders { bookmarkMenu(folders) }
      // The title's Piratic link (Sasha 2026-12-18: «делиться ссылками на пиратик апп»):
      // the app opens it on this page, a browser shows piratic.app's.
      if let link = state.shareURL {
        Divider()
        ShareLink(item: link, subject: Text(verbatim: state.title)) {
          Label("Menu_Share".localized, systemImage: "square.and.arrow.up")
        }
      }
    }
  }

  /// Mark as Watched: the plain mark, and for a series the episode, the season and the rest,
  /// the way Download is (Sasha, 2026-11-16); words from his menu glossary (2026-12-06): what
  /// it is about is the subtitle, not the title. Rows that would mark the same episodes as
  /// another are left out (`widerWatchedMarks`; Sasha, 2027-01-01), and with none left it is
  /// one plain row.
  @ViewBuilder
  private var markItems: some View {
    switch state.mark {
    case nil:
      EmptyView()
    case .waiting:
      markRow.disabled(true)
      Divider()
    case .film:
      markRow
      Divider()
    case .episode(_, _, _, let wider) where wider.isEmpty:
      markRow
      Divider()
    case .episode(let season, let number, let seasonCount, let wider):
      let episodeLabel = EpisodeText(season: season, number: number, seasonCount: seasonCount, noun: noun)
        .text(for: .contextMenu)
      Menu {
        Button { model.toggleWatched() } label: {
          Label("Menu_ThisEpisode".localized(noun), systemImage: "checkmark")
          Text(verbatim: episodeLabel)
        }
        if wider.season {
          Button {
            guard let primary = model.hero.mediaItem.primaryEpisode else { return }
            model.toggleWatched(season: primary.0)
          } label: {
            Label(String(format: "Menu_WholeSeason".localized, season), systemImage: "checkmark.circle")
          }
        }
        if wider.upToHere {
          Button {
            guard let primary = model.hero.mediaItem.primaryEpisode else { return }
            model.markWatched(upTo: primary.1, in: primary.0)
          } label: {
            Label("Menu_UpToHere".localized(noun), systemImage: "checkmark.circle")
            Text(verbatim: episodeLabel)
          }
        }
        if wider.series {
          Button { model.markAllEpisodesWatched() } label: {
            Label("Menu_EntireShow", systemImage: "checkmark.circle.fill")
          }
        }
      } label: {
        markLabel
      }
      Divider()
    }
  }

  private var markRow: some View {
    Button { model.toggleWatched() } label: { markLabel }
  }

  private var markLabel: some View {
    Label("MediaAction_MarkWatchedMenu", systemImage: "checkmark.circle")
  }

  /// «Сохранить в папку…»: the folders the hero's Bookmarks no longer opens on a press (it
  /// adds to «Закладки» at once), checkmarked, then «Новая папка».
  private func bookmarkMenu(_ folders: [TitleMenuState.Folder]) -> some View {
    Menu {
      BookmarkFolderMenuRows(
        folders: folders.map { folder in
          BookmarkFolderMenu.folder(id: folder.id, title: folder.title, isOn: folder.isOn) {
            actions.toggleFolder(folder.id)
          }
        },
        footer: [BookmarkFolderMenu.newFolder(title: "New Folder".localized, create: actions.newFolder)],
        emptyText: "No bookmark folders yet".localized)
    } label: {
      Label("Save to Folder…", systemImage: BookmarkFolderMenu.saveGlyph)
    }
  }
}

#if os(macOS)
/// Keeps «…» still while a menu is open: what changed meanwhile goes in once it closes. What
/// was known by then goes in as it opens, whatever the wait: on a page just opened it held
/// Share alone (Sasha, 2027-01-01).
@MainActor
@Observable
final class TitleMenuHold {
  private(set) var state = TitleMenuState()

  @ObservationIgnored private var latest = TitleMenuState()
  @ObservationIgnored private var isMenuOpen = false
  @ObservationIgnored private var hasSettled = false
  @ObservationIgnored private var pending: Task<Void, Never>?

  /// The first values stand at once. The rest wait for the page to load: AppKit builds the
  /// items with the window's toolbar, and a full menu was ~half of the longest stall of every
  /// open (`-PIRATICPerfWalk`, 2026-12-09). Then changes that come together go in together.
  func update(_ state: TitleMenuState) {
    guard state != latest else { return }
    latest = state
    schedule()
  }

  func menuTracking(_ isOpen: Bool) {
    isMenuOpen = isOpen
    guard isOpen else { return schedule() }
    pending?.cancel()
    if state != latest { state = latest }
  }

  private func schedule() {
    pending?.cancel()
    pending = Task { [weak self] in
      try? await Task.sleep(for: self?.hasSettled == true ? .milliseconds(200) : .milliseconds(1500))
      guard !Task.isCancelled, let self, !self.isMenuOpen else { return }
      self.hasSettled = true
      if self.state != self.latest { self.state = self.latest }
    }
  }

  func start(_ state: TitleMenuState) {
    guard !hasSettled, self.state == TitleMenuState() else { return update(state) }
    latest = state
    // The watched marks and Remove from Recently Watched are there from the start.
    var first = state
    first.links = []
    first.admin = nil
    first.folders = nil
    self.state = first
    schedule()
  }
}

/// The title page's toolbar items, apart from the page: equal by the model, so a redraw of
/// the page never reaches them.
struct MacTitleToolbarItems: View, Equatable {
  let model: MediaItemModel
  let hold: TitleMenuHold
  let actions: TitleMenuActions

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.model === rhs.model && lhs.hold === rhs.hold
  }

  var body: some View {
    let _ = PerfCounters.bump("page.toolbar")
    Color.clear
      .accessibilityHidden(true)
      .toolbar {
        // At the trailing edge, as the TV app's title page has its actions, not beside
        // Back where the split view puts a primary action.
        ToolbarSpacer(.flexible)
        // One glass group, the way Notes pairs Share with its «…»: the bell and More, as the
        // iPhone's bar has them; Bookmarks are in the hero's row on both (Sasha, 2026-11-23).
        ToolbarItemGroup(placement: .primaryAction) {
          TitleBellButton(model: model)
          Menu {
            HeldItems(hold: hold, model: model, actions: actions)
          } label: {
            // A film has no bell beside it, so this «…» stands alone in its glass and stayed
            // black over the dark page (Sasha, 2026-12-10).
            LoneMenuLabel(phase: model.heroPhase) {
              Label("More", systemImage: "ellipsis")
            }
          }
          .menuIndicator(.hidden)
          .help("More")
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
        hold.menuTracking(true)
      }
      .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
        hold.menuTracking(false)
      }
  }

  private struct HeldItems: View {
    let hold: TitleMenuHold
    let model: MediaItemModel
    let actions: TitleMenuActions

    var body: some View {
      TitleMenuItems(state: hold.state, model: model, actions: actions)
    }
  }
}
#endif

/// The bell, for a series that can be followed — not while labelled Follow leads the hero's
/// row (nothing left to play), where it would be said twice. From the first frame: the
/// listing names the type, and the library knows whether it is followed (Sasha, 2026-12-01).
struct TitleBellButton: View {
  let model: MediaItemModel

  static func isShown(_ model: MediaItemModel) -> Bool {
    let item = model.hero.mediaItem
    return item.isEpisodic
      && !MediaItemHeroView.promotesFollow(mediaItem: item,
                                           awaitedEpisodeAirDate: model.awaitedEpisodeAirDate,
                                           canFollow: true)
  }

  var body: some View {
#if os(macOS)
    if Self.isShown(model) {
      button.help(MediaActionCopy.followTitle(isFollowing: model.hero.isInWatchlist))
    }
#else
    button
#endif
  }

  private var button: some View {
    Button {
      model.toggleWatchlist()
    } label: {
      Label(MediaActionCopy.followTitle(isFollowing: model.hero.isInWatchlist),
            systemImage: model.hero.isInWatchlist ? "bell.fill" : "bell")
    }
    .accessibilityIdentifier("piratic.title.bell")
  }
}
#endif
