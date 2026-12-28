//
//  TVPosterCoverTests.swift
//  PiraticTests
//
//  A cover is the art the recipe promised, whatever its title or its year and whichever cell it
//  landed in. A lockup with a *system* footer splits the height of its cell between the art and
//  the footer, and the footer's second line collapsed in some cells and not in others (a grid
//  scrolled 40 rows: 28 of 99 covers one line with 421 pt of art and no year; the detail
//  fixture: 384 pt in one cover, 424 in the next). So no lockup has a footer: a rail's cover has
//  no caption (`.never`), a grid's has `TVPageCaptionView` — two lines that are there because
//  they are drawn, under an art that does not know about them.
//

#if os(tvOS)
import PiraticMedia
import PiraticUI
import TVUIKit
import UIKit
import XCTest
@testable import PiraticUI

@MainActor
final class TVPosterCoverTests: XCTestCase {

  private var window: UIWindow!

  override func setUp() async throws {
    try await super.setUp()
    window = try XCTUnwrap(TestWindow.make())
    window.isHidden = false
  }

  override func tearDown() async throws {
    TVPageCellMetrics.cancelPendingMeasurement()
    window.isHidden = true
    window = nil
    try await super.tearDown()
  }

  /// How far the art's width may differ from the recipe's. The lockup grows its art by a focus
  /// increase it computes itself, in whole points: 13 per side for a 282 pt content size on a
  /// 1080p simulator, 14 on the Apple TV 4K one (the one CI picks) — art 256 or 254. Height has
  /// no such slack: that is the one that grew by 37 pt.
  private let artWidthSlack: CGFloat = 2.5

  /// `recipe(kind:artWidth:)` returns an estimate on the first call and probes
  /// `TVPosterView` ~0.2 s later — a press on the Search grid keyboard must not
  /// build a poster. Do not call `recipe` again until `isMeasured`: each call
  /// resets the probe deadline and the estimate stays (art 370 pt high where
  /// the recipe promised 384; CI, 2026-10-28).
  private func measuredRecipe(caption: TVPageCaption) async throws -> TVPageCellRecipe {
    // Only the last width asked for is measured, and the app's own page behind the tests asks
    // for its own at launch: ask again, no sooner than a measurement takes.
    for _ in 0..<10 where !TVPageCellMetrics.isMeasured(kind: .poster, artWidth: 256, caption: caption) {
      _ = TVPageCellMetrics.recipe(kind: .poster, artWidth: 256, caption: caption)
      try await Task.sleep(nanoseconds: 500_000_000)
    }
    XCTAssertTrue(
      TVPageCellMetrics.isMeasured(kind: .poster, artWidth: 256, caption: caption),
      "TVPosterView probe never ran for caption \(caption)"
    )
    return TVPageCellMetrics.recipe(kind: .poster, artWidth: 256, caption: caption)
  }

  private let entries: [(title: String, year: Int?)] = [
    ("Дальше от дома", 2023), ("The Old Man", nil), ("Х", nil),
    ("A title long enough to run out of room under any lockup, and then some", 1999), ("Wayne", 2019)
  ]

  /// A row of covers, laid out in cells of the recipe's envelope, with the art arrived.
  private func row(caption: TVPageCaption) async throws -> (cells: [TVPageLockupPosterCell], recipe: TVPageCellRecipe) {
    let recipe = try await measuredRecipe(caption: caption)
    var cells: [TVPageLockupPosterCell] = []
    for (index, entry) in entries.enumerated() {
      let cell = TVPageLockupPosterCell(frame: CGRect(x: 40 + CGFloat(index) * 320, y: 100,
                                                      width: recipe.itemSize.width, height: recipe.itemSize.height))
      window.addSubview(cell)
      cell.configure(card: MediaCard(id: index, posterURL: "", title: entry.title, year: entry.year),
                     recipe: recipe, caption: caption)
      cells.append(cell)
    }
    window.layoutIfNeeded()
    // The art is handed to the lockup on the next main-queue turn (`TVUIKitDeferredPosterView`).
    try await Task.sleep(nanoseconds: 600_000_000)
    window.layoutIfNeeded()
    return (cells, recipe)
  }

