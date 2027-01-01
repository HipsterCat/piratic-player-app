# YouTube — what a video is, by its id

Videos reach the app as bare ids: TMDB's `videos`, MAL's PV, TheTVDB's links
([characters.md](characters.md)). What YouTube itself says about them comes through the worker,
which holds the YouTube Data API key (secret `YOUTUBE_API_KEY`; never in the app).

`GET {worker}/v1/youtube/videos?ids=a,b,c` — up to 50 ids (piratic-watch `src/youtube.js`):

```json
{ "configured": true,
  "videos": {
    "<id>": { "id": "", "name": "", "channel": "", "channel_id": "", "published": "2020-08-22T00:10:01Z",
              "seconds": 151, "live": null, "still": { "url": "", "width": 1280, "height": 720 }, "vertical": false,
              "embeddable": true, "age_restricted": false, "blocked": null, "allowed": null,
              "language": "en", "views": 1234 },
    "<removed id>": null } }
```

- `null` — YouTube no longer has the video (removed, private). An id **left out** of `videos` was
  not answered (no key: `configured` false; quota; YouTube down).
- `/img/youtube/{id}/{file}.jpg` on the image host is YouTube's own still through us. The app asks
  i.ytimg.com first and turns here after 5 s of silence; after two such, here first for 10 min.
- `seconds` is null for a live broadcast. `still` is the 16:9 `maxresdefault`, null where the
  upload has none (`hqdefault`, 4:3 letterboxed, is the one every upload has).
- `vertical` — taller than wide, as Shorts are; null when YouTube does not know the shape. The API
  marks no video as a Short: the worker asks for `part=player` with `maxWidth`/`maxHeight`, and the
  player's sides come back in the video's own aspect ratio.
- Quota: 10,000 units a day, one unit a call whatever the number of ids, so ids are asked
  together. The worker keeps a video 7 days, a missing one 1 day.

In the app: `YouTubeVideoFactsStore` (session memory; a title's videos in one request) and
`YouTubeThumbnailProbe.available`, which drops the gone ones and fills the rest
(`TrailerRef.filled`: length, a date or name where there was none, the still). A video the worker
has no word on is judged by its still's HEAD, as before the key. The rail waits 2 s for the worker
(its first answer has taken 8.8 s from Dubai); a later answer fills the cards already up
(`YouTubeThumbnailProbe.lateWord`).

Used today: the length on the time chip of a card in «Трейлеры и видео», where an episode has it
(Mac: under the pointer or in focus); the card's still; `vertical` keeps Shorts out of the rail, they
stand last on the page with every video (Sasha, 2027-01-01). Not shown anywhere yet: channel, views, restrictions.
How YouTube videos *play* in our player: [../engineering/youtube-playback.md](../engineering/youtube-playback.md).
