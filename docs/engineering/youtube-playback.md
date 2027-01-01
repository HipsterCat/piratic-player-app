# YouTube videos in our player

Title page «Трейлеры и видео»: TMDB's YouTube videos opened the YouTube app (tvOS) or site
(iOS, Mac). Sasha (2026-11-29) wants them in the same system player as everything else, on
every platform, quick to start, with a glass Play + spinner on the card while it resolves and
later a circular progress like the App Store's downloads. This note compares the ways to get
a YouTube video into `AVPlayer` and records what the prototype does.

On by default (`FeatureFlag.youTubeInAppPlayer`; Settings › Diagnostics).
`YouTubeStreamResolver` (PiraticMetadata) → `ExternalVideo` (KinoPubBackend, a
`PlayableItem`) → `Route.trailerPlayer` / the Mac player window → `PlayerManager` trailer mode
→ `HLSMasterResourceLoader` with `YouTubeHLSMaster.playable`. A failure or 10 s without an
answer opens YouTube as before.

## What the reference apps do (checked in their sources, 2026-11-29)

| App | YouTube playback |
| --- | --- |
| Plozz | Opens `youtube://` / the web page; no built-in playback, alert when YouTube is missing. Same as ours before. |
| Rivulet | No YouTube; trailers are Plex extras. |
| Yattee | Never talks to YouTube itself: an Invidious / Piped instance or its own Yattee Server (yt-dlp) returns stream URLs; playback is MPV (MPVKit), which plays DASH. |
| SmartTubeIOS | Own InnerTube layer. tvOS: the **VISIONOS** client first (yt-dlp's JS-less Apple client) — after seeding a watch-page session it returns `hlsManifestUrl`, H.264 to 1080p, no PO token; the master is filtered to H.264 ≤ 1080p because tvOS picks VP9 variants it then cannot decode. iOS/macOS add WKWebView extraction, BotGuard PO tokens (JavaScriptCore), muxed 360p fallback. |
| Unwatched | Copies SmartTube's layer. iOS/Mac default to the YouTube web player in a WKWebView; AVPlayer is a debug option. Its tvOS resolver uses iOS/Android clients only and ends at **360p muxed**: without a PO token the HD adaptive streams are throttled to about a third of realtime and need closed byte ranges AVFoundation does not send (`TvStreamResolver.swift`). It predates the VISIONOS client. |

## Approaches

| Approach | tvOS | System player | Quality / start | Cost and risk |
| --- | --- | --- | --- | --- |
| Open the YouTube app / site (before) | yes | no | YouTube's | Leaves the app; RU needs VPN anyway |
| IFrame Player API / embed in WKWebView | **no** (no WebKit) | no, YouTube's controls | good | The only path within YouTube's terms. iOS/Mac only; same RU block, and proxying a whole web page is harder than a stream |
| Invidious / Piped instance | yes | yes for HLS / 360p muxed; DASH needs composing | instance-dependent | Public instances come and go and are blocked by YouTube; reliable only self-hosted. `local=true` proxies the video through the instance — that is a Russia answer if we ever host one |
| Own server running yt-dlp | yes | yes | good | A VPS (Workers cannot run yt-dlp). URLs are bound to the server's IP, so the server must also relay the video |
| **On-device InnerTube, VISIONOS → HLS** (chosen) | yes | **yes, native HLS + ABR** | 1080p H.264, first frame after the first segment | ~300 lines, no dependency. Private API: client names/versions move and get fixed after yt-dlp. Against YouTube's terms; fine for personal/TestFlight builds (AGENTS › distribution), an App Store risk |
| Same, iOS / Android clients → adaptive DASH in `AVMutableComposition` | yes | yes | throttled without PO token | Unwatched's fallback; not worth it while VISIONOS answers |
| DASH → synthetic HLS via resource loader | yes | yes | good | Large (SIDX parsing, byte-range segments) and still needs unthrottled URLs. Only if HLS disappears |

AVPlayer cannot play DASH or YouTube's SABR; it can play YouTube's own HLS master. That is
why the VISIONOS client is the one that matters: it is the only token-free client that
still gets an HLS master for ordinary uploads.

## Resolving

1. The **iOS** client is asked at once (no watch-page session). A slow seed used to spend
   the card's 10 s (`TrailersRailView.resolveDeadline`) before this client ran, so the
   press fell back to the YouTube app.
2. In parallel, `GET https://www.youtube.com/watch?v=<id>&bpctr=9999999999&has_verified=1`
   with the consent cookie `SOCS=CAI` and a Safari UA → `VISITOR_DATA` from `ytcfg` (or
   `visitorData`). Without it the visionOS player call answers `LOGIN_REQUIRED` for public
   videos. `responseContext.visitorData` on any player answer also seeds the session.
3. Then `POST https://www.youtube.com/youtubei/v1/player` as `VISIONOS 1.02` (client 101)
   and `WEB` with the Safari UA, raced. HLS from either wins over a muxed iOS file.
4. If none of those have HLS: `WEB_EMBEDDED_PLAYER` and `MWEB`, raced. `LOGIN_REQUIRED`
   from a client asked without a session, or with one kept for a while, is asked again once
   with a new session. With a session under 10 minutes old it is YouTube's own sign-in request (bot
   check or age): `YouTubeStreamError.signInRequired`, and the press opens YouTube at once. A client that returns
   only `formats[]` with a plain URL (itag 18 / 22) is a muxed progressive fallback.