  /// The picture handed over before the cell had its first layout pass: Search opened again builds
  /// its grid while the page is still coming in, and covers from memory do not wait for it. The
  /// lockup left no focus room, so such covers were drawn as large as with focus, over their
  /// captions, until the remote had been on them (Sasha, 2026-12-27).
  func testAPictureThatComesBeforeTheFirstLayoutLeavesTheFocusRoom() async throws {
    let recipe = try await measuredRecipe(caption: .always)
    let cell = TVPageLockupPosterCell(frame: CGRect(origin: CGPoint(x: 40, y: 100), size: recipe.itemSize))
    cell.configure(card: MediaCard(id: 1, posterURL: "", title: "Wayne", year: 2019), recipe: recipe, caption: .always)
    try await Task.sleep(nanoseconds: 100_000_000)
    XCTAssertNotNil(cell.posterView.image)
    XCTAssertEqual(cell.posterView.bounds.size, .zero, "laid out already: the test proves nothing")
    window.addSubview(cell)
    window.layoutIfNeeded()
    let art = cell.posterView.imageView.bounds.size
    XCTAssertEqual(art.width, recipe.artSize.width, accuracy: artWidthSlack)
    XCTAssertEqual(art.height, recipe.artSize.height, accuracy: artWidthSlack)
  }

  /// A page is drawn before its cells are measured. Wide cards were estimated with no room to
  /// grow, so people stood squashed in Search until the measurement, a fifth of a second later.
  func testAWideCardStandsAtItsSizeBeforeItIsMeasured() async throws {
    for (kind, width) in [(TVPageCellKind.infoCard, CGFloat(417)), (.card, 543), (.card, 620), (.titleRow, 811)] {
      let estimate = TVPageCellMetrics.recipe(kind: kind, artWidth: width, caption: .always)
      XCTAssertFalse(TVPageCellMetrics.isMeasured(kind: kind, artWidth: width, caption: .always))
      for _ in 0..<10 where !TVPageCellMetrics.isMeasured(kind: kind, artWidth: width, caption: .always) {
        _ = TVPageCellMetrics.recipe(kind: kind, artWidth: width, caption: .always)
        try await Task.sleep(nanoseconds: 500_000_000)
      }
      XCTAssertTrue(TVPageCellMetrics.isMeasured(kind: kind, artWidth: width, caption: .always))
      let measured = TVPageCellMetrics.recipe(kind: kind, artWidth: width, caption: .always)
      XCTAssertEqual(estimate.itemSize.width, measured.itemSize.width, accuracy: 4, "\(kind)")
      XCTAssertEqual(estimate.itemSize.height, measured.itemSize.height, accuracy: 4, "\(kind)")
      XCTAssertEqual(estimate.artInsets.top, measured.artInsets.top, accuracy: 2, "\(kind)")
    }
  }

  /// With every caption there is: the footer is whatever it comes out as — a line, two, one
  /// that collapsed — and the art does not care.
  func testEveryCoverOfARowIsTheArtTheRecipePromised() async throws {
    for caption in [TVPageCaption.never, .always] {
      let (cells, recipe) = try await row(caption: caption)
      for (cell, entry) in zip(cells, entries) {
        let art = cell.posterView.contentView.frame
        let who = "\(caption) \(entry.title) (\(entry.year.map(String.init) ?? "no year"))"
        XCTAssertEqual(art.width, recipe.artSize.width, accuracy: artWidthSlack, who)
        XCTAssertEqual(art.height, recipe.artSize.height, accuracy: 1, "\(who): the art grew or shrank")
        cell.removeFromSuperview()
      }
    }
  }



  // MARK: Captions follow the shape

