# Plex and Jellyfin

The viewer's own server as a source of films and series (Sasha, 2026-12-23: «плекс надо нормальным
источником»), beside its Live TV channels (`Views/TV`). One sign-in for both, kept by `TVSourceStore`.
Code: `Services/MediaServers`. Everything below was checked on throwaway servers, Plex 1.43.6 and
Jellyfin 12.4.0, on 2026-12-23.

Neighbouring clients (Plozz, strimr, Swiftfin, Rivulet) are GPL / MPL / non-commercial: endpoints may
be read there, code is not copied.

## Rules

- A server without Live TV connects all the same; it only has no section on the TV page.
- A title is matched **by id only** (IMDb, TMDB, TheTVDB), never by name.
- Names, addresses and tokens of servers never reach the log, the repository or a crash report:
  counts, codecs and error kinds only. The player logs such a stream's host as `own-server`.
- Plain HTTP only after the viewer agreed to it; a Plex server found again at another address
  keeps to that answer.
- `-PIRATICServerReports NO` (DEBUG): a check on a real server writes nothing there.

## Finding a title

Neither has a lookup by catalogue id that every version answers, so the ids of the whole library are
read in pages of 500 and kept in memory for 10 minutes; a known title is answered at once and the
list read again behind it. A server that did not answer is left alone for a minute.

| | Plex | Jellyfin |
| --- | --- | --- |
| Library | `library/sections`, `library/sections/{key}/all?type=1\|2&includeGuids=1` | `Items?Recursive&IncludeItemTypes=Movie\|Series&Fields=ProviderIds` |
| Ids | `Guid[].id` («tmdb://550»); old agents: `guid` | `ProviderIds` |
| Episodes | `library/metadata/{id}/allLeaves` | `Shows/{id}/Episodes?IsMissing=false`; `IndexNumberEnd` for a file of several |
| Files | `library/metadata/{id}` → `Media[].Part[].Stream[]` | `Items/{id}` → `MediaSources[].MediaStreams[]` |

A Plex item cut into two parts (CD1, CD2) is skipped: the player opens one file. Of several files
the biggest picture wins, then the one that needs no repacking.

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
- `audioStreamID` in the address is ignored. The voice and subtitle are set with
  `PUT library/parts/{id}`, the viewer's own choice kept on the server, as Plex's apps do.
- A bit-depth limitation marked `isRequired=true` re-encodes files whose depth is unknown.
- Subtitle files beside the video are fetched; one inside the file is added to the stream as WebVTT.

Jellyfin:

- `Items/{id}/PlaybackInfo` with our device profile answers `TranscodingUrl`; `AudioStreamIndex` is honoured.
- The token goes in the address as `ApiKey`; `api_key` is refused with 401 since version 12.
- Every text subtitle, inside the file too: `Videos/{id}/{source}/Subtitles/{index}/0/Stream.srt`.

## Place and marks

The player reports every 10 s and once on leaving (`ExternalVideo.Session`): Plex `:/timeline`,
Jellyfin `Sessions/Playing/Progress` and `/Stopped`. Both servers mark a title watched by themselves
near its end. Playback opens at the furthest of the server's place, kino.pub's and this device's.
Without a frame shown no place is sent: Jellyfin takes a stop without one as «watched».

## Continue Watching

What was started on a server is on our «Продолжить» (`ServerContinue`), at the server's place, whether
or not kino.pub is connected. The servers and our worker are asked, kino.pub never.

| | Plex | Jellyfin, Emby |
| --- | --- | --- |
| Stopped midway | `hubs/continueWatching/items`; older servers: `library/onDeck` | `Items?Filters=IsResumable&IncludeItemTypes=Movie,Episode` |
| Next episode | in the same answer | `Shows/NextUp?EnableResumable=false`; Emby is empty without `LegacyNextUp=true` |
| Its date | `lastViewedAt`, the last play of the series | none: that of the last watched episode, `Items?Filters=IsPlayed&SortBy=DatePlayed` |
| Series' ids | `library/metadata/{id},{id}?includeGuids=1`; the episode's `Guid` is its own | `Items?Ids={id},{id}&Fields=ProviderIds` |

- Emby leaves `LastPlayedDate` out unless `Fields` names `UserDataLastPlayedDate`.
- One card a title: ids → the worker's `/v1/title?any=` → its kino.pub card or, without one, the TMDB
  stand-in. A title with no id is not shown. `ContinueWatchingServerMerge`: the newest place of all
  servers, never one behind what the row already shows, never over this device's own later play.
- Read once a minute at most, on Home and when the player closes. A server that does not answer keeps
  what it said last (Caches: titles and ids, no address or token).
- Hiding a card or marking it watched takes it off here until it is played on the server again; the
  server is not told.
