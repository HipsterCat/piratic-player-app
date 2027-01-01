# Data, continuity and diagnostics — full notes

The long form of [AGENTS.md › Data and continuity](../../AGENTS.md#data-and-continuity): measured numbers and the reasons behind each rule.


- **Watch state is `WatchProgress`.** Fraction, unwatched / inProgress / finished live in
  that one type, and **watched is 85% of the runtime** — kino.pub's own rule, probed live
  (`watchedFraction`, Sasha's call to match it, 2026-10-16). So a bare play head (this
  device's, a history row) reads the same as the server's flag on the same title.
  `Episode` / `Video`.isWatched is the server flag *or* `isFinished`. A card paints
  `resumeFraction`, never a 0.95 / 0.02 of its own. When the player's Up Next panel
  appears is a different question (`upNextLeadTime`, the last 60–180 s), not "watched".
  Skip / outro markers, when they land, feed this type; they do not grow a second threshold.
- **Continuity beats placeholders.** Stale local data and already-loaded artwork beat blank screens.
  Card → detail carries the known item, artwork handle and palette; detail paints from that snapshot
  and enriches — it must not blank-reload what the card already had. Exact-layout skeletons only on
  true cold loads, and only when the geometry matches what arrives.
- Deduplicate in-flight work; stale paints first, revalidation runs underneath. Never reuse eternal
  grey as both loading and failure.
- **One store ownership model.** `ContentStore` owns Home/Library *rows*; `MediaLibraryStore`
  owns per-item optimistic library state (watchlist / watched / votes, plus a download
  façade); `Artwork` owns remote images; `MediaRecordStore` owns item facts — one
  `MediaRecord` (merged model) per `MediaRef`, which `ContentStore` rows refer to
  (docs/media-model.md step 4). Do not invent a fifth cache beside those. Bookmarks stay on `BookmarkMembershipStore` /
  `BookmarkFoldersStore` — the library store does not replace them. **Watching lists**
  (`/v1/watching/movies` + serials×2) share `WatchingListCache` (memory, ~3 min, coalesced;
  cleared on mark/toggle/follow/hide and when playback ends — not on progress ticks).
  Its `contentRequests` shares decoded title, catalogue, collection, search, similar, bookmark and history
  reads in memory, keyed by client, complete URL and response type: titles' payloads and the
  personal lists (bookmarks, watching, history, user, device) for 15 seconds, catalogue reads
  (shelves, genre/person lists, Similar, collections, search) for 10 minutes
  (`SharedContentRequests.lifetime(for:)`). Local
  filters run on each caller's copy. Writes drop affected responses without fetching rows.
  Account changes reject pending reads. Automatic watching checks reuse a list fetched in
  the last 15 seconds. Manual refresh bypasses completed responses. Continue Watching's
  title payloads (`ContinueWatchingDetailCache`, the old in-memory `HomeCatalog.detailCache`)
  are kept on disk by title version (list counts) and answer by themselves for 6 hours, so a
  relaunch does not re-ask kino.pub for every card; for 7 days they are the base the marks
  alone (`/v1/watching?id=`) are laid over (`docs/product/continue-watching.md`). A return to the app
  re-checks the watching lists only after 90 s away (`AppAbsence`): a Cmd-Tab glance does not.
  Measured from the Mac app's Pulse log (2026-11-30…12-13, 3 669 kino.pub requests): half
  were the launch burst, of which ~14 per launch were these payloads.
  **All remote images go through `Artwork`** — one decoded memory
  cache keyed by target size, one disk entry per URL, coalescing and prefetch, on every platform.
  Use `CachedRemoteImage`, or `ArtworkImage` when the states need different geometry. `AsyncImage`
  is a regression and no longer appears anywhere in this repo. Local optimistic writes (hide, watched, bookmark) are
  authoritative until the server contradicts them.
- **Bookmarks are answered locally.** `BookmarkMembershipStore` (item → folder ids) and
  `BookmarkFoldersStore` (the folder list, persisted across launches) draw every bookmark control.
  Continue Watching, Top Bookmarks and the sidebar read folders through
  `BookmarkFoldersStore.refreshIfStale` (+ `ContentStore` `.folder` rows for pages) — they
  do not fire a parallel raw `GET /v1/bookmarks`. Dedicated Library / Bookmarks screens may
  still fetch and `adopt(_:)`. **A detail page fetches neither**: membership is already on
  the item payload (`bookmarks`), and `get-item-folders` is gone on purpose.
  **Only `/v1/items/{id}` carries `bookmarks`**: no list does, not even a folder's own (Pulse
  logs, 26 000 listed items, 2026-12-24). So `fetchBookmarkItems` tells the store which titles
  each folder listed, and `BookmarkFolderIndex` reads the folders whose `updated` or count moved
  at the sidebar's sync. The result is kept in `bookmark-folders.json` and goes at sign-out.
- **`nolinks=1` on a series detail page is off** (`FeatureFlags.seriesDetailsWithoutLinks`).
  It is built and switchable — `MediaItemModel` asks without links when it knows the card is
  episodic (`isEpisodicType`), and `MediaLinksResolver` fills one `Episode` from
  `/v1/items/media-links?mid=` when it is played — and kino.pub will make it the default, so
  it is what we flip then. **A `nolinks` payload still lists `files`, with no link bag under
  any key**: never assume a file carries a URL, ask `hasPlayableURL` (requiring one failed
  every series page with `keyNotFound 'urls'`). Films always come with links.
- tvOS purges `Caches/` when the app is not running — lean on longer in-memory TTLs, don't fight it,
  and don't pretend offline parity exists.
- **What the viewer did is never in `Caches/` on iPhone, iPad or Mac.** Migration Assistant
  leaves `Caches/` behind and the system empties it on low disk; a new Mac (2026-12-15) came up
  with every local resume point gone. Local resume points (`WatchLibrary`) live in
  `Application Support/<bundle id>/PiraticLibrary/` (moved from `Caches/` once) and reach the
  other devices through the iCloud key-value store (`WatchProgressCloudSync`, positions and
  removals, no payloads). Settings sync, track memory, watch stats and local bookmarks use the
  same store. The kino.pub session is the one Keychain item kept device-only, by design: each
  device activates on its own. Every other sign-in (soap4.me, Filmix, sakh.tv, Lampac, the
  trackers, the admin token) follows the viewer through iCloud Keychain (Sasha, 2026-12-22;
  `SharedSourceSession`). **tvOS takes no part in iCloud Keychain** for apps (Apple's caveat on
  `kSecAttrSynchronizable`): `AccountRelay` carries the sources' sign-ins, the servers list, MyShows
  and the admin token there through the key-value store, sealed for each device's own key, never
  readable in it. A sign-out is relayed only when the viewer made it. «Наш» Lampac comes from the worker to a TestFlight build and to any
  device with the admin token.
- **New API calls go through `KinoPubBackend`** — Endpoint + model + service protocol + mock.
- **Document an external source before integrating or extending it** — every method, field and
  model, including ones we do not want, into a sheet in `docs/providers/` *first*. Store every
  detail the API gives; decide what is redundant later, from evidence.
- **Providers: our worker when it helps, the app for a viewer's own connection.** The
  Cloudflare worker proxies, caches and aggregates with built-in or owner keys, or when a
  service is flaky or rate-limited; a viewer's own key or account (Kinopoisk, Trakt) is called
  by the app. Either way it lands as `MediaFragment`s. See [docs/media-model.md](../media-model.md).
- **Telemetry:** no third-party SDK. TestFlight / Xcode Organizer already deliver crashes. Do not
  add Firebase, Sentry or similar without an explicit decision. **This is a rule about *sending*
  data somewhere.** On-device diagnostics that leave nothing behind — `Pulse`'s local store behind
  `NetworkDiagnostics` — are not telemetry and are not covered by it.
- **Diagnostics are shipped, not DEBUG-only.** The launches worth reading a log for happen on a
  physical Apple TV running TestFlight, with no Xcode attached, so Settings › Diagnostics › Network
  log is in every build. Capture goes through `NetworkDiagnostics.start()` once at launch (it
  swizzles `URLSession`, so it catches every client and shows tasks still in flight). Tokens are
  redacted **at capture**, because the store is exported and shared.
- **The log records API traffic only.** Artwork and media are excluded by host *and* extension,
  and `NetworkDiagnostics.store` is ours rather than `LoggerStore.shared` because Pulse's defaults
  — 256 MB of store, 8 MB per body — are what produced 50 MB log files. Ours: 32 MB store, 512 KB
  per body, in `Caches/`. Adding a media host to the app means adding it to `excludedHosts`.
- **"What are we waiting for" is `NetworkActivity`** (`PiraticLogging`), hooked once in
  `URLSessionImpl` so no call site has to remember to report. Pulse logs completed tasks; this is
  the live one. It feeds the debug overlay (and `LaunchStatusLabel` where a surface wants the same
  copy). Entries carry a **localization key**, never a path: a raw `/v1/items/…` on a user's TV is
  worse than saying less, so an unmapped endpoint reads "Загружаем" and keeps the path for the
  overlay only. Add a key to `Localizable.xcstrings` (RU + EN) when you add an endpoint family, not
  a string at the call site.
- **Auth launch is optimistic.** A Keychain token mounts the main shell immediately; token refresh
  is driven by the stored access-token expiry (proactive ~90s early) and by content 401s. Do **not**
  reintroduce a full-screen gate that waits on `refreshToken` — that splash ("Signing in") was the
  hostile cold-launch wait. `APIClient` must await recovery and retry a content 401 once — failing
  the caller's request while refresh is in flight replaces painted pages with Try Again. Only a
  real grant rejection sends the user to activation; network blips keep the session and back off.
- **Downloads are non-TV only.** Feature-gate incomplete surfaces (`FeatureFlags`) rather than
  inventing half-UI. An off flag must skip the work — network, sampling — not only hide UI.
  **Every flag is a `FeatureFlag` case** (default, title, one-line summary, platforms, launch-time
  or not) and so is switchable in Settings › Diagnostics › Feature flags in every build — a
  `static let` flag can only be judged by rebuilding, and there is no Xcode next to a TV.

## How much a page asks for

Sasha, 2026-12-27: pages load, and draw their skeletons, to the size of the window. The same
idea had been «50 items on every launch for every shelf» before; it must not become that again.

- **Grid pages** (`MediaCatalog`, `FilteredShelfCatalog`, `LibraryCatalog` listings) ask for
  `GridViewport.shared.pageSize()`: the rows the window shows and one more, whole rows, 12 to
  50. `RouteStack` reports the window. The size is taken with page 1 and kept for the list,
  because kino.pub counts pages by it. The next page is asked for when the last card appears.
- **A list fills its window by itself.** `loadsPagesUntilFilled` sits on the scroll view of every
  paged grid, list and rail (not tvOS's own pages): while the end is on screen it asks for the
  next page, also after a page that added no card and after the window grew. The last card's
  `onAppear` alone comes once, and a list with nothing to scroll never asked again. The end, a
  failed page and five pages in a row without a card stop it. A new paged page needs it too.
- **Skeletons** (`GridScreenful.skeletonCount`) are whole rows to the bottom edge; while the
  next page loads the grid ends in `skeletonTail`, not a spinner. No counts in call sites.
- **Home rails** ask for one short page each, 8 on tvOS and 12 elsewhere
  (`HomeCatalog.shelfPageSize`), a few rows at a time as the page scrolls (`sectionBatch`).
- **Fixed sizes with a reason** (search merged with TMDB's pages of 20, history's one row per
  play, collections) are listed in `PAGE_SIZES` in `tools/ci-guards.py`. CI fails on a page
  size typed anywhere else. The worker's lists have their own fixed pages, cached for everyone.

## When a network's DNS is silent or wrong

`EncryptedDNS` (PiraticLogging, so every module may use it) is off until it is needed. A request
that fails as a wrong address would has the name asked over HTTPS at five servers at once. The
whole process moves (`NWParameters.PrivacyContext.default`), and the request goes again, only when
the network's own DNS gave no address, gave «this device» (127.x, 0.x), or gave one that does not
show the host's certificate while ours does. A plain difference proves nothing: a CDN gives every
resolver other addresses. Another network and the switch in Settings › Network give the system
back, and so does a request that fails because the encrypted server no longer answers. A video
that fails in the player starts no check; the connection test in Settings does, for its video too.

New code that asks a server on the internet uses `URLSession.resolvedData(for:)` instead of
`data(for:)`. Plex, Jellyfin, Emby, Lampac and add-ons do not: they may be at home, known to the
home's DNS alone. The move covers the whole process all the same, so while it is on a server typed
as `nas.lan` is not found; an address, `.local` and plex.direct are.

TMDB's own DNS answers 127.0.0.1 to Russia and Belarus (checked 2027-01-01 with client subnets
through dns.google), and an encrypted resolver near the viewer repeats that. Such an answer is
passed over; our relay (`api.piratic.app/dns-query`) asks again as from Germany.

Measured on macOS 27.4 (2027-01-01): `URLSession`, `getaddrinfo` and `AVPlayer` all follow the
setting, and it can be changed while running; open connections live on. With its server blocked
nothing falls back: a request waits out its whole timeout and `AVPlayer` reports nothing at all.
Hence never on without an answer from the server first. `.local` and `localhost` keep working.
Background downloads run in a system process and were not measured. `-PIRATICHidingDNS YES`
(DEBUG) moves the app as if this network's DNS knew no names.
