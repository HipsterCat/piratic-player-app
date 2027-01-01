# Plex, Jellyfin and Emby

The viewer's own server as a source of films and series (Sasha, 2026-12-23: «плекс надо нормальным
источником»), beside its Live TV channels (`Views/TV`). One sign-in for both, kept by `TVSourceStore`.
Code: `Services/MediaServers`. Everything below was checked on throwaway servers, Plex 1.43.6,
Jellyfin 12.4.0 and Emby 4.10.3, on 2026-12-23. What is said of Jellyfin holds for Emby but for
[what differs](#emby).

Neighbouring clients (Plozz, strimr, Swiftfin, Rivulet) are GPL / MPL / non-commercial: endpoints may
be read there, code is not copied.


## Adding a kind of server

A kind of server is a plugin: a `Provider…` target of `Packages/Piratic` whose client conforms to
`MediaServerLibrary` and which has one `MediaServerPlugin` (both in `CoreMediaServers`). The app lists
the plugins in `MediaServerPlugins` and names no kind anywhere else in `MediaServers`. Plex is
`ProviderPlex`, Jellyfin and Emby are `ProviderJellyfin`; their tests run without a Mac:
`tools/linux-tests.sh --filter ProviderPlex`.

## Rules

- A server without Live TV connects all the same; it only has no section on the TV page.
- A title is matched **by id only** (IMDb, TMDB, TheTVDB), never by name.
- Names, addresses and tokens of servers never reach the log, the repository or a crash report:
  counts, codecs and error kinds only. The player logs such a stream's host as `own-server`.
- Plain HTTP only after the viewer agreed to it; a Plex server found again at another address
  keeps to that answer.
- `-PIRATICServerReports NO` (DEBUG): a check on a real server writes nothing there.

## Finding a title

Plex is first asked by its own id of the title (24 hex characters, from Plex's catalogue or Trakt):
`library/all?type=1|2&guid=plex://movie/{id}` (`show` for a series). It answers without reading the
library. `guid=imdb://…` finds nothing there, and a library on the old agents has no such ids, so an
empty answer falls back to the index below.

Neither has a lookup by catalogue id that every version answers, so the ids of the whole library are
read in pages of 500 and kept; a known title is answered at once and a list older than 10 minutes is
read again behind it. A server that did not answer is left alone for a minute.

### The library on the device

`MediaServerCache` keeps two JSON files a server in `Caches/MediaServers`: the ids of its films and
series, and the episodes and files read so far (300 series, 500 items). A page and a card's Play answer
from them at once, then the server corrects them. They go with the server when it is removed.

- Never in them: an address, a token, the server's name, subtitle links (they carry a token), the place.
- A server that does not answer still has what it had: its row stays, and says so when pressed and in
  «Выберите версию».
- What is known may be wrong: a file that is not there any more is looked for once more, by the
  server's fresh list, before «не находит файл».
- After «Продолжить» is read, the episodes and files of its first 8 places are read ahead, and the
  whole lists when they are older than 6 hours, never while something plays.
- Before a stream is asked for, the server is asked whether it is on (`/identity`,
  `/System/Info/Public`, 4 s): one that is off is told within seconds.

| | Plex | Jellyfin |
| --- | --- | --- |
| Library | `library/sections`, `library/sections/{key}/all?type=1\|2&includeGuids=1` | `Items?Recursive&IncludeItemTypes=Movie\|Series&Fields=ProviderIds` |
| Ids | `Guid[].id` («tmdb://550»); old agents: `guid` | `ProviderIds` |
| Episodes | `library/metadata/{id}/allLeaves` | `Shows/{id}/Episodes?IsMissing=false`; `IndexNumberEnd` for a file of several |
| Files | `library/metadata/{id}` → `Media[].Part[].Stream[]` | `Items/{id}` → `MediaSources[].MediaStreams[]` |

A Plex item cut into two parts (CD1, CD2) is skipped: the player opens one file. Of several files
the biggest picture wins, then the one that needs no repacking.

## In the lists

A server is named by its service and its own name («Plex · Living Room», `TVSource.label`). One server of a
service with the title is listed under the service's id (`plex`). Two that have the same film or episodes are a
card and a row each (`plex@{id}`, `ServerSourceID`); two that share a series out between them stay one row with
every episode. What is remembered of a title (`VersionSourceMemory`) and its downloads name the service alone;
which of two servers it was played from is `MediaServerPicks.played`. Until the file is known a card says
«Проверяю…», «Не отвечает» or «Не нашлось» in place of its quality.
A Plex connection can hang before its first byte while the next one answers at once (seen 2027-01-01:
5 of 29 requests), so the file is asked about up to three times within the same 20 seconds.

## Choosing the file and the quality

Several files are rows under the server in «Выберите версию» and a list in the player («Файл»); the
player also lists the quality («Качество»). The place, the voice and the player stay. Code:
`MediaServerChoice`, `PlayerChoice`.

- A file pick is remembered per title on this device; a series' next episode gets the file of the same name
  («1080p»). A quality pick lives until the app quits: it is made for the connection at hand.
- A new stream opens beside the old one and goes on after that one is stopped: checked with real
  conversions on Plex 1.43, 4K HDR10 to 1080p, 720p and 480p and back.
- Steps: 1080p 20 and 10 Mbps, 720p 4, 480p 1.5; only those with no bigger a picture and at most
  80 % of the file's bitrate, since a limit just above it re-encodes for nothing.
- Settings › Playback's quality applies until the viewer picks: a file within it first, else a conversion.
- Plex: `videoResolution`, `maxVideoBitrate` (kbps) and `videoQuality=100`; without the last a limit
  of 20 Mbps gives 8. Any limit re-encodes, one the file fits too. Several items of one film merge into several `Media`.
- Jellyfin: `MaxStreamingBitrate` and a `Width` condition in the profile; the bitrate alone keeps the
  picture's size. The versions are `MediaSources` of one item, named by what follows the film's name.

## When it does not play

- Plex answers `PUT library/parts/{id}` (the voice and subtitles kept there) with 200 and **no body**: never read it as
  JSON. That, not the MKV, failed every title whose voice or subtitles differed from the server's pick (2026-12-25).
- Plex says «Conversion OK» to a conversion it then can't do: the master playlist is 200, the one inside it 500.
- The viewer is told the real cause (`ServerPlayFailure`). Where the server has the file and a player here opens any
  file (IINA, Infuse, VLC…), the alert offers it the file's own address, only at a press: the address holds the token.
  Never through Plex's relay.
- A stream that answers but starves (`-12889`, or our own wait running out) is `tooSlow`, not the file's fault, and
  offers no other player.
- While pieces of the stream keep coming a start gets 40 s more than the usual 25 (`PlaybackStartup.ownServerExtra`);
  a server that sent nothing does not. With the first piece in, the player is started by `playImmediately`: on a
  network slower than the stream AVPlayer never reports the item ready by itself.

## Plex's addresses

A server publishes several: at home, away, Plex's relay. The nearest that answers is used; they are
asked together through `/identity`, without the token, and the machine id must match (in another
network a home address may be somebody else's machine). When the one in use stops answering the
others are tried at once. Away and through the relay the server answers at home too, so while one of
those is in use a nearer one is looked for every 5 minutes (`MediaServers.returnNearer`).

The relay carries about 1–2 Mbit/s (reported by users, not measured here). Through it the file is
never opened as it is, and a stream is asked at 480p with `maxVideoBitrate=1500`; the player lists no quality then. A file below that gets no
limit: with one the server re-encodes it even when it fits (checked on 1.43). Playback through a real
relay is not checked.

## Playing

- **As it is**: MP4/MOV with H.264 (8-bit) or HEVC under `hvc1`, and AAC/AC-3/E-AC-3/MP3/ALAC.
  AVPlayer gets the file with all its voices.
- **Through the server**: everything else, an MKV above all, repacked as HLS in fragmented MP4 with
  picture and sound copied where AVPlayer decodes them.

**Provider limitation:** the repacked stream carries one voice. The player lists the file's voices
itself (`ExternalVideo.Voices`: a button on iPhone and iPad, the action menu on the Mac, a transport
bar menu on Apple TV) and opens the stream again where it stood.

Plex:

- `video/:/transcode/universal/start.m3u8` with a client profile. `X-Plex-Platform` must be `Generic`:
  under `iOS` the server's own HLS profile wins and HEVC is re-encoded.
- `decision` with the same query goes before every `start.m3u8`: without it the server answers 400
  («session lacking decision») to all but the item's first stream since it started.
- `audioStreamID` in the address is ignored. The voice and subtitle are set with
  `PUT library/parts/{id}`, the viewer's own choice kept on the server, as Plex's apps do.
- A bit-depth limitation marked `isRequired=true` re-encodes files whose depth is unknown.
- Subtitle files beside the video are fetched; one inside the file is added to the stream as WebVTT.

Jellyfin:

- `Items/{id}/PlaybackInfo` with our device profile answers `TranscodingUrl`; `AudioStreamIndex` is honoured.
- The token goes in the address as `ApiKey`; `api_key` is refused with 401 since version 12.
- Every text subtitle, inside the file too: `Videos/{id}/{source}/Subtitles/{index}/0/Stream.srt`.

## Downloading

`MediaServers.download(of:)`: the file and voice Play would take, within the download quality in
Settings. Checked on 2026-12-25/26 by requests on throwaway servers.

- A file AVPlayer opens itself is fetched as it lies there by `DownloadManager`. The key goes in a header,
  never in the address: Plex `X-Plex-Token`, Emby `X-Emby-Token`, Jellyfin
  `Authorization: MediaBrowser Token="…"` (12.4 answers 401 to `X-Emby-Token`).
- Anything else is the same HLS stream as for playing, one voice, by `HLSAssetDownloadManager`.
  Plex's progressive `start.mp4` over HTTP gives 0 bytes («muxer does not support non seekable output»).
- A stream's address lives for minutes, so it is asked for when the download's turn comes, and again
  (twice at most) when it breaks. Records keep `piratic-source://plex/…`, not the address.
- The key stays in an HLS address: `AVAssetDownloadURLSession` sends our headers with the first playlist
  only (macOS 27.3; without the key in the address -16840). An MKV with AC3 from Jellyfin 12.4 downloads and
  plays from the disk. So VK Видео, which wants its Referer on every request, is fetched as MP4.
- Not through Plex's relay: too slow for a film.

## Emby

Jellyfin began as Emby's fork, so one client serves both: `JellyfinClient` with `product: .emby`.
A new request must be tried on both; Jellyfin's newer paths answer 404 on Emby.

| | Jellyfin | Emby |
| --- | --- | --- |
| Tells itself | `System/Info/Public` → `ProductName` | no name; version 4.x (Jellyfin's start at 10) |
| An item | `Items/{id}` | `Users/{user}/Items/{id}` alone |
| Token in an address | `ApiKey` | `api_key` (`ApiKey`: 401 for a video file) |
| Favourite | `UserFavoriteItems/{id}` | `Users/{user}/FavoriteItems/{id}` |
| Watched mark | `UserPlayedItems/{id}` | `Users/{user}/PlayedItems/{id}` |
| Quick Connect | yes | none: name and password |
| Lookup by id | see above | `AnyProviderIdEquals=imdb.tt…,tmdb.…` works (not used yet) |

- `PlaybackInfo` asks the `VideoCodecTag` condition of the file, not of its own stream: an MP4 with
  HEVC under `hev1` was encoded again as H.264. With no `DirectPlayProfiles` and no such condition
  it copies the picture under `hvc1`; `LibraryProfile` sends that when a file is to be repacked.
- A smaller picture: `MaxWidth` of the transcoding profile. The `Width` condition Jellyfin takes is
  passed over, and a 720p pick came as 1920 wide at 4 Mbps.
- The file's HDR kind is not in `VideoRangeType`, so a file is named by its lines alone.
- `Sessions/Playing` must come before the first `/Progress`: without it the place is kept but not
  `LastPlayedDate` nor the play count. A second `/Stopped` for one session is ignored.
- Skip times: `MediaSources[].Chapters[]` with `MarkerType` `IntroStart`, `IntroEnd`, `CreditsStart`
  (names from the server's own library; a file with such marks was not checked live).
- `DirectStreamUrl` and `TranscodingUrl` in the answers carry the token (redacted in the network log).
- Live TV needs Emby Premiere on the server: without it the channel list is empty. Channels of a
  server with Premiere were not checked.

## Skip times

The server's own marks are used first, since they were measured on the very file; SkipDB and the rest
fill in the kinds it lacks. They are never handed on to SkipDB. Advertisements are not skipped.

- Plex: `library/metadata/{id}?includeMarkers=1` → `Marker[]` (`intro`, `credits`; milliseconds). The
  shape is from neighbouring clients: a server without an account returns no markers, so it is not
  checked live.
- Jellyfin 10.10+: `MediaSegments/{id}` → `Items[]` (`Intro`, `Recap`, `Outro`, `Preview`; ticks of
  100 ns). Empty without a plugin that finds them. Shape checked against 12.4's own API description.

## Place and marks

The player reports every 10 s and once on leaving (`ExternalVideo.Session`): Plex `:/timeline`,
Jellyfin and Emby `Sessions/Playing/Progress` and `/Stopped`. The servers mark a title watched by themselves
near its end. Playback opens at the furthest of the server's place, kino.pub's and this device's.
Without a frame shown no place is sent: Jellyfin takes a stop without one as «watched».

«Отметить просмотр» and «Убрать просмотр» go to every connected server that has the title, after
kino.pub took the mark: Plex `:/scrobble` / `:/unscrobble` (each `scrobble` counts one more viewing, so
a watched title is left alone), Jellyfin `POST` / `DELETE UserPlayedItems/{id}`, before 10.9
`Users/{user}/PlayedItems/{id}`. Episodes go by the official numbering; one without it is not marked.
A server that is off misses the mark: nothing is sent again later.

## Continue Watching

What was started on a server is on our «Продолжить» (`ServerContinue`), at the server's place, whether
or not kino.pub is connected. The servers and our worker are asked, kino.pub never.

| | Plex | Jellyfin, Emby |
| --- | --- | --- |
| Stopped midway | `hubs/continueWatching/items`; older servers: `library/onDeck` | Jellyfin `UserItems/Resume` (before 10.9 and Emby: `Items?Filters=IsResumable`, which on Jellyfin misses a film watched in a file other than its main one) |
| Next episode | in the same answer | `Shows/NextUp?EnableResumable=false`; Emby is empty without `LegacyNextUp=true` |
| Its date | `lastViewedAt`, the last play of the series | none: that of the last watched episode, `Items?Filters=IsPlayed&SortBy=DatePlayed` |
| Series' ids | `library/metadata/{id},{id}?includeGuids=1`; the episode's `Guid` is its own | `Items?Ids={id},{id}&Fields=ProviderIds` |

- Emby leaves `LastPlayedDate` out unless `Fields` names `UserDataLastPlayedDate`.
- One card a title: ids → the worker's `/v1/title?any=` → its kino.pub card or, without one, the TMDB
  stand-in. A title with no id is not shown. `ContinueWatchingServerMerge`: the newest place of all
  servers, never one behind what the row already shows, never over this device's own later play.
- The server gives the place and the file; names and pictures are ours, in the app's language. A title
  kino.pub lacks has no name in `/v1/title`: `/v2/titles?tmdb=` names it. An episode's name is TMDB's,
  the server's only when it is in the app's language. The server's name of a title stands until ours came.
- Read once a minute at most, on Home and when the player closes. A server that does not answer keeps
  what it said last (Caches: titles and ids, no address or token).
- Hiding a card or marking it watched takes it off here until it is played on the server again. The
  server is not told of a hidden card; of a watched mark, as under «Place and marks».

## Saved films and series

Plex Discover stores the signed-in account's Watchlist. Read
`discover.provider.plex.tv/library/sections/watchlist/all?includeGuids=1` with the account
token in the header. `MediaContainer.Metadata` has `ratingKey`, `type`, `title`, `year`,
`thumb` and `Guid[].id`. `size` describes the page and `totalSize` is the total when present.
Plozz uses the `X-Plex-Container-Start` and `X-Plex-Container-Size` query parameters.
Rivulet reads the default result without them. We use the query parameters to request
subsequent pages when the response indicates more titles.
[Plex Watchlist](https://support.plex.tv/articles/universal-watchlist/).

Jellyfin stores favourites within a server user. Read `Items` with `userId`,
`Filters=IsFavorite`, `Recursive=true`, `IncludeItemTypes=Movie,Series`,
`Fields=ProviderIds`, `StartIndex`, `Limit` and `EnableTotalRecordCount=true`.
The envelope is `Items` and `TotalRecordCount`. Each item has `Id`, `Type`, `Name`,
`ProductionYear` and `ProviderIds`. The same request uses `Users/{user}/Items` on servers
that require the older user-scoped route. [Jellyfin API](https://api.jellyfin.org/).

The Library shows each list under its source. Resolve titles with the catalogue IDs
used for Continue Watching and open the existing title page. The detail route needs a catalogue match or a TMDB id. Plex artwork URLs are public HTTPS and Jellyfin
cards use the catalogue's artwork.
