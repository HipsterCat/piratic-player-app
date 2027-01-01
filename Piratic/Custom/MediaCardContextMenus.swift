//
//  MediaCardContextMenus.swift
//  Piratic
//

import Foundation
import SwiftUI
#if os(macOS)
import AppKit
import Synchronization
#elseif canImport(UIKit)
import UIKit
#endif
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// Single source of card context-menu items (ids, titles, icons, grouping).
/// Call sites pass handlers / folder state — missing pieces omit those rows.
@MainActor
enum MediaCardContextMenus {

  /// The "Add to Bookmarks" submenu — what the Home hero's Bookmark button opens.
  static let bookmarksMenuID = "bookmarks"
  /// Watched submenu — same shape as the detail page's «…» Mark as Watched menu.
  static let watchedMenuID = "watched"
  /// «Убрать просмотр»: the mark undone, in menus and in its toast.
  static let unwatchedGlyph = "arrow.uturn.backward"

  struct BookmarkFolderOption: Identifiable {
    let id: Int
    let title: String
    let isContaining: Bool
  }

  /// Series CW / watching card: Mark Episode · Season · Unwatched in Season · All.
  struct WatchedSubmenu {
    let season: Int
    let episode: Int
    let seasonCount: Int?
    let onMarkEpisode: () -> Void
    let onMarkSeason: () -> Void
    let onMarkUnwatchedInSeason: () -> Void
    let onMarkAllEpisodes: () -> Void
  }

  /// What a press on the card itself does, where the menu leaves that row out: it is for what
  /// a press does not do (Sasha, 2026-12-27). Apple TV and the Mac; nil keeps every row.
  enum CardPress { case play, openTitle }

  static func press(of card: MediaCard, surface: MediaCardContextSurface) -> CardPress? {
#if os(tvOS) || os(macOS)
    // A banner has buttons of its own; a trailer's card plays the trailer, not the title; a
    // joined show in History opens out into its episodes.
    guard surface != .banner, card.trailer == nil, card.playGroup == nil else { return nil }
    return surface == .episodeRail || card.opensPlayerOnSelect ? .play : .openTitle
#else
    return nil
#endif
  }

  /// A film's row and an episode's have the bare checkmark; on Apple TV a series' does too
  /// (Sasha, 2026-12-27).
  private static var watchedMenuGlyph: String {
#if os(tvOS)
    "checkmark"
#else
    "checkmark.circle"
#endif
  }

#if os(tvOS)
  /// «Продолжить» on Apple TV: one list without dividers, most likely first (Sasha,
  /// 2026-12-27). No folders: the title page's Bookmarks button and «…» have them.
  /// The admin's rows stay at the end.
  private static func continueWatchingOrder(_ entries: [MediaCardContextEntry]) -> [MediaCardContextEntry] {
    let order = [["go-to-title"], [watchedMenuID, "toggle-watched"], ["hide"], ["toggle-watchlist"],
                 [MediaCardContextEntry.quickBookmarkID]]
    let leading = order.compactMap { ids in entries.first { ids.contains($0.id) } }
    let taken = Set(order.joined() + [bookmarksMenuID])
    return leading + entries.filter { !taken.contains($0.id) }
  }
#endif