  /// A rail names the focused cover (Sasha, 2026-12-26) and a grid names every one — whatever
  /// the call site says nothing about.
  func testRailsNameTheFocusedCoverAndGridsNameEveryCover() {
    let card = MediaCard(id: 1, posterURL: "", title: "A")
    XCTAssertEqual(TVPageSection.posters(id: "r", title: nil, cards: [card]).caption, .onFocus)
    XCTAssertEqual(TVPageSection.posters(id: "g", title: nil, flow: .grid, cards: [card]).caption, .always)
    XCTAssertEqual(TVPageSection.posters(id: "s", title: nil, caption: .always, cards: [card]).caption, .always,
                   "search's shelves say so themselves")
  }

  /// A genre named the same in both languages, so the caption does not depend on the
  /// simulator's.
  private static func genre(_ name: String) -> Genre {
    Genre(id: name, domain: .video, name: LocalizedName(en: name, ru: name))
  }

  /// Under a cover: how many episodes of a followed series are left, else `Год Жанр`
  /// / `2019–2024 Жанр`, else nothing — the caption keeps its second line anyway.
  func testTheLineUnderACover() {
    let year = MediaCard(id: 1, posterURL: "", title: "A", year: 2019)
    let movie = MediaCard(id: 5, posterURL: "", title: "M", year: 2019, genres: [Self.genre("Боевик")])
    let ended = MediaCard(id: 6, posterURL: "", title: "S", isSeries: true, year: 2019,
                          yearEnd: 2024, genres: [Self.genre("Драма")])
    let ongoing = MediaCard(id: 7, posterURL: "", title: "O", isSeries: true, year: 2026,
                            genres: [Self.genre("Драма")])
    let followed = MediaCard(id: 2, posterURL: "", title: "B", year: 2019, unwatchedEpisodes: 3)
    let caughtUp = MediaCard(id: 3, posterURL: "", title: "C", unwatchedEpisodes: 0)
    let bare = MediaCard(id: 4, posterURL: "", title: "D")
    XCTAssertEqual(TVPageLockupPosterCell.posterSubtitle(for: year, caption: .always), "2019")
    XCTAssertEqual(TVPageLockupPosterCell.posterSubtitle(for: movie, caption: .always), "2019 Боевик")
    XCTAssertEqual(TVPageLockupPosterCell.posterSubtitle(for: ended, caption: .always), "2019–2024 Драма")
    XCTAssertEqual(TVPageLockupPosterCell.posterSubtitle(for: ongoing, caption: .always), "2026 Драма")
    XCTAssertEqual(TVPageLockupPosterCell.posterSubtitle(for: followed, caption: .always),
                   EpisodesLeftText(3)?.formatted(), "what is left beats the year")
    XCTAssertNil(TVPageLockupPosterCell.posterSubtitle(for: caughtUp, caption: .always))
    XCTAssertNil(TVPageLockupPosterCell.posterSubtitle(for: bare, caption: .always))
    XCTAssertNil(TVPageLockupPosterCell.posterSubtitle(for: followed, caption: .onFocus), "a rail says the name alone")
  }

  // MARK: The caption under a cover

  /// The envelope of a captioned cover is the bare cover's, the air under the art and two lines
  /// of the caption — the grid's rows keep the pitch they always had (510 pt at a 256 art), and
  /// the lockup is exactly the bare cover.
  func testACaptionedRecipeIsTheBareCoverPlusTwoLines() async throws {
    let bare = try await measuredRecipe(caption: .never)
    let captioned = try await measuredRecipe(caption: .always)
    let lines = TVPageCaptionView.height(category: TVPageCellMetrics.contentSizeCategory)
    XCTAssertEqual(captioned.captionHeight, lines)
    XCTAssertEqual(captioned.itemSize.height, bare.itemSize.height + TVPageLockupPosterCell.footerGap + lines)
    XCTAssertEqual(captioned.lockupHeight, bare.itemSize.height)
    XCTAssertEqual(captioned.artSize, bare.artSize)
    XCTAssertEqual(captioned.posterContentSize, bare.posterContentSize)
    XCTAssertEqual(bare.captionHeight, 0)
  }

