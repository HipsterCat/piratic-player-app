//
//  MediaCardContextMenuWatchedTests.swift
//  PiraticTests
//
//  Watched submenu shape for series CW cards; sneak-peek aspect + metadata.
//

import Combine
import os
import XCTest
@testable import Piratic
@testable import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

@MainActor
final class MediaCardContextMenuWatchedTests: XCTestCase {
  override func tearDown() {
    CoverLanguageForTests.set(nil)
  }

  /// Returning to a tab runs `.task` again on every mounted page: the same folders must not
  /// publish, or each page rebuilds all its cards.
  func testRefreshingTheSameFoldersPublishesNothing() async {
    let store = BookmarkFoldersStore.shared
    let before = store.folders
    defer { store.adopt(before) }
    store.adopt([.mock(id: 1), .mock(id: 2)])
    let menu = MediaCardMenuCoordinator()
    XCTAssertEqual(menu.folders.map(\.id), [2, 1])

    var published = 0
    let subscription = menu.objectWillChange.sink { published += 1 }
    defer { subscription.cancel() }
    await menu.refreshFolders()
    XCTAssertEqual(published, 0)
  }

  /// «Динк» in «Недосмотрено»: the card did not know Кинопаб had the film as watched, so the
  /// toggle took the mark off, and nothing on the device said it was watched.
  func testMarkingAnUnfinishedFilmTakesItOffTheList() async throws {
    let id = 910_125
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("UnfinishedMark-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ContentStore(disk: RowSnapshotStore(directory: directory),
                             records: MediaRecordStore(disk: MediaRecordDisk(directory: directory)))
    let progress = AppContext.shared.localProgressStore
    defer {
      progress.clear(id: id, publish: false)
      AppContext.shared.libraryState.setWatched(.title(id), false)
    }
    let card = MediaCard(id: id, posterURL: "", title: "Динк", video: 1, primaryAction: .play)
    store.setItems([.card(card)], for: .unfinishedSerials)

    let flag = OSAllocatedUnfairLock(initialState: 1)
    var actions = UserActionsServiceMock()
    actions.toggled = { _, _, _ in flag.withLock { $0 = 1 - $0; return $0 } }
    let menu = MediaCardMenuCoordinator(contentService: VideoContentServiceMock(), actionsService: actions,
                                        contentStore: store)
    let removed = expectation(forNotification: .unfinishedCardRemoved, object: nil)
    menu.toggleWatched(card, removeFromContinueWatching: false)
    await fulfillment(of: [removed], timeout: 5)

    XCTAssertEqual(flag.withLock { $0 }, 1, "watched on Кинопаб stays watched")
    XCTAssertTrue(store.cards(.unfinishedSerials).isEmpty)
    XCTAssertEqual(progress.savedWatch(forId: id, season: nil, episode: nil)?.isFinished, true)
  }

  private func seriesCard(watched: Bool = false) -> MediaCard {
    MediaCard(
      id: 42,
      posterURL: "https://example.com/poster.jpg",
      title: "Альтруисты",
      landscapeImageURL: "https://example.com/wide.jpg",
      overlayLabel: "S1, E3",
      hoverStillURL: "https://m.staticpop.net/poster/episode/thumb/42.jpg",
      itemID: 42,
      video: 3,
      season: 1,
      seasonCount: 2,
      isWatched: watched,
      isSeries: true,
      year: 2024,
      durationSeconds: 50 * 60,
      genres: [Genre(id: "drama", domain: .video,
                     name: LocalizedName(en: "Drama", ru: "Драма"))]
    )
  }

  private func posterCard() -> MediaCard {
    MediaCard(
      id: 7,
      posterURL: "https://m.staticpop.net/poster/item/big/7.jpg",
      title: "Декстер: Воскрешение",
      isSeries: true,
      year: 2025,
      genres: [Genre(id: "drama", domain: .video,
                     name: LocalizedName(en: "Drama", ru: "Драма"))],
      kinopoiskID: 322
    )
  }