  /// Full Home / Library / banner menu driven by optional handlers.
  static func entries(
    for card: MediaCard,
    surface: MediaCardContextSurface = .shelf,
    bookmarkFolders: [BookmarkFolderOption] = [],
    onPlay: (() -> Void)? = nil,
    onDownload: (() -> Void)? = nil,
    /// The quick row's «Найти» where there is no «Скачать» (a TMDB title): «Где смотреть».
    onFindWhereToWatch: (() -> Void)? = nil,
    /// The quick row's «Трейлер» (a film, or a series with no Follow).
    onPlayTrailer: (() -> Void)? = nil,
    onGoToTitle: (() -> Void)? = nil,
    /// macOS only at call sites: an explicit standalone title window, never URL routing.
    onOpenInNewWindow: (() -> Void)? = nil,
    onToggleWatchlist: (() -> Void)? = nil,
    onToggleBookmarkFolder: ((Int) -> Void)? = nil,
    onCreateBookmarkFolder: (() -> Void)? = nil,
    /// Shown only while some folder holds the title: says plainly how to take it out.
    onRemoveFromBookmarks: (() -> Void)? = nil,
    /// Safari's one press: «Add to Bookmarks» into «Закладки», or «Remove from Bookmarks»
    /// out of every folder (`BookmarkQuickAdd`). With it the folder submenu reads «Save
    /// to Folder…», and it replaces `onRemoveFromBookmarks`.
    onQuickToggleBookmark: (() -> Void)? = nil,
    /// Whether any folder holds the title, from membership itself: the folder options can
    /// lag a folder just made. Nil reads it from `bookmarkFolders`.
    isBookmarked: Bool? = nil,
    onToggleWatched: (() -> Void)? = nil,
    /// The watched mark when the card's own flag doesn't carry it (a TMDB title marked on
    /// the device). Nil reads `card.isWatched`.
    isMarkedWatched: Bool? = nil,
    /// The page «Поделиться» hands out (Кинопаб's, TMDB's for a TMDB title).
    shareURL: URL? = nil,
    /// When set (and the card is not already watched), Watched is a submenu like «…».
    watchedSubmenu: WatchedSubmenu? = nil,
    onHide: (() -> Void)? = nil,
    /// Admin only: the Change Images sheet for this title.
    onChangeImages: (() -> Void)? = nil,
    onOpenImageURL: ((URL) -> Void)? = nil,
    /// DEBUG menu rows — when empty, falls back to the card's painted artwork URL.
    debugImageURLs: [URL] = [],
    /// Whether the picture URL rows show (`imageURLRowsEnabled` by default).
    showsImageURLs: Bool = MediaCardContextMenus.imageURLRowsEnabled
  ) -> [MediaCardContextEntry] {
    // One order in every card menu, a divider between groups, an empty group skipped
    // (docs/product/media-actions.md, «Card menu»): play · keep and mark · go and share ·
    // take out of a list · admin.
    var groups: [[MediaCardContextEntry]] = []
    var entries: [MediaCardContextEntry] = []
    func endGroup() {
      if !entries.isEmpty { groups.append(entries) }
      entries = []
    }

    // MARK: Quick row
    // iPhone/iPad: Скачать · Сохранить · Трейлер, or without Кинопаб Найти · Сохранить ·
    // Трейлер, as the row of small buttons on top, Apple Podcasts' Download · Save · Share
    // (Sasha, 2026-12-06 and 2026-12-18; a bookmarked title's Save is a filled «Убрать»,
    // 2026-12-24; no Info: a press on the card already opens the
    // page). One short word each; the rows below don't repeat them. A series' Follow is a
    // plain row below: «Подписаться» does not fit a third of the menu's width, the system
    // broke it as «Подпи-саться» (2026-12-23).
    let quick = quickRow(for: card, surface: surface, onDownload: onDownload,
                         onFindWhereToWatch: onFindWhereToWatch, onPlayTrailer: onPlayTrailer,
                         onQuickToggleBookmark: onQuickToggleBookmark,
                         isBookmarked: isBookmarked ?? bookmarkFolders.contains(where: \.isContaining))
    let inQuickRow = Set(quick.map(\.id))
    if quick.count >= 2 {
      entries.append(.quickRow(id: MediaCardContextEntry.quickRowID, actions: quick))
      endGroup()
    }
    let onDownload = quick.count >= 2 && inQuickRow.contains("download") ? nil : onDownload
    let onQuickToggleBookmark = quick.count >= 2 && inQuickRow.contains(MediaCardContextEntry.quickBookmarkID)
      ? nil : onQuickToggleBookmark
    // The bookmark folders submenu keeps its «Save to Folder…» name beside the row's Save.
    let savesInQuickRow = quick.count >= 2 && inQuickRow.contains(MediaCardContextEntry.quickBookmarkID)

    let press = Self.press(of: card, surface: surface)

    // MARK: Playback
    if let onPlay, press != .play {
      entries.append(.action(MediaCardContextAction(
        id: "play",
        title: "Play".localized,
        systemImage: "play.fill",
        handler: onPlay
      )))
    }
    endGroup()

    // MARK: Keep and mark
    // Download · Bookmarks · Follow in the quick row's order, then the watched mark.
    if let onDownload {
      entries.append(.action(MediaCardContextAction(
        id: "download",
        title: "Download".localized,
        systemImage: "arrow.down",
        handler: onDownload
      )))
    }
    // Episode rail: bookmarks / Follow belong on the series, not one episode tile.
    let showBookmarks = surface != .episodeRail
      && (onToggleBookmarkFolder != nil || onCreateBookmarkFolder != nil || onQuickToggleBookmark != nil)
    // The local «Закладки» (no source, a TMDB page) is one list: no folders to pick.
    let showsFolderMenu = onToggleBookmarkFolder != nil || onCreateBookmarkFolder != nil
    // Follow is a series' alone; a film is kept with bookmarks (user's call, 2026-10-03).
    let onToggleFollow = surface != .episodeRail && card.isSeries ? onToggleWatchlist : nil
    // Read when the menu opens, not from the card: a follow toggled since the row was
    // built already counts.
    let isFollowing = onToggleFollow != nil
      && AppContext.shared.viewerState.state(for: card.ref, reported: card.reportedState).isFollowing == true
    if showBookmarks {
      let children: [MediaCardContextAction]
      if let onToggleBookmarkFolder {
        children = bookmarkFolders.map { folder in
          BookmarkFolderMenu.folder(id: folder.id, title: folder.title, isOn: folder.isContaining) {
            onToggleBookmarkFolder(folder.id)
          }
        }
      } else {
        children = []
      }
      let footer: [MediaCardContextAction]
      if let onCreateBookmarkFolder {
        footer = [BookmarkFolderMenu.newFolder(title: "New Folder".localized, create: onCreateBookmarkFolder)]
      } else {
        footer = []
      }
      let isBookmarked = isBookmarked ?? bookmarkFolders.contains(where: \.isContaining)
      if let onQuickToggleBookmark {
        entries.append(.action(MediaCardContextAction(
          id: MediaCardContextEntry.quickBookmarkID,
          title: (isBookmarked ? "Remove from Bookmarks" : addToBookmarksTitle).localized,
          systemImage: isBookmarked ? "bookmark.slash" : "bookmark",
          role: isBookmarked ? .destructive : nil,
          handler: onQuickToggleBookmark
        )))
      }
      if showsFolderMenu {
        entries.append(.submenu(
          id: bookmarksMenuID,
          title: (onQuickToggleBookmark != nil || savesInQuickRow ? "Save to Folder…" : "Add to Bookmarks").localized,
          systemImage: BookmarkFolderMenu.saveGlyph,
          children: children,
          footer: footer
        ))
      }
      if onQuickToggleBookmark == nil, !savesInQuickRow, let onRemoveFromBookmarks, isBookmarked {
        entries.append(.action(MediaCardContextAction(
          id: "remove-from-bookmarks",
          title: "Remove from Bookmarks".localized,
          systemImage: "bookmark.slash",
          role: .destructive,
          handler: onRemoveFromBookmarks
        )))
      }
    }
    if let onToggleFollow {
      entries.append(.action(MediaCardContextAction(
        id: "toggle-watchlist",
        title: MediaActionCopy.followMenuTitle(isFollowing: isFollowing),
        systemImage: isFollowing ? "bell.slash" : "bell",
        handler: onToggleFollow
      )))
    }

    // MARK: Watched
    // Series with a known S/E: dropdown like the detail «…» menu. Films / already
    // watched stay a single row ("Mark as New").
    if let watchedSubmenu, !card.isWatched {
      let episodeLabel = EpisodeText(
        season: watchedSubmenu.season,
        number: watchedSubmenu.episode,
        seasonCount: watchedSubmenu.seasonCount
      ).text(for: .contextMenu)
      let seasonLabel = SeasonText(watchedSubmenu.season)
        .formatted(MediaSurface.contextMenu.textLength)
      entries.append(.submenu(
        id: watchedMenuID,
        title: "MediaAction_MarkWatchedMenu".localized,
        systemImage: watchedMenuGlyph,
        children: [
          MediaCardContextAction(
            id: "mark-episode-watched",
            title: "\("Mark Episode Watched".localized) · \(episodeLabel)",
            systemImage: "checkmark",
            handler: watchedSubmenu.onMarkEpisode
          ),
          MediaCardContextAction(
            id: "mark-season-watched",
            title: "\("Mark Season Watched".localized) · \(seasonLabel)",
            systemImage: "checkmark.circle",
            handler: watchedSubmenu.onMarkSeason
          ),
          MediaCardContextAction(
            id: "mark-unwatched-in-season",
            title: "Mark Unwatched in Season".localized,
            systemImage: "checkmark.circle",
            handler: watchedSubmenu.onMarkUnwatchedInSeason
          ),
          MediaCardContextAction(
            id: "mark-all-episodes-watched",
            title: "Mark All Episodes Watched".localized,
            systemImage: "checkmark.circle.fill",
            handler: watchedSubmenu.onMarkAllEpisodes
          )
        ],
        footer: []
      ))
    } else if let onToggleWatched {
      entries.append(.action(MediaCardContextAction(
        id: "toggle-watched",
        // The glossary's pair, as «…» says it (Sasha, 2026-12-13): «Отметить просмотр» /
        // «Убрать просмотр», a checkmark, never an eye.
        title: (isMarkedWatched ?? card.isWatched)
          ? "Menu_MarkUnwatched".localized
          : "MediaAction_MarkWatchedMenu".localized,
        systemImage: (isMarkedWatched ?? card.isWatched) ? MediaCardContextMenus.unwatchedGlyph : "checkmark",
        handler: onToggleWatched
      )))
    }
    endGroup()

    // MARK: Go and share
    // An episode's «Инфо» is no page: its press plays or, on the Mac, its caption opens it.
    if let onGoToTitle, press != .openTitle {
      let infoTitle: String
      if surface == .episodeRail {
        infoTitle = "Info".localized
      } else {
#if os(tvOS)
        infoTitle = (card.isSeries ? "Downloads_OpenSeries" : "Downloads_OpenTitle").localized
#else
        infoTitle = (card.isSeries ? "Go to Show" : "Go to Movie").localized
#endif
      }
      entries.append(.action(MediaCardContextAction(
        id: surface == .episodeRail ? "info" : "go-to-title",
        title: infoTitle,
        systemImage: "info",
        handler: onGoToTitle
      )))
    }
    if let onOpenInNewWindow {
      entries.append(.action(MediaCardContextAction(
        id: "open-in-new-window",
        title: "Open in New Window".localized,
        systemImage: "macwindow.on.rectangle",
        handler: onOpenInNewWindow
      )))
    }
    if let shareURL {
      entries.append(.action(MediaCardContextAction(
        id: "share",
        title: "Menu_Share".localized,
        systemImage: "square.and.arrow.up",
        shareURL: shareURL,
        handler: {}
      )))
    }
    endGroup()

    // MARK: Destructive / CW
    if let onHide, surface != .episodeRail {
#if os(tvOS)
      let title = "Menu_RemoveFromQueue".localized
      let systemImage = "minus.circle"
#else
      let title = String(localized: "Remove from Continue Watching")
      let systemImage = "trash"
#endif
      entries.append(.action(MediaCardContextAction(
        id: "hide",
        title: title,
        systemImage: systemImage,
        handler: onHide
      )))
    }
    endGroup()

    // MARK: Admin
    if let onChangeImages {
      entries.append(.action(MediaCardContextAction(
        id: "change-images",
        title: String(localized: "Change Images"),
        systemImage: "photo.on.rectangle",
        handler: onChangeImages
      )))
    }

    // MARK: Image URLs
    // Where the card's pictures come from: DEBUG builds and any build with the admin
    // token (Sasha uses the Release/TestFlight app daily; the rows sat behind DEBUG and
    // «пропало опять» there, 2026-12-11). `MediaCardContextMenusTests` guards this.
    if showsImageURLs, let onOpenImageURL {
      let rows = debugImageURLs.isEmpty
        ? artworkURLRows(for: card, surface: surface)
        : debugImageURLs.map { (role: String?.none, url: $0) }
      if !rows.isEmpty {
        for (index, row) in rows.enumerated() {
          entries.append(imageURLEntry(index: index, role: row.role, url: row.url, open: onOpenImageURL))
        }
      }
    }
    endGroup()

#if os(tvOS)
    if onHide != nil, surface == .shelf { return continueWatchingOrder(groups.flatMap { $0 }) }
#endif
    return groups.enumerated().flatMap { index, group in
      index == 0 ? group : [.divider(id: "divider-\(index)")] + group
    }
  }

