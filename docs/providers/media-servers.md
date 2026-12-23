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

## Choosing the file and the quality

Several files are rows under the server in «Выберите версию» and a list in the player («Файл»); the
player also lists the quality («Качество»). The place, the voice and the player stay. Code:
`MediaServerChoice`, `PlayerChoice`.

- A file pick is remembered per title on this device; a series' next episode gets the file of the same name
  («1080p»). A quality pick lives until the app quits: it is made for the connection at hand.
- Steps: 1080p 20 and 10 Mbps, 720p 4, 480p 1.5; only those with no bigger a picture and at most
  80 % of the file's bitrate, since a limit just above it re-encodes for nothing.
- Settings › Playback's quality applies until the viewer picks: a file within it first, else a conversion.
- Plex: `videoResolution`, `maxVideoBitrate` (kbps) and `videoQuality=100`; without the last a limit
  of 20 Mbps gives 8. Any limit re-encodes, one the file fits too. Several items of one film merge into several `Media`.
- Jellyfin: `MaxStreamingBitrate` and a `Width` condition in the profile; the bitrate alone keeps the
  picture's size. The versions are `MediaSources` of one item, named by what follows the film's name.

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