  func testSeriesContinueWatchingUsesWatchedSubmenu() {
    var markedEpisode = false
    let entries = MediaCardContextMenus.entries(
      for: seriesCard(),
      surface: .shelf,
      onToggleWatched: { XCTFail("flat toggle must not appear when submenu is set") },
      watchedSubmenu: .init(
        season: 1,
        episode: 3,
        seasonCount: 2,
        onMarkEpisode: { markedEpisode = true },
        onMarkSeason: {},
        onMarkAllEpisodes: {}
      )
    )
    let ids = entries.compactMap { entry -> String? in
      if case .submenu(let id, _, _, _, _) = entry { return id }
      if case .action(let action) = entry { return action.id }
      return nil
    }
    XCTAssertTrue(ids.contains(MediaCardContextMenus.watchedMenuID))
    XCTAssertFalse(ids.contains("toggle-watched"))
    guard case .submenu(_, _, _, let children, _) = entries.first(where: {
      if case .submenu(let id, _, _, _, _) = $0 { return id == MediaCardContextMenus.watchedMenuID }
      return false
    }) else {
      return XCTFail("expected watched submenu")
    }
    XCTAssertEqual(children.map(\.id), [
      "mark-episode-watched",
      "mark-season-watched",
      "mark-all-episodes-watched"
    ])
    children.first?.handler()
    XCTAssertTrue(markedEpisode)
  }

  /// An only season is the whole series: one row for both (Sasha, 2027-01-01).
  func testOnlySeasonHasNoRowOfItsOwn() {
    let entries = MediaCardContextMenus.entries(
      for: seriesCard(),
      watchedSubmenu: .init(season: 1, episode: 1, seasonCount: 1,
                            onMarkEpisode: {}, onMarkSeason: {}, onMarkAllEpisodes: {})
    )
    let rows = entries.compactMap { entry -> [String]? in
      guard case .submenu(MediaCardContextMenus.watchedMenuID, _, _, let children, _) = entry else { return nil }
      return children.map(\.id)
    }
    XCTAssertEqual(rows, [["mark-episode-watched", "mark-all-episodes-watched"]])
  }

  func testAlreadyWatchedStaysFlatMarkAsNew() {
    let entries = MediaCardContextMenus.entries(
      for: seriesCard(watched: true),
      surface: .shelf,
      onToggleWatched: {},
      watchedSubmenu: .init(
        season: 1, episode: 3, seasonCount: 2,
        onMarkEpisode: { XCTFail("submenu must not appear when watched") },
        onMarkSeason: {},
        onMarkAllEpisodes: {}
      )
    )
    let ids = entries.compactMap { entry -> String? in
      if case .submenu(let id, _, _, _, _) = entry { return id }
      if case .action(let action) = entry { return action.id }
      return nil
    }
    XCTAssertTrue(ids.contains("toggle-watched"))
    XCTAssertFalse(ids.contains(MediaCardContextMenus.watchedMenuID))
    // «Убрать просмотр» with the undo arrow, never «Mark as New» with an eye (Sasha, 2026-12-13).
    guard case .action(let toggle) = entries.first(where: {
      if case .action(let action) = $0 { return action.id == "toggle-watched" }
      return false
    }) else {
      return XCTFail("expected toggle-watched")
    }
    XCTAssertEqual(toggle.title, "Menu_MarkUnwatched".localized)
    XCTAssertEqual(toggle.systemImage, MediaCardContextMenus.unwatchedGlyph)
  }

