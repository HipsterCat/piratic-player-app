# Measuring scroll, hitch and artwork

A repeatable way to put numbers on the lag around Home scrolling and backdrops.
Research that led here: [docs/research/performance.md](../research/performance.md).
This file is the playbook. Numbers in the results table are evidence, not product rules.

**Always label the machine.** Simulator hitch ratios are not device hitch ratios. An
Apple TV 4K 1st gen and an M4 Mac are different instruments.

## 1. Build Release

Instruments and `xctrace` are only honest on a Release binary. Debug keeps the
debug dylibs, disables some inlining, and inflates hitch time.

```bash
xcodebuild \
  -project Piratic.xcodeproj \
  -scheme Piratic \
  -configuration Release \
  -destination 'platform=tvOS Simulator,name=Apple TV' \
  -skipMacroValidation \
  CODE_SIGNING_ALLOWED=NO \
  build
```

Destinations that matter:

| What you are measuring | Destination |
| --- | --- |
| Apple TV 4K (device) | `platform=tvOS,name=Apple TV 4K` (or the device UDID) |
| Apple TV simulator | `platform=tvOS Simulator,name=Apple TV` — **label as simulator** |
| iPhone | `platform=iOS,name=iPhone …` |
| iPhone simulator | `platform=iOS Simulator,name=iPhone 17 Pro` |
| Mac | `platform=macOS,arch=arm64` |

UI performance tests (`PerformanceUITests`) run in **Debug** on purpose: the
fixture roots (`-PIRATICTemplatesGallery`, `-PIRATICDetailFixture`) compile out
of Release. Use them for a CI / simulator baseline. Repeat the same walks in
Instruments on a Release device build with a real session.

## 2. Signposts

Subsystem **`com.soda.piratic.perf`**. Zero cost unless a recording or an
`XCTOSSignpostMetric` is attached (`OSSignposter.isEnabled`).

| Category | Interval name | What it covers | Where |
| --- | --- | --- | --- |
| `artwork` | `artwork.request` | Nuke fetch + decode. End message: `tier pxWxH bytesB` (`memory` / `disk` / `network` / `full` if no target size) | `Artwork.tracedResponse` |
| `artwork` | `artwork.display` | Event: the bitmap was assigned to a view | `Artwork.noteDisplayed` |
| `hero` | `hero.page` | Home hero turned to another title (tvOS `TVPageHeroBackdropView`, iOS/Mac pager) | `TVPageHero.swift`, `HomeHeroCarousel.swift` |
| `hero` | `hero.backdrop` | tvOS title-page backdrop load + crossfade | `PageBackdropHost.show` |
| `scroll` | `scroll.home` | One interval per scroll gesture: begin on first move, end on settle (`didEndDecelerating` / `didEndScrollingAnimation` / ~80 ms idle) | `TVPageCollectionViewController`, `MediaRowsView`, Mac `ScrollMemory` |
| `scroll` | `scroll.season` | One interval per gesture: horizontal episode/tab scroll | `TVSeasonRail` |
| `page` | `page.title` | Navigation push of a details route → first painted item | `NavigationState`, `MediaItemView` |
| `page` | `page.search` | Search tab selected → first on-screen layout | `TVSearchChrome.takePrepared` → host on-screen layout |
| `page` | `page.resize` | iPad / Mac window size bucket changed, then 0.3 s settle | `MediaRowsView` |

Instruments → **os_signpost** instrument → filter subsystem `com.soda.piratic.perf`.
The Points of Interest template only shows the `.pointsOfInterest` category; ours
are named categories, so add the os_signpost instrument (or Time Profiler with
signposts overlay).

```bash
log stream --predicate 'subsystem == "com.soda.piratic.perf"' --style compact
```

## 3. Instruments templates (Release, device)

Run each scenario below twice: **cold** (kill the app, empty artwork cache via
Settings › Storage › clear, or a fresh install) and **warm** (same walk again).

| Template | What to read | Confirms |
| --- | --- | --- |
| **Animation Hitches** | Hitch time ratio (ms/s), hitch count, longest hitch. For the worst hitch: commit vs render | User-visible jank |
| **Time Profiler** | Main thread, invert call tree. Look for `ImageIO` / `CGImageSource`, `CA::Layer::prepare_commit`, `UIVisualEffectView`, `AG::Graph` / SwiftUI body | Decode vs layout vs SwiftUI |
| **SwiftUI** | Body counts for `HeroBackdrop`, `CompactHeroPicture`, `MediaItemView`, `PageBackdropHost` during one swipe / one Down | Per-frame rebuild (H3, H5) |
| **Allocations** | Persistent growth; `CG raster data` / ImageIO peaks | Full-res decode (H1) |
| **VM Tracker** | IOSurface / dirty memory while turning the hero 10 times | H1 / H2 resident size |
| **Core Animation** | Color Offscreen-Rendered (or Simulator ▸ Debug ▸ Color Off-screen Rendered) | Shadows without `shadowPath` (H4) |

On a device, also: Xcode Debug ▸ View Debugging ▸ Rendering ▸ Color Offscreen-Rendered.

### What to write down, every run

