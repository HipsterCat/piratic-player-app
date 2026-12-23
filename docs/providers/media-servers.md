# Plex, Jellyfin and Emby

The viewer's own server as a source of films and series (Sasha, 2026-12-23: «плекс надо нормальным
источником»), beside its Live TV channels (`Views/TV`). One sign-in for both, kept by `TVSourceStore`.
Code: `Services/MediaServers`. Everything below was checked on throwaway servers, Plex 1.43.6,
Jellyfin 12.4.0 and Emby 4.10.3, on 2026-12-23. What is said of Jellyfin holds for Emby but for
[what differs](#emby).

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
- `Sessions/Playing` must come before the first `/Progress`: without it the place is kept but not
  `LastPlayedDate` nor the play count. A second `/Stopped` for one session is ignored.
- `DirectStreamUrl` and `TranscodingUrl` in the answers carry the token (redacted in the network log).
- Live TV needs Emby Premiere on the server: without it the channel list is empty. Channels of a
  server with Premiere were not checked.

## Place and marks

The player reports every 10 s and once on leaving (`ExternalVideo.Session`): Plex `:/timeline`,
Jellyfin and Emby `Sessions/Playing/Progress` and `/Stopped`. The servers mark a title watched by themselves
near its end. Playback opens at the furthest of the server's place, kino.pub's and this device's.
Without a frame shown no place is sent: Jellyfin takes a stop without one as «watched».
