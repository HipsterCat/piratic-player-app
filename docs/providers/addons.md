# Plugins by link (Stremio add-on protocol)

A plugin is somebody's server, added by its address, `https://…/manifest.json`. It answers in the
Stremio add-on protocol; the app loads data only, never code. Written 2026-12-27 from the
[protocol](https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/protocol.md), its
[manifest](https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/api/responses/manifest.md)
and [stream](https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/api/responses/stream.md)
pages, and the files of Stremio's
[static example](https://github.com/Stremio/stremio-static-addon-example).

Code: `ProviderAddon`; tests without a Mac: `tools/linux-tests.sh --filter ProviderAddon`.
In the app: `AddonStore` (the list, in the Keychain), Settings › Integrations › «Плагины по ссылке»
behind `FeatureFlags.addonsByLink` (off in release builds). A tracker is told what is watched
(`TrackerSync`), a source of streams is a row of «Выберите версию» and «Где смотреть»
(`PlaybackResolver+Addons`). Not tried on a live plugin.

A link may hold a key, so it is shown nowhere but by its host, and requests to it are kept out of the
network log (`NetworkDiagnostics.keepOutOfLog`).

## What is taken

| In the manifest | Call | In the app |
| --- | --- | --- |
| `stream` | `/stream/movie/tt0133093.json`, `/stream/series/tt0898266:9:17.json` | `AddonProvider` |
| `player` | `/player/{type}/{id}/action=start\|pause\|stop&currentTime=&duration=.json`, milliseconds | `AddonTracker.scrobble` |
| `library` | `/library/{type}/{id}/action=watched&videoId=….json`, up to 100 episodes a call | `AddonTracker.send` |
| `catalog`, `meta`, `subtitles` | | not used |

- A title is asked about by its IMDb id only. Without one the plugin is not asked.
- A plugin answers for an episode, never for a series. «Does it have this series» asks for S1E1, so a
  plugin with only later seasons is missed.
- Streams: `url` alone. `infoHash`, `nzbUrl`, archives, `ytId` and `externalUrl` are left out, and so
  are files AVPlayer does not open (`mkv`, `avi`, `webm`…, by the address or `filename`).
- Quality is read from the stream's words; there is no field for it, nor for the voice's language.
- A plugin with several streams has a row for each, in its own words. The one picked is remembered by
  `bingeGroup`, else by its name, and the next episode opens the same kind; without a pick the first plays.
- Links are asked for again at play when the answer is older than 10 minutes.
- Subtitles without a language are left out. Its videos are not downloaded.
- 404 to `stream` means «has nothing»: a plugin made of plain files answers so. Other errors fail.
- No ratings and no dates in the protocol: neither is sent.
- `player` needs the length of the video. `ScrobbleItem.duration` carries it; the player does not
  fill it yet.
- `countryWhitelist` is not read.

## Rules

- HTTPS only. Plain HTTP is taken from a server in the home network (`localhost`, `.local`, private
  IPv4), and only such a server may point to a plain-HTTP video there.
- The link often holds a key: it is kept in the keychain, and logs and screens get
  `AddonAddress.host`. Requests go through a session of their own, without cookies or cache.
- A plugin gets the title's IMDb id, the episode and, as a tracker, the place. Nothing about the viewer.
- Its id is `addon:` and the manifest's, so it can't pass for a source of ours.