  /// Apple TV says the iPhone menu's one word (Sasha, 2026-12-27).
  private static var addToBookmarksTitle: String {
#if os(tvOS)
    "Menu_Quick_Save"
#else
    "Add to Bookmarks"
#endif
  }

  /// The top row's buttons (`MediaCardContextEntry.quickRow`), iPhone/iPad only: the Mac
  /// and tvOS menus have no such row, so they keep their plain rows. Fewer than two
  /// buttons make no row; the caller then keeps them as rows.
  static func quickRow(for card: MediaCard,
                       surface: MediaCardContextSurface,
                       onDownload: (() -> Void)?,
                       onFindWhereToWatch: (() -> Void)?,
                       onPlayTrailer: (() -> Void)?,
                       onQuickToggleBookmark: (() -> Void)?,
                       isBookmarked: Bool) -> [MediaCardContextAction] {
#if os(iOS) || os(visionOS)
    // An episode tile is no title: its menu has no bookmarks or follow to put on top.
    guard surface != .episodeRail else { return [] }
    var actions: [MediaCardContextAction] = []
    if let onDownload {
      actions.append(MediaCardContextAction(id: "download", title: "Download".localized,
                                            systemImage: "arrow.down.circle", handler: onDownload))
    } else if let onFindWhereToWatch {
      actions.append(MediaCardContextAction(id: "where-to-watch", title: "Menu_Quick_Find".localized,
                                            systemImage: "magnifyingglass", handler: onFindWhereToWatch))
    }
    if let onQuickToggleBookmark {
      actions.append(MediaCardContextAction(
        id: MediaCardContextEntry.quickBookmarkID,
        title: (isBookmarked ? "Menu_Quick_Saved" : "Menu_Quick_Save").localized,
        systemImage: isBookmarked ? "bookmark.fill" : "bookmark",
        handler: onQuickToggleBookmark))
    }
    if let onPlayTrailer {
      actions.append(MediaCardContextAction(id: "play-trailer", title: "Menu_Quick_Trailer".localized,
                                            systemImage: "play.rectangle", handler: onPlayTrailer))
    }
    return actions
#else
    return []
#endif
  }

