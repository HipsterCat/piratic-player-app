# The viewer's rating on the connected services

What each account takes of the app's own 1–10 rating and its watched date (`TrackerRatings`,
sent through `TrackerOutbox` by the `Trackers` module). Written 2026-12-23. Bodies are covered by `TrackersTests`; **no
rating has been sent to a live account yet**, so treat the answers as unverified.

| Service | Film | Series | Season | Episode | Watched date | Call |
| --- | --- | --- | --- | --- | --- | --- |
| Trakt | yes | yes | yes | yes | any; `"unknown"` for none | `POST /sync/ratings`, `/sync/ratings/remove`, `/sync/history` |
| WeTrakr | yes | yes | yes | yes | any; `tracked_at_unknown` | `POST /sync/ratings`, `/sync/ratings/remove`, `/sync/tracking` |
| Simkl | yes | yes | no | no | any; without one Simkl writes today | `POST /sync/ratings`, `/sync/ratings/remove`, `/sync/history` |
| Shikimori | anime | one season only | anime | no | none, only progress | `user_rates.score` |
| AniList | anime | one season only | anime | no | none, only progress | `SaveMediaListEntry(scoreRaw)` |
| MyShows | no | no | no | no | only «now», film or episode | `/stop` (see [myshows.md](myshows.md)) |
| Кинопаб | no | no | no | no | none, only the mark | a thumb, cast once for good: a rating never becomes one |

- Sources: Simkl's API docs (pages for `/sync/ratings` and `/sync/history`); WeTrakr's
  [API reference](https://github.com/allysontsoares/wetrakr-api) (`references/sync.md`). Trakt's
  docs could not be opened: its nested body and `"unknown"` come from client libraries.
  Shikimori and AniList are from general knowledge of their APIs.
- Simkl files a rated title into a list by itself (a film as completed, a series as watching).
- Shikimori and AniList keep an entry per anime season; a series is rated there only when it has one.
- A season's or series' mark names its episodes one by one: the show's id alone would cover
  episodes not out yet.
- Ids: our worker's `/v1/title`; a title Кинопаб lacks is looked up by its TMDB id.