  /// One order for every card, on Кинопаб or not, with a divider between groups (Sasha,
  /// 2026-12-22: «не очень логично расположено»; the dividers were never drawn).
  func testCardMenuGroupsComeInOneOrder() {
    let entries = MediaCardContextMenus.entries(
      for: seriesCard(),
      onPlay: {},
      onDownload: {},
      onPlayTrailer: {},
      onGoToTitle: {},
      onOpenInNewWindow: {},
      onToggleWatchlist: {},
      onQuickToggleBookmark: {},
      onToggleWatched: {},
      shareURL: URL(string: "https://example.com/title"),
      onHide: {},
      onChangeImages: {},
      showsImageURLs: false
    )
    let groups = entries.split { if case .divider = $0 { return true } else { return false } }
      .map { $0.flatMap(\.flattened).map(\.id) }
    let go = ["go-to-title", "open-in-new-window", "share"]
    let save = MediaCardContextEntry.quickBookmarkID
#if os(iOS) || os(visionOS)
    XCTAssertEqual(groups, [["download", save, "play-trailer"], ["play"], ["toggle-watchlist", "toggle-watched"], go,
                            ["hide"], ["change-images"]])
#else
    // A poster's press opens the page: no row for that (Sasha, 2026-12-27).
#if os(tvOS)
    XCTAssertEqual(groups, [["toggle-watched", "hide", "toggle-watchlist", save,
                             "play", "download", "open-in-new-window", "share", "change-images"]])
#else
    XCTAssertEqual(groups, [["play"], ["download", save, "toggle-watchlist", "toggle-watched"], Array(go.dropFirst()),
                            ["hide"], ["change-images"]])
#endif
#endif
    XCTAssertEqual(Set(entries.map(\.id)).count, entries.count, "duplicate ids")
  }

#if os(tvOS) || os(macOS)
  private func still(trailer: Bool = false) -> MediaCard {
    var card = MediaCard(id: 7, posterURL: "", title: "Film", landscapeImageURL: "https://example.com/w.jpg",
                         primaryAction: .play)
    if trailer { card.trailer = MediaCardTrailer(tmdbKey: "movie/7") }
    return card
  }

  /// The menu is for what a press does not do (Sasha, 2026-12-27).
  func testMenuLeavesOutWhatThePressDoes() {
    func ids(_ card: MediaCard, _ surface: MediaCardContextSurface = .shelf) -> [String] {
      MediaCardContextMenus.entries(for: card, surface: surface, onPlay: {}, onGoToTitle: {}, showsImageURLs: false)
        .filter { if case .divider = $0 { return false } else { return true } }.map(\.id)
    }
    XCTAssertEqual(ids(posterCard()), ["play"])
    XCTAssertEqual(ids(still()), ["go-to-title"])
    XCTAssertEqual(ids(still(), .episodeRail), ["info"])
    XCTAssertEqual(ids(still(), .banner), ["play", "go-to-title"], "a banner has buttons of its own")
    XCTAssertEqual(ids(still(trailer: true)), ["play", "go-to-title"], "its press plays the trailer")
  }
#endif

#if os(tvOS)
  /// «Продолжить» on Apple TV, in Sasha's order and words, with no dividers (2026-12-27).
  func testTVContinueWatchingMenuIsOneShortList() {
    let entries = MediaCardContextMenus.entries(
      for: still(),
      bookmarkFolders: [.init(id: 1, title: "Закладки", isContaining: false)],
      onPlay: {},
      onGoToTitle: {},
      onToggleBookmarkFolder: { _ in },
      onCreateBookmarkFolder: {},
      onQuickToggleBookmark: {},
      onToggleWatched: {},
      onHide: {},
      showsImageURLs: false
    )
    XCTAssertEqual(entries.map(\.id), ["go-to-title", "toggle-watched", "hide", MediaCardContextEntry.quickBookmarkID])
    let titles = entries.compactMap { entry -> String? in
      if case .action(let action) = entry { return action.title } else { return nil }
    }
    XCTAssertEqual(titles, ["Downloads_OpenTitle", "MediaAction_MarkWatchedMenu", "Menu_RemoveFromQueue", "Menu_Quick_Save"]
      .map(\.localized))
  }

