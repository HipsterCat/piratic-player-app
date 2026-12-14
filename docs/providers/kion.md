# KION (kion.ru)

Sasha asked for KION on 2026-12-14 («кион изучить … там есть оценки… и картинки и сериалы для где смотреть»). Measured that day with curl from his Mac in Dubai.

## Access

- kion.ru answers abroad (Qrator in front), no account, a browser User-Agent. Its pages are rendered on the server (Angular): each embeds the answers of the API calls it made in `<script id="kion-state" type="application/json">`, keyed by the call (`…/mgw-hostess/api/content/series/dekster`, `…/series/dekster/seasons?offset=0&limit=10`, `…/api/content/movies/led-2`), each `{ body }`. The API host behind it (`mgw.mts.ru/mgw-hostess`) is not used.
- The page's JSON-LD (TVSeries / Movie) carries `aggregateRating { ratingValue, ratingCount }` (Dexter 9.1 by 10 920, what Google shows), but `ratingCount` is always `ratingValue × 1200` (Лёд 2 8.2 → 9 840, Клан Сопрано 9.1 → 10 920): not voters, never shown.
- Search is client-side only (mgw). Sitemaps (`kion.ru/sitemapIndex.xml`, 3 × ~10 MB) list every film / serial / season / episode slug.
- Cloud containers can't reach it; the worker's `GET /v1/kion/probe?u=https://kion.ru/…&grep=&ctx=` shows what it answers the worker.

## Fields

| Field | Meaning |
|---|---|
| `ratings.mts` | KION viewers' score /10, no real vote count |
| `ratings.kinopoisk`, `ratings.imdb` | copies |
| `saleModels` | AVOD free with ads, SVOD subscription, TVOD rent, EST buy |
| `contentProvider` | MTS, AMEDIATEKA, START… |
| `hid`, `gid`, `slug` | its ids; no Kinopoisk or IMDb id anywhere |
| `imageUrl` = `backgroundImageUrl` | HORIZONTAL 3840×2160 textless key art (each season its own) |
| `verticalImageUrl` (= JSON-LD image) | VERTICAL 600×840 Russian lettered poster; `…_cm[ame]_…` = Amediateka's «A» badge printed on it |
| `titleLogoUrl` | Russian wordmark with alpha (632×254, 815×218) |
| seasons[].episodes[] | `slug`, `episodeNumber`, `title`, `contentDuration`, `ratings.mts` (the series' score repeated), `freeEpisode`, STILLS 1920×1080 |
| `trailers[]` | DASH `.mpd`, relative to a host only their player knows: not used |

Pictures are AVIF only on `static.kion.ru`; `?x=&y=` scales to COVER the box (and upscales), so the worker sends `y = x / 10`.

Kinopoisk links KION as `kion.ru/video/serial/{hid}/season/{hid}/episode/{hid}` or `kion.ru/video/movie/{hid}` (Yandex utm); both 301 to the slug page.

## Our code

- Worker `src/kion.js`: `GET /v1/kion?kp=&ru=&year=&series=` → `{ slug, kind, url, score, paid, provider, assets, seasons[{ season, url, episodes[{ episode, url, free }] }] }`, KV `kion:v2:…` a day (a miss a week). Page by Kinopoisk's link, else slug guessed from the Russian name (kept on same name + year). Ladder source `kion` (poster unless badged, backdrop, logo); «Где смотреть» rows per sale model on its page.
- App `PiraticMetadata/Kion/KionSource.swift`: score tile in «Зрители» (`/ 10`, no vote count). Settings › Integrations › KION.