| Field | Unit |
| --- | --- |
| Machine | `Apple TV 4K 1st gen` / `iPhone 17 Pro` / `Mac Studio 5K` / `tvOS Simulator 27.2` |
| Build | Release / Debug, git SHA |
| Cache | cold / warm |
| Hitch time ratio | ms/s (Animation Hitches) |
| Max hitch | ms, and commit vs render |
| Time to backdrop visible | ms (`hero.page` or `hero.backdrop` or `page.title`) |
| Decoded image memory | MB (`artwork.request` end `bytes`, Allocations `CG raster data`, Settings › Storage) |
| `artwork.request` tier | `memory` / `disk` / `network` on each hero turn — `disk` on every turn is a cache miss |

## 4. Scenarios

Walks are the same as `PerformanceUITests`. On a device, do them with the remote
or a finger, on a signed-in account.

### A. Home shelves — down and back up

- **tvOS:** Watch Now. Focus on a hero button. Down through five rows, Up back.
  Fixture stand-in: `-PIRATICTemplatesGallery`.
- **iPhone:** Fast vertical flick through Home, then back to the top.
- **Mac:** Trackpad scroll through Home, then back.

Signposts: `scroll.home`. Metrics: hitch ratio on device (Animation Hitches);
on tvOS XCTest, `XCTOSSignpostMetric` duration of `scroll.home` +
`artwork.request`; on iOS also `scrollingAndDecelerationMetric`.

### B. Hero carousel paging × 10

- **tvOS:** Focus Next, Select ten times (or Right past Next). Fixture:
  `-PIRATICTemplatesGallery -PIRATICTemplatesHero`.
- **iPhone / Mac:** Swipe the Home hero sideways ten titles.

Signposts: `hero.page`, `artwork.request` (look at `bytes` and `tier`).

### C. Title page open + season / episode rail

- **tvOS:** Open a series. Wait for Play. Down onto the season rail, Right along
  four episodes, Menu back to Play. Fixture: `-PIRATICDetailFixture seasonStrip`.
- **iPhone:** Open a series from Home, scroll the episode row.

Signposts: `page.title`, `hero.backdrop`, `scroll.season`.

### D. Search tab first paint (tvOS)

From Watch Now, Left onto Search. Fixture: `-PIRATICSearchFixture
-PIRATICSearchFixtureStartOnWatchNow`. Signpost: `page.search` (takePrepared →
first on-screen layout). XCTest discards a warmup iteration; the test returns
to Watch Now before the measured Left so take runs inside the recorded block.
Catalog posters are not part of this interval.

### E. Mac window resize on Home

Drag the Home window from ~1600×900 to ~1200×740 and back. Signpost: `page.resize`.
Watch whether `artwork.request` fires again (it should not, once size buckets land).

## 5. Headless `xctrace`

Device must be connected and trusted. `--time-limit` is a backstop; stop the
recording when the walk is done.

```bash
# Animation Hitches, 90 s, Apple TV
xcrun xctrace record \
  --template 'Animation Hitches' \
  --device 'Apple TV' \
  --launch com.soda.kinopub \
  --time-limit 90s \
  --output /tmp/kinopub-hitches.trace

# Time Profiler, main thread
xcrun xctrace record \
  --template 'Time Profiler' \
  --device 'Apple TV' \
  --launch com.soda.kinopub \
  --time-limit 90s \
  --output /tmp/kinopub-time.trace

# Allocations
xcrun xctrace record \
  --template 'Allocations' \
  --device 'Apple TV' \
  --launch com.soda.kinopub \
  --time-limit 90s \
  --output /tmp/kinopub-alloc.trace
```

Simulator (label as simulator):

```bash
UDID=$(xcrun simctl list devices available | awk -F '[()]' '/Apple TV \(/ { print $2; exit }')
xcrun simctl boot "$UDID" || true
xcrun xctrace record \
  --template 'Animation Hitches' \
  --device "$UDID" \
  --launch com.soda.kinopub \
  --time-limit 90s \
  --output /tmp/kinopub-hitches-sim.trace
```

Launch arguments for a fixture walk, appended after `--launch com.soda.kinopub --`:

```
-- -ui-testing -PIRATICTemplatesGallery -PIRATICTemplatesHero -PIRATICForceColorScheme dark
```

Export hitch stats from a trace (Instruments 26+):

```bash
xcrun xctrace export --input /tmp/kinopub-hitches.trace --xpath \
  '//trace-toc/run/info' --output /tmp/kinopub-hitches.xml
```

Prefer reading the `.trace` in Instruments; the XML is a fallback.

Agents: put `--output` in your session scratchpad rather than `/tmp`, and delete the
`.trace`/`.xml` once the numbers are pasted. A full-app trace is 0.2–1 GB, and while Instruments
or `xctrace export` is running it also holds multi-GB `*.ktrace` and `path_manager` copies under
`$TMPDIR` — quit it when done (see *Build, run, verify* in [AGENTS.md](../../AGENTS.md)).

## 5a. Title-page stalls without Instruments (`-PIRATICPerfWalk`)

Instruments recordings on the Mac fill the disk (ktrace files of several GB) and attach
poorly on macOS 27.3 betas. For a before/after on opening title pages, the app measures
itself: launch a **Release** build, signed in, with

```bash
open -g -n <DerivedData>/Build/Products/Release/<App>.app --args \
  -PIRATICPerfWalk auto -NSAppSleepDisabled YES
log show --last 3m --predicate 'eventMessage CONTAINS "perf walk"' --style compact
```