  /// The folders are names alone, a line parts them from New Folder, and over a button they
  /// are read from the bottom: the first folder next to it is the one row focus can take
  /// while the menu opens (Sasha, 2026-12-27).
  func testTVFolderMenuIsNamesALineAndNewFolder() throws {
    func groups(opensUpward: Bool) throws -> [[UIAction]] {
      let elements = BookmarkFolderMenu.elements(
        folders: [BookmarkFolderMenu.folder(id: 1, title: "Закладки", isOn: true) {},
                  BookmarkFolderMenu.folder(id: 2, title: "Вечером", isOn: false) {}],
        footer: [BookmarkFolderMenu.newFolder(title: "Новая папка") {}],
        emptyText: nil, opensUpward: opensUpward) { _ in }
      return try elements.map { element in
        let group = try XCTUnwrap(element as? UIMenu)
        XCTAssertTrue(group.options.contains(.displayInline))
        return try group.children.map { try XCTUnwrap($0 as? UIAction) }
      }
    }
    let down = try groups(opensUpward: false)
    XCTAssertEqual(down.map { $0.map(\.title) }, [["Закладки", "Вечером"], ["Новая папка"]])
    // The checkmark has its place whether or not a row is checked, or the names jump.
    XCTAssertEqual(down[0].map { $0.image?.renderingMode == .alwaysOriginal }, [false, true])
    XCTAssertEqual(down[0][0].image?.size, down[0][1].image?.size)
    BookmarkFolderMenu.flipCheck(of: down[0][1])
    XCTAssertNotEqual(down[0][1].image?.renderingMode, .alwaysOriginal)
    BookmarkFolderMenu.flipCheck(of: down[0][0])
    XCTAssertEqual(down[0][0].image?.renderingMode, .alwaysOriginal)
    XCTAssertNotNil(down[1][0].image)

    let up = try groups(opensUpward: true)
    XCTAssertEqual(up.map { $0.map(\.title) }, [["Новая папка"], ["Вечером", "Закладки"]])
    XCTAssertEqual(up.joined().filter { !$0.attributes.contains(.disabled) }.map(\.title), ["Закладки"])
  }
#endif

  func testExplicitNewWindowActionIsWired() {
    var opened = false
    let entries = MediaCardContextMenus.entries(
      for: seriesCard(),
      onOpenInNewWindow: { opened = true }
    )
    guard case .action(let action) = entries.first(where: { $0.id == "open-in-new-window" }) else {
      return XCTFail("expected Open in New Window")
    }
    XCTAssertEqual(action.title, "Open in New Window".localized)
    action.handler()
    XCTAssertTrue(opened)
  }

#if os(macOS)
  func testMacCardMenuOffersExplicitNewWindow() {
    let entries = MediaCardContextMenus.entries(
      for: MediaItem.mock(),
      menu: MediaCardMenuCoordinator(),
      pushRoute: { _ in },
      openURL: { _ in }
    )
    XCTAssertTrue(entries.map(\.id).contains("open-in-new-window"))
  }

  func testTitleWindowIdentityDoesNotDependOnListingPayload() {
    let item = MediaItem.mock()
    let seeded = TitleWindowRequest(itemID: item.id, knownItem: item)
    let plain = TitleWindowRequest(itemID: item.id, knownItem: nil)
    XCTAssertEqual(seeded, plain)
    XCTAssertEqual(seeded.hashValue, plain.hashValue)
    XCTAssertEqual(seeded.route, .details(item))
    XCTAssertEqual(plain.route, .detailsById(item.id))
  }
#endif

  func testSeriesPreviewKeepsEpisodeCaptionAndDuration() {
    let spec = MediaCardContextPreviewSpec.from(card: seriesCard(), surface: .shelf)
    XCTAssertEqual(spec.aspect, .landscape)
    // Series CW peek uses the episode still (`hoverStillURL` / pointerArtwork), same
    // as macOS hover — not the tile's wide cover (#165).
    XCTAssertEqual(spec.url?.absoluteString,
                   "https://m.staticpop.net/poster/episode/thumb/42.jpg")
    XCTAssertEqual(spec.title, "Альтруисты")
    XCTAssertEqual(spec.subtitle, MediaLanguage.current == .ru ? "S1, E3 · 50м" : "S1, E3 · 50m")
  }

