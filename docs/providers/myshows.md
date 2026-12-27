# MyShows (myshows.me)

Series and film tracker popular in Russia. Written 2026-12-22 from its open-source clients
([myshows-scrobbler](https://github.com/myshowsme/myshows-scrobbler),
[myshows-scrobbler-lampa](https://github.com/myshowsme/myshows-scrobbler-lampa)) and from what the
app already reads. The watch API's answers have not been captured live yet.

## Public data (no account)

JSON-RPC at `api.myshows.me/v2/rpc/` and `/v3/rpc/`: scores, audience, season and episode ratings,
comments. Client: `MyShowsSource`.

## Watch API (the viewer's account)

Base `https://myshows.me/scrobble`, `Authorization: Bearer <token>`. The token is personal: the
viewer copies it from `myshows.me/profile/watch-history`. No OAuth page or device code for it.

| Call | What |
| --- | --- |
| `GET /check` | is the token good (401 / 403 when not) |
| `POST /start`, `/pause`, `/stop` | what plays; a stop at 80 % or more logs the play |
| `GET /progress?limit=1…100` | unfinished films and episodes (not used by the app) |

Body: `movie { ids }`, or `show { ids }` + `episode { season, number }` (or `number_abs`), plus
`progress` 0–100, `source_app`, `app_version`; optional titles, year, runtime, `dub_team`,
`metadata`. Ids: `imdb` (`tt…`), `tmdb` and `tvdb` as **strings**, `kinopoisk` as a number.

**Pro.** The token and the history need no Pro as far as MyShows' docs say. What differs: with Pro
and auto-confirm on, MyShows marks an exactly matched film or episode watched by itself; without
it the viewer confirms the entry in «История просмотров» on the site.

## Not used

`manage.CheckEpisode` (marks an episode directly) sits behind OAuth at `myshows.me/oauth/token` and
needs an app `client_id` / secret issued by MyShows. We have none; the `apidoc` pair other plugins
use is the documentation's own and works only by collecting the viewer's password.

App: `MyShowsTracker` (module `Trackers`), `MyShowsAccount`, `TrackerScrobbler`, `TrackerOutbox`.
