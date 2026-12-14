# Амедиатека (amediateka.ru)

Worker: `workers/tmdb-proxy/src/amediateka.js` in piratic-watch, `GET /v1/amediateka?kp=&ru=&year=&series=1[&season=N]`.
App: `PiraticMetadata/Amediateka/AmediatekaSource.swift`, Settings › Integrations › Амедиатека (`amediatekaMetadataEnabled`).

| What | Where it comes from | Used |
|---|---|---|
| Viewers' score /10 + votes | card `ratingAmediateka`, `ratingCount` | «Зрители» |
| Russian logo | `logo_2x` (`trim/`) | Change Images, logo ladder |
| Russian lettered poster | `productPosterV2` 5:7 | poster ladder |
| Textless backdrop | `HproductBackground` 2:1 | backdrop ladder |
| «Где смотреть» | `licenseTypes` (SVOD/AVOD/TVOD/EST) + `webUrl` | /v1/watch |
| Episodes | season card `episodes[]`: `description`, `assets.stopKadr`, `duration` s | CIS episode fill (after KION, Wink, ivi, START, Okko) |
| Trailers | `playback-options/trailer/{id}` | **not used**: DASH/HLS under Widevine / PlayReady / FairPlay only |

Notes (measured 2026-12-14):
- api.amediateka.tech answers JSON only from Russia (worker's RU exit); i.amediateka.tech pictures answer abroad.
- Search `GET /gateway/v1/cms/search/?search=` is fuzzy: a hit is kept only on the same name, year ±1 and kind. Kinopoisk's own Amediateka link (poiskkino watchability) wins.
- No Kinopoisk / IMDb ids on cards.
- Picture URLs are templates `…/resize/{SIZE}/_stor_/…`: `{w}x` keeps the ratio, `{w}x{h}` crops and upscales. `partnersPoster*` carry Amediateka's «A» badge; `productPoster` / `poster_back` are 1.39:1. Neither is kept.