  /// Picture URL rows in card menus: always in DEBUG, in other builds for the admin (the
  /// one who can Change Images, so the one who needs to see where a picture came from).
  static var imageURLRowsEnabled: Bool {
#if DEBUG
    return true
#elseif os(tvOS)
    // No Copy on tvOS and its openers drop the URL: the rows would do nothing there.
    return false
#else
    return WorkerImageAdminTokenStore.isConfigured
#endif
  }

  /// Every picture the card can draw: the cover at rest first, then the hover / peek
  /// picture, then the cover's fallbacks (Sasha 2026-11-29: the row showed only the
  /// episode thumb when he wanted the cover's URL).
  static func artworkURLRows(for card: MediaCard,
                             surface: MediaCardContextSurface) -> [(role: String?, url: URL)] {
    let ladder = card.artworkLadder
    let preview = card.sneakPeekArtworkURL(surface: surface, images: AppContext.shared.metadataService.images)
    var rows: [(role: String?, url: URL)] = []
    func add(_ role: String, _ url: URL?) {
      guard let url, !rows.contains(where: { $0.url == url }) else { return }
      rows.append((role, url))
    }
    add(String(localized: "Image URL: Cover"), ladder.first)
    add(String(localized: "Image URL: Preview"), preview)
    for url in ladder.dropFirst() { add(String(localized: "Image URL: Fallback"), url) }
    return rows
  }

