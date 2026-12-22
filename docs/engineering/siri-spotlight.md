# Siri, Spotlight and Siri Suggestions

How Piratic gives the system its titles, what Apple recommends (WWDC24–WWDC26, iOS/macOS/tvOS
27 SDK), and what is built. Code: `Piratic/Services/SystemIntegration/`.

## Apple guidance, in short

| Goal | Apple's tool | Notes |
| --- | --- | --- |
| Titles in system Spotlight with poster + meta line (Infuse, Showline, Konsensus) | App Intents `AppEntity` + `IndexedEntity`, `CSSearchableIndex(name:).indexAppEntities(_:)` | Spotlight draws title / subtitle / image from `displayRepresentation` and prefers it over `attributeSet`. Use a **named** index. Index what the person interacts with, update on change, delete on removal. The image must be readable from the index (a local file), not a remote URL. |
| Tap on a result opens the title | `OpenIntent` whose `target` is the entity (one per entity type) | The system foregrounds the app, then runs `perform()`. `TargetContentProvidingIntent` (26.0, not macOS) only routes to a scene. |
| Siri / Apple Intelligence know the title on screen | `NSUserActivity.appEntityIdentifier` on a page dedicated to one item; 27 adds view annotations (`.appEntityIdentifier(_:)`, collection `.appEntityIdentifier(forSelectionType:)`) | Onscreen awareness. Not search-eligible when the entity is already indexed (duplicates). |
| «Resume X» Siri Suggestions in Spotlight and on the Lock Screen (Apple TV app) | Donate the action the viewer took in the UI: `IntentDonationManager.shared.donate(intent:)` | Donate only UI-initiated actions, never what Siri ran; excessive donations are ignored. Apple TV's own rows come from its TV-provider integration, which third-party apps do not get. |
| Spoken / typed names → entity | `EntityStringQuery.entities(matching:)`; `IntentValueQuery` for server-side catalogues | `suggestedEntities()` feeds Shortcuts and App Shortcut phrases. |
| Apple Intelligence understands the app as a video app (27) | `.video` app schema domain: entities `movie`, `tvShow`, `tvSeason`, `tvEpisode`, `freeformVideo`, `contentCreator`, `person`; intents `playContent`, `playTrailer`, `addToWatchList`, `removeFromWatchList`. Use-case group = `playContent` + an `IntentValueQuery`. | `@AppEntity(schema: .video.movie)` / `@AppIntent(schema: .video.playContent)`; Xcode templates via `video_`. Entity schemas feed the Spotlight *semantic* index with attribution. Needs the 27 SDK and `@available(… 27, *)`. |
| Now Playing (27) | `NowPlaying` framework: `MediaSession`, `MovieContent` | Replaces `MPNowPlayingInfoCenter` pushes; not adopted yet — the player uses AVKit's own. |

Sources: WWDC26 sessions 240 (App Schemas), 343 (advanced App Intents for Siri and Apple
Intelligence), 345 (new App Intents capabilities), 312 (NowPlaying); Apple docs *Making app
entities available in Spotlight*, `OpenIntent`, `TargetContentProvidingIntent`, *App schema
domains › Video*.

## What is built

- **`TitleEntity`** — a title by kino.pub id; name, original names, one line of facts and
  status (`spotlightFacts` + `spotlightStatus`, the cards' own formatters), poster file.
  `IndexedEntity` on iOS and macOS (Core Spotlight has no system search on tvOS).
- **`TitleSpotlightIndex`** — after each `ContentStore` save (coalesced 3 s), indexes the
  personal rows: Continue Watching, watchlist, unfinished series, bookmarks (all folders),
  history; at most 300 titles. Posters are copied to `Application Support/SpotlightPosters`.
  Unchanged sets write nothing; titles that left every row are deleted. Sign-out clears the
  index and the posters.
- **`OpenTitleIntent`** (`OpenIntent`) — Spotlight result → `SystemRoute` → `TopShelfRouter`
  (`.title`), the same path as a Top Shelf card and a notification tap.
- **`ResumeTitleIntent`** — donated when the viewer starts a `.media` play from the app
  (`PlaybackSession.play` with a route token); running it resumes like the Continue Watching
  card (`TopShelfRouter`, `.play`). App Shortcuts phrases: «Resume / Continue <title> in
  Piratic». Sign-out deletes the donations.
- **`TitleUserActivity`** — the title page's `NSUserActivity` (`com.soda.kinopub.title`):
  `appEntityIdentifier`, prediction, Handoff; not search-eligible.
- `piratic://title/<id>` and `piratic://play/<id>` now open on every platform, not only tvOS.

## What the index carries (2026-12-14)

Only what the title's card already holds; nothing is fetched for Spotlight. `contentDescription`
= the line under the name in both the row and its preview (2026-12-16, Sasha: the synopsis is
secondary, a search wants kind, genre, length, rating and status; compare Apple TV's
«Drama · 2022 · 4 Seasons», Konsensus' «Dec 18 • 2 hr 32 min • Watchlist»): «Сериал · Комедия ·
2025 · 2 сезона · 2 сезон, 8 серия · Вы подписаны» — kind (said once with «Мультсериал»), genre,
`yearLabel`, `bannerDurationText` (seasons, one season's episodes, a film's runtime), then
Continue Watching's episode or «Ещё 32м», a followed series' new episodes, «Просмотрено»,
and «Вы подписаны» / «В закладках». The display representation's subtitle is the same line
(Spotlight does not print it; Shortcuts does). No synopsis. `genre`, `duration` (films), `rating` (IMDb, else KP,
as 0…5) + `ratingDescription` «IMDb 7,8 · КП 8,1». A title is rewritten only when
`TitleEntity.indexSignature` (FNV-1a of every written field) changes, so a card that later
brings its synopsis or scores updates that one item.

Apple's big card with backdrop, Play and Wikipedia text («Siri Knowledge», TV app providers) is
system knowledge; no public API gives a third-party result that layout.

Testing in the simulator: an unsigned build (`CODE_SIGNING_ALLOWED=NO`) loses every write
(`CSIndexErrorDomain -1000`, "process not properly entitled") without the app noticing; build
with ad-hoc signing (`CODE_SIGN_IDENTITY=-`). On the iOS 27.3 simulator Spotlight found the
items but its re-ranker dropped them ("re-ranked … not matched query terms", HybridSearch
PersonaError), so the preview can only be checked on a device. iOS 27's Spotlight is its own
app (`com.apple.Spotlight`, field id `SpotlightSearchField`), not SpringBoard.

## Not yet

- `.video` schemas (`@AppEntity(schema: .video.movie / .tvShow)`, `playContent` +
  `IntentValueQuery`) once the 27 SDK's required properties are checked against the
  interface; gated `@available(iOS 27, macOS 27, tvOS 27, *)`.
- `IndexedEntityQuery` (27) so the system can ask for a re-index.
- View annotations (27) on Home / Library cards.
- Russian App Shortcut phrases (`AppShortcuts.xcstrings`).