  /// The name of a rail's focused cover costs the page nothing: the envelope is a bare cover's,
  /// and the line under the grown cover ends above the next row's title.
  func testANameOnFocusTakesNoRoomAndFitsTheGapUnderTheRow() async throws {
    let bare = try await measuredRecipe(caption: .never)
    let (cells, recipe) = try await row(caption: .onFocus)
    XCTAssertEqual(recipe, bare)
    let line = TVPageCaptionView.lineHeight(category: TVPageCellMetrics.contentSizeCategory)
    for (cell, entry) in zip(cells, entries) {
      let caption = cell.captionView
      XCTAssertFalse(caption.isHidden, entry.title)
      XCTAssertEqual(caption.alpha, 0, "\(entry.title): there at rest")
      XCTAssertEqual(caption.titleText, entry.title)
      XCTAssertNil(caption.detailText, entry.title)
      XCTAssertEqual(caption.bounds.height, line, accuracy: 0.5, entry.title)
      let artBottom = recipe.artInsets.top + recipe.artSize.height
      XCTAssertEqual(caption.frame.minY, artBottom + TVPageLockupPosterCell.footerGap, accuracy: 1, entry.title)
      caption.setFocusedLook(drop: cell.focusDrop)
      XCTAssertLessThanOrEqual(caption.frame.maxY, artBottom + TVHIGGrid.titledRowGap, "\(entry.title): on the next title")
      cell.removeFromSuperview()
    }
    XCTAssertEqual(TVPageLayout.rowGapUnderCovers(focusDrop: recipe.focusDrop), TVHIGGrid.titledRowGap)
  }

  /// Settings › Appearance › Posters: other words in the same places, the poster as it was.
  func testTheViewersLookChangesWordsNotSizes() async throws {
    let recipe = try await measuredRecipe(caption: .onFocus)
    let rated = MediaCard(id: 1, posterURL: "", title: "A", year: 2019)
      .withScores(MediaScores(imdb: 8.4, imdbVotes: 900, kinopoisk: 8.1, kinopoiskVotes: 500))
    let unrated = MediaCard(id: 2, posterURL: "", title: "B", year: 2019)
    let cell = TVPageLockupPosterCell(frame: CGRect(origin: CGPoint(x: 100, y: 100), size: recipe.itemSize))
    window.addSubview(cell)
    defer { cell.removeFromSuperview() }

    cell.configure(card: rated, recipe: recipe, caption: .onFocus,
                   look: TVPosterLook(caption: .scores, captionMoment: .always))
    window.layoutIfNeeded()
    let lockup = cell.posterView.frame
    XCTAssertTrue(cell.captionView.titleText?.contains("8.4") == true, cell.captionView.titleText ?? "nil")
    XCTAssertTrue(cell.captionView.titleText?.contains("8.1") == true, cell.captionView.titleText ?? "nil")
    XCTAssertEqual(cell.captionView.alpha, 1, "asked for at rest too")
    XCTAssertTrue(cell.ratingChip.isHidden)
    cell.resetStaleFocusAppearance()
    XCTAssertEqual(cell.captionView.alpha, 1, "the focus passed by")

    cell.configure(card: unrated, recipe: recipe, caption: .onFocus,
                   look: TVPosterLook(caption: .scores))
    XCTAssertEqual(cell.captionView.titleText, "B", "no scores: the name")
    XCTAssertEqual(cell.captionView.alpha, 0)
    cell.configure(card: unrated, recipe: recipe, caption: .onFocus, look: TVPosterLook(badge: .scores))
    XCTAssertTrue(cell.ratingChip.isHidden, "an empty plate")

    cell.configure(card: rated, recipe: recipe, caption: .onFocus,
                   look: TVPosterLook(badge: .scores, badgeMoment: .always))
    window.layoutIfNeeded()
    XCTAssertEqual(cell.captionView.titleText, "A")
    XCTAssertEqual(cell.ratingChip.alpha, 1)
    let two = cell.ratingChip.bounds.height
    cell.configure(card: rated, recipe: recipe, caption: .onFocus,
                   look: TVPosterLook(badge: .star, badgeMoment: .always))
    window.layoutIfNeeded()
    XCTAssertGreaterThan(two, cell.ratingChip.bounds.height * 1.5, "two scores stand one under another")

    cell.configure(card: rated, recipe: recipe, caption: .onFocus, look: TVPosterLook(caption: .none, badge: .scores))
    XCTAssertTrue(cell.captionView.isHidden)
    XCTAssertFalse(cell.ratingChip.isHidden)
    XCTAssertEqual(cell.ratingChip.alpha, 0, "waits for the focus")

    cell.configure(card: rated, recipe: recipe, caption: .onFocus, look: TVPosterLook())
    window.layoutIfNeeded()
    XCTAssertEqual(cell.captionView.titleText, "A")
    XCTAssertTrue(cell.ratingChip.isHidden)
    XCTAssertEqual(cell.posterView.frame, lockup)
  }