  /// One DEBUG picture row: a short URL that opens Open / Copy / Copy Source.
  static func imageURLEntry(index: Int, role: String?, url: URL,
                            open: @escaping (URL) -> Void) -> MediaCardContextEntry {
    var children = [
      MediaCardContextAction(id: "debug-image-url-\(index)-open",
                             title: String(localized: "Image URL: Open"),
                             systemImage: "safari",
                             handler: { open(url) })
    ]
#if !os(tvOS)
    children.append(MediaCardContextAction(id: "debug-image-url-\(index)-copy",
                                           title: String(localized: "Image URL: Copy"),
                                           systemImage: "document.on.document",
                                           handler: { copyToPasteboard(url.absoluteString) }))
    // Worker routes carry the original picture as `src=` (kino.pub thumb / wide).
    if let source = URLComponents(url: url, resolvingAgainstBaseURL: false)?
      .queryItems?.first(where: { $0.name == "src" })?.value, !source.isEmpty {
      children.append(MediaCardContextAction(id: "debug-image-url-\(index)-copy-source",
                                             title: String(localized: "Image URL: Copy Source"),
                                             systemImage: "link",
                                             handler: { copyToPasteboard(source) }))
    }
#endif
    let short = shortImageURL(url)
    return .submenu(id: "debug-image-url-\(index)",
                    title: role.map { "\($0) · \(short)" } ?? short,
                    systemImage: "photo",
                    children: children,
                    footer: [])
  }

  /// `https://…workers.dev/img/cover/by/kinopub/113263?w=…` → `img/cover/by/k…/113263`:
  /// our worker's host and query dropped, the rest cut in the middle to `limit` characters.
  static func shortImageURL(_ url: URL, limit: Int = 30) -> String {
    let workerHosts = [AppContext.shared.metadataService.images.baseURL?.host, ImageHost.base?.host]
    var text: String
    if let host = url.host, workerHosts.contains(host) {
      text = String(url.path.drop(while: { $0 == "/" }))
    } else {
      text = url.absoluteString
      for prefix in ["https://", "http://", "www."] where text.hasPrefix(prefix) {
        text.removeFirst(prefix.count)
      }
    }
    guard text.count > limit, limit > 2 else { return text }
    let head = (limit - 1) / 2
    let tail = limit - 1 - head
    return "\(text.prefix(head))…\(text.suffix(tail))"
  }

  private static func copyToPasteboard(_ string: String) {
#if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
#elseif canImport(UIKit) && !os(tvOS)
    UIPasteboard.general.string = string
#endif
  }

  /// Explicit new-window action shared by every card surface. The request carries the
  /// listing already painted on the card, so the new scene has names and artwork at once.
  private static func newWindowAction(itemID: Int, knownItem: MediaItem?) -> (() -> Void)? {
#if os(macOS)
    let request = TitleWindowRequest(itemID: itemID, knownItem: knownItem)
    return { TitleWindow.open(request) }
#else
    return nil
#endif
  }

  /// A TMDB-only card (stand-in id, no kino.pub item): its page, Change Images for an admin
  /// (the worker keeps its picks by the stand-in id) and its pictures' URLs (Sasha,
  /// 2026-12-04: «а где здесь смена картинки»), and «Добавить в закладки» into the device's
  /// own list (2026-12-06). Nothing to play or mark.
  @MainActor
  static func externalEntries(for card: MediaCard,
                              surface: MediaCardContextSurface = .shelf,
                              menu: MediaCardMenuCoordinator,
                              onGoToTitle: @escaping () -> Void,
                              openURL: @escaping (URL) -> Void,
                              /// Where the quick row's «Трейлер» opens the player.
                              pushRoute: ((Route) -> Void)? = nil,
                              onQuickToggleBookmark: (() -> Void)? = nil,
                              isBookmarked: Bool? = nil,
                              /// On «Продолжить» from the viewer's own server: it plays.
                              onPlay: (() -> Void)? = nil) -> [MediaCardContextEntry] {
    // A TMDB title goes in the device's own «Закладки» unless the caller says otherwise.
    let local = onQuickToggleBookmark == nil ? LocalBookmark(card: card) : nil
    let knownItem = ExternalTitle(itemID: card.itemID)?.item(
      title: card.title,
      originalTitle: nil,
      year: card.year,
      posterURL: card.posterURL.isEmpty ? nil : card.posterURL
    )
    let external = ExternalTitle(itemID: card.itemID)
    var findWhere: (() -> Void)?
    if let knownItem, let external {
      findWhere = { menu.findWhereToWatch(item: knownItem, external: external) }
    }
    var trailer: (() -> Void)?
    if let pushRoute {
      trailer = { menu.playTrailer(card, pushRoute: pushRoute) }
    }
    // Marked on the device, as the title page marks it (`MediaItemModel.toggleWatched`).
    let watched = menu.isLocallyWatched(card)
    // A TMDB series is followed on the device, with or without an account (Sasha 2026-12-18).
    let follow = LocalFollow(card: card)
    return entries(for: card, surface: surface,
            onPlay: card.serverID == nil ? nil : onPlay,
            onFindWhereToWatch: findWhere,
            onPlayTrailer: trailer,
            onGoToTitle: onGoToTitle,
            onOpenInNewWindow: newWindowAction(itemID: card.itemID, knownItem: knownItem),
            onToggleWatchlist: follow.map { entry in { menu.toggleLocalFollow(entry) } },
            onQuickToggleBookmark: onQuickToggleBookmark ?? local.map { entry in { menu.toggleLocalBookmark(entry) } },
            isBookmarked: isBookmarked ?? local.map { LocalBookmarkStore.shared.contains($0.itemID) },
            onToggleWatched: external == nil ? nil : { menu.toggleLocalWatched(card) },
            isMarkedWatched: watched,
            shareURL: external?.tmdbPageURL,
            onHide: card.serverID == nil ? nil : { menu.hideFromContinueWatching(card) },
            onChangeImages: menu.canChangeImages ? { menu.changeImages(card) } : nil,
            onOpenImageURL: openURL)
  }

