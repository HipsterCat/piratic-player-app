# Иви (ivi.ru)

Sasha sent ivi's partner API doc on 2026-11-29 and asked what we can use. Measured from Sasha's Mac (Dubai) and from the worker (Cloudflare) the same day.

## Access

- Base `https://api.ivi.ru/mobileapi`. Officially `app_version` is issued by an ivi manager; the web app's own `app_version=870` (what www.ivi.ru sends) works for every catalogue command without an agreement.
- Answers abroad and to Cloudflare's addresses. The worker's RU proxy (`api.ivi.ru` in `RU_HOSTS`) is only a fallback.
- Cloud containers and the Mac's device shell are blocked by their allowlists: probe in the built-in browser on Sasha's Mac.
- Playback is not possible: `/video/get/v7` answers «session parameter is required» and also wants a request signature (`sign`). Watching means opening ivi's page or app.

## Matching

- No lookup by external id: a `kp_id` filter on `/catalogue/v7` is ignored.
- Every film (`kind` 1), compilation/series (`kind` 2) and episode carries `kp_id`. The worker searches `/search/v7/?query=<Russian name>` (then the original name) and keeps the hit whose `kp_id` is ours. `fields=` trims the answer.
- Fallbacks (2026-12-20, «Дар» / Gift 2026, `ivi.ru/watch/dar`, found nowhere before): Kinopoisk's own ivi link (poiskkino watchability) is read first by its slug; the search reads 30 hits (`to=29`), abroad then through the RU proxy; with no hit carrying our `kp_id`, the same name, kind and year wins; last, ivi's likely slugs for the Russian name (`dar-2026`, `dar`) via `compilationinfo` / `videoinfo`. KV key `ivi:v2:kp:{kp}`.

## Fields we use

| Field | Meaning |
|---|---|
| `ivi_rating_10`, `ivi_rating_10_count` | ivi viewers' score out of 10; the count only above 9 votes |
| `rating.ready.{director,actors,story,pretty}` | shares (0…1) of what voters liked, not scores; `main` = `ivi_rating_10` |
| `content_paid_types` | `AVOD` free with ads, `SVOD` subscription, `TVOD` rent, `EST` buy; `[]` for unavailable |
| `share_link`, `hru` | the title's page, `https://www.ivi.ru/watch/{hru}` |
| `available_in_countries` | ISO codes (very long; not stored) |
| `kp_rating`, `imdb_rating` | copies; we have our own |

`/compilationinfo/v5/?id=` adds `seasons`, `seasons_content_total`, `has_upcoming_episodes`; `/videofromcompilation/v7/?id=&season=` lists episodes with their own paid types.

## Our code

- Worker `src/ivi.js`: `GET /v1/ivi?kp=&ru=&title=&year=&series=&kinopub=`, KV `ivi:v2:kp:{kp}` for a day, title_key `ivi` = `compilation/{id}` or `video/{id}`. `/v1/watch` adds ivi's kinds to the «Иви» row with ivi's page.
- App `PiraticMetadata/Ivi/IviSource.swift`: the score tile in «Зрители». Settings › Integrations › Иви.

## Collections (2026-12-22)

`/collections/v5/` lists 3 185 collections; `/collection/catalog/v7/?id=&from=0&to=99&fields=id,title,orig_title,year,years,kp_id,kind` gives a collection's titles (`kind` 1 film, 2 series; a series has `years`). Audiobooks, bloggers and adverts are mixed in. Outside Russia the answers are stripped: 934 collections, many of them empty, so the worker asks through the Russian exit.

- Worker `src/ivilists.js`: 54 collections chosen by hand under our own names, section `ivi` of `/v1/lists`, pages `/v1/lists/ivi/{id}`. A title is matched by `kp_id` in our catalogue, else by exact name and year in TMDB; an ambiguous one is left out.
- App: «Подборки» › Иви.

## Whole catalogue by order and genre (2026-12-23)

`/catalogue/v7/?category=14|15&genre=&sort=pop|new` page by page through the worker (`src/catalogs.js`, `/v1/lists/ivi/{films|series}-{popular|new}[-{genre}]`): the shelves «Популярное на Иви» and «Новое на Иви» of Movies, Series and the genres. Its own rating order is not used: concerts nobody rated lead it.

## Okko (looked at the same day)

See [okko.md](okko.md): ratings and reviews come from api.okko.tv through the RU proxy.