5. The master goes through `HLSMasterResourceLoader` (`piratic-hls://`) and
   `YouTubeHLSMaster.playable`: H.264 (`avc1`) variants ≤ 1080p, `EXT-X-MEDIA` audio and
   subtitles kept, URIs absolute. If nothing is ≤ 1080p, any H.264 variant is kept rather
   than the VP9 original. Variants and segments go straight to googlevideo with the
   client's User-Agent (`AVURLAssetHTTPUserAgentKey`).

Resolved streams are cached per video until **120 s** before expiry (`YouTubeStream.freshnessMargin`,
the Unwatched margin: AVPlayer hangs on a 403 instead of failing the item). Concurrent asks
share one request, so a hover/focus prefetch (`YouTubeStreamResolver.prefetch`) and the press
that follows cost one resolve. `PlayerManager` also parses `/expire/<ts>/` (and `expire=`)
on the URL itself: a stream that will die in under two minutes is resolved again before
the first request, and a player waiting with a new 403/410 in `errorLog()` for ~8 s is
resolved again once (Unwatched `bd3d39a6` / `c2ffe396`).

**Not verified yet:** the network probe on Sasha's Mac was blocked by its automatic safety
check (the script poses as YouTube's clients). Whether VISIONOS still answers from his network,
how long seed → player → master → first segment takes, whether the UA is enforced and
whether the URL carries the resolving IP — all open until the probe or the app runs.

## Russia

YouTube and googlevideo are slowed/blocked in Russia, and the iframe API is no exception.
The stream URL carries the address that resolved it (`/ip/<addr>/` in the manifest path), so
**resolve and playback must leave through the same egress**. Options, cheapest first:

1. **The viewer's VPN** (system-wide, many kino.pub users have one): works with the prototype
   as is. A failure falls back to the YouTube app, which needs the same VPN.
2. **App-level proxy setting** (HTTP/SOCKS host:port): `URLSessionConfiguration
   .connectionProxyDictionary` covers the resolve, but `AVURLAsset` has no proxy option, so
   every playlist *and segment* would go through the resource loader on a proxied session.
   For trailers (a few MB) that is affordable; it is the same loader we have, extended to
   variant and segment URIs.
3. **Worker relay** (`workers/tmdb-proxy`, or a separate one on piratic.watch): the worker
   resolves and relays all video bytes. Cloudflare egress IPs vary between requests (IP
   binding breaks), Cloudflare's terms restrict serving video from Workers, and the whole
   bitrate passes through it. Not recommended; a small VPS (Invidious with `local=true`, or a
   yt-dlp relay) is the honest version of this.

## When our player has no stream: YouTube's embedded player

iPhone, iPad and Mac (Sasha, 2026-12-30, after Telegram's in-chat YouTube player). A press
whose resolve failed or ran past 10 s, and every press with the flag off, no longer leaves
for the YouTube app or site: `YouTubeEmbedPlayer` opens the IFrame Player API in a
`WKWebView` (full screen on iPhone, a form sheet on iPad, a 16:9 window on the Mac). Apple TV
has no WebKit and still opens the YouTube app.

- A video the worker says cannot be embedded (`embeddable` false) or is age-restricted
  (`YouTubeVideoFacts.playsEmbedded`) goes to YouTube at once. A video the worker has no word
  on is tried; the player's `onError` (100, 101, 150, 153…), or YouTube's script not loading
  at all, closes it and opens YouTube. A slow line only keeps the spinner turning (36 s to
  the first frame on Sasha's Mac, 2026-12-30): there is no deadline, the viewer closes it or
  presses «Открыть в YouTube». It closes itself when the video ends.
- `onError` 150 is also YouTube's bot check («Войдите в аккаунт, чтобы подтвердить, что вы не
  бот»), told apart from an uploader's ban only by the text inside the player. On Sasha's Mac
  it refused every «Матрица» trailer tried (2026-12-30) though the worker calls them
  embeddable. The app does not load the video again: that only repeats the check. YouTube
  opens, where the viewer may be signed in.
- When the resolve already met that sign-in request, the embedded player is not opened: it
  would answer 150 after one more wait (`d6CvWul8YCc`, Sasha's Mac, 2027-01-01: embeddable, no
  age limit, 15.7 s of resolving, then 150). YouTube opens instead.
- The press's 10 s are `YouTubeStreamResolver.answer(for:within:)`. A task group around the
  shared resolve did not keep them: it waited for the resolve to end.
- YouTube's rules (Required Minimum Functionality, read 2026-12-30): nothing may be drawn in
  front of the player and its controls may not be replaced, so the controls are YouTube's
  own, chapters on its timeline included. A Telegram-like bar of ours over the player is
  not allowed. The app names itself by the `Referer`: the page loads with the base address
  `https://<bundle id>` and passes it as `origin`.
- Links pressed inside the player (YouTube's logo, the video's name) open outside the app.
- Same Russia limits as the rest of YouTube.

## Card UX

- Now: the press turns the card's YouTube button into the glass Play with the system spinner
  (`LandscapePlayGlyph.loading`; tvOS `TVUIKitMediaItemOverlayView.centerSpinner`), shown at rest
  too until the player opens.
- Next (Sasha will send the reference): a determinate ring like the App Store download
  button. Its honest measure is the buffer: build the `AVPlayerItem` off-screen, show
  `loadedTimeRanges` against the seconds AVPlayer needs to start
  (`preferredForwardBufferDuration`, or `isPlaybackLikelyToKeepUp`), then hand the *same*
  item to the player so nothing reloads. That needs `PlayerManager` to accept a prepared
  item instead of building its own.