  /// Builds entries for a card using the shared coordinator + navigation hooks.
  @MainActor
  static func entries(
    for card: MediaCard,
    surface: MediaCardContextSurface,
    menu: MediaCardMenuCoordinator,
    pushRoute: @escaping (Route) -> Void,
    openURL: @escaping (URL) -> Void,
    isContinueWatchingStyle: Bool = false,
    onPlay: (() -> Void)? = nil,
    includeGoToTitle: Bool = true,
    /// The folders this card was listed from: kino.pub's own word that the title is in them,
    /// for a listing payload that carries no `bookmarks`.
    listedInFolders: Set<Int> = [],
    /// An episode card's watched marks outside Continue Watching (Downloads rows).
    marksEpisodes: Bool = false
  ) -> [MediaCardContextEntry] {
    // A film marked from a list a moment ago: the listing still says it is not watched, and
    // the menu would mark it again.
    let card = card.isSeries || card.video != nil || isContinueWatchingStyle || marksEpisodes
      ? card
      : card.withWatched(AppContext.shared.viewerState.state(for: card.ref, reported: card.reportedState).isWatched)
    let hint = (card.reportedState.bookmarkFolderIDs ?? [])
      .union(listedInFolders)
    let containing = menu.containingFolders(itemID: card.itemID, serverHint: hint)
    let folderOptions = menu.folders.map {
      BookmarkFolderOption(id: $0.id, title: $0.title, isContaining: containing.contains($0.id))
    }

    let canMarkWatched: Bool = {
      if isContinueWatchingStyle || marksEpisodes { return card.canToggleWatched || !card.isSeries }
      return !card.isSeries
    }()
    let watchedSubmenu: WatchedSubmenu? = {
      guard canMarkWatched, !card.isWatched,
            card.isSeries, let season = card.season, let episode = card.video else { return nil }
      return WatchedSubmenu(
        season: season,
        episode: episode,
        seasonCount: card.seasonCount,
        onMarkEpisode: {
          menu.toggleWatched(card, removeFromContinueWatching: isContinueWatchingStyle)
        },
        onMarkSeason: {
          menu.markSeasonWatched(card, removeFromContinueWatching: isContinueWatchingStyle)
        },
        onMarkUnwatchedInSeason: {
          menu.markUnwatchedInSeason(card)
        },
        onMarkAllEpisodes: {
          menu.markAllEpisodesWatched(card, removeFromContinueWatching: isContinueWatchingStyle)
        }
      )
    }()

    return entries(
      for: card,
      surface: surface,
      bookmarkFolders: folderOptions,
      onPlay: onPlay,
      onDownload: menu.offersDownload(card) ? { menu.download(card) } : nil,
      onPlayTrailer: { menu.playTrailer(card, pushRoute: pushRoute) },
      onGoToTitle: includeGoToTitle ? { pushRoute(.detailsById(card.itemID)) } : nil,
      onOpenInNewWindow: newWindowAction(
        itemID: card.itemID,
        knownItem: AppContext.shared.localProgressStore.snapshot(for: card.itemID)
          ?? ListedItemCache.shared.item(id: card.itemID)
      ),
      onToggleWatchlist: card.isSeries ? { menu.toggleWatchlist(card) } : nil,
      onToggleBookmarkFolder: { folderID in
        guard let folder = menu.folders.first(where: { $0.id == folderID }) else { return }
        menu.toggleBookmark(itemID: card.itemID, folder: folder, serverHint: hint)
      },
      onCreateBookmarkFolder: { menu.promptNewFolder(for: card.itemID) },
      onQuickToggleBookmark: {
        menu.quickToggleBookmark(itemID: card.itemID, serverHint: hint, subject: BookmarkSubject(card: card))
      },
      isBookmarked: BookmarkQuickAdd.isBookmarked(itemID: card.itemID, in: containing),
      onToggleWatched: canMarkWatched && watchedSubmenu == nil
        ? { menu.toggleWatched(card, removeFromContinueWatching: isContinueWatchingStyle) }
        : nil,
      shareURL: kinopubWebURL(itemID: card.itemID),
      watchedSubmenu: watchedSubmenu,
      onHide: isContinueWatchingStyle
        ? { menu.hideFromContinueWatching(card) }
        : nil,
      onChangeImages: menu.canChangeImages ? { menu.changeImages(card) } : nil,
      onOpenImageURL: openURL
    )
  }

  /// Catalog / Search / person-credits / bookmark-folder grids (`MediaItem` → card).
  @MainActor
  static func entries(
    for item: MediaItem,
    menu: MediaCardMenuCoordinator,
    pushRoute: @escaping (Route) -> Void,
    openURL: @escaping (URL) -> Void,
    listedInFolders: Set<Int> = []
  ) -> [MediaCardContextEntry] {
    entries(for: MediaCard(item),
            surface: .shelf,
            menu: menu,
            pushRoute: pushRoute,
            openURL: openURL,
            listedInFolders: listedInFolders)
  }