`auto` opens the five latest listed titles (Home's), then the same five again; or pass
`<id>,<id>…`, or TMDB keys `movie/<id>,tv/<id>…`, which need no account (the iPad
simulator, never signed in). Each step pushes the title's page, waits 4 s, pops, waits 2 s, and logs
`open:` / `back:` with the longest main-thread wait and the waits over 50 ms added up
(`MainThreadStallMeter`, a background thread timing the main queue's answer). On the Mac
the window goes to the screen's corner, behind other windows; App Nap is held off for
the walk. A second copy cannot launch while Xcode is debugging the same bundle id
(RunningBoard «prevent launch»). `auto` picks different titles per run: compare
medians over runs, not title by title.

Measured 2026-12-09 (M-series MacBook Pro, Release, 10 opens per run): stalled per open
~930 ms median before the eb7dac6-era fixes, ~805 ms after; longest single stall 0.5–0.6 s
either way, and a second visit costs the same as the first (not first-use type metadata).
A 2 ms `sample` of one open: ~20 % SwiftUI transaction flushes, ~20 % AppKit window layout
(`NSToolbarView layout` ~7 %, toolbar menu representation ~2 %), ~7 % graph updates run
synchronously from the details landing in `MediaItemModel.fetchData`; the hero's own
layout and body ~2 % each.

Each line also carries `counts:` (`PerfCounters`): title-page body, hero body, toolbar
and model-change counts for that open. The walk starts with four control pushes
(History, Collections) as a yardstick for what any push into the window costs.

Weighed 2026-12-09 by leaving parts out (temporary `-PIRATICPerfOmit`, since removed),
revisits of five fixed titles, longest stall: control pages 150–280 ms; whole title page
~750 ms; without hero −~200, without the toolbar's «…» Menu −~200 (its content rebuilt
only on change made no difference: the cost is the item itself), without the season rail
−~190, ratings −~150, trailers −~100, «Где смотреть» −~30; everything out ~130 ms. A
revisit has 2 model changes and still the same stall: it is the page's first build, not
the ~50 model changes of a first visit (those add separate, shorter stalls).

Acted on 2026-12-09 (five fixed titles, each opened cold then warm; sums of the longest
stall per open): the toolbar «…» is no single item's fault — AppKit builds every item of a
toolbar menu with the window's toolbar (`updateMenuFormRepresentation`), so the count is
the cost; an empty «…» halved the sums. Now on the Mac «…» opens with the watched marks and
Remove from Recently Watched, and links, Filmix, image and folder items join 1.5 s later
(one 50–70 ms stall then, traced). The rows under the hero are built one frame after it;
building them in the same pass was worse every run (warm sum +0.8–1.3 s). Result: cold
≈1840 → ≈1160 ms, warm ≈2170 → ≈1640 ms, worst single stall 450–550 → ~400 ms. Total
stalled time is about the same: it is split into shorter stalls, not removed.

An open «…» while the page loads (2026-12-27; `menu.rows` in `counts:`, the rows handed to
SwiftUI's menus). A change to one row, or a redraw of the page that holds the toolbar, replaces
every row of a Mac toolbar menu, submenus included, and an open menu blinks. With a menu open
from 0.5 s on, a title page's load replaced 77–115 rows; now 0. The toolbar is a view of its
own (`MacTitleToolbarItems`), the menu draws from plain values (`TitleMenuState`), and
`TitleMenuHold` keeps new ones back until the menu closes. Since 2027-01-01 what is already known goes in as
the menu starts to open, not only after the 1.5 s: opened early it held Share alone. A submenu cannot be filled as it
opens: SwiftUI builds it with the toolbar. The page's opening stalls did not get shorter.

### Tab switches (`-PIRATICSwitchTabs`, Debug)

`-PIRATICOpenTMDB "tv/1399:2011:Game of Thrones" -PIRATICSwitchTabs library,home,search,home`
opens a title page, then from 16 s after launch switches tabs every 8 s and logs a `perf tabs`
line for each: the stall and what ran again (`home.body`, `page.body`, `hero.body`,
`scores.line`: times the title page read its scores). On a busy Mac the stalls swing by
hundreds of ms between equal runs; compare the counts.

iPhone 17 Pro Max, iOS 27.4, Debug from Xcode (iphone_run.trace, 2027-01-01), then the
simulator before and after: a switch with a title page open read the scores up to 94 times,
now 3-12, and ran Home 4-7 times, now 2-3; opening tv/1399 read them about 500 times, now
21-27. Stall times showed no difference above the noise, so the gain in ms is unmeasured until
the phone is recorded again. The first `AVPlayerViewController` of a run waited ~300 ms for
VisionKit's first answer on the main thread; `PiraticApp` asks for it in the background.
Xcode's Thread Performance Checker took two thirds of the background CPU in that recording;
it is off in the scheme (Run › Diagnostics turns it back on).

## 5a′. Artwork network requests per launch

Every artwork request that leaves the device (picture bytes, colour `HEAD`s, language
look-ups) is logged at debug level:

```bash
/usr/bin/log stream --level debug --style compact \
  --predicate 'subsystem == "com.soda.piratic.perf" AND category == "artwork.net"'
```

Measured 2026-12-15 (Mac, Release, `-PIRATICPerfScroll home`, two launches): every poster
came from disk; the dozen requests each launch were colour probes — six posters the worker
never measured, each fetched in full twice. Probes are now `HEAD`s, and a picture still
without colours is not asked again that day (edit tokens are part of the key). After: first
launch 12 `HEAD`s, second launch none.

Since 2026-12-26 a title picture (`/img/{kind}/by/kinopub/{id}`) is one file whatever the day, the
ids the asking screen knew or the edit token (`ArtworkKeptCopy.swift`). The log says `image` for a
download, `kept` for a file taken over from an older address, `check` for the daily `HEAD` behind a picture already drawn, `colors` for a probe. A
second launch on the same day should show neither `image` nor `check` for pictures on disk.

## 5b. Scroll and hover drops without Instruments (`-PIRATICPerfScroll`)

Mac only. Launch a **Release** build with

### How to re-measure in five minutes

```bash
xcodebuild -project Piratic.xcodeproj -scheme Piratic -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/piratic-perf build
open -n -g /tmp/piratic-perf/Build/Products/Release/Piratic.app --args \
  -PIRATICBackgroundCopy YES -PIRATICPerfScroll home -NSAppSleepDisabled YES   # or collections[:<sidebar group>]
# a minute later
/usr/bin/log show --last 2m --style compact --predicate 'eventMessage CONTAINS "perf scroll"'
```

Then quit that copy. Two launches each of main and of the change, in turns, with no build running
and the pointer left where it is. The first round builds everything for the first time; compare it
apart from rounds 2 and 3. To compare with today:

| 2026-12-31, M5 Max, 120 Hz, signed out, three launches | Dropped of 299 | Worst frame |
|---|---|---|
| Down, round 1 | 15–17 | 35–40 ms |
| Down, rounds 2–3 | 4–6 | 32–41 ms, at 204 pt |
| Up, every round | 12–15 | 69–74 ms, at 196 pt; since 2027-01-01 3–8 and 18–25 ms |

The places are from the last launch, the only one that logged them. Both are where the banner's
trailer pauses and resumes (2027-01-01 below); the banner itself is built again lower, at 492 pt.
The trailer has to be playing first, half a minute after launch. The shelves below it are the table
of 2026-12-31 further down.

The window goes to the screen's corner behind other windows, the page settles 10 s, then
three rounds of: glide down 2400 pt, back up, pointer sweep, about 2.5 s each on the window's
display link. Each phase logs frames seen, dropped, the worst frame and where the page stood, and
main-thread stalls over 50 ms (`MainThreadStallMeter`). What's New never shows in a perf run. For a profile,
`/usr/bin/sample <pid> 14` during the run is enough (no ktrace). Runs vary ±30 % when the
Mac is busy: compare several phases, not one.

2027-01-01, Home coming back to its top (Release, signed out, trackpad events, pointer off the
window at −5000, −5000, trailer playing before the first pass, copies in turns; the way up):

| Window | Longest frame | Instructions at that place | Memory after |
|---|---|---|---|
| 1200×760, main | 47–74 ms at 196 pt | 370–498 M, then 212–222 M in the next frames | 378–424 MB |
| 1200×760, now | 18–25 ms, 38 ms in 2 passes of 18 | 208–223 M, once (288 M once) | 359–424 MB |
| 2560×1440, main | 25–31 ms at 1260 pt | 299–327 M | 378–446 MB |
| 2560×1440, now | 25–30 ms at 1260 pt | 297–326 M | 382–526 MB |

- The 70 ms was not the banner but its trailer: scrolled half out, `HomeHeroTrailer.playing` went nil
  on the Mac, so the `AVPlayerView` was taken out, and coming back made a new one (`AVPlayerView`'s
  own controller, its layers, a wait for the media server). It stays in now, paused on its frame
  (`HeroVideoSource.mounted`, `TrailerCropHostView.isResting`); nothing plays out of sight.
- Left: about 210 M there, a third of it AppKit laying the toolbar out for the trailer's two buttons.
  The 38 ms frames have no more instructions than the rest: they wait, for what was not caught.
- The way down is unchanged, 32–41 ms at 204 pt: two thirds of it is `AVPlayerItem.currentTime`
  waiting on a lock, asked by AVKit's own controller as the trailer pauses.
- In the large window the trailer did not resume during the passes on either build, so its frame is
  the banner coming back into the lazy stack, the same before and after.
- Dropped: the banner outside the lazy stack. It removes that frame (20–25 ms in the large window,
  a shelf's), but costs about 1 M more instructions a step in the small one and up to 95 MB in the large.
- Dropped: the trailer's toolbar buttons hidden in place instead of removed. 60 M less on the way
  up, 68 M more on the way down.

Until 2026-12-31 it moved the page itself (`clip.scroll(to:)`) instead of sending a trackpad's
events. SwiftUI does not build ahead for a page moved that way, so it reported 40–70 ms frames
that a person never sees. The numbers below from before that day are comparable with each other only.

Measured 2026-12-11 (dropped of ~300 frames per phase, 120 Hz):
- «Подборки» fanned cards: 137–160 → 30–90. A LazyVGrid per group nested in a LazyVStack
  measured rows backwards each scroll step (now one LazyVGrid with sections), and every card
  that passed under the pointer rebuilt its CPU-drawn caption on the hover flip (caption is
  now its own equatable view). Made no difference: tooltips, ViewThatFits, shadows,
  context menu, glass rim, clipping; `drawingGroup` made it worse.
- Home: 30–60 dropped with 3–6 stalls of 60–90 ms per phase, revisits too (the lazy stack
  rebuilds shelves). With bare rectangles for cards the down-scroll stalls vanished: the
  cost is building ~8 `MediaCardView`s per shelf. Posters now paint a cover already in
  memory on their first pass instead of building the colour-mesh plate first (fewer
  stalls, not none). The banner rebuilt on scrolling back to the top adds one ~90 ms
  stall; it is torn down on purpose (its trailer stops on disappear).

2026-12-27, Home: Sasha's Debug traces pointed at CPU-drawn layers
(`CABackingStoreSynchronize`); a Release sample has next to none. Its busy time is SwiftUI's
lazy shelves being built and measured. `sample` itself stalls the app: read frame counts only
from a run without it. A title's logo coming from the cache wrote three `@Published` values
from `onAppear`, and each updated the page on the spot (~40 ms); they now go out together
(`TitleLogoSession`).

2026-12-31, shelves on a large window (Release, made-up cards, trackpad events handed to a
background window, 8 pt a step at 120 Hz, 2560×1440 pt):
- Judge a change by **instructions per frame** (`proc_pid_rusage`, `ri_instructions`) and
  AttributeGraph updates, not milliseconds: the same build gave 1.2 and 2.2 ms a step in two
  runs, while its instructions repeated within a few per cent.
- Say where the pointer is. A pointer resting on a card costs 2.4–2.6 times the instructions
  per step (SwiftUI looks for what is under it after every scroll), so two runs with the
  pointer in different places cannot be compared.
- The work grows with the number of cards in sight, slower than the window: 5.6 times the
  area is 2.5 times the work. Only one or two cards a shelf are built out of sight.
- No version from 2 to 30 December was a jump: the same shelves, a little cheaper today.
- Kept: a card laid out once at its shelf's width, the title as one view. Together, against
  main, with the pointer off the cards: per step −4 % instructions, per shelf built −19 % going
  down and −11 % going up (−14 % and −10 % with the pointer on a card), attributes alive
  −8…12 %, a shelf's frame 21 → 18 ms down and 28 → 26 ms up.
- Kept: a title page's related shelves are separate children of the page's lazy stack, built
  one by one. A row not built yet is no stop for Tab, so a card the keyboard reaches scrolls
  the top of the next row into sight (`KeyboardRevealAnchor.marginBelow`); on Home, Tab went
  from the third shelf back to the first without it.
- Tried and dropped, though they brought it to −17…24 % per step: leaving out the overlay layers of
  an unmarked poster (a mark that left the card vanished at once instead of fading), and the
  scores as **one** `Text` with the marks inside it (a score still rolled with `numericText`,
  but when a vote count arrived the marks doubled and slid through the numbers).
- Made no difference: `ViewThatFits`, the context menu, the keyboard-focus wrapper, the
  hover shade and rim, a shelf that does not read its safe area beside an open sidebar.

2026-12-31, the frame in which a Home shelf comes into sight (same method, Mac, longest frame
of a pass, down / up, against main of that morning):

| Window, pointer | Before | After |
|---|---|---|
| 1200×760, away | 16 / 25 ms | 9 / 10 ms |
| 1200×760, on a card | 19 / 28 ms | 8 / 8 ms (once 16) |
| 2560×1440, away | 21 / 26–27 ms | 9 / 15–16 ms |
| 2560×1440, on a card | 22 / 34 ms | 13–16 / 16 ms |

- SwiftUI builds the next row of a lazy stack ahead of sight, about 4 ms at a time in what is
  left of a frame. `onGeometryChange` does not run until the row shows, so **a row that lays
  itself out for a guessed width is laid out twice**, the second time in the frame that shows
  it. A shelf now gets the page's width from `MediaRowsView` (`\.pageWidth`), and does not write
  a measured width equal to it. Instructions per shelf −60 % going down, −73 % going up.
- **Any** SwiftUI animation running while the next shelf is built ahead makes SwiftUI build it
  without a pause, in one frame. A card's shade (0.15 s) and a shelf's arrows (0.2 s) both fade as
  a shelf comes under the pointer, which cost a 15–28 ms frame a shelf; either alone still did. On
  the Mac both now fade by Core Animation (`LayerFade`, `ShadeLayer`), with the same curve, length
  and look. Missed frames a pass 8–21 → 0–2 (2560×1440: 3–20 → 1–4), instructions per step
  22 → 16–17 million (2560×1440: 25–32 → 24–26). So a new fade that
  answers the pointer over a shelf belongs there too.
- No help there: the same fades applied to the shade and the arrows alone, a shorter fade, a plain
  colour for the arrows' plate, arrows not shown while the page scrolls.
- The paging arrows are made only while they show: −2 % per step.
- Tried and dropped: the same width for a title page's related shelves (no difference, the
  page margins already give it there).
- Hover follows the person's real pointer. A copy in the background has to be told
  (`mouseEntered` / `mouseMoved` to its tracking areas), or a run "with the pointer on a card"
  measures nothing. SwiftUI also ignores hover while macOS hides the pointer, as it does while
  the person types: check that the card is lit before believing such a run.
- Home's rows of services, channels, studios and people (`HomeFeedShelf`) guessed 390 pt. With
  `\.pageWidth`, every other row a services row: 12 / 12–14 ms → 9–10 / 7 ms, instructions per
  row −25 %. Grids and the other pages measure once, as they open, not per row.
- Banner, 1200×760, pointer away: one 16 ms frame a pass as it leaves or returns, the same with
  a video playing. Open sidebar: up to 10 ms. The banner had 25–29 ms frames on 18 and 30 December.
- A page that asks for more shelves only once its foot is in sight builds and shows the first of
  them in one frame, 24–28 ms. Home does not: since 26 December it asks as one of its last three
  shelves appears (`HomeCatalog.rowAppeared`), and the new ones come in at 16 ms at most. Kinds'
  and services' pages still ask by the foot; asking there by the last shelves too would load
  three more as each opens. Asking by the distance to the foot was tried and taken out: no frame
  changed on Home, and it went on asking after Home had left the screen.
- Guarded without a clock: `ShelfBuiltAheadTests` counts how often a shelf makes its cards, and
  `HomeFeedShelfWidthTests` compares the height of a services row built ahead. Both fail when a
  shelf goes back to a guessed width.
- Drawn by the processor: only `CGDrawingLayer`, the texts (scores, votes, titles, headers).
  3 ms for a whole pass of 240 steps, 14–15 ms with the pointer on a card; Debug the same.

## 5c. A press on a card without Instruments (`-PIRATICPerfPress`)

Mac only. Launch a **Release** build with

```bash
open -g -n <DerivedData>/Build/Products/Release/<App>.app --args \
  -PIRATICPerfPress home -NSAppSleepDisabled YES
log show --last 2m --predicate 'processID == <pid> AND eventMessage CONTAINS "perf press"' --style compact
```

Behind other windows and without taking focus, it presses ten posters on Home (down, held
120 ms, up; five posters twice) and logs, for the hold and for the 1.5 s after it, frames
dropped, the worst frame, and every wait over 40 ms as `+<ms after letting go>:<length>`. A
press that says `opened false` hit the gap between posters: leave it out.

Measured 2026-12-27 (M-series MacBook Pro, Release, 120 Hz): the press in is smooth (2–5
frames, worst 20–35 ms). Let go, the card stood pressed at once for 150–440 ms: the link
pushed the title page in the same turn. Now cards open 120 ms later
(`ReleasesBeforeOpening`): no wait over 40 ms until +128…137 ms, then the page's own
130–360 ms, as before. Delaying the write to the stack's path instead changed nothing:
`NavigationStack` pushes a link's page before it writes the path.

What the page's own part is made of (Time Profiler, eight opens): SwiftUI graph and layout
half, type metadata 11 %, environment look-ups 11 %; ours was mostly the scores' lines
measuring every score again for each try (`ScoresTwoLines`, now once per layout). In the
second after it, 16 % is AppKit finding where the window may be dragged
(`-[NSWindow _resetDragMargins]`), which walks every view on each frame that moved
something, and has no public switch.

## 5d. The Apple TV title page's body

Sasha's Instruments trace (Apple TV 4K, Debug, 2026-12-27, 17 s): `MediaItemTVPage.body` ran
over 20 times while a title filled in, about 130 ms each, 45 % of the main thread's busy
time. Every pass worked out the same things again: whose face is whose in the cast
(`TitleMetadata.enrich`), how tall the info cards' rows are, whether reviews had changed,
and, once per service, a Keychain read for the Lampac server. The first two are now
remembered, reviews compare by the review, and the server is read from memory.

Measured by timing `pageSections` on the simulator (Debug, «Во все тяжкие», signed out,
one 20 s launch each): 62–81 ms per pass once the page was full, 28–37 with the first two
remembered, 15–31 with the server too. All passes together: 1030, 486, 236 ms, though the
runs had 38, 36 and 24 passes. Not measured on an Apple TV or in Release.

## 5e. A change from iCloud without Instruments (`-PIRATICPerfCloud`)

`-PIRATICPerfCloud <rounds>` waits 15 s, then alternates 3 s of nothing with 3 s after a
posted `didChangeExternally` that names no keys, so every store looks. Each window logs the
main thread's stalls over 8 ms (`perf cloud <n> quiet|iCloud: …`). Run it as a test copy:

```sh
open -n -g <Release>/Piratic.app --args -PIRATICBackgroundCopy YES -PIRATICPerfCloud 6
```

Measured 2026-12-30 (Mac, Release, three launches of each, alternating). Before, thirteen
stores and the account relay called `NSUbiquitousKeyValueStore` and the Keychain on the main
thread; each call waits for a system daemon. After, `CloudKeyValueStore` makes every call.

| Main thread per notice, rounds 2–6 | Longest stall | Stalled in all |
|---|---|---|
| Before (15 windows) | 15–22 ms, two stalls each | 24–34 ms |
| After (15 windows) | none over 8 ms | 0 ms |

- Round 1 is left out: one stall of 65–85 ms from the launch itself falls into its quiet or
  its iCloud window, before and after alike.
- The recording this came from had 422–716 ms per notice: the same calls, on a busy Mac.
- `-PIRATICBackgroundCopy` and unit-test hosts read the iCloud key-value store and never write to
  it. The Keychain is not covered: signing in or out in such a copy, a renewed Кинопаб sign-in and
  the refreshed built-in Lampac server are saved to the viewer's own.
- Nothing on the `CloudKeyValueStore` queue may wait for the main thread, a posted notification
  included: `flush()` is called there.
- `iCloud changed:` / `iCloud write:` in the log name the keys, never the values. A copy that
  only reads logs `iCloud write held:` instead: nothing was sent.

## 6. XCTest UI performance tests

`PiraticUITests/PerformanceUITests.swift`.

```bash
xcodebuild \
  -project Piratic.xcodeproj \
  -scheme Piratic \
  -destination 'platform=tvOS Simulator,name=Apple TV' \
  -skipMacroValidation \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:PiraticUITests/PerformanceUITests \
  test
```

| Test | Platform | Fixture / skip |
| --- | --- | --- |
| `testHomeShelfScroll` | tvOS | `-PIRATICTemplatesGallery` |
| `testHeroCarouselPaging` | tvOS | + `-PIRATICTemplatesHero` |
| `testTitlePageOpen` | tvOS | `-PIRATICDetailFixture list`, Select `awaiting` |
| `testSeasonRailScroll` | tvOS | `seasonStrip` |
| `testHomeShelfScroll` | iOS | live session, else `XCTSkip` |
| `testHeroCarouselPaging` | iOS | live session, else `XCTSkip` |
| `testTitlePageOpen` | iOS | live session, else `XCTSkip` |
| `testHomeShelfScroll` | Mac | live session, else `XCTSkip` |
| `testHomeWindowResize` | Mac | live session, else `XCTSkip` |

Pull numbers out of the xcresult:

```bash
xcrun xcresulttool get test-results summary --path "$RESULT" --compact
```

`XCTOSSignpostMetric` for our intervals reports duration (the number XCTest can
record on every platform). An empty signpost metric **fails the test**
(`RequiredOSSignpostMetric`); XCTest would otherwise drop it and stay green.
`XCTMemoryMetric(application:)` is the app's physical memory, not the test
runner's. iOS also records `scrollingAndDecelerationMetric` (system hitch
during a pan).

`scroll.home` / `scroll.season` close between remote presses: the walk sleeps
~0.8 s after each gesture so deceleration can finish. A duration equal to the
whole measure block means the interval did not settle.

tvOS has no Apple hitch metric in XCTest — focus moves are not pan gestures, so
`scrollDecelerationMetric` / `scrollingAndDecelerationMetric` record nothing.
The tvOS hitch stand-in is `XCTOSSignpostMetric` on `scroll.home`,
`scroll.season`, `hero.page`, and `artwork.request` (interval duration while
the walk is in flight). Hitch **ratio** (ms/s) still comes from Instruments
Animation Hitches on a Release device. Simulator rows in the table are
durations, not hitch ratios.

`XCTClockMetric` is not used: the walks wait for the remote / animation to
settle, and a clock metric would measure those waits.

## 7. Results

Fill a row per run. Simulator rows stay tagged **simulator**.

Simulator rows are **interval durations** (`XCTOSSignpostMetric`), not hitch
ratio. Hitch ms/s is a Release device, Animation Hitches.

| Date | SHA | Machine | Build | Cache | Scenario | Hitch ms/s | Max hitch ms | Backdrop ms | Decode MB | Notes |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 2026-11-20 | *(this change)* | tvOS Simulator 27.x | Debug | fixture | Home shelves | *duration, not hitch* | | | | `PerformanceUITests.testHomeShelfScroll` |
| 2026-11-20 | | tvOS Simulator 27.x | Debug | fixture | Hero paging | *duration, not hitch* | | | | `testHeroCarouselPaging` |
| 2026-11-20 | | tvOS Simulator 27.x | Debug | fixture | Title open | *duration, not hitch* | | | | `testTitlePageOpen` |
| 2026-11-20 | | tvOS Simulator 27.x | Debug | fixture | Season rail | *duration, not hitch* | | | | `testSeasonRailScroll` |
| 2026-11-20 | | tvOS Simulator 27.x | Debug | fixture | Search tab first paint | *duration, not hitch* | | | | `testSearchTabFirstPaint` (`page.search`) |
| | | iOS Simulator | Debug | session? | Home scroll | skip unless session | | | | |
| | | Apple TV 4K | Release | cold | Hero ×10 | | | | | device, not yet |
| | | iPhone | Release | cold | Home flick | | | | | device, not yet |
| | | Mac | Release | cold | Home resize | | | | | device, not yet |

Paste the xcresult clock / memory / signpost durations into the *CI xcresult*
cells when the Test app job finishes. Do not copy them onto a device row.

## 8. Hypotheses this playbook is for

From the 2026-11-20 static reading. Treat as unconfirmed until a row above
has numbers:

1. ~~Backdrops and title logos decode at full source resolution.~~ **Shipped (Part B):** thumbnail decode at the drawn / platform-bucket size; worker `w` snapped onto TMDB 780/1280 (logos) or ≤1920 (else). See §9.
2. ~~tvOS decoded-image cache is a flat 64 MB.~~ **Shipped (Part B):** RAM-scaled budget (192 MB on a 3 GB Apple TV 4K).
3. iOS/Mac Home hero rebuilds every page every scroll frame (SwiftUI instrument, `HeroBackdrop`). **Follow-up — changes UI behaviour, not this PR.**
4. Hero text/logo shadows without `shadowPath` (Color Offscreen-Rendered). **Follow-up.**
5. Season rail CADisplayLink + fold blur (`scroll.season` vs native scroll). **Follow-up.**
6. Catalog-rail prefetch is still bytes-only when the controller does not know the tile size. Hero warmup / season-rail cells now decode at drawn size. Remaining catalog first-paint disk→decode is a **follow-up**, not a UI rewrite.

## 9. Title logos and decode buckets (Part B)

Verified 2026-11-20, then implemented. `Artwork.makeRequest` with `size == .zero` is still a bare `ImageRequest` (full decode) and should be rare.

**Request / decode today is full-size.** `Artwork.makeRequest` with `size == .zero` builds a bare `ImageRequest(url:)` — no Nuke thumbnail processors (`ArtworkPipeline.swift`). Every title-logo load uses that default:

- `ArtworkTitleLogoImages` (`TitleLogoSession.swift`): `cachedImage(for:)` and `imageWithSource(for: url)` — no size.
- `TitleLogoSlot` paints `Artwork.cachedImage(for: $0)` with the same default, so the slot and the session share a key.
- `HomeHeroWarmup.warm` loads neighbour logos with `size: .zero` (`HomeHero.swift`). The comment says “decoded at the size they will be drawn”; that is true for backdrops (`backdropSize`) and false for logos.

**Worker `w` is not the slot.** `ArtworkPixelWidth.logo` is `screen × 680/1920` on tvOS (1360 px on a 4K Apple TV, 680 on 1080p) and `screen / 2` on iPhone / iPad / Mac. A 5K iMac (`5120` native) therefore asks `w=2560`. The worker’s TMDB ladder for logos is `[45 … 780, 1280, 1920]` (`workers/tmdb-proxy/src/title.js` `TMDB_WIDTHS`); `tmdbSized` with a target above 1920 has no bucket and falls through to `/original` because `logo` is in `TMDB_ORIGINAL_IF_WIDTH_UNKNOWN`. That is a 2000–4000 px PNG. `w=780/1280/1920` stay on those tokens (`title.test.js` “stamped logo snaps w onto 780 / 1280 / 1920”).

**Slots are hundreds of points, not the screen.** Title-page `MediaItemHeroView.logoMaxWidth`: 680 tvOS, 440 macOS, 360 iPhone. Home tvOS UIKit hero: 28 % × 8.5 % of width (`TVPageHero.sizeLogo`, ~538 × 163 pt at 1920). SwiftUI Home on a wide page uses 40 % of the container (`HomeHeroCarousel.mark`). Season rail: 520 × 110 pt. Drawn pixels are `slot × displayScale` — on the order of 680–1360 px, not `/original`.

**`TitleLogoFit` only reads `image.size`.** `TitleLogoFit.size(of:pixelWidth:maxWidth:maxHeight:displayScale:)` (`TitleLogoSlot.swift`) fits the bitmap in the box and caps upscale at 1.25× native pixels. Call sites pass `image.size` and `image.size.width * image.scale`. A smaller decode changes the bitmap’s size; the fitter does not need a second code path.

Logo-first presentation (`TitleLogoPresentationPolicy.whenResolved`) and `TitleLogoFit` are unchanged. `Artwork.image(for:size:mode:)` threads `.fit` for logos; `Artwork.cachedLogo` / `logoWithSource` / `logoImage` are the one key.

| Platform | Logo slot (pt) | Worker `w` | Decode cap (px) | Backdrop worker `w` | RAM cache |
| --- | --- | --- | --- | --- | --- |
| tvOS | 680×170 | 1280 | 1280 `.fit` | 1920 | 64–192 MB (RAM/16; 192 on 3 GB 4K) |
| iPhone | 360×96 | 1280 | 1280 `.fit` | ≤1920 | 128–256 MB |
| Mac | 440×120 | 1280 | 1280 `.fit` | 1920 (was native on 5K) | 256–512 MB |

Remeasure after this change: `artwork.request` end should show `px1280×…` / `px1920×…` rather than `full`, `tier=memory` on a neighbour hero turn, and `XCTMemoryMetric` on `testHomeHeroTurn` / `testTitleOpenFromHome` should drop on tvOS 4K (a 1920×1080×4 backdrop is ~8 MB vs a 4K original ~33 MB). Season-rail cells should no longer log `full` on first appear.

**Poster / still decode width is bucketed.** `Artwork.bucketedSize` rounds the request width **up** to 80 pt steps (and scales height with it) before Nuke’s Resize processors, so nearby cell measurements share one memory entry. A rest poster at 256 pt, a neighbour at 260, and the focused envelope at ~286 all decode at 320 pt. `.zero` (full resolution) and ``ResizeMode/logo`` (``logoDecodeSize``) are not bucketed. tvOS Home already pauses the hero timer and trailer when the page is off-screen; neighbour warmup now skips too while receded or covered.

## 10. Cache eviction

What was already true (Nuke defaults + our limits, before this slice):

| Layer | Limit | TTL | Sweep |
| --- | --- | --- | --- |
| Memory `ImageCache` | RAM-scaled cost (64–192 MB tvOS) + count 1500/2000 | `nil` (never expire) | CLOCK/LRU when over budget. `DispatchSourceMemoryPressure` → `removeAll`. iOS/tvOS background → trim to 10 % (Nuke). `entryCostLimit` 0.1 (unset). |
| Disk `DataCache` | 128 MB tvOS / 512 MB else | none | LRU by `contentAccessDate` only when over size, down to 70 %. First sweep ~5 s after init on Nuke's utility queue, then every 30 min. |

What we set:

| Layer | Change |
| --- | --- |
| Memory | `ttl` = `memoryEntryTTL` (15 min from **insert**, not last access — Nuke has no idle TTL). `entryCostLimit` = 0.2 so an 8 MB 1080p backdrop fits at the 64 MB floor. UIKit memory-warning → `removeAll`; background → trim to 10 % (same as Nuke, so a warning that missed the DispatchSource still fires). |
| Disk | Size LRU unchanged. `diskEntryMaxAge` = 7 days: files not accessed that long are deleted even under the byte cap. Age + size sweeps run off the main thread at launch and on background. |
