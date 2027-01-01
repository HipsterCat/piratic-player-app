# The detail page — engineering notes

On Apple TV, a catalogue card held in focus for five continuous seconds can warm one
kino.pub detail response. The title page uses the same shared read for its first frame and
normal load. Moving focus before the dwell expires cancels the scheduled request.

How the title page is built and why. The short rules are in [AGENTS.md](../../AGENTS.md#the-detail-page); what each row shows is [docs/product/detail-sections.md](../product/detail-sections.md); open work is the Asana task [Страница тайтла](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221026253596261).

- **tvOS backdrop: interim, to be redone — not a design** (Sasha, 2026-10-11: "это все
  переделывать надо… костыль на костыле без разбора в апишках", tolerable for now). Do not
  read the current shape as the desired one, do not defend it, and do not build on it before
  Sasha's pass with reference apps that did read the documentation. What is decided:
  - The picture is **not in the scroll** — one full-screen backdrop behind the content, the
    content changes over it (Sasha, overruling the 2026-09-27 "artwork is part of the hero").
    The hero and the sections stay one scroll and one focus graph.
  - Sasha will supply mean colours / gradients per title and wants them crossfaded, Apple-style.
  What is merely there now (`PageBackdrop` in PiraticUI, `Route.backdrop`): a stage around the
  tab view showing the picture of the selected tab's top route; the title's page publishes it;
  the hero reports focus in the sections (`pageBackdropDetails`) and the picture fades out to
  the system background there. Rejected on the way, with Sasha's reasons: a lifecycle-claimed
  backdrop (wrong title a few levels deep, late fade on Back), an opaque dark panel in the
  scroll ("moving fixed background", black in the light appearance), `.regularMaterial` over
  the picture (dirty grey in light). Facts measured on the way, not rules: on a tvOS pop the
  page beneath appears ~0.1 s after Menu, the leaving page disappears ~0.5 s later, a stack's
  root never re-appears, `isPresented` drops when a page is covered and never fires back.
  iOS and macOS are untouched: the artwork is the hero's `.background` and scrolls away.
- **Prose in the hero has no chrome at rest.** On tvOS the synopsis is always a `.borderless`
  button, and Select on that button opens the info popup. Do not add `.focusable()` on it: the
  wrapper takes the focus and Select never presses the button, so the popup never opens (Sasha,
  2026-10-01). `.card` is for fact containers — it draws a platter at rest and read as a second
  focus next to Play.
- **Play is the entry focus, by name.** `defaultFocus(priority: .userInitiated)` on the first
  landing only; after Play (or Follow-primary) has held focus the priority is `.automatic`,
  or a later body pass steals from More back to Play and rebuilds an open `…` Menu. The
  synopsis stays out of the focus chain until that entry lands — otherwise it is the topmost
  focusable and steals open. Unlocking it (or inserting it when plot/ratings/trailer arrive)
  puts a Button above Play; if focus jumps there, the hero returns it to the action — a later
  Up from Play is a real move and stands. Down from the synopsis returns to Play via separate
  `.focusSection()`s on the plot column and the action row — **never** by `.disabled`-ing
  Trailer / Bookmark / More to steer the remote. That left those controls dim forever whenever
  `@FocusState` lagged the visual focus, and a disabled `Menu` cannot open bookmarks
  (Sasha, 2026-10-01). Coming back from the player the hero claims the same entry control
  again — Follow when it leads, else Play, Replay included — because the row usually changed
  under the control that had focus (Sasha, 2026-10-03).
- **The rows under «Трейлеры и видео» wait for its answer** (iOS, iPadOS, macOS; not tvOS).
  `MediaItemModel.videosPlace` is `unknown` / `assumed` / `coming` / `absent`. Unknown: the rows are
  laid out at opacity 0, so scroll anchors work, for at most `videosWaitLimit` (0.25 s of a free main thread) after they
  are first laid out. No answer by then: `assumed`, blank cards of the rail's own height with the
  rows drawn under them, because almost every title has videos. Coming: the same blank cards until
  the first video is ready. TMDB settles it (`onNeeds`), not the 2 s early step. A series known only
  from TMDB holds its seasons' place the same way (`kinopubEpisodesPending`). Three cases still
  move the rows: a title with no videos whose sources were slow closes the held place once (at the
  latest when the sources' own deadlines pass, 15 s for TMDB), so does one whose every candidate
  turned out removed (about 1 title in 200), and an animated title whose only trailers come with
  its characters opens one.
- **Detail page UI tests run on fixtures.** `-PIRATICDetailFixture <name>` (DEBUG, tvOS) makes
  the root a stack of local titles served by stand-ins for the API, TMDB and the player
  (`DetailFixture.swift`); `TVDetailPageUITests` walks them with the remote and CI prints the
  screenshots into the tvOS test job's log. `film` is the one with every row populated and local
  artwork, so a layout is looked at with no session and no network (`TVDetailLayoutUITests`).
  Companions: `-PIRATICFixtureRealArt YES` (the shelves' posters come over the network and are
  cached, as a signed-in session's do), `-PIRATICFixtureInTabs YES` (the stack sits under
  production's tab bar) and `-PIRATICSlowShelves <s>` (the shelves arrive late, while the hero
  holds focus). `-PIRATICLibraryFixture YES` is the same idea for the Library: the real page on a
  stand-in API listing twelve followed series (`LibraryFixture`, `TVDetailLayoutUITests`) — how the
  *Following* captions («2 серии») look, with no session. **Run it on both simulator runtimes, tvOS 27.2 and 26.5 — and once on an Apple TV 4K device that is not "(at 1080p)"** (scale 2; it is the first device CI picks, and a lockup computes its focus growth in whole points there: art 254 where 1080p reads 256) — they differ: on 26.5
  the poster art's focus bug above (and, before captions became ours, a system footer's height changed how tall art grew — see Troubleshooting).
- **On tvOS the title page is one `TVPage`** (2026-12-24; before that a non-scrolling page
  embedded in the hero's SwiftUI `ScrollView`). `MediaItemTVPage` builds it: the hero, the season
  rail, versions, trailers and the footer are `.hosted` sections (`TVPageHostedCell`, SwiftUI in a
  cell), the rest is `MediaItemTVSections.make` — the order and the content, as data. One
  collection scrolls it all, so the hero and the sections stay one scroll and one focus graph.
  A hosted root is its own SwiftUI graph: what it reads from the environment is written onto it in
  `MediaItemTVPage.wrap`, and the synopsis's `@FocusState` lives in `TVDetailHeroHost`. The hero's
  buttons are UIKit (`TVHeroActionRow`, one `UIButton` each; the words above them stay SwiftUI). The
  row names its entry control, Play or Follow when it leads: the hero's cell asks it (opening, Menu
  back), `HeroButtonRowGuide` leads to it (Up from the right), and until focus is in the row no
  other button of it takes focus. The row keeps focus when nobody pressed anything (a synopsis that
  arrives) and holds its buttons still while a menu is open. «+ ещё N» moves focus with `TVPageFocusRequest`. Two titled groups in one row are a `.strip`
  (`TVPageSection.groups`): one orthogonal section whose cell frames all come from
  `TVPageStripPlan`, group titles being non-focusable cells that dodge together and **stay on the
  page's side margin while any of their group is on screen** (`stickyShifts`: the *label* moves
  inside a group-wide cell — a cell that moved with it would be recycled once its frame left the
  screen, and the cell's own transform is the focus dodge). A strip can carry a heading of its own
  (`strip(id:title:groups:)`, *Similar*) with its groups' titles as subheadings
  (`TVPageGroup.isSubheading`); *Cast & Crew* is a heading over one untitled group of people. What each row says:
  [docs/product/detail-sections.md](../product/detail-sections.md). The SwiftUI sections it
  replaced are still there behind `FeatureFlags.tvDetailSections` (default on) until the page has
  been seen on a device — and are what iOS, iPadOS and macOS draw. **No SwiftUI scroll view
  above the cards:** to UIKit a SwiftUI button with focus *is* its scroll view's container, and as
  an ancestor of every lockup it made them all look focused (Troubleshooting).
- **Hero content is forced dark** (`.environment(\.colorScheme, .dark)` in `MediaItemHeroView`):
  tvOS follows the system appearance, and without the force light mode paints `Color.primary`
  black on dark artwork. Keep the scrim where the text is (bottom band, left edge); a stacked 0.92
  diagonal read as a black slab. What the hero does in light mode once the picture has faded is
  open — Asana: [Светлая тема на странице: текст hero](https://app.asana.com/1/1220948626756087/project/1221004574783280). (An older rule,
  "the scrim follows light/dark", contradicted this and was removed 2026-10-18.)
- **No page-wide hero state.** No fold flag, no wash, no chrome fade, no custom
  `ScrollTargetBehavior`. The focus engine scrolls the page. The one scroll the page asks for is
  back to the top when a hero control takes focus (`ScrollViewReader.scrollTo`), because the
  controls sit at the hero's bottom edge and the engine otherwise nudges the page to frame each
  one. The fold state it replaces changed one step after focus moved, so the snap worked from stale
  state, and every write re-ran the whole page body and every shelf under it.
- **The page body reads no focus.** Hero focus is observed inside `MediaItemHeroView`; the page
  passes the `@FocusState` binding down and reads nothing from it.
- **Lead with what can be played.** The cheapest path on a remote is `hero button → playable rail →
  everything else`. Episodes, parts and versions are a rail directly under the hero
  (trailers join it — not built yet, Asana: [Трейлеры как элементы playable rail](https://app.asana.com/1/1220948626756087/project/1221004574783280));
  the sections follow, in the order of [docs/product/detail-sections.md](../product/detail-sections.md).
  Ordering is by what the user can do now, not by entity type — a movie is not "the layout with the
  rail missing".
- **One playable rail *component*, not one section per content type.** Episode, trailer, part, version and extra
  share a shape (id, title, duration, image, source, progress, kind) and differ in one field, so
  they share a component. A trailer tile *is* an episode tile *is* a Continue Watching tile.
- Versions of one film (`subtype: multi`) are `PlaybackVariant`, never episodes — one rail each,
  never mixed. Why, and what the payload actually looks like: `PlaybackVariant.swift` and
  [piratic-watch `providers/kinopub/video.md`](https://github.com/HipsterCat/piratic-watch/blob/main/docs/player-app/providers/kinopub/video.md).
- Sections are data (kind + payload), empty ones simply absent, order defined in one place.
- "Related" renders through the same shelf component Home uses.
- 🔴 **A rule that depends on a title's type or genre lives in `MediaPresentationProfile`, never as
  an `if type == …` in a view** — written into one view it lands on the detail page and is missed on
  the poster, the card and the label beside it. *What* each kind shows is product, not architecture:
  [docs/product/media-presentation.md](../product/media-presentation.md).

## The first frame of a page opened by its id

`RouteDestination.openingCopy(for:)` is the one place every entrance goes through. Views that
draw a title's card note it in `ShownCards` (PiraticUI), and the page starts from that card: its
names, year, scores and the poster it drew. A new row, list or service page needs nothing of its
own as long as it draws `MediaCardView`, `CatalogMediaRow`, the banner or the tvOS cells; a new
kind of card view calls `ShownCards.shared.note(card)`. Do not add a stand-in per entrance: the
one for search alone left Иви's rows black (2026-12-25).

The hero lays out for a wide picture until it is known that there is none
(`MediaItemHeroView.expectsPicture`): a 404, or every ask again failed. Only then does the poster
stand on the right (Sasha, 2026-12-26). Meanwhile the poster's colours fill the band.

The name does not wait for the logo longer than `TitleLogoSession.nameGrace`.