  /// On top of a trailer card's menu, for when ours is slow to start (Sasha, 2026-12-24): the
  /// trailer on YouTube under its full name.
  static func youTubeEntries(for card: MediaCard, menu: MediaCardMenuCoordinator) -> [MediaCardContextEntry] {
    guard let key = card.trailer?.youTubeKey else { return [] }
    let name = card.trailer?.youTubeName
    let video = TrailerRef(site: "YouTube", key: key, type: "Trailer", official: true, language: nil, name: name)
    return [.section(id: "youtube", title: name ?? card.title, actions: [
      openInYouTube { menu.openInYouTube(video) }
    ]), .divider(id: "youtube-end")]
  }

  /// «Открыть в YouTube» on a trailer's card, on Home and on the title page.
  static func openInYouTube(_ open: @escaping () -> Void) -> MediaCardContextAction {
    MediaCardContextAction(id: "open-youtube",
                           title: String(localized: "Open in YouTube"),
                           systemImage: "arrow.up.forward.app",
                           handler: open)
  }

  /// Image URL rows (cast photos, etc.), on the same terms as the card menu's.
  static func debugImageEntries(urls: [URL],
                                openURL: @escaping (URL) -> Void) -> [MediaCardContextEntry] {
    guard imageURLRowsEnabled else { return [] }
    return urls.enumerated().map { index, url in
      imageURLEntry(index: index, role: nil, url: url, open: openURL)
    }
  }
}

// MARK: - Open In (external players)

/// «Открыть в» under Play: the stream in another player (Sasha, 2026-11-29). Only the
/// players installed here are offered — iOS asks `canOpenURL` (the schemes are listed in
/// `LSApplicationQueriesSchemes`), the Mac asks `NSWorkspace`. Schemes and bundle ids
/// from Sasha's table; VLC / Infuse / Documents first came from his earlier kino.pub
/// client (`Share.PlayerApplication`). Plex cannot play an outside stream; nPlayer is
/// left out until he asks for it.
struct ExternalPlayer: Identifiable {
  let id: String
  let name: String
  /// The scheme launch: the stream goes after this, percent-encoded where it is a query
  /// value (x-callback), raw where the scheme is a prefix. Nil: open the stream with the
  /// app itself (`bundleID`, Mac).
  var prefix: String? = nil
  var encodes = true
  /// «rhttp://host/…»: the prefix replaces the stream's own scheme (Documents).
  var replacesScheme = false
  /// What `canOpenURL` / `urlForApplication(toOpen:)` probes.
  var probeScheme: String? = nil
  var bundleID: String? = nil
  /// The progressive file rather than HLS (Documents downloads it).
  var progressive = false

#if os(macOS)
  private var applicationURL: URL?
  private var icon: NSImage?

  /// Shared by title and episode menus and the Lampac alert. Cache only the
  /// destinations, never a menu handler, episode, or a signed media URL.
  @MainActor private static var snapshot: (expires: ContinuousClock.Instant, players: [ExternalPlayer])?

  /// SwiftUI builds submenus with the parent. Defer the Workspace icon request
  /// until AppKit actually draws the row, then reuse it across sizes and menus.
  private static func menuIcon(at url: URL) -> NSImage {
    let cached = Mutex<NSImage?>(nil)
    return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
      cached.withLock { image in
        if image == nil { image = NSWorkspace.shared.icon(forFile: url.path) }
        image?.draw(in: rect)
      }
      return true
    }
  }

  static let all: [ExternalPlayer] = [
    .init(id: "iina", name: "IINA", prefix: "iina://weblink?url=", probeScheme: "iina",
          bundleID: "com.colliderli.iina"),
    .init(id: "infuse", name: "Infuse", prefix: "infuse://x-callback-url/play?url=", probeScheme: "infuse",
          bundleID: "com.firecore.infuse"),
    .init(id: "vlc", name: "VLC", bundleID: "org.videolan.vlc"),
    .init(id: "aether", name: "Aether", prefix: "aether://x-callback-url/play?url=", probeScheme: "aether"),
    .init(id: "vidhub", name: "VidHub", prefix: "open-vidhub://x-callback-url/play?url=",
          probeScheme: "open-vidhub"),
    .init(id: "senplayer", name: "SenPlayer", prefix: "senplayer://x-callback-url/play?url=",
          probeScheme: "senplayer"),
    .init(id: "movist", name: "Movist Pro", bundleID: "com.movist.MovistPro"),
    .init(id: "elmedia", name: "Elmedia Player", bundleID: "com.eltima.elmedia6"),
    .init(id: "mpv", name: "mpv", bundleID: "io.mpv"),
    // HLS / MP4 only — which is all kino.pub hands out.
    .init(id: "quicktime", name: "QuickTime Player", bundleID: "com.apple.QuickTimePlayerX"),
  ]