  func testFilmContinueWatchingKeepsWideCoverAndAddsRemainingTimeToCaption() {
    let card = MediaCard(
      id: 9,
      posterURL: "https://example.com/poster.jpg",
      title: "Одиссея",
      progress: 0.25,
      landscapeImageURL: "https://example.com/wide.jpg",
      overlayLabel: "Недосмотрено",
      hoverStillURL: "https://example.com/still.jpg",
      video: 1,
      durationSeconds: 120 * 60
    )
    let images = TitleImageRoute(baseURL: URL(string: "https://proxy.example")!)
    let spec = MediaCardContextPreviewSpec.from(card: card, surface: .shelf, images: images)
    XCTAssertEqual(spec.aspect, .landscape)
    XCTAssertEqual(spec.artworkURLs, card.artworkLadder)
    XCTAssertEqual(
      spec.subtitle,
      MediaLanguage.current == .ru ? "Недосмотрено · Ещё 1ч 30м" : "Недосмотрено · 1h 30m left"
    )
  }

  func testUnfinishedHintDoesNotReplaceEpisodeCaption() {
    var card = seriesCard()
    card.continuePeekHint = "Недосмотрено"
    XCTAssertEqual(card.sneakPeekSubtitle(surface: .shelf, language: .ru), "S1, E3")
  }

  func testPreviewSpecUsesCoverURLForPortraitWhenRussian() {
    CoverLanguageForTests.set(.russian)
    let card = posterCard()
    let spec = MediaCardContextPreviewSpec.from(card: card, surface: .shelf)
    XCTAssertEqual(spec.aspect, .poster)
    // The peek draws what the card draws: the worker poster in Russian (#176).
    // Never the Kinopoisk file (English one-sheets for new titles, 2026-12-07).
    XCTAssertEqual(spec.url?.absoluteString, card.coverURL)
    XCTAssertFalse(card.directCoverURL.contains("kinopoiskapiunofficial"), card.directCoverURL)
    if card.coverURL.contains("/img/poster/") {
      XCTAssertTrue(card.coverURL.contains("lang=ru"), card.coverURL)
    }
  }

  func testSeriesPeekPrefersWorkerEpisodeStill() {
    let images = TitleImageRoute(baseURL: URL(string: "https://proxy.example")!, language: nil)
    for host in ["m.staticpop.net", "m.pushbr.com", "m.boramoraboom.ru"] {
      let thumb = "https://\(host)/thumb/d/aa/hash/1000/480.jpg"
      let card = MediaCard(id: 42, posterURL: "", title: "Show",
                           landscapeImageURL: "https://cdn.example/wide.jpg",
                           hoverStillURL: thumb, video: 3, season: 1, isSeries: true, imdbID: 9042)
      let spec = MediaCardContextPreviewSpec.from(card: card, surface: .shelf, images: images)
      XCTAssertEqual(spec.url?.path, "/img/thumbnail/by/kinopub/42")
      let query = spec.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
      XCTAssertEqual(query?.first { $0.name == "src" }?.value, thumb)
      XCTAssertEqual(query?.first { $0.name == "imdb" }?.value, "tt0009042")
      XCTAssertEqual(Array(spec.artworkURLs.dropFirst()), [URL(string: thumb)!] + card.artworkLadder)
    }
  }

  func testPreviewSpecUsesPosterAspectAndYearGenre() {
    CoverLanguageForTests.set(.english)
    let spec = MediaCardContextPreviewSpec.from(card: posterCard(), surface: .shelf)
    XCTAssertEqual(spec.aspect, .poster)
    XCTAssertEqual(spec.url?.absoluteString, posterCard().coverURL)
    // kino.pub's file without a worker, the worker's route for title 7 with one.
    let direct = posterCard().directCoverURL
    XCTAssertTrue(direct == "https://m.staticpop.net/poster/item/big/7.jpg"
                    || direct.contains("/img/poster/by/kinopub/7"), direct)
    XCTAssertEqual(spec.title, "Декстер: Воскрешение")
    // Language follows the process locale; accept either localisation of Drama.
    XCTAssertTrue(
      spec.subtitle == "2025 · Драма" || spec.subtitle == "2025 · Drama",
      "unexpected subtitle \(spec.subtitle ?? "nil")"
    )
    XCTAssertGreaterThan(spec.preferredSize.height, spec.artSize.height)
  }