  /// The badge's piece of the picture that fills the poster.
  func testTheBadgeShowsThePieceItCovers() throws {
    let host = CGSize(width: 260, height: 390)
    let frame = CGRect(x: 130, y: 0, width: 130, height: 39)
    XCTAssertEqual(TVPageRatingChip.piece(of: CGSize(width: 520, height: 780), filling: host, under: frame),
                   CGRect(x: 0.5, y: 0, width: 0.5, height: 0.1))
    // Twice as wide as the poster: a quarter is cut off on each side.
    XCTAssertEqual(TVPageRatingChip.piece(of: CGSize(width: 520, height: 390), filling: host, under: frame),
                   CGRect(x: 0.5, y: 0, width: 0.25, height: 0.1))
    XCTAssertNil(TVPageRatingChip.piece(of: .zero, filling: host, under: frame))
  }

  func testTheBlurIsSmallOpaqueAndDark() throws {
    let white = UIGraphicsImageRenderer(size: CGSize(width: 260, height: 390)).image { context in
      UIColor.white.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 260, height: 390))
    }
    let blur = try XCTUnwrap(TVPosterFrost.blurred(white)?.cgImage)
    XCTAssertEqual(blur.width, 40)
    XCTAssertEqual(blur.height, 60)
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    context?.draw(blur, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    XCTAssertEqual(pixel[3], 255)
    XCTAssertLessThan(pixel[0], 140, "white digits over a white poster")
    XCTAssertGreaterThan(pixel[0], 110)
  }

  /// A grid keeps its names; the scores take the year's line, not the episode count's.
  func testScoresInAGridTakeTheYearsLine() async throws {
    let recipe = try await measuredRecipe(caption: .always)
    let scores = MediaScores(imdb: 8.4, imdbVotes: 900)
    let cell = TVPageLockupPosterCell(frame: CGRect(origin: .zero, size: recipe.itemSize))
    let look = TVPosterLook(caption: .scores)
    cell.configure(card: MediaCard(id: 1, posterURL: "", title: "A", year: 2019).withScores(scores),
                   recipe: recipe, caption: .always, look: look)
    XCTAssertEqual(cell.captionView.titleText, "A")
    XCTAssertTrue(cell.captionView.detailText?.contains("8.4") == true)
    cell.configure(card: MediaCard(id: 2, posterURL: "", title: "B", year: 2019, unwatchedEpisodes: 3).withScores(scores),
                   recipe: recipe, caption: .always, look: look)
    XCTAssertEqual(cell.captionView.detailText, EpisodesLeftText(3)?.formatted())
  }

  /// A person's titles say the part under the year: one line more, the cover as it was.
  func testAPartAddsOneLineUnderTheSameCover() async throws {
    let two = try await measuredRecipe(caption: .always)
    let three = try await measuredRecipe(caption: .alwaysWithPart)
    let line = TVPageCaptionView.lineHeight(category: TVPageCellMetrics.contentSizeCategory)
    XCTAssertEqual(three.captionHeight, two.captionHeight + line)
    XCTAssertEqual(three.itemSize.height, two.itemSize.height + line)
    XCTAssertEqual(three.lockupHeight, two.lockupHeight)
    XCTAssertEqual(three.artSize, two.artSize)
  }

  func testAPartTakesTheYearsLineWhenThereIsNoYear() {
    let caption = TVPageCaptionView()
    let category = TVPageCellMetrics.contentSizeCategory
    caption.configure(title: "A", detail: "2019", part: "Producer", lines: 3, category: category)
    XCTAssertEqual(caption.detailText, "2019")
    XCTAssertEqual(caption.partText, "Producer")
    caption.configure(title: "A", detail: nil, part: "Producer", lines: 3, category: category)
    XCTAssertEqual(caption.detailText, "Producer")
    XCTAssertNil(caption.partText)
    caption.configure(title: "A", detail: "2019", category: category)
    XCTAssertNil(caption.partText)
  }

  /// Every captioned cover of a row has its two lines, at one place under its art, and no
  /// footer of the lockup's own — a title with no year included.
  func testEveryCaptionedCoverHasTwoLinesUnderItsArt() async throws {
    let (cells, recipe) = try await row(caption: .always)
    for (cell, entry) in zip(cells, entries) {
      let who = "\(entry.title) (\(entry.year.map(String.init) ?? "no year"))"
      XCTAssertNil(cell.posterView.footerView, "\(who): the lockup has a footer of its own")
      XCTAssertFalse(cell.captionView.isHidden, who)
      XCTAssertEqual(cell.captionView.titleText, entry.title, who)
      XCTAssertEqual(cell.captionView.detailText, entry.year.map(String.init), who)
      let art = cell.posterView.contentView.convert(cell.posterView.contentView.bounds, to: cell)
      XCTAssertEqual(cell.captionView.frame.minY, art.maxY + TVPageLockupPosterCell.footerGap, accuracy: 1, who)
      XCTAssertEqual(cell.captionView.frame.height, recipe.captionHeight, accuracy: 0.5, who)
      XCTAssertEqual(cell.captionView.frame.width, recipe.artSize.width, accuracy: 0.5, who)
      XCTAssertEqual(cell.captionView.frame.width, art.width, accuracy: artWidthSlack, who)
      XCTAssertLessThanOrEqual(cell.captionView.frame.maxY, cell.bounds.height + 0.5, "\(who): hangs out of its cell")
      cell.removeFromSuperview()
    }
  }

  /// Rows of captioned covers stand as far apart as rows of stills, caption to art, and the
  /// caption of a grown cover still ends above the next row's art (Sasha, 2026-12-26).
  func testACaptionedGridsRowsStandAsStillsDo() async throws {
    let (cells, recipe) = try await row(caption: .always)
    let gap = TVPageLayout.captionedGridRowGap(recipe)
    let nextArt = recipe.itemSize.height + gap + recipe.artInsets.top
    for cell in cells {
      XCTAssertEqual(nextArt - cell.captionView.frame.maxY, TVPageLayout.captionedRowGap, accuracy: 1.5)
      cell.captionView.setFocusedLook(drop: cell.focusDrop)
      XCTAssertLessThan(cell.captionView.frame.maxY, nextArt - 20)
      cell.removeFromSuperview()
    }
  }

  /// A cell is dequeued again and again as a grid scrolls, with a cover of another shape each
  /// time. Nothing it showed before may change the art or the caption it shows now.
  func testReusedCellsKeepTheirArtAndTheirTwoLines() async throws {
    let captioned = try await measuredRecipe(caption: .always)
    let bare = try await measuredRecipe(caption: .never)
    var cells: [TVPageLockupPosterCell] = []
    for index in 0..<6 {
      let cell = TVPageLockupPosterCell(frame: CGRect(x: 40 + CGFloat(index) * 300, y: 100,
                                                      width: captioned.itemSize.width, height: captioned.itemSize.height))
      window.addSubview(cell)
      cells.append(cell)
    }
    for round in 0..<12 {
      for (index, cell) in cells.enumerated() {
        let id = round * 10 + index
        let withCaption = (round + index) % 4 != 3
        let recipe = withCaption ? captioned : bare
        cell.prepareForReuse()
        cell.frame.size = recipe.itemSize
        cell.configure(card: MediaCard(id: id, posterURL: "", title: "Cover \(id)",
                                       year: id % 5 == 0 ? nil : 1990 + id % 30, unwatchedEpisodes: id % 7 == 0 ? id % 4 + 1 : nil),
                       recipe: recipe, caption: withCaption ? .always : .never)
      }
      window.layoutIfNeeded()
      try await Task.sleep(nanoseconds: 150_000_000)
      window.layoutIfNeeded()
      for (index, cell) in cells.enumerated() {
        let withCaption = (round + index) % 4 != 3
        let who = "round \(round) cell \(index) captioned=\(withCaption)"
        XCTAssertEqual(cell.posterView.contentView.frame.height, captioned.artSize.height, accuracy: 1, "\(who): the art grew")
        XCTAssertEqual(cell.captionView.isHidden, !withCaption, who)
        if withCaption { XCTAssertEqual(cell.captionView.frame.height, captioned.captionHeight, accuracy: 0.5, who) }
      }
    }
  }

  /// The caption follows the cover down when it grows, and back.
  func testTheCaptionDropsWithTheCover() {
    let caption = TVPageCaptionView()
    caption.configure(title: "A", detail: "2019", category: TVPageCellMetrics.contentSizeCategory)
    caption.setFocusedLook(drop: 20)
    XCTAssertEqual(caption.transform.ty, 20, accuracy: 0.01)
    caption.resetToRest()
    XCTAssertTrue(caption.transform.isIdentity)
    caption.resetToRest(reveals: true)
    XCTAssertEqual(caption.alpha, 0, "an .onFocus caption is not there at rest")
  }

  /// The first grid of a width is laid out on an estimate; the measured recipe after it can be
  /// exactly as wide. The caption has room to drop on both, and the cell takes the measured one.
  func testTheCaptionHasRoomToDropBeforeAndAfterTheMeasurement() async throws {
    let estimate = TVPageCellMetrics.recipe(kind: .poster, artWidth: 243, caption: .always)
    XCTAssertGreaterThan(estimate.posterContentSize.height, estimate.artSize.height + 10)

    let measured = try await measuredRecipe(caption: .always)
    var stale = measured
    stale.posterContentSize = stale.artSize
    stale.itemSize.height -= 14
    let cell = TVPageLockupPosterCell(frame: CGRect(origin: .zero, size: stale.itemSize))
    cell.configure(card: MediaCard(id: 1, posterURL: "", title: "A"), recipe: stale, caption: .always)
    XCTAssertEqual(cell.focusDrop, 0)
    let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
    attributes.size = measured.itemSize
    cell.apply(attributes)
    XCTAssertGreaterThan(cell.focusDrop, 10)
    XCTAssertEqual(cell.posterView.contentSize.height, measured.posterContentSize.height, accuracy: 0.5)
  }

  /// A title wider than its line scrolls while focused; one that fits stays put.
  func testOnlyATitleThatDoesNotFitScrolls() {
    let line = TVPageMarqueeLine(frame: CGRect(x: 0, y: 0, width: 256, height: 37))
    line.font = TVPageCaptionView.font(category: TVPageCellMetrics.contentSizeCategory)
    line.text = "Короткое"
    line.startScrolling()
    XCTAssertFalse(line.isScrolling)
    line.text = "A title long enough to run out of room under any lockup, and then some"
    line.startScrolling()
    XCTAssertTrue(line.isScrolling)
    line.stopScrolling()
    XCTAssertFalse(line.isScrolling)
  }

  func testNoCoverHasAFooterToTakeHeightFromItsArt() async throws {
    for caption in [TVPageCaption.never, .always] {
      let (cells, _) = try await row(caption: caption)
      for cell in cells {
        XCTAssertNil(cell.posterView.title)
        XCTAssertNil(cell.posterView.subtitle)
        XCTAssertNil(cell.posterView.footerView, "\(caption)")
        cell.removeFromSuperview()
      }
    }
  }
}
#endif