#else
  static let all: [ExternalPlayer] = [
    .init(id: "infuse", name: "Infuse", prefix: "infuse://x-callback-url/play?url=", probeScheme: "infuse"),
    .init(id: "vlc", name: "VLC", prefix: "vlc-x-callback://x-callback-url/stream?url=",
          probeScheme: "vlc-x-callback"),
    .init(id: "aether", name: "Aether", prefix: "aether://x-callback-url/play?url=", probeScheme: "aether"),
    .init(id: "vidhub", name: "VidHub", prefix: "open-vidhub://x-callback-url/play?url=",
          probeScheme: "open-vidhub"),
    .init(id: "senplayer", name: "SenPlayer", prefix: "senplayer://x-callback-url/play?url=",
          probeScheme: "senplayer"),
    .init(id: "outplayer", name: "Outplayer", prefix: "outplayer://", encodes: false, probeScheme: "outplayer"),
    .init(id: "documents", name: "Documents", prefix: "rhttp://", encodes: false, replacesScheme: true,
          probeScheme: "rhttp", progressive: true),
  ]
#endif

  /// The players this device has, in the order above.
  @MainActor static var installed: [ExternalPlayer] {
#if os(macOS)
    if let snapshot, snapshot.expires > .now { return snapshot.players }
    let workspace = NSWorkspace.shared
    let players = all.compactMap { player -> ExternalPlayer? in
      var installed = player
      if let bundleID = player.bundleID {
        installed.applicationURL = workspace.urlForApplication(withBundleIdentifier: bundleID)
      }
      if installed.applicationURL == nil, let scheme = player.probeScheme,
         let probe = URL(string: "\(scheme)://") {
        installed.applicationURL = workspace.urlForApplication(toOpen: probe)
      }
      guard let url = installed.applicationURL else { return nil }
      installed.icon = menuIcon(at: url)
      return installed
    }
    snapshot = (.now.advanced(by: .seconds(300)), players)
    return players
#else
    return all.filter { player in
      guard let scheme = player.probeScheme, let probe = URL(string: "\(scheme)://") else { return false }
      return UIApplication.shared.canOpenURL(probe)
    }
#endif
  }

  /// The ones that play a stream our player can't (DASH, codecs AVFoundation has none for).
  @MainActor static var playingAnyStream: [ExternalPlayer] {
    installed.filter { ["iina", "vlc", "infuse", "mpv"].contains($0.id) }
  }

  func menuAction(_ handler: @escaping () -> Void) -> MediaCardContextAction {
    var action = MediaCardContextAction(id: "open-in-\(id)", title: name,
                                        systemImage: "play.rectangle", handler: handler)
#if os(macOS)
    action.applicationIcon = icon
#endif
    return action
  }

  /// The best rung's stream: HLS (every player here takes it, and it keeps every sound
  /// track), the progressive file where `progressive`.
  static func streamURL(in files: [FileInfo], progressive: Bool = false) -> URL? {
    let best = files.filter(\.hasPlayableURL).max { $0.downloadRank < $1.downloadRank }
    guard let url = best?.url else { return nil }
    let ladder = progressive ? [url.http, url.hls4, url.hls2, url.hls]
                             : [url.hls4, url.hls2, url.hls, url.http]
    return ladder.first { !$0.isEmpty }.flatMap(URL.init(string:))
  }

  /// The launch link for `stream`, or nil when the app opens the stream itself.
  func link(for stream: URL) -> URL? {
    guard let prefix else { return nil }
    if replacesScheme {
      let rest = stream.absoluteString.replacingOccurrences(of: #"^[a-z]+://"#, with: "",
                                                            options: .regularExpression)
      return URL(string: prefix + rest)
    }
    guard encodes else { return URL(string: prefix + stream.absoluteString) }
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&=?+#")
    let value = stream.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed)
      ?? stream.absoluteString
    return URL(string: prefix + value)
  }

  /// Plays `files`' stream in this player.
  @MainActor
  func open(_ files: [FileInfo]) {
    guard let stream = Self.streamURL(in: files, progressive: progressive) else { return }
    open(stream: stream)
  }

  @MainActor
  func open(stream: URL) {
    guard ["http", "https"].contains(stream.scheme?.lowercased() ?? ""), stream.host != nil else { return }
#if os(macOS)
    // Target the same app whose icon was shown, even with multiple scheme handlers.
    guard let applicationURL else { return }
    NSWorkspace.shared.open([link(for: stream) ?? stream], withApplicationAt: applicationURL,
                            configuration: NSWorkspace.OpenConfiguration())
#else
    guard let link = link(for: stream) else { return }
    UIApplication.shared.open(link)
#endif
  }
}

extension CatalogRowMarkReader {
  /// What the buttons of a «Список» row show: the same stores its menu reads, and only the
  /// actions that menu has (`MediaCardContextMenus.entries`, `externalEntries`).
  static let app = CatalogRowMarkReader { card in
    if ExternalTitle(itemID: card.itemID) != nil {
      return CatalogRowMarks(
        isBookmarked: LocalBookmarkStore.shared.contains(card.itemID),
        isWatched: AppContext.shared.localProgressStore
          .savedWatch(forId: card.itemID, season: nil, episode: nil)?.isFinished == true,
        canMarkWatched: true,
        canFindWhereToWatch: true)
    }
    let folders = BookmarkMembershipStore.shared
      .folderIDs(for: card.itemID, serverHint: card.reportedState.bookmarkFolderIDs ?? [])
    return CatalogRowMarks(
      isBookmarked: BookmarkQuickAdd.isBookmarked(itemID: card.itemID, in: folders),
      isWatched: AppContext.shared.viewerState.state(for: card.ref, reported: card.reportedState).isWatched,
      canMarkWatched: !card.isSeries)
  }
}