  func testArtDisplaySizeHugsBitmapWithoutLetterbox() {
    let spec = MediaCardContextPreviewSpec(
      url: nil, aspect: .poster, title: "T", subtitle: "2024 · Drama"
    )
    // Narrower than 2:3 → width shrinks inside the max box (no side gutters).
    let hugged = spec.artDisplaySize(forImageSize: CGSize(width: 400, height: 700))
    XCTAssertEqual(hugged.height, 420, accuracy: 0.5)
    XCTAssertLessThan(hugged.width, 280)
    XCTAssertEqual(hugged.width / hugged.height, 400.0 / 700.0, accuracy: 0.01)
    // Wider than 2:3 → height shrinks.
    let wide = spec.artDisplaySize(forImageSize: CGSize(width: 600, height: 700))
    XCTAssertEqual(wide.width, 280, accuracy: 0.5)
    XCTAssertLessThan(wide.height, 420)
  }

  func testContinuePeekHintForReasons() {
    XCTAssertEqual(
      HomeCatalog.continuePeekHint(for: .bookmarked(Date())),
      String(localized: "Bookmarked")
    )
    XCTAssertEqual(
      HomeCatalog.continuePeekHint(for: .unfinished),
      String(localized: "Left Unfinished")
    )
    XCTAssertEqual(
      HomeCatalog.continuePeekHint(for: .watched(Date())),
      String(localized: "Left Unfinished")
    )
    XCTAssertNil(HomeCatalog.continuePeekHint(for: .released(Date())))
  }

  // MARK: Picture links (Sasha 2026-12-11: «пропало опять в меню ссылка» in the Release app)

  /// The CW card menu keeps its picture URL rows whenever they are enabled, after
  /// «Сменить изображения», and «Hide» reads as a translated row.
  func testContinueWatchingMenuKeepsImageURLRows() {
    let entries = MediaCardContextMenus.entries(
      for: seriesCard(),
      onPlay: {},
      onHide: {},
      onChangeImages: {},
      onOpenImageURL: { _ in },
      showsImageURLs: true
    )
    let ids = entries.map(\.id)
    XCTAssertTrue(ids.contains("debug-image-url-0"), "picture link rows dropped: \(ids)")
    XCTAssertLessThan(ids.firstIndex(of: "change-images") ?? .max,
                      ids.firstIndex(of: "debug-image-url-0") ?? .min)
    let hide = entries.compactMap { entry -> MediaCardContextAction? in
      if case .action(let action) = entry, action.id == "hide" { return action }
      return nil
    }.first
#if os(tvOS)
    XCTAssertEqual(hide?.title, "Menu_RemoveFromQueue".localized)
#else
    XCTAssertEqual(hide?.title, String(localized: "Remove from Continue Watching"))
#endif
    XCTAssertNotEqual(hide?.title, "Hide")
  }

  /// The rows are not a DEBUG-only thing: the admin's Release build shows them too.
  func testImageURLRowsFollowAdminTokenOutsideDebug() {
#if DEBUG
    XCTAssertTrue(MediaCardContextMenus.imageURLRowsEnabled)
#elseif !os(tvOS)
    XCTAssertEqual(MediaCardContextMenus.imageURLRowsEnabled, WorkerImageAdminTokenStore.isConfigured)
#endif
    let off = MediaCardContextMenus.entries(for: seriesCard(), onOpenImageURL: { _ in }, showsImageURLs: false)
    XCTAssertFalse(off.contains { $0.id.hasPrefix("debug-image-url") })
  }
}

/// The cover language a test wants, for this process only. On the Mac the test host has the
/// viewer's own preferences file: a value written there stayed «English» when a run was
/// stopped midway, and iCloud took it to their other devices. The launch-argument domain is
/// read first and never saved.
enum CoverLanguageForTests {
  static func set(_ language: CoverArtworkLanguage?) {
    let defaults = UserDefaults.standard
    var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    arguments[CoverArtworkPreferences.languageKey] = language?.rawValue
    defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
    defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
  }
}
